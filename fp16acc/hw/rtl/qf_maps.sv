// qf_maps: the three feature maps (id 0 X, 1 A2, 2 R) of the accelerator, each held in 3 identical read copies x
// 32 pixel-column RAMs (qf_ram 256 x 128).  Word of (channel group g, row y) = g * H + y (H = height of the map in
// that pass); word bits [16i +: 16] = binary16 of channel 8g + i; RAM x holds pixel column x.  Copy k serves window
// row k, so the three rows of a 3x3 window are read in one cycle.
//
// Ports (all packed; a command presented in cycle c returns its data in cycle c + FETCH_LAT, qf_mem_pkg):
//   window read  rd_en, rd_map, rd_word[k] (word of window row k = map row y - 1 + k, read from copy k),
//                rd_rmask[k] (row k lies inside the map), rd_tile t, rd_hl (W = 4 << rd_hl)  ->  win16:
//                window row k, column w (0..17), channel n at [((k*18 + w)*8 + n)*16 +: 16] = channel n of map
//                column 16 t + w - 1 of row word rd_word[k]; +0 where rd_rmask[k] = 0 or that column is outside
//                0 .. W-1 (masked, never clamped).  All 32 columns of the enabled rows are read; a masked row is not
//                read at all.  win16 is don't-care when rd_en was 0.
//   pixel read   rs_en, rs_map, rs_word, rs_col  ->  rs_data = word rs_word of pixel column rs_col, copy 0; only
//                that column's RAM is enabled; rs_data = 0 when rs_en was 0.
//   write        wr_vld, wr_map, wr_word, wr_col, wr_data  ->  word wr_word of column wr_col in all 3 copies of
//                map wr_map; readable by a command presented WR_LAT cycles later.
// Callers' contract (simulation checks): rd_map != rs_map when both reads are enabled; no read of a word that
// meets its write at a RAM (i.e. a read command of a word in flight from the write port is not presented earlier
// than WR_LAT cycles after the write).  RAM content after configuration is 0.
//
// Pipeline (command in cycle c), sized for 10 ns with every hard-block pin registered in fabric; Q = MAPS_RD_REG +
// RAM_LAT (qf_mem_pkg) is the cycle offset of the RAM data:
//   c+1             B: broadcast registers, one set per (map, copy) (9; keep: the port registers would otherwise
//                   drive all 288 RAM registers across the die): window enable (map and row mask decoded) and row
//                   word; per map (copy 0) the pixel read's enable, word and column.
//   c+2             A: read enable / address registers, one per RAM (288; keep: one register per 2 RAMB36), each fed
//                   by its own (map, copy) B registers through one LUT level.
//   c+2 .. c+Q      qf_ram: read register + block RAM output register.
//   c+Q+1           S1: per (copy k, pixel column x) the window's map, and per pixel column x of copy 0 the pixel
//                   read's map (a separate register: the two reads may share a column of copy 0, on different
//                   maps); 3:1 x 128 b = 1 LUT6 per bit.
//   c+Q+2           S2 = win16 / rs_data registers: per (row k, window column w) the 2:1 tile select (column
//                   w - 1 or w + 15) and the border / row mask (4-input LUT per bit); pixel: 32:1 column select as an
//                   explicit 2:1 tree on the column bits (LUT6 + MUXF7 / MUXF8) and the enable gate.
//                   FETCH_LAT = MAPS_RD_REG + RAM_LAT + MAPS_SEL = Q + 2.
//   The command fields ride a shared pipeline and are re-registered, replicated per consumer group, in the cycle
//   before S1 (map selects per (k, x) and per pixel column) and before S2 (tile / mask per (k, w), column select per channel).
// Write path: W0 port register (cycle c+1), WB broadcast registers per (map, copy) (cycle c+2: enable with the map
// decoded, column, word, data), W1 per-(map, copy) write registers (cycle c+3: one enable per RAM, word, data with
// fanout 32 RAMs); the RAM writes at the end of c+3: MAPS_WR_REG = 3, WR_LAT = MAPS_WR_REG + 1 - MAPS_RD_REG.
// Resources [E]: 576 RAMB36; LUT ~12.3 K (S1 window) + 4.1 K (S1 pixel) + 6.9 K (S2 window) + 0.6 K (S2 pixel)
// + ~0.6 K control = ~25 K; FF ~12.3 K + 4.1 K + 6.9 K + 0.1 K + 2.6 K (read registers) + 0.1 K (B) + 2.9 K
// (write: W0, WB, W1) = ~29 K.
module qf_maps
    import qf_mem_pkg::*;
(
    input  logic                   clk,
    input  logic                   rd_en,
    input  logic [1:0]             rd_map,
    input  logic [2:0][7:0]        rd_word,
    input  logic [2:0]             rd_rmask,
    input  logic                   rd_tile,
    input  logic [1:0]             rd_hl,
    output logic [3*18*8*16-1:0]   win16,
    input  logic                   rs_en,
    input  logic [1:0]             rs_map,
    input  logic [7:0]             rs_word,
    input  logic [4:0]             rs_col,
    output logic [127:0]           rs_data,
    input  logic                   wr_vld,
    input  logic [1:0]             wr_map,
    input  logic [7:0]             wr_word,
    input  logic [4:0]             wr_col,
    input  logic [127:0]           wr_data
);
    localparam int Q = MAPS_RD_REG + RAM_LAT;   // RAM data of the command of cycle c: cycle c + Q

    // the stages below are 2 read-command (B, A), 3 write (W0, WB, W1) and 2 select (S1, S2) registers
    if (MAPS_RD_REG != 2 || MAPS_WR_REG != 3 || MAPS_SEL != 2 || FETCH_LAT != Q + MAPS_SEL ||
        WR_LAT != MAPS_WR_REG + 1 - MAPS_RD_REG) begin : g_lat_chk
        $error("qf_maps stages differ from qf_mem_pkg (MAPS_RD_REG %0d WR_REG %0d SEL %0d FETCH_LAT %0d WR_LAT %0d)",
               MAPS_RD_REG, MAPS_WR_REG, MAPS_SEL, FETCH_LAT, WR_LAT);
    end

    // ---- B: read-command broadcast registers per (map, copy); the pixel read per map (copy 0 only)
    (* keep = "true" *) logic       ren_b [3][3];
    (* keep = "true" *) logic [7:0] rw_b  [3][3];
    (* keep = "true" *) logic       pen_b [3];
    (* keep = "true" *) logic [7:0] pw_b  [3];
    (* keep = "true" *) logic [4:0] pc_b  [3];
    always_ff @(posedge clk) begin : rd_bcast
        for (int m = 0; m < 3; m++) begin : map
            for (int k = 0; k < 3; k++) begin : copy
                ren_b[m][k] <= rd_en && rd_map == 2'(m) && rd_rmask[k];
                rw_b[m][k]  <= rd_word[k];
            end
            pen_b[m] <= rs_en && rs_map == 2'(m);
            pw_b[m]  <= rs_word;
            pc_b[m]  <= rs_col;
        end
    end

    // ---- A: per-RAM read enable / address registers
    (* keep = "true" *) logic       ren_a [3][3][32];
    (* keep = "true" *) logic [7:0] ra_a  [3][3][32];
    always_ff @(posedge clk) begin : rd_addr
        for (int m = 0; m < 3; m++) begin : map
            for (int k = 0; k < 3; k++) begin : copy
                for (int x = 0; x < 32; x++) begin : col
                    logic hit;
                    hit = (k == 0) && pen_b[m] && pc_b[m] == 5'(x);
                    ren_a[m][k][x] <= ren_b[m][k] || hit;
                    ra_a[m][k][x]  <= hit ? pw_b[m] : rw_b[m][k];
                end
            end
        end
    end

    // ---- write path: W0 port register, WB broadcast per (map, copy), W1 per-(map, copy) write registers
    logic         wv_0;
    logic [1:0]   wm_0;
    logic [7:0]   ww_0;
    logic [4:0]   wc_0;
    logic [127:0] wd_0;
    always_ff @(posedge clk) begin : wr_port
        wv_0 <= wr_vld;
        wm_0 <= wr_map;
        ww_0 <= wr_word;
        wc_0 <= wr_col;
        wd_0 <= wr_data;
    end

    (* keep = "true" *) logic         wv_b [3][3];
    (* keep = "true" *) logic [4:0]   wc_b [3][3];
    (* keep = "true" *) logic [7:0]   wa_b [3][3];
    (* keep = "true" *) logic [127:0] wd_b [3][3];
    always_ff @(posedge clk) begin : wr_bcast
        for (int m = 0; m < 3; m++) begin : map
            for (int k = 0; k < 3; k++) begin : copy
                wv_b[m][k] <= wv_0 && wm_0 == 2'(m);
                wc_b[m][k] <= wc_0;
                wa_b[m][k] <= ww_0;
                wd_b[m][k] <= wd_0;
            end
        end
    end

    (* keep = "true" *) logic [31:0]  we_1 [3][3];
    (* keep = "true" *) logic [7:0]   wa_1 [3][3];
    (* keep = "true" *) logic [127:0] wd_1 [3][3];
    always_ff @(posedge clk) begin : wr_fan
        for (int m = 0; m < 3; m++) begin : map
            for (int k = 0; k < 3; k++) begin : copy
                for (int x = 0; x < 32; x++) begin : col
                    we_1[m][k][x] <= wv_b[m][k] && wc_b[m][k] == 5'(x);
                end
                wa_1[m][k] <= wa_b[m][k];
                wd_1[m][k] <= wd_b[m][k];
            end
        end
    end

    // ---- the 288 RAMs
    logic [127:0] q [3][3][32];
    for (genvar m = 0; m < 3; m++) begin : g_map
        for (genvar k = 0; k < 3; k++) begin : g_copy
            for (genvar x = 0; x < 32; x++) begin : g_col
                qf_ram #(.W(128), .N(256)) u_ram (
                    .clk, .ren(ren_a[m][k][x]), .ra(ra_a[m][k][x]), .q(q[m][k][x]),
                    .we(we_1[m][k][x]), .wa(wa_1[m][k]), .wd(wd_1[m][k]));
            end
        end
    end

    // ---- command pipeline: stage j holds the command of cycle c in cycle c + 1 + j
    typedef struct packed {
        logic [1:0] rd_map;
        logic [2:0] rmask;
        logic       tile;
        logic [1:0] hl;
        logic       rs_en;
        logic [1:0] rs_map;
        logic [4:0] rs_col;
    } cmd_t;
    cmd_t cmd_p [Q];
    always_ff @(posedge clk) begin : cmd_pipe
        cmd_p[0] <= '{rd_map: rd_map, rmask: rd_rmask, tile: rd_tile, hl: rd_hl, rs_en: rs_en, rs_map: rs_map,
                      rs_col: rs_col};
        for (int j = 1; j < Q; j++) begin : stage
            cmd_p[j] <= cmd_p[j-1];
        end
    end

    // S1 controls (cycle c + Q): window map select per (copy, column), pixel map select per column
    (* keep = "true" *) logic [1:0] msel [3][32];
    (* keep = "true" *) logic [1:0] psel [32];
    always_ff @(posedge clk) begin : s1_ctl
        for (int x = 0; x < 32; x++) begin : col
            for (int k = 0; k < 3; k++) begin : copy
                msel[k][x] <= cmd_p[Q-2].rd_map;
            end
            psel[x] <= cmd_p[Q-2].rs_map;
        end
    end

    // ---- S1: map select (window: every copy and column; pixel: copy 0, every column)
    function automatic logic [127:0] mux3(input logic [1:0] sel, input logic [127:0] a, b, c);
        case (sel)
            2'd0:    return a;
            2'd1:    return b;
            default: return c;
        endcase
    endfunction
    logic [127:0] cq [3][32];
    logic [127:0] pq [32];
    always_ff @(posedge clk) begin : s1
        for (int x = 0; x < 32; x++) begin : col
            for (int k = 0; k < 3; k++) begin : copy
                cq[k][x] <= mux3(msel[k][x], q[0][k][x], q[1][k][x], q[2][k][x]);
            end
            pq[x] <= mux3(psel[x], q[0][0][x], q[1][0][x], q[2][0][x]);
        end
    end

    // S2 controls (cycle c + Q + 1): tile select and mask per (row, window column); column select per channel
    (* keep = "true" *) logic       tsel [3][18];
    (* keep = "true" *) logic       zero [3][18];
    (* keep = "true" *) logic [4:0] pcol [8];
    (* keep = "true" *) logic       pen  [8];
    always_ff @(posedge clk) begin : s2_ctl
        for (int k = 0; k < 3; k++) begin : row
            for (int w = 0; w < 18; w++) begin : wcol
                int mc;                         // map column of window column w
                mc = 16 * int'(cmd_p[Q-1].tile) + w - 1;
                tsel[k][w] <= cmd_p[Q-1].tile;
                zero[k][w] <= !cmd_p[Q-1].rmask[k] || mc < 0 || mc >= (4 << cmd_p[Q-1].hl);
            end
        end
        for (int i = 0; i < 8; i++) begin : chan
            pcol[i] <= cmd_p[Q-1].rs_col;
            pen[i]  <= cmd_p[Q-1].rs_en;
        end
    end

    // ---- S2: window column select + mask, pixel column select
    for (genvar k = 0; k < 3; k++) begin : g_wrow
        for (genvar w = 0; w < 18; w++) begin : g_wcol
            logic [127:0] lo, hi;               // tile 0: map column w - 1; tile 1: map column w + 15
            if (w >= 1) begin : g_lo
                assign lo = cq[k][w-1];
            end else begin : g_lo0
                assign lo = '0;                 // column -1: always masked
            end
            if (w + 15 <= 31) begin : g_hi
                assign hi = cq[k][w+15];
            end else begin : g_hi0
                assign hi = '0;                 // column 32: always masked
            end
            always_ff @(posedge clk) begin : s2
                win16[(k*18 + w)*128 +: 128] <= zero[k][w] ? '0 : (tsel[k][w] ? hi : lo);
            end
        end
    end

    // pixel column select per channel i: a 2:1 tree with constant indices (node n = 1 .. 31 picks between nodes
    // 2n and 2n + 1 by column bit 4 - depth(n); nodes 32 .. 63 are the columns 0 .. 31), no variable array index
    for (genvar i = 0; i < 8; i++) begin : g_pix
        logic [15:0] nd [1:63];
        for (genvar x = 0; x < 32; x++) begin : g_leaf
            assign nd[32 + x] = pq[x][16*i +: 16];
        end
        for (genvar n = 1; n < 32; n++) begin : g_node
            localparam int B = 5 - $clog2(n + 1);       // depth(n) = $clog2(n + 1) - 1; the root uses bit 4
            assign nd[n] = pcol[i][B] ? nd[2*n + 1] : nd[2*n];
        end
        always_ff @(posedge clk) begin : s2
            rs_data[16*i +: 16] <= pen[i] ? nd[1] : 16'd0;
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge clk) begin : chk_maps
        if (rd_en && rs_en && rd_map == rs_map) $error("qf_maps: window and pixel read of the same map %0d", rd_map);
    end
`endif
endmodule

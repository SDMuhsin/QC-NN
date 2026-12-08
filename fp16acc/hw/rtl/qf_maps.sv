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
// Pipeline (command in cycle c), sized for 10 ns with every hard-block pin registered in fabric:
//   c+1             A: read enable / address registers, one per RAM (288; keep: one register per 2 RAMB36
//                   instead of a 192-load net); masked rows and unselected maps disabled here.
//   c+1 .. c+1+RAM_LAT   qf_ram: read register + block RAM output register.
//   c+2+RAM_LAT     S1: per (copy k, pixel column x) the window's map, and per pixel column x of copy 0 the pixel
//                   read's map (a separate register: the two reads may share a column of copy 0, on different
//                   maps); 3:1 x 128 b = 1 LUT6 per bit.
//   c+3+RAM_LAT     S2 = win16 / rs_data registers: per (row k, window column w) the 2:1 tile select (column
//                   w - 1 or w + 15) and the border / row mask (4-input LUT per bit); pixel: 32:1 column select
//                   (LUT6 + MUXF7 / MUXF8) and the enable gate.  FETCH_LAT = 1 + RAM_LAT + 2.
//   The command fields ride a shared pipeline and are re-registered, replicated per consumer group, in the cycle
//   before S1 (map selects per (k, x) and per pixel column) and before S2 (tile / mask per (k, w), column select per channel).
// Write path: W0 port register (cycle c+1), W1 per-(map, copy) replicated enable / address / data registers (cycle
// c+2; data fanout 32 RAMs), RAM write at the end of c+2: WR_LAT = 2.
// Resources [E]: 576 RAMB36; LUT ~12.3 K (S1 window) + 4.1 K (S1 pixel) + 6.9 K (S2 window) + 1.2 K (S2 pixel)
// + ~0.6 K control = ~25 K; FF ~12.3 K + 4.1 K + 6.9 K + 0.1 K + 2.6 K (read registers) + 1.7 K (write) = ~28 K.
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
    if (FETCH_LAT != 3 + RAM_LAT || WR_LAT != 2) begin : g_lat_chk
        $error("qf_maps is built with FETCH_LAT = 3 + RAM_LAT, WR_LAT = 2; qf_mem_pkg differs");
    end

    // ---- A: per-RAM read enable / address registers
    (* keep = "true" *) logic       ren_a [3][3][32];
    (* keep = "true" *) logic [7:0] ra_a  [3][3][32];
    always_ff @(posedge clk) begin : rd_addr
        for (int m = 0; m < 3; m++) begin : map
            for (int k = 0; k < 3; k++) begin : copy
                for (int x = 0; x < 32; x++) begin : col
                    logic hit;
                    hit = (k == 0) && rs_en && rs_map == 2'(m) && rs_col == 5'(x);
                    ren_a[m][k][x] <= (rd_en && rd_map == 2'(m) && rd_rmask[k]) || hit;
                    ra_a[m][k][x]  <= hit ? rs_word : rd_word[k];
                end
            end
        end
    end

    // ---- write path: W0 port register, W1 replicated per (map, copy)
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

    (* keep = "true" *) logic [31:0]  we_1 [3][3];
    (* keep = "true" *) logic [7:0]   wa_1 [3][3];
    (* keep = "true" *) logic [127:0] wd_1 [3][3];
    always_ff @(posedge clk) begin : wr_fan
        for (int m = 0; m < 3; m++) begin : map
            for (int k = 0; k < 3; k++) begin : copy
                for (int x = 0; x < 32; x++) begin : col
                    we_1[m][k][x] <= wv_0 && wm_0 == 2'(m) && wc_0 == 5'(x);
                end
                wa_1[m][k] <= ww_0;
                wd_1[m][k] <= wd_0;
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
    cmd_t cmd_p [RAM_LAT + 1];
    always_ff @(posedge clk) begin : cmd_pipe
        cmd_p[0] <= '{rd_map: rd_map, rmask: rd_rmask, tile: rd_tile, hl: rd_hl, rs_en: rs_en, rs_map: rs_map,
                      rs_col: rs_col};
        for (int j = 1; j <= RAM_LAT; j++) begin : stage
            cmd_p[j] <= cmd_p[j-1];
        end
    end

    // S1 controls (cycle c + 1 + RAM_LAT): window map select per (copy, column), pixel map select per column
    (* keep = "true" *) logic [1:0] msel [3][32];
    (* keep = "true" *) logic [1:0] psel [32];
    always_ff @(posedge clk) begin : s1_ctl
        for (int x = 0; x < 32; x++) begin : col
            for (int k = 0; k < 3; k++) begin : copy
                msel[k][x] <= cmd_p[RAM_LAT-1].rd_map;
            end
            psel[x] <= cmd_p[RAM_LAT-1].rs_map;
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

    // S2 controls (cycle c + 2 + RAM_LAT): tile select and mask per (row, window column); column select per channel
    (* keep = "true" *) logic       tsel [3][18];
    (* keep = "true" *) logic       zero [3][18];
    (* keep = "true" *) logic [4:0] pcol [8];
    (* keep = "true" *) logic       pen  [8];
    always_ff @(posedge clk) begin : s2_ctl
        for (int k = 0; k < 3; k++) begin : row
            for (int w = 0; w < 18; w++) begin : wcol
                int mc;                         // map column of window column w
                mc = 16 * int'(cmd_p[RAM_LAT].tile) + w - 1;
                tsel[k][w] <= cmd_p[RAM_LAT].tile;
                zero[k][w] <= !cmd_p[RAM_LAT].rmask[k] || mc < 0 || mc >= (4 << cmd_p[RAM_LAT].hl);
            end
        end
        for (int i = 0; i < 8; i++) begin : chan
            pcol[i] <= cmd_p[RAM_LAT].rs_col;
            pen[i]  <= cmd_p[RAM_LAT].rs_en;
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

    for (genvar i = 0; i < 8; i++) begin : g_pix
        always_ff @(posedge clk) begin : s2
            rs_data[16*i +: 16] <= pen[i] ? pq[pcol[i]][16*i +: 16] : 16'd0;
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge clk) begin : chk_maps
        if (rd_en && rs_en && rd_map == rs_map) $error("qf_maps: window and pixel read of the same map %0d", rd_map);
    end
`endif
endmodule

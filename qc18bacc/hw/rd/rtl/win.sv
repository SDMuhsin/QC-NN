// win: bit-exact window former + line buffer of one layer engine (rd tree, level 0d).  Takes the previous layer's word stream (win_lb header:
// 32 channels x one bit plane per slice, IW slices per word, raster order) and delivers, to each of the engine's NPE leaf PEs (lpe / lpe_i8), the 288-b patch
// (dataflow.patches) of the (pixel, chunk, plane) its a_sel / a_plane asks for, AHEAD + 1 cycles later (the lpe contract).
//   win_lb   4-row ring of 32-b slices in block RAM, 3 read copies (1 for 1x1)       -> input rows
//   win_fmt  3 x 3 window of 288 FF, patches row by row (chunk, plane, pixel order)    -> patch stream + non-zero flags
//   win_pbuf per PE: 2 banks x row of patches in block RAM, read with the PE's own a_sel -> a_in (no wide mux anywhere)
//   win_mk   (int8 only) plane masks of the next pixel -> mk_* of lpe_i8_chain
// The patch write data reach the PEs through a registered tree, one leaf per group of GRP PEs; the write fields of win_fmt and the (bank, pixel) pointer of
// the read side through registered trees with one leaf per PE (eng_bcast, DONT_TOUCH, three and two stages: each hop spans a part of the PE array only);
// the write enable and address then pass PB_WST registers per patch slice (win_pbuf: each copy reaches one or two block RAMs).
// Engine handshake: `pix_rdy` = the next pixel's patches (and masks) are in place; the engine pulses `start` (the cycle the PEs accept a
// pixel: lpe_chain start, lpe_i8_chain start && ready) only while pix_rdy is high.  Row 0 of the pixel is presented on a_sel 2 cycles
// after `start`, the pointer of the read side is valid in that cycle.  Pixels are started in raster order of the output map.
module win
    import win_pkg::*;
#(
    parameter int K     = 3,
    parameter int S     = 1,
    parameter int W     = 32,
    parameter int H     = 32,
    parameter int NB    = 2,
    parameter int INB   = 1,
    parameter int NPE   = 6,
    parameter int AHEAD = 4,
    parameter int GRP   = 4,                      // PEs per patch-data leaf: a leaf reaches the block RAMs of GRP neighbouring patch buffers
    parameter int WO    = W / S,
    parameter int NC    = (K == 3) ? NB : 1,
    parameter int NP    = INB,
    parameter int IW    = (INB > 1) ? 2 : 1
) (
    input  logic            clk,
    input  logic            rst_n,
    input  logic            in_vld,
    input  logic [32*IW-1:0] in_data,
    output logic            in_rdy,
    input  logic            start,
    output logic            pix_rdy,
    output logic            mk_we,
    output logic [4:0]      mk_addr,
    output logic [7:0]      mk_data,
    input  logic [4:0]      a_sel   [NPE],
    input  logic [2:0]      a_plane [NPE],
    output logic [287:0]    a_in    [NPE]
);
    localparam int NCOPY = (K == 3) ? 3 : 1;
    localparam int LAW   = 2 + lg(W) + lg(NB) + lg(INB / IW);
    localparam int OXB   = lg1(WO);
    localparam int PAW   = 1 + lg(WO) + lg(NC) + lg(NP);
    localparam int PW    = (K == 3) ? 288 : 32 * NB;      // stored patch bits: 1x1 patches hold NB slices, the rest is zero (win_fmt)
    localparam int NG    = (NPE + GRP - 1) / GRP;

    // ---- input ring and patch former
    logic [15:0]    lim, done, pcnt;
    logic [LAW-1:0] ra [NCOPY];
    logic [31:0]    rq [NCOPY];
    logic           rsel;
    win_lb #(.W(W), .NB(NB), .INB(INB), .NCOPY(NCOPY), .IW(IW)) u_lb (.clk, .rst_n, .in_vld, .in_data, .in_rdy, .lim, .done, .ra, .rsel, .rq);

    logic               e_vld [NPE], e_bank [NPE], e_nz, e_last;
    logic [OXB-1:0]     e_ox [NPE];
    logic [lg1(NC)-1:0] e_c [NPE];
    logic [lg1(NP)-1:0] e_b [NPE];
    logic [287:0]       w_patch;
    win_fmt #(.K(K), .S(S), .W(W), .H(H), .NB(NB), .INB(INB), .IW(IW), .NR(NPE)) u_fmt (
        .clk, .rst_n, .done, .pcnt, .lim, .ra, .rsel, .rq, .e_vld, .e_bank, .e_ox, .e_c, .e_b, .w_patch, .e_nz, .e_last);

    // ---- patch write bus: write fields one registered copy per PE (address of PE p: e_addr[p]), data one per PE group (g_pe); complete rows
    logic [PAW-1:0] e_addr [NPE];
    for (genvar p = 0; p < NPE; p++) begin : g_ea
        assign e_addr[p] = PAW'(pack4(int'(e_bank[p]), int'(e_ox[p]), int'(e_c[p]), int'(e_b[p]), lg(WO), lg(NC), lg(NP)));
    end
    // patch data: a registered tree of 2 + PB_WST stages from the window registers (eng_bcast, BAL: one root copy, the fanout per copy spread over the stages
    // down to one copy per group), so it arrives with the slice write enables (PB_WST registers after e_vld, which win_fmt delivers two cycles
    // after w_patch); only the PW stored bits travel
    logic [PW-1:0]  wg_p [NG];
    logic [287:0]   wg_data [NG];
    localparam int PST = 2 + PB_WST;
    eng_bcast #(.W(PW), .NC(NG), .ST(PST), .BAL(1)) u_bc_p (.clk, .d(w_patch[PW-1:0]), .q(wg_p));
    for (genvar g = 0; g < NG; g++) begin : g_wd
        assign wg_data[g] = 288'(wg_p[g]);
    end
    logic           rl1, rl2;
    logic [15:0]    rows_wr;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            rl1 <= 1'b0; rl2 <= 1'b0; rows_wr <= '0;
        end else begin
            rl1 <= e_vld[0] && e_last;
            rl2 <= rl1;
            if (rl2) rows_wr <= rows_wr + 16'd1;
        end
    end

    // ---- pixel pointer: next pixel to start (nx_*), the started pixel (st_*, from the cycle after `start`), the pixel being run (rp_*, one copy
    // per PE: st_* through a two-stage registered tree fed with st_*'s next value, so a start in cycle t shows in t + 2, when its first row is presented)
    logic [OXB-1:0] nx_ox, st_ox;
    logic [15:0]    nx_row;
    logic           st_bank;
    logic [OXB:0]   rp_q [NPE];
    wire  [OXB:0]   st_n = start ? {nx_row[0], nx_ox} : {st_bank, st_ox};
    eng_bcast #(.W(OXB + 1), .NC(NPE), .ST(2)) u_bc_rp (.clk, .d(st_n), .q(rp_q));
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            nx_ox <= '0; nx_row <= '0; pcnt <= '0;
        end else begin
            if (start) begin
                pcnt    <= pcnt + 16'd1;
                if (nx_ox == WO - 1) begin nx_ox <= '0; nx_row <= nx_row + 16'd1; end
                else nx_ox <= nx_ox + 1'b1;
            end
        end
        {st_bank, st_ox} <= st_n;
    end

    wire [15:0] rows_left = rows_wr - nx_row;
    wire        row_ok    = !rows_left[15] && rows_left != 16'd0;
    logic       rdy_r, mk_done;
    always_ff @(posedge clk) rdy_r <= rst_n && !start && row_ok;
    if (INB > 1) begin : g_mk
        win_mk #(.WO(WO), .NC(NC)) u_mk (
            .clk, .rst_n, .w_vld(e_vld[0]), .w_bank(e_bank[0]), .w_ox(e_ox[0]), .w_c(e_c[0]), .w_b(3'(e_b[0])), .w_nz(e_nz), .start,
            .nx_bank(nx_row[0]), .nx_ox, .row_ok, .mk_we, .mk_addr, .mk_data, .done(mk_done));
        assign pix_rdy = mk_done;
    end else begin : g_nomk
        assign mk_we   = 1'b0;
        assign mk_addr = '0;
        assign mk_data = '0;
        assign mk_done = 1'b0;
        assign pix_rdy = rdy_r;
    end

    // ---- per-PE patch buffers
    for (genvar p = 0; p < NPE; p++) begin : g_pe
        localparam int G = p / GRP;
        win_pbuf #(.WO(WO), .NC(NC), .NP(NP), .AHEAD(AHEAD), .PW(PW)) u_pb (
            .clk, .we(e_vld[p]), .waddr(e_addr[p]), .wdata(wg_data[G]), .bank(rp_q[p][OXB]), .ox(rp_q[p][OXB-1:0]),
            .a_sel(a_sel[p]), .a_plane(a_plane[p]), .a_in(a_in[p]));
    end

`ifndef SYNTHESIS
    always @(posedge clk) if (rst_n && start && !pix_rdy) $error("win: start while the next pixel is not ready");
    // write -> read margin: a row counts as stored once its last patch has passed the PB_WST slice registers and is in the buffer RAMs (rows_st);
    // a pixel may start only on a stored row (its first row is read 2 cycles later: that is the margin this checks)
    logic [PB_WST-1:0] st_d;
    logic [15:0]       rows_st;
    always @(posedge clk) begin
        if (!rst_n) begin
            st_d <= '0; rows_st <= '0;
        end else begin
            st_d <= PB_WST'({st_d, e_vld[0] && e_last});
            if (st_d[PB_WST-1]) rows_st <= rows_st + 16'd1;
            if (start && !(rows_st > nx_row)) $error("win: start of row %0d before its patches are in the buffer RAMs (%0d rows stored)", nx_row, rows_st);
        end
    end
`endif
endmodule

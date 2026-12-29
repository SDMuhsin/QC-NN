// rd_blk_cs: conv-shortcut binary block of the chip (b2, b4): c1, sc and c2 engines (rd_bin) and the block's links:
//   in (window stream of the block input map) -> FIFOs DW1 (one per reader) -> c1 and sc;  c1 -> FIFO DW2 -> c2 window input
//   sc per-PE group streams (the sum r) -> rd_regrp (skew FIFO DR per c2 PE) -> c2 rs
// Outputs: c2's ob (the next block's window stream) and c2's per-PE group streams (the next block's residual).
module rd_blk_cs #(
    parameter rd_pkg::bin_t C1  = '0,
    parameter rd_pkg::bin_t SC  = '0,
    parameter rd_pkg::bin_t C2  = '0,
    parameter int           DW1 = 16,
    parameter int           DW2 = 16,
    parameter int           DR  = 16,
    parameter int           RW  = 17
) (
    input  logic            clk,
    input  logic            rst_n   [3],
    input  logic            pg_vld  [3],
    input  logic [31:0]     pg_data [3],
    output logic            pg_rdy  [3],
    output logic            run     [3],
    input  logic            in_vld,
    input  logic [31:0]     in_data,
    output logic            in_rdy,
    output logic            ob_vld,
    output logic [31:0]     ob_data,
    input  logic            ob_rdy,
    output logic            or_vld  [C2.npe],
    output logic [8*RW-1:0] or_data [C2.npe],
    input  logic            or_rdy  [C2.npe],
    output logic            err
);
    localparam int N1 = C1.npe, NS = SC.npe, N2 = C2.npe;
    // block input -> c1 (reader 0) and sc (reader 1); index 0 = c1, 1 = sc, 2 = c2 for the program / reset / run ports
    logic            w_vld [2], w_rdy [2], w_run [2];
    logic [31:0]     w_data [2];
    assign w_run[0] = run[0];
    assign w_run[1] = run[1];
    rd_wlink #(.W(32), .D(DW1), .NO(2)) u_w1 (.clk, .rst_n(rst_n[0]), .i_vld(in_vld), .i_data(in_data), .i_rdy(in_rdy), .o_vld(w_vld), .o_data(w_data),
                                             .o_rdy(w_rdy), .o_run(w_run), .lvl());
    // c1
    logic            c1_rsv [N1], c1_rsr [N1], c1_orv [N1], c1_orr [N1];
    logic [8*RW-1:0] c1_rsd [N1], c1_ord [N1];
    logic            c1_obv, c1_obr, e1, es, e2;
    logic [31:0]     c1_obd;
    for (genvar p = 0; p < N1; p++) begin : g_c1
        assign c1_rsv[p] = 1'b0;
        assign c1_rsd[p] = '0;
        assign c1_orr[p] = 1'b1;
    end
    rd_bin #(.C(C1)) u_c1 (.clk, .rst_n(rst_n[0]), .pg_vld(pg_vld[0]), .pg_data(pg_data[0]), .pg_rdy(pg_rdy[0]), .run(run[0]),
        .in_vld(w_vld[0]), .in_data(w_data[0]), .in_rdy(w_rdy[0]), .rs_vld(c1_rsv), .rs_data(c1_rsd), .rs_rdy(c1_rsr),
        .or_vld(c1_orv), .or_data(c1_ord), .or_rdy(c1_orr), .ob_vld(c1_obv), .ob_data(c1_obd), .ob_rdy(c1_obr), .err(e1));
    // sc
    logic            sc_rsv [NS], sc_rsr [NS], sc_orv [NS], sc_orr [NS];
    logic [8*RW-1:0] sc_rsd [NS], sc_ord [NS];
    for (genvar p = 0; p < NS; p++) begin : g_sc
        assign sc_rsv[p] = 1'b0;
        assign sc_rsd[p] = '0;
    end
    rd_bin #(.C(SC)) u_sc (.clk, .rst_n(rst_n[1]), .pg_vld(pg_vld[1]), .pg_data(pg_data[1]), .pg_rdy(pg_rdy[1]), .run(run[1]),
        .in_vld(w_vld[1]), .in_data(w_data[1]), .in_rdy(w_rdy[1]), .rs_vld(sc_rsv), .rs_data(sc_rsd), .rs_rdy(sc_rsr),
        .or_vld(sc_orv), .or_data(sc_ord), .or_rdy(sc_orr), .ob_vld(), .ob_data(), .ob_rdy(1'b1), .err(es));
    // c2
    logic            c2_vld [1], c2_rdy [1], c2_run [1];
    logic [31:0]     c2_data [1];
    logic            rs_vld [N2], rs_rdy [N2];
    logic [8*RW-1:0] rs_data [N2];
    assign c2_run[0] = run[2];
    rd_wlink #(.W(32), .D(DW2)) u_w2 (.clk, .rst_n(rst_n[2]), .i_vld(c1_obv), .i_data(c1_obd), .i_rdy(c1_obr), .o_vld(c2_vld), .o_data(c2_data),
                                     .o_rdy(c2_rdy), .o_run(c2_run), .lvl());
    rd_regrp #(.NP(NS), .NQ(N2), .W(8 * RW), .PS(SC.ps[8*NS-1:0]), .PN(SC.pn[8*NS-1:0]), .QS(C2.ps[8*N2-1:0]), .QN(C2.pn[8*N2-1:0]), .DQ(DR),
               .LQ(rd_pkg::flat(8 * RW, DR)), .SQ(rd_pkg::fstyle(8 * RW, DR))) u_r (.clk, .rst_n(rst_n[2]), .p_vld(sc_orv), .p_data(sc_ord),
               .p_rdy(sc_orr), .q_vld(rs_vld), .q_data(rs_data), .q_rdy(rs_rdy), .q_lvl());
    rd_bin #(.C(C2)) u_c2 (.clk, .rst_n(rst_n[2]), .pg_vld(pg_vld[2]), .pg_data(pg_data[2]), .pg_rdy(pg_rdy[2]), .run(run[2]),
        .in_vld(c2_vld[0]), .in_data(c2_data[0]), .in_rdy(c2_rdy[0]), .rs_vld, .rs_data, .rs_rdy,
        .or_vld, .or_data, .or_rdy, .ob_vld, .ob_data, .ob_rdy, .err(e2));
    assign err = e1 | es | e2;
endmodule

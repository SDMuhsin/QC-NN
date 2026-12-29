// rd_blk_id: identity-shortcut binary block of the chip (b0, b1, b3, b5, b7): c1 and c2 engines (rd_bin) and the block's links:
//   in (window stream of the block input map) -> FIFO DW1 -> c1 -> FIFO DW2 -> c2 window input
//   rp (the residual: the previous producer's group streams, NP ports, port p = groups PS[p] .. + PN[p] - 1) -> rd_regrp (skew FIFO DR per c2 PE) -> c2 rs
// Outputs: c2's ob (the next block's window stream; none without a threshold) and c2's per-PE group streams (the next residual / the classifier).
module rd_blk_id #(
    parameter rd_pkg::bin_t    C1  = '0,
    parameter rd_pkg::bin_t    C2  = '0,
    parameter int              NP  = 1,
    parameter logic [8*NP-1:0] PS  = '0,
    parameter logic [8*NP-1:0] PN  = '0,
    parameter int              DW1 = 16,
    parameter int              DW2 = 16,
    parameter int              DR  = 16,
    parameter int              RW  = 17
) (
    input  logic            clk,
    input  logic            rst_n   [2],
    input  logic            pg_vld  [2],
    input  logic [31:0]     pg_data [2],
    output logic            pg_rdy  [2],
    output logic            run     [2],
    input  logic            in_vld,
    input  logic [31:0]     in_data,
    output logic            in_rdy,
    input  logic            rp_vld  [NP],
    input  logic [8*RW-1:0] rp_data [NP],
    output logic            rp_rdy  [NP],
    output logic            ob_vld,
    output logic [31:0]     ob_data,
    input  logic            ob_rdy,
    output logic            or_vld  [C2.npe],
    output logic [8*RW-1:0] or_data [C2.npe],
    input  logic            or_rdy  [C2.npe],
    output logic            err
);
    localparam int N1 = C1.npe, N2 = C2.npe;
    // c1
    logic            c1_vld [1], c1_rdy [1], c1_run [1];
    logic [31:0]     c1_data [1];
    logic            c1_rsv [N1], c1_rsr [N1], c1_orv [N1], c1_orr [N1];
    logic [8*RW-1:0] c1_rsd [N1], c1_ord [N1];
    logic            c1_obv, c1_obr, e1, e2;
    logic [31:0]     c1_obd;
    assign c1_run[0] = run[0];
    rd_wlink #(.W(32), .D(DW1)) u_w1 (.clk, .rst_n(rst_n[0]), .i_vld(in_vld), .i_data(in_data), .i_rdy(in_rdy), .o_vld(c1_vld), .o_data(c1_data),
                                     .o_rdy(c1_rdy), .o_run(c1_run), .lvl());
    for (genvar p = 0; p < N1; p++) begin : g_c1
        assign c1_rsv[p] = 1'b0;
        assign c1_rsd[p] = '0;
        assign c1_orr[p] = 1'b1;
    end
    rd_bin #(.C(C1)) u_c1 (.clk, .rst_n(rst_n[0]), .pg_vld(pg_vld[0]), .pg_data(pg_data[0]), .pg_rdy(pg_rdy[0]), .run(run[0]),
        .in_vld(c1_vld[0]), .in_data(c1_data[0]), .in_rdy(c1_rdy[0]), .rs_vld(c1_rsv), .rs_data(c1_rsd), .rs_rdy(c1_rsr),
        .or_vld(c1_orv), .or_data(c1_ord), .or_rdy(c1_orr), .ob_vld(c1_obv), .ob_data(c1_obd), .ob_rdy(c1_obr), .err(e1));
    // c2
    logic            c2_vld [1], c2_rdy [1], c2_run [1];
    logic [31:0]     c2_data [1];
    logic            rs_vld [N2], rs_rdy [N2];
    logic [8*RW-1:0] rs_data [N2];
    assign c2_run[0] = run[1];
    rd_wlink #(.W(32), .D(DW2)) u_w2 (.clk, .rst_n(rst_n[1]), .i_vld(c1_obv), .i_data(c1_obd), .i_rdy(c1_obr), .o_vld(c2_vld), .o_data(c2_data),
                                     .o_rdy(c2_rdy), .o_run(c2_run), .lvl());
    rd_regrp #(.NP(NP), .NQ(N2), .W(8 * RW), .PS(PS), .PN(PN), .QS(C2.ps[8*N2-1:0]), .QN(C2.pn[8*N2-1:0]), .DQ(DR), .LQ(rd_pkg::flat(8 * RW, DR)),
               .SQ(rd_pkg::fstyle(8 * RW, DR))) u_r (.clk, .rst_n(rst_n[1]), .p_vld(rp_vld), .p_data(rp_data), .p_rdy(rp_rdy),
               .q_vld(rs_vld), .q_data(rs_data), .q_rdy(rs_rdy), .q_lvl());
    rd_bin #(.C(C2)) u_c2 (.clk, .rst_n(rst_n[1]), .pg_vld(pg_vld[1]), .pg_data(pg_data[1]), .pg_rdy(pg_rdy[1]), .run(run[1]),
        .in_vld(c2_vld[0]), .in_data(c2_data[0]), .in_rdy(c2_rdy[0]), .rs_vld, .rs_data, .rs_rdy,
        .or_vld, .or_data, .or_rdy, .ob_vld, .ob_data, .ob_rdy, .err(e2));
    assign err = e1 | e2;
endmodule

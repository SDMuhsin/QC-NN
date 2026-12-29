// rd_b6: block 6 of the chip (int8): head stage hm (eng_hm), c1 / sc / c2 int8 engines (eng_i8) and the block's links:
//   rp (b5.c2 per-PE group streams, NP ports, port p = groups PS[p] .. + PN[p] - 1) -> rd_regrp (one whole-map stream, FIFO DH) -> hm
//   hm plane-pair words -> FIFOs DW1 (one per reader) -> c1 and sc;  c1 plane-pair words -> FIFO DW2 -> c2 window input;  sc r groups -> FIFO DR -> c2 rs
// Outputs: c2's ob (32 b binary slices, the window stream of b7.c1) and c2's group stream (y, 8 x 19 b, the residual of b7.c2).
// Index of the program / reset / run ports: 0 hm, 1 c1, 2 sc, 3 c2.
module rd_b6 #(
    parameter rd_pkg::hm_t     HM  = '0,
    parameter rd_pkg::i8_t     C1  = '0,
    parameter rd_pkg::i8_t     SC  = '0,
    parameter rd_pkg::i8_t     C2  = '0,
    parameter int              NP  = 1,
    parameter logic [8*NP-1:0] PS  = '0,
    parameter logic [8*NP-1:0] PN  = '0,
    parameter int              DH  = 16,
    parameter int              DW1 = 16,
    parameter int              DW2 = 16,
    parameter int              DR  = 16,
    parameter int              RWB = 17,
    parameter int              RW  = 19
) (
    input  logic             clk,
    input  logic             rst_n   [4],
    input  logic             pg_vld  [4],
    input  logic [31:0]      pg_data [4],
    output logic             pg_rdy  [4],
    output logic             run     [4],
    input  logic             rp_vld  [NP],
    input  logic [8*RWB-1:0] rp_data [NP],
    output logic             rp_rdy  [NP],
    output logic             ob_vld,
    output logic [31:0]      ob_data,
    input  logic             ob_rdy,
    output logic             or_vld,
    output logic [8*RW-1:0]  or_data,
    input  logic             or_rdy,
    output logic             err
);
    // b5.c2 groups -> one stream -> hm
    logic             h_vld [1], h_rdy [1];
    logic [8*RWB-1:0] h_data [1];
    logic             hm_obv, hm_obr, eh, e1, es, e2;
    logic [63:0]      hm_obd;
    rd_regrp #(.NP(NP), .NQ(1), .W(8 * RWB), .PS(PS), .PN(PN), .QS(8'd0), .QN(8'(HM.ng)), .DQ(DH), .LQ(rd_pkg::flat(8 * RWB, DH)),
               .SQ(rd_pkg::fstyle(8 * RWB, DH))) u_rh (.clk, .rst_n(rst_n[0]), .p_vld(rp_vld), .p_data(rp_data), .p_rdy(rp_rdy),
               .q_vld(h_vld), .q_data(h_data), .q_rdy(h_rdy), .q_lvl());
    eng_hm #(.NG(HM.ng), .NL(HM.nl), .DH(HM.dh), .RW(RWB)) u_hm (.clk, .rst_n(rst_n[0]), .pg_vld(pg_vld[0]), .pg_data(pg_data[0]), .pg_rdy(pg_rdy[0]),
        .run(run[0]), .in_vld(h_vld[0]), .in_data(h_data[0]), .in_rdy(h_rdy[0]), .ob_vld(hm_obv), .ob_data(hm_obd), .ob_rdy(hm_obr), .err(eh));
    // hm -> c1, sc
    logic        w_vld [2], w_rdy [2], w_run [2];
    logic [63:0] w_data [2];
    assign w_run[0] = run[1];
    assign w_run[1] = run[2];
    rd_wlink #(.W(64), .D(DW1), .NO(2)) u_w1 (.clk, .rst_n(rst_n[1]), .i_vld(hm_obv), .i_data(hm_obd), .i_rdy(hm_obr), .o_vld(w_vld), .o_data(w_data),
                                             .o_rdy(w_rdy), .o_run(w_run), .lvl());
    logic            c1_obv, c1_obr, sc_orv, sc_orr;
    logic [63:0]     c1_obd;
    logic [8*RW-1:0] sc_ord;
    eng_i8 #(.KIND(C1.kind), .NPE(C1.npe), .K(C1.k), .S(C1.s), .W(C1.w), .H(C1.h), .NB(C1.nb), .COUT(C1.cout), .NL(C1.nl), .DH(C1.dh), .RW(RW)) u_c1 (
        .clk, .rst_n(rst_n[1]), .pg_vld(pg_vld[1]), .pg_data(pg_data[1]), .pg_rdy(pg_rdy[1]), .run(run[1]), .in_vld(w_vld[0]), .in_data(w_data[0]),
        .in_rdy(w_rdy[0]), .rs_vld(1'b0), .rs_data('0), .rs_rdy(), .ob_vld(c1_obv), .ob_data(c1_obd), .ob_rdy(c1_obr), .or_vld(), .or_data(), .or_rdy(1'b1),
        .err(e1));
    eng_i8 #(.KIND(SC.kind), .NPE(SC.npe), .K(SC.k), .S(SC.s), .W(SC.w), .H(SC.h), .NB(SC.nb), .COUT(SC.cout), .NL(SC.nl), .DH(SC.dh), .RW(RW)) u_sc (
        .clk, .rst_n(rst_n[2]), .pg_vld(pg_vld[2]), .pg_data(pg_data[2]), .pg_rdy(pg_rdy[2]), .run(run[2]), .in_vld(w_vld[1]), .in_data(w_data[1]),
        .in_rdy(w_rdy[1]), .rs_vld(1'b0), .rs_data('0), .rs_rdy(), .ob_vld(), .ob_data(), .ob_rdy(1'b1), .or_vld(sc_orv), .or_data(sc_ord), .or_rdy(sc_orr),
        .err(es));
    // c1 -> c2 window input, sc -> c2 residual
    logic            c2_vld [1], c2_rdy [1], c2_run [1], rs_vld, rs_rdy;
    logic [63:0]     c2_data [1], c2_obd;
    logic [8*RW-1:0] rs_data;
    assign c2_run[0] = run[3];
    rd_wlink #(.W(64), .D(DW2)) u_w2 (.clk, .rst_n(rst_n[3]), .i_vld(c1_obv), .i_data(c1_obd), .i_rdy(c1_obr), .o_vld(c2_vld), .o_data(c2_data),
                                     .o_rdy(c2_rdy), .o_run(c2_run), .lvl());
    rd_fifo #(.W(8 * RW), .D(DR), .L(rd_pkg::flat(8 * RW, DR)), .STYLE(rd_pkg::fstyle(8 * RW, DR))) u_r (.clk, .rst_n(rst_n[3]), .i_vld(sc_orv),
        .i_data(sc_ord), .i_rdy(sc_orr), .o_vld(rs_vld), .o_data(rs_data), .o_rdy(rs_rdy), .lvl());
    eng_i8 #(.KIND(C2.kind), .NPE(C2.npe), .K(C2.k), .S(C2.s), .W(C2.w), .H(C2.h), .NB(C2.nb), .COUT(C2.cout), .NL(C2.nl), .DH(C2.dh), .RW(RW)) u_c2 (
        .clk, .rst_n(rst_n[3]), .pg_vld(pg_vld[3]), .pg_data(pg_data[3]), .pg_rdy(pg_rdy[3]), .run(run[3]), .in_vld(c2_vld[0]), .in_data(c2_data[0]),
        .in_rdy(c2_rdy[0]), .rs_vld, .rs_data, .rs_rdy, .ob_vld, .ob_data(c2_obd), .ob_rdy, .or_vld, .or_data, .or_rdy, .err(e2));
    assign ob_data = c2_obd[31:0];
    assign err = eh | e1 | es | e2;
endmodule

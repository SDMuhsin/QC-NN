// eng_hm: head stage of block 6 (b6.hm, lanes only, no PE): the group stream of the last binary block (sum y of b5.c2, 8 channels x RW b per word, pixel raster order, groups ascending)
// is requantised with ReLU and clamp [0, 127] (rq_lane, OMODE 2) into the int8 map that b6.c1 / b6.sc read: plane-pair words `ob` (eng_out KIND 0, the window input words of an int8 layer).
// It is the lane stage of a PE (eng_bl) fed by the stream instead of a PE: a word is accepted while the input FIFO has room (`in_rdy`), the output stage stalls the slots when the
// plane words cannot go.  Program (eng_pg): LANEP / LANET lane rows per (group, slot), END.
module eng_hm #(
    parameter int NG  = 32,
    parameter int NL  = 8,
    parameter int RW  = 17,
    parameter int DH  = 2,
    parameter bit LP_DIST = rq_pkg::RQ_LP_DIST,     // lane parameter RAMs: 1 distributed, 0 block RAM
    parameter int GWK = (NG > 2) ? $clog2(NG) : 1,
    parameter int NS  = (8 + NL - 1) / NL,
    parameter int SB  = (NS > 1) ? $clog2(NS) : 1,
    parameter int LAW = GWK + SB
) (
    input  logic            clk,
    input  logic            rst_n,
    input  logic            pg_vld,
    input  logic [31:0]     pg_data,
    output logic            pg_rdy,
    output logic            run,
    input  logic            in_vld,
    input  logic [8*RW-1:0] in_data,
    output logic            in_rdy,
    output logic            ob_vld,
    output logic [63:0]     ob_data,
    input  logic            ob_rdy,
    output logic            err
);
    logic             lp_we [1], tp_we [1];
    logic [LAW-1:0]   lp_addr, tp_addr;
    logic [NL*45-1:0] lp_data;
    logic [NL*36-1:0] tp_data;
    eng_pg #(.NPE(1), .NL(NL), .LAW(LAW), .LPW(45), .TPW(36)) u_pg (
        .clk, .rst_n, .pg_vld, .pg_data, .pg_rdy, .run, .cw_we(), .cw_addr(), .cw_data(), .nw_we(), .nw_addr(), .nw_data(), .cfg_rows(), .cfg_c0(), .cfg_mrow(), .cfg_gbase(),
        .cfg_nout(), .cfg_nch(), .cfg_period(), .sw_we(), .sw_addr(), .sw_data(), .lp_we, .lp_addr, .lp_data, .tp_we, .tp_addr, .tp_data);
    logic room;
    assign in_rdy = run && room;
    eng_bl #(.NL(NL), .ACC_W(RW), .RW(RW), .DH(DH), .GWK(GWK), .GWG(GWK), .PXT(1), .OUT(2), .OMODE(2), .LP_DIST(LP_DIST)) u_bl (
        .clk, .rst_n, .cfg_g0('0), .cfg_nout(6'(NG)), .pix_start(1'b0), .ok_start(), .o_vld(in_vld && in_rdy), .o_sum(in_data),
        .lp_we(lp_we[0]), .lp_addr, .lp_data, .tp_we(tp_we[0]), .tp_addr, .tp_data, .rs_vld(1'b0), .rs_data('0), .rs_rdy(), .or_vld(), .or_data(), .or_rdy(1'b1),
        .ob_vld, .ob_data, .ob_rdy, .in_room(room), .by_v(), .by_g(), .by_x(), .by_d(), .err);
endmodule

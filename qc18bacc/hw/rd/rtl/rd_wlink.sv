// rd_wlink: window-stream link of the chip (rd_chip): the `ob` stream of a layer engine -> the `in` stream of NO next engines (NO = 2: the c1 and sc
// passes of a conv-shortcut block read the same map).  A producer word goes into every consumer's D-word FIFO in the same cycle (it is taken when all
// have room); each FIFO drives its consumer under the window former's contract (in_vld only while in_rdy, and only once the consumer runs).
// lvl[k] = words in FIFO k (bench statistic).
module rd_wlink #(
    parameter int W  = 32,
    parameter int D  = 16,
    parameter int NO = 1,
    parameter int AW = $clog2(D)
) (
    input  logic          clk,
    input  logic          rst_n,
    input  logic          i_vld,
    input  logic [W-1:0]  i_data,
    output logic          i_rdy,
    output logic          o_vld  [NO],
    output logic [W-1:0]  o_data [NO],
    input  logic          o_rdy  [NO],
    input  logic          o_run  [NO],
    output logic [AW+2:0] lvl    [NO]
);
    logic f_irdy [NO];
    always_comb begin
        i_rdy = 1'b1;
        for (int k = 0; k < NO; k++) i_rdy &= f_irdy[k];
    end
    for (genvar k = 0; k < NO; k++) begin : g_o
        logic f_vld;
        wire  take = o_rdy[k] && o_run[k];
        rd_fifo #(.W(W), .D(D), .L(rd_pkg::flat(W, D)), .STYLE(rd_pkg::fstyle(W, D))) u_f (.clk, .rst_n, .i_vld(i_vld && i_rdy), .i_data, .i_rdy(f_irdy[k]),
            .o_vld(f_vld), .o_data(o_data[k]), .o_rdy(take), .lvl(lvl[k]));
        assign o_vld[k] = f_vld && take;
    end
endmodule

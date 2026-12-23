// rqw_mac: exact product p = x m of a 20 b signed x and a 31 b unsigned m in two DSP48E2 multipliers (27 x 18 each), latency 4.
//   m = mh 2^17 + ml (ml 17 b, mh 14 b, both read as non-negative 18 b operands); x ml in the first DSP, x mh + (x ml >>> 17) in the second
//   (the post-adder input PCIN >>> 17 of the DSP cascade), the low 17 bits of x ml pass through: p = {x mh + (x ml >>> 17), (x ml)[16:0]}.
// Inputs at cycle n (x, m), p visible after the 4th edge.  Registers per DSP: A / B (A2 / B2 for the second: one more stage to meet the
// first product), M, P.
module rqw_mac #(parameter int XW = 20, MW = 31) (
    input  logic                       clk,
    input  logic signed [XW-1:0]       x,
    input  logic        [MW-1:0]       m,
    output logic signed [XW+MW-1:0]    p
);
    localparam int LW = 17, HW = MW - LW;
    if (XW > 27 || LW > 17 || HW > 17) begin : g_bad
        $error("rqw_mac: XW <= 27, MW <= 34 required");
    end
    logic signed [26:0]       a1, a2;
    logic signed [17:0]       bl1, bh1, bh2;
    logic signed [44:0]       ml, mh;
    logic signed [47:0]       p1;
    logic signed [XW+MW-LW-1:0] ph;
    logic        [LW-1:0]     pl;
    always_ff @(posedge clk) begin
        a1  <= 27'(x);
        bl1 <= {1'b0, m[LW-1:0]};
        bh1 <= 18'(m[MW-1:LW]);
        a2  <= a1;
        bh2 <= bh1;
        ml  <= a1 * bl1;
        p1  <= 48'(ml);
        mh  <= a2 * bh2;
`ifdef RQW_MUT_CARRY
        ph  <= (XW+MW-LW)'(mh);                                     // seeded fault: no carry from the low product
`else
        ph  <= (XW+MW-LW)'(mh + (p1 >>> LW));
`endif
        pl  <= p1[LW-1:0];
    end
    assign p = {ph, pl};
endmodule

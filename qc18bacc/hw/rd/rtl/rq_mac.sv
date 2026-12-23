// rq_mac: p = x * m + 0 as one DSP48E2 multiply-add, input / multiplier / output registers all in the DSP
// (AREG = BREG = CREG = MREG = PREG = 1).  Latency 3: x, m at cycle n -> p after the third edge.
//   multiplier 27 x 18:  A = m[26:0] read as signed 27 b, B = x (XW <= 18 b signed).
//   m has up to 28 b (unsigned): m = A_signed + k 2^27 with k = m[27] + m[26] in {0, 1, 2}; the correction k x 2^27 enters
//   the post-multiplier adder through the C port (x or 2 x, no multiplier, no carry chain): p = x A + C = x m exactly.
//   MW <= 26: A = m zero-extended, no correction.
module rq_mac #(parameter int XW = 16, MW = 28) (
    input  logic                 clk,
    input  logic signed [XW-1:0] x,
    input  logic        [MW-1:0] m,
    output logic signed [47:0]   p
);
    if (MW > 28 || XW > 18) begin : g_bad
        $error("rq_mac: MW <= 28 and XW <= 18 required");
    end
    logic signed [26:0] a, a1;
    logic        [1:0]  k, k1;
    if (MW <= 26) begin : g_a0
        assign a = 27'(m);
        assign k = '0;
    end else begin : g_a1
        assign a = m[26:0];
        assign k = 2'(m[26]) + ((MW > 27) ? 2'(m[MW-1]) : 2'd0);
    end
    logic signed [17:0] b1;
    logic signed [XW-1:0] x1;
    logic signed [47:0] c1;
    logic signed [44:0] m2;
    always_ff @(posedge clk) begin
        a1 <= a;
        b1 <= 18'(x);
        x1 <= x;                                    // fabric copy: the C operand is formed one cycle after A / B
        k1 <= k;
`ifdef RQ_MUT_COR
        c1 <= 48'sd0;                               // seeded fault: no correction for m bits above 26
`else
        c1 <= (k1 == 2'd2) ? (48'(x1) <<< 28) : (k1 == 2'd1) ? (48'(x1) <<< 27) : 48'sd0;
`endif
        m2 <= a1 * b1;
        p  <= 48'(m2) + c1;
    end
endmodule

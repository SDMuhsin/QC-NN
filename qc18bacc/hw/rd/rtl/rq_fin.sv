// rq_fin: output mode and threshold compare of the lane (bit-level control signals, one LUT per output bit).
//   omode 0 (sat):  y = sat(s, +-32767), b = y > t         omode 1 (r): y = s (17 b, |s| < 2^16), b = 0
//   omode 2 (u8):   y = clamp(s, 0, 127), b = 0            (omode 3 behaves as 2)
// s is 19 b signed.  sat: hi = s >= 2^15, lo = s <= -2^15; u8: neg = s < 0, over = s >= 128.
// The compare uses the unsaturated low 16 b of s when neither bound is hit, and the constants +-32767 otherwise.
module rq_fin #(parameter int TW = 16) (
    input  logic signed [18:0]    s,
    input  logic        [1:0]     omode,
    input  logic signed [TW-1:0]  t,
    output logic signed [16:0]    y,
    output logic                  b
);
    logic m0, m2, hi, lo, neg, over, f1, f0, gt;
    always_comb begin
        m0   = (omode == 2'd0);
        m2   = omode[1];
        neg  = s[18];
        hi   = !s[18] && (|s[17:15]);
        lo   = s[18] && (!(&s[17:15]) || (s[14:0] == 15'd0));
`ifdef RQ_MUT_SAT
        hi   = 1'b0;                                             // seeded fault: no upper saturation
        lo   = 1'b0;
`endif
        over = !s[18] && (|s[17:7]);
        f1   = (m0 && hi) || (m2 && over);                       // force the low bits to 1
        f0   = (m0 && lo && !hi) || (m2 && neg);                 // force the low bits to 0
        y[6:1]  = f1 ? 6'h3f : f0 ? 6'h00 : s[6:1];
        y[0]    = f1 || (m0 && lo) || (!f0 && s[0]);             // sat low bound -32767 = ...0001
        for (int i = 7; i < 15; i++)
            y[i] = m2 ? 1'b0 : (m0 && hi) ? 1'b1 : (m0 && lo) ? 1'b0 : s[i];
        y[15]   = m2 ? 1'b0 : (m0 && hi) ? 1'b0 : (m0 && lo) ? 1'b1 : s[15];
        y[16]   = m2 ? 1'b0 : m0 ? y[15] : s[16];
        gt   = hi ? (t != 16'sh7fff) : lo ? (t == -16'sh8000) : ($signed(s[15:0]) > t);
`ifdef RQ_MUT_CMP
        gt   = hi ? (t != 16'sh7fff) : lo ? (t == -16'sh8000) : ($signed(s[15:0]) >= t);   // seeded fault: >= instead of >
`endif
        b    = m0 && gt;
    end
endmodule

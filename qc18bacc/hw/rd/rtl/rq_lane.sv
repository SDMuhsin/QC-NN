// rq_lane: requant lane of the clean-sheet accelerator B, one output per cycle, one DSP48E2.  Bit-exact to the p2 golden's
// fused lane (qc18bacc.golden_p2.IntBin2 requant; hw/rtl/qb_lane_f.sv is the earlier ASIC-style realisation of the same function):
//   x  = bias + (sgn ? -acc : acc)                        (16 b, modular: the sum fits 16 b signed, compiler contract)
//   y  = (x m + 2^(s'-1)) >> s',  s' = 17 + sel           (m <= 28 b unsigned, sel 4 b)
//   rs = residual by rmode (rq_res);  s = y + h + rs
//   omode 0: y_o = sat(s, +-32767), b_o = y_o > t;  1: y_o = s (17 b);  2: y_o = clamp(s, 0, 127)
// Contract vs qb_lane_f (all met by every lane-export row of the p2 programs, checked by tb_rq):
//   - no input ReLU port and no per-channel pre-clamp (lo / hi): the only ReLU row (b6.hm) has omode 2, h = 0, rmode 0, where
//     relu(x) m >= 0 gives the same clamp [0, 127] as the unrectified x; the pre-clamp is output-invariant on the p2 domains;
//   - |y| < 2^17 (window 19 b), omode 1: |s| < 2^16.
// Timing (rq_pkg): early fields at cycle n (acc, sgn, bias, m, vld), late fields at cycle n + 3, result after the 6th edge.
// rst_n: synchronous, clears the valid pipeline only; the data path is not gated.
module rq_lane #(
    parameter int AW = 20, BW = 16, XW = 16, MW = 28, TW = 16
) (
    input  logic                 clk, rst_n, vld,
    input  logic signed [AW-1:0] acc,                 // cycle n; bits above XW are not used (modular sum)
    input  logic                 sgn,                 // 1: negate the accumulator (sign of the channel gain)
    input  logic signed [BW-1:0] bias,
    input  logic        [MW-1:0] m,
    input  logic        [3:0]    sel,                 // cycle n + 2
    input  logic signed [15:0]   h,
    input  logic signed [16:0]   sv,                  // stream entry: r (conv-shortcut block) or s_in (identity block)
    input  logic        [1:0]    rmode, omode,
    input  logic signed [TW-1:0] t,
    output logic                 vld_o,
    output logic signed [16:0]   y_o,
    output logic                 b_o
);
    // cycle n: x
    logic signed [XW-1:0] x;
    always_comb begin
`ifdef RQ_MUT_SGN
        x = XW'(bias) + XW'(acc);                           // seeded fault: gain sign ignored
`else
        x = sgn ? XW'(bias) - XW'(acc) : XW'(bias) + XW'(acc);
`endif
    end
    // cycles n .. n + 2: exact product in the DSP (latency 3); cycle n + 3: P in a fabric register (pq), so no logic follows the DSP output
    logic signed [47:0] p, pq;
    rq_mac #(XW, MW) u_mac (.clk, .x, .m, .p);
    // cycle n + 3: late fields -> registers aligned with pq
    logic signed [16:0] rsc, rs4;
    logic signed [15:0] h4;
    logic        [3:0]  sel4;
    logic        [1:0]  om4;
    logic signed [TW-1:0] t4;
    logic       v;
    rq_res u_res (.sv, .rmode, .rs(rsc));
    // cycle n + 4: window shift, h + rs + rounding
    logic signed [18:0] sc, s5;
    logic        [1:0]  om5;
    logic signed [TW-1:0] t5;
    rq_win u_win (.p(pq), .sel(sel4), .h(h4), .rs(rs4), .s(sc));
    // cycle n + 5: output mode, compare
    logic signed [16:0] yc;
    logic               bc;
    rq_fin #(TW) u_fin (.s(s5), .omode(om5), .t(t5), .y(yc), .b(bc));
    logic [3:0] vd;
    always_ff @(posedge clk) begin
        vd    <= {vd[2:0], rst_n & vld};                    // early valid, delayed with the DSP and pq
        pq    <= p;
        rs4   <= rsc; h4 <= h; sel4 <= sel; om4 <= omode; t4 <= t;
        s5    <= sc;  om5 <= om4; t5 <= t4;
        v     <= rst_n & vd[3];
        {vld_o, y_o, b_o} <= {rst_n & v, yc, bc};
    end
endmodule

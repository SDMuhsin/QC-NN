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
// Timing (rq_pkg): early fields at cycle n (acc, sgn, bias, m, vld), late fields at cycle n + RQ_LATE, result after the RQ_LAT-th edge.
// Pipeline: x and m in fabric registers in front of the DSP (cycle n + 1, no logic before the DSP ports), the product in the DSP (latency 3),
// P in a fabric register (pq, cycle n + RQ_LATE + 1, with the late fields), the window and the sum in two stages (rq_win), output mode and compare.
// rst_n: synchronous, clears the valid pipeline only; the data path is not gated.
module rq_lane
    import rq_pkg::*;
#(
    parameter int AW = 20, BW = 16, XW = 16, MW = 28, TW = 16
) (
    input  logic                 clk, rst_n, vld,
    input  logic signed [AW-1:0] acc,                 // cycle n; bits above XW are not used (modular sum)
    input  logic                 sgn,                 // 1: negate the accumulator (sign of the channel gain)
    input  logic signed [BW-1:0] bias,
    input  logic        [MW-1:0] m,
    input  logic        [3:0]    sel,                 // cycle n + RQ_LATE
    input  logic signed [15:0]   h,
    input  logic signed [16:0]   sv,                  // stream entry: r (conv-shortcut block) or s_in (identity block)
    input  logic        [1:0]    rmode, omode,
    input  logic signed [TW-1:0] t,
    output logic                 vld_o,
    output logic signed [16:0]   y_o,
    output logic                 b_o
);
    localparam int MACL = 3;                                // rq_mac latency
    localparam int WINL = 2;                                // rq_win latency
    if (RQ_LATE != 1 + MACL || RQ_LAT != RQ_LATE + 2 + WINL) begin : g_bad
        $error("rq_lane: rq_pkg RQ_LATE / RQ_LAT do not match the pipeline");
    end
    // cycle n: x
    logic signed [XW-1:0] x;
    (* dont_touch = "true" *) logic signed [XW-1:0] xq;     // stays a slice register: the input adder never feeds the DSP B port (B1 / B2 absorption)
    logic        [MW-1:0] mq;
    always_comb begin
`ifdef RQ_MUT_SGN
        x = XW'(bias) + XW'(acc);                           // seeded fault: gain sign ignored
`else
        x = sgn ? XW'(bias) - XW'(acc) : XW'(bias) + XW'(acc);
`endif
    end
    // cycle n + 1: x, m registered; product in the DSP after three more edges (p in cycle n + RQ_LATE); cycle n + RQ_LATE + 1: P in a fabric register (pq)
    logic signed [47:0] p, pq;
    rq_mac #(XW, MW) u_mac (.clk, .x(xq), .m(mq), .p);
    // cycle n + RQ_LATE: late fields -> registers aligned with pq
    logic signed [16:0] rsc, rsq;
    logic signed [15:0] hq;
    logic        [3:0]  selq;
    (* shreg_extract = "no" *) logic        [1:0]  om [WINL + 1];      // flip-flops: tt feeds the compare of rq_fin
    (* shreg_extract = "no" *) logic signed [TW-1:0] tt [WINL + 1];
    rq_res u_res (.sv, .rmode, .rs(rsc));
    // cycles n + RQ_LATE + 1 .. + 2: window shift, h + rs + rounding (s in cycle n + RQ_LAT - 1)
    logic signed [18:0] s;
    rq_win u_win (.clk, .p(pq), .sel(selq), .h(hq), .rs(rsq), .s);
    // cycle n + RQ_LAT - 1: output mode, compare
    logic signed [16:0] yc;
    logic               bc;
    rq_fin #(TW) u_fin (.s, .omode(om[WINL]), .t(tt[WINL]), .y(yc), .b(bc));
    logic [RQ_LAT-3:0] vd;
    logic              v;
    always_ff @(posedge clk) begin
        xq    <= x; mq <= m;
        vd    <= {vd[RQ_LAT-4:0], rst_n & vld};             // early valid, delayed with the DSP, pq and the window stages
        pq    <= p;
        rsq   <= rsc; hq <= h; selq <= sel; om[0] <= omode; tt[0] <= t;
        for (int k = 1; k <= WINL; k++) begin om[k] <= om[k-1]; tt[k] <= tt[k-1]; end
        v     <= rst_n & vd[RQ_LAT-3];
        {vld_o, y_o, b_o} <= {rst_n & v, yc, bc};
    end
endmodule

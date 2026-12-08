// qf_lane: output lane of one channel: the folded BatchNorm scale and bias, the residual add and the one rounding of
// a stored binary16 activation (fp16acc.arith: lane; reference fp16acc.oracle.lane):
//   T = acc gm + ((h + fx(r)) << gs)  as an exact integer;  y = RNE16sat(T 2^-(24 + gs)),  sat = the saturation.
// Exact for every acc (52-b signed), gm (18-b signed, any value), h (32-b signed), r (any 16-b pattern, E = 31 read
// as E = 30 by qf_fx), gs 0..40.  gs 41..63 (never produced) is read as gs = 40: y = lane(acc, gm, 40, h, r, relu).
// Widths: |acc gm| <= 2^68 (70 b); |h + fx(r)| < 2^31 + 2^40 (42 b); |T| < 2^81 + 2^68 (83 b).
// Pipeline (an input every cycle; latency qf_pkg::qf_lane_lat() = 12 edges from the input register to y / y_vld):
//   1   input registers (acc / gm: the DSP A / B registers)   |  gs, h, r, relu
//   2   DSP M                                                  |  fx(r) (qf_fx, ~3 LUT levels); gs -> min(gs, 40)
//   3   DSP P                                                  |  s = h + fx(r) (one 42-b carry chain)
//   4   P = acc gm (44-b fabric add)                           |  s << gs (83-b log shifter, 3 LUT levels)
//   5   T = P + (s << gs) (one 83-b carry chain)
//   6..12  qf_lane_rne (|T|, >> gs, lzc, normalise, round bit, round add, format)
// Only y_vld is reset (synchronous rst_n clears the valid pipeline); the datapath has no reset.
// Resources per lane [E]: 2 DSP48E2 (A/B, M, P registers inside), ~1100 LUT (qf_fx ~100, s 42, s << gs ~250, P 44,
// T 83, rne ~590), ~36 CARRY8, ~820 fabric FF (incl. the 12-b valid pipeline), no BRAM / URAM / LUTRAM / SRL.
module qf_lane (
    input  logic               clk,
    input  logic               rst_n,
    input  logic               vld,
    input  logic signed [51:0] acc,
    input  logic signed [17:0] gm,
    input  logic [5:0]         gs,
    input  logic signed [31:0] h,
    input  logic [15:0]        r,
    input  logic               relu,
    output logic               y_vld,
    output logic [15:0]        y,
    output logic               sat
);
    import qf_pkg::*;
    localparam int LAT = qf_lane_lat();
    localparam logic [5:0] GS_MAX = 6'd40;

    // product path: stages 1..4
    logic signed [69:0] p4;
    qf_lane_mul u_mul (.clk, .acc, .gm, .p(p4));

    // stage 1: input registers
    logic [5:0]         gs1;
    logic signed [31:0] h1;
    logic [15:0]        r1;
    logic               relu1;
    always_ff @(posedge clk) begin : s1
        gs1   <= gs;
        h1    <= h;
        r1    <= r;
        relu1 <= relu;
    end

    // stage 2: fx(r), clamp gs
    logic               fs;
    logic [39:0]        fm;
    logic               fs2, relu2;
    logic [39:0]        fm2;
    logic [5:0]         gs2;
    logic signed [31:0] h2;
    qf_fx u_fx (.h(r1), .sgn(fs), .mag(fm));
    always_ff @(posedge clk) begin : s2
        fs2   <= fs;
        fm2   <= fm;
        gs2   <= (gs1 > GS_MAX) ? GS_MAX : gs1;
        h2    <= h1;
        relu2 <= relu1;
    end

    // stage 3: s = h + fx(r)  (conditional negate folded into the add: carry-in = sign)
    logic signed [41:0] s3;
    logic [5:0]         gs3;
    logic               relu3;
    always_ff @(posedge clk) begin : s3_add
        s3    <= {{10{h2[31]}}, h2} + ({2'b00, fm2} ^ {42{fs2}}) + {41'd0, fs2};
        gs3   <= gs2;
        relu3 <= relu2;
    end

    // stage 4: s << gs
    logic signed [82:0] ss4;
    logic [5:0]         gs4;
    logic               relu4;
    always_ff @(posedge clk) begin : s4
        ss4   <= {{41{s3[41]}}, s3} << gs3;
        gs4   <= gs3;
        relu4 <= relu3;
    end

    // stage 5: T
    logic signed [82:0] t5;
    logic [5:0]         gs5;
    logic               relu5;
    always_ff @(posedge clk) begin : s5
        t5    <= {{13{p4[69]}}, p4} + ss4;
        gs5   <= gs4;
        relu5 <= relu4;
    end

    // stages 6..12: rounding
    qf_lane_rne u_rne (.clk, .t(t5), .gs(gs5), .relu(relu5), .y, .sat);

    // valid pipeline: the only reset
    logic [LAT-1:0] vq;
    always_ff @(posedge clk) begin : valid
        if (!rst_n) vq <= '0;
        else        vq <= {vq[LAT-2:0], vld};
    end
    assign y_vld = vq[LAT-1];
endmodule

// qf_lane_rne: the one rounding of the lane, y = RNE16sat(t 2^-(24 + gs)) (fp16acc.arith: rne16sat).
//   t   exact 83-b signed integer, gs 0..40 (the caller clamps), relu as in the lane.
//   y   binary16, round to nearest, ties to even, subnormals included; a rounded magnitude above 65504 gives 0x7BFF
//       and sat = 1 (never inf); zero is +0; relu: t < 0 gives +0; else sign-magnitude, never -0.  sat is the
//       saturation of the magnitude, also when relu then writes +0 (as in the golden model).
// Datapath on the magnitude |t| (sign-magnitude rounding is symmetric), units 2^-24 after the shift:
//   stage 1  neg = t < 0, mag = |t| (one carry chain); msk[i] = (i <= gs - 2): the sticky mask of the shift
//   stage 2  {qm, g} = {mag, 0} >> gs (qm = floor(|t| 2^-gs), g = the first bit shifted out); st = OR of the bits
//            below g (mag & msk)
//   stage 3  ovf = qm >= 2^40 (value >= 65536: saturates); q = qm[39:0]; sh = min(lzc(q), 29): q has its msb at
//            39 - sh, the quantum is 2^sp with sp = 29 - sh (sp = 0: the subnormal quantum)
//   stage 4  n = {q, g, st} << sh: n[41:31] = m (11-b significand), n[30] = round bit, n[29:0] = sticky bits
//   stage 5  inc = round & (sticky | m[0])  (ties to even)
//   stage 6  bits = sp 1024 + m + inc  (15-b add; a carry of m into 2048 steps the exponent field);
//            sat = ovf | bits > 0x7BFF  (bits <= 0x7C00, so bits > 0x7BFF <=> bits[14:10] = 31)
//   stage 7  y = sign / relu / saturation formatting
// Latency 7, no reset (datapath only).  Each stage is at most ~3 LUT levels or one carry chain.
// Resources [E]: ~590 LUT (|t| 83, mask 39, >> gs ~250, sticky / ovf / lzc ~45, << sh ~125, round + format ~45),
// 13 CARRY8 (|t|, the 15-b round add), ~375 FF.
module qf_lane_rne (
    input  logic               clk,
    input  logic signed [82:0] t,
    input  logic [5:0]         gs,
    input  logic               relu,
    output logic [15:0]        y,
    output logic               sat
);
    // leading-zero count of a 29-b word, 29 for zero
    function automatic logic [4:0] lzc29(input logic [28:0] x);
        logic [4:0] n;
        n = 5'd29;
        for (int i = 0; i < 29; i++) begin : scan
            if (x[i]) n = 5'(28 - i);
        end
        return n;
    endfunction

    // stage 1: magnitude, sticky mask
    logic        neg1, relu1;
    logic [5:0]  gs1;
    logic [82:0] mag1;
    logic [38:0] msk1;
    always_ff @(posedge clk) begin : s1
        neg1  <= t[82];
        mag1  <= (t ^ {83{t[82]}}) + {82'd0, t[82]};
        gs1   <= gs;
        relu1 <= relu;
        for (int i = 0; i < 39; i++) begin : mask
            msk1[i] <= (7'(i) + 7'd2 <= {1'b0, gs});
        end
    end

    // stage 2: >> gs with the round bit and sticky
    logic        neg2, relu2, st2;
    logic [83:0] z2;
    always_ff @(posedge clk) begin : s2
        z2    <= {mag1, 1'b0} >> gs1;
        st2   <= |(mag1[38:0] & msk1);
        neg2  <= neg1;
        relu2 <= relu1;
    end

    // stage 3: overflow, normalising shift amount
    logic        neg3, relu3, ovf3, g3, st3;
    logic [39:0] q3;
    logic [4:0]  sh3;
    always_ff @(posedge clk) begin : s3
        ovf3  <= |z2[83:41];
        q3    <= z2[40:1];
        g3    <= z2[0];
        st3   <= st2;
        sh3   <= lzc29(z2[40:12]);
        neg3  <= neg2;
        relu3 <= relu2;
    end

    // stage 4: normalise
    logic        neg4, relu4, ovf4;
    logic [41:0] n4;
    logic [4:0]  sp4;
    always_ff @(posedge clk) begin : s4
        n4    <= {q3, g3, st3} << sh3;
        sp4   <= 5'd29 - sh3;
        ovf4  <= ovf3;
        neg4  <= neg3;
        relu4 <= relu3;
    end

    // stage 5: round increment (ties to even)
    logic        neg5, relu5, ovf5, inc5;
    logic [10:0] m5;
    logic [4:0]  sp5;
    always_ff @(posedge clk) begin : s5
        m5    <= n4[41:31];
        inc5  <= n4[30] & ((|n4[29:0]) | n4[31]);
        sp5   <= sp4;
        ovf5  <= ovf4;
        neg5  <= neg4;
        relu5 <= relu4;
    end

    // stage 6: rounded pattern and saturation
    logic        neg6, relu6, sat6;
    logic [14:0] b6, sum5;
    assign sum5 = {sp5, 10'd0} + {4'd0, m5} + {14'd0, inc5};
    always_ff @(posedge clk) begin : s6
        b6    <= sum5;
        sat6  <= ovf5 | (sum5[14:10] == 5'h1F);
        neg6  <= neg5;
        relu6 <= relu5;
    end

    // stage 7: output format
    logic [14:0] v6;
    assign v6 = sat6 ? 15'h7BFF : b6;
    always_ff @(posedge clk) begin : s7
        y   <= (!neg6) ? {1'b0, v6} : ((relu6 || v6 == 15'd0) ? 16'h0000 : {1'b1, v6});
        sat <= sat6;
    end
endmodule

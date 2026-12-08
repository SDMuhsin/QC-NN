// qf_lane_mul: P = acc * gm exactly (52-b x 18-b signed -> 70-b signed; |P| <= 2^68 needs 70 b) in two DSP48E2
// slices and one fabric add.
//   acc = a1 2^26 + a0,  a0 = acc[25:0] (unsigned, zero-extended to 27 b),  a1 = acc[51:26] (signed, 26 b);
//   both fit the DSP's 27-b signed A port, gm its 18-b B port; p0 = a0 gm (45-b signed), p1 = a1 gm (44-b signed).
//   P[25:0] = p0[25:0],  P[69:26] = p1 + (p0 >>> 26)   (|p1| <= 2^42, |P >>> 26| < 2^43: 44 b each)
// Each partial product carries exactly the registers the DSP has (A/B, M, P), so inference packs a product and its
// three registers into one slice; the 44-b add after the P register is one carry chain.
// Latency 4: edge 1 A/B, edge 2 M, edge 3 P, edge 4 the sum (p).  No reset (datapath only).
// Resources [E]: 2 DSP48E2, ~44 LUT + 6 CARRY8 (the add), ~70 FF.
module qf_lane_mul (
    input  logic               clk,
    input  logic signed [51:0] acc,
    input  logic signed [17:0] gm,
    output logic signed [69:0] p
);
    logic signed [26:0] a0_r;            // DSP A registers
    logic signed [25:0] a1_r;
    logic signed [17:0] b0_r, b1_r;      // DSP B registers (one per slice)
    logic signed [44:0] m0_r, p0_r;      // DSP M / P registers, low half
    logic signed [43:0] m1_r, p1_r;      // DSP M / P registers, high half

    always_ff @(posedge clk) begin : dsp
        a0_r <= {1'b0, acc[25:0]};
        a1_r <= acc[51:26];
        b0_r <= gm;
        b1_r <= gm;
        m0_r <= a0_r * b0_r;
        m1_r <= a1_r * b1_r;
        p0_r <= m0_r;
        p1_r <= m1_r;
    end

    always_ff @(posedge clk) begin : sum
        p[25:0]  <= p0_r[25:0];
        p[69:26] <= p1_r + {{25{p0_r[44]}}, p0_r[44:26]};
    end
endmodule

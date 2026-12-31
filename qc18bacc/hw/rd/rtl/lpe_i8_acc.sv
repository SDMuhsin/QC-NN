// lpe_i8_acc: plane-weighted accumulation of the int8 leaf PE, one DSP48E2 per lane (lpe_i8_dsp; 8 lanes, ACC_W-b signed results).
// Item (row, plane k) with popcount pt (unsigned, 0 .. 2 KB) and the row's N_neg nn:  s = pt - nn  (= sum of the row, dataflow.pe_array
// s = u - nneg),  acc += s * w_k with w_k = 2^k (k < 7) and w_7 = -2^7 (two's-complement sign plane).  A skipped (all-zero) item has
// s = 0, so the sum over the executed items is the exact M x; a dummy item has w = 0.  The DSP does all of it: pre-adder D + A (A = -nn),
// multiplier by the weight, accumulate with P, or load of the carry (C) at the first item of a lead-out segment.  No LUT for shift, sign,
// accumulation or merge; the only fabric is the weight decode, the opmode and the capture registers.
// Pipeline from the cycle c the item's popcount is on `pt` (see lpe_i8_dsp): the opmode and C of the item are presented in c + 2, P holds the
// item's accumulated value in c + 4; the segment sum is on P in the cycle after the segment's last item has been accumulated and is captured
// into o_sum (normal segment, incl. lead-out after the merge) or into part_sum (lead-in segment) with part_vld.
// DSP control inputs come from fabric registers of their own lane (DONT_TOUCH, next to the DSP): A (-nn, NW + 1 b sign-extended in the wiring),
// B (the plane weight, 9 b sign-extended) and the varying OPMODE bits are each registered one cycle before the DSP takes them, copied without
// logic from a decoded copy per half of the lanes (DONT_TOUCH) one stage earlier still (-nn and the weight decoded from nn_e, plane_e, dummy_e,
// which enter in cycle c - 2, held in c - 1; the opmode decoded from v / first / cm, held in stage 1), and so are the capture enables (half copies
// in stage 3): the 8 DSPs of a PE spread over several DSP columns, so each register drives at most 4 lanes, only the half copies' hop crosses the
// PE, and the decode logic exists once per half.
// Carry handshake (one lead-in sum per pixel, see lpe_i8): part_vld is set by the capture and cleared by part_ack, which the consumer gives
// when it ISSUES its lead-out item (not when it reads the sum), so the valid of a pixel can never be mistaken for the next pixel's.  The sum is
// read (`carry_rd`, the cycle C is presented) DLY + 2 cycles after the issue and must not be overwritten before: the next capture is >= 3 cycles
// after the read because every PE of a chain starts a pixel in the same cycle (lpe_i8_chain) and a start needs the last item of every PE issued.
// MERGE = 0 removes the carry path (PEs without a lead-out).
module lpe_i8_acc #(
    parameter int ACC_W = 19,
    parameter int PW    = 7,
    parameter int NW    = 7,
    parameter int PAW   = 6,
    parameter bit MERGE = 1'b1
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic [8*PW-1:0]     pt,
    input  logic [NW-1:0]       nn_e,                   // cycle c - 2: N_neg of the item's row
    input  logic [2:0]          plane_e,                // cycle c - 2: the item's plane
    input  logic                dummy_e,                // cycle c - 2: dummy item (weight 0)
    input  logic                v, seg_first, seg_last, cm, lead,
    input  logic [PAW-1:0]      seg,
    input  logic [8*ACC_W-1:0]  carry_in,
    output logic                carry_rd,
    output logic                o_vld,
    output logic [PAW-1:0]      o_seg,
    output logic [8*ACC_W-1:0]  o_sum,
    input  logic                part_ack,
    output logic                part_vld,
    output logic [8*ACC_W-1:0]  part_sum
);
    function automatic logic signed [8:0] weight(input logic [2:0] k, input logic dmy);
        weight = dmy ? 9'sd0 : (k == 3'd7 ? -9'sd128 : (9'sd1 << k));
    endfunction

    // ---- control, one register per DSP stage (stage 1 = c + 1, 2 = c + 2: opmode / C, 3 = c + 3: ALU)
    logic           v1, v2, first1, first2, last1, last2, cm1, cm2, lead1, lead2;
    logic [PAW-1:0] seg1, seg2, seg3, f_seg;
    always_ff @(posedge clk) begin
        first1 <= seg_first; last1 <= seg_last; cm1 <= cm; lead1 <= lead; seg1 <= seg;
        first2 <= first1;    last2 <= last1;    cm2 <= cm1; lead2 <= lead1; seg2 <= seg1;
        seg3   <= seg2;
        f_seg  <= seg3;
        if (!rst_n) begin
            v1 <= 1'b0; v2 <= 1'b0;
        end else begin
            v1 <= v; v2 <= v1;
        end
    end
    assign carry_rd = MERGE && v2 && first2 && cm2;

    // ---- decoded lane-half copies (DONT_TOUCH, lanes 4 h .. 4 h + 3): -nn and the plane weight (cycle c - 1), the opmode of the item (stage 1) and
    // the capture enables of the segment sum on P (stage 3: lead-in -> part_sum, else o_sum).  Opmode (OPMODE = {W, Z, Y, X}; Z: 010 P (hold /
    // accumulate), 000 zero (first item), 011 C (first item with the carry); X = Y = 01 (M) for a valid item, 00 to hold):  {zz, zc, m} with zz = Z
    // is 000, zc = Z[0], m = X[0] = Y[0]; all-zero registers (power-up) = hold
    wire op_ld = MERGE && seg_first && cm;                      // carry_rd of the item two stages later
    wire op_v  = rst_n && v;
    logic signed [NW:0] an_h [2];
    logic signed [8:0]  wl_h [2];
    logic [2:0]         op_h [2];
    logic               cp_h [2], co_h [2];
    for (genvar h = 0; h < 2; h++) begin : g_h
        (* dont_touch = "true" *) logic signed [NW:0] an_r;
        (* dont_touch = "true" *) logic signed [8:0]  wl_r;
        (* dont_touch = "true" *) logic [2:0]         op_r;
        (* dont_touch = "true" *) logic               cp_r, co_r;
        always_ff @(posedge clk) begin
            an_r <= -$signed({1'b0, nn_e});
            wl_r <= weight(plane_e, dummy_e);
            op_r <= {op_v && seg_first && !op_ld, op_v && seg_first && op_ld, op_v};
            cp_r <= rst_n && v2 && last2 && lead2;
            co_r <= rst_n && v2 && last2 && !lead2;
        end
        assign an_h[h] = an_r; assign wl_h[h] = wl_r; assign op_h[h] = op_r; assign cp_h[h] = cp_r; assign co_h[h] = co_r;
    end
    // capture enables, copied from the half copies, one DONT_TOUCH copy per DSP lane (ACC_W capture registers each)
    (* dont_touch = "true" *) logic [7:0] cap_p, cap_o;
    always_ff @(posedge clk)
        for (int i = 0; i < 8; i++) begin
            cap_p[i] <= cp_h[i / 4];
            cap_o[i] <= co_h[i / 4];
        end

    // ---- datapath: 8 DSP48E2, each with its own A / B / opmode registers (copies of its half's).  Only P[ACC_W-1:0] is used and the ALU adds
    // modulo 2^48, so P[ACC_W-1:0] depends on C[ACC_W-1:0] only: the carry enters zero-extended, each part_sum bit of the previous PE drives one
    // C pin (a sign extension would put the sign bit on 48 - ACC_W + 1 C pins of a DSP in another column)
    logic [47:0]        p [8];
    logic [8*ACC_W-1:0] p_w;
    for (genvar i = 0; i < 8; i++) begin : g_lane
        (* dont_touch = "true" *) logic signed [NW:0] an;       // -nn
        (* dont_touch = "true" *) logic signed [8:0]  wl;       // plane weight
        (* dont_touch = "true" *) logic [2:0]         op;       // {zz, zc, m}
        always_ff @(posedge clk) begin
            an <= an_h[i / 4];
            wl <= wl_h[i / 4];
            op <= op_h[i / 4];
        end
        lpe_i8_dsp u_dsp (
            .clk, .d(27'(pt[PW*i +: PW])), .a(30'(an)), .b(18'(wl)),
            .c(48'(carry_in[ACC_W*i +: ACC_W])), .opmode({2'b00, 1'b0, !op[2], op[1], 1'b0, op[0], 1'b0, op[0]}), .p(p[i]));
        assign p_w[ACC_W*i +: ACC_W] = p[i][ACC_W-1:0];
    end

    // ---- segment sum capture
    always_ff @(posedge clk) begin
        for (int i = 0; i < 8; i++) begin
            if (cap_p[i]) part_sum[ACC_W*i +: ACC_W] <= p_w[ACC_W*i +: ACC_W];
            if (cap_o[i]) o_sum[ACC_W*i +: ACC_W]    <= p_w[ACC_W*i +: ACC_W];
        end
        o_seg <= f_seg;
        if (!rst_n) begin
            o_vld <= 1'b0; part_vld <= 1'b0;
        end else begin
            o_vld    <= cap_o[0];
            part_vld <= cap_p[0] || (part_vld && !part_ack);
        end
    end
endmodule

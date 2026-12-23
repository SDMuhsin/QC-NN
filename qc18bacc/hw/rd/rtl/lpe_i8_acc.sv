// lpe_i8_acc: plane-weighted accumulation of the int8 leaf PE, one DSP48E2-shaped datapath per lane (8 lanes, ACC_W-b signed).
// Item (row, plane k) with popcount pt (unsigned, 0 .. 2 KB) and the row's N_neg nn:  s = pt - nn  (= sum of the row, dataflow.pe_array
// s = u - nneg),  acc += s * w_k with w_k = 2^k (k < 7) and w_7 = -2^7 (two's-complement sign plane).  A skipped (all-zero) item has
// s = 0, so the sum over the executed items is the exact M x; a dummy item has w = 0.  Mapping: pre-adder D - A (pt, nn), 8 x 9 b
// multiplier (weight = the shift), 48-b accumulator P (ACC_W b kept) with the Z mux {0, C, P}: first item of a segment loads 0, or
// carry_in (the next PE's lead-in sum) at the first item of the lead-out segment, else P.  No LUT for shift, sign or add.
// Pipeline from the cycle the item's popcount is on `pt`: ad (pre-adder) +1, m (product) +2, p (accumulator) +3; the segment sum is on
// p one cycle after the last item's update and is captured into o_sum (normal segment, incl. lead-out after the merge) or into
// part_sum (lead-in segment, part_vld until the previous PE acknowledges with part_ack).  carry_ack pulses in the cycle the carry
// is used.  MERGE = 0 removes the carry path (PEs without a lead-out).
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
    input  logic [NW-1:0]       nn,
    input  logic                v, seg_first, seg_last, cm, lead, dummy,
    input  logic [2:0]          plane,
    input  logic [PAW-1:0]      seg,
    input  logic [8*ACC_W-1:0]  carry_in,
    output logic                carry_ack,
    output logic                o_vld,
    output logic [PAW-1:0]      o_seg,
    output logic [8*ACC_W-1:0]  o_sum,
    input  logic                part_ack,
    output logic                part_vld,
    output logic [8*ACC_W-1:0]  part_sum
);
    localparam int AW = (PW > NW ? PW : NW) + 1;       // pre-adder result width

    function automatic logic signed [8:0] weight(input logic [2:0] k, input logic dmy);
        weight = dmy ? 9'sd0 : (k == 3'd7 ? -9'sd128 : (9'sd1 << k));
    endfunction

    logic signed [AW-1:0]       ad [8];
    logic signed [AW+8:0]       m  [8];
    logic signed [ACC_W-1:0]    p  [8];
    logic signed [8:0]          w1;
    logic                       v1, first1, last1, cm1, lead1, v2, first2, last2, cm2, lead2, f_v, f_lead;
    logic [PAW-1:0]             seg1, seg2, f_seg;

    logic [8*ACC_W-1:0]         p_w;
    always_comb for (int i = 0; i < 8; i++) p_w[ACC_W*i +: ACC_W] = p[i];
    assign carry_ack = MERGE && v2 && first2 && cm2;

    always_ff @(posedge clk) begin
        // stage 1: pre-adder
        for (int i = 0; i < 8; i++)
            ad[i] <= $signed({1'b0, pt[PW*i +: PW]}) - $signed({1'b0, nn});
        w1 <= weight(plane, dummy);
        first1 <= seg_first; last1 <= seg_last; cm1 <= cm; lead1 <= lead; seg1 <= seg;
        // stage 2: multiplier
        for (int i = 0; i < 8; i++) m[i] <= ad[i] * w1;
        first2 <= first1; last2 <= last1; cm2 <= cm1; lead2 <= lead1; seg2 <= seg1;
        // stage 3: accumulator
        if (v2)
            for (int i = 0; i < 8; i++)
                p[i] <= (first2 ? (MERGE && cm2 ? $signed(carry_in[ACC_W*i +: ACC_W]) : '0) : p[i]) + ACC_W'(m[i]);
        f_lead <= lead2;
        f_seg  <= seg2;
        // stage 4: segment sum on p
        if (f_v && f_lead) part_sum <= p_w;
        if (f_v && !f_lead) o_sum <= p_w;
        o_seg <= f_seg;
        if (!rst_n) begin
            v1 <= 1'b0; v2 <= 1'b0; f_v <= 1'b0; o_vld <= 1'b0; part_vld <= 1'b0;
        end else begin
            v1       <= v;
            v2       <= v1;
            f_v      <= v2 && last2;
            o_vld    <= f_v && !f_lead;
            part_vld <= (f_v && f_lead) || (part_vld && !part_ack);
        end
    end

endmodule

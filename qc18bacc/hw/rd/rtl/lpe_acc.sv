// lpe_acc: accumulate, cross-PE merge and threshold compare of one leaf PE (8 lanes, ACC_W-b signed two's complement).
// Per row (v): acc_i <= (seg_first ? (ofs_en ? ofs : 0) : acc_i) + pt_i, with pt_i the popcount of the row (unsigned) and
// ofs = -N_neg of the group (pr word), so that the sum of a finished group is exactly  sum_{rows} (u_i - nneg_row).
// The row after a segment end (F cycle) holds the segment sum in acc:
//   lead-in end (emit)  : part_sum <= acc, part_vld (the previous PE adds it as its carry_in)
//   other ends          : tot_i <= acc_i + (mrg ? carry_in_i : 0)  (the lead-out end adds the next PE's part_sum)
// then (G cycle) o_sum <= tot, o_bit_i <= (tot_i >= thr_i) ^ inv_i, o_vld, o_seg.  part_sum holds until the next emit.
// carry_in must be the part_sum of the next PE of the chain (its lead-in emit of the same pixel is visible >= 1 cycle before
// this PE's F cycle because ROWS >= NCH, see lpe_seq); MERGE = 0 removes the carry adder (PEs that never have a lead-out).
// The accumulate controls come one cycle early (v_e, seg_first_e, ofs_en_e: v, seg_first, ofs_en of the next cycle) and are registered here in one
// DONT_TOUCH copy per lane (ACC_W loads each, next to the lane), so no control register drives the enables and adder inputs of all 8 lanes.
module lpe_acc #(
    parameter int ACC_W = 11,
    parameter int PW    = 7,
    parameter int PAW   = 6,
    parameter bit MERGE = 1'b1
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic [8*PW-1:0]     pt,
    input  logic                v_e, seg_first_e, ofs_en_e,
    input  logic                v, seg_last, lead, mrg,
    input  logic [PAW-1:0]      seg,
    input  logic [9*ACC_W+7:0]  pr,
    input  logic [8*ACC_W-1:0]  carry_in,
    output logic                o_vld,
    output logic [PAW-1:0]      o_seg,
    output logic [7:0]          o_bit,
    output logic [8*ACC_W-1:0]  o_sum,
    output logic                part_vld,
    output logic [8*ACC_W-1:0]  part_sum
);
    wire [ACC_W-1:0] ofs = pr[8*ACC_W+8 +: ACC_W];
    wire [7:0]       inv = pr[8*ACC_W +: 8];

    logic [ACC_W-1:0] acc [8];
    logic             f_v, f_emit, g_v;
    logic [PAW-1:0]   f_seg, g_seg;
    logic [8*ACC_W-1:0] f_thr, g_thr, tot;
    logic [7:0]       f_inv, g_inv;

    (* dont_touch = "true" *) logic [7:0] a_v, a_f, a_o;            // per-lane copies of v, seg_first, ofs_en
    always_ff @(posedge clk) begin
        a_v <= {8{rst_n && v_e}};
        a_f <= {8{seg_first_e}};
        a_o <= {8{ofs_en_e}};
        for (int i = 0; i < 8; i++)
            if (a_v[i]) acc[i] <= (a_f[i] ? (a_o[i] ? ofs : '0) : acc[i]) + ACC_W'(pt[PW*i +: PW]);
        if (!rst_n) begin f_v <= 1'b0; g_v <= 1'b0; part_vld <= 1'b0; o_vld <= 1'b0; end
        else begin
            f_v      <= v && seg_last;
            g_v      <= f_v && !f_emit;
            part_vld <= f_v && f_emit;
            o_vld    <= g_v;
        end
        // F stage: the segment sum is in acc
        f_emit <= lead;
        f_seg  <= seg;
        f_thr  <= pr[0 +: 8*ACC_W];
        f_inv  <= inv;
        for (int i = 0; i < 8; i++) begin
            if (f_v && f_emit) part_sum[ACC_W*i +: ACC_W] <= acc[i];
        end
    end
    // F stage: the segment total, with the merge flag in one DONT_TOUCH copy per lane (ACC_W loads each) only where the carry adder exists
    if (MERGE) begin : g_mrg
        (* dont_touch = "true" *) logic [7:0] f_mrg;
        always_ff @(posedge clk) begin
            f_mrg <= {8{mrg}};
            for (int i = 0; i < 8; i++) tot[ACC_W*i +: ACC_W] <= acc[i] + (f_mrg[i] ? carry_in[ACC_W*i +: ACC_W] : '0);
        end
    end else begin : g_nomrg
        always_ff @(posedge clk)
            for (int i = 0; i < 8; i++) tot[ACC_W*i +: ACC_W] <= acc[i];
    end
    always_ff @(posedge clk) begin
        // G stage: compare
        g_seg <= f_seg;
        g_thr <= f_thr;
        g_inv <= f_inv;
        o_seg <= g_seg;
        o_sum <= tot;
        for (int i = 0; i < 8; i++)
            o_bit[i] <= ($signed(tot[ACC_W*i +: ACC_W]) >= $signed(g_thr[ACC_W*i +: ACC_W])) ^ g_inv[i];
    end
endmodule

// lpe: bit-exact binary leaf PE of the layer-pipeline accelerator (rd tree, level 0a).  One PE = 8 output channels (lanes) x
// one code row (KB = 36 bytes = 72 terms per lane = 576 select slots) per cycle; 1-bit activations.
//
// Semantics (golden: qc18bacc.compile.dataflow.pe_array / program.py; PE code layout qc18bacc.compile.pe_code):
//   a code row = KB 10-b codes {k1[2:0], t1[1:0], k2[2:0], t2[1:0]} (trit 01 = +1, 11 = -1, 00 = 0); activation chunk a = KB bytes
//   (288 bits); term (k, t) adds t * a[8 j + (i + k) mod 8] to lane i.  x = t0 & (a ^ t1), u_i = popcount(x),
//   N_neg = #(t = -1) of the row (same for the 8 lanes).  A group of 8 output channels over NCH chunks yields
//     sum_i = sum_{chunk} (u_i - N_neg)  =  sum_chunk u_i + ofs,   ofs = -sum_chunk N_neg  (per group, in the segment table),
//   raw layer sum (acc = M x); the PPU input is sgn * sum.  Compare outputs: bit_i = (sgn_i * sum_i >= T_i), stored as
//   (sum_i >= thr_i) ^ inv_i with thr = T, inv = 0 (sgn +1) or thr = 1 - T, inv = 1 (sgn -1), thr clamped to the ACC_W range.
//   The PE accumulates over the real code depth of its layer (NCH = 1 .. 31, not a fixed 16) and over any row count (cfg);
//   the exporter checks every layer's worst-case |sum| against ACC_W.
//
// Work split and partial-sum merge (the cross-PE merge of the rd0 checker note):  a layer has U = (cout / 8) x NCH units, unit
//   u = group * NCH + chunk.  n PEs take consecutive blocks of ROWS = ceil(U / n) units (rdpipe model), PE p owns [r0, r0 + ROWS).
//   A group is cut at a PE boundary (e.g. b6.c2, 1,024 units on 21 PEs; any layer whose n does not divide cout / 8).  Rule: the
//   PE that holds chunk 0 of the group finishes it.  The PE that holds the group's later chunks (its first segment, a lead-in)
//   emits the raw segment sum on part_sum (no offset); the previous PE of the chain adds it as carry_in at its last segment end
//   (lead-out) before the compare.  Valid whenever ROWS >= NCH, so a group is cut at most once per PE end and the lead-in
//   sum is ready ROWS - h >= 1 cycles before it is read (h = lead-in rows).  All PEs of an engine get `start` in the same cycle.
//   Cost: per PE one ACC_W-b 2-input adder per lane (8 x ACC_W LUT + carry) + 8 x ACC_W hold flops + 6 b control; wires: one
//   8 x ACC_W-b bus between neighbouring PEs, once per pixel; no stall, no extra cycles, no extra memory.  MERGE = 0 for PEs
//   that never have a lead-out drops the adder.  This is also the interface of a layer-engine collector: per pixel it sees
//   o_vld with o_seg (segment index; the group of segment s is known from the program) and raw sums + compare bits.
//
// Interface timing (cycle t0 = row j of the pixel presented on a_sel, one cycle after `start`):
//   a_sel = chunk of row j (registered) at t0; the engine's window mux delivers that chunk on a_in at t0 + AHEAD + 1;
//   BRAM address of row j at t0 + AHEAD (two registers per code RAM slice from row_d[AHEAD - 2]), code_q at t0 + AHEAD + 2, select regs +3, popcount +4, lane sum +5, acc visible +6,
//   then F: tot +7, G: o_* +8 (from the BRAM address cycle), counted from the last row of a segment.  Latency is free; AHEAD = window mux pipeline.
// Program load (static during a run): ld_* writes code rows (BRAM; ld_code one cycle after ld_we / ld_addr, lpe_cmem), pl_* writes segment words
// (LUTRAM, layout of lpe_pmem);
//   cfg_rows / cfg_nch / cfg_c0 = ROWS, NCH, r0 mod NCH.
module lpe #(
    parameter int KB    = 36,
    parameter int ACC_W = 11,        // signed sum width: final |sum| < 2^(ACC_W-1) - 1 (E6_s0 worst case 733; dense NCH 16 would be 1152)
    parameter int DEPTH = 512,       // code rows (BRAM); ROWS <= DEPTH
    parameter int PDEPTH = 64,       // segments per pixel run
    parameter int AHEAD = 4,
    parameter bit MERGE = 1'b1,
    parameter int AW    = $clog2(DEPTH),
    parameter int PAW   = $clog2(PDEPTH),
    parameter int RW    = AW + 1,
    parameter int CHW   = 5,
    parameter int PRW   = 9*ACC_W + 8
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic                ld_we,
    input  logic [AW-1:0]       ld_addr,
    input  logic [KB*10-1:0]    ld_code,
    input  logic                pl_we,
    input  logic [PAW-1:0]      pl_addr,
    input  logic [PRW-1:0]      pl_data,
    input  logic [RW-1:0]       cfg_rows,
    input  logic [CHW-1:0]      cfg_nch,
    input  logic [CHW-1:0]      cfg_c0,
    input  logic                start,
    output logic [CHW-1:0]      a_sel,
    input  logic [KB*8-1:0]     a_in,
    input  logic [8*ACC_W-1:0]  carry_in,
    output logic                o_vld,
    output logic [PAW-1:0]      o_seg,
    output logic [7:0]          o_bit,
    output logic [8*ACC_W-1:0]  o_sum,
    output logic                part_vld,
    output logic [8*ACC_W-1:0]  part_sum
);
    localparam int PW  = $clog2(2*KB + 1);
    localparam int DLY = AHEAD + 5;                     // t0 -> accumulate stage
    if (AHEAD < 3) begin : g_bad_ahead
        $error("lpe: AHEAD >= 3 required (the code RAM address leaves row_d[AHEAD - 2], a register)");
    end

    // ---- sequencer and control delay line (ctl[k] is the row control k cycles after t0)
    logic           s_v, s_first, s_last, s_ofs, s_lead, s_mrg;
    logic [RW-1:0]  s_row;
    logic [PAW-1:0] s_seg;
    lpe_seq #(.RW(RW), .CHW(CHW), .PAW(PAW)) u_seq (
        .clk, .rst_n, .start, .cfg_rows, .cfg_nch, .cfg_c0, .v(s_v), .row(s_row), .chunk(a_sel),
        .seg_first(s_first), .seg_last(s_last), .ofs_en(s_ofs), .lead(s_lead), .mrg(s_mrg), .seg(s_seg));

    logic [RW-1:0]  row_d [AHEAD];
    logic [5:0]     ctl   [DLY+1];
    logic [PAW-1:0] seg_d [DLY+1];
    always_comb begin
        row_d[0] = s_row;
        ctl[0]   = {s_v, s_first, s_last, s_ofs, s_lead, s_mrg};
        seg_d[0] = s_seg;
    end
    always_ff @(posedge clk) begin
        for (int k = 1; k < AHEAD; k++) row_d[k] <= row_d[k-1];
        for (int k = 1; k <= DLY; k++) begin
            ctl[k][4:0] <= ctl[k-1][4:0];
            ctl[k][5]   <= rst_n && ctl[k-1][5];
            seg_d[k]    <= seg_d[k-1];
        end
    end

    // ---- memories, select + popcount, accumulate / merge / compare
    logic [KB*10-1:0]  code_q;
    logic [PRW-1:0]    pr_q;
    logic [8*PW-1:0]   pt;
    lpe_cmem #(.KB(KB), .DEPTH(DEPTH)) u_cmem (
        .clk, .we(ld_we), .waddr(ld_addr), .wdata(ld_code), .addr_e(row_d[AHEAD-2][AW-1:0]), .code_q);
    lpe_pmem #(.PRW(PRW), .DEPTH(PDEPTH)) u_pmem (
        .clk, .we(pl_we), .waddr(pl_addr), .wdata(pl_data), .addr(seg_d[DLY-1]), .pr_q);
    lpe_sel #(.KB(KB)) u_sel (.clk, .a_in, .code_q, .pt);
    lpe_acc #(.ACC_W(ACC_W), .PW(PW), .PAW(PAW), .MERGE(MERGE)) u_acc (
        .clk, .rst_n, .pt, .v_e(ctl[DLY-1][5]), .seg_first_e(ctl[DLY-1][4]), .ofs_en_e(ctl[DLY-1][2]), .v(ctl[DLY][5]), .seg_last(ctl[DLY][3]),
        .lead(ctl[DLY][1]), .mrg(ctl[DLY][0]), .seg(seg_d[DLY]), .pr(pr_q), .carry_in,
        .o_vld, .o_seg, .o_bit, .o_sum, .part_vld, .part_sum);
endmodule

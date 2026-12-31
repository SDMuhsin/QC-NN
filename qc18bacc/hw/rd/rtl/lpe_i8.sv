// lpe_i8: bit-exact int8 leaf PE of the layer-pipeline accelerator (rd tree, level 0b; block 6 of E6: b6.c1, b6.sc, b6.c2).  Shares the code
// memory (lpe_cmem), select + popcount (lpe_sel) and the row / segment / lead-in structure of the binary leaf lpe (read its header for
// the work split and the cross-PE merge); what differs:
//   planes   : the activations are int8 maps stored as 8 bit planes (plane 7 = two's-complement sign).  The PE runs every code row once
//              per executed plane of its chunk (lpe_i8_seq, one (row, plane) item per cycle, planes ascending); the engine returns the
//              288-b patch of plane `a_plane` of chunk `a_sel` on a_in as for lpe.  A plane whose 288-b patch is all zero is skipped
//              (mask table, written by the engine); an empty chunk costs one dummy cycle.
//   sum      : per item  s = popcount - N_neg(row)  (N_neg per code row from a small table, nl_*), then acc += s * (+-2^plane) in a
//              DSP-shaped datapath (lpe_i8_acc): the plane shift, the sign plane and the wide accumulation cost no LUT.
//   no PPU   : no threshold / compare.  The output is the raw layer sum M x of a complete group (acc of dataflow.pe_array; the PPU input
//              is sgn * M x, applied by the requant lane), 8 lanes x ACC_W b, o_seg = segment index inside the pixel run.
//   merge    : a group cut at the PE boundary is finished by the PE holding its chunk 0: the next PE emits the raw lead-in sum on
//              part_sum / part_vld, the lead-out segment of this PE starts from it (DSP carry load, no adder) at its first item and
//              waits for carry_vld at row cfg_mrow if the sum is not there yet; carry_ack (= the cycle that item is issued) clears
//              the next PE's valid, the sum itself is read DLY + 2 cycles later.  Safe at any pixel period: all PEs of a layer start
//              a pixel in the same cycle and only after every PE issued its last item (lpe_i8_chain), so the next pixel's lead-in sum
//              (>= DLY + 6 cycles after that start) arrives after the read (<= DLY + 2 after the last issue); the `carry_vld while a
//              taken sum is unread` assertion below checks that margin.
//   group slot: the last item of every output segment is issued only while `room` is high and pulses `resv` when it is (lpe_i8_seq): the engine's
//              group buffer (eng_col) hands out one slot per resv, so a PE can never produce a group that has no place to go.
// Interface timing: as lpe: t0 = cycle an item is presented on a_sel / a_plane (registered); a_in arrives t0 + AHEAD + 1.  Accumulated
// segment sum on o_sum DLY + 5 cycles after the segment's last item (t0 of that item + DLY + 5).
module lpe_i8 #(
    parameter int KB    = 36,
    parameter int ACC_W = 19,       // signed sum width: final |sum| <= 143,098 over ALL int8 inputs for E6_s0 block 6 (2^18 = 262,144)
    parameter int DEPTH = 64,       // code rows (BRAM) and N_neg rows, ROWS < DEPTH
    parameter int PAW   = 6,        // segments per pixel run <= 2^PAW
    parameter int AHEAD = 4,
    parameter bit MERGE = 1'b1,
    parameter int AW    = $clog2(DEPTH),
    parameter int CHW   = 5,
    parameter int NW    = 7         // N_neg per row <= 2 KB
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic                ld_we,
    input  logic [AW-1:0]       ld_addr,
    input  logic [KB*10-1:0]    ld_code,          // one cycle after ld_we / ld_addr (lpe_cmem)
    input  logic                nl_we,
    input  logic [AW-1:0]       nl_addr,
    input  logic [NW-1:0]       nl_nneg,
    input  logic [AW-1:0]       cfg_rows,
    input  logic [CHW-1:0]      cfg_nch,
    input  logic [CHW-1:0]      cfg_c0,
    input  logic [AW-1:0]       cfg_mrow,
    input  logic                mk_we,
    input  logic [CHW-1:0]      mk_addr,
    input  logic [8:0]          mk_data,         // {at most one plane, plane mask} (lpe_i8_seq)
    input  logic                start,
    output logic                ready,
    output logic [CHW-1:0]      a_sel,
    output logic [2:0]          a_plane,
    input  logic [KB*8-1:0]     a_in,
    input  logic [8*ACC_W-1:0]  carry_in,
    input  logic                carry_vld,
    output logic                carry_ack,
    input  logic                room,
    output logic                resv,
    output logic                o_vld,
    output logic [PAW-1:0]      o_seg,
    output logic [8*ACC_W-1:0]  o_sum,
    input  logic                part_ack,
    output logic                part_vld,
    output logic [8*ACC_W-1:0]  part_sum
);
    localparam int PW  = $clog2(2*KB + 1);
    localparam int DLY = AHEAD + 5;                     // t0 -> the cycle the item's popcount is on pt
    localparam int CAST = 3;                            // code RAM read address registers per slice (lpe_cmem AST): the PE -> block RAM hop is split in two
    if (AHEAD < CAST + 1) begin : g_bad_ahead
        $error("lpe_i8: AHEAD >= CAST + 1 required (the code RAM address leaves row_d[AHEAD - CAST], a register)");
    end

    logic           s_v, s_dummy, s_first, s_last, s_lead, s_cm, s_take, carry_rd;
    logic [AW-1:0]  s_row;
    logic [2:0]     s_plane;
    logic [PAW-1:0] s_seg;
    lpe_i8_seq #(.RW(AW), .CHW(CHW), .PAW(PAW)) u_seq (
        .clk, .rst_n, .start, .ready, .cfg_rows, .cfg_nch, .cfg_c0, .cfg_mrow, .mk_we, .mk_addr, .mk_data, .carry_vld, .room, .take(s_take), .resv,
        .v(s_v), .row(s_row), .chunk(a_sel), .plane(s_plane), .dummy(s_dummy), .seg_first(s_first), .seg_last(s_last),
        .lead(s_lead), .cm(s_cm), .seg(s_seg));
    assign a_plane   = s_plane;
    assign carry_ack = s_take;

    logic [AW-1:0]  row_d [DLY];
    logic [5:0]     ctl   [DLY+1];
    logic [2:0]     pl_d  [DLY+1];
    logic [PAW-1:0] seg_d [DLY+1];
    always_comb begin
        row_d[0] = s_row;
        ctl[0]   = {s_v, s_dummy, s_first, s_last, s_lead, s_cm};
        pl_d[0]  = s_plane;
        seg_d[0] = s_seg;
    end
    always_ff @(posedge clk) begin
        for (int k = 1; k < DLY; k++) row_d[k] <= row_d[k-1];
        for (int k = 1; k <= DLY; k++) begin
            ctl[k][4:0] <= ctl[k-1][4:0];
            ctl[k][5]   <= rst_n && ctl[k-1][5];
            pl_d[k]     <= pl_d[k-1];
            seg_d[k]    <= seg_d[k-1];
        end
    end

    logic [KB*10-1:0]  code_q;
    logic [NW-1:0]     nn_q;
    logic [8*PW-1:0]   pt;
    lpe_cmem #(.KB(KB), .DEPTH(DEPTH), .AST(CAST)) u_cmem (
        .clk, .we(ld_we), .waddr(ld_addr), .wdata(ld_code), .addr_e(row_d[AHEAD-CAST]), .code_q);
    lpe_pmem #(.PRW(NW), .DEPTH(DEPTH)) u_nmem (
        .clk, .we(nl_we), .waddr(nl_addr), .wdata(nl_nneg), .addr(row_d[DLY-3]), .pr_q(nn_q));    // N_neg two cycles before pt (lpe_i8_acc: half copies, then the DSP A register)
    lpe_sel #(.KB(KB)) u_sel (.clk, .a_in, .code_q, .pt);
    lpe_i8_acc #(.ACC_W(ACC_W), .PW(PW), .NW(NW), .PAW(PAW), .MERGE(MERGE)) u_acc (
        .clk, .rst_n, .pt, .nn_e(nn_q), .plane_e(pl_d[DLY-2]), .dummy_e(ctl[DLY-2][4]), .v(ctl[DLY][5]), .seg_first(ctl[DLY][3]), .seg_last(ctl[DLY][2]),
        .lead(ctl[DLY][1]), .cm(ctl[DLY][0]), .seg(seg_d[DLY]), .carry_in, .carry_rd,
        .o_vld, .o_seg, .o_sum, .part_ack, .part_vld, .part_sum);

`ifndef SYNTHESIS
    // carry margin: from the issue of the lead-out item (carry_ack) to the read of the sum (carry_rd) the next PE must not capture a new
    // lead-in sum (it would show as carry_vld going high); see the header.
    logic carry_pend;
    always @(posedge clk) begin
        if (!rst_n) carry_pend <= 1'b0;
        else begin
            if (s_take) carry_pend <= 1'b1;
            else if (carry_rd) carry_pend <= 1'b0;
            if (carry_pend && carry_vld) $error("lpe_i8: next PE's lead-in sum captured before the taken sum was read (carry margin violated)");
        end
    end
`endif
endmodule

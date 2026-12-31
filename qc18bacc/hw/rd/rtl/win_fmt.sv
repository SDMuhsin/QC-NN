// win_fmt: patch former of the window former (win).  Produces, ROW BY ROW of the output map, every 288-b patch (dataflow.patches layout:
// bit 32 tap + ch, tap = 3 ky + kx, ch = channel of the chunk; 1x1: tap = 32-channel slice t of the pixel, slices >= NB zero) of
// every (output pixel, chunk c, plane b), one patch per emit cycle, from the line-buffer ring (win_lb).  Order inside a row: c, b, then
// the pixels along the row, so that a 3 x 3 window of 32-b slices (288 FF) just shifts one column per read and no wide mux exists.
// Per (c, b) run, 3x3: reads j = 0 .. RC - 1 of the columns j - 1 (column -1, and column W for stride 1, are zero: the padding is a
// synchronous clear of the window input register); stride 1: ox = j - 2 is emitted after read j >= 2 (RC = W + 2), stride 2: ox = (j - 2) / 2
// after every second read (RC = W + 1).  1x1 (stride 2): per (b, ox) NB reads of the slices of pixel (2 oy, 2 ox), last slice first, shifted
// through a chain of NB slice registers.  Row padding: window row 0 is zero in output row 0, window row 2 in the last output row (stride 1).
// A row starts when its input rows are complete (done) and its patch bank is free: the bank (row parity) last held row O - 2, whose
// reads are over once the first pixel of row O - 1 has been started (pcnt, global started pixels).  Pipeline: issue registers (ra, ctl0) ->
// ring read (2 cycles) -> window registers (w_patch: the patch, cycle T = its control in ctl[3]; win carries it to the patch buffers through a
// registered tree of 2 + PB_WST stages, so the data reaches the buffer RAMs in T + 2 + PB_WST) -> write fields (e_*, with the non-zero flag of the patch for the plane
// masks).  The write fields (e_vld, e_bank, e_ox, e_c, e_b) come in NR registered copies (one per patch buffer of win), through a three-stage
// registered tree (eng_bcast, DONT_TOUCH) fed from ctl[2], so they arrive in T + 2, PB_WST cycles before the data, as the buffers register them PB_WST times;
// e_nz and e_last are aligned with e_vld.
module win_fmt
    import win_pkg::*;
#(
    parameter int K     = 3,
    parameter int S     = 1,
    parameter int W     = 32,
    parameter int H     = 32,
    parameter int NB    = 2,
    parameter int INB   = 1,
    parameter int WO    = W / S,
    parameter int HO    = H / S,
    parameter int NC    = (K == 3) ? NB : 1,
    parameter int NP    = INB,
    parameter int NCOPY = (K == 3) ? 3 : 1,
    parameter int IW    = (INB > 1) ? 2 : 1,
    parameter int NJ    = INB / IW,
    parameter int LAW   = 2 + lg(W) + lg(NB) + lg(NJ),
    parameter int RC    = (S == 1) ? W + 2 : W + 1,
    parameter int NR    = 1
) (
    input  logic                  clk,
    input  logic                  rst_n,
    input  logic [15:0]           done,
    input  logic [15:0]           pcnt,
    output logic [15:0]           lim,
    output logic [LAW-1:0]        ra [NCOPY],
    output logic [lg1(IW)-1:0]    rsel,
    input  logic [31:0]           rq [NCOPY],
    output logic                  e_vld  [NR],
    output logic                  e_bank [NR],
    output logic [lg1(WO)-1:0]    e_ox   [NR],
    output logic [lg1(NC)-1:0]    e_c    [NR],
    output logic [lg1(NP)-1:0]    e_b    [NR],
    output logic [287:0]          w_patch,
    output logic                  e_nz,
    output logic                  e_last
);
    localparam int OXB = lg1(WO), CCB = lg1(NC), PBB = lg1(NP), XB = lg1(W);
    // control word travelling with the reads
    localparam int F_B = 0, F_C = PBB, F_X = F_C + CCB, F_BK = F_X + OXB, F_LA = F_BK + 1, F_EM = F_LA + 1, F_Z = F_EM + 1, F_V = F_Z + 3,
                   CTLW = F_V + 1;

    // ---- output-row context and start condition
    logic                act, ok_r;
    logic [1:0]          cool;
    logic [15:0]         O;
    logic [lg1(HO)-1:0]  oy;
    wire  [15:0]         so    = (S == 2) ? {O[14:0], 1'b0} : O;
    wire  [15:0]         avail = done - so;
    wire                 av_ok = !avail[15] && ((K == 3 && S == 1 && oy == HO - 1) || K == 1 ? avail != 16'd0 : avail >= 16'd2);
    wire  [15:0]         bfree = pcnt - ((O - 16'd1) << lg(WO)) - 16'd1;
    wire                 go    = !act && ok_r && cool == 2'd0;
    logic                row_end;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            act <= 1'b0; ok_r <= 1'b0; cool <= 2'd0; O <= '0; oy <= '0; lim <= '0;
        end else begin
            ok_r <= av_ok && !bfree[15];
            lim  <= so + 16'd2;
            if (cool != 2'd0) cool <= cool - 2'd1;
            if (go) act <= 1'b1;
            if (row_end) begin
                act <= 1'b0; cool <= 2'd2; O <= O + 16'd1;
                oy  <= (oy == HO - 1) ? '0 : oy + 1'b1;
            end
        end
    end

    // ---- read schedule of the run (issue-stage signals)
    logic [LAW-1:0]  i_ra [NCOPY];
    logic [2:0]      i_z;
    logic            i_emit, i_last;
    logic [OXB-1:0]  i_ox;
    logic [CCB-1:0]  i_c;
    logic [PBB-1:0]  i_b;

    if (K == 3) begin : g_k3
        logic [CCB-1:0]     rc;
        logic [PBB-1:0]     rb;
        logic [lg1(RC)-1:0] rj;
        wire [1:0] sb   = 2'(int'(oy) * S - 1);
        wire       colz = (rj == 0) || (S == 1 && rj == W + 1);
        wire [XB-1:0] xrd = XB'(rj - 1);
        for (genvar dy = 0; dy < 3; dy++) begin : g_dy
            assign i_ra[dy] = LAW'(pack4(int'(2'(sb + 2'(dy))), int'(xrd), int'(rc), int'(rb) >> lg(IW), lg(W), lg(NB), lg(NJ)));
        end
        assign i_z    = {colz || (S == 1 && oy == HO - 1), colz, colz || oy == 0};
        assign i_emit = (rj >= 2) && (S == 1 || !rj[0]);
        assign i_ox   = OXB'((int'(rj) - 2) >> (S - 1));
        assign i_c    = rc;
        assign i_b    = rb;
        assign i_last = act && (rj == RC - 1) && (rb == NP - 1) && (rc == NC - 1);
        assign row_end = i_last;
        always_ff @(posedge clk) begin
            if (go) begin
                rc <= '0; rb <= '0; rj <= '0;
            end else if (act) begin
                if (rj == RC - 1) begin
                    rj <= '0;
                    if (rb == NP - 1) begin rb <= '0; rc <= rc + 1'b1; end
                    else rb <= rb + 1'b1;
                end else rj <= rj + 1'b1;
            end
        end
    end else begin : g_k1
        logic [PBB-1:0]  rb;
        logic [OXB-1:0]  rx;
        logic [lg1(NB)-1:0] rt;
        assign i_ra[0] = LAW'(pack4((2 * int'(oy)) & 3, int'(rx) * S, NB - 1 - int'(rt), int'(rb) >> lg(IW), lg(W), lg(NB), lg(NJ)));
        assign i_z    = 3'b000;
        assign i_emit = (rt == NB - 1);
        assign i_ox   = rx;
        assign i_c    = '0;
        assign i_b    = rb;
        assign i_last = act && (rt == NB - 1) && (rx == WO - 1) && (rb == NP - 1);
        assign row_end = i_last;
        always_ff @(posedge clk) begin
            if (go) begin
                rb <= '0; rx <= '0; rt <= '0;
            end else if (act) begin
                if (rt == NB - 1) begin
                    rt <= '0;
                    if (rx == WO - 1) begin rx <= '0; rb <= rb + 1'b1; end
                    else rx <= rx + 1'b1;
                end else rt <= rt + 1'b1;
            end
        end
    end

    // ---- issue registers and the control word (ctl[k] = k cycles after the issue; the ring data arrives with ctl[2])
    logic [CTLW-1:0] ctl [4];
    always_ff @(posedge clk) begin
        for (int k = 0; k < NCOPY; k++) ra[k] <= i_ra[k];
        rsel <= i_b[0];
        ctl[0] <= {act, i_z, i_emit && act, i_last, O[0], i_ox, i_c, i_b};
        for (int k = 1; k < 4; k++) ctl[k] <= ctl[k-1];
        if (!rst_n) for (int k = 0; k < 4; k++) ctl[k][F_V] <= 1'b0;          // reset: the valid bit only (every field is used under F_V)
    end
    // window load enable = ctl[2][F_V], one DONT_TOUCH copy per half window register (3x3: 16-b half of slice wr[dy][dx], 16 loads) or per
    // slice register (1x1: 32 loads)
    localparam int NWE = (K == 3) ? 18 : NB;
    (* dont_touch = "true" *) logic [NWE-1:0] wen;
    always_ff @(posedge clk) wen <= {NWE{rst_n && ctl[1][F_V]}};

    // ---- window registers (3 x 3 columns of 32-b slices, or the 1x1 slice chain) and the patch
    logic [287:0] patch;
    if (K == 3) begin : g_win3
        logic [31:0] wr [3][3];
        always_ff @(posedge clk) begin
            for (int dy = 0; dy < 3; dy++)
                for (int h = 0; h < 2; h++) begin
                    if (wen[6 * dy + h])     wr[dy][0][16 * h +: 16] <= wr[dy][1][16 * h +: 16];
                    if (wen[6 * dy + 2 + h]) wr[dy][1][16 * h +: 16] <= wr[dy][2][16 * h +: 16];
                    if (wen[6 * dy + 4 + h]) wr[dy][2][16 * h +: 16] <= ctl[2][F_Z + dy] ? 16'd0 : rq[dy][16 * h +: 16];
                end
        end
        always_comb
            for (int dy = 0; dy < 3; dy++)
                for (int dx = 0; dx < 3; dx++) patch[(3 * dy + dx) * 32 +: 32] = wr[dy][dx];
    end else begin : g_win1
        logic [31:0] sl [NB];
        always_ff @(posedge clk) begin
            if (wen[0]) sl[0] <= rq[0];
            for (int t = 1; t < NB; t++) if (wen[t]) sl[t] <= sl[t-1];
        end
        always_comb begin
            patch = '0;
            for (int t = 0; t < NB; t++) patch[t * 32 +: 32] = sl[t];
        end
    end

    localparam int EW = 2 + OXB + CCB + PBB;
    logic [EW-1:0] eq [NR];
    eng_bcast #(.W(EW), .NC(NR), .ST(3), .FO(3)) u_bc_e (    // fanout 3 per copy: the hops to the PEs stay short (narrow bus)
        .clk, .d({rst_n && ctl[2][F_V] && ctl[2][F_EM], ctl[2][F_BK], ctl[2][F_X +: OXB], ctl[2][F_C +: CCB], ctl[2][F_B +: PBB]}), .q(eq));
    for (genvar r = 0; r < NR; r++) begin : g_e
        assign {e_vld[r], e_bank[r], e_ox[r], e_c[r], e_b[r]} = eq[r];
    end
    assign w_patch = patch;
    logic e_nz0, e_la0;
    always_ff @(posedge clk) begin
        e_nz0   <= |patch;
        e_la0   <= ctl[3][F_V] && ctl[3][F_EM] && ctl[3][F_LA];
        e_nz    <= e_nz0;
        e_last  <= e_la0;
    end
endmodule

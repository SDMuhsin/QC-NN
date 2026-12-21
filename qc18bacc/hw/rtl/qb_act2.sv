// qb_act2: activation supply of qc18bacc, R2b (supply config C of results/supply.md): two qb_act contexts (two array
// passes in flight) sharing the one 512-b binary-map read port, and block-6 int8 maps read from the stream buffer S
// (slice-major, 2048 b / cycle, only executed (plane, chunk) slices, decided by writer-side zero flags).
// R2's qb_act (hw/rtl/qb_act.sv, one context, block 6 from the map port) is unchanged and still built / tested.
//
// Per context (qba2_ctx): latched pass command, loader, line-buffer window (8 x 2048-b slots, in qba2_lbb), sequencer.
//  * binary passes: as R2 (virtual rows, 4 quarter lines / row, window = 8 slots, shift on window advance), but every
//    loader step (quarter line, pad line, skipped odd row) needs a grant of the shared map port;
//  * int8 passes (cfg 8 b6.c1 / 9 b6.sc / 10 b6.c2, c_int8): the line buffer is a FIFO of S words (head = slot 0):
//    a load sequencer walks the executed words of every channel tile (from the flag store, compile/layout_s.py) and
//    reads one S word per grant while fewer than 8 words are buffered; the issue sequencer walks the executed
//    (plane, chunk) items back to back; consumed words are released (shift by 1 / 2 slots) one cycle after the item.
//  * tiles: one tile token (tgo) per scheduler tile ((pixel tile, channel tile); int8: channel tile): its first item
//    issues at max(token, data ready); later items of the tile issue as soon as their data is in the line buffer.
// Shared: loader arbiter (qba2_arb: one grant per cycle; the request of the older tile wins: smaller l_seq), map / S
// input registers (rdq 512 b, sdq 2048 b), line buffers (qba2_lbb, distributed RAM), S1 / S2 (qb_act2_net.sv: row-homed
// qba2_s1r / qba2_s2r), act pipe, descriptors (+ ctx).  Both contexts never issue in the same cycle (R3's tokens
// serialize tiles): err.
//
// Timing (as R2): grant in cycle g -> m_ra / s_ra registered -> macro -> m_q / s_q registered (rdq / sdq) -> write
// event at g + 3 -> usable by an item issued in g + 4 (row-done counters).  Item issued in i: d_* at i + 1, act at
// i + 3 + ACT_PIPE + LBD; done = 1-cycle pulse at last issue + 3 + ACT_PIPE + 1; a new pass may start the cycle after.
// R8a (opt-in QB_ACT_CTXR, bit- and cycle-exact): int8 issue sequencer without the 128-b priority chain (ival -> icur
// -> find-first -> inx -> irel -> nav): registered per-Z-word summaries (nonzero / exactly-one, 2 x 32 b for ibm and
// for irem, + izero), lowest word one-hot by a 32-b prefix OR, irel / is_eot from the summaries; is_sel1 decoded
// without is_v and gated by it last (tgo -> sel1a: 2 gates).  Mutant QBA_MUT_CTXR: is_eot ignores the lowest word's
// remaining items.  R8a (opt-in QB_ACT_LDR, with QB_ACT_CTXR): the same for the int8 loader's 64-b find-first over
// lcur (lw -> saddr, nx -> lrem / lval / lct); mutant QBA_MUT_LDR: S word of the highest instead of lowest flag of a nibble.
// R8a (opt-in QB_ACT_CNT, with QB_ACT_CTXR + QB_ACT_LDR): 4 registered group summaries (8 Z words each) make irel /
// is_eot a 4-way select on registers; nin / nav = mux of register-only candidates (+ {0, 1} - {0, irel}) by the release
// condition written as relA | relB & tgo.  Mutant QBA_MUT_CNT: nav releases 1 instead of 2 words per cfg-9 item.
// R8a (opt-in QB_ACT_SRA, with the above): int8 S address as a one-hot select of base + 4k (no adder behind lw);
// rcnt selected by relgo, nin by lgnt last.  Mutant QBA_MUT_SRA: carry select of the address inverted.
// FPGA line buffers (results/l1_lb_bram.md): the line buffers of both contexts are distributed (LUT) RAM (qba2_lbb), 5 relative-slot
// read copies (slots 0..4 are the only slots S1 reads) x 2,048 b, address {context, row mod 8}: a window
// shift is the read address base (vb, or the released-word count rcnt for int8), the context select is an address bit.
// One line-buffer write per cycle (the port arbiter below grants the map port or the S port, not both).  Read: item
// issued in i -> address registers at i + 1 -> LUT-RAM asynchronous read port into an output flip-flop -> one fan-out register
// -> S1 at i + 3, so QBA2_LBD = 2: S1 and its selects run LBD cycles behind the sequencer, act / a_* leave at
// issue + 3 + ACT_PIPE + LBD; d_*, done and the ports are unchanged.  qb_top adds LBD to its act-to-core latency D.
// Write: grant in g -> rdq / sdq at g + 3 (= ev2) -> write-word register -> RAM write at the end of g + 4, readable by
// an item issued in g + 4: the same time at which the row-done counters (vdone / wdone) release the item.  QBA2_LAT: a row
// is usable that many cycles after its last line left the port (the scheduler model's supply.LAT reads it; the bench's
// per-tile cycle compare fails when it does not match the event pipeline ev0..ev2 + the done counters).
`define QBA2_LAT 3
`define QBA2_LBD 2

// line-buffer write event of one context, valid in the cycle its write data rdq / sdq are at the line-buffer input:
// v = a write (a skipped row writes nothing); s = S word (2048 b, all quarters, data sdq) else quarter q of a map
// line (data rdq); zero = a pad line (zero data); row = physical row (the virtual row / S word index, mod 8)
package qba2_lb_pkg;
    typedef struct packed { logic v; logic s; logic zero; logic [1:0] q; logic [2:0] row; } qba2_wev_t;
endpackage

module qb_act2 import qba2_lb_pkg::*; #(parameter int ACT_PIPE = 1, parameter int NSR = 1) (
    input  logic          clk,
    input  logic          rst_n,
    // pass command per context (latched on start[c]; the context must be idle; both may start in one cycle)
    input  logic [1:0]       start,
    input  logic [1:0][3:0]  c_cfg,      // 0, 2..10 (gen_act.py table)
    input  logic [1:0][4:0]  c_nchunk,   // 3x3: Cin / 32; 1x1: 1; stem: 2
    input  logic [1:0][3:0]  c_nct,      // channel tiles Cout / 64
    input  logic [1:0][6:0]  c_ntile,    // pixel tiles
    input  logic [1:0]       c_int8,     // block-6 int8 pass: source in S (cfg 8 HQ, 9 HQD, 10 Z)
    input  logic [1:0]       c_stem,
    input  logic [1:0][8:0]  c_base,     // binary: map line of row 0; int8: S address of word 0 (layout_s.py)
    output logic [1:0]    busy,
    output logic [1:0]    done,       // per context, 1-cycle pulse
    // R3 interface per context: tile tokens, load permission (RAW gate) + age of the tile being loaded
    input  logic [1:0]    tgo,
    input  logic [1:0]    l_ok,
    input  logic [15:0]   l_seq0, l_seq1,
    output logic [9:0]    l_pos0, l_pos1,   // loader position: binary virtual rows loaded, int8 S words loaded
    // writer-side zero flags (producer port): f_clr clears bank f_bank; f_we & f_nz sets flag f_idx of bank f_bank
    input  logic          f_clr, f_we, f_nz,
    input  logic [1:0]    f_bank,     // 0 HQ (64: 8 pl + g), 1 HQD (8: pl), 2 Z (128: 16 pl + g)
    input  logic [6:0]    f_idx,
    // binary-map read port (shared)
    output logic          m_ren,
    output logic [8:0]    m_ra,
    output logic          m_ctx,
    input  logic [511:0]  m_q,
    // S read port (lanes 0..15, 2048 b)
    output logic          s_ren,
    output logic [NSR-1:0][7:0] s_ra,        // NSR equal copies of the address register (qb_rep; copy i -> one S bank)
    output logic          s_ctx,
    input  logic [2047:0] s_q,
    // item descriptor (d_eot always rides on an item)
    output logic          d_vld, d_first, d_eot, d_neg, d_stem, d_g3n, d_ctx,
    output logic [2:0]    d_plane,
    output logic [3:0]    d_chunk,
    output logic [2:0]    d_ct,
    output logic [5:0]    d_tile,
    // act port
    output logic [4607:0] act,
    output logic          a_vld, a_first, a_eot, a_neg, a_stem, a_g3n, a_ctx,
    output logic [2:0]    a_plane,
    output logic [3:0]    a_chunk,
    output logic [2:0]    a_ct,
    output logic [5:0]    a_tile,
    output logic          err         // both contexts issued in one cycle (R3 protocol violation)
);
    localparam int DW = 1 + 1 + 1 + 1 + 1 + 3 + 4 + 3 + 6;     // first eot neg stem g3n plane chunk ct tile
    localparam int LBD = `QBA2_LBD;

    // ---------------------------------------------------------------- flag store (200 set-only flops)
    logic [63:0] f_hq;  logic [7:0] f_hqd;  logic [127:0] f_z;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin f_hq <= '0; f_hqd <= '0; f_z <= '0; end
        else begin
            if (f_clr && f_bank == 2'd0) f_hq  <= '0;
            if (f_clr && f_bank == 2'd1) f_hqd <= '0;
            if (f_clr && f_bank == 2'd2) f_z   <= '0;
            if (f_we && f_nz) unique case (f_bank)
                2'd0: f_hq[f_idx[5:0]]  <= 1'b1;
                2'd1: f_hqd[f_idx[2:0]] <= 1'b1;
                default: f_z[f_idx]     <= 1'b1;
            endcase
        end

    // ---------------------------------------------------------------- contexts
    logic [1:0]  lreq, lmap, lren, lgnt, is_v, cdone, cbusy;
    logic [8:0]  laddr [2];
    logic [38:0] is_sel1 [2];
    logic [3:0]  is_cfg2 [2];
    logic [DW-1:0] is_dsc [2];
    logic [9:0]  lpos [2];
    logic [511:0]  rdq;
    logic [2047:0] sdq;
    qba2_wev_t   wev [2];                                         // line-buffer write event of each context (at rdq / sdq)
    logic [2:0]  rbase [2];                                       // read window base (slot 0 = row rbase mod 8)
    for (genvar c = 0; c < 2; c++) begin : g_ctx
        qba2_ctx #(.ACT_PIPE(ACT_PIPE)) u_ctx (
            .clk, .rst_n, .start(start[c]), .c_cfg(c_cfg[c]), .c_nchunk(c_nchunk[c]), .c_nct(c_nct[c]),
            .c_ntile(c_ntile[c]), .c_int8(c_int8[c]), .c_stem(c_stem[c]), .c_base(c_base[c]), .tgo(tgo[c]), .l_ok(l_ok[c]), .f_hq, .f_hqd, .f_z,
            .lreq(lreq[c]), .lmap(lmap[c]), .lren(lren[c]), .laddr(laddr[c]), .lgnt(lgnt[c]), .wev(wev[c]), .rbase(rbase[c]),
            .is_v(is_v[c]), .is_sel1(is_sel1[c]), .is_cfg2(is_cfg2[c]), .is_dsc(is_dsc[c]),
            .busy(cbusy[c]), .done(cdone[c]), .l_pos(lpos[c]));
    end
    assign busy = cbusy;
    assign done = cdone;
    assign l_pos0 = lpos[0];
    assign l_pos1 = lpos[1];

    // ---------------------------------------------------------------- loader arbiter: one grant per cycle, older tile first
    qba2_arb u_arb (.lreq, .lmap, .l_seq0, .l_seq1, .lgnt);
    wire gm = |(lgnt & lmap), gs = |(lgnt & ~lmap);
    wire cm = lgnt[1] & lmap[1], cs = lgnt[1] & ~lmap[1];         // granted context of each port
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin m_ren <= 1'b0; m_ra <= '0; m_ctx <= 1'b0; s_ren <= 1'b0; s_ctx <= 1'b0; end
        else begin
            m_ren <= gm && lren[cm];
            s_ren <= gs;
            if (gm) begin m_ra <= laddr[cm]; m_ctx <= cm; end
            if (gs) s_ctx <= cs;
        end
    qb_rep #(.W(8), .N(NSR), .RST(1)) u_sra (.clk, .rst_n, .en(gs), .d(laddr[cs][7:0]), .q(s_ra));
`ifndef QB_WB_COL
`define QB_WB_COL 0
`endif
    // R10a QB_WB_COL (qb_top.sv header, results/r10a.md): S words arrive in the column-local slot order; the fixed
    // transpose T (wiring only: slot 4 G + a, bit 32 b + 8 q + i -> lane 4 G + b, bit 32 q + 8 a + i) restores the
    // logical word of compile/layout_s.py, so the line buffer, S1 and S2 are unchanged.
    logic [2047:0] s_qt;
    always_comb
        if (`QB_WB_COL != 0) begin
            for (int G = 0; G < 4; G++) for (int a = 0; a < 4; a++) for (int b = 0; b < 4; b++)
                for (int q = 0; q < 4; q++) for (int i = 0; i < 8; i++)
                    s_qt[128 * (4 * G + b) + 32 * q + 8 * a + i] = s_q[128 * (4 * G + a) + 32 * b + 8 * q + i];
        end else s_qt = s_q;
    always_ff @(posedge clk) begin rdq <= m_q; sdq <= s_qt; end

    // ---------------------------------------------------------------- shared patch network + descriptors
    logic [10:0]       sel2, sel2_1;
    logic [4607:0]     act_q;
    // LBD: S2's select and the act descriptors follow the delayed S1 (sel2l / dscl: sel2 / dsc delayed by k)
    logic [10:0]       sel2l [LBD + 1];
    logic [DW+1:0]     dscl [LBD + 1];
    logic [DW+1:0]     dsc, dsc2;                                  // {vld, ctx, fields}: issue + 1 / + 3
    assign sel2l[0] = sel2;
    assign dscl[0] = dsc2;
    for (genvar k = 0; k < LBD; k++) begin : g_dl
        always_ff @(posedge clk or negedge rst_n)
            if (!rst_n) begin sel2l[k + 1] <= 11'd1;  dscl[k + 1] <= '0; end
            else begin sel2l[k + 1] <= sel2l[k];  dscl[k + 1] <= dscl[k]; end
    end
    // Line buffers (qba2_lbb: m = the 8 slots of the window, only slots 0..4 are read) feed the row-homed S1 / S2
    // (gen_act2_s2m.py): 128 S1 registers, 8 per act row, re-used across configurations with a cfg-qualified select
    // (sel2 = the registered cfg of the item in sel1a / sel1b); S2 connects a register only to the act units of its
    // home row +- 1.  The read address of the item issued in this cycle is registered in qba2_lbb: the issuing context
    // (is_v[1]: the contexts never issue in one cycle) and its window base.
    logic [16383:0] lbm;
    logic [4095:0]  s1r;
    qba2_lbb u_lbb (.clk, .rst_n, .wev(wev[1].v ? wev[1] : wev[0]), .wctx(wev[1].v), .rdq, .sdq, .rctx(is_v[1]),
                    .rbase(is_v[1] ? rbase[1] : rbase[0]), .m(lbm));
    // FPGA Fmax: the S1 selects as LBD + 1-stage register trees (qb_rtree, 1 -> 16 in LBD + 1 stages), one copy per act
    // row (the home rows of the S1 registers): selr[h] = is_sel1[0] | is_sel1[1] (the S1 select of the item issued),
    // sel2r[h] = sel2's next value (reset 1, as sel2): both at S1 at issue + 1 + LBD, with the line-buffer data
    logic [15:0][38:0] selr;  logic [15:0][10:0] sel2r;
    qb_rtree #(.W(39), .N(16), .F(4), .L(LBD + 1), .RST(1)) u_selr (.clk, .rst_n, .d(is_sel1[0] | is_sel1[1]), .q(selr));
    qb_rtree #(.W(11), .N(16), .F(4), .L(LBD + 1), .RST(1), .RV(11'd1)) u_sel2r (.clk, .rst_n, .q(sel2r),
                                                                                  .d(|is_v ? 11'd1 << is_cfg2[is_v[1]] : sel2));
`ifndef SYNTHESIS
    logic [38:0] sel1l [LBD + 2];                                  // sim-only: the S1 select of the item issued, delayed by k
    assign sel1l[0] = is_sel1[0] | is_sel1[1];
    for (genvar k = 0; k <= LBD; k++) begin : g_s1l
        always_ff @(posedge clk or negedge rst_n) if (!rst_n) sel1l[k + 1] <= '0; else sel1l[k + 1] <= sel1l[k];
    end
    always_ff @(posedge clk)
        if (rst_n) for (int h = 0; h < 16; h++)
            if (selr[h] != sel1l[LBD + 1] || sel2r[h] != sel2l[LBD]) $error("qb_act2: S1 select copy %0d differs", h);
`endif
    qba2_s1r u_s1 (.clk, .m(lbm), .sel(selr), .sel2(sel2r), .s1(s1r));
    qba2_s2r u_s2 (.clk, .s1(s1r), .sel2(sel2_1), .act(act_q));

    wire ic = is_v[1];
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin sel2 <= 11'd1; dsc <= '0; err <= 1'b0; end
        else begin
            err   <= err | (&is_v);
            if (|is_v) begin
                sel2 <= '0;
                sel2[is_cfg2[ic]] <= 1'b1;
            end
            dsc <= {|is_v, ic, is_dsc[ic]};
        end
    assign {d_vld, d_ctx, d_first, d_eot, d_neg, d_stem, d_g3n, d_plane, d_chunk, d_ct, d_tile} =
        {dsc[DW+1], dsc[DW], dsc[DW-1:0] & {DW{dsc[DW+1]}}};

    logic [DW+1:0] dsc1;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin dsc1 <= '0; dsc2 <= '0; sel2_1 <= '0; end
        else begin dsc1 <= {d_vld, d_ctx, d_first, d_eot, d_neg, d_stem, d_g3n, d_plane, d_chunk, d_ct, d_tile};
                   dsc2 <= dsc1; sel2_1 <= sel2l[LBD]; end
    logic [DW+1:0] dscp [ACT_PIPE + 1];
    logic [4607:0] actp [ACT_PIPE + 1];
    assign dscp[0] = dscl[LBD];
    assign actp[0] = act_q;
    for (genvar k = 0; k < ACT_PIPE; k++) begin : g_pipe
        always_ff @(posedge clk or negedge rst_n)
            if (!rst_n) dscp[k + 1] <= '0; else dscp[k + 1] <= dscp[k];
        qba_areg u_ap (.clk, .d(actp[k]), .q(actp[k + 1]));
    end
    assign act = actp[ACT_PIPE];
    assign {a_vld, a_ctx, a_first, a_eot, a_neg, a_stem, a_g3n, a_plane, a_chunk, a_ct, a_tile} = dscp[ACT_PIPE];
endmodule

// Loader arbiter: per cycle one step of one context's loader is granted (the older tile's: smaller l_seq).  Two requests
// of one port (map or S) are always resolved so; the line buffer has one write port, so a map request of one context
// and an S request of the other, which could both be granted (two ports), are resolved the same way: one write per cycle.
module qba2_arb (
    input  logic [1:0]  lreq, lmap,
    input  logic [15:0] l_seq0, l_seq1,
    output logic [1:0]  lgnt
);
`ifdef QBA2_MUT_ARB
    wire old1 = l_seq0 < l_seq1;                                    // mutant: younger tile first
`else
    wire old1 = l_seq1 < l_seq0;                                    // context 1 holds the older tile
`endif
    wire [1:0] rq_m = lreq & lmap, rq_s = lreq & ~lmap;
    always_comb begin
        lgnt = '0;
        if (rq_m == 2'b11) lgnt[old1] = 1'b1; else lgnt |= rq_m;
        if (rq_s == 2'b11) lgnt[old1] = 1'b1; else lgnt |= rq_s;
`ifndef QBA2_MUT_ARB1
        if (lgnt == 2'b11) lgnt = old1 ? 2'b10 : 2'b01;            // mutant QBA2_MUT_ARB1: both ports granted
`endif
    end
endmodule

// one qb_act2 context: command, loader (map rows or S words), line-buffer write event and read base, sequencer.
module qba2_ctx import qba2_lb_pkg::*; #(parameter int ACT_PIPE = 1) (
    input  logic            clk, rst_n,
    input  logic            start,
    input  logic [3:0]      c_cfg,
    input  logic [4:0]      c_nchunk,
    input  logic [3:0]      c_nct,
    input  logic [6:0]      c_ntile,
    input  logic            c_int8, c_stem,
    input  logic [8:0]      c_base,
    input  logic            tgo, l_ok,
    input  logic [63:0]     f_hq,
    input  logic [7:0]      f_hqd,
    input  logic [127:0]    f_z,
    output logic            lreq, lmap, lren,
    output logic [8:0]      laddr,
    input  logic            lgnt,
    output qba2_wev_t       wev,          // line-buffer write event: valid in the cycle of rdq / sdq (grant + 3)
    output logic [2:0]      rbase,        // row held in slot 0 of the window (mod 8): vb (binary) / rcnt (int8)
    output logic            is_v,
    output logic [38:0]     is_sel1,
    output logic [3:0]      is_cfg2,
    output logic [20:0]     is_dsc,       // first eot neg stem g3n plane[3] chunk[4] ct[3] tile[6]
    output logic            busy, done,
    output logic [9:0]      l_pos
);
    // ---------------------------------------------------------------- latched command
    logic [3:0] cfg;  logic [4:0] nchunk;  logic [3:0] nct;  logic [6:0] ntile;  logic int8, stem;  logic [8:0] base;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin cfg <= '0; nchunk <= '0; nct <= '0; ntile <= '0; int8 <= 1'b0; stem <= 1'b0; base <= '0; end
        else if (start) begin
            cfg <= c_cfg; nchunk <= c_nchunk; nct <= c_nct; ntile <= c_ntile; int8 <= c_int8; stem <= c_stem; base <= c_base;
        end

    // ---------------------------------------------------------------- per-cfg constants (binary passes)
    logic [5:0] H;  logic [3:0] K;  logic padL, even, k1;  logic [2:0] adv;  logic [1:0] wcls;
    always_comb begin
        H = 6'd32; K = 4'd3; padL = 1'b1; even = 1'b0; k1 = 1'b0; adv = 3'd1; wcls = 2'd0;
        unique case (cfg)
            4'd0:  begin H = 32; K = 3; padL = 1; adv = 1; wcls = 0; end           // adv applied on odd tiles
            4'd2:  begin H = 32; K = 3; padL = 1; adv = 2; wcls = 0; end
            4'd3:  begin H = 32; K = 2; padL = 0; adv = 2; wcls = 0; even = 1; k1 = 1; end
            4'd4:  begin H = 16; K = 3; padL = 1; adv = 1; wcls = 1; end
            4'd5:  begin H = 16; K = 5; padL = 1; adv = 4; wcls = 1; end
            4'd6:  begin H = 16; K = 4; padL = 0; adv = 4; wcls = 1; even = 1; k1 = 1; end
            4'd7:  begin H = 8;  K = 4; padL = 1; adv = 2; wcls = 2; end
            default: begin H = 4; K = 4; padL = 0; adv = 0; wcls = 3; end          // 10 (b7); 8 / 9 only int8
        endcase
    end
    wire [9:0] vtot = {4'd0, H} + {8'd0, padL, 1'b0};

    typedef enum logic [1:0] {S_IDLE, S_BIN, S_INT, S_FIN} st_t;
    st_t st;
    wire active = (st == S_BIN) || (st == S_INT);

    // ---------------------------------------------------------------- flag views (registered copy of the live store:
    // flags must be final 1 cycle before the consumer's RAW ready / token; timing: cfg mux off the encoder paths)
    logic [63:0]  wbm, wbm_d;                // executed S words of a channel tile (cfg 8: 8 pl + g, 9: pl, 10: 4 pl + q)
    logic [127:0] ibm, ibm_d;                // executed items (16 pl + g)
    always_ff @(posedge clk) begin wbm <= wbm_d; ibm <= ibm_d; end
    always_comb begin
        wbm_d = '0; ibm_d = '0;
        for (int p = 0; p < 8; p++) begin : l_p
            unique case (cfg)
                4'd8: begin
                    wbm_d[8 * p +: 8] = f_hq[8 * p +: 8];
                    ibm_d[16 * p +: 8] = f_hq[8 * p +: 8];
                end
                4'd9: begin
                    wbm_d[p] = f_hqd[p];
                    ibm_d[16 * p] = f_hqd[p];
                end
                default: begin
                    for (int q = 0; q < 4; q++) begin : l_q
`ifdef QBA2_MUT_FLAG
                        // mutant: slice flag of the neighbouring chunk (g ^ 1)
                        wbm_d[4 * p + q] = |{f_z[16 * p + 4 * q + 0], f_z[16 * p + 4 * q + 1], f_z[16 * p + 4 * q + 2], f_z[16 * p + 4 * q + 3]};
                        for (int j = 0; j < 4; j++) ibm_d[16 * p + 4 * q + j] = f_z[16 * p + 4 * q + (j ^ 1)];
`else
                        wbm_d[4 * p + q] = |f_z[16 * p + 4 * q +: 4];
                        for (int j = 0; j < 4; j++) ibm_d[16 * p + 4 * q + j] = f_z[16 * p + 4 * q + j];
`endif
                    end
                end
            endcase
        end
    end

    // ---------------------------------------------------------------- binary loader (virtual rows, as R2)
    logic [9:0] vb, vbk, vl, vdone;           // vbk = vb + K (registered: window-ready compare off the cfg decode)
    logic [1:0] lq;
    logic [9:0] iy_b;  logic l_pad, l_skip;
    always_comb begin
        iy_b   = vl - {9'd0, padL};
        l_pad  = vl < {9'd0, padL} || iy_b >= {4'd0, H};
        l_skip = even && iy_b[0];
    end
    wire lb_go = active && !int8 && (vl < vtot) && (vl < vb + 10'd8);

    // ---------------------------------------------------------------- int8 S loader (executed words, per channel tile)
    logic [63:0] lrem;  logic lval, lh;  logic [3:0] lct;  logic [9:0] lcnt, rcnt, wdone;
    logic [3:0] nin, nav;                    // buffered words: lcnt - rcnt, wdone - rcnt (registers)
    wire [63:0] lcur = lval ? lrem : wbm;
`ifdef QB_ACT_LDR
    // R8a: loader find-first as the sequencer's (QB_ACT_CTXR): registered per-nibble summaries (nonzero / exactly one,
    // 2 x 16 b) of wbm (from wbm_d) and of lrem (written with lrem), lowest nibble one-hot by a 16-b prefix OR;
    // lcur != 0, nx == 0 and nx from the summaries / the selected nibble (no 64-b priority chain, no 1 << lw decode)
    function automatic logic one4l(input logic [3:0] n);
        return n == 4'd1 || n == 4'd2 || n == 4'd4 || n == 4'd8;
    endfunction
    logic [15:0] wnz, wone, lrnz, lrone;
    always_ff @(posedge clk)
        for (int k = 0; k < 16; k++) begin : l_k wnz[k] <= |wbm_d[4 * k +: 4]; wone[k] <= one4l(wbm_d[4 * k +: 4]); end
    wire [15:0] lcnz  = lval ? lrnz  : wnz;
    wire [15:0] lcone = lval ? lrone : wone;
    logic [15:0] lpre, lsel, lnz_n, lone_n;  logic [3:0] lnib;  logic [5:0] lw;  logic [63:0] lnx;
    always_comb begin
        lpre = lcnz;
        for (int l = 0; l < 4; l++) lpre = lpre | (lpre << (1 << l));
        lpre = lpre << 1;                                          // lpre[k] = |lcnz[k-1:0]
        lsel = lcnz & ~lpre;
        lnib = '0;  lw = '0;
        for (int k = 0; k < 16; k++) if (lsel[k]) begin lnib |= lcur[4 * k +: 4]; lw[5:2] |= 4'(k); end
`ifdef QBA_MUT_LDR
        lw[1:0] = lnib[3] ? 2'd3 : lnib[2] ? 2'd2 : lnib[1] ? 2'd1 : 2'd0;   // mutant: highest bit of the nibble
`else
        lw[1:0] = lnib[0] ? 2'd0 : lnib[1] ? 2'd1 : lnib[2] ? 2'd2 : 2'd3;
`endif
        for (int k = 0; k < 16; k++) begin : b_n_c
            logic [3:0] n, c;
            n = lcur[4 * k +: 4];  c = n & (n - 4'd1);
            lnx[4 * k +: 4] = lsel[k] ? c : n;
            lnz_n[k]  = lsel[k] ? !lcone[k] : lcnz[k];
            lone_n[k] = lsel[k] ? one4l(c) : lcone[k];
        end
    end
    wire lnx_z = |(lsel & lcone) && !(|(lcnz & lpre));             // = (nx == 0)
    wire ls_go = active && int8 && (lct < nct) && (lval ? |lrnz : |wnz) && (nin < 4'd8);   // = (lcur != 0)
`else
    logic [5:0] lw;
    always_comb begin
        lw = '0;
        for (int i = 63; i >= 0; i--) if (lcur[i]) lw = 6'(i);
    end
    wire ls_go = active && int8 && (lct < nct) && (lcur != '0) && (nin < 4'd8);
`endif
    logic [7:0] saddr;
`ifdef QB_ACT_SRA
    // R8a QB_ACT_SRA: S address without an adder behind lw: base + 4k + low = {H(k + carry), (base[1:0] + low)[1:0]},
    // H(k) = base[7:2] + k from the base register only, selected by the one-hot lowest nibble lsel (cfg 9:
    // base + 8 k[0] + {low, lh} = {G(k[0] + carry), (base[2:0] + {low, lh})[2:0]}, G(j) = base[7:3] + j).
    logic [5:0] hk [17];  logic [4:0] gk [3];  logic [5:0] h0, h1;  logic [15:0] lself;
    always_comb begin
        for (int k = 0; k < 17; k++) hk[k] = base[7:2] + 6'(k);
        for (int j = 0; j < 3; j++)  gk[j] = base[7:3] + 5'(j);
        lself = (cfg == 4'd8) ? lsel : {8'd0, lsel[7:0] | lsel[15:8]};    // default: lw[4:0] (k mod 8)
        h0 = '0;  h1 = '0;
        for (int k = 0; k < 16; k++) if (lself[k]) begin h0 |= hk[k]; h1 |= hk[k + 1]; end
    end
    wire [2:0] sa2 = {1'b0, base[1:0]} + {1'b0, lw[1:0]};
    wire [3:0] sa3 = {1'b0, base[2:0]} + {1'b0, lw[1:0], lh};
    wire       lk0 = |(lsel & 16'haaaa);
    wire [4:0] g0 = lk0 ? gk[1] : gk[0], g1 = lk0 ? gk[2] : gk[1];
`ifdef QBA_MUT_SRA
    always_comb saddr = (cfg == 4'd9) ? {sa3[3] ? g1 : g0, sa3[2:0]} : {sa2[2] ? h0 : h1, sa2[1:0]};   // mutant: carry select inverted
`else
    always_comb saddr = (cfg == 4'd9) ? {sa3[3] ? g1 : g0, sa3[2:0]} : {sa2[2] ? h1 : h0, sa2[1:0]};
`endif
`else
    always_comb begin
        unique case (cfg)
            4'd8:    saddr = base[7:0] + {2'd0, lw};
            4'd9:    saddr = base[7:0] + {4'd0, lw[2:0], lh};
`ifdef QBA2_MUT_SADDR
            default: saddr = base[7:0] + {3'd0, lw[4:0] ^ 5'd1};        // mutant: Z word of the next chunk quad
`else
            default: saddr = base[7:0] + {3'd0, lw[4:0]};
`endif
        endcase
    end
`endif

    assign lreq  = l_ok && (lb_go || ls_go);
    assign lmap  = !int8;
    assign lren  = !(l_pad || l_skip);
    assign laddr = int8 ? {1'b0, saddr} : base + {iy_b[6:0], lq};
    assign l_pos = int8 ? lcnt : vl;

    typedef struct packed { logic v; logic wr; logic s; logic zero; logic last; logic [1:0] q; logic [9:0] row; } ev_t;
    ev_t ev0, ev1, ev2;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            ev0 <= '0; ev1 <= '0; ev2 <= '0; vl <= '0; lq <= '0; lrem <= '0; lval <= 1'b0; lh <= 1'b0; lct <= '0;
            lcnt <= '0;
        end else begin
            ev0 <= '0;
            if (start) begin vl <= '0; lq <= '0; lval <= 1'b0; lh <= 1'b0; lct <= '0; lcnt <= '0; end
            else if (lgnt && !int8) begin
                if (l_skip) begin
                    ev0 <= '{v: 1'b1, wr: 1'b0, s: 1'b0, zero: 1'b0, last: 1'b1, q: 2'd0, row: vl};   // no write
                    vl  <= vl + 10'd1;
                end else begin
                    ev0 <= '{v: 1'b1, wr: 1'b1, s: 1'b0, zero: l_pad, last: (lq == 2'd3), q: lq, row: vl};
                    lq <= lq + 2'd1;
                    if (lq == 2'd3) vl <= vl + 10'd1;
                end
            end else if (lgnt && int8) begin : b_nx
                logic [63:0] nx;
                ev0  <= '{v: 1'b1, wr: 1'b1, s: 1'b1, zero: 1'b0, last: 1'b1, q: 2'd0, row: lcnt};
                lcnt <= lcnt + 10'd1;
`ifdef QB_ACT_LDR
                nx = lnx;
                if (cfg == 4'd9 && !lh) begin lh <= 1'b1; lrem <= lcur; lval <= 1'b1; end
                else begin
                    lh <= 1'b0;
                    if (lnx_z) begin lval <= 1'b0; lct <= lct + 4'd1; end
`else
                nx = lcur & ~(64'd1 << lw);
                if (cfg == 4'd9 && !lh) begin lh <= 1'b1; lrem <= lcur; lval <= 1'b1; end
                else begin
                    lh <= 1'b0;
                    if (nx == '0) begin lval <= 1'b0; lct <= lct + 4'd1; end
`endif
                    else begin lrem <= nx; lval <= 1'b1; end
                end
            end
            ev1 <= ev0;
            ev2 <= ev1;
        end

`ifdef QB_ACT_LDR
    always_ff @(posedge clk or negedge rst_n)                     // summaries of lrem, written with lrem
        if (!rst_n) begin lrnz <= '0; lrone <= '0; end
        else if (!start && lgnt && int8) begin
            if (cfg == 4'd9 && !lh) begin lrnz <= lcnz; lrone <= lcone; end
            else if (!lnx_z) begin lrnz <= lnz_n; lrone <= lone_n; end
        end

`endif
    // ---------------------------------------------------------------- line buffer (qba2_lbb in qb_act2)
    // write event (ev2: grant + 3, rdq / sdq valid): physical row = row mod 8; read window base = vb / rcnt (mod 8)
    assign wev = '{v: ev2.v && ev2.wr, s: ev2.s, zero: ev2.zero, q: ev2.q, row: ev2.row[2:0]};
    assign rbase = int8 ? rcnt[2:0] : vb[2:0];
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin vdone <= '0; wdone <= '0; end
        else if (start) begin vdone <= '0; wdone <= '0; end
        else begin
            if (ev2.v && !ev2.s && ev2.last) vdone <= ev2.row + 10'd1;
            if (ev2.v && ev2.s) wdone <= wdone + 10'd1;
        end

    // ---------------------------------------------------------------- sequencer
    logic [6:0]  tile;  logic [3:0] ct;  logic [4:0] g;  logic [3:0] fin_cnt;  logic [2:0] tokc;
    logic [127:0] irem;  logic ival;
    wire tok_av = (tokc != 3'd0) || tgo;
    wire bin_ready = vdone >= vbk;
    wire [127:0] icur = ival ? irem : ibm;
`ifdef QB_ACT_CTXR
    // R8a: find-first over icur in two levels on registered nibble (Z word) summaries: nz = nibble != 0, one = nibble
    // has exactly one bit; kept for ibm (registered from ibm_d, so always = summary of ibm) and for irem (written with
    // irem).  Lowest nonzero nibble = one-hot isel (32-b prefix OR); irel / is_eot / izero from the summaries only
    // (no 128-b priority chain, no shift by iw); iw = {enc(isel), lowest bit of the selected nibble}.
    logic [31:0] bnz, bone, rnz, rone;  logic bzero;
    function automatic logic one4(input logic [3:0] n);
        return n == 4'd1 || n == 4'd2 || n == 4'd4 || n == 4'd8;
    endfunction
    always_ff @(posedge clk) begin
        for (int k = 0; k < 32; k++) begin : l_k2 bnz[k] <= |ibm_d[4 * k +: 4]; bone[k] <= one4(ibm_d[4 * k +: 4]); end
        bzero <= (ibm_d == '0);
    end
    wire [31:0] cnz  = ival ? rnz  : bnz;
    wire [31:0] cone = ival ? rone : bone;
`ifdef QB_ACT_CNT
    // R8a QB_ACT_CNT: third level, 4 groups of 8 Z words, registered (from ibm_d / written with irem): group nonzero,
    // lowest word of the group has one item (glone), group holds exactly one item (gsing).  irel / is_eot = 4-way
    // lowest-group select on registers (no 32-long priority chain in front of nin / nav / rcnt / st).
    function automatic logic [2:0] gsum(input logic [7:0] nz, input logic [7:0] on);    // {nz, lone, single}
        logic l, f;
        l = 1'b0;  f = 1'b0;
        for (int k = 0; k < 8; k++) if (nz[k] && !f) begin l = on[k]; f = 1'b1; end
        return {|nz, l, ((nz & (nz - 8'd1)) == 8'd0) && l};
    endfunction
    logic [3:0] bgnz, bglone, bgsing, rgnz, rglone, rgsing, rgnz_n, rglone_n, rgsing_n;
    always_ff @(posedge clk)
        for (int g = 0; g < 4; g++) begin : b_dnz_don
            logic [7:0] dnz, don;  logic [2:0] gs;
            for (int k = 0; k < 8; k++) begin : l_k3
                dnz[k] = |ibm_d[32 * g + 4 * k +: 4];  don[k] = one4(ibm_d[32 * g + 4 * k +: 4]);
            end
            gs = gsum(dnz, don);
            bgnz[g] <= gs[2];  bglone[g] <= gs[1];  bgsing[g] <= gs[0];
        end
    wire [3:0] gnzc   = ival ? rgnz   : bgnz;
    wire [3:0] glonec = ival ? rglone : bglone;
    wire [3:0] gsingc = ival ? rgsing : bgsing;
    wire [3:0] gsel   = gnzc & ~{|gnzc[2:0], |gnzc[1:0], gnzc[0], 1'b0};
`endif
    logic [31:0] ipre, isel, rnz_n, rone_n;  logic [3:0] inib;  logic [6:0] iw;  logic [127:0] inx;
    always_comb begin
`ifdef QB_ACT_CNT
        for (int g = 0; g < 4; g++) begin : b_pg                  // lowest word of the selected group
            logic [7:0] pg;
            pg = cnz[8 * g +: 8];
            for (int l = 0; l < 3; l++) pg = pg | (pg << (1 << l));
            pg = pg << 1;                                          // ipre[k] = |cnz[k-1:8g] (within the group)
            ipre[8 * g +: 8] = pg;
            isel[8 * g +: 8] = cnz[8 * g +: 8] & ~pg & {8{gsel[g]}};
        end
`else
        ipre = cnz;                                                // Kogge-Stone prefix OR (5 levels)
        for (int l = 0; l < 5; l++) ipre = ipre | (ipre << (1 << l));
        ipre = ipre << 1;                                          // ipre[k] = |cnz[k-1:0]
        isel = cnz & ~ipre;
`endif
        inib = '0;  iw = '0;
        for (int k = 0; k < 32; k++) if (isel[k]) begin inib |= icur[4 * k +: 4]; iw[6:2] |= 5'(k); end
        iw[1:0] = inib[0] ? 2'd0 : inib[1] ? 2'd1 : inib[2] ? 2'd2 : 2'd3;
        for (int k = 0; k < 32; k++) begin : b_n_c2
            logic [3:0] n, c;
            n = icur[4 * k +: 4];  c = n & (n - 4'd1);                     // nibble with its lowest bit cleared
            inx[4 * k +: 4] = isel[k] ? c : n;
            rnz_n[k]  = isel[k] ? !cone[k] : cnz[k];
            rone_n[k] = isel[k] ? one4(c) : cone[k];
        end
    end
    wire izero  = bzero;                                           // no executed slice: one zero item per channel tile
`ifdef QB_ACT_CNT
    always_comb
        for (int g = 0; g < 4; g++) begin : b_gs
            logic [2:0] gs;
            gs = gsum(rnz_n[8 * g +: 8], rone_n[8 * g +: 8]);
            rgnz_n[g] = gs[2];  rglone_n[g] = gs[1];  rgsing_n[g] = gs[0];
        end
    wire ilone  = |(gsel & glonec);                                // the selected item is the last of its Z word
    wire ieot   = |(gsel & gsingc) && ((gnzc & (gnzc - 4'd1)) == 4'd0);   // one group left, holding one item
`else
    wire ilone  = |(isel & cone);                                  // the selected item is the last of its Z word
`ifdef QBA_MUT_CTXR
    wire ieot   = !(|(cnz & ipre));                                // mutant: ignores the rest of the lowest Z word
`else
    wire ieot   = ilone && !(|(cnz & ipre));                       // = (inx == 0): one nibble left, with one bit
`endif
`endif
    wire iready = (cfg == 4'd9) ? (nav >= 4'd2) : (nav >= 4'd1);
    logic [1:0] irel;
    always_comb begin
        unique case (cfg)
            4'd8:    irel = 2'd1;
            4'd9:    irel = 2'd2;
            default: irel = ilone ? 2'd1 : 2'd0;                    // last item of its Z word
        endcase
    end
`else
    logic [6:0] iw;
    always_comb begin
        iw = '0;
        for (int i = 127; i >= 0; i--) if (icur[i]) iw = 7'(i);
    end
    wire [127:0] inx = icur & ~(128'd1 << iw);
    wire izero = (ibm == '0);                                      // no executed slice: one zero item per channel tile
    wire iready = (cfg == 4'd9) ? (nav >= 4'd2) : (nav >= 4'd1);
    logic [1:0] irel;
    always_comb begin
        unique case (cfg)
            4'd8:    irel = 2'd1;
            4'd9:    irel = 2'd2;
            default: irel = (inx[{iw[6:2], 2'b00} +: 4] == 4'd0) ? 2'd1 : 2'd0;   // last item of its Z word
        endcase
    end
`endif

    logic is_first, is_eot, is_zero, consume;  logic [3:0] is_g;  logic [2:0] is_pl;
    always_comb begin
        is_v = 1'b0; is_first = 1'b0; is_eot = 1'b0; is_zero = 1'b0; is_g = g[3:0]; is_pl = '0; consume = 1'b0;
        unique case (st)
            S_BIN: if (bin_ready && (g != 5'd0 || tok_av)) begin
                       is_v = 1'b1; is_first = (g == 5'd0); consume = (g == 5'd0);
                       is_eot = (g == nchunk - 5'd1);
                   end
            S_INT: if (izero) begin
                       if (tok_av) begin is_v = 1'b1; is_first = 1'b1; is_eot = 1'b1; is_zero = 1'b1; consume = 1'b1;
                                         is_g = '0; end
                   end else if (iready && (ival || tok_av)) begin
`ifdef QB_ACT_CTXR
                       is_v = 1'b1; is_first = !ival; consume = !ival; is_eot = ieot;
`else
                       is_v = 1'b1; is_first = !ival; consume = !ival; is_eot = (inx == '0);
`endif
                       is_g = iw[3:0]; is_pl = iw[6:4];
                   end
            default: ;
        endcase
`ifdef QB_ACT_CTXR
        // same is_v, written as (issue without a token) | (issue with a token) & tok_av: late tgo -> 2 gates
        is_v = (st == S_BIN && bin_ready && g != 5'd0) || (st == S_INT && !izero && iready && ival) ||
               (((st == S_BIN && bin_ready) || (st == S_INT && (izero || iready))) && (tokc != 3'd0 || tgo));
`endif
    end
`ifdef QB_ACT_CTXR
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin rnz <= '0; rone <= '0; end
        else if (st == S_INT && is_v && !is_eot) begin rnz <= rnz_n; rone <= rone_n; end   // with irem <= inx
`endif
`ifdef QB_ACT_CNT
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin rgnz <= '0; rglone <= '0; rgsing <= '0; end
        else if (st == S_INT && is_v && !is_eot) begin rgnz <= rgnz_n; rglone <= rglone_n; rgsing <= rgsing_n; end
`endif
    // buffered-word counters (= lcnt - rcnt and wdone - rcnt, kept as registers for timing)
`ifdef QB_ACT_CNT
    // candidates nin / nav + {0, 1} - {0, irel} from registers (irel from the group registers), selected by the
    // release condition (= st == S_INT && is_v && !is_zero) written as relA | relB & tgo: tgo meets the last mux only
    wire relB = (st == S_INT) && !izero && iready;
    wire relA = relB && (ival || tokc != 3'd0);
    wire relgo = relA || (relB && tgo);
    wire lgi = lgnt && int8, evs = ev2.v && ev2.s;
`ifdef QB_ACT_SRA
    wire [3:0] nin_p = nin + 4'd1, nin_rp = nin_p - {2'd0, irel}, nin_rm = nin - {2'd0, irel};
`endif
    wire [3:0] nin_k = nin + {3'd0, lgi}, nav_k = nav + {3'd0, evs};
`ifdef QBA_MUT_CNT
    wire [3:0] nin_r = nin_k - {2'd0, irel}, nav_r = nav_k - {3'd0, |irel};   // mutant: nav releases 1 word on cfg 9
`else
    wire [3:0] nin_r = nin_k - {2'd0, irel}, nav_r = nav_k - {2'd0, irel};
`endif
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin nin <= '0; nav <= '0; end
        else if (start) begin nin <= '0; nav <= '0; end
        else begin
`ifdef QB_ACT_SRA
            nin <= lgi ? (relgo ? nin_rp : nin_p) : (relgo ? nin_rm : nin);   // late lgnt (other context's int8 /
`else                                                                         // request via the arbiter): last mux
            nin <= relgo ? nin_r : nin_k;
`endif
            nav <= relgo ? nav_r : nav_k;
        end
`else
    wire [3:0] nrel = (st == S_INT && is_v && !is_zero) ? {2'd0, irel} : 4'd0;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin nin <= '0; nav <= '0; end
        else if (start) begin nin <= '0; nav <= '0; end
        else begin
            nin <= nin + {3'd0, lgnt && int8} - nrel;
            nav <= nav + {3'd0, ev2.v && ev2.s} - nrel;
        end
`endif
    function automatic logic [3:0] k_of(input logic [3:0] c);
        unique case (c)
            4'd3: return 4'd2;
            4'd5: return 4'd5;
            4'd6, 4'd7: return 4'd4;
            4'd0, 4'd2, 4'd4: return 4'd3;
            default: return 4'd4;
        endcase
    endfunction
`ifdef QB_ACT_SRA
    wire [9:0] rcnt_i = rcnt + {8'd0, irel};
`endif
    wire last_tile = (tile == ntile - 7'd1);
    wire last_ct   = (ct == nct - 4'd1);
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            st <= S_IDLE; vb <= '0; vbk <= '0; tile <= '0; ct <= '0; g <= '0; fin_cnt <= '0; tokc <= '0; irem <= '0;
            ival <= 1'b0; rcnt <= '0;
        end else begin
`ifdef QB_ACT_SRA
            // int8 release (rcnt) from a register-only candidate, selected by relgo (= S_INT && is_v && !is_zero)
            if (relgo) rcnt <= rcnt_i;
`endif
            tokc <= tokc + {2'd0, tgo} - {2'd0, consume};
            unique case (st)
                S_IDLE: if (start) begin
                    vb <= '0; vbk <= {6'd0, k_of(c_cfg)}; tile <= '0; ct <= '0; g <= '0; ival <= 1'b0; rcnt <= '0;
                    st <= c_int8 ? S_INT : S_BIN;
                end
                S_BIN: if (is_v) begin
                    if (g != nchunk - 5'd1) g <= g + 5'd1;
                    else begin
                        g <= '0;
                        if (!last_ct) ct <= ct + 4'd1;
                        else begin
                            ct <= '0;
                            if (cfg != 4'd0 || tile[0]) begin
                                vb  <= vb + {7'd0, adv};
                                vbk <= vbk + {7'd0, adv};
                            end
                            if (last_tile) begin st <= S_FIN; fin_cnt <= '0; end
                            else tile <= tile + 7'd1;
                        end
                    end
                end
                S_INT: if (is_v) begin
`ifndef QB_ACT_SRA
                    if (!is_zero) rcnt <= rcnt + {8'd0, irel};
`endif
                    if (is_eot) begin
                        ival <= 1'b0;
                        if (last_ct) begin st <= S_FIN; fin_cnt <= '0; end
                        else ct <= ct + 4'd1;
                    end else begin irem <= inx; ival <= 1'b1; end
                end
                S_FIN: begin
                    fin_cnt <= fin_cnt + 4'd1;
                    if (fin_cnt == 4'(3 + ACT_PIPE)) st <= S_IDLE;
                end
                default: st <= S_IDLE;
            endcase
        end
    assign busy = st != S_IDLE;
    assign done = (st == S_FIN) && (fin_cnt == 4'(3 + ACT_PIPE));

    // ---------------------------------------------------------------- issue outputs (registered in qb_act2)
`ifdef QB_ACT_CTXR
    // select decoded without is_v (S_BIN: int8 = 0, is_g = g; S_INT: int8 = 1, is_g = iw, zero item iff izero), then
    // gated by is_v: the token (tgo -> is_v) only meets the final AND
    logic [38:0] sel1c;
    always_comb begin
        sel1c = '0;
        if (int8)    begin if (!izero) sel1c[cfg == 4'd8 ? 33 : cfg == 4'd9 ? 34 : 35 + iw[1:0]] = 1'b1; end
        else if (k1) sel1c[cfg == 4'd3 ? 30 : 31] = 1'b1;
        else         sel1c[(wcls == 0 ? 0 : wcls == 1 ? 2 : wcls == 2 ? 6 : 14) + g[3:0]] = 1'b1;
        is_sel1 = sel1c & {39{is_v}};
    end
`else
    always_comb begin
        is_sel1 = '0;
        if (is_v && !is_zero) begin
            if (int8)    is_sel1[cfg == 4'd8 ? 33 : cfg == 4'd9 ? 34 : 35 + is_g[1:0]] = 1'b1;
            else if (k1) is_sel1[cfg == 4'd3 ? 30 : 31] = 1'b1;
            else         is_sel1[(wcls == 0 ? 0 : wcls == 1 ? 2 : wcls == 2 ? 6 : 14) + is_g] = 1'b1;
        end
    end
`endif
    assign is_cfg2 = (cfg == 4'd0 && tile[0]) ? 4'd1 : cfg;
    assign is_dsc  = {is_first, is_eot,
                      int8 && is_pl == 3'd7 && !is_zero,                       // neg
                      stem, stem && is_g == 4'd1,                              // stem, g3n
                      int8 ? is_pl : (stem ? {is_g[0], 2'b00} : 3'd0),         // plane
                      is_g, ct[2:0], tile[5:0]};
endmodule

// Line buffers of both contexts (results/l1_lb_bram.md): NG groups of NL bit lanes, each group one distributed RAM
// (qb_lram: LUT RAM, 16 of 32 words used: address {context, row mod 8}) with one write port and NCP read
// ports; read port k is relative window slot k (m slot k; S1 reads slots 0..4 only, slots 5..7 of m are 0).  All NCP
// copies of a bit are in the same slice group, so the write is local.  A map line (quarter q) or an S word (all
// quarters) is one write.  Window slot s of the context in use (rctx, base rbase = the row in slot 0) is physical row
// (rbase + s) mod 8: the read address of port k is {rctx, rbase + k}.
//   write: wev (valid with rdq / sdq, of context wctx) -> write-word register (data: one register; address, context and
//          enable: one per group) -> RAM write
//   read:  address register per group -> LUT-RAM asynchronous read port -> output flip-flop (in qb_lram) -> one fan-out
//          register -> m
// The data of a map line is replicated over the quarters of the write word (only quarter q is enabled); a pad line is
// zero data.  Loads of both contexts never write in one cycle (the port arbiter of qb_act2 grants one).
module qba2_lbb import qba2_lb_pkg::*; #(parameter int NCP = 5, parameter int NQ = 4, parameter int NL = 32) (
    input  logic            clk, rst_n,
    input  qba2_wev_t       wev,
    input  logic            wctx,
    input  logic [511:0]    rdq,
    input  logic [2047:0]   sdq,
    input  logic            rctx,
    input  logic [2:0]      rbase,
    output logic [16383:0]  m);
    localparam int NG = 2048 / NL;                  // groups (bit lanes of one slice group)
    localparam int GQ = NG / NQ;                    // groups per quarter of the write word
    // write: write-word register (one sink per bit), one address / enable register per group
    logic [2047:0]      wd, wdq;
    logic [NQ-1:0]      wqm;
    logic [NG-1:0]      we;
    logic [NG-1:0][3:0] wa;
    logic [NQ-1:0][GQ-1:0] we_q;                    // enable of quarter q, one copy per group
    assign wd = wev.zero ? 2048'd0 : wev.s ? sdq : {NQ{rdq}};
    always_comb for (int q = 0; q < NQ; q++) wqm[q] = wev.v && (wev.s || wev.q == 2'(q));
    always_ff @(posedge clk) wdq <= wd;
    qb_rep #(.W(4), .N(NG)) u_wa (.clk, .rst_n(1'b1), .en(1'b1), .d({wctx, wev.row}), .q(wa));
    for (genvar q = 0; q < NQ; q++) begin : g_we
        qb_rep #(.W(1), .N(GQ), .RST(1)) u_we (.clk, .rst_n, .en(1'b1), .d(wqm[q]), .q(we_q[q]));
    end
    assign we = we_q;
    // read: one address register per group and port
    logic [NG-1:0][NCP-1:0][3:0] ra;
    logic [NCP-1:0][3:0]         ra_d;
    always_comb for (int k = 0; k < NCP; k++) ra_d[k] = {rctx, 3'(rbase + 3'(k))};
    qb_rep #(.W(NCP * 4), .N(NG)) u_ra (.clk, .rst_n(1'b1), .en(1'b1), .d(ra_d), .q(ra));
    for (genvar g = 0; g < NG; g++) begin : g_g
        logic [NCP-1:0][NL-1:0] q_g;
        qb_lram #(.W(NL), .NR(NCP)) u_ram (.clk, .we(we[g]), .wa(wa[g]), .wd(wdq[NL * g +: NL]), .ra(ra[g]), .q(q_g));
        for (genvar k = 0; k < NCP; k++) begin : g_k
            always_ff @(posedge clk) m[2048 * k + NL * g +: NL] <= q_g[k];
        end
    end
    assign m[16383:2048 * NCP] = '0;
endmodule

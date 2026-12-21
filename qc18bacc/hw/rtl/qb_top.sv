// qb_top: QC18B-ACC top level, R3a (ARCH.md v1.2 RTL plan R3, without the head): qb_core (CREG 1, WTP 1, FTP 1,
// PPOP 1, WAVE 1) + qb_act2 (supply config C) + behavioural macros of the chosen geometries + descriptor sequencer +
// PPU write-back.  Image in the macros -> block 7's output stream in S (pool / FC = R3b).
//
// Time base: `now` = the compiler's model time (compile/supply.py config C with the write-back latency hook, exported
// by hw/tb/export_top.py); qb_act2 sees pass commands / tile tokens / load permissions on the model's cycles, so every
// item issues on the model's cycle (R2b contract).  DI = 2 + AP + LBD + DIST: item issued at i -> core ctl / codes at
// i + DI, act at i + DI + 1 (qb_act2 act at i + 3 + AP + LBD, LBD = QBA2_LBD of qb_act2.sv, then DIST distribution
// registers).  The core is the wavefront array (WAVE 1): its outputs are SK = QBC_SKEW(8) cycles later than the broadcast
// array's, so every write-back time below is relative to D = DI + SK (the model's write-back latency, rtl_lat.py).
// Model capture time cap -> core ctl cycle cap + DI; model drain start ds -> lane cycle e = ds + D + 4 (PPU port t = e - 1);
// outputs: b2 at cap + D + 4, fused f_y at e + 4 + k, wide w_y at e + 5 + k (FTP / WTP).  hw/tb/export_top.py lats() = these + write register,
// built for the D given as --lat-d (the vectors carry it; tb_qb_chip / tb_qb_top $fatal unless it equals this D).
//
// Macros (behavioural, registered boundaries: address / data registers in front, output register behind; qb_act2's
// m_ra / s_ra are already its registered outputs and rdq / sdq its output registers):
//   weights  rf_sp 204 x 144 x 48 (16 lanes x 3 deep), row = item codes (2304 b) of (pass, ct, chunk)
//   S        rf_2p 256 x 128 x 32 (1R + 1W per lane, bit-write mask), 16-b entries
//   B1, B2   rf_2p 128 x 128 x 4 each (512-b line), IMG rf_sp 128 x 128 x 4
//   params   one set (64 channel records) per (pass, ct) per word (deviation: see results/r3a.md)
// S layout:  stream (flat entry e = pixel * C + c, as the dataflow): address e >> 8, lane 8 (((e >> 6) & 3) ^ h(a)) +
//            ((e >> 3) & 7), entry e & 7, h(a) = (a ^ a >> 1) & 3 (XOR swizzle: the 4 pixels x 64 channels of a fused
//            drain cycle / hm job and the 32 values of a wide step hit distinct lanes for C = 64..512).
//            HQ (logical 128 + 8 pl + g, compile/layout_s.py) on lanes 0..15 at the same address, logical lane l at
//            physical (l + 2 pl + (g & 1)) & 15 (hm writes 16 lane-words / cycle on distinct lanes).
//            HQD (192 + 2 pl + h) on lanes 16..31 at 128 + 2 pl + h, Z (208 + 4 pl + q) on lanes 16..31 at 144 + 4 pl
//            + q, logical lane l at 16 + ((l + rD(pl)) & 15), rD = (pl & 3) + 8 (pl >> 2).
//            block-6 r (b6.sc -> b6.c2, 19 b as lo / hi entries): lanes 0..15, step k of channel tile ct at index
//            16 ct + (k >> 1) -> address 64 + idx (idx < 64) / 128 + idx, lane 8 (k & 1) + 2 q + (col >> 2), entries
//            2 (col & 3) + {lo, hi}.  No read-port conflicts by construction (asserted: err).
// Map layout: compile/layout.py lines; physical macro (m + f(line)) & 3, f = (line ^ line >> 1) & 1 for B1 / B2 (the
//            two chunk words of a fused drain cycle hit distinct macros), IMG unswizzled.
// R3b hook (parameter R3B, default 0 = R3a as above): R3B = 1 replaces the per-image time-triggered queues by the
// image-independent sequencer qb_seq (hw/rtl/qb_seq.sv: static issue order + stamp scoreboard + runtime gating; pass
// starts on done, tile tokens, load permissions, capture / PPU job events) and the one-set-per-word params model by
// qb_prm (9 x rf_sp 240 x 144 bank, staged per consumer; per-pass common pf / pw bits in the pass table [93:89]).
// R3c hook (parameter HSEL, default 0 = as above): HSEL = 1 switches a macro's address mux to the host address only
// on a host write of that macro (h_we && h_sel == its select) instead of on any h_we, so the host can load the next
// image into IMG while the image runs (qb_chip, hw/rtl/qb_chip.sv) without disturbing the weight / params reads.
// R4 hook (define QB_TECH, default off): synthesis / tech build of qb_chip (R3B = 1).  The R3a-only memories (pass
// queues pq / tq / cq / fq / wq, load table lt, one-set-per-word params prm: ~0.7 Mb of flops, dead when R3B = 1) are
// neither written nor read (reads tied to 0), the bench read-back dbg_sq (hierarchical into the S model) is 0, and the
// behavioural qbt_rfsp / qbt_rf2p below are replaced by asic/tech/qb_mem_tech.sv (same ports, ARM macros).  R4 also
// renamed the functional taps used by qb_chip / qb_head: dbg_{fv,fpi,fct,fk,fy} -> wb_* (fused write-back bus),
// dbg_{aeot,actx,apic0,apic1} -> ae_{eot,ctx,pic0,pic1} (act-supply tile ends).
// R4b hooks (defines, defaults = R4): QB_SEQ_RT = 1 builds the retimed sequencer hw/rtl/qb_seq_rt.sv (same cycles;
// in simulation the R3b qb_seq runs in lockstep and any output difference sets err; QBT_NOLOCK disables it),
// QB_SEQ_LSW = stored load-permission age width (qb_seq_rt), QB_PRM_NFF / NFW / NFT = qb_prm fetch-list depths,
// QB_TOP_SROT = 1: the act-port S read rotation (s_q) as a group mux + log rotator (same function, less area),
// QB_TOP_WBR = 1: the S write requests (stream / HQ / HQD / Z / r / b6.c2) as lane-group selects + log rotators.
// R7e hook QB_TOP_RSH = 1 (default 0; meaningful with QB_TOP_WBR = QB_TOP_SROT = 1, results/r7e.md): (a) the HQ write
// rotation (xw by l0) and the act-port S-read rotation (s_q by s_rot_q) on one shared 2048-b log rotator, selected per
// cycle by the hm write (they never co-occur by the schedule, results/r7d.md; simulation-only check: S-read data cycle
// and hm write in one cycle sets err), (b) HQD (xd, bq) and Z (xz, bz) on one 16 x 64-b payload + 8-b address rotator,
// Z priority (exactly the old output mux for all inputs).  Same cycles, same function.  Mutant QBT_MUT_RSH: S read
// rotated by the HQ shift.
// R8a hook QB_TOP_WBQ = 1 (default 0; needs QB_TOP_WBR = 1, results/r8a.md): the core's fused / wide outputs (f_y, w_y,
// late column-block outputs) are registered once and the WBR S write requests (incl. the HQ packing into the shared
// rotator) are formed one cycle later from them and the tags one delay stage later, driving the S macro write ports
// directly (the S boundary write registers go away): the macro write cycle and values are unchanged.  Request gating
// uses the registered tags (fo.v / wo.v; f_vld_o / w_vld_o must equal them, else err as before).  The slice-flag hits
// stay at the request cycle (OR of f_y / w_y bits); QB_TOP_WBQ = 2: they too come from the registered outputs (flags
// one cycle later).  Stream-write addresses / lane groups (pass-table lookup) are computed from the early tag and
// registered.  WBQ turns off R7e's shared HQ / S-read rotator (a) (QB_TOP_RSH (b) stays): HQ gets its own rotator
// again, so no S-read -> S-write path through a shared rotator.  The b2 capture FIFO is enabled by the tag (bo.v &&
// bo.cmp) instead of the late b2_vld; the core-valid vs tag checks are registered (both directions).  The map
// (B1 / B2) write timing is unchanged.  Mutant QBT_MUT_WBQ: tags one stage early.
// R8a hook QB_TOP_FPR = 1 (default 0): the slice-flag port to qb_act2 (f_clr / f_we / f_nz / f_bank / f_idx, a 200-b
// find-first) is registered (qb_act2 sees it one cycle later; the queue's own clear is unchanged), and the sticky err
// takes its inputs through one register (err one cycle later).
// R8d hooks (defaults 0, results/r8d.md): QB_TOP_WBK = 1 (needs WBQ + RSH): the tag-derived S write controls (lane
// enables, addresses, per-lane data-source selects, mask classes, rotation amounts, request conflict) computed from
// the early tags and registered (g_wbk), and the macro read / write conflict compares + host IMG check from registered
// port copies (err one cycle later; err inputs registered as FPR).  QB_TOP_FFT = 1: log-depth find-first on the
// slice-flag queue (ff128).  QB_COL_B2R = 1 (qb_core too, needs WBQ): b2 registered at the column-block pins, b2r a
// wire.  All exact, same cycles.  Mutants QBT_MUT_WBK, QBT_MUT_WBKE, QBT_MUT_FFT = 1 / 2, QBT_MUT_B2R.
// FPGA hook (parameter RT, default 0): RT = 1 (qb_chip) adds one reset-tree level, a register copy of rst_n per
// region (glue, u_act, u_core, sequencer, u_prm; g_rtr): every reset here is released one clock edge after rst_n.
// R6a hook (parameter HPW, default 0 = the wide host port above): HPW > 0 (qb_chip define QB_HPW, results/r6a.md) =
// narrow host port: one macro word per write, h_data[HPW-1:0] = data, h_data[HPW +: 5] = lane (all other h_data bits
// unused).  Weights (h_sel 0): lane 0..15 = weight lane l (144 b), through a registered daisy chain of 8 stages along
// the weight-macro row (stage s = lanes 2s, 2s + 1; write lands s + 1 cycles after this port); IMG (h_sel 2): lane
// 0..3 = IMG macro m (128 b), one register stage (lands + 1); params bank (h_sel 1): lane 0..8 = bank macro m, chain in
// qb_prm (3 stages of 3 macros).  Other selects: unchanged (data <= 96 b in h_data[95:0]).  Requires HSEL = 1.  A host
// IMG write landing in a cycle the stem reads IMG sets err (single-port macro).
`ifndef QB_SEQ_NT
`define QB_SEQ_NT 1024
`endif
`ifndef QB_SEQ_NLT
`define QB_SEQ_NLT 1024
`endif
`ifndef QB_SEQ_DSCM
`define QB_SEQ_DSCM 0
`endif
`ifndef QB_SEQ_RT
`define QB_SEQ_RT 0
`endif
`ifndef QB_SEQ_LSW
`define QB_SEQ_LSW 16
`endif
`ifndef QB_TOP_SROT
`define QB_TOP_SROT 0
`endif
`ifndef QB_TOP_WBR
`define QB_TOP_WBR 0
`endif
`ifndef QB_TOP_RSH
`define QB_TOP_RSH 0
`endif
`ifndef QB_TOP_WBQ
`define QB_TOP_WBQ 0
`endif
`ifndef QB_TOP_FPR
`define QB_TOP_FPR 0
`endif
`ifndef QB_COL_B2R
`define QB_COL_B2R 0
`endif
`ifndef QB_TOP_PTR
`define QB_TOP_PTR 0
`endif
`ifndef QB_TOP_WBK
`define QB_TOP_WBK 0
`endif
`ifndef QB_TOP_FFT
`define QB_TOP_FFT 0
`endif
`ifndef QB_PRM_NFF
`define QB_PRM_NFF 256
`endif
`ifndef QB_PRM_NFW
`define QB_PRM_NFW 256
`endif
`ifndef QB_PRM_NFT
`define QB_PRM_NFT 256
`endif
// R9c (results/r9c.md): QB_PRM_COL 1 = column-local params bank layout (qb_prm COL, compile/prm_col.py); the program's
// p_rows.txt must be in the column layout (prm_col.py convert / export_top2.py --prm-col).  Default 0 = as before.
`ifndef QB_PRM_COL
`define QB_PRM_COL 0
`endif
// R10a (results/r10a.md): QB_WB_COL 1 = column-local int8 write-back (g_wbc; needs QB_TOP_WBQ + QB_TOP_SROT; qb_act2 too).
// Physical S layout of HQ / HQD / Z changes (logical words, addresses s_ra, slice flags and the program are unchanged;
// compile/layout_s.py phys_col): column c's f_y / w_y only write S lanes 8 r + c.  Lane l = 8 r + c (row r, column c).
//   HQ  (pl, g = 2 ct + j): column 4 j + cc holds its 8 ch x 64 px as 4 lane-words, tile tp (16 px) in row (tp + pl) & 3,
//       address rows 0-1: 128 + 4 pl + ct, rows 2-3: 176 + 4 pl + ct, in-lane bit 32 k + 8 q + i (px 16 tp + 4 k + q).
//   HQD (pl, h): row 2 + ((oy ^ pl) & 1), address 128 + 2 pl + h, in-lane 64 (ct & 1) + 32 (oy >> 1) + 8 ox + i
//       (a ct pair of one oy = one 64-b write; the hub reassembles slot (2 (ct & 1) + j, cc) = 4 oy x 32 b, row-local).   Z (pl, q4): rows 2 + ((ct & 1) ^ pl[0]), address 144 + 4 pl + q4, in-lane 32 y + 8 q + i.
// Writes are buffered per column (HQ: 128 b x 8 planes + 32-b slice-0 side copy, written 2 per row in the next free
// cycles, at the latest in the next hm job's k = 0 / 1; HQD: even / odd ct fragments 2 x 32 b x 8 planes + even side
// copy, a ct pair written after the odd job's k = 1, 4 per row 2 / 3, HQ first; Z: 32 b x 8 planes, a 4-cycle group
// written in the next 4 cycles, 1 per row 2 / 3 per cycle).  Rows 2 / 3 are fully used during back-to-back hm jobs.  Read: the hub selects 16 lanes
// (slot 4 G + cc <- lane 8 R(G) + 4 J(G) + cc, per-row-pair address); qb_act2 applies the fixed transpose T (slot 4 G + a,
// bit 32 b + 8 q + i -> logical lane 4 G + b, bit 32 q + 8 a + i) to every S word.  Same cycles (writes land within the
// model's 8-cycle int8 RAW margin); err on a late / conflicting buffered write.  Mutant QBT_MUT_WBC: HQ row off by one.
`ifndef QB_WB_COL
`define QB_WB_COL 0
`endif
module qb_top #(parameter int DIST = 1, parameter int AP = 1, parameter bit R3B = 0, parameter bit HSEL = 0,
              parameter int HPW = 0, parameter bit RT = 0) (
    input  logic          clk, rst_n,
    input  logic          go,                      // start of an image (descriptors / macros loaded)
    // host load port (descriptor memories, weights, params, image)
    input  logic          h_we,
    input  logic [3:0]    h_sel,                   // 0 weights 1 params 2 image 3 PT 4 P0 5 P1 6 TQ 7 CQ 8 FQ 9 WQ 10 LT 15 counts
    input  logic [9:0]    h_addr,
    input  logic [5188:0] h_data,
    output logic [15:0]   now,
    output logic          err,
    // fused write-back bus wb_* and act tile ends ae_* (functional: qb_chip / qb_head); dbg_*: bench taps only
    output logic          wb_fv, dbg_wv, dbg_bv,
    output logic [4:0]    wb_fpi, dbg_wpi, dbg_bpi,
    output logic [6:0]    dbg_ftp,
    output logic [3:0]    wb_fct,
    output logic [1:0]    wb_fk,
    output logic [4351:0] wb_fy,
    output logic [255:0]  dbg_fb,
    output logic [607:0]  dbg_wy,
    output logic [31:0]   dbg_wb,
    output logic [1023:0] dbg_b2,
    output logic          dbg_av, ae_ctx, ae_eot, dbg_af, dbg_aneg, dbg_astem, dbg_ag3n,
    output logic [2:0]    dbg_apl, dbg_act_ct,
    output logic [3:0]    dbg_ach,
    output logic [5:0]    dbg_atile,
    output logic [4607:0] dbg_act,
    output logic [4:0]    ae_pic0, ae_pic1,
    input  logic [7:0]    dbg_sa,                  // bench read-back of S (all lanes of one address)
    output logic [4095:0] dbg_sq
);
    localparam int DI = 2 + AP + `QBA2_LBD + DIST;           // item issue -> core ctl (input side)
    localparam int SK = `QBC_SKEW(8);                        // wavefront skew of the core (WAVE 1): its outputs are SK later
    localparam int D = DI + SK;                           // item issue -> write-back timing of the model (output side)
    localparam bit WBQ = `QB_TOP_WBQ != 0;                // R8a (see g_wbq)
    localparam bit WBQF = `QB_TOP_WBQ == 2;               // R8a: slice-flag hits from the registered outputs too
    localparam bit RSHA = `QB_TOP_RSH != 0 && !WBQ;       // R8a: shared HQ / S-read rotator (R7e (a)) only without WBQ
    localparam bit WBK = `QB_TOP_WBK != 0;                // R8d: tag-derived S write controls registered (g_wbk)
    initial if (WBK && !(WBQ && `QB_TOP_RSH != 0)) $fatal(1, "qb_top: QB_TOP_WBK needs QB_TOP_WBQ and QB_TOP_RSH");
    initial if (`QB_COL_B2R != 0 && !WBQ) $fatal(1, "qb_top: QB_COL_B2R needs QB_TOP_WBQ");
    initial if (WBQ && !`QB_TOP_WBR) $fatal(1, "qb_top: QB_TOP_WBQ needs QB_TOP_WBR");
    localparam bit WBC = `QB_WB_COL != 0;                 // R10a: column-local int8 write-back (g_wbc)
    initial if (WBC && !(WBQ && `QB_TOP_SROT != 0)) $fatal(1, "qb_top: QB_WB_COL needs QB_TOP_WBQ and QB_TOP_SROT");
    localparam int NLF = 256, NLW = 32;
    initial if (DI < 4) $fatal(1, "qb_top: AP + DIST must be >= 2");
    // reset regions (RT hook): rst_g glue of this module, rr[1] u_act, rr[2] u_core, rr[3] sequencer (+ its lockstep
    // model), rr[4] u_prm (rr[0] = rst_g).  RT = 1: one register copy of rst_n per region (qb_rep, reset by rst_n, d = 1:
    // asserts with rst_n, de-asserts one clock edge after it), a level of qb_chip's reset tree; RT = 0: every region
    // takes rst_n.
    logic [4:0] rr;
    logic       rst_g;
    if (RT) begin : g_rtr
        qb_rep #(.W(1), .N(5), .RST(1)) u_rr (.clk, .rst_n, .en(1'b1), .d(1'b1), .q(rr));
    end else begin : g_nrtr
        assign rr = {5{rst_n}};
    end
    assign rst_g = rr[0];

    // ================================================================ descriptor memories (host-loaded)
    logic [95:0] pt [32];
    logic [20:0] pq [2][32];
    logic [16:0] tq [1024];
    logic [32:0] cq [1024];
    logic [31:0] fq [1024];
    logic [31:0] wq [64];
    logic [41:0] lt [1024];
    logic [10:0] n_pq [2], n_tq, n_cq, n_fq, n_wq;
    logic [5188:0] prm [128];
`ifndef QB_TECH
    always_ff @(posedge clk)
        if (h_we) unique case (h_sel)
            4'd1:  prm[h_addr[6:0]] <= h_data;
            4'd3:  pt[h_addr[4:0]] <= h_data[95:0];
            4'd4:  pq[0][h_addr[4:0]] <= h_data[20:0];
            4'd5:  pq[1][h_addr[4:0]] <= h_data[20:0];
            4'd6:  tq[h_addr] <= h_data[16:0];
            4'd7:  cq[h_addr] <= h_data[32:0];
            4'd8:  fq[h_addr] <= h_data[31:0];
            4'd9:  wq[h_addr[5:0]] <= h_data[31:0];
            4'd10: lt[h_addr] <= h_data[41:0];
            4'd15: unique case (h_addr[2:0])
                       3'd0: n_pq[0] <= h_data[10:0];
                       3'd1: n_pq[1] <= h_data[10:0];
                       3'd2: n_tq <= h_data[10:0];
                       3'd3: n_cq <= h_data[10:0];
                       3'd4: n_fq <= h_data[10:0];
                       3'd5: n_wq <= h_data[10:0];
                       default: ;
                   endcase
            default: ;
        endcase
`else
    always_ff @(posedge clk) if (h_we && h_sel == 4'd3) pt[h_addr[4:0]] <= h_data[95:0];
`endif
    // pass-table fields
    function automatic logic [3:0] pt_cfg  (input logic [88:0] w); return w[3:0];   endfunction
    function automatic logic [4:0] pt_nch  (input logic [88:0] w); return w[8:4];   endfunction
    function automatic logic [3:0] pt_nct  (input logic [88:0] w); return w[12:9];  endfunction
    function automatic logic [6:0] pt_ntl  (input logic [88:0] w); return w[19:13]; endfunction
    function automatic logic       pt_i8   (input logic [88:0] w); return w[20];    endfunction
    function automatic logic       pt_stem (input logic [88:0] w); return w[21];    endfunction
    function automatic logic [8:0] pt_sb   (input logic [88:0] w); return w[30:22]; endfunction
    function automatic logic [3:0] pt_kind (input logic [88:0] w); return w[34:31]; endfunction  // stem bc1 bsc bc2 hm wc1 wsc wc2
    function automatic logic [1:0] pt_src  (input logic [88:0] w); return w[36:35]; endfunction  // B1 B2 IMG S
    function automatic logic [9:0] pt_wb   (input logic [88:0] w); return w[46:37]; endfunction
    function automatic logic [4:0] pt_wr   (input logic [88:0] w); return w[51:47]; endfunction
    function automatic logic [2:0] pt_lgc  (input logic [88:0] w); return w[54:52]; endfunction  // log2(C / 64)
    function automatic logic [2:0] pt_lgw  (input logic [88:0] w); return w[57:55]; endfunction  // log2(W out)
    function automatic logic [9:0] pt_pb   (input logic [88:0] w); return w[67:58]; endfunction
    function automatic logic       pt_b1   (input logic [88:0] w); return w[68];    endfunction
    function automatic logic [9:0] pt_lb   (input logic [88:0] w); return w[78:69]; endfunction
    function automatic logic [9:0] pt_lc   (input logic [88:0] w); return w[88:79]; endfunction
    function automatic logic [1:0] h2 (input logic [7:0] a); return a[1:0] ^ a[2:1]; endfunction
    function automatic logic [3:0] rotd (input logic [2:0] pl); return {pl[2], 1'b0, pl[1:0]}; endfunction
    function automatic logic       fsw (input logic [6:0] line); return line[0] ^ line[1]; endfunction

    // ================================================================ time base, queues
    logic run;
    logic [2:0] clr;                                     // flag-store clear sequence at go
    always_ff @(posedge clk or negedge rst_g)
        if (!rst_g) begin run <= 1'b0; now <= '0; end
        else if (go) begin run <= 1'b1; now <= '0; end
        else if (run) now <= now + 16'd1;
    logic [10:0] p_ptr [2], t_ptr, c_ptr, f_ptr, w_ptr;
`ifndef QB_TECH
    wire [20:0] ph0 = pq[0][p_ptr[0][4:0]], ph1 = pq[1][p_ptr[1][4:0]];
    wire [16:0] th = tq[t_ptr[9:0]];
    wire [32:0] chd_a = cq[c_ptr[9:0]];
`else
    wire [20:0] ph0 = '0, ph1 = '0;
    wire [16:0] th = '0;
    wire [32:0] chd_a = '0;
`endif
`ifndef QB_TECH
    wire [31:0] fh_a = fq[f_ptr[9:0]], wh_a = wq[w_ptr[5:0]];
`else
    wire [31:0] fh_a = '0, wh_a = '0;
`endif
    wire [1:0] p_fire_a = {run && p_ptr[1] < n_pq[1] && ph1[20:5] == now, run && p_ptr[0] < n_pq[0] && ph0[20:5] == now};
    wire t_fire = run && t_ptr < n_tq && th[16:1] == now;
    wire c_fire_a = run && c_ptr < n_cq && chd_a[32:17] == now;
    wire f_fire_a = run && f_ptr < n_fq && fh_a[31:16] == now;
    wire w_fire_a = run && w_ptr < n_wq && wh_a[31:16] == now;
    // R3B: the same events from qb_seq (g_r3b below)
    logic [1:0]  s_pfire, s_tgo, s_lok;
    logic [4:0]  s_ppi [2];
    logic [15:0] s_lseq0, s_lseq1, s_fjob, s_wjob;
    logic        s_cfire, s_ccmp, s_ffire, s_wfire;
    logic [4:0]  s_cpi;  logic [6:0] s_ctp;  logic [3:0] s_cct;
    wire [1:0]  p_fire = R3B ? s_pfire : p_fire_a;
    wire        c_fire = R3B ? s_cfire : c_fire_a;
    wire        f_fire = R3B ? s_ffire : f_fire_a;
    wire        w_fire = R3B ? s_wfire : w_fire_a;
    wire [32:0] chd = R3B ? {16'd0, s_cct, s_ctp, s_cpi, s_ccmp} : chd_a;
    wire [31:0] fh = R3B ? {16'd0, s_fjob} : fh_a, wh = R3B ? {16'd0, s_wjob} : wh_a;
    always_ff @(posedge clk or negedge rst_g)
        if (!rst_g) begin p_ptr[0] <= '0; p_ptr[1] <= '0; t_ptr <= '0; c_ptr <= '0; f_ptr <= '0; w_ptr <= '0; end
        else if (go) begin p_ptr[0] <= '0; p_ptr[1] <= '0; t_ptr <= '0; c_ptr <= '0; f_ptr <= '0; w_ptr <= '0; end
        else begin
            if (p_fire[0]) p_ptr[0] <= p_ptr[0] + 11'd1;
            if (p_fire[1]) p_ptr[1] <= p_ptr[1] + 11'd1;
            if (t_fire) t_ptr <= t_ptr + 11'd1;
            if (c_fire) c_ptr <= c_ptr + 11'd1;
            if (f_fire) f_ptr <= f_ptr + 11'd1;
            if (w_fire) w_ptr <= w_ptr + 11'd1;
        end

    // ================================================================ qb_act2 + its R3 interface
    logic [1:0]       start, busy, done, tgo, l_ok;
    logic [1:0][3:0]  c_cfg, c_nct;
    logic [1:0][4:0]  c_nchunk;
    logic [1:0][6:0]  c_ntile;
    logic [1:0]       c_int8, c_stem;
    logic [1:0][8:0]  c_base;
    logic [15:0]      l_seq0, l_seq1;
    logic [9:0]       l_pos0, l_pos1;
    logic             f_clr, f_we, f_nz;
    logic [1:0]       f_bank;
    logic [6:0]       f_idx;
    logic             fa_clr, fa_we, fa_nz;              // R8a FPR: flag port as seen by qb_act2
    logic [1:0]       fa_bank;
    logic [6:0]       fa_idx;
    logic             m_ren, m_ctx, s_ren, s_ctx, a_err;
    logic [8:0]       m_ra;
    logic [31:0][7:0] s_rac;                               // qb_act2 S read address, one copy per S bank (lane)
    wire  [7:0]       s_ra = s_rac[0];
    logic [511:0]     m_q;
    logic [2047:0]    s_q;
    logic             d_vld, d_first, d_eot, d_neg, d_stem, d_g3n, d_ctx;
    logic [2:0]       d_plane, d_ct;
    logic [3:0]       d_chunk;
    logic [5:0]       d_tile;
    logic [4607:0]    a_act;
    logic             a_vld, a_first, a_eot, a_neg, a_stem, a_g3n, a_ctx;
    logic [2:0]       a_plane, a_ct;
    logic [3:0]       a_chunk;
    logic [5:0]       a_tile;

    logic [4:0] cpi [2];                                 // pass of each context
    logic [1:0] cval;
    logic [9:0] lptr [2], lend [2];
    logic [2:0] fl_quiet;                                // per flag bank: queue empty for >= 2 cycles
    for (genvar c = 0; c < 2; c++) begin : g_cx
        wire [20:0] ph_a = c ? ph1 : ph0;
        wire [4:0]  ph = R3B ? s_ppi[c] : ph_a[4:0];
        wire [88:0] pw_ = pt[ph[4:0]];
        assign start[c]    = p_fire[c];
        assign c_cfg[c]    = pt_cfg(pw_);
        assign c_nchunk[c] = pt_nch(pw_);
        assign c_nct[c]    = pt_nct(pw_);
        assign c_ntile[c]  = pt_ntl(pw_);
        assign c_int8[c]   = pt_i8(pw_);
        assign c_stem[c]   = pt_stem(pw_);
        assign c_base[c]   = pt_sb(pw_);
        assign tgo[c]      = R3B ? s_tgo[c] : t_fire && th[0] == c[0];
        // load permission: first table entry whose position is beyond the loader's (one step per cycle)
        wire [9:0]  pos = c ? l_pos1 : l_pos0;
`ifndef QB_TECH
        wire [41:0] e0 = lt[lptr[c]];
`else
        wire [41:0] e0 = '0;
`endif
        wire [9:0]  cur = (lptr[c] < lend[c] && e0[9:0] <= pos) ? lptr[c] + 10'd1 : lptr[c];
`ifndef QB_TECH
        wire [41:0] e1 = lt[cur];
`else
        wire [41:0] e1 = '0;
`endif
        wire        i8 = pt_i8(pt[cpi[c]]);
        wire [3:0]  cf = pt_cfg(pt[cpi[c]]);
        assign l_ok[c] = R3B ? s_lok[c] : cval[c] && !start[c] && cur < lend[c] && e1[9:0] > pos && now >= e1[25:10] &&
                         (!i8 || fl_quiet[cf == 4'd8 ? 0 : cf == 4'd9 ? 1 : 2]);
        if (c == 0) begin : g_seq0 assign l_seq0 = R3B ? s_lseq0 : e1[41:26]; end
        else begin : g_seq1 assign l_seq1 = R3B ? s_lseq1 : e1[41:26]; end
        always_ff @(posedge clk or negedge rst_g)
            if (!rst_g) begin cval[c] <= 1'b0; cpi[c] <= '0; lptr[c] <= '0; lend[c] <= '0; end
            else if (start[c]) begin
                cval[c] <= 1'b1; cpi[c] <= ph[4:0]; lptr[c] <= pt_lb(pw_); lend[c] <= pt_lb(pw_) + pt_lc(pw_);
            end else lptr[c] <= cur;
    end

    qb_act2 #(.ACT_PIPE(AP), .NSR(32)) u_act (
        .clk, .rst_n(rr[1]), .start, .c_cfg, .c_nchunk, .c_nct, .c_ntile, .c_int8, .c_stem, .c_base, .busy, .done, .tgo, .l_ok,
        .l_seq0, .l_seq1, .l_pos0, .l_pos1, .f_clr(fa_clr), .f_we(fa_we), .f_nz(fa_nz), .f_bank(fa_bank), .f_idx(fa_idx), .m_ren, .m_ra, .m_ctx, .m_q, .s_ren,
        .s_ra(s_rac), .s_ctx, .s_q, .d_vld, .d_first, .d_eot, .d_neg, .d_stem, .d_g3n, .d_ctx, .d_plane, .d_chunk, .d_ct,
        .d_tile, .act(a_act), .a_vld, .a_first, .a_eot, .a_neg, .a_stem, .a_g3n, .a_ctx, .a_plane, .a_chunk, .a_ct,
        .a_tile, .err(a_err));

    // ================================================================ act distribution (DIST registered stages)
    logic [4607:0] actd [DIST + 1];
    assign actd[0] = a_act;
    for (genvar k = 0; k < DIST; k++) begin : g_dist
        qbt_dreg #(4608) u_d (.clk, .d(actd[k]), .q(actd[k + 1]));
    end

    // ================================================================ weights: rf_sp 204 x 144, 16 lanes x 3 deep
    logic        w_req;
    logic [9:0]  w_row;
    always_comb begin : b_p
        logic [88:0] p;
        p = pt[cpi[d_ctx]];
        w_req = d_vld;
        w_row = pt_wb(p) + 10'(d_ct) * 10'(pt_wr(p)) + (pt_stem(p) ? 10'd0 : 10'(d_chunk));
    end
    logic        w_ren_q;
    logic [7:0]  w_a_q;
    logic [1:0]  w_d_q;
    always_ff @(posedge clk) begin                       // boundary: address registers
        w_ren_q <= w_req;
        w_a_q   <= 8'(w_row % 10'd204);
        w_d_q   <= 2'(w_row / 10'd204);
    end
    // FPGA Fmax: the address registers again as one copy per weight lane l (its 3 deep macros = one BRAM column; qb_rep,
    // issue + 2), and the lane's depth select one stage later (w_d_m); the codes go from the macro outputs through the
    // lane's depth mux straight to the core's code port register (qb_core CREG 1), no output register here: codes reach
    // the core port in the same cycle as before (address register + output register -> address register + lane copy).
    // Mutant QBT_MUT_WC: lane 5 addressed from the shared register (one cycle early) instead of its copy.
    logic [15:0][10:0] w_c;                              // lane l: {ren, depth[1:0], row[7:0]}
    logic [1:0]  w_d_m [16];
    qb_rep #(.W(11), .N(16)) u_wc (.clk, .rst_n(1'b1), .en(1'b1), .d({w_ren_q, w_d_q, w_a_q}), .q(w_c));
    wire hw_w = HSEL ? (h_we && h_sel == 4'd0) : h_we;      // host owns the weight-macro address
    wire hw_i = HSEL ? (h_we && h_sel == 4'd2) : h_we;      // host owns the IMG address
    logic [143:0] wqm [16][3];
    logic [2303:0] cd_m;
    // per-lane host write (wide port: all lanes at once from h_data; R6a narrow port: daisy-chain stage l / 2)
    logic        hw_wl [16], we_wl [16];
    logic [9:0]  ha_wl [16];
    logic [143:0] hd_wl [16];
    if (HPW == 0) begin : g_hww
        for (genvar l = 0; l < 16; l++) begin : g_l
            assign hw_wl[l] = hw_w;  assign we_wl[l] = h_we && h_sel == 4'd0;  assign ha_wl[l] = h_addr;
            assign hd_wl[l] = h_data[144*l +: 144];
        end
    end else begin : g_hwn
        initial if (HPW < 144 || !HSEL) $fatal(1, "qb_top: HPW >= 144 and HSEL = 1 required");
        localparam int NWS = 8;                            // chain stages, 2 lanes each
        logic         wc_v [NWS];
        logic [3:0]   wc_l [NWS];
        logic [9:0]   wc_a [NWS];
        logic [143:0] wc_d [NWS];
        always_ff @(posedge clk or negedge rst_g)
            if (!rst_g) for (int s = 0; s < NWS; s++) wc_v[s] <= 1'b0;
            else begin
                wc_v[0] <= h_we && h_sel == 4'd0;
                for (int s = 1; s < NWS; s++) wc_v[s] <= wc_v[s - 1];
            end
        always_ff @(posedge clk) begin
            if (h_we && h_sel == 4'd0) begin wc_l[0] <= h_data[HPW +: 4]; wc_a[0] <= h_addr; wc_d[0] <= h_data[143:0]; end
            for (int s = 1; s < NWS; s++)
                if (wc_v[s - 1]) begin wc_l[s] <= wc_l[s - 1]; wc_a[s] <= wc_a[s - 1]; wc_d[s] <= wc_d[s - 1]; end
        end
        for (genvar l = 0; l < 16; l++) begin : g_l
`ifdef QBT_MUT_HPW
            wire sel_l = wc_l[l / 2][3:1] == 3'(l / 2);  // mutant: lane LSB ignored (both lanes of a stage written)
`else
            wire sel_l = wc_l[l / 2] == 4'(l);
`endif
            assign hw_wl[l] = wc_v[l / 2] && sel_l;  assign we_wl[l] = hw_wl[l];  assign ha_wl[l] = wc_a[l / 2];
            assign hd_wl[l] = wc_d[l / 2];
        end
    end
    for (genvar l = 0; l < 16; l++) begin : g_wl
        for (genvar dd = 0; dd < 3; dd++) begin : g_wd
`ifdef QBT_MUT_WC
            qbt_rfsp #(144, 204) u_m (.clk, .ren(w_c[l][10] && w_c[l][9:8] == dd), .we(we_wl[l] && ha_wl[l] / 10'd204 == dd),
                                      .a(hw_wl[l] ? 8'(ha_wl[l] % 10'd204) : (l == 5 ? w_a_q : w_c[l][7:0])),
                                      .wd(hd_wl[l]), .q(wqm[l][dd]));
`else
            qbt_rfsp #(144, 204) u_m (.clk, .ren(w_c[l][10] && w_c[l][9:8] == dd), .we(we_wl[l] && ha_wl[l] / 10'd204 == dd),
                                      .a(hw_wl[l] ? 8'(ha_wl[l] % 10'd204) : w_c[l][7:0]), .wd(hd_wl[l]), .q(wqm[l][dd]));
`endif
        end
        always_ff @(posedge clk) w_d_m[l] <= w_c[l][9:8];
        assign cd_m[144*l +: 144] = wqm[l][w_d_m[l]];   // codes at issue + 4
    end
    // align codes / item controls to the ctl cycle (issue + DI)
    logic [2303:0] cdp [DI - 3];
    assign cdp[0] = cd_m;
    for (genvar k = 0; k < DI - 4; k++) begin : g_cdp
        qbt_dreg #(2304) u_d (.clk, .d(cdp[k]), .q(cdp[k + 1]));
    end
    logic [7:0] ictl [DI + 1];                           // {g3n, stem, neg, plane[2:0], first, valid}, issue + k
    assign ictl[0] = '0;
    assign ictl[1] = {d_g3n, d_stem, d_neg, d_plane, d_first, d_vld};
    for (genvar k = 1; k < DI; k++) begin : g_ictl
        always_ff @(posedge clk or negedge rst_g) if (!rst_g) ictl[k + 1] <= '0; else ictl[k + 1] <= ictl[k];
    end

    // ================================================================ capture events (cap at model cap -> ctl cap + DI)
    typedef struct packed { logic v; logic cmp; logic [4:0] pi; logic [6:0] tp; logic [3:0] ct; } cev_t;
    cev_t cdl [D + 5];
    assign cdl[0] = c_fire ? '{v: 1'b1, cmp: chd[0], pi: chd[5:1], tp: chd[12:6], ct: chd[16:13]} : '0;
    for (genvar k = 0; k < D + 4; k++) begin : g_cdl
        always_ff @(posedge clk or negedge rst_g) if (!rst_g) cdl[k + 1] <= '0; else cdl[k + 1] <= cdl[k];
    end
    cev_t cct;
`ifdef QBT_MUT_CAP
    assign cct = cdl[DI - 1];                            // mutant: capture one cycle early
`else
    assign cct = cdl[DI];                              // ctl cycle
`endif
    logic [9:0] ctl;
    assign ctl = {cct.v && cct.cmp, cct.v && !cct.cmp, ictl[DI]};
    logic [1087:0] t2_q;
    always_ff @(posedge clk) begin : b_c1                // T2 at ctl + 2
        cev_t c1_;
        c1_ = cdl[DI + 1];
`ifndef QB_TECH
        t2_q <= prm[pt_pb(pt[c1_.pi]) + 10'(c1_.ct)][1087:0];
`else
        t2_q <= '0;
`endif
    end

    // ================================================================ PPU step streams
    // fused unit: a job (drain of stem / sc / c2 tile, or hm tile) fires at ds; step k (0..3) at ds + 1 + k
    typedef struct packed { logic v; logic hm; logic [2:0] kind; logic [4:0] pi; logic [6:0] tp; logic [3:0] ct; logic [4:0] k; } stp_t;
    stp_t fst, wst;
    logic [1:0] fk;  logic fbusy;  logic [4:0] wk;  logic wbusy;
    stp_t fjob, wjob;
    always_ff @(posedge clk or negedge rst_g)
        if (!rst_g) begin fbusy <= 1'b0; fk <= '0; wbusy <= 1'b0; wk <= '0; fjob <= '0; wjob <= '0; end
        else begin
            if (f_fire) begin : b_kd
                logic [3:0] kd;
                kd = pt_kind(pt[fh[4:0]]);
                fjob <= '{v: 1'b1, hm: kd == 4'd4, kind: kd[2:0], pi: fh[4:0], tp: fh[11:5], ct: fh[15:12], k: '0};
                fbusy <= 1'b1; fk <= '0;
            end else if (fbusy) begin
                fk <= fk + 2'd1;
                if (fk == 2'd3) fbusy <= 1'b0;
            end
            if (w_fire) begin : b_kd2
                logic [3:0] kd;
                kd = pt_kind(pt[wh[4:0]]);
                wjob <= '{v: 1'b1, hm: 1'b0, kind: kd[2:0], pi: wh[4:0], tp: wh[11:5], ct: wh[15:12], k: '0};
                wbusy <= 1'b1; wk <= '0;
            end else if (wbusy) begin
                wk <= wk + 5'd1;
                if (wk == 5'd31) wbusy <= 1'b0;
            end
        end
    always_comb begin
        fst = fjob; fst.v = fbusy; fst.k = {3'd0, fk};
        wst = wjob; wst.v = wbusy; wst.k = wk;
    end
    wire f_ovl = f_fire && fbusy && fk != 2'd3;           // model guarantees >= 4 cycles between fused jobs
    wire w_ovl = w_fire && wbusy && wk != 5'd31;
    stp_t fdl [D + 9], wdl [D + 10];
    assign fdl[0] = fst;
    assign wdl[0] = wst;
    for (genvar k = 0; k < D + 8; k++) begin : g_fdl
        always_ff @(posedge clk or negedge rst_g) if (!rst_g) fdl[k + 1] <= '0; else fdl[k + 1] <= fdl[k];
    end
    for (genvar k = 0; k < D + 9; k++) begin : g_wdl
        always_ff @(posedge clk or negedge rst_g) if (!rst_g) wdl[k + 1] <= '0; else wdl[k + 1] <= wdl[k];
    end
    // PPU ports at step + D + 2
    stp_t fp, wp, fpa, wpa;                              // fpa / wpa: the drain shift controls, SK cycles earlier (qb_core WAVE)
    assign fp = fdl[D + 2];
    assign wp = wdl[D + 2];
    assign fpa = fdl[DI + 2];
    assign wpa = wdl[DI + 2];
    logic f_vld, f_src, f_sh, p_ld, w_vld, w_sh, w_ld;
    assign f_vld = fp.v;
    assign f_src = fp.v && fp.hm;
    assign f_sh  = fpa.v && !fpa.hm && fpa.k != 5'd3;
    assign p_ld  = fp.v && (fp.hm || fp.k == 5'd0);
    assign w_vld = wp.v;
    assign w_sh  = wpa.v && wpa.k != 5'd31;
    assign w_ld  = wp.v && wp.k == 5'd0;
    logic [5188:0] pf_q;
    logic [5058:0] pw_q;
    always_ff @(posedge clk) begin : b_a_b                // parameter sets registered at step + D + 1
        stp_t a, b;
        a = fdl[D + 1]; b = wdl[D + 1];
`ifndef QB_TECH
        pf_q <= prm[pt_pb(pt[a.pi]) + (a.hm ? 10'd0 : 10'(a.ct))];
        pw_q <= prm[pt_pb(pt[b.pi]) + 10'(b.ct)][5058:0];
`else
        pf_q <= '0;
        pw_q <= '0;
`endif
    end

    // ================================================================ S: rf_2p 256 x 128 x 32
    logic [31:0]       s_mren, s_we;
    logic [7:0]        s_mra [32], s_wa [32];
    logic [127:0]      s_wd [32], s_wm [32], s_mq [32];
    logic [31:0]       s_rwc;                              // read + write of one address in one cycle (rf_2p: X)
    logic [7:0]        b_rwc;
    for (genvar l = 0; l < 32; l++) begin : g_s
        qbt_rf2p #(128, 256) u_m (.clk, .ren(s_mren[l]), .ra(s_mra[l]), .we(s_we[l]), .wa(s_wa[l]), .wd(s_wd[l]),
                                  .wm(s_wm[l]), .q(s_mq[l]), .conf(s_rwc[l]));
`ifndef QB_TECH
        assign dbg_sq[128 * l +: 128] = u_m.mem[dbg_sa];
`else
        assign dbg_sq[128 * l +: 128] = '0;
`endif
    end
    // ---- reader requests (registered boundary) for drains / hm / wide r, macro at request + 1, data at + 3
    logic [31:0]  rd_en, rd_en_q;
    logic [7:0]   rd_a [32], rd_a_q [32];
    // fused reads: bc2 s_in / r at step + D + 1 (s_rd at e + k + 1), hm x at step + D (s_rd at e + k)
    stp_t frd_d, frd_h, wrd;
    assign frd_d = fdl[D + 1];
    assign frd_h = fdl[D];
    assign wrd = wdl[D + 1];
    wire f_rconf = frd_d.v && !frd_d.hm && frd_d.kind == 3'd3 && frd_h.v && frd_h.hm;   // hm job right after a c2 drain
    logic [1:0] f_pg [4];                                  // physical lane group of pixel q (for the s_rd routing)
    logic       f_rv;                                      // a fused read is in flight this cycle
    always_comb begin : b_s_p
        stp_t s;  logic [88:0] p;  logic [15:0] px;  logic [23:0] e;  logic [7:0] a;  logic [1:0] pg;  logic [6:0] idx;
        rd_en = '0;
        for (int l = 0; l < 32; l++) rd_a[l] = '0;
        for (int q = 0; q < 4; q++) f_pg[q] = '0;
        f_rv = 1'b0;
        s = (frd_h.v && frd_h.hm) ? frd_h : frd_d;
        p = pt[s.pi];
        px = '0; e = '0; a = '0; pg = '0; idx = '0;
        if ((frd_d.v && !frd_d.hm && frd_d.kind == 3'd3) || (frd_h.v && frd_h.hm)) begin
            f_rv = 1'b1;
            for (int q = 0; q < 4; q++) begin : l_q
                px = 16'(s.tp) * 16 + 16'(s.k) * 4 + 16'(q);
                e  = (24'(px) << (6 + (s.hm ? 2 : pt_lgc(p)))) + 24'(s.ct) * 64;
                a  = e[15:8];
                pg = e[7:6] ^ h2(a);
                f_pg[q] = pg;
                for (int col = 0; col < 8; col++) begin : l_col rd_en[8 * pg + col] = 1'b1; rd_a[8 * pg + col] = a; end
            end
        end
        if (wrd.v && wrd.kind == 3'd7) begin              // b6.c2: r lo / hi of step k
            idx = 7'(wrd.ct) * 16 + 7'(wrd.k[4:1]);
            a   = idx < 7'd64 ? 8'd64 + 8'(idx) : 8'd128 + 8'(idx);
            for (int j = 0; j < 8; j++) begin : l_j rd_en[8 * wrd.k[0] + j] = 1'b1; rd_a[8 * wrd.k[0] + j] = a; end
        end
    end
    wire rd_conf = f_rv && wrd.v && wrd.kind == 3'd7;     // fused and wide readers in one cycle (never by schedule)
    always_ff @(posedge clk) begin rd_en_q <= rd_en; for (int l = 0; l < 32; l++) rd_a_q[l] <= rd_a[l]; end
    // ---- qb_act2 S port (s_ra logical -> group / address / rotation)
    logic        s_grp;  logic [7:0] s_pa;  logic [3:0] s_rot;
    always_comb begin : b_o
        logic [7:0] o;
        if (s_ra < 8'd192) begin
            o = s_ra - 8'd128; s_grp = 1'b0; s_pa = s_ra; s_rot = {o[5:3], 1'b0} + {3'd0, o[0]};
        end else if (s_ra < 8'd208) begin
            o = s_ra - 8'd192; s_grp = 1'b1; s_pa = 8'd128 + o; s_rot = rotd(o[3:1]);
        end else begin
            o = s_ra - 8'd208; s_grp = 1'b1; s_pa = 8'd144 + o; s_rot = rotd(o[4:2]);
        end
    end
    // R10a QB_WB_COL: column-local layout read (header) of address ra: lanes rl, row address rr[r], slot sources cR / cJ
    typedef struct packed { logic [31:0] rl; logic [3:0][7:0] rr; logic [3:0][1:0] cR; logic [3:0] cJ; logic hqd; } sdec_t;
    function automatic sdec_t sdec(input logic [7:0] ra);
        sdec_t d;  logic [7:0] o;  logic [2:0] pl;
        d = '0;
        if (ra < 8'd192) begin                                          // HQ (pl, g = 2 ct + j): half j, all rows
            o = ra - 8'd128;  pl = o[5:3];
            for (int r = 0; r < 4; r++) begin : l_r2
                d.rr[r] = (r < 2 ? 8'd128 : 8'd176) + 8'(4 * pl) + 8'(o[2:1]);
                d.cR[r] = 2'(r) + 2'(pl);  d.cJ[r] = o[0];
                for (int cc = 0; cc < 4; cc++) d.rl[8 * r + 4 * o[0] + cc] = 1'b1;
            end
        end else if (ra < 8'd208) begin                                 // HQD (pl, h): rows 2, 3 (g_srd_col)
            o = ra - 8'd192;  pl = o[3:1];
            for (int r = 0; r < 4; r++) d.rr[r] = 8'd128 + o;
            d.cR[0] = {1'b1, pl[0]};  d.hqd = 1'b1;
            d.rl[31:16] = '1;
        end else begin                                                  // Z (pl, q4): rows 2, 3
            o = ra - 8'd208;  pl = o[4:2];
            for (int r = 0; r < 4; r++) begin : l_r3
                d.rr[r] = 8'd144 + o;  d.cR[r] = {1'b1, 1'(r >> 1) ^ pl[0]};  d.cJ[r] = 1'(r);
            end
            d.rl[31:16] = '1;
        end
        return d;
    endfunction
    // slot sources / lanes of s_ra (copy 0); the S bank addresses decode lane l's own copy s_rac[l] (FPGA Fmax: the
    // address register as 32 copies, qb_act2 NSR, all loaded together, so every lane sees s_ra's value)
    logic [31:0] s_rl;  logic [3:0][1:0] s_cR;  logic [3:0] s_cJ;  logic s_hqd;
    always_comb begin : b_o_pl
        sdec_t d;
        d = WBC ? sdec(s_ra) : '0;
        s_rl = d.rl;  s_cR = d.cR;  s_cJ = d.cJ;  s_hqd = d.hqd;
    end
    logic s_conf;
    always_comb begin
        s_conf = 1'b0;
        for (int l = 0; l < 32; l++) begin : b_ia
            logic ia;  sdec_t dl;
            dl = WBC ? sdec(s_rac[l]) : '0;
            ia = s_ren && (WBC ? dl.rl[l] : l / 16 == s_grp);
            s_mren[l] = ia || rd_en_q[l];
            s_mra[l]  = ia ? (WBC ? dl.rr[l / 8] : s_pa) : rd_a_q[l];
            if (ia && rd_en_q[l]) s_conf = 1'b1;
        end
    end
    logic s_grp_q;  logic [3:0] s_rot_q;
    always_ff @(posedge clk) begin s_grp_q <= s_grp; s_rot_q <= s_rot; end
    // R7e QB_TOP_RSH: shared rotator (HQ write | S read); inputs rsh_hq / rsh_xw / rsh_l0 from the write-back below
    logic rsh_hq;  logic [3:0] rsh_l0;  logic [2047:0] rsh_xw, rsh_o;
    if (RSHA) begin : g_rsh
        // QB_TOP_RSH = 2 (R7h): select from a register (S-read data cycle = s_ren one cycle earlier, S-read priority)
        // instead of rsh_hq (from the column's f_vld_o, a late block output); equal while HQ and S read are exclusive
        // (checked by rsh_err).  QB_TOP_RSH = 1: select rsh_hq (R7e).
        logic rsh_sr, rsh_sel;
        always_ff @(posedge clk or negedge rst_g) if (!rst_g) rsh_sr <= 1'b0; else rsh_sr <= s_ren;
        assign rsh_sel = (`QB_TOP_RSH == 2) ? !rsh_sr : rsh_hq;
        always_comb begin
            logic [2047:0] x;  logic [3:0] s;
            for (int l = 0; l < 16; l++) x[128 * l +: 128] = rsh_sel ? rsh_xw[128 * l +: 128] : s_grp_q ? s_mq[16 + l] : s_mq[l];
`ifdef QBT_MUT_RSH
            s = 4'(5'd16 - 5'(rsh_l0));                       // mutant: no shift select (S read uses the HQ shift)
`else
            s = rsh_sel ? 4'(5'd16 - 5'(rsh_l0)) : s_rot_q;   // HQ: up by l0 = down by 16 - l0
`endif
            if (s[0]) x = {x[127:0], x[2047:128]};
            if (s[1]) x = {x[255:0], x[2047:256]};
            if (s[2]) x = {x[511:0], x[2047:512]};
            if (s[3]) x = {x[1023:0], x[2047:1024]};
            rsh_o = x;
        end
    end else begin : g_nrsh
        assign rsh_o = '0;
    end
    logic rsh_err;                                         // sim-only: S-read data cycle (s_ren + 1) with an hm write
`ifndef SYNTHESIS
    if (RSHA) begin : g_rsh_chk
        logic s_ren_q;
`ifdef QBT_MUT_RSHC
        // checker sensitivity test (mutant): flag an S-read data cycle and an hm write 11 cycles apart (either order;
        // r7d measured min distance 11), i.e. err must fire if the checker sees both signals aligned
        logic [10:0] hq_h, sr_h;
        always_ff @(posedge clk or negedge rst_g)
            if (!rst_g) begin s_ren_q <= 1'b0; rsh_err <= 1'b0; hq_h <= '0; sr_h <= '0; end
            else begin
                s_ren_q <= s_ren;  hq_h <= {hq_h[9:0], rsh_hq};  sr_h <= {sr_h[9:0], s_ren_q};
                rsh_err <= rsh_err | (s_ren_q && hq_h[10]) | (sr_h[10] && rsh_hq);
            end
`else
        always_ff @(posedge clk or negedge rst_g)
            if (!rst_g) begin s_ren_q <= 1'b0; rsh_err <= 1'b0; end
            else begin s_ren_q <= s_ren; rsh_err <= rsh_err | (s_ren_q && rsh_hq); end
`endif
    end else begin : g_nrsh_chk
        assign rsh_err = 1'b0;
    end
`else
    assign rsh_err = 1'b0;
`endif
    if (WBC) begin : g_srd_col                                      // R10a: 8:1 lane select per slot, no rotator
        // FPGA Fmax: the slot-source selects {hqd, cR, cJ} registered as one copy per 128-b slot 4 G + cc (qb_rep, same
        // d, same cycle; slot 4 G + cc reads only its copy y[4 G + cc]: fanout 128 instead of 2048)
        logic [15:0][12:0] y;
        qb_rep #(.W(13), .N(16)) u_sdc (.clk, .rst_n(1'b1), .en(1'b1), .d({s_hqd, s_cR, s_cJ}), .q(y));
        always_comb
            for (int G = 0; G < 4; G++) for (int cc = 0; cc < 4; cc++) begin : b_sl
                logic hqd_q;  logic [3:0][1:0] cR_q;  logic [3:0] cJ_q;
                {hqd_q, cR_q, cJ_q} = y[4 * G + cc];
                if (hqd_q)                                                   // HQD: slot (2 cth + j, cc), chunk oy <-
                    for (int oy = 0; oy < 4; oy++)                           // row 2 + (oy ^ pl)[0], bits 64 cth + 32 oy[1]
                        s_q[128 * (4 * G + cc) + 32 * oy +: 32] =
                            s_mq[16 + 8 * (oy % 2 ^ int'(cR_q[0][0])) + 4 * (G % 2) + cc][64 * (G / 2) + 32 * (oy / 2) +: 32];
                else s_q[128 * (4 * G + cc) +: 128] = s_mq[8 * cR_q[G] + 4 * cJ_q[G] + cc];
            end
`ifdef QBT_CHK_WBC
        // sim-only checker: shadow S in the old (rotated) layout, written by the default requests sw_* one cycle later,
        // read like the old S port; T(s_q) must equal the old s_q on every act S read
        logic [127:0] shm [32][256];  logic [127:0] shq [16];  logic [31:0] swe_q;  logic [7:0] swa_q [32];
        logic [127:0] swd_q [32], swm_q [32];  logic sren_q;  logic [7:0] sra_q;  int nchk = 0, nbad = 0;
        always_ff @(posedge clk) begin
            swe_q <= sw_en;  swa_q <= sw_a;  swd_q <= sw_d;  swm_q <= sw_m;  sren_q <= s_ren;  sra_q <= s_ra;
            for (int l = 0; l < 16; l++) shq[l] <= shm[16 * s_grp + l][s_pa];
            for (int l = 0; l < 32; l++) if (swe_q[l]) shm[l][swa_q[l]] <= (shm[l][swa_q[l]] & ~swm_q[l]) | (swd_q[l] & swm_q[l]);
        end
        always @(posedge clk) if (rst_g && sren_q) begin
            logic [2047:0] x, t;
            for (int l = 0; l < 16; l++) x[128 * l +: 128] = shq[l];
            if (s_rot_q[0]) x = {x[127:0], x[2047:128]};
            if (s_rot_q[1]) x = {x[255:0], x[2047:256]};
            if (s_rot_q[2]) x = {x[511:0], x[2047:512]};
            if (s_rot_q[3]) x = {x[1023:0], x[2047:1024]};
            for (int G = 0; G < 4; G++) for (int a = 0; a < 4; a++) for (int b = 0; b < 4; b++)
                for (int q = 0; q < 4; q++) for (int i = 0; i < 8; i++)
                    t[128 * (4 * G + b) + 32 * q + 8 * a + i] = s_q[128 * (4 * G + a) + 32 * b + 8 * q + i];
            nchk <= nchk + 1;
            if (t !== x) begin
                nbad <= nbad + 1;
                if (nbad < 12) for (int l = 0; l < 16; l++) if (t[128 * l +: 128] !== x[128 * l +: 128])
                    $display("WBCCHK now %0d sra %0d lane %0d new %h old %h", now, sra_q, l, t[128 * l +: 128], x[128 * l +: 128]);
            end
        end
        logic [127:0] rshq [32];  logic [31:0] rden_q;  logic [7:0] rda_q [32];  int nrb = 0;
        always_ff @(posedge clk) begin
            for (int l = 0; l < 32; l++) begin : l_l rshq[l] <= shm[l][rd_a_q[l]];  rda_q[l] <= rd_a_q[l]; end
            rden_q <= rd_en_q & ~(s_ren ? s_rl : 32'd0);
        end
        always @(posedge clk) if (rst_g) for (int l = 0; l < 32; l++) if (rden_q[l] && s_mq[l] !== rshq[l]) begin
            nrb <= nrb + 1;
            if (nrb < 12) $display("WBCCHK rd now %0d lane %0d a %0d new %h old %h", now, l, rda_q[l], s_mq[l], rshq[l]);
        end
        final $display("WBCCHK reads %0d bad %0d", nchk, nbad);
`endif
    end else if (`QB_TOP_SROT && RSHA) begin : g_srot_rsh
        assign s_q = rsh_o;
    end else if (`QB_TOP_SROT) begin : g_srot                       // R4b: group mux + 4-stage log rotator (same function)
        always_comb begin
            logic [2047:0] x;
            for (int l = 0; l < 16; l++) x[128 * l +: 128] = s_grp_q ? s_mq[16 + l] : s_mq[l];
            if (s_rot_q[0]) x = {x[127:0], x[2047:128]};
            if (s_rot_q[1]) x = {x[255:0], x[2047:256]};
            if (s_rot_q[2]) x = {x[511:0], x[2047:512]};
            if (s_rot_q[3]) x = {x[1023:0], x[2047:1024]};
            s_q = x;
        end
    end else begin : g_nsrot
        always_comb for (int l = 0; l < 16; l++) s_q[128 * l +: 128] = s_mq[16 * s_grp_q + ((l + s_rot_q) & 15)];
    end
    // ---- reader output registers -> s_rd (fused) / w_r (wide)
    logic [4095:0] rq_r;
    logic [1:0]    f_pg1 [4], f_pg2 [4], f_pg3 [4];
    logic          k0_1, k0_2, k0_3;
    logic [2:0]    fv_p;  logic [1:0] wv_p;                   // reader valid, delayed to the data cycle
    // FPGA Fmax: the wide reader valid of the data cycle (third wv_p stage) as one copy per wide lane (q, col)
    logic [31:0]   wv_c;
    qb_rep #(.W(1), .N(32)) u_wvc (.clk, .rst_n(1'b1), .en(1'b1), .d(wv_p[1]), .q(wv_c));
    always_ff @(posedge clk) begin
        fv_p <= {fv_p[1:0], f_rv};
        wv_p <= {wv_p[0], wrd.v && wrd.kind == 3'd7};
        for (int l = 0; l < 32; l++) rq_r[128 * l +: 128] <= s_mq[l];
        f_pg1 <= f_pg; f_pg2 <= f_pg1; f_pg3 <= f_pg2;
        k0_1 <= wrd.k[0]; k0_2 <= k0_1; k0_3 <= k0_2;
    end
    logic [NLF*17-1:0] s_rd;
    logic [NLW*19-1:0] w_r;
    always_comb begin
        for (int q = 0; q < 4; q++)
            for (int col = 0; col < 8; col++)
                for (int i = 0; i < 8; i++)
                    s_rd[17 * (64 * q + 8 * col + i) +: 17] = fv_p[2] ? 17'($signed(rq_r[128 * (8 * f_pg3[q] + col) + 16 * i +: 16]))
                                                                      : 17'd0;
        for (int q = 0; q < 4; q++) begin : l_q5
            for (int col = 0; col < 8; col++) begin : b_lw
                logic [127:0] lw;
                lw = rq_r[128 * (8 * k0_3 + 2 * q + col / 4) +: 128];
                w_r[19 * (8 * q + col) +: 19] = wv_c[8 * q + col] ? {lw[32 * (col % 4) + 16 +: 3], lw[32 * (col % 4) +: 16]} : 19'd0;
            end
        end
    end

    // ================================================================ maps: B1 / B2 rf_2p 128 x 128 x 4, IMG rf_sp 128 x 128 x 4
    logic [3:0]   b_we [2];
    logic [6:0]   b_wa [2][4];
    logic [127:0] b_wd [2][4], b_wm [2][4], b_q [2][4], i_q [4];
    logic [1:0]   m_src, m_src_q;
    logic         m_f_q;
    assign m_src = pt_src(pt[cpi[m_ctx]]);
    for (genvar mp = 0; mp < 2; mp++) begin : g_map
        for (genvar m = 0; m < 4; m++) begin : g_mm
            qbt_rf2p #(128, 128) u_m (.clk, .ren(m_ren && m_src == mp), .ra(m_ra[6:0]), .we(b_we[mp][m]), .wa(b_wa[mp][m]),
                                      .wd(b_wd[mp][m]), .wm(b_wm[mp][m]), .q(b_q[mp][m]), .conf(b_rwc[4 * mp + m]));
        end
    end
    logic hw_im [4], we_im [4], img_wr;
    logic [6:0] ha_im [4];
    logic [127:0] hd_im [4];
    if (HPW == 0) begin : g_hiw
        for (genvar m = 0; m < 4; m++) begin : g_m
            assign hw_im[m] = hw_i;  assign we_im[m] = h_we && h_sel == 4'd2;  assign ha_im[m] = h_addr[6:0];
            assign hd_im[m] = h_data[128*m +: 128];
        end
        assign img_wr = 1'b0;
    end else begin : g_hin                                  // R6a: one register stage next to the IMG macros
        logic ic_v;  logic [1:0] ic_l;  logic [6:0] ic_a;  logic [127:0] ic_d;
        always_ff @(posedge clk or negedge rst_g) if (!rst_g) ic_v <= 1'b0; else ic_v <= h_we && h_sel == 4'd2;
        always_ff @(posedge clk)
            if (h_we && h_sel == 4'd2) begin ic_l <= h_data[HPW +: 2]; ic_a <= h_addr[6:0]; ic_d <= h_data[127:0]; end
        for (genvar m = 0; m < 4; m++) begin : g_m
            assign hw_im[m] = ic_v && ic_l == 2'(m);  assign we_im[m] = hw_im[m];  assign ha_im[m] = ic_a;
            assign hd_im[m] = ic_d;
        end
        assign img_wr = ic_v;
    end
    for (genvar m = 0; m < 4; m++) begin : g_img
        qbt_rfsp #(128, 128) u_m (.clk, .ren(m_ren && m_src == 2'd2), .we(we_im[m]),
                                  .a(hw_im[m] ? ha_im[m] : m_ra[6:0]), .wd(hd_im[m]), .q(i_q[m]));
    end
    always_ff @(posedge clk) begin m_src_q <= m_src; m_f_q <= fsw(m_ra[6:0]); end
    // constant array indices only (the computed index (m + m_f_q) & 3 into b_q was mis-synthesised: word 1 ORed two words)
    for (genvar m = 0; m < 4; m++) begin : g_mq
        wire [127:0] bm0 = m_f_q ? b_q[0][(m + 1) % 4] : b_q[0][m];
        wire [127:0] bm1 = m_f_q ? b_q[1][(m + 1) % 4] : b_q[1][m];
        assign m_q[128 * m +: 128] = m_src_q == 2'd2 ? i_q[m] : m_src_q[0] ? bm1 : bm0;
    end

    // ================================================================ core
    logic [16*36*8-1:0]   act_c;                      // R4: was 16*8*36*8 (zero-extended into the 4608-b port; DC LINK-3)
    logic [1023:0]        b2;
    logic                 b2_vld, f_vld_o, w_vld_o;
    logic [NLF*17-1:0]    f_y;
    logic [NLF-1:0]       f_b;
    logic [NLW*19-1:0]    w_y;
    logic [NLW-1:0]       w_b;
    assign act_c = actd[DIST];
    logic [1087:0] t2_c;  logic [5188:0] pf_c;  logic [5058:0] pw_c;
    qb_core #(.CREG(1), .WTP(1), .FTP(1), .PPOP(1), .WAVE(1)) u_core (
        .clk, .rst_n(rr[2]), .cd(cdp[DI - 4]), .ctl, .act(act_c), .t2(t2_c), .b2, .b2_vld, .f_vld, .f_src, .f_sh, .p_ld,
        .pf(pf_c), .s_rd, .f_vld_o, .f_y, .f_b, .w_vld, .w_sh, .w_ld, .pw(pw_c), .w_r, .w_vld_o, .w_y, .w_b);

    // ================================================================ write-back
    stp_t fo, wo;
    cev_t bo;
    assign fo = fdl[D + 7];
    assign wo = wdl[D + 8];
    assign bo = cdl[D + 4];
    // R25 hook QB_TOP_PTR = 1 (default 0): the pass-table entries of fo and of the b2 FIFO head are registered one
    // cycle early from their next-state index (a same-cycle pt write is forwarded, so cycle-exact), which takes the
    // 32:1 x 89 b pt mux off the write-back paths (R24 reg2reg groups b2f_pi -> b2f_d / b_wd, fdl pi -> b_wd)
    logic [88:0] fo_p;
    if (`QB_TOP_PTR) begin : g_ptr_f
        wire [4:0]   fi = fdl[D + 6].pi;                  // fo one cycle later (plain shift, both reset to 0)
        logic [88:0] fo_pq;
`ifdef QBT_MUT_PTR
        always_ff @(posedge clk) fo_pq <= pt[fo.pi][88:0];   // mutant: lookup one cycle late
`else
        always_ff @(posedge clk) fo_pq <= (h_we && h_sel == 4'd3 && h_addr[4:0] == fi) ? h_data[88:0] : pt[fi][88:0];
`endif
        assign fo_p = fo_pq;
`ifdef QBT_PTR_CHK   // R26 bench-only monitor: registered index == fo.pi every cycle, value == pt[fo.pi] when fo.v
        logic [4:0] fi_q;  int n_chk, n_v, n_fw, n_bad;
        initial begin n_chk = 0; n_v = 0; n_fw = 0; n_bad = 0; end
        always_ff @(posedge clk) begin
            fi_q <= fi;
            if (h_we && h_sel == 4'd3 && h_addr[4:0] == fi) n_fw <= n_fw + 1;
            if (rst_g && $time > 0) begin
                n_chk <= n_chk + 1;  if (fo.v) n_v <= n_v + 1;
                if (fi_q != fo.pi || (fo.v && fo_pq != pt[fo.pi][88:0])) begin
                    n_bad <= n_bad + 1;  if (n_bad < 5) $display("PTR_CHK fo MISMATCH t %0t", $time);
                end
            end
        end
        final $display("PTR_CHK fo checks %0d valid %0d fwd_hits %0d bad %0d", n_chk, n_v, n_fw, n_bad);
`endif
    end else begin : g_nptr_f
        assign fo_p = pt[fo.pi][88:0];
    end
    wire fvg = WBQ ? fo.v : fo.v && f_vld_o;              // R8a WBQ: map-write / flag gating from the registered tags
    wire wvg = WBQ ? wo.v : wo.v && w_vld_o;
    wire b2_e = WBQ ? bo.v && bo.cmp : b2_vld;            // R8a WBQ: b2 capture enable from the tag (b2_vld == it, else err)
    // core output valids vs tags (sticky err): WBQ registers the compare (err one cycle later), both directions for b2
    logic tchk;
    if (WBQ) begin : g_tchk
        always_ff @(posedge clk or negedge rst_g)
            if (!rst_g) tchk <= 1'b0;
            else tchk <= (b2_vld != (bo.v && bo.cmp)) | (f_vld_o != fo.v) | (w_vld_o != wo.v);
    end else begin : g_ntchk
        assign tchk = (b2_vld && !(bo.v && bo.cmp)) | (f_vld_o && !fo.v) | (w_vld_o && !wo.v) | (fo.v && !f_vld_o) |
                      (wo.v && !w_vld_o);
    end
    // R8a WBQ: stream-write addresses / lane groups of the 4 pixels of the fused tag, computed from fo (pass table
    // lookup off the macro-write path) and registered: used with fdl[D + 8] one cycle later
    logic [7:0] fsa [4], fsa_q [4];  logic [1:0] fsg [4], fsg_q [4];
    always_comb begin : b_p2
        logic [88:0] p;
        p = fo_p;
        for (int q = 0; q < 4; q++) begin : b_px_e
            logic [15:0] px;  logic [23:0] e;
            px = 16'(fo.tp) * 16 + 16'(fo.k) * 4 + 16'(q);
            e  = (24'(px) << (6 + pt_lgc(p))) + 24'(fo.ct) * 64;
            fsa[q] = e[15:8];
`ifdef QBT_MUT_SWZ
            fsg[q] = (pt_lgc(p) == 3'd0) ? e[7:6] : e[7:6] ^ h2(fsa[q]);
`else
            fsg[q] = e[7:6] ^ h2(fsa[q]);
`endif
        end
    end
    always_ff @(posedge clk) begin fsa_q <= fsa; fsg_q <= fsg; end
    // R8a WBQ: S-lane enables of the fused (ef) / wide (ew) requests from the early tags, registered (= the wr comb's
    // ef / ew one cycle later): the per-lane request select is a register
    logic [31:0] efp, ewp, efq, ewq;
    always_comb begin
        efp = '0;  ewp = '0;
        if (fvg) begin
            if (fo.hm) begin if (!WBC) begin efp[15:0] = '1;  if (!fo.k[1]) efp[31:16] = '1; end end
            else for (int G = 0; G < 4; G++) for (int col = 0; col < 8; col++)
                for (int q = 0; q < 4; q++) if (fsg[q] == 2'(G)) efp[8 * G + col] = 1'b1;
        end
        if (wvg) begin
            if (wo.kind == 3'd5) begin if (!WBC) ewp[31:16] = '1; end
            else if (wo.kind == 3'd6) begin for (int l = 0; l < 16; l++) ewp[l] = (l >> 3) == int'(wo.k[0]); end
            else if (wo.kind == 3'd7) begin : b_y2
                logic [1:0] y2;
                y2 = 2'(wo.k >> 3);
                for (int q = 0; q < 4; q++) begin : b_a_pg
                    logic [7:0] a;  logic [1:0] pg;
                    a  = 8'(2 * (q + 4 * y2)) + 8'(wo.ct >> 2);
                    pg = 2'(wo.ct) ^ h2(a);
                    for (int col = 0; col < 8; col++) ewp[8 * pg + col] = 1'b1;
                end
            end
        end
    end
    always_ff @(posedge clk) begin efq <= efp; ewq <= ewp; end
    // S write requests (comb) -> boundary registers
    logic [31:0]  sw_en;
    logic [7:0]   sw_a [32];
    logic [127:0] sw_d [32], sw_m [32];
    logic         sw_conf;
    // flag hits this cycle
    logic [63:0]  hit_hq;  logic [7:0] hit_hqd;  logic [127:0] hit_z;
    // map write requests
    logic [3:0]   bw_en [2];
    logic [6:0]   bw_a [2][4];
    logic [127:0] bw_d [2][4], bw_m [2][4];
    logic         bw_conf;
    // b2 writer state
    logic [1023:0] b2f_d [2];  logic [4:0] b2f_pi [2];  logic [6:0] b2f_tp [2];  logic [3:0] b2f_ct [2];
    // R8a WBQ: b2 (a late core output) is registered as is (b2r) and written into its FIFO slot one cycle later; the
    // FIFO read view b2d bypasses b2r in that cycle (same values in the same cycles as capturing b2 directly)
    logic [1023:0] b2r, b2d [2];  logic b2fv, b2fs;
    for (genvar k = 0; k < 2; k++) begin : g_b2d
        assign b2d[k] = (WBQ && b2fv && b2fs == k[0]) ? b2r : b2f_d[k];
    end
    if (WBQ && `QB_COL_B2R != 0) begin : g_b2rc              // R8d QB_COL_B2R: b2 is already registered in the block
`ifdef QBT_MUT_B2R
        always_ff @(posedge clk) b2r <= b2;                   // mutant: registered twice
`else
        assign b2r = b2;
`endif
    end else if (WBQ) begin : g_b2r
        always_ff @(posedge clk) b2r <= b2;
    end else begin : g_nb2r
        assign b2r = '0;
    end
    logic [1:0]    b2f_n;  logic [1:0] b2_j;  logic b2_ovf;
    wire [2:0]     b2w;
    wire [1:0]     b2_nl = (b2w == 3'd2) ? 2'd3 : 2'd1;   // lines - 1
    if (`QB_TOP_PTR) begin : g_ptr_b2
        // next-state FIFO head index, as in the b2 capture FIFO below (pop, then the capture into slot 0)
        wire       pop = (b2f_n != 2'd0) && (b2_j == b2_nl);
        wire [1:0] slot = b2f_n - {1'b0, pop};
`ifdef QBT_MUT_PTRA
        wire [4:0] pin = pop ? b2f_pi[1] : b2f_pi[0];                                  // R26 mutant: capture into an empty head missed
`else
        wire [4:0] pin = (b2_e && slot == 2'd0) ? bo.pi : pop ? b2f_pi[1] : b2f_pi[0];
`endif
        logic [2:0] b2w_q;
`ifdef QBT_MUT_PTR
        always_ff @(posedge clk) b2w_q <= pt_lgw(pt[b2f_pi[0]]);   // mutant: lookup one cycle late
`else
        always_ff @(posedge clk) b2w_q <= (h_we && h_sel == 4'd3 && h_addr[4:0] == pin) ? h_data[57:55] : pt_lgw(pt[pin]);
`endif
        assign b2w = b2w_q;
`ifdef QBT_PTR_CHK   // R26 bench-only monitor: registered head index == b2f_pi[0] whenever the FIFO is not empty
        logic [4:0] pin_q;  int n_chk, n_pop2, n_cap0, n_fw, n_dpi, n_bad;
        initial begin n_chk = 0; n_pop2 = 0; n_cap0 = 0; n_fw = 0; n_dpi = 0; n_bad = 0; end
        always_ff @(posedge clk) begin
            pin_q <= pin;
            if (h_we && h_sel == 4'd3 && h_addr[4:0] == pin) n_fw <= n_fw + 1;
            if (rst_g) begin
                if (pop && b2f_n == 2'd2) begin n_pop2 <= n_pop2 + 1; if (b2f_pi[1] != b2f_pi[0]) n_dpi <= n_dpi + 1; end
                if (b2_e && slot == 2'd0) n_cap0 <= n_cap0 + 1;
                if (b2f_n != 2'd0) begin
                    n_chk <= n_chk + 1;
                    if (pin_q != b2f_pi[0] || b2w_q != pt_lgw(pt[b2f_pi[0]])) begin
                        n_bad <= n_bad + 1;  if (n_bad < 5) $display("PTR_CHK b2 MISMATCH t %0t", $time);
                    end
                end
            end
        end
        final $display("PTR_CHK b2 checks %0d pop_at_2 %0d (head pi changes %0d) capture_to_head %0d fwd_hits %0d bad %0d",
                       n_chk, n_pop2, n_dpi, n_cap0, n_fw, n_bad);
`endif
    end else begin : g_nptr_b2
        assign b2w = pt_lgw(pt[b2f_pi[0]]);
    end
    always_comb begin
        sw_en = '0; sw_conf = 1'b0; hit_hq = '0; hit_hqd = '0; hit_z = '0; bw_conf = 1'b0;
        for (int l = 0; l < 32; l++) begin : l_l2 sw_a[l] = '0; sw_d[l] = '0; sw_m[l] = '0; end
        for (int mp = 0; mp < 2; mp++) begin : l_mp
            bw_en[mp] = '0;
            for (int m = 0; m < 4; m++) begin : l_m bw_a[mp][m] = '0; bw_d[mp][m] = '0; bw_m[mp][m] = '0; end
        end
        // ---------------- fused outputs
        if (fvg) begin : b_p3
            logic [88:0] p;
            p = fo_p;
            if (fo.hm) begin : b_y_l0
                // HQ: px = 16 tp + 4 k + q on the 8 x 8 map, y = 2 tp + (k >> 1), x0 = 4 (k & 1)
                logic [3:0] y, l0;
                y  = 4'(2 * fo.tp + 7'(fo.k[1]));
                l0 = 4'(2 * y + 4'(fo.k[0]));
                for (int pl = 0; pl < 8; pl++) begin : l_pl7
                    for (int j = 0; j < 2; j++) begin : b_w_ln
                        logic [127:0] w;  logic [4:0] ln;  logic [5:0] g;
                        g = 6'(2 * fo.ct + j);
                        for (int q = 0; q < 4; q++) for (int c5 = 0; c5 < 32; c5++)
                            w[32 * q + c5] = f_y[17 * (64 * q + 32 * j + c5) + pl];
                        ln = 5'((l0 + 4'(2 * pl + j)) & 4'hf);
                        if (sw_en[ln]) sw_conf = 1'b1;
                        sw_en[ln] = 1'b1; sw_a[ln] = 8'd128 + 8'(8 * pl) + 8'(g); sw_d[ln] = w; sw_m[ln] = '1;
                        if (|w) hit_hq[8 * pl + g] = 1'b1;
                        if (!y[0]) begin : b_wd_wm        // HQD: even pixels x0, x0 + 2 (ox = 2 (k & 1) + q / 2)
                            logic [127:0] wd, wm;  logic [3:0] lg;  logic [1:0] oy;  logic [1:0] t3;
                            wd = '0; wm = '0;
                            oy = 2'(y >> 1);
                            t3 = 2'(g);
                            for (int qq = 0; qq < 2; qq++) for (int c5 = 0; c5 < 32; c5++) begin : l_c5
                                wd[32 * (2 * fo.k[0] + qq) + c5] = f_y[17 * (64 * (2 * qq) + 32 * j + c5) + pl];
                                wm[32 * (2 * fo.k[0] + qq) + c5] = 1'b1;
                            end
                            lg = 4'({t3, oy}) + rotd(3'(pl));
                            ln = 5'(16 + lg);
                            if (sw_en[ln]) sw_conf = 1'b1;
                            sw_en[ln] = 1'b1; sw_a[ln] = 8'd128 + 8'(2 * pl) + 8'(g >> 2); sw_d[ln] = wd; sw_m[ln] = wm;
`ifndef QBT_MUT_FLAG
                            if (|wd) hit_hqd[pl] = 1'b1;
`endif
                        end
                    end
                end
            end else begin
                // stream (stem / sc r / c2 s_out): flat e = px C + 64 ct, per pixel q one address, 8 lanes
                for (int q = 0; q < 4; q++) begin : b_px_e2
                    logic [15:0] px;  logic [23:0] e;  logic [7:0] a;  logic [1:0] pg;
                    px = 16'(fo.tp) * 16 + 16'(fo.k) * 4 + 16'(q);
                    e  = (24'(px) << (6 + pt_lgc(p))) + 24'(fo.ct) * 64;
                    a  = e[15:8];
`ifdef QBT_MUT_SWZ
                    pg = (pt_lgc(p) == 3'd0) ? e[7:6] : e[7:6] ^ h2(a);       // mutant: no swizzle at C = 64
`else
                    pg = e[7:6] ^ h2(a);
`endif
                    for (int col = 0; col < 8; col++) begin : b_w
                        logic [127:0] w;
                        for (int i = 0; i < 8; i++) w[16 * i +: 16] = f_y[17 * (64 * q + 8 * col + i) +: 16];
                        if (sw_en[8 * pg + col]) sw_conf = 1'b1;
                        sw_en[8 * pg + col] = 1'b1; sw_a[8 * pg + col] = a; sw_d[8 * pg + col] = w; sw_m[8 * pg + col] = '1;
                    end
                end
                // B1 (b1_next): 2 chunk words of 4 px x 32 ch
                if (pt_b1(p)) begin : b_lw_px0
                    logic [2:0] lw;  logic [15:0] px0;  logic [15:0] y, x0;
                    lw  = pt_lgw(p);
                    px0 = 16'(fo.tp) * 16 + 16'(fo.k) * 4;
                    y   = px0 >> lw;
                    x0  = px0 & ((16'd1 << lw) - 16'd1);
                    for (int j = 0; j < 2; j++) begin : b_g_pos
                        logic [15:0] g, pos;  logic [6:0] line;  logic [1:0] m, pm;  logic [127:0] w;
                        g    = 16'(fo.ct) * 2 + 16'(j);
                        pos  = (g << (lw + 5)) + (x0 << 5);
                        line = 7'(4 * y + (pos >> 9));
                        m    = 2'(pos >> 7);
                        pm   = m + 2'(fsw(line));
                        for (int q = 0; q < 4; q++) w[32 * q +: 32] = f_b[64 * q + 32 * j +: 32];
                        if (bw_en[0][pm]) bw_conf = 1'b1;
                        bw_en[0][pm] = 1'b1; bw_a[0][pm] = line; bw_d[0][pm] = w; bw_m[0][pm] = '1;
                    end
                end
            end
        end
        // ---------------- wide outputs (block 6): px = q + 4 (k >> 3), ch = 64 ct + 8 col + 7 - (k & 7)
        if (wvg) begin : b_i0_y
            logic [2:0] i0;  logic [1:0] y;
            i0 = 3'd7 - 3'(wo.k);
            y  = 2'(wo.k >> 3);
            if (wo.kind == 3'd5) begin                    // b6.c1 -> Z planes (u8)
                for (int pl = 0; pl < 8; pl++) begin : l_pl6
                    for (int jj = 0; jj < 2; jj++) begin : b_wd_wm2
                        logic [127:0] wd, wm;  logic [5:0] g;  logic [3:0] lg;  logic [4:0] ln;
                        wd = '0; wm = '0;
                        g  = 6'(2 * wo.ct + jj);
                        for (int q = 0; q < 4; q++) for (int cc = 0; cc < 4; cc++) begin : l_cc
                            wd[32 * q + 8 * cc + i0] = w_y[19 * (8 * q + 4 * jj + cc) + pl];
                            wm[32 * q + 8 * cc + i0] = 1'b1;
                        end
`ifdef QBT_MUT_ZROT
                        lg = 4'({g[1:0], y}) + {1'b0, 3'(pl)};    // mutant: plane rotation 0..7 (collides)
`else
                        lg = 4'({g[1:0], y}) + rotd(3'(pl));
`endif
                        ln = 5'(16 + lg);
                        if (sw_en[ln]) sw_conf = 1'b1;
                        sw_en[ln] = 1'b1; sw_a[ln] = 8'd144 + 8'(4 * pl) + 8'(g >> 2); sw_d[ln] = wd; sw_m[ln] = wm;
                        if (|wd) hit_z[16 * pl + g] = 1'b1;
                    end
                end
            end else if (wo.kind == 3'd6) begin : b_idx_a // b6.sc -> r lo / hi
                logic [6:0] idx;  logic [7:0] a;
                idx = 7'(wo.ct) * 16 + 7'(wo.k[4:1]);
                a   = idx < 7'd64 ? 8'd64 + 8'(idx) : 8'd128 + 8'(idx);
                for (int q = 0; q < 4; q++) begin : l_q4
                    for (int h = 0; h < 2; h++) begin : b_w_ln2
                        logic [127:0] w;  logic [4:0] ln;
                        for (int cc = 0; cc < 4; cc++) begin : b_r
                            logic [18:0] r;
                            r = w_y[19 * (8 * q + 4 * h + cc) +: 19];
                            w[32 * cc +: 16]      = r[15:0];
                            w[32 * cc + 16 +: 16] = 16'($signed(r[18:16]));
                        end
                        ln = 5'(8 * wo.k[0] + 2 * q + h);
                        if (sw_en[ln]) sw_conf = 1'b1;
                        sw_en[ln] = 1'b1; sw_a[ln] = a; sw_d[ln] = w; sw_m[ln] = '1;
                    end
                end
            end else if (wo.kind == 3'd7) begin           // b6.c2 -> s (flat, C = 512) + B1 of block 7 (W 4)
                for (int q = 0; q < 4; q++) begin : b_a_pg2
                    logic [7:0] a;  logic [1:0] pg;
                    a  = 8'(2 * (q + 4 * y)) + 8'(wo.ct >> 2);
                    pg = 2'(wo.ct) ^ h2(a);
                    for (int col = 0; col < 8; col++) begin : b_ln
                        logic [4:0] ln;
                        ln = 5'(8 * pg + col);
                        if (sw_en[ln]) sw_conf = 1'b1;
                        sw_en[ln] = 1'b1; sw_a[ln] = a;
                        sw_d[ln] = '0; sw_m[ln] = '0;
                        sw_d[ln][16 * i0 +: 16] = w_y[19 * (8 * q + col) +: 16];
                        sw_m[ln][16 * i0 +: 16] = 16'hffff;
                    end
                end
                for (int jj = 0; jj < 2; jj++) begin : b_g_line
                    logic [5:0] g;  logic [6:0] line;  logic [1:0] pm;  logic [127:0] wd, wm;
                    g = 6'(2 * wo.ct + jj);
                    line = 7'(4 * y + (g >> 2));
                    pm = g[1:0] + 2'(fsw(line));
                    wd = '0; wm = '0;
                    for (int q = 0; q < 4; q++) for (int cc = 0; cc < 4; cc++) begin : l_cc2
                        wd[32 * q + 8 * cc + i0] = w_b[8 * q + 4 * jj + cc];
                        wm[32 * q + 8 * cc + i0] = 1'b1;
                    end
                    if (bw_en[0][pm]) bw_conf = 1'b1;
                    bw_en[0][pm] = 1'b1; bw_a[0][pm] = line; bw_d[0][pm] = wd; bw_m[0][pm] = wm;
                end
            end
        end
        // ---------------- b2 writer: line b2_j of the head capture
        if (b2f_n != 2'd0) begin : b_tp_ct
            logic [6:0] tp;  logic [3:0] ct;
            tp = b2f_tp[0]; ct = b2f_ct[0];
            for (int m = 0; m < 4; m++) begin : b_w_en
                logic [127:0] w;  logic en;  logic [6:0] line;  logic [1:0] pm;
                w = '0; en = 1'b0; line = '0;
                unique case (b2w)
                    3'd5, 3'd4: begin                     // one row, chunk j = b2_j, macro m = x / 4 (x in the tile)
`ifdef QBT_MUT_B2J
                        line = (b2w == 3'd5) ? 7'(4 * (tp >> 1) + 2 * (2 * ct + (b2_j ^ 1)) + (tp & 1))   // mutant
                                             : 7'(4 * tp + 2 * ct + (b2_j ^ 1));
`else
                        line = (b2w == 3'd5) ? 7'(4 * (tp >> 1) + 2 * (2 * ct + b2_j) + (tp & 1))
                                             : 7'(4 * tp + 2 * ct + b2_j);
`endif
                        en = 1'b1;
                        for (int xq = 0; xq < 4; xq++) for (int c5 = 0; c5 < 32; c5++)
                            w[32 * xq + c5] = b2d[0][64 * (4 * m + xq) + 32 * b2_j + c5];
                    end
                    3'd3: begin                           // row y = 2 tp + j, macro m = 2 jj + xh
                        line = 7'(4 * (2 * tp + b2_j) + ct);
                        en = 1'b1;
                        for (int xq = 0; xq < 4; xq++) for (int c5 = 0; c5 < 32; c5++)
                            w[32 * xq + c5] = b2d[0][64 * (8 * b2_j + 4 * (m & 1) + xq) + 32 * (m >> 1) + c5];
                    end
                    default: begin                        // W 4: row y = 4 tp + j, macros 2 (ct & 1) + jj
                        line = 7'(4 * (4 * tp + b2_j) + (ct >> 1));
                        en = (m >> 1) == (ct & 1);
                        for (int xq = 0; xq < 4; xq++) for (int c5 = 0; c5 < 32; c5++)
                            w[32 * xq + c5] = b2d[0][64 * (4 * b2_j + xq) + 32 * (m & 1) + c5];
                    end
                endcase
                pm = 2'(m) + 2'(fsw(line));
                if (en) begin bw_en[1][pm] = 1'b1; bw_a[1][pm] = line; bw_d[1][pm] = w; bw_m[1][pm] = '1; end
            end
        end
    end

    // ---------------- R4b hook QB_TOP_WBR = 1: the same S write requests built as per-lane-group selects and log
    // rotators (HQ / HQD / Z words go to 16 lanes as a fixed permutation rotated by the tile position; stream and b6.c2
    // pixels to lane groups by the swizzle; HQD / Z / c2 data replicated across the masked-off positions).  The map
    // (B1 / B2) requests stay in the block above.  Conflicts as above (err); under a conflict the data may differ.
    logic [31:0]  wr_en;  logic [7:0] wr_a [32];  logic [127:0] wr_d [32], wr_m [32];  logic wr_conf;
    // rotate 16 lanes up by s (new lane l = old lane l - s mod 16): 128-b words / 8-b addresses
    function automatic logic [2047:0] rup16(input logic [2047:0] x, input logic [3:0] s);
        if (s[0]) x = {x[1919:0], x[2047:1920]};
        if (s[1]) x = {x[1791:0], x[2047:1792]};
        if (s[2]) x = {x[1535:0], x[2047:1536]};
        if (s[3]) x = {x[1023:0], x[2047:1024]};
        return x;
    endfunction
    function automatic logic [127:0] rup8(input logic [127:0] x, input logic [3:0] s);
        if (s[0]) x = {x[119:0], x[127:120]};
        if (s[1]) x = {x[111:0], x[127:112]};
        if (s[2]) x = {x[95:0], x[127:96]};
        if (s[3]) x = {x[63:0], x[127:64]};
        return x;
    endfunction
    function automatic logic [1023:0] rup16p(input logic [1023:0] x, input logic [3:0] s);   // R7e: 64-b payload words
        if (s[0]) x = {x[959:0], x[1023:960]};
        if (s[1]) x = {x[895:0], x[1023:896]};
        if (s[2]) x = {x[767:0], x[1023:768]};
        if (s[3]) x = {x[511:0], x[1023:512]};
        return x;
    endfunction
    // R8a QB_TOP_WBQ: inputs of the WBR write-back (below) and of the HQ packing: the core's fused / wide outputs
    // (f_y, w_y, gated by fo.v / wo.v) at the request cycle (WBQ 0), or registered one cycle with the tags one delay
    // stage later (WBQ 1: requests formed in the macro-write cycle and driven to the S macros without the boundary
    // registers; same macro-write cycle, same values).  f_vld_o / w_vld_o equal fo.v / wo.v (else err), so WBQ gates
    // with the registered tags only.  The slice flags stay at the request cycle (wq_* below).
    stp_t              fob, wob;
    logic              fvw, wvw;
    logic [NLF*17-1:0] fyw;
    logic [NLW*19-1:0] wyw;
`ifdef QBT_MUT_WBQ
    localparam int FOBI = D + 7;                                         // mutant: tags not delayed with the data
`else
    localparam int FOBI = D + 8;                                         // WBQ: fob = fdl[FOBI] (g_wbc copies it)
`endif
    if (WBQ) begin : g_wbq
        logic [NLF*17-1:0] fyq;  logic [NLW*19-1:0] wyq;
        always_ff @(posedge clk) begin fyq <= f_y; wyq <= w_y; end
        assign fob = fdl[FOBI];
        assign wob = wdl[D + 9];
        assign fvw = fob.v;  assign wvw = wob.v;  assign fyw = fyq;  assign wyw = wyq;
    end else begin : g_nwbq
        assign fob = fo;  assign wob = wo;
        assign fvw = fo.v && f_vld_o;  assign wvw = wo.v && w_vld_o;  assign fyw = f_y;  assign wyw = w_y;
    end
    // R7e QB_TOP_RSH: HQ word packing (unrotated) + shift -> shared rotator g_rsh (output rsh_o)
    always_comb begin : b_y
        logic [3:0] y;
        rsh_hq = fvw && fob.hm;
        y      = 4'(2 * fob.tp + 7'(fob.k[1]));
        rsh_l0 = 4'(2 * y + 4'(fob.k[0]));
        for (int pl = 0; pl < 8; pl++) for (int j = 0; j < 2; j++) for (int q = 0; q < 4; q++) for (int c5 = 0; c5 < 32; c5++)
            rsh_xw[128 * (2 * pl + j) + 32 * q + c5] = fyw[17 * (64 * q + 32 * j + c5) + pl];
    end
    logic [63:0]  wr_hq;  logic [7:0] wr_hqd;  logic [127:0] wr_z;
    always_comb begin : b_ef_ew
        logic [31:0]  ef, ew;  logic [7:0] af [32], aw [32];  logic [127:0] df [32], mf [32], dw [32], mw [32];
        logic [1023:0] pq, pz, pr;  logic [127:0] pqa, pza, pra;  logic [3:0] pqs, pzs, prs;  logic hd_on, z_on;   // R7e
        logic         cf, cw;
        ef = '0; ew = '0; cf = 1'b0; cw = 1'b0; wr_hq = '0; wr_hqd = '0; wr_z = '0;
        pq = '0; pz = '0; pr = '0; pqa = '0; pza = '0; pra = '0; pqs = '0; pzs = '0; prs = '0; hd_on = 1'b0; z_on = 1'b0;
        for (int l = 0; l < 32; l++) begin : l_l3 af[l] = '0; aw[l] = '0; df[l] = '0; mf[l] = '0; dw[l] = '0; mw[l] = '0; end
        // ---- fused
        if (fvw) begin : b_p4
            logic [88:0] p;
            p = pt[fob.pi];
            if (fob.hm) begin : b_y_l02
                logic [3:0] y, l0, bq;  logic [1:0] oy;
                logic [2047:0] xw, xd;  logic [127:0] xa, xc;               // 16 lanes x (128-b word, 8-b address)
                y  = 4'(2 * fob.tp + 7'(fob.k[1]));
                l0 = 4'(2 * y + 4'(fob.k[0]));
                oy = 2'(y >> 1);
`ifdef QBT_MUT_WBQ
                bq = {1'b0, 1'b0, oy};                                    // mutant: HQD rotation without the ct term
`else
                bq = {fob.ct[0], 1'b0, oy};                                // HQD base 8 ct[0] + oy
`endif
                for (int pl = 0; pl < 8; pl++) begin : l_pl5
                    for (int j = 0; j < 2; j++) begin : b_w_v
                        logic [127:0] w, v;  int ix, iz;
                        ix = 2 * pl + j;                                    // HQ word index (lane l0 + ix)
                        iz = 4 * j + int'(rotd(3'(pl)));                    // HQD word index (lane 16 + bq + iz)
                        for (int q = 0; q < 4; q++) for (int c5 = 0; c5 < 32; c5++)
                            w[32 * q + c5] = fyw[17 * (64 * q + 32 * j + c5) + pl];
                        for (int h = 0; h < 2; h++) for (int qq = 0; qq < 2; qq++) for (int c5 = 0; c5 < 32; c5++)
                            v[64 * h + 32 * qq + c5] = fyw[17 * (64 * (2 * qq) + 32 * j + c5) + pl];
                        xw[128 * ix +: 128] = w;  xa[8 * ix +: 8] = 8'd128 + 8'(8 * pl) + 8'(2 * fob.ct + 4'(j));
                        xd[128 * iz +: 128] = v;  xc[8 * iz +: 8] = 8'd128 + 8'(2 * pl) + 8'(fob.ct >> 1);
                        if (|w) wr_hq[8 * pl + 2 * fob.ct + j] = 1'b1;
                        if (|v[63:0] && !y[0]) wr_hqd[pl] = 1'b1;
                    end
                end
                if (`QB_TOP_RSH) begin                                      // R7e: HQ on g_rsh, HQD on the payload rotator
                    xw = RSHA ? rsh_o : rup16(xw, l0);  xa = rup8(xa, l0);   // R8a WBQ: own HQ rotator
                    hd_on = 1'b1;  pqa = xc;  pqs = bq;
                    for (int iz = 0; iz < 16; iz++) pq[64 * iz +: 64] = xd[128 * iz +: 64];
                end else begin
                    xw = rup16(xw, l0);  xa = rup8(xa, l0);                 // word ix -> lane l0 + ix
                    xd = rup16(xd, bq);  xc = rup8(xc, bq);                 // word iz -> lane 16 + bq + iz
                end
                for (int l = 0; l < 16; l++) begin : l_l4
                    ef[l] = !WBC; df[l] = xw[128 * l +: 128]; mf[l] = '1; af[l] = xa[8 * l +: 8];
                    ef[16 + l] = !y[0] && !WBC; df[16 + l] = xd[128 * l +: 128]; af[16 + l] = xc[8 * l +: 8];
                    mf[16 + l] = fob.k[0] ? {64'hffffffffffffffff, 64'd0} : {64'd0, 64'hffffffffffffffff};
                end
            end else begin : b_a_pg3
                logic [7:0] a [4];  logic [1:0] pg [4];
                for (int q = 0; q < 4; q++) begin : b_px_e3
                    logic [15:0] px;  logic [23:0] e;
                    px = 16'(fob.tp) * 16 + 16'(fob.k) * 4 + 16'(q);
                    e  = (24'(px) << (6 + pt_lgc(p))) + 24'(fob.ct) * 64;
                    a[q] = e[15:8];
`ifdef QBT_MUT_SWZ
                    pg[q] = (pt_lgc(p) == 3'd0) ? e[7:6] : e[7:6] ^ h2(a[q]);
`else
                    pg[q] = e[7:6] ^ h2(a[q]);
`endif
                    if (WBQ) begin a[q] = fsa_q[q];  pg[q] = fsg_q[q]; end   // R8a: registered (fsa / fsg)
                end
                for (int q = 0; q < 4; q++) for (int r = q + 1; r < 4; r++) if (pg[q] == pg[r]) cf = 1'b1;
                for (int G = 0; G < 4; G++) begin : l_G4
                    for (int col = 0; col < 8; col++) begin : b_w_aa
                        logic [127:0] w;  logic [7:0] aa;  logic en;
                        w = '0; aa = '0; en = 1'b0;
                        for (int q = 0; q < 4; q++)
                            if (pg[q] == 2'(G)) begin
                                en = 1'b1; aa = aa | a[q];
                                for (int i = 0; i < 8; i++) w[16 * i +: 16] = w[16 * i +: 16] | fyw[17 * (64 * q + 8 * col + i) +: 16];
                            end
                        ef[8 * G + col] = en; df[8 * G + col] = w; mf[8 * G + col] = '1; af[8 * G + col] = aa;
                    end
                end
            end
        end
        // ---- wide (block 6)
        if (wvw) begin : b_i0_y2
            logic [2:0] i0;  logic [1:0] y;  logic [127:0] mi;
            i0 = 3'd7 - 3'(wob.k);
            y  = 2'(wob.k >> 3);
            for (int b = 0; b < 128; b++) mi[b] = 3'(b % 8) == i0;          // bit i0 of every byte
            if (wob.kind == 3'd5) begin : b_bz_xz                            // b6.c1 -> Z planes
                logic [3:0] bz;  logic [2047:0] xz;  logic [127:0] xa;
                bz = {wob.ct[0], 1'b0, y};
                for (int pl = 0; pl < 8; pl++) begin : l_pl4
                    for (int jj = 0; jj < 2; jj++) begin : b_w_h
                        logic [127:0] w;  logic [15:0] h;  int iz;
                        iz = 4 * jj + int'(rotd(3'(pl)));
                        for (int q = 0; q < 4; q++) for (int cc = 0; cc < 4; cc++) begin : l_cc3
                            h[4 * q + cc] = wyw[19 * (8 * q + 4 * jj + cc) + pl];
                            for (int i = 0; i < 8; i++) w[32 * q + 8 * cc + i] = h[4 * q + cc];
                        end
                        xz[128 * iz +: 128] = w;  xa[8 * iz +: 8] = 8'd144 + 8'(4 * pl) + 8'(wob.ct >> 1);
                        if (|h) wr_z[16 * pl + 2 * wob.ct + jj] = 1'b1;
                    end
                end
                if (`QB_TOP_RSH) begin                                      // R7e: Z on the payload rotator
                    z_on = 1'b1;  pza = xa;  pzs = bz;
                    for (int iz = 0; iz < 16; iz++) for (int b = 0; b < 16; b++) pz[64 * iz + b] = xz[128 * iz + 8 * b];
                end else begin
                    xz = rup16(xz, bz);  xa = rup8(xa, bz);                 // word iz -> lane 16 + bz + iz
                end
                for (int l = 0; l < 16; l++) begin : l_l5
                    ew[16 + l] = !WBC; dw[16 + l] = xz[128 * l +: 128]; mw[16 + l] = mi; aw[16 + l] = xa[8 * l +: 8];
                end
            end else if (wob.kind == 3'd6) begin : b_idx_a2                  // b6.sc -> r lo / hi
                logic [6:0] idx;  logic [7:0] a;
                idx = 7'(wob.ct) * 16 + 7'(wob.k[4:1]);
                a   = idx < 7'd64 ? 8'd64 + 8'(idx) : 8'd128 + 8'(idx);
                for (int l = 0; l < 16; l++) begin : b_w2
                    logic [127:0] w;
                    for (int cc = 0; cc < 4; cc++) begin : b_r2
                        logic [18:0] r;
                        r = wyw[19 * (8 * ((l & 7) >> 1) + 4 * (l & 1) + cc) +: 19];
                        w[32 * cc +: 16] = r[15:0];
                        w[32 * cc + 16 +: 16] = 16'($signed(r[18:16]));
                    end
                    ew[l] = (l >> 3) == int'(wob.k[0]); dw[l] = w; mw[l] = '1; aw[l] = a;
                end
            end else if (wob.kind == 3'd7) begin : b_a_pg4                   // b6.c2 -> s
                logic [7:0] a [4];  logic [1:0] pg [4];  logic [127:0] m16;
                for (int b = 0; b < 128; b++) m16[b] = 3'(b / 16) == i0;
                for (int q = 0; q < 4; q++) begin : l_q2
                    a[q]  = 8'(2 * (q + 4 * y)) + 8'(wob.ct >> 2);
                    pg[q] = 2'(wob.ct) ^ h2(a[q]);
                end
                for (int q = 0; q < 4; q++) for (int r = q + 1; r < 4; r++) if (pg[q] == pg[r]) cw = 1'b1;
                for (int G = 0; G < 4; G++) begin : l_G3
                    for (int col = 0; col < 8; col++) begin : b_v_aa
                        logic [15:0] v;  logic [7:0] aa;  logic en;
                        v = '0; aa = '0; en = 1'b0;
                        for (int q = 0; q < 4; q++)
                            if (pg[q] == 2'(G)) begin en = 1'b1; aa = aa | a[q]; v = v | wyw[19 * (8 * q + col) +: 16]; end
                        ew[8 * G + col] = en; dw[8 * G + col] = {8{v}}; mw[8 * G + col] = m16; aw[8 * G + col] = aa;
                    end
                end
            end
        end
        // R7e: HQD + Z on one payload rotator (Z priority: lanes 16..31 take dw whenever Z writes, so df there is unused)
        if (`QB_TOP_RSH) begin
            pr = pq;  pra = pqa;  prs = pqs;
            if (z_on) begin
                pra = pza;  prs = pzs;
                for (int iz = 0; iz < 16; iz++) pr[64 * iz +: 16] = pz[64 * iz +: 16];
            end
            pr = rup16p(pr, prs);  pra = rup8(pra, prs);
            for (int l = 0; l < 16; l++) begin : l_l6
                if (hd_on) begin df[16 + l] = {pr[64 * l +: 64], pr[64 * l +: 64]};  af[16 + l] = pra[8 * l +: 8]; end
                if (z_on) begin
                    for (int q = 0; q < 4; q++) for (int cc = 0; cc < 4; cc++) for (int i = 0; i < 8; i++)
                        dw[16 + l][32 * q + 8 * cc + i] = pr[64 * l + 4 * q + cc];
                    aw[16 + l] = pra[8 * l +: 8];
                end
            end
        end
        wr_conf = cf | cw | ((ef & ew) != '0);
        if (WBQ) begin ef = efq;  ew = ewq; end                        // R8a: registered lane enables (efp / ewp)
        wr_en = ef | ew;
        for (int l = 0; l < 32; l++) begin : l_l7
            wr_d[l] = ew[l] ? dw[l] : (ef[l] ? df[l] : '0);  wr_m[l] = ew[l] ? mw[l] : (ef[l] ? mf[l] : '0);
            wr_a[l] = ew[l] ? aw[l] : (ef[l] ? af[l] : '0);
        end
    end
    // R8d hook QB_TOP_WBK = 1 (needs WBQ and RSH): every tag-derived control of the S write requests (lane enables,
    // addresses incl. the HQ / payload rotations, per-lane one-hot data-source selects, masks as per-lane classes, the
    // rotation amounts and the request conflict flag) is computed from the early tags (fo / wo, one stage before fob /
    // wob) and registered, so the macro-write cycle only has data AND-OR + the two data rotators behind registers (no
    // kind / hm decode fan-out to 4 096 data bits, no address mux in front of the macro conflict compare -> err).
    // Same macro-write cycle, same values (simulation compares them with the WBR requests every cycle unless
    // QBT_NOWBKCHK).  Mutant QBT_MUT_WBK: HQ rotation without the k[0] term.
    logic [127:0] wk_d [32], wk_m [32];  logic [7:0] wk_a [32];  logic wk_conf;
    if (WBK) begin : g_wbk
        logic [7:0]  ka [32];                               // early: lane address
        logic [31:0] khq, khqd, kz, kr, kmall, kmlo, kmhi;  // early: per-lane selects / mask classes
        logic [3:0]  kstr [32], kc2 [32];                   // early: stream / b6.c2 pixel q -> lane (G, col)
        logic [7:0]  kmi [32], km16 [32];                   // early: Z (bit i0 of each byte) / c2 (16-b group i0) masks
        logic [3:0]  kl0, kprs;  logic kzon, kconf;
        always_comb begin : b_ef_ew2
            logic [31:0] ef, ew;  logic [7:0] af [32], aw [32];  logic [127:0] pqa, pza, pra;  logic [3:0] pqs, pzs;
            logic hd_on, z_on, cf, cw;  logic [3:0] fstr [32], wc2 [32];  logic [7:0] wmi [32], wm16 [32];
            logic [31:0] fhq, fhqd, fall, flo, fhi, wz, wr, wall;
            ef = '0; ew = '0; cf = 1'b0; cw = 1'b0; hd_on = 1'b0; z_on = 1'b0; pqa = '0; pza = '0; pqs = '0; pzs = '0;
            fhq = '0; fhqd = '0; fall = '0; flo = '0; fhi = '0; wz = '0; wr = '0; wall = '0; kl0 = '0;
            for (int l = 0; l < 32; l++) begin : l_l8
                af[l] = '0; aw[l] = '0; fstr[l] = '0; wc2[l] = '0; wmi[l] = '0; wm16[l] = '0;
            end
            // ---- fused (fo = fob one cycle early)
            if (fvg) begin
                if (fo.hm) begin : b_y_l03
                    logic [3:0] y, l0, bq;  logic [1:0] oy;  logic [127:0] xa, xc;
                    y  = 4'(2 * fo.tp + 7'(fo.k[1]));
`ifdef QBT_MUT_WBK
                    l0 = 4'(2 * y);                                          // mutant: HQ rotation without k[0]
`else
                    l0 = 4'(2 * y + 4'(fo.k[0]));
`endif
                    oy = 2'(y >> 1);
`ifdef QBT_MUT_WBQ
                    bq = {1'b0, 1'b0, oy};
`else
                    bq = {fo.ct[0], 1'b0, oy};
`endif
                    for (int pl = 0; pl < 8; pl++) begin : l_pl3
                        for (int j = 0; j < 2; j++) begin : b_ix_iz
                            int ix, iz;
                            ix = 2 * pl + j;  iz = 4 * j + int'(rotd(3'(pl)));
                            xa[8 * ix +: 8] = 8'd128 + 8'(8 * pl) + 8'(2 * fo.ct + 4'(j));
                            xc[8 * iz +: 8] = 8'd128 + 8'(2 * pl) + 8'(fo.ct >> 1);
                        end
                    end
                    xa = rup8(xa, l0);  kl0 = l0;  hd_on = 1'b1;  pqa = xc;  pqs = bq;
                    for (int l = 0; l < 16; l++) begin : l_l9
                        ef[l] = !WBC;  af[l] = xa[8 * l +: 8];  fhq[l] = !WBC;  fall[l] = !WBC;      // R10a: g_wbc
                        ef[16 + l] = !y[0] && !WBC;  fhqd[16 + l] = !WBC;  fhi[16 + l] = fo.k[0] && !WBC;  flo[16 + l] = !fo.k[0] && !WBC;
                    end
                end else begin
                    for (int q = 0; q < 4; q++) for (int r = q + 1; r < 4; r++) if (fsg[q] == fsg[r]) cf = 1'b1;
                    for (int G = 0; G < 4; G++) begin : l_G2
                        for (int col = 0; col < 8; col++) begin : b_aa_en
                            logic [7:0] aa;  logic en;
                            aa = '0; en = 1'b0;
                            for (int q = 0; q < 4; q++)
                                if (fsg[q] == 2'(G)) begin en = 1'b1; aa = aa | fsa[q]; fstr[8 * G + col][q] = 1'b1; end
                            ef[8 * G + col] = en;  af[8 * G + col] = aa;  fall[8 * G + col] = 1'b1;
                        end
                    end
                end
            end
            // ---- wide (wo = wob one cycle early)
            if (wvg) begin : b_i0_y3
                logic [2:0] i0;  logic [1:0] y;  logic [7:0] oh;
                i0 = 3'd7 - 3'(wo.k);
                y  = 2'(wo.k >> 3);
                oh = 8'd1 << i0;
                if (wo.kind == 3'd5) begin : b_xa
                    logic [127:0] xa;
                    for (int pl = 0; pl < 8; pl++)
                        for (int jj = 0; jj < 2; jj++) xa[8 * (4 * jj + int'(rotd(3'(pl)))) +: 8] = 8'd144 + 8'(4 * pl) + 8'(wo.ct >> 1);
                    z_on = 1'b1;  pza = xa;  pzs = {wo.ct[0], 1'b0, y};
                    for (int l = 0; l < 16; l++) begin : l_l10 ew[16 + l] = !WBC;  wz[16 + l] = !WBC;  wmi[16 + l] = WBC ? 8'd0 : oh; end
                end else if (wo.kind == 3'd6) begin : b_idx_a3
                    logic [6:0] idx;  logic [7:0] a;
                    idx = 7'(wo.ct) * 16 + 7'(wo.k[4:1]);
                    a   = idx < 7'd64 ? 8'd64 + 8'(idx) : 8'd128 + 8'(idx);
                    for (int l = 0; l < 16; l++) begin : l_l11
                        ew[l] = (l >> 3) == int'(wo.k[0]);  aw[l] = a;  wr[l] = 1'b1;  wall[l] = 1'b1;
                    end
                end else if (wo.kind == 3'd7) begin : b_a_pg5
                    logic [7:0] a [4];  logic [1:0] pg [4];
                    for (int q = 0; q < 4; q++) begin : l_q3
                        a[q]  = 8'(2 * (q + 4 * y)) + 8'(wo.ct >> 2);
                        pg[q] = 2'(wo.ct) ^ h2(a[q]);
                    end
                    for (int q = 0; q < 4; q++) for (int r = q + 1; r < 4; r++) if (pg[q] == pg[r]) cw = 1'b1;
                    for (int G = 0; G < 4; G++) begin : l_G
                        for (int col = 0; col < 8; col++) begin : b_aa_en2
                            logic [7:0] aa;  logic en;
                            aa = '0; en = 1'b0;
                            for (int q = 0; q < 4; q++)
                                if (pg[q] == 2'(G)) begin en = 1'b1; aa = aa | a[q]; wc2[8 * G + col][q] = 1'b1; end
                            ew[8 * G + col] = en;  aw[8 * G + col] = aa;  wm16[8 * G + col] = oh;
                        end
                    end
                end
            end
            // payload rotator (HQD / Z, Z priority) addresses and shift
            pra = pqa;  kprs = pqs;
            if (z_on) begin pra = pza;  kprs = pzs; end
            pra = rup8(pra, kprs);  kzon = z_on;
            for (int l = 0; l < 16; l++) begin : l_l12
                if (hd_on) af[16 + l] = pra[8 * l +: 8];
                if (z_on)  aw[16 + l] = pra[8 * l +: 8];
            end
            kconf = cf | cw | ((ef & ew) != '0);
            // per lane: wide wins, else fused, else nothing (= the WBR request mux)
            for (int l = 0; l < 32; l++) begin : b_w_f
                logic w, f;
                w = ew[l];  f = ef[l] && !ew[l];
                ka[l]   = w ? aw[l] : f ? af[l] : '0;
                khq[l]  = f && fhq[l];   khqd[l] = f && fhqd[l];  kz[l] = w && wz[l];  kr[l] = w && wr[l];
                kstr[l] = f ? fstr[l] : '0;  kc2[l] = w ? wc2[l] : '0;
                kmall[l] = (f && fall[l]) || (w && wall[l]);  kmlo[l] = f && flo[l];  kmhi[l] = f && fhi[l];
                kmi[l]  = w ? wmi[l] : '0;  km16[l] = w ? wm16[l] : '0;
            end
        end
        // registers (macro-write cycle = fob / wob)
        logic [7:0]  qa [32];  logic [31:0] qhq, qhqd, qz, qr, qmall, qmlo, qmhi;  logic [3:0] qstr [32], qc2 [32];
        logic [7:0]  qmi [32], qm16 [32];  logic [3:0] ql0, qprs;  logic qzon, qconf;
        always_ff @(posedge clk) begin
            qa <= ka;  qhq <= khq;  qhqd <= khqd;  qz <= kz;  qr <= kr;  qmall <= kmall;  qmlo <= kmlo;  qmhi <= kmhi;
            qstr <= kstr;  qc2 <= kc2;  qmi <= kmi;  qm16 <= km16;  ql0 <= kl0;  qprs <= kprs;  qzon <= kzon;
        end
        always_ff @(posedge clk or negedge rst_g) if (!rst_g) qconf <= 1'b0; else qconf <= kconf;
        assign wk_conf = qconf;
        // macro-write cycle: data from fyw / wyw (registered core outputs) through the two rotators + AND-OR
        always_comb begin : b_xw_pr
            logic [2047:0] xw;  logic [1023:0] pr;
            for (int pl = 0; pl < 8; pl++) for (int j = 0; j < 2; j++) for (int q = 0; q < 4; q++) for (int c5 = 0; c5 < 32; c5++)
                xw[128 * (2 * pl + j) + 32 * q + c5] = fyw[17 * (64 * q + 32 * j + c5) + pl];
            xw = rup16(xw, ql0);
            pr = '0;
            for (int pl = 0; pl < 8; pl++) begin : l_pl2
                for (int j = 0; j < 2; j++) begin : b_iz
                    int iz;
                    iz = 4 * j + int'(rotd(3'(pl)));
                    for (int qq = 0; qq < 2; qq++) for (int c5 = 0; c5 < 32; c5++)
                        pr[64 * iz + 32 * qq + c5] = fyw[17 * (64 * (2 * qq) + 32 * j + c5) + pl];
                    if (qzon) for (int q = 0; q < 4; q++) for (int cc = 0; cc < 4; cc++)
                        pr[64 * iz + 4 * q + cc] = wyw[19 * (8 * q + 4 * j + cc) + pl];
                end
            end
            pr = rup16p(pr, qprs);
            for (int l = 0; l < 32; l++) begin : b_d_m
                logic [127:0] d, m, dz, dr;
                int col;
                col = l % 8;
                d = '0;  dz = '0;  dr = '0;
                if (l < 16) begin
                    for (int cc = 0; cc < 4; cc++) begin : b_r3
                        logic [18:0] r;
                        r = wyw[19 * (8 * ((l & 7) >> 1) + 4 * (l & 1) + cc) +: 19];
                        dr[32 * cc +: 16] = r[15:0];  dr[32 * cc + 16 +: 16] = 16'($signed(r[18:16]));
                    end
                    d = d | ({128{qhq[l]}} & xw[128 * l +: 128]) | ({128{qr[l]}} & dr);
                end else begin
                    for (int q = 0; q < 4; q++) for (int cc = 0; cc < 4; cc++) for (int i = 0; i < 8; i++)
                        dz[32 * q + 8 * cc + i] = pr[64 * (l - 16) + 4 * q + cc];
                    d = d | ({128{qhqd[l]}} & {pr[64 * (l - 16) +: 64], pr[64 * (l - 16) +: 64]}) | ({128{qz[l]}} & dz);
                end
                for (int q = 0; q < 4; q++) begin : b_ws
                    logic [127:0] ws;
                    for (int i = 0; i < 8; i++) ws[16 * i +: 16] = fyw[17 * (64 * q + 8 * col + i) +: 16];
                    d = d | ({128{qstr[l][q]}} & ws) | ({128{qc2[l][q]}} & {8{wyw[19 * (8 * q + col) +: 16]}});
                end
                for (int b = 0; b < 128; b++)
                    m[b] = qmall[l] | (qmlo[l] && b < 64) | (qmhi[l] && b >= 64) | qmi[l][b % 8] | qm16[l][b / 16];
                wk_d[l] = d;  wk_m[l] = m;  wk_a[l] = qa[l];
            end
        end
`ifndef SYNTHESIS
`ifndef QBT_NOWBKCHK
        always @(posedge clk) if (rst_g) begin
            for (int l = 0; l < 32; l++)
                if (wr_en[l] && (wk_d[l] !== wr_d[l] || wk_m[l] !== wr_m[l] || wk_a[l] !== wr_a[l]))
                    $error("qb_top WBK: lane %0d write request differs from WBR (now %0d)", l, now);
            if (wk_conf !== wr_conf) $error("qb_top WBK: conflict flag differs (now %0d)", now);
        end
`endif
`endif
    end else begin : g_nwbk
        for (genvar l = 0; l < 32; l++) begin : g_l
            assign wk_d[l] = '0;  assign wk_m[l] = '0;  assign wk_a[l] = '0;
        end
        assign wk_conf = 1'b0;
    end
    wire [31:0]  u_en = `QB_TOP_WBR ? wr_en : sw_en;
    wire         u_conf = WBK ? wk_conf : `QB_TOP_WBR ? wr_conf : sw_conf;
    // R8a WBQ: slice-flag hits at the request cycle (as wr_hq / wr_hqd / wr_z with WBQ 0), from f_y / w_y and fo / wo;
    // WBQ 2: from the registered outputs and tags (wr_hq / wr_hqd / wr_z of the retimed requests): one cycle later
    logic [63:0]  wq_hq;  logic [7:0] wq_hqd;  logic [127:0] wq_z;
    always_comb begin
        wq_hq = '0;  wq_hqd = '0;  wq_z = '0;
        if (WBQF) begin
            wq_hq = wr_hq;  wq_hqd = wr_hqd;  wq_z = wr_z;
        end else if (fvg && fo.hm) begin
            logic [3:0] y;
            y = 4'(2 * fo.tp + 7'(fo.k[1]));
            for (int pl = 0; pl < 8; pl++) begin : l_plh
                    for (int j = 0; j < 2; j++) begin : l_j2
                        logic [127:0] w;  logic [63:0] v;
                        for (int q = 0; q < 4; q++) for (int c5 = 0; c5 < 32; c5++) w[32 * q + c5] = f_y[17 * (64 * q + 32 * j + c5) + pl];
                        for (int qq = 0; qq < 2; qq++) for (int c5 = 0; c5 < 32; c5++) v[32 * qq + c5] = f_y[17 * (64 * (2 * qq) + 32 * j + c5) + pl];
                        if (|w) wq_hq[8 * pl + 2 * fo.ct + j] = 1'b1;
                        if (|v && !y[0]) wq_hqd[pl] = 1'b1;
                    end
            end
        end
        if (!WBQF && wvg && wo.kind == 3'd5)
            for (int pl = 0; pl < 8; pl++) begin : l_plz
                    for (int jj = 0; jj < 2; jj++) begin : l_jj
                        logic [15:0] h;
                        for (int q = 0; q < 4; q++) for (int cc = 0; cc < 4; cc++) h[4 * q + cc] = w_y[19 * (8 * q + 4 * jj + cc) + pl];
                        if (|h) wq_z[16 * pl + 2 * wo.ct + jj] = 1'b1;
                    end
            end
    end
    wire [63:0]  u_hq = WBQ ? wq_hq : `QB_TOP_WBR ? wr_hq : hit_hq;
    wire [7:0]   u_hqd = WBQ ? wq_hqd : `QB_TOP_WBR ? wr_hqd : hit_hqd;
    wire [127:0] u_z = WBQ ? wq_z : `QB_TOP_WBR ? wr_z : hit_z;
    // b2 capture FIFO (2 deep) + line counter
    always_ff @(posedge clk or negedge rst_g)
        if (!rst_g) begin b2f_n <= '0; b2_j <= '0; b2_ovf <= 1'b0; b2fv <= 1'b0; end
        else begin : b_pop
            logic pop;
            pop = (b2f_n != 2'd0) && (b2_j == b2_nl);
            b2_j <= (b2f_n != 2'd0) ? (pop ? 2'd0 : b2_j + 2'd1) : 2'd0;
            if (pop) begin b2f_d[0] <= b2d[1]; b2f_pi[0] <= b2f_pi[1]; b2f_tp[0] <= b2f_tp[1]; b2f_ct[0] <= b2f_ct[1]; end
            if (WBQ && b2fv && !(pop && !b2fs)) b2f_d[b2fs && !pop] <= b2r;  // R8a: deferred write of last cycle's b2
            b2fv <= 1'b0;
            if (b2_e) begin : b_slot
                logic [1:0] slot;
                slot = (b2f_n - {1'b0, pop});
                if (slot > 2'd1) b2_ovf <= 1'b1;
                else begin
                    if (!WBQ) b2f_d[slot] <= b2;
                    b2f_pi[slot] <= bo.pi; b2f_tp[slot] <= bo.tp; b2f_ct[slot] <= bo.ct;
                    b2fv <= 1'b1;  b2fs <= slot[0];
                end
            end
            b2f_n <= b2f_n - {1'b0, pop} + {1'b0, b2_e};
        end
    // ================================================================ R10a QB_WB_COL: column-local int8 write-back
    // (header).  All columns run in lockstep, so the pending sets / tags are shared; data and lanes are per column c
    // (lanes 8 r + c), i.e. column c's f_y / w_y bits only reach registers and S macros of column c.
    logic [31:0]  c_en;  logic [7:0] c_a [32];  logic [127:0] c_d [32], c_m [32];  logic c_err;
    if (WBC) begin : g_wbc
        logic [127:0] ha [8][8];  logic [31:0] hs0 [8][8];  logic hs0v;   // HQ [col][pl]: bit 32 k + 8 q + i
        logic [7:0]   hpend;  logic [1:0] htp, hct;                     // HQ words of the last completed job
        logic [31:0]  hde [8][8], hdo [8][8], hds [8][8];  logic hdsv;   // HQD fragments of the even / odd ct job of a
        logic [7:0]   hdpend;  logic [1:0] hoy;  logic hh;              // pair [col][pl] (bit 8 ox + i), even side copy
        logic [31:0]  zb [8][8];                                        // Z [col][pl]: bit 8 q + i
        logic [7:0]   zpend;  logic [1:0] zy;  logic [3:0] zct;  logic zkh;
        logic [7:0]   hclr, zclr, dclr;  logic cerr;
        wire hjob = fvw && fob.hm;
        wire zjob = wvw && wob.kind == 3'd5;
        // FPGA Fmax: the HQ / HQD write controls of column c come from column c's copy of fob (qb_rep, one per
        // column): {hjob, k[1:0], ct[0]} of fdl[FOBI] (WBC needs WBQ: fob = fdl[FOBI], fvw = fob.v), each copy loaded
        // every cycle from fdl[FOBI - 1] with fdl's reset, so it equals fob's fields in every cycle.
        logic [7:0][3:0] fbc;
        qb_rep #(.W(4), .N(8), .RST(1)) u_fbc (.clk, .rst_n(rst_g), .en(1'b1), .q(fbc),
            .d({fdl[FOBI - 1].v && fdl[FOBI - 1].hm, fdl[FOBI - 1].k[1:0], fdl[FOBI - 1].ct[0]}));
`ifndef SYNTHESIS
        always_ff @(posedge clk)
            if (rst_g) for (int c = 0; c < 8; c++)
                if (fbc[c] != {hjob, fob.k[1:0], fob.ct[0]}) $error("qb_top: fob copy %0d differs", c);
`endif
        always_comb begin : b_busy
            logic [3:0] busy;
            c_en = '0;  hclr = '0;  zclr = '0;  dclr = '0;  cerr = 1'b0;
            for (int l = 0; l < 32; l++) begin : l_l13 c_a[l] = '0;  c_d[l] = '0;  c_m[l] = '0; end
            for (int r = 0; r < 4; r++) busy[r] = |wr_en[8 * r +: 8];
            // Z: the last completed 4-cycle group, row 2 + b takes the planes with pl[0] = b ^ ct[0], lowest first
            if (zpend != '0) begin
                for (int b = 0; b < 2; b++) begin : b_pl_f
                    logic [2:0] pl;  logic f;
                    f = 1'b0;  pl = '0;
                    for (int k = 3; k >= 0; k--) if (zpend[2 * k + (b ^ zct[0])]) begin f = 1'b1;  pl = 3'(2 * k + (b ^ zct[0])); end
                    if (f) begin
                        if (busy[2 + b]) cerr = 1'b1;
                        busy[2 + b] = 1'b1;  zclr[pl] = 1'b1;
                        for (int c = 0; c < 8; c++) begin : l_c
                            c_en[16 + 8 * b + c] = 1'b1;
                            c_a[16 + 8 * b + c] = 8'd144 + 8'(4 * pl) + 8'(zct >> 1);
                            for (int q = 0; q < 4; q++) for (int i = 0; i < 4; i++) begin : l_i
                                c_d[16 + 8 * b + c][32 * zy + 8 * q + 4 * !zkh + i] = zb[c][pl][8 * q + 4 * !zkh + i];
                                c_m[16 + 8 * b + c][32 * zy + 8 * q + 4 * !zkh + i] = 1'b1;
                            end
                        end
                    end
                end
            end
            // HQ: pending words of the last job into free rows, row r takes pl = (r - tp) & 3 (+ 4)
            for (int r = 0; r < 4; r++) begin : b_pl_f2
                logic [2:0] pl;  logic f;
                pl = {1'b0, 2'(r) - htp};  f = 1'b0;
                if (hpend[pl]) f = 1'b1;
                else if (hpend[pl + 3'd4]) begin f = 1'b1;  pl = pl + 3'd4; end
                if (f && !busy[r]) begin
                    busy[r] = 1'b1;  hclr[pl] = 1'b1;
                    for (int c = 0; c < 8; c++) begin : b_rr
`ifdef QBT_MUT_WBC
                        int rr;  rr = (r + 1) % 4;                         // mutant: HQ word one row off
`else
                        int rr;  rr = r;
`endif
                        c_en[8 * rr + c] = 1'b1;
                        c_a[8 * rr + c] = (rr < 2 ? 8'd128 : 8'd176) + 8'(4 * pl) + 8'(hct);
                        c_d[8 * rr + c] = {ha[c][pl][127:32], hs0v ? hs0[c][pl] : ha[c][pl][31:0]};
                        c_m[8 * rr + c] = '1;
                    end
                end
            end
            // HQD: pending pair (oy, h) into free rows 2 + b, b = (oy ^ pl) & 1, lowest plane first; 64 b per write
            if (hdpend != '0)
                for (int b = 0; b < 2; b++) begin : b_pl_f3
                    logic [2:0] pl;  logic f;
                    f = 1'b0;  pl = '0;
                    for (int k = 3; k >= 0; k--) if (hdpend[2 * k + (b ^ hoy[0])]) begin f = 1'b1;  pl = 3'(2 * k + (b ^ hoy[0])); end
                    if (f && !busy[2 + b]) begin
                        busy[2 + b] = 1'b1;  dclr[pl] = 1'b1;
                        for (int c = 0; c < 8; c++) begin : l_c2
                            c_en[16 + 8 * b + c] = 1'b1;
                            c_a[16 + 8 * b + c] = 8'd128 + 8'(2 * pl) + 8'(hh);
                            c_d[16 + 8 * b + c][32 * hoy[1] +: 32] = hdsv ? hds[c][pl] : hde[c][pl];
                            c_d[16 + 8 * b + c][64 + 32 * hoy[1] +: 32] = hdo[c][pl];
                            c_m[16 + 8 * b + c][32 * hoy[1] +: 32] = '1;
                            c_m[16 + 8 * b + c][64 + 32 * hoy[1] +: 32] = '1;
                        end
                    end
                end
        end
        always_ff @(posedge clk) begin
            for (int c = 0; c < 8; c++) begin : b_fc
                logic hj, ct0;  logic [1:0] k;
                {hj, k, ct0} = fbc[c];
                if (hj) for (int pl = 0; pl < 8; pl++) begin : l_pl
                    for (int q = 0; q < 4; q++) for (int i = 0; i < 8; i++)
                        ha[c][pl][32 * k + 8 * q + i] <= fyw[17 * (64 * q + 8 * c + i) + pl];
                    if (!k[1]) for (int qq = 0; qq < 2; qq++) for (int i = 0; i < 8; i++)
                        if (ct0) hdo[c][pl][8 * (2 * k[0] + qq) + i] <= fyw[17 * (64 * (2 * qq) + 8 * c + i) + pl];
                        else     hde[c][pl][8 * (2 * k[0] + qq) + i] <= fyw[17 * (64 * (2 * qq) + 8 * c + i) + pl];
                    if (k == 2'd0 && !ct0) hds[c][pl] <= hde[c][pl];
                    if (k == 2'd0) hs0[c][pl] <= ha[c][pl][31:0];
                end
            end
            if (zjob)
                for (int c = 0; c < 8; c++) for (int pl = 0; pl < 8; pl++) for (int q = 0; q < 4; q++)
                    zb[c][pl][8 * q + 7 - wob.k[2:0]] <= wyw[19 * (8 * q + c) + pl];
        end
        always_ff @(posedge clk or negedge rst_g)
            if (!rst_g) begin hpend <= '0;  hs0v <= 1'b0;  zpend <= '0;  hdpend <= '0;  hdsv <= 1'b0;  hoy <= '0;  hh <= 1'b0;  c_err <= 1'b0;  htp <= '0;  hct <= '0;  zy <= '0;  zct <= '0;  zkh <= 1'b0; end
            else begin : b_hp_zp
                logic [7:0] hp, zp, dp;  logic e;
                hp = hpend & ~hclr;  zp = zpend & ~zclr;  dp = hdpend & ~dclr;  e = cerr;
                // HQD: a pair completes at k = 1 of its odd-ct job; the next even job's k = 0 saves the even fragments
                // (side copy), the next odd job's k = 0 with fragments still pending is an error
                if (hjob && fob.k[1:0] == 2'd0 && !fob.ct[0] && dp != '0) hdsv <= 1'b1;
                if (hjob && fob.k[1:0] == 2'd0 && fob.ct[0] && dp != '0) e = 1'b1;
                if (hjob && fob.k[1:0] == 2'd1 && fob.ct[0]) begin
                    if (dp != '0) e = 1'b1;
                    dp = '1;  hoy <= fob.tp[1:0];  hh <= fob.ct[1];  hdsv <= 1'b0;
                end
                if (s_ren && s_ra >= 8'd192 && s_ra < 8'd208 && hdpend != '0) e = 1'b1;
                hdpend <= dp;
                // HQ: slice 0 of pending words saved before the next job's k = 0 overwrites it; k = 1 / 3 with words
                // still pending (slice 1 / the whole buffer would be lost) is an error
                if (hjob && fob.k[1:0] == 2'd0 && hp != '0) hs0v <= 1'b1;
                if (hjob && fob.k[1:0] != 2'd0 && hp != '0) e = 1'b1;
                if (hjob && fob.k[1:0] == 2'd3) begin hp = '1;  htp <= fob.tp[1:0];  hct <= fob.ct[1:0];  hs0v <= 1'b0; end
                if (zjob && wob.k[1:0] == 2'd3) begin
                    if (zp != '0) e = 1'b1;
                    zp = '1;  zy <= 2'(wob.k >> 3);  zkh <= wob.k[2];  zct <= wob.ct;
                end
                // a read of an int8 map kind with buffered words of that kind still pending (stale data)
                if (s_ren && s_ra >= 8'd128 && s_ra < 8'd192 && hpend != '0) e = 1'b1;
                if (s_ren && s_ra >= 8'd208 && zpend != '0) e = 1'b1;
                hpend <= hp;  zpend <= zp;  c_err <= e;
            end
`ifdef QBT_STAT_WBC
        // sim-only: drain latency (cycles from a batch's completion to its last buffered write) and slack (first act
        // read of the kind after its last drain, minus that drain), max / min over the run
        int tc [3], lmax [3], ldone [3], smin [3];  logic [2:0] wait_rd;
        initial for (int k = 0; k < 3; k++) begin : l_k lmax[k] = 0;  smin[k] = 1 << 30;  ldone[k] = 0; end
        always @(posedge clk) if (rst_g) begin
            logic [7:0] pn [3], pc [3];  int kr;
            pn[0] = hpend;  pc[0] = hclr;  pn[1] = hdpend;  pc[1] = dclr;  pn[2] = zpend;  pc[2] = zclr;
            if (hjob && fob.k[1:0] == 2'd3) tc[0] = int'(now);
            if (hjob && fob.k[1:0] == 2'd1 && fob.ct[0]) tc[1] = int'(now);
            if (zjob && wob.k[1:0] == 2'd3) tc[2] = int'(now);
            for (int k = 0; k < 3; k++) if (pn[k] != '0 && (pn[k] & ~pc[k]) == '0) begin
                if (int'(now) - tc[k] > lmax[k]) lmax[k] = int'(now) - tc[k];
                ldone[k] = int'(now);  wait_rd[k] = 1'b1;
            end
            kr = !s_ren ? -1 : s_ra < 8'd128 ? -1 : s_ra < 8'd192 ? 0 : s_ra < 8'd208 ? 1 : 2;
            if (kr >= 0 && wait_rd[kr]) begin
                if (int'(now) - ldone[kr] < smin[kr]) smin[kr] = int'(now) - ldone[kr];
                wait_rd[kr] = 1'b0;
            end
        end
        final $display("WBCSTAT drain latency max HQ %0d HQD %0d Z %0d; slack to next read min HQ %0d HQD %0d Z %0d",
                       lmax[0], lmax[1], lmax[2], smin[0], smin[1], smin[2]);
`endif
    end else begin : g_nwbc
        assign c_en = '0;  assign c_err = 1'b0;
        for (genvar l = 0; l < 32; l++) begin : g_l
            assign c_a[l] = '0;  assign c_d[l] = '0;  assign c_m[l] = '0;
        end
    end
    wire c_conf = (c_en & wr_en) != '0;                        // R10a: a buffered write on a lane of another request
    // boundary write registers
    if (WBQ) begin : g_swq                                  // R8a WBQ: requests already in the macro-write cycle
        always_comb begin
            s_we = wr_en | c_en;                                            // R10a: + column-local buffered writes
            for (int l = 0; l < 32; l++)
                if (c_en[l]) begin s_wa[l] = c_a[l]; s_wd[l] = c_d[l]; s_wm[l] = c_m[l]; end
                else if (WBK) begin s_wa[l] = wk_a[l]; s_wd[l] = wk_d[l]; s_wm[l] = wk_m[l]; end   // R8d
                else begin s_wa[l] = wr_a[l]; s_wd[l] = wr_d[l]; s_wm[l] = wr_m[l]; end
        end
    end else begin : g_swr
        always_ff @(posedge clk) begin
            s_we <= u_en;
            for (int l = 0; l < 32; l++)
                if (`QB_TOP_WBR) begin s_wa[l] <= wr_a[l]; s_wd[l] <= wr_d[l]; s_wm[l] <= wr_m[l]; end
                else begin s_wa[l] <= sw_a[l]; s_wd[l] <= sw_d[l]; s_wm[l] <= sw_m[l]; end
        end
    end
    always_ff @(posedge clk) begin
        for (int mp = 0; mp < 2; mp++) begin : l_mp2
            b_we[mp] <= bw_en[mp];
            for (int m = 0; m < 4; m++) begin : l_m2 b_wa[mp][m] <= bw_a[mp][m]; b_wd[mp][m] <= bw_d[mp][m]; b_wm[mp][m] <= bw_m[mp][m]; end
        end
    end

    // ================================================================ slice-flag queue -> qb_act2 flag port (1 / cycle)
    if (`QB_TOP_FPR) begin : g_fpr
`ifdef QBT_MUT_FPR
        always_ff @(posedge clk or negedge rst_g)                         // mutant: index not registered with the rest
            if (!rst_g) begin fa_clr <= 1'b0; fa_we <= 1'b0; end
            else begin fa_clr <= f_clr; fa_we <= f_we; fa_nz <= f_nz; fa_bank <= f_bank; end
        assign fa_idx = f_idx;
`else
        always_ff @(posedge clk or negedge rst_g)
            if (!rst_g) begin fa_clr <= 1'b0; fa_we <= 1'b0; end
            else begin fa_clr <= f_clr; fa_we <= f_we; fa_nz <= f_nz; fa_bank <= f_bank; fa_idx <= f_idx; end
`endif
    end else begin : g_nfpr
        assign fa_clr = f_clr;  assign fa_we = f_we;  assign fa_nz = f_nz;  assign fa_bank = f_bank;  assign fa_idx = f_idx;
    end
    logic [63:0] fp_hq, fs_hq;  logic [7:0] fp_hqd, fs_hqd;  logic [127:0] fp_z, fs_z;
    // R8d QB_TOP_FFT: lowest set index of 128 bits as a balanced tree of (any, index) pairs (7 levels of 2:1 select;
    // the loop form synthesised to a ~40-gate ripple chain fp_z -> f_idx -> qb_act2 f_hq).  Mutants QBT_MUT_FFT = 1
    // (top level prefers the upper half), 2 (level-0 index bit dropped).
    function automatic logic [6:0] ff128(input logic [127:0] x);
        logic [127:0] v;  logic [6:0] ix [128];
        v = x;
        for (int i = 0; i < 128; i++) ix[i] = '0;
        for (int lv = 0; lv < 7; lv++) begin : l_lv
            for (int i = 0; i < (64 >> lv); i++) begin : b_vl_vh
                logic vl, vh;  logic [6:0] il, ih;
                vl = v[2 * i];  vh = v[2 * i + 1];  il = ix[2 * i];  ih = ix[2 * i + 1];
                ih[lv] = 1'b1;
                v[i] = vl | vh;
`ifndef QBT_MUT_FFT
                ix[i] = vl ? il : ih;
`else
                if (`QBT_MUT_FFT == 1) ix[i] = (lv == 6 ? !vh : vl) ? il : ih;   // mutant 1: top level prefers the upper half
                else ix[i] = vl ? il : {ih[6:1], ih[0] && lv != 0};              // mutant 2: level-0 index bit dropped
`endif
            end
        end
        return ix[0];
    endfunction
    logic [1:0] quiet [3];
    always_comb begin
        f_clr = 1'b0; f_we = 1'b0; f_nz = 1'b0; f_bank = '0; f_idx = '0;
        if (clr != 3'd0) begin f_clr = 1'b1; f_bank = 2'(clr - 3'd1); end
        else if (fp_hq != '0) begin
            f_we = 1'b1; f_nz = 1'b1; f_bank = 2'd0;
            if (`QB_TOP_FFT) f_idx = ff128({64'd0, fp_hq});                  // R8d FFT
            else for (int i = 63; i >= 0; i--) if (fp_hq[i]) f_idx = 7'(i);
        end else if (fp_hqd != '0) begin
            f_we = 1'b1; f_nz = 1'b1; f_bank = 2'd1;
            if (`QB_TOP_FFT) f_idx = ff128({120'd0, fp_hqd});                  // R8d FFT
            else for (int i = 7; i >= 0; i--) if (fp_hqd[i]) f_idx = 7'(i);
        end else if (fp_z != '0) begin
            f_we = 1'b1; f_nz = 1'b1; f_bank = 2'd2;
            if (`QB_TOP_FFT) f_idx = ff128(fp_z);                  // R8d FFT
            else for (int i = 127; i >= 0; i--) if (fp_z[i]) f_idx = 7'(i);
        end
    end
    always_ff @(posedge clk or negedge rst_g)
        if (!rst_g) begin clr <= '0; fp_hq <= '0; fs_hq <= '0; fp_hqd <= '0; fs_hqd <= '0; fp_z <= '0; fs_z <= '0; quiet <= '{2'd0, 2'd0, 2'd0}; end
        else if (go) begin clr <= 3'd3; fp_hq <= '0; fs_hq <= '0; fp_hqd <= '0; fs_hqd <= '0; fp_z <= '0; fs_z <= '0; quiet <= '{2'd0, 2'd0, 2'd0}; end
        else begin : b_nh_nd
            logic [63:0] nh;  logic [7:0] nd;  logic [127:0] nz;
            if (clr != 3'd0) clr <= clr - 3'd1;
            nh = fp_hq; nd = fp_hqd; nz = fp_z;
            if (f_we) unique case (f_bank)
                2'd0: nh[f_idx[5:0]] = 1'b0;
                2'd1: nd[f_idx[2:0]] = 1'b0;
                default: nz[f_idx] = 1'b0;
            endcase
            fp_hq  <= nh | (u_hq & ~fs_hq);   fs_hq  <= fs_hq | u_hq;
            fp_hqd <= nd | (u_hqd & ~fs_hqd); fs_hqd <= fs_hqd | u_hqd;
            fp_z   <= nz | (u_z & ~fs_z);     fs_z   <= fs_z | u_z;
            for (int bk = 0; bk < 3; bk++) begin : b_act
                logic act_;
                act_ = ((f_we || f_clr) && f_bank == 2'(bk)) || (bk == 0 ? u_hq != '0 : bk == 1 ? u_hqd != '0 : u_z != '0);
                quiet[bk] <= act_ ? 2'd0 : (quiet[bk] == 2'd3 ? 2'd3 : quiet[bk] + 2'd1);
            end
        end
    for (genvar bk = 0; bk < 3; bk++) begin : g_fq
        assign fl_quiet[bk] = quiet[bk] >= 2'd2;
    end

    // ================================================================ R3b: sequencer + params path (hook, R3B = 1)
    // (t2_c / pf_c / pw_c declared before the core instance: R4, DC needs declaration before use)
    logic          seq_err, prm_err;
    if (R3B) begin : g_r3b
        logic [5183:0] pf_s;  logic [5055:0] pw_s;  logic [1087:0] t2_s;
        stp_t fe_, we_;  cev_t ce_, cu_;
        assign fe_ = fdl[D];  assign we_ = wdl[D];  assign ce_ = cdl[DI];  assign cu_ = cdl[DI + 2];
        if (`QB_SEQ_RT == 0) begin : g_s0
        qb_seq #(.NT(`QB_SEQ_NT), .NLT(`QB_SEQ_NLT), .DSCM(`QB_SEQ_DSCM)) u_seq (
            .clk, .rst_n(rr[3]), .go, .run, .now, .h_we, .h_sel, .h_addr, .h_d(h_data[95:0]), .pt, .done, .p_fire(s_pfire),
            .p_pi(s_ppi), .tgo(s_tgo), .l_pos0, .l_pos1, .fl_quiet, .l_ok(s_lok), .l_seq0(s_lseq0), .l_seq1(s_lseq1),
            .d_vld, .d_eot, .fs_hq, .fs_hqd, .fs_z, .c_fire(s_cfire), .c_cmp(s_ccmp), .c_pi(s_cpi), .c_tp(s_ctp),
            .c_ct(s_cct), .f_fire(s_ffire), .f_job(s_fjob), .w_fire(s_wfire), .w_job(s_wjob), .err(seq_err));
        end else begin : g_rt
        // R4b: retimed sequencer (hw/rtl/qb_seq_rt.sv), same cycle behaviour; in simulation the R3b qb_seq runs in
        // lockstep on the same inputs and any output difference sets err (QBT_NOLOCK: off, for mutant runs)
        logic seq_err_rt, lk_err;
        qb_seq_rt #(.NT(`QB_SEQ_NT), .NLT(`QB_SEQ_NLT), .LSW(`QB_SEQ_LSW)) u_seq (
            .clk, .rst_n(rr[3]), .go, .run, .now, .h_we, .h_sel, .h_addr, .h_d(h_data[95:0]), .pt, .done, .p_fire(s_pfire),
            .p_pi(s_ppi), .tgo(s_tgo), .l_pos0, .l_pos1, .fl_quiet, .l_ok(s_lok), .l_seq0(s_lseq0), .l_seq1(s_lseq1),
            .d_vld, .d_eot, .fs_hq, .fs_hqd, .fs_z, .c_fire(s_cfire), .c_cmp(s_ccmp), .c_pi(s_cpi), .c_tp(s_ctp),
            .c_ct(s_cct), .f_fire(s_ffire), .f_job(s_fjob), .w_fire(s_wfire), .w_job(s_wjob), .err(seq_err_rt));
`ifndef SYNTHESIS
`ifndef QBT_NOLOCK
        logic [1:0]  r_pfire, r_tgo, r_lok;  logic [4:0] r_ppi [2];  logic [15:0] r_lseq0, r_lseq1, r_fjob, r_wjob;
        logic        r_cfire, r_ccmp, r_ffire, r_wfire, r_err;  logic [4:0] r_cpi;  logic [6:0] r_ctp;  logic [3:0] r_cct;
        qb_seq #(.NT(`QB_SEQ_NT), .NLT(`QB_SEQ_NLT), .DSCM(0)) u_ref (
            .clk, .rst_n(rr[3]), .go, .run, .now, .h_we, .h_sel, .h_addr, .h_d(h_data[95:0]), .pt, .done, .p_fire(r_pfire),
            .p_pi(r_ppi), .tgo(r_tgo), .l_pos0, .l_pos1, .fl_quiet, .l_ok(r_lok), .l_seq0(r_lseq0), .l_seq1(r_lseq1),
            .d_vld, .d_eot, .fs_hq, .fs_hqd, .fs_z, .c_fire(r_cfire), .c_cmp(r_ccmp), .c_pi(r_cpi), .c_tp(r_ctp),
            .c_ct(r_cct), .f_fire(r_ffire), .f_job(r_fjob), .w_fire(r_wfire), .w_job(r_wjob), .err(r_err));
        int nlk = 0;
        wire lk_d = s_pfire != r_pfire || (s_pfire[0] && s_ppi[0] != r_ppi[0]) || (s_pfire[1] && s_ppi[1] != r_ppi[1]) ||
                    s_tgo != r_tgo || s_lok != r_lok || (s_lok[0] && s_lseq0 != r_lseq0) || (s_lok[1] && s_lseq1 != r_lseq1) ||
                    s_cfire != r_cfire || (s_cfire && {s_ccmp, s_cpi, s_ctp, s_cct} != {r_ccmp, r_cpi, r_ctp, r_cct}) ||
                    s_ffire != r_ffire || (s_ffire && s_fjob != r_fjob) || s_wfire != r_wfire || (s_wfire && s_wjob != r_wjob);
        always_ff @(posedge clk or negedge rst_g)
            if (!rst_g) lk_err <= 1'b0;
            else if (run && lk_d) begin
                lk_err <= 1'b1;
                nlk <= nlk + 1;
                if (nlk < 5) $display("QB_SEQ_LOCKSTEP mismatch now %0d: pfire %b/%b tgo %b/%b lok %b/%b cfire %b/%b ffire %b/%b fjob %h/%h wfire %b/%b",
                                      now, s_pfire, r_pfire, s_tgo, r_tgo, s_lok, r_lok, s_cfire, r_cfire, s_ffire, r_ffire,
                                      s_fjob, r_fjob, s_wfire, r_wfire);
            end
`else
        assign lk_err = 1'b0;
`endif
`else
        assign lk_err = 1'b0;
`endif
        assign seq_err = seq_err_rt | lk_err;
        end
        qb_prm #(.HSEL(HSEL), .NFF(`QB_PRM_NFF), .NFW(`QB_PRM_NFW), .NFT(`QB_PRM_NFT), .HPW(HPW), .COL(`QB_PRM_COL)) u_prm (
            .clk, .rst_n(rr[4]), .go, .h_we, .h_sel, .h_addr, .h_d(h_data[1295:0]),
            .u_early({ce_.v && ce_.cmp, we_.v && we_.k == 5'd0, fe_.v && (fe_.hm ? fe_.k == 5'd3 : fe_.k == 5'd0)}),
            .u_use({cu_.v && cu_.cmp, wp.v && wp.k == 5'd0, fp.v && (fp.hm ? fp.k == 5'd3 : fp.k == 5'd0)}),
            .tag_f({fp.hm ? 4'd0 : fp.ct, fp.pi}), .tag_w({wp.ct, wp.pi}), .tag_t({cu_.ct, cu_.pi}),
            .pf(pf_s), .pw(pw_s), .t2(t2_s), .err(prm_err));
        wire [95:0] ptf = pt[fp.pi], ptw = pt[wp.pi];
        assign pf_c = {ptf[93:89], pf_s};
        assign pw_c = {ptw[91:89], pw_s};
        assign t2_c = t2_s;
    end else begin : g_r3a
        assign pf_c = pf_q;  assign pw_c = pw_q;  assign t2_c = t2_q;
        assign seq_err = 1'b0;  assign prm_err = 1'b0;
        assign s_pfire = '0; assign s_tgo = '0; assign s_lok = '0; assign s_ppi[0] = '0; assign s_ppi[1] = '0;
        assign s_lseq0 = '0; assign s_lseq1 = '0; assign s_fjob = '0; assign s_wjob = '0; assign s_cfire = 1'b0;
        assign s_ccmp = 1'b0; assign s_ffire = 1'b0; assign s_wfire = 1'b0; assign s_cpi = '0; assign s_ctp = '0;
        assign s_cct = '0;
    end

    // ================================================================ checks (sticky error)
    // R8d WBK: the macro read / write conflict compares (S, B1 / B2: ren && we && ra == wa) and the host-IMG-write vs
    // stem-read check take registered copies of the macro port values (err one cycle later; the read enables come
    // from the act supply through the pass-table lookup m_src, the write addresses from the write-back requests).
    // Mutant QBT_MUT_WBKE: the S compare without the write enable (fires on s0 / s1).
    logic [31:0] s_rwc_e;  logic [7:0] b_rwc_e;  logic img_e;
    if (WBK) begin : g_errk
        logic [31:0] q_sren, q_swe;  logic [7:0] q_sra [32], q_swa [32];  logic [7:0] q_bren, q_bwe;  logic [6:0] q_bra, q_bwa [8];
        logic q_mren, q_imgwr;
        always_ff @(posedge clk or negedge rst_g)
            if (!rst_g) begin q_sren <= '0; q_swe <= '0; q_bren <= '0; q_bwe <= '0; q_mren <= 1'b0; q_imgwr <= 1'b0; end
            else begin
                q_sren <= s_mren;  q_swe <= s_we;  q_mren <= m_ren;  q_imgwr <= img_wr;
                for (int mp = 0; mp < 2; mp++) for (int m = 0; m < 4; m++) begin : l_m3
                    q_bren[4 * mp + m] <= m_ren && m_src == 2'(mp);  q_bwe[4 * mp + m] <= b_we[mp][m];
                end
            end
        always_ff @(posedge clk) begin
            q_sra <= s_mra;  q_swa <= s_wa;  q_bra <= m_ra[6:0];
            for (int mp = 0; mp < 2; mp++) for (int m = 0; m < 4; m++) q_bwa[4 * mp + m] <= b_wa[mp][m];
        end
        always_comb begin
            for (int l = 0; l < 32; l++)
`ifdef QBT_MUT_WBKE
                s_rwc_e[l] = q_sren[l] && q_sra[l] == q_swa[l];
`else
                s_rwc_e[l] = q_sren[l] && q_swe[l] && q_sra[l] == q_swa[l];
`endif
            for (int k = 0; k < 8; k++) b_rwc_e[k] = q_bren[k] && q_bwe[k] && q_bra == q_bwa[k];
            img_e = q_imgwr && q_mren && m_src_q == 2'd2;
        end
    end else begin : g_nerrk
        assign s_rwc_e = s_rwc;  assign b_rwc_e = b_rwc;  assign img_e = img_wr && m_ren && m_src == 2'd2;
    end
    wire err_i = img_e | seq_err | prm_err | a_err | s_conf | rd_conf | f_rconf | (|s_rwc_e) | (|b_rwc_e) | u_conf | bw_conf | b2_ovf | f_ovl | w_ovl | rsh_err |
                 tchk | c_conf | c_err;
    logic err_q;                                           // R8a FPR: err inputs through one register
    if (`QB_TOP_FPR || WBK) begin : g_errq                // R8d WBK: also
        always_ff @(posedge clk or negedge rst_g) if (!rst_g) err_q <= 1'b0; else err_q <= err_i;
    end else begin : g_nerrq
        assign err_q = err_i;
    end
    always_ff @(posedge clk or negedge rst_g)
        if (!rst_g) err <= 1'b0;
        else err <= err | err_q;

    // ================================================================ bench taps
    assign dbg_ftp = fo.tp;  assign wb_fct = fo.ct;  assign wb_fk = fo.k[1:0];
    assign wb_fv = f_vld_o;  assign wb_fpi = fo.pi;  assign wb_fy = f_y;  assign dbg_fb = f_b;
    assign dbg_wv = w_vld_o;  assign dbg_wpi = wo.pi;  assign dbg_wy = w_y;  assign dbg_wb = w_b;
    assign dbg_bv = b2_vld;   assign dbg_bpi = bo.pi;  assign dbg_b2 = b2;
    assign {dbg_av, ae_ctx, ae_eot, dbg_af, dbg_aneg, dbg_astem, dbg_ag3n} = {a_vld, a_ctx, a_eot, a_first, a_neg, a_stem, a_g3n};
    assign dbg_apl = a_plane;  assign dbg_act_ct = a_ct;  assign dbg_ach = a_chunk;  assign dbg_atile = a_tile;
    assign dbg_act = a_act;  assign ae_pic0 = cpi[0];  assign ae_pic1 = cpi[1];
endmodule

// ================================================================================================ helpers
// (QB_TECH: qbt_rf2p / qbt_rfsp come from asic/tech/qb_mem_tech.sv)
module qbt_dreg #(parameter int W = 1) (input logic clk, input logic [W-1:0] d, output logic [W-1:0] q);
    always_ff @(posedge clk) q <= d;
endmodule

`ifndef QB_TECH
// behavioural rf_2p (1R + 1W, bit-write mask): ren / ra / we / wa / wd / wm are the (registered) macro inputs of this
// cycle; q = read data from the cycle after a read.  Read and write of one address in one cycle -> q = X (rf_2p_adv).
module qbt_rf2p #(parameter int W = 128, parameter int N = 256) (
    input  logic                 clk, ren, we,
    input  logic [$clog2(N)-1:0] ra, wa,
    input  logic [W-1:0]         wd, wm,
    output logic [W-1:0]         q,
    output logic                 conf
);
    logic [W-1:0] mem [N];
    assign conf = ren && we && ra == wa;
    always_ff @(posedge clk) begin
        if (ren) q <= conf ? 'x : mem[ra];
        if (we) mem[wa] <= (mem[wa] & ~wm) | (wd & wm);
    end
endmodule

// behavioural rf_sp (1RW): a write (host load) or a read per cycle
module qbt_rfsp #(parameter int W = 128, parameter int N = 128) (
    input  logic                 clk, ren, we,
    input  logic [$clog2(N)-1:0] a,
    input  logic [W-1:0]         wd,
    output logic [W-1:0]         q
);
    logic [W-1:0] mem [N];
    always_ff @(posedge clk) begin
        if (we) mem[a] <= wd;
        else if (ren) q <= mem[a];
    end
endmodule
`endif

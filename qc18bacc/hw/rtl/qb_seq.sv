// qb_seq: image-independent sequencer of qb_top (R3b, qb_top R3B = 1).  One descriptor program per network (host
// loaded once): the compiler's static issue order (compile/static_seq.py), one 80-b descriptor per tile in commit order.
// Runtime gating replaces R3a's per-image time schedule:
//   * stamp table (one entry per committed tile: time its writes are done = drain end de, pecmp: capture; valid bit
//     cleared at go) = the RAW / position scoreboard: a consumer waits for stamp[dep] + lat of the producer tile its
//     hazard binds to (rasdep: array reads, rdsdep: drain-time reads; both static pointers of the descriptor);
//   * in-order commit engine (end pointer ke): array tile k ends at its ce (d_vld & d_eot of the act supply = last item
//     + 1): cap = max(ce, t_sh), ds = max(cap, lane, rw), de = ds + drain (4 fused / 32 wide; pecmp: cap = ds = de =
//     ce); PPU-only tiles (hm) end when reached: ds = max(lane + bub, rw) (+ OVH first tile of the pass if rw > lane
//     + bub); one tile per cycle; capture / PPU job events fire at cap / ds (bypass when due in the same cycle);
//   * tile tokens (start pointer ks over array tiles): token of array tile k in the first cycle with: previous array
//     tile ended, now >= t_arr, now >= ra (+ OVH at a pass switch if ra > t_arr), drained tiles now + C >= t_sh
//     (just-in-time start: capture when the shadow frees); C = chunk items (static) or, block 6, executed slices =
//     popcount of the writer-side flags (final before ra);
//   * act-supply contexts: static per-context pass list, next pass started the cycle after the context's done pulse;
//     load permissions per pass from static entries (pos, rasdep, raslat, seq): binary pos = virtual rows, int8 pos =
//     (j + 1) x executed S words per channel tile (from the flags); l_ok = entry beyond the loader + stamp ready.
// All times are the model's (compile/cycles.list_schedule with the `order` hook): the RTL is cycle-exact against it.
// R4: NLT = load-permission table depth (default 1024 as R3b); the R4 synthesis build sizes NT / NLT to the program
// capacity (qb_top QB_SEQ_NT / QB_SEQ_NLT defines; the s0 / s1 programs have 616 tiles and 286 entries).
// R4: DSCM = 1 (default 0) keeps the descriptor program in two single-port macros instead of the flop array
// (qbt_rfsp 80 x NDM = sram_sp_adv 624 x 80 under QB_TECH, asic/tech/qb_mem_tech.sv), same cycle behaviour:
//   end port (ke): read at the next ke (ke_n: go -> 0, commit -> ke + 1) in the cycle ke changes -> q = dsc[ke];
//   start port (ks): the token order is static (chain ks0 -> nxa -> ...), so a 4-entry FIFO prefetches the chain one
//   read per cycle (wrapping to ks0 after the last tile, i.e. ready for the next image) and a = its head = dsc[ks];
//   a token pops it (tokens can come in consecutive cycles; the FIFO never runs dry: 1 push / cycle vs <= 1 pop,
//   asserted in simulation).  A host write of the descriptors / ks0 restarts the chain.  Writes go to both copies.
module qb_seq #(parameter int NT = 1024, parameter int OVH = 12, parameter int NLT = 1024, parameter int DSCM = 0,
                parameter int NDM = 624) (
    input  logic         clk, rst_n, go, run,
    input  logic [15:0]  now,
    input  logic         h_we,
    input  logic [3:0]   h_sel,                   // 4 / 5 pass list ctx 0 / 1, 10 LT, 11 descriptors, 15 counts
    input  logic [9:0]   h_addr,
    input  logic [95:0]  h_d,
    input  logic [95:0]  pt [32],
    // act supply
    input  logic [1:0]   done,
    output logic [1:0]   p_fire,
    output logic [4:0]   p_pi [2],
    output logic [1:0]   tgo,
    input  logic [9:0]   l_pos0, l_pos1,
    input  logic [2:0]   fl_quiet,
    output logic [1:0]   l_ok,
    output logic [15:0]  l_seq0, l_seq1,
    input  logic         d_vld, d_eot,
    input  logic [63:0]  fs_hq,
    input  logic [7:0]   fs_hqd,
    input  logic [127:0] fs_z,
    // events
    output logic         c_fire, c_cmp,
    output logic [4:0]   c_pi,
    output logic [6:0]   c_tp,
    output logic [3:0]   c_ct,
    output logic         f_fire,
    output logic [15:0]  f_job,                   // {ct[3:0], tp[6:0], pi[4:0]} (R3a fq layout)
    output logic         w_fire,
    output logic [15:0]  w_job,
    output logic         err
);
    // ---------------------------------------------------------------- program memories
    logic [79:0] dsc [NT];
    logic [41:0] lt [NLT];
    logic [4:0]  pq [2][32];
    logic [5:0]  n_pq [2];
    logic [9:0]  nt, ks0;
    always_ff @(posedge clk)
        if (h_we) unique case (h_sel)
            4'd4:  pq[0][h_addr[4:0]] <= h_d[4:0];
            4'd5:  pq[1][h_addr[4:0]] <= h_d[4:0];
            4'd10: lt[h_addr] <= h_d[41:0];
            4'd11: if (DSCM == 0) dsc[h_addr] <= h_d[79:0];
            4'd15: unique case (h_addr[3:0])
                       4'd0: n_pq[0] <= h_d[5:0];
                       4'd1: n_pq[1] <= h_d[5:0];
                       4'd6: ks0 <= h_d[9:0];
                       4'd7: nt <= h_d[9:0];
                       default: ;
                   endcase
            default: ;
        endcase
    typedef struct packed {
        logic       nxv;  logic [9:0] nxa;                              // [73:63] next array tile
        logic [4:0] rdl;  logic [9:0] rdk;  logic rdv;                  // [62:47] rds dep
        logic [4:0] ral;  logic [9:0] rak;  logic rav;                  // [46:31] ras dep
        logic [1:0] i8;   logic [5:0] C;                                // [30:23]
        logic first, hm, bc2, ctx;  logic [1:0] u;  logic arr;          // [22:16] u: 0 pecmp 1 fused 2 wide
        logic [3:0] ct;   logic [6:0] tp;  logic [4:0] pi;              // [15:0]
    } dsc_t;
    function automatic dsc_t dget(input logic [79:0] w); return dsc_t'(w[73:0]); endfunction
    function automatic logic [15:0] mx(input logic [15:0] a, b); return a > b ? a : b; endfunction

    // ---------------------------------------------------------------- stamp table (scoreboard)
    logic [15:0] stamp [NT];
    logic [NT-1:0] sv;

    // ---------------------------------------------------------------- engine state
    logic [9:0]  ke, ks, kprev;
    logic        ksv, kpv, ce_p, last_v, lbc2;
    logic [15:0] ce_q, t_arr, t_sh, lane_f, lane_w;
    logic [4:0]  last_pi;
    // events
    logic        cp_v;  logic [15:0] cp_t;  logic cp_cmp;  logic [4:0] cp_pi;  logic [6:0] cp_tp;  logic [3:0] cp_ct;
    localparam int FD = 32, WD = 8;
    logic [31:0] fq [FD];  logic [5:0] fq_w, fq_r;                      // {ds, job}
    logic [31:0] wq [WD];  logic [3:0] wq_w, wq_r;

    // ---------------------------------------------------------------- descriptor read ports (R4 DSCM)
    logic [79:0] dq_e, dq_s;
    logic        s_fire;
    dsc_t        a;
    logic        p_arr, p_ppu;
    if (DSCM == 0) begin : g_dff
        assign dq_e = dsc[ke];
        assign dq_s = dsc[ks];
    end else begin : g_dmac
        localparam int DAW = $clog2(NDM);
        wire         wh = h_we && h_sel == 4'd11;                       // host descriptor write (both copies)
        wire         wk0 = h_we && h_sel == 4'd15 && h_addr[3:0] == 4'd6;   // host write of ks0
        wire  [9:0]  ke_n = go ? 10'd0 : (p_arr || p_ppu) ? ke + 10'd1 : ke;
        logic [79:0] qa, qs;
        // end port: read at the next ke when ke changes (or at go)
        qbt_rfsp #(80, NDM) u_de (.clk, .ren(go || p_arr || p_ppu), .we(wh), .a(wh ? DAW'(h_addr) : DAW'(ke_n)),
                                  .wd(h_d[79:0]), .q(qa));
        // start port: prefetch FIFO along the static token chain (ks0 -> nxa -> ... -> last, then ks0 again for the
        // next image); a = FIFO head = dsc[ks]; a token pops it.  One chain read per cycle, address from the returned
        // descriptor (q.nxa, or ks0 after the last) or from fa when the FIFO was full.
        localparam int FQD = 4;
        logic [79:0] fq [FQD];
        logic [2:0]  fc;  logic [1:0] fr, fw;
        logic        inf, pv;  logic [9:0] fa;
        wire  [9:0]  na = inf ? (qs[73] ? qs[72:63] : ks0) : fa;
        wire         issue = pv && !wh && !wk0 && (32'(fc) + 32'(inf) < FQD);
        qbt_rfsp #(80, NDM) u_ds (.clk, .ren(issue), .we(wh), .a(wh ? DAW'(h_addr) : DAW'(na)), .wd(h_d[79:0]), .q(qs));
        always_ff @(posedge clk or negedge rst_n)
            if (!rst_n) begin fc <= '0; fr <= '0; fw <= '0; inf <= 1'b0; pv <= 1'b0; fa <= '0; end
            else if (wh || wk0) begin                                    // program (re)load: restart the chain at ks0
                fc <= '0; fr <= '0; fw <= '0; inf <= 1'b0; pv <= 1'b1; fa <= wk0 ? h_d[9:0] : ks0;
            end else begin
                inf <= issue;
                if (inf) begin fq[fw] <= qs; fw <= fw + 2'd1; end
                if (!issue) fa <= na;
                if (s_fire) fr <= fr + 2'd1;
                fc <= fc + 3'(inf) - 3'(s_fire);
            end
        assign dq_e = qa;
        assign dq_s = fq[fr];
`ifndef SYNTHESIS
        always @(posedge clk) if (rst_n && s_fire && fc == '0) $error("qb_seq DSCM: token with an empty descriptor FIFO (now %0d ks %0d)", now, ks);
`endif
    end

    // ---------------------------------------------------------------- end phase (comb)
    dsc_t        e;
    logic        ce_ev;
    logic [15:0] ce, rw, cap, ds, de, lane_u, ln;
    logic [15:0] t_arr_n, t_sh_n, lane_f_n, lane_w_n;
    logic        last_v_n, lbc2_n;
    logic [4:0]  last_pi_n;
    logic        e_err;
    assign ce_ev = d_vld && d_eot;
    always_comb begin
        e = dget(dq_e);
        p_arr = run && ke < nt && e.arr && (ce_p || ce_ev);
        p_ppu = run && ke < nt && !e.arr;
        ce = ce_p ? ce_q : now;
        rw = e.rdv ? stamp[e.rdk] + 16'(e.rdl) : 16'd0;
`ifdef QBT_MUT_RDS
        rw = 16'd0;                                                      // mutant: drain-read RAW (rds) scoreboard ignored
`endif
        lane_u = e.u == 2'd2 ? lane_w : lane_f;
        ln = lane_u + 16'(lbc2 && e.hm && e.u == 2'd1);
        cap = '0; ds = '0; de = '0;
        t_arr_n = t_arr; t_sh_n = t_sh; lane_f_n = lane_f; lane_w_n = lane_w; last_v_n = last_v; last_pi_n = last_pi;
        lbc2_n = lbc2;
        e_err = (p_arr || p_ppu) && e.rdv && !sv[e.rdk];
        if (p_arr) begin
            if (e.u == 2'd0) begin cap = ce; ds = ce; de = ce; end
            else begin
                cap = mx(ce, t_sh);
                ds  = mx(mx(cap, lane_u), rw);
                de  = ds + (e.u == 2'd2 ? 16'd32 : 16'd4);
                t_sh_n = de;
                if (e.u == 2'd2) lane_w_n = de; else begin lane_f_n = de; lbc2_n = e.bc2; end
            end
            t_arr_n = cap; last_v_n = 1'b1; last_pi_n = e.pi;
            if (cap < now || ds < now) e_err = 1'b1;                     // event needed before it was known
        end else if (p_ppu) begin
            ds = mx(ln, rw) + ((e.first && rw > ln) ? 16'(OVH) : 16'd0);
            de = ds + (e.u == 2'd2 ? 16'd32 : 16'd4);
            if (e.u == 2'd2) lane_w_n = de; else begin lane_f_n = de; lbc2_n = 1'b0; end
            if (ds < now) e_err = 1'b1;
        end
    end

    // ---------------------------------------------------------------- start phase (comb): tile token of ks
    logic        prev_end, dep_ok;
    logic [15:0] ra, ra2;
    logic [7:0]  Cn;
    always_comb begin
        a = dget(dq_s);
        prev_end = !kpv || ke > kprev || (p_arr && ke == kprev);
        dep_ok = !a.rav || sv[a.rak];
        ra = a.rav ? stamp[a.rak] + 16'(a.ral) : 16'd0;
`ifdef QBT_MUT_SB
        ra = 16'd0;                                                      // mutant: scoreboard bypassed at the token
`endif
        ra2 = ra + (((!last_v_n || last_pi_n != a.pi) && ra > t_arr_n) ? 16'(OVH) : 16'd0);
        unique case (a.i8)
            2'd1: Cn = 8'($countones(fs_hq));
            2'd2: Cn = 8'($countones(fs_hqd));
            2'd3: Cn = 8'($countones(fs_z));
            default: Cn = 8'(a.C);
        endcase
        s_fire = run && ksv && prev_end && dep_ok && now >= t_arr_n && now >= ra2 &&
                 (a.u == 2'd0 || 17'(now) + 17'(Cn) >= 17'(t_sh_n));
        tgo = s_fire ? (a.ctx ? 2'b10 : 2'b01) : 2'b00;
    end

    // ---------------------------------------------------------------- capture event (at most one pending)
    always_comb begin
        c_fire = 1'b0; c_cmp = 1'b0; c_pi = '0; c_tp = '0; c_ct = '0;
        if (cp_v && cp_t == now) begin c_fire = 1'b1; c_cmp = cp_cmp; c_pi = cp_pi; c_tp = cp_tp; c_ct = cp_ct; end
        else if (p_arr && cap == now) begin c_fire = 1'b1; c_cmp = e.u == 2'd0; c_pi = e.pi; c_tp = e.tp; c_ct = e.ct; end
    end
    // ---------------------------------------------------------------- PPU job queues (in commit order, ds monotonic)
    wire        j_push = (p_arr && e.u != 2'd0) || p_ppu;
    wire        j_wide = e.u == 2'd2;
    wire [15:0] j_job = {e.ct, e.tp, e.pi};
    wire        fq_e = fq_w == fq_r, wq_e = wq_w == wq_r;
    wire [31:0] fh = fq[fq_r[4:0]], wh = wq[wq_r[2:0]];
    wire        f_head = !fq_e && fh[31:16] == now, w_head = !wq_e && wh[31:16] == now;
    wire        f_byp = j_push && !j_wide && fq_e && ds == now, w_byp = j_push && j_wide && wq_e && ds == now;
    assign f_fire = f_head || f_byp;
    assign f_job  = f_head ? fh[15:0] : j_job;
    assign w_fire = w_head || w_byp;
    assign w_job  = w_head ? wh[15:0] : j_job;

    // ---------------------------------------------------------------- pass starts
    logic [5:0] pp [2];
    logic [1:0] done_q;
    for (genvar c = 0; c < 2; c++) begin : g_ps
        assign p_fire[c] = run && pp[c] < n_pq[c] && (pp[c] == '0 ? now == 16'd0 : done_q[c]);
        assign p_pi[c] = pq[c][pp[c][4:0]];
    end

    // ---------------------------------------------------------------- load permissions
    logic [1:0] cval;  logic [4:0] cpi [2];  logic [9:0] lptr [2], lend [2], lbse [2];
    logic [10:0] nw_hq, nw_hqd, nw_z;
    always_comb begin : b_zq
        logic [31:0] zq;
        for (int i = 0; i < 32; i++) zq[i] = |fs_z[4 * i +: 4];
        nw_hq = 11'($countones(fs_hq)); nw_hqd = 11'(2 * $countones(fs_hqd)); nw_z = 11'($countones(zq));
    end
    logic [15:0] lseq [2];
    for (genvar c = 0; c < 2; c++) begin : g_lp
        wire [95:0] pw_ = pt[cpi[c]];
        wire        i8 = pw_[20];
        wire [3:0]  cf = pw_[3:0];
        wire [10:0] nw = cf == 4'd8 ? nw_hq : cf == 4'd9 ? nw_hqd : nw_z;
        wire [9:0]  pos = c ? l_pos1 : l_pos0;
        function automatic logic [11:0] epos(input logic [9:0] j, input logic [41:0] w, input logic [9:0] lb,
                                             input logic i8_, input logic [10:0] nw_);
            return i8_ ? 12'((j - lb + 10'd1) * nw_) : {2'b0, w[9:0]};
        endfunction
        function automatic logic erdy(input logic [41:0] w);
            return !w[10] || (sv[w[20:11]] && now >= stamp[w[20:11]] + 16'(w[25:21]));
        endfunction
        wire [41:0] e0 = lt[lptr[c]];
        wire        adv = lptr[c] < lend[c] && epos(lptr[c], e0, lbse[c], i8, nw) <= {2'b0, pos} && (!i8 || erdy(e0));
        wire [9:0]  cur = adv ? lptr[c] + 10'd1 : lptr[c];
        wire [41:0] e1 = lt[cur];
`ifdef QBT_MUT_LOK
        wire        rdy1 = 1'b1;                                         // mutant: load permission without the scoreboard
`else
        wire        rdy1 = erdy(e1);
`endif
        assign l_ok[c] = cval[c] && !p_fire[c] && cur < lend[c] && epos(cur, e1, lbse[c], i8, nw) > {2'b0, pos} && rdy1 &&
                         (!i8 || fl_quiet[cf == 4'd8 ? 0 : cf == 4'd9 ? 1 : 2]);
        assign lseq[c] = e1[41:26];
        always_ff @(posedge clk or negedge rst_n)
            if (!rst_n) begin cval[c] <= 1'b0; cpi[c] <= '0; lptr[c] <= '0; lend[c] <= '0; lbse[c] <= '0; end
            else if (go) cval[c] <= 1'b0;
            else if (p_fire[c]) begin : b_q2
                logic [95:0] q;
                q = pt[p_pi[c]];
                cval[c] <= 1'b1; cpi[c] <= p_pi[c]; lptr[c] <= q[78:69]; lbse[c] <= q[78:69]; lend[c] <= q[78:69] + q[88:79];
            end else lptr[c] <= cur;
    end
    assign l_seq0 = lseq[0];
    assign l_seq1 = lseq[1];

    // ---------------------------------------------------------------- state update
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            ke <= '0; ks <= '0; kprev <= '0; ksv <= 1'b0; kpv <= 1'b0; ce_p <= 1'b0; ce_q <= '0; last_v <= 1'b0;
            last_pi <= '0; lbc2 <= 1'b0; t_arr <= '0; t_sh <= '0; lane_f <= '0; lane_w <= '0; sv <= '0; cp_v <= 1'b0;
            fq_w <= '0; fq_r <= '0; wq_w <= '0; wq_r <= '0; pp[0] <= '0; pp[1] <= '0; done_q <= '0; err <= 1'b0;
        end else if (go) begin
            ke <= '0; ks <= ks0; kprev <= '0; ksv <= 1'b1; kpv <= 1'b0; ce_p <= 1'b0; last_v <= 1'b0; lbc2 <= 1'b0;
            t_arr <= '0; t_sh <= '0; lane_f <= '0; lane_w <= '0; sv <= '0; cp_v <= 1'b0;
            fq_w <= '0; fq_r <= '0; wq_w <= '0; wq_r <= '0; pp[0] <= '0; pp[1] <= '0; done_q <= '0; err <= 1'b0;
        end else begin
            done_q <= done;
            for (int c = 0; c < 2; c++) if (p_fire[c]) pp[c] <= pp[c] + 6'd1;
            // end phase
            t_arr <= t_arr_n; t_sh <= t_sh_n; lane_f <= lane_f_n; lane_w <= lane_w_n; last_v <= last_v_n;
            last_pi <= last_pi_n; lbc2 <= lbc2_n;
            if (p_arr || p_ppu) begin
                ke <= ke + 10'd1;
                stamp[ke] <= de;
                sv[ke] <= 1'b1;
            end
            if (p_arr) ce_p <= 1'b0;
            if (ce_ev && !(p_arr && !ce_p)) begin
                if (ce_p) err <= 1'b1;                                   // two tile ends pending
                ce_p <= 1'b1; ce_q <= now;
            end
            // capture event
            if (cp_v && cp_t == now) cp_v <= 1'b0;
            if (p_arr && cap != now) begin
                if (cp_v && cp_t != now) err <= 1'b1;
                cp_v <= 1'b1; cp_t <= cap; cp_cmp <= e.u == 2'd0; cp_pi <= e.pi; cp_tp <= e.tp; cp_ct <= e.ct;
            end
            if (cp_v && cp_t < now) err <= 1'b1;
            // job queues
            if (f_head) fq_r <= fq_r + 6'd1;
            if (w_head) wq_r <= wq_r + 4'd1;
            if (j_push && !j_wide && !f_byp) begin fq[fq_w[4:0]] <= {ds, j_job}; fq_w <= fq_w + 6'd1; end
            if (j_push && j_wide && !w_byp) begin wq[wq_w[2:0]] <= {ds, j_job}; wq_w <= wq_w + 4'd1; end
            if ((f_head && f_byp) || (w_head && w_byp) || (!fq_e && fh[31:16] < now) || (!wq_e && wh[31:16] < now) ||
                fq_w - fq_r > 6'(FD - 1) || wq_w - wq_r > 4'(WD - 1)) err <= 1'b1;
            if (e_err) err <= 1'b1;
            // start phase
            if (s_fire) begin ks <= a.nxa; ksv <= a.nxv; kprev <= ks; kpv <= 1'b1; end
        end
endmodule

// qb_prm: params path (R3b).  Bank of NM = 9 behavioural rf_sp 240 x 144 (mux 2) macros read in parallel: one row =
// 1296 b; a (pass, ct) set occupies 4 rows (fused pf 64 x 81 b = 5184 b, wide pw 64 x 79 b = 5056 b) or 1 row (T2 64 x
// 17 b = 1088 b); the per-pass common bits (pf 5, pw 3) come from the pass table.  Three consumers with staging
// registers (= the macro output registers): fused (2 sets, double-buffered), wide (1), T2 (1).  Static fetch lists
// (host loaded) give each consumer's sets in use order {nuse, base row, tag}; a consumer's next set is fetched as soon
// as a staging register is free (its previous set's last use 2 cycles ahead, seen at stage D of the step delay line),
// one row per cycle, priority T2 > fused > wide.  Request in x -> address register -> macro -> staging register valid
// in x + 3.  Uses (stage D + 2) check the staging register is valid and holds the job's (pass, ct) (err otherwise).
// HSEL (R3c hook, default 0): 1 = the bank address follows the host only on a bank write (h_sel 1), see qb_top.
// R4b: NFF / NFW / NFT = fetch-list depths of the fused / wide / T2 consumers (default 256 = R3b); the R4b chip sizes
// them to the program capacity (s0 / s1: 156 / 24 / 106 sets; a host write beyond the depth is an error in simulation).
// R6a: HPW > 0 (qb_top narrow host port): a bank write (h_sel 1) carries one macro word, h_d[MW-1:0] = data,
// h_d[HPW +: 4] = macro index m, through a registered chain of NM / 3 stages along the bank (stage s = macros 3s ..
// 3s + 2; the write lands s + 1 cycles after this port).  Fetch lists / counts unchanged.
// R8a: QB_PRM_BAR (default off) reads each consumer's fetch list at its own rf and adds the row per consumer, the
// arbiter grant only selects the result (rfree -> want -> gsel -> 256-entry list read -> + row -> b_a cut to
// rfree -> want -> gsel -> 3:1 mux -> b_a); same values, same cycles.
// R8a round 2: QB_PRM_NUR keeps the nuse of the set in use (fetch-list entry ruse) in a register (retire reads
// entry ruse + 1, list writes bypassed): ruse -> list read -> last-use compare -> uu / vf cut to registers.
module qb_prm #(parameter int NM = 9, parameter int MW = 144, parameter int DEP = 240, parameter bit HSEL = 0,
                parameter int NFF = 256, parameter int NFW = 256, parameter int NFT = 256, parameter int HPW = 0,
                parameter bit COL = 0) (
    input  logic         clk, rst_n, go,
    input  logic         h_we,
    input  logic [3:0]   h_sel,                   // 1 bank row, 12 / 13 / 14 fetch list f / w / t, 15 counts (8..10)
    input  logic [9:0]   h_addr,
    input  logic [NM*MW-1:0] h_d,
    // uses: early (stage D, last use of a set 2 cycles ahead) and actual (stage D + 2), with the job's tag {ct, pi}
    input  logic [2:0]   u_early,                 // {t, w, f}
    input  logic [2:0]   u_use,
    input  logic [8:0]   tag_f, tag_w, tag_t,
    output logic [5183:0] pf,
    output logic [5055:0] pw,
    output logic [1087:0] t2,
    output logic         err
);
    localparam int RW = NM * MW;                       // 1296
    localparam int NR [3] = '{4, 4, 1};                // rows per set: f, w, t
`ifdef QBT_MUT_PRM1
    localparam int NB [3] = '{1, 1, 1};                // mutant: fused consumer single-buffered
`else
    localparam int NB [3] = '{2, 1, 1};                // staging registers
`endif
    logic [24:0] flf [NFF], flw [NFW], flt [NFT];   // {nuse[7:0], base[7:0], tag[8:0]}
    logic [7:0]  nfl [3];
    always_ff @(posedge clk)
        if (h_we) begin
            if (h_sel == 4'd12) flf[h_addr[7:0]] <= h_d[24:0];
            if (h_sel == 4'd13) flw[h_addr[7:0]] <= h_d[24:0];
            if (h_sel == 4'd14) flt[h_addr[7:0]] <= h_d[24:0];
            if (h_sel == 4'd15 && h_addr[3:0] >= 4'd8 && h_addr[3:0] <= 4'd10) nfl[h_addr[3:0] - 4'd8] <= h_d[7:0];
        end
`ifndef SYNTHESIS
    always @(posedge clk) if (h_we && ((h_sel == 4'd12 && 32'(h_addr) >= NFF) || (h_sel == 4'd13 && 32'(h_addr) >= NFW) ||
                                       (h_sel == 4'd14 && 32'(h_addr) >= NFT)))
        $error("qb_prm: fetch-list write %0d beyond the list depth (h_sel %0d)", h_addr, h_sel);
`endif
    // fetch-list entry of consumer c from its three list reads f / w / t (pure: the lists are read at the call site; a
    // function reading the module's lists was mis-synthesised when called from comb code)
    function automatic logic [24:0] fsel(input int c, input logic [24:0] f, w, t);
        return c == 0 ? f : c == 1 ? w : t;
    endfunction
    // ---- bank
    logic        b_ren;  logic [7:0] b_a;  logic [RW-1:0] b_q;
    if (HPW == 0) begin : g_bw
        for (genvar m = 0; m < NM; m++) begin : g_pm
            qbt_rfsp #(MW, DEP) u_m (.clk, .ren(b_ren), .we(h_we && h_sel == 4'd1), .a((HSEL ? (h_we && h_sel == 4'd1) : h_we) ? h_addr[7:0] : b_a),
                                     .wd(h_d[MW*m +: MW]), .q(b_q[MW*m +: MW]));
        end
    end else begin : g_bn
        localparam int NPS = (NM + 2) / 3;
        initial if (HPW < MW || !HSEL) $fatal(1, "qb_prm: HPW >= MW and HSEL = 1 required");
        logic          pc_v [NPS];
        logic [3:0]    pc_l [NPS];
        logic [7:0]    pc_a [NPS];
        logic [MW-1:0] pc_d [NPS];
        always_ff @(posedge clk or negedge rst_n)
            if (!rst_n) for (int s = 0; s < NPS; s++) pc_v[s] <= 1'b0;
            else begin
                pc_v[0] <= h_we && h_sel == 4'd1;
                for (int s = 1; s < NPS; s++) pc_v[s] <= pc_v[s - 1];
            end
        always_ff @(posedge clk) begin
            if (h_we && h_sel == 4'd1) begin pc_l[0] <= h_d[HPW +: 4]; pc_a[0] <= h_addr[7:0]; pc_d[0] <= h_d[MW-1:0]; end
            for (int s = 1; s < NPS; s++)
                if (pc_v[s - 1]) begin pc_l[s] <= pc_l[s - 1]; pc_a[s] <= pc_a[s - 1]; pc_d[s] <= pc_d[s - 1]; end
        end
        for (genvar m = 0; m < NM; m++) begin : g_pm
            wire hwm = pc_v[m / 3] && pc_l[m / 3] == 4'(m);
            qbt_rfsp #(MW, DEP) u_m (.clk, .ren(b_ren), .we(hwm), .a(hwm ? pc_a[m / 3] : b_a), .wd(pc_d[m / 3]), .q(b_q[MW*m +: MW]));
        end
    end
    // ---- R9c COL = 1 (define QB_PRM_COL, compile/prm_col.py): column-local bank layout.  stg_f / stg_w hold column c's
    // 648-b slot at [648 c +: 648]; row r of a set lands macro c (under column c) at slot bits 144 r +: 144 and the
    // 18-b share c of the 9th macro at slot bits 576 + 18 r +: 18.  pf = stg_f (slot order = record order), pw / t2
    // take column c's 632 / 136 b from the slot / macro c.  Same flops and enables as COL = 0, only the D wiring moves.
    localparam int CS = RW * 4 / 8, XW = MW / 8;       // 648, 18
    initial if (COL && (NM != 9 || CS != 4 * MW + 4 * XW)) $fatal(1, "qb_prm: COL needs 9 x 144-b macros");
`ifdef QBP_MUT_COL
    localparam int MUTC = 1;                           // mutant: 9th-macro share of row r lands in row r ^ 1's place
`else
    localparam int MUTC = 0;
`endif
    // ---- per consumer state
    logic [7:0] rf [3], rfree [3], ruse [3], uf [3], uu [3];
    logic [2:0] rowc [3];
    logic [RW*4-1:0] stg_f [2];
    logic [RW*4-1:0] stg_w;
    logic [RW-1:0]   stg_t;
    logic [1:0] vf;  logic vw, vt;
    logic [8:0] tgf [2];  logic [8:0] tgw, tgt;
    // ---- arbiter (comb): T2 > fused > wide
    logic [2:0] want;  logic [1:0] gsel;  logic gnt;
    always_comb begin
        for (int c = 0; c < 3; c++) want[c] = rf[c] < nfl[c] && rf[c] < rfree[c] + 8'(NB[c]);
        gnt = |want;
        gsel = want[2] ? 2'd2 : want[0] ? 2'd0 : 2'd1;
    end
`ifdef QB_PRM_BAR
    // R8a: each consumer's fetch-list entry is read at its own rf (address = a register, not rf[gsel]) and base + row
    // is added per consumer beside the arbiter; the grant only selects the finished address / tag (same values)
    logic [24:0] fw3 [3];  logic [7:0] ba3 [3];
    always_comb
        for (int c = 0; c < 3; c++) begin : l_c
            fw3[c] = fsel(c, flf[rf[c]], flw[rf[c]], flt[rf[c]]);
`ifdef QBP_MUT_BAR
            ba3[c] = fw3[c][16:9] + 8'(rowc[0]);                       // mutant: row offset of the fused consumer for all
`else
            ba3[c] = fw3[c][16:9] + 8'(rowc[c]);
`endif
        end
`endif
    // request pipeline: x arbiter -> (b_a, tags) registers -> macro q in x + 2 -> staging write at end of x + 2
    logic       p1_v, p2_v;  logic [1:0] p1_c, p2_c;  logic [2:0] p1_r, p2_r;  logic p1_b, p2_b, p1_l, p2_l;
    logic [8:0] p1_t, p2_t;
`ifdef QB_PRM_NUR
    logic [7:0] nuR [3], ru1 [3];                       // declared ahead of its use in the block below
`endif
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            p1_v <= 1'b0; p2_v <= 1'b0; b_ren <= 1'b0; err <= 1'b0; vf <= '0; vw <= 1'b0; vt <= 1'b0;
            for (int c = 0; c < 3; c++) begin : l_c2 rf[c] <= '0; rfree[c] <= '0; ruse[c] <= '0; uf[c] <= '0; uu[c] <= '0; rowc[c] <= '0; end
        end else if (go) begin
            p1_v <= 1'b0; p2_v <= 1'b0; b_ren <= 1'b0; err <= 1'b0; vf <= '0; vw <= 1'b0; vt <= 1'b0;
            for (int c = 0; c < 3; c++) begin : l_c3 rf[c] <= '0; rfree[c] <= '0; ruse[c] <= '0; uf[c] <= '0; uu[c] <= '0; rowc[c] <= '0; end
        end else begin : b_w
            logic [24:0] w;
            // request
            b_ren <= gnt;
            p1_v <= gnt;
            if (gnt) begin
`ifdef QB_PRM_BAR
                b_a  <= ba3[gsel];
                p1_c <= gsel; p1_r <= rowc[gsel]; p1_b <= rf[gsel][0]; p1_t <= fw3[gsel][8:0];
`else
                w = fsel(int'(gsel), flf[rf[gsel]], flw[rf[gsel]], flt[rf[gsel]]);
                b_a  <= w[16:9] + 8'(rowc[gsel]);
                p1_c <= gsel; p1_r <= rowc[gsel]; p1_b <= rf[gsel][0]; p1_t <= w[8:0];
`endif
                p1_l <= rowc[gsel] == 3'(NR[gsel] - 1);
                if (rowc[gsel] == 3'(NR[gsel] - 1)) begin rowc[gsel] <= '0; rf[gsel] <= rf[gsel] + 8'd1; end
                else rowc[gsel] <= rowc[gsel] + 3'd1;
            end
            p2_v <= p1_v; p2_c <= p1_c; p2_r <= p1_r; p2_b <= p1_b; p2_l <= p1_l; p2_t <= p1_t;
            // landing (macro q valid this cycle for the request of x = now - 2)
            if (p2_v) unique case (p2_c)
                2'd0: begin
                    if (COL) begin
                        for (int c = 0; c < 8; c++) for (int r = 0; r < 4; r++) if (p2_r[1:0] == 2'(r)) begin
                            stg_f[p2_b][CS * c + MW * r +: MW] <= b_q[MW * c +: MW];
                            stg_f[p2_b][CS * c + 4 * MW + XW * (r ^ MUTC) +: XW] <= b_q[MW * 8 + XW * c +: XW];
                        end
                    end else
`ifdef QBT_MUT_PRMR
                    stg_f[p2_b][RW * (p2_r ^ 3'd1) +: RW] <= b_q;           // mutant: rows of a fused set swapped
`else
                    stg_f[p2_b][RW * p2_r +: RW] <= b_q;
`endif
                    if (p2_l) begin vf[p2_b] <= 1'b1; tgf[p2_b] <= p2_t; end
                end
                2'd1: begin
                    if (COL) begin
                        for (int c = 0; c < 8; c++) for (int r = 0; r < 4; r++) if (p2_r[1:0] == 2'(r)) begin
                            stg_w[CS * c + MW * r +: MW] <= b_q[MW * c +: MW];
                            stg_w[CS * c + 4 * MW + XW * (r ^ MUTC) +: XW] <= b_q[MW * 8 + XW * c +: XW];
                        end
                    end else stg_w[RW * p2_r +: RW] <= b_q;
                    if (p2_l) begin vw <= 1'b1; tgw <= p2_t; end
                end
                default: begin stg_t <= b_q; vt <= 1'b1; tgt <= p2_t; end
            endcase
            // early uses: free a staging register 2 cycles ahead of the set's last use
            for (int c = 0; c < 3; c++)
                if (u_early[c]) begin
                    w = fsel(c, flf[rfree[c]], flw[rfree[c]], flt[rfree[c]]);
                    if (uf[c] + 8'd1 == w[24:17]) begin uf[c] <= '0; rfree[c] <= rfree[c] + 8'd1; end
                    else uf[c] <= uf[c] + 8'd1;
                end
            // actual uses: check, retire the set after its last use
            for (int c = 0; c < 3; c++)
                if (u_use[c]) begin : b_ok
                    logic ok;
`ifdef QB_PRM_NUR
                    w = {nuR[c], 17'd0};                                 // nuse of the set in use (register)
`else
                    w = fsel(c, flf[ruse[c]], flw[ruse[c]], flt[ruse[c]]);
`endif
                    ok = c == 0 ? (vf[ruse[0][0]] && tgf[ruse[0][0]] == tag_f) : c == 1 ? (vw && tgw == tag_w) : (vt && tgt == tag_t);
                    if (!ok) err <= 1'b1;
                    if (uu[c] + 8'd1 == w[24:17]) begin
                        uu[c] <= '0; ruse[c] <= ruse[c] + 8'd1;
                        if (c == 0) vf[ruse[0][0]] <= 1'b0; else if (c == 1) vw <= 1'b0; else vt <= 1'b0;
                    end else uu[c] <= uu[c] + 8'd1;
                end
            // a landing must not hit a register still in use (would need its set's last use behind it)
            if (p2_v && p2_c == 2'd0 && vf[p2_b] && p2_r == 3'd0) err <= 1'b1;
            if (p2_v && p2_c == 2'd1 && vw && p2_r == 3'd0) err <= 1'b1;
            if (p2_v && p2_c == 2'd2 && vt) err <= 1'b1;
        end
`ifdef QB_PRM_NUR
    // R8a round 2: nuR[c] = nuse field of fetch-list entry ruse[c] as a register (ru1 = ruse + 1 read at a retire,
    // list writes of this cycle bypassed): the last-use compare no longer waits for the 256-entry list read
    function automatic logic [7:0] nul(input int c, input logic [7:0] i, input logic [7:0] v);   // next-cycle fl[i].nuse
        return (h_we && h_sel == 4'(12 + c) && h_addr[7:0] == i) ? h_d[24:17] : v;
    endfunction
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) for (int c = 0; c < 3; c++) begin : l_c4 nuR[c] <= '0; ru1[c] <= 8'd1; end
        else for (int c = 0; c < 3; c++) begin : b_w0_w1
            logic [24:0] w0, w1;
            w0 = fsel(c, flf[0], flw[0], flt[0]);
`ifdef QBP_MUT_NUR
            w1 = fsel(c, flf[ruse[c]], flw[ruse[c]], flt[ruse[c]]);   // mutant: retire re-reads the current set
`else
            w1 = fsel(c, flf[ru1[c]], flw[ru1[c]], flt[ru1[c]]);
`endif
            if (go) begin nuR[c] <= nul(c, 8'd0, w0[24:17]); ru1[c] <= 8'd1; end
            else if (u_use[c] && uu[c] + 8'd1 == nuR[c]) begin nuR[c] <= nul(c, ru1[c], w1[24:17]); ru1[c] <= ru1[c] + 8'd1; end
            else nuR[c] <= nul(c, ruse[c], nuR[c]);
        end
`ifndef SYNTHESIS
`ifndef QBP_NOCHK
    always @(posedge clk) for (int c = 0; c < 3; c++) begin : b_wc
        logic [24:0] wc;
        wc = fsel(c, flf[ruse[c]], flw[ruse[c]], flt[ruse[c]]);
        if (rst_n && u_use[c] && nuR[c] != wc[24:17]) $error("qb_prm: registered nuse differs (consumer %0d)", c);
    end
`endif
`endif
`endif
    // FPGA Fmax: the fused staging select ruse[0][0] as a register tree (qb_rtree, one stage = ruse's own register,
    // loaded with its next-state value, async reset as ruse): copy j selects only pf[PFS j +: PFS] (constant slices)
    localparam int NPC = 24, PFS = RW * 4 / NPC;       // 24 x 216 b (a third of a column slot of COL)
    initial if (PFS * NPC != RW * 4) $fatal(1, "qb_prm: NPC must divide the fused set width");
    logic       ret0;                                  // consumer 0 retires its set this cycle (ruse[0] + 1)
    logic [NPC-1:0] rsl;
    always_comb begin : b_ret0
        logic [24:0] w;
`ifdef QB_PRM_NUR
        w = {nuR[0], 17'd0};
`else
        w = fsel(0, flf[ruse[0]], flw[ruse[0]], flt[ruse[0]]);
`endif
        ret0 = u_use[0] && uu[0] + 8'd1 == w[24:17];
    end
    qb_rtree #(.W(1), .N(NPC), .S(1), .RST(1)) u_rus (.clk, .rst_n, .d(!go && (ruse[0][0] ^ ret0)), .q(rsl));
`ifndef SYNTHESIS
    always_ff @(posedge clk) if (rst_n && rsl != {NPC{ruse[0][0]}}) $error("qb_prm: ruse copies differ");
`endif
    for (genvar j = 0; j < NPC; j++) begin : g_pf
        assign pf[PFS * j +: PFS] = rsl[j] ? stg_f[1][PFS * j +: PFS] : stg_f[0][PFS * j +: PFS];
    end
    if (COL) begin : g_col
        for (genvar c = 0; c < 8; c++) begin : g_c
            assign pw[632 * c +: 632] = stg_w[CS * c +: 632];
            assign t2[136 * c +: 136] = stg_t[MW * c +: 136];
        end
    end else begin : g_ncol
        assign pw = stg_w[5055:0];
        assign t2 = stg_t[1087:0];
    end
endmodule

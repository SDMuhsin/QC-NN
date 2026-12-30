// eng_bin: layer engine of the rate-matched layer pipeline for the binary 3 x 3 / 1 x 1 layers (b0 - b5, b7: c1, c2, sc; rd tree, level 1):
//   in stream -> win (window former + line buffer) -> lpe_chain (NPE leaf PEs, merge chain) -> NPE x lane stage -> eng_bits (binary map assembly) -> ob stream;
//   plus eng_pg (program loader: code rows, segment offsets, PE configuration, lane parameters) behind registered broadcast trees (eng_bcast).
// Lane stage of a PE: a compare-only pass (HAS_B without HAS_Y / HAS_RES: b*.c1) = eng_tl, a threshold row per group and 8 comparators, no DSP (compile/binthr.py: b = (acc >= thr) ^ inv is
// exact); a pass with an integer output (b*.sc: r, b*.c2: y) = eng_bl (group FIFO, rq_lane lanes, residual ring, group stream).
// The PEs run in lockstep, one code row per cycle and no stall: a pixel is started every `period` cycles (the largest ROWS) when the window former has the pixel in place (pix_rdy)
// and every consumer has room for it (admission: eng_bits bank, every eng_bl output FIFO and residual ring), so the results of a started pixel never wait.  Every PE has its own
// lane stage (a PE finishes a group every NCH rows, 8 channels per group: the rate of NL = 8 / NCH lanes per PE), so no result path is shared and nothing limits the rate to one group per cycle.
// Streams (valid / ready):
//   in   : 32 b slices, the window former's input stream (win_lb contract: in_vld only while in_rdy) of the previous layer
//   rs   : per PE (HAS_RES, b*.c2): the residual groups of the PE's output groups, 8 channels x RW (17) b per word, pixel raster order, the PE's groups ascending (the sum r of the sc pass,
//          or the previous block's c2 sum y: RMODE selects r / relu(y) / (relu(y) + 1) >> 1 in the lane)
//   or   : per PE (HAS_Y, sc and c2): the PE's output groups of the same format (sc: r, c2: y saturated to +-32767)
//   ob   : (HAS_B, c1 and c2) 32 b binary map slices, 32 channels per word, the window input of the next binary layer
//   pg   : program image beats (eng_pg header), `run` rises with the END record
// The PE's output groups are the groups whose chunk 0 it holds (lpe: the PE with the group's first chunk finishes it): group g0 .. g0 + nout - 1, set by the program (PECFG gbase = g0).
// Layer parameters: K S W H NB (window), COUT, NPE, NL lanes per PE and DH / DG FIFO depths (eng_bl passes; the exporter derives them from the PE split), OMODE / RMODE of the lane
// (rq_lane: omode 0 sat + compare, 1 r; rmode 0 none, 1 r, 2 relu(y), 3 (relu(y) + 1) >> 1), NOB map banks, PXT = log2 of the residual ring pixels.
module eng_bin #(
    parameter int NPE     = 5,
    parameter int K       = 3,
    parameter int S       = 1,
    parameter int W       = 32,
    parameter int H       = 32,
    parameter int NB      = 2,
    parameter int COUT    = 64,
    parameter int NL      = 4,
    parameter int DH      = 2,
    parameter int DG      = 16,
    parameter int NOB     = 2,
    parameter int PXT     = 3,
    parameter bit HAS_RES = 1'b0,
    parameter bit HAS_Y   = 1'b0,
    parameter bit HAS_B   = 1'b0,
    parameter int OMODE   = 0,
    parameter int RMODE   = 0,
    parameter int KB      = 36,
    parameter int ACC_W   = 11,
    parameter int RW      = 17,
    parameter int DEPTH   = 512,
    parameter int PAW     = 6,
    parameter int AHEAD   = 4,
    parameter int NG      = COUT / 8,
    parameter int GWG     = $clog2(NG),
    parameter int GWK     = 4,
    parameter bit LP_DIST = rq_pkg::RQ_LP_DIST,
    parameter int NS      = (8 + NL - 1) / NL,
    parameter int SB      = (NS > 1) ? $clog2(NS) : 1,
    parameter int LAW     = GWK + SB,
    parameter int AW      = $clog2(DEPTH),
    parameter int PRW     = 9 * ACC_W + 8,
    parameter int XB      = (NOB > 1) ? $clog2(NOB) : 1,
    parameter int XT      = (PXT > ((NOB > 1) ? $clog2(NOB) : 1)) ? PXT : ((NOB > 1) ? $clog2(NOB) : 1)
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic                pg_vld,
    input  logic [31:0]         pg_data,
    output logic                pg_rdy,
    output logic                run,
    input  logic                in_vld,
    input  logic [31:0]         in_data,
    output logic                in_rdy,
    input  logic                rs_vld  [NPE],
    input  logic [8*RW-1:0]     rs_data [NPE],
    output logic                rs_rdy  [NPE],
    output logic                or_vld  [NPE],
    output logic [8*RW-1:0]     or_data [NPE],
    input  logic                or_rdy  [NPE],
    output logic                ob_vld,
    output logic [31:0]         ob_data,
    input  logic                ob_rdy,
    output logic                err
);
    // ---- program loader; its write strobes and buses (suffix _p) reach the consumers PGST cycles later through registered broadcast trees (eng_bcast): the code row address
    // one copy per PE (it reaches every block RAM of the PE code memory), the code row / segment buses one copy per group of PGRP PEs, the lane parameter buses one copy
    // per PE (its leaf register sits next to that PE's lane parameter RAMs), the strobes and `run` one chain.  The code memory registers its write strobe and address
    // once per block RAM (lpe_cmem), so those two trees are CMWL stages shorter and the code row meets them at the RAM.  `run` is delayed PGST cycles and registered
    // once more (run_s) before it can start a pixel, so the last write has landed before the engine reads it.  The trees with copies have stages of fanout at most
    // PGFO (PGFO_BUS for the wide code row / segment bus), so every hop spans a small part of the PE array.
    localparam int PGRP  = 3;                                          // a code row / segment bus leaf serves 3 PEs (5 code block RAMs each)
    localparam int PGST  = 4;
    localparam int CMWL  = 1;                                          // lpe_cmem write strobe / address registers
    localparam int PGFO  = 3;
    localparam int PGFO_BUS = 2;
    localparam int NGR   = (NPE + PGRP - 1) / PGRP;
    localparam bit THR   = HAS_B && !HAS_Y && !HAS_RES;                // compare-only pass: the threshold lane eng_tl replaces the requant lanes (no DSP)
    localparam int NLP_  = THR ? 1 : NL;                               // lane parameter rows per word, program loader generics
    localparam int LPWD  = 45;
    localparam int TPWD  = THR ? 8 * (ACC_W + 2) : 36;                 // eng_tl: 8 channels x {inv, thr (ACC_W + 1 b)}; eng_bl: {sel, h, t}
    localparam int PLAW  = THR ? GWK : LAW;
    logic                cw_we_p [NPE], sw_we_p [NPE], lp_we_p [NPE], tp_we_p [NPE], nw_we_p [NPE];
    logic [AW:0]         cw_addr_p, nw_addr_p, sw_addr_p;
    logic [KB*10-1:0]    cw_data_p;
    logic [6:0]          nw_data_p;
    logic [PRW-1:0]      sw_data_p;
    logic [AW:0]         cfg_rows [NPE];
    logic [AW:0]         cfg_mrow [NPE];
    logic [4:0]          cfg_c0 [NPE], cfg_nch;
    logic [5:0]          cfg_gbase [NPE], cfg_nout [NPE];
    logic [10:0]         cfg_period;
    logic                run_p;
    logic [PLAW-1:0]     lp_addr_p, tp_addr_p;
    logic [NLP_*LPWD-1:0] lp_data_p;
    logic [NLP_*TPWD-1:0] tp_data_p;
    eng_pg #(.NPE(NPE), .KB(KB), .AW(AW + 1), .NW(7), .NL(NLP_), .LAW(PLAW), .LPW(LPWD), .TPW(TPWD), .NLP(NPE), .PRW(PRW), .OFW(ACC_W), .OFP(8 * ACC_W + 8)) u_pg (
        .clk, .rst_n, .pg_vld, .pg_data, .pg_rdy, .run(run_p), .cw_we(cw_we_p), .cw_addr(cw_addr_p), .cw_data(cw_data_p), .nw_we(nw_we_p), .nw_addr(nw_addr_p), .nw_data(nw_data_p),
        .cfg_rows, .cfg_c0, .cfg_mrow, .cfg_gbase, .cfg_nout, .cfg_nch, .cfg_period, .sw_we(sw_we_p), .sw_addr(sw_addr_p), .sw_data(sw_data_p),
        .lp_we(lp_we_p), .lp_addr(lp_addr_p), .lp_data(lp_data_p), .tp_we(tp_we_p), .tp_addr(tp_addr_p), .tp_data(tp_data_p));

    localparam int BUSW = KB * 10 + PRW + PAW;
    localparam int LNW  = (THR ? 0 : PLAW + NLP_ * LPWD) + PLAW + NLP_ * TPWD;     // eng_tl has no LP RAM: its copies carry the TP fields only
    logic [NPE-1:0]      cwe_d, cwe_q [1];
    logic [3*NPE:0]      we_d, we_q [1];
    logic [BUSW-1:0]     bus_d, bus_q [NGR];
    logic [AW-1:0]       cwa_q [NPE];
    logic [LNW-1:0]      ln_d, ln_q [NPE];
    always_comb begin
        for (int p = 0; p < NPE; p++) begin
            cwe_d[p] = cw_we_p[p]; we_d[p] = sw_we_p[p]; we_d[NPE + p] = lp_we_p[p]; we_d[2 * NPE + p] = tp_we_p[p];
        end
        we_d[3 * NPE] = run_p;
        bus_d = {cw_data_p, sw_data_p, PAW'(sw_addr_p)};
    end
    if (THR) begin : g_ln_t
        assign ln_d = {tp_addr_p, tp_data_p};
    end else begin : g_ln_r
        assign ln_d = {lp_addr_p, lp_data_p, tp_addr_p, tp_data_p};
    end
    eng_bcast #(.W(NPE),         .NC(1),   .ST(PGST - CMWL)) u_bc_cwe (.clk, .d(cwe_d), .q(cwe_q));
    eng_bcast #(.W(3 * NPE + 1), .NC(1),   .ST(PGST)) u_bc_we  (.clk, .d(we_d),  .q(we_q));
    eng_bcast #(.W(BUSW),        .NC(NGR), .ST(PGST), .FO(PGFO_BUS)) u_bc_bus (.clk, .d(bus_d), .q(bus_q));
    eng_bcast #(.W(AW),          .NC(NPE), .ST(PGST - CMWL), .FO(PGFO)) u_bc_cwa (.clk, .d(cw_addr_p[AW-1:0]), .q(cwa_q));
    eng_bcast #(.W(LNW),         .NC(NPE), .ST(PGST), .FO(PGFO))     u_bc_ln  (.clk, .d(ln_d),  .q(ln_q));
    logic [PLAW-1:0]      lp_addr [NPE], tp_addr [NPE];
    logic [NLP_*LPWD-1:0] lp_data [NPE];
    logic [NLP_*TPWD-1:0] tp_data [NPE];
    for (genvar p = 0; p < NPE; p++) begin : g_ln
        if (THR) begin : g_t
            assign lp_addr[p] = '0;
            assign lp_data[p] = '0;
            assign {tp_addr[p], tp_data[p]} = ln_q[p];
        end else begin : g_r
            assign {lp_addr[p], lp_data[p], tp_addr[p], tp_data[p]} = ln_q[p];
        end
    end
    assign run = we_q[0][3 * NPE];

    // ---- window former and PE chain
    logic            pix_rdy, start;
    logic [4:0]      a_sel  [NPE];
    logic [2:0]      a_plane [NPE];
    for (genvar p = 0; p < NPE; p++) begin : g_pl
        assign a_plane[p] = 3'd0;
    end
    logic [KB*8-1:0] a_in   [NPE];
    logic            ld_we [NPE], pl_we [NPE];
    logic [AW-1:0]   ld_addr [NPE];
    logic [PAW-1:0]  pl_addr [NPE];
    logic [KB*10-1:0] ld_code [NPE];
    logic [PRW-1:0]  pl_data [NPE];
    logic            o_vld [NPE];
    logic [PAW-1:0]  o_seg [NPE];
    logic [7:0]      o_bit [NPE];
    logic [8*ACC_W-1:0] o_sum [NPE];
    for (genvar p = 0; p < NPE; p++) begin : g_ld
        assign {ld_code[p], pl_data[p], pl_addr[p]} = bus_q[p / PGRP];
        assign ld_we[p] = cwe_q[0][p]; assign ld_addr[p] = cwa_q[p];
        assign pl_we[p] = we_q[0][p];
    end
    win #(.K(K), .S(S), .W(W), .H(H), .NB(NB), .INB(1), .NPE(NPE), .AHEAD(AHEAD)) u_win (
        .clk, .rst_n, .in_vld, .in_data, .in_rdy, .start, .pix_rdy, .mk_we(), .mk_addr(), .mk_data(), .a_sel, .a_plane, .a_in);
    lpe_chain #(.NPE(NPE), .KB(KB), .ACC_W(ACC_W), .DEPTH(DEPTH), .PDEPTH(1 << PAW), .AHEAD(AHEAD)) u_chain (
        .clk, .rst_n, .ld_we, .ld_addr, .ld_code, .pl_we, .pl_addr, .pl_data, .cfg_rows, .cfg_nch, .cfg_c0, .start,
        .a_sel, .a_in, .o_vld, .o_seg, .o_bit, .o_sum);

    // ---- pixel admission: the PEs are free again `period` cycles after a start; consumers have room.  `start` is one LUT of registers (it has a
    // fanout of hundreds): wz = the period counter is at zero, all_ok = every consumer had room in the cycle before.  The stale all_ok is exact
    // for the room a start takes (credits, ring entries, bank: only `start` takes them, and pix_rdy is low in the cycle after a start, so the next
    // possible start sees them taken); room given back is seen one cycle later.  Each PE's lane stage takes its own copy of `start` (start_p: one
    // LUT of DONT_TOUCH per-PE copies of run_s, wz and all_ok, loaded with the same next values), so no start net spans the PE array.
    logic [10:0] wc;
    logic        ok_s [NPE], bank_ok, all_ok, wz, all_ok_n, wz_n;
    logic        start_p [NPE];
    logic run_s;                                     // run, registered next to the start logic (static after the load)
    always_comb begin
        all_ok_n = rst_n && bank_ok;
        for (int p = 0; p < NPE; p++) if (!ok_s[p]) all_ok_n = 1'b0;
        wz_n = !rst_n || (start ? cfg_period == 11'd1 : wc <= 11'd1);
    end
    assign start = run_s && pix_rdy && wz && all_ok;
    always_ff @(posedge clk) begin
        run_s  <= run;
        all_ok <= all_ok_n;
        wz     <= wz_n;
        if (!rst_n) wc <= '0;
        else if (start) wc <= cfg_period - 11'd1;
        else if (wc != '0) wc <= wc - 11'd1;
    end
    for (genvar p = 0; p < NPE; p++) begin : g_st
        if (THR) begin : g_t                         // the threshold lane eng_tl takes no start
            assign start_p[p] = 1'b0;
        end else begin : g_r
            (* dont_touch = "true" *) logic rs_p, wz_p, ok_p;
            always_ff @(posedge clk) begin
                rs_p <= run;
                wz_p <= wz_n;
                ok_p <= all_ok_n;
            end
            assign start_p[p] = rs_p && pix_rdy && wz_p && ok_p;
        end
    end

    // ---- lane stage of every PE, map assembly
    logic                by_v [NPE];
    logic [GWG-1:0]      by_g [NPE];
    logic [XT-1:0]       by_x [NPE];
    logic [XB-1:0]       by_x_n [NPE];
    for (genvar p = 0; p < NPE; p++) begin : g_bx
        assign by_x_n[p] = by_x[p][XB-1:0];
    end
    logic [7:0]          by_d [NPE];
    logic                perr [NPE];
    for (genvar p = 0; p < NPE; p++) begin : g_bl
        if (THR) begin : g_t
            eng_tl #(.ACC_W(ACC_W), .GWK(GWK), .GWG(GWG), .PXT(XT)) u_tl (
                .clk, .rst_n, .cfg_g0(GWG'(cfg_gbase[p])), .cfg_nout(cfg_nout[p]), .ok_start(ok_s[p]), .o_vld(o_vld[p]), .o_sum(o_sum[p]),
                .tp_we(we_q[0][2 * NPE + p]), .tp_addr(tp_addr[p]), .tp_data(tp_data[p]),
                .by_v(by_v[p]), .by_g(by_g[p]), .by_x(by_x[p]), .by_d(by_d[p]));
            assign or_vld[p]  = 1'b0;
            assign or_data[p] = '0;
            assign rs_rdy[p]  = 1'b0;
            assign perr[p]    = 1'b0;
        end else begin : g_r
        eng_bl #(.NL(NL), .ACC_W(ACC_W), .RW(RW), .DH(DH), .GWK(GWK), .GWG(GWG), .PXT(XT), .HAS_RES(HAS_RES), .HAS_B(HAS_B),
                 .RMODE(RMODE), .OMODE(OMODE), .DG(DG), .LP_DIST(LP_DIST)) u_bl (
            .clk, .rst_n, .cfg_g0(GWG'(cfg_gbase[p])), .cfg_nout(cfg_nout[p]), .pix_start(start_p[p]), .ok_start(ok_s[p]), .o_vld(o_vld[p]), .o_sum(o_sum[p]),
            .lp_we(we_q[0][NPE + p]), .lp_addr(lp_addr[p]), .lp_data(lp_data[p]), .tp_we(we_q[0][2 * NPE + p]), .tp_addr(tp_addr[p]), .tp_data(tp_data[p]),
            .rs_vld(rs_vld[p]), .rs_data(rs_data[p]), .rs_rdy(rs_rdy[p]), .or_vld(or_vld[p]), .or_data(or_data[p]), .or_rdy(or_rdy[p]), .ob_vld(), .ob_data(), .ob_rdy(1'b1), .in_room(),
            .by_v(by_v[p]), .by_g(by_g[p]), .by_x(by_x[p]), .by_d(by_d[p]), .err(perr[p]));
        end
    end
    if (HAS_B) begin : g_bits
        eng_bits #(.NPE(NPE), .COUT(COUT), .NOB(NOB)) u_bits (
            .clk, .rst_n, .by_v, .by_g, .by_x(by_x_n), .by_d, .cfg_gbase, .cfg_nout, .pix_start(start), .bank_ok, .ob_vld, .ob_data, .ob_rdy);
    end else begin : g_nobits
        assign bank_ok = 1'b1;
        assign ob_vld  = 1'b0;
        assign ob_data = '0;
    end
    always_comb begin
        err = 1'b0;
        for (int p = 0; p < NPE; p++) err |= perr[p];
    end
endmodule

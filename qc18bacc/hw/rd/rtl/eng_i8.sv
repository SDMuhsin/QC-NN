// eng_i8: layer engine of the rate-matched layer pipeline for the int8 layers of block 6 (b6.c1, b6.sc, b6.c2; rd tree, level 1):
//   in stream -> win (window former + line buffer) -> lpe_i8_chain (NPE leaf PEs, merge chain) -> eng_col (group buffers, arbiter, pixel RAM)
//   -> eng_lane (NL wide requant lanes rqw_lane, parameters from block RAM) -> eng_out (stream assembly) -> out stream(s)
// plus eng_pg (program loader: code rows, N_neg, PE configuration, lane parameters from a beat stream) and, for KIND 2, eng_res (residual store).
// The engine runs image after image: pixels are started in raster order whenever the window former has the next pixel in place and its pixel-RAM bank
// is free; the lane stage drains the banks in the same order.  Streams (valid / ready):
//   in   : 64 b words, the window former's input stream (2 plane slices of 32 channels, win_lb contract: in_vld only while in_rdy) of the previous layer
//   rs   : residual groups (KIND 2), 8 channels x RW b per word, pixel raster order, groups ascending
//   ob   : KIND 0: 64 b plane-pair words (the next layer's win input); KIND 2: 32 b binary slices (upper half 0)      or : KIND 1, 2: group words (RW b x 8)
//   pg   : program image beats (eng_pg header), `run` rises with the END record
// Layer parameters: KIND 0 b6.c1 (K 3 S 2 W 8 H 8 NB 8, COUT 512), KIND 1 b6.sc (K 1 S 2 W 8 H 8 NB 8), KIND 2 b6.c2 (K 3 S 1 W 4 H 4 NB 16); NPE, NL per layer.
// Back-pressure of the result path: a PE issues the last item of a group only with a free slot in its DH-entry group buffer (eng_col credit, room / resv
// of lpe_i8_chain), so a burst of finished groups (many PEs, one chunk per group: b6.sc) idles PEs instead of overflowing.  `err` (sticky) = that
// invariant broke (also a fatal assertion in simulation): 0 in every run.  DH = 2 for b6.c1 / b6.c2 (a group takes >= 8 cycles, longer than the ~16-cycle slot round
// trip allows two in flight), 4 for b6.sc (compile/i8rate.py GROUP_DEPTH); NBK = 3 pixel RAM banks (with 2 the lane stage drain of a pixel (NG x slots) delays the next but one pixel,
// 5 - 10 % of the cycles of typical images; the third bank costs no block RAM).
module eng_i8 #(
    parameter int KIND  = 2,
    parameter int NPE   = 27,
    parameter int K     = 3,
    parameter int S     = 1,
    parameter int W     = 4,
    parameter int H     = 4,
    parameter int NB    = 16,
    parameter int COUT  = 512,
    parameter int NL    = 3,
    parameter int KB    = 36,
    parameter int ACC_W = 19,
    parameter int RW    = 19,
    parameter int DEPTH = 64,
    parameter int PAW   = 6,
    parameter int AHEAD = 4,
    parameter int DH    = 2,
    parameter int NBK   = 3,
    parameter int NG    = COUT / 8,
    parameter int NPIX  = (H / S) * (W / S),
    parameter int NS    = (8 + NL - 1) / NL,
    parameter int GW    = $clog2(NG),
    parameter int SB    = (NS > 1) ? $clog2(NS) : 1,
    parameter int PB    = $clog2(NPIX),
    parameter int AW    = $clog2(DEPTH),
    parameter int NW    = 7,
    parameter int CHW   = 5
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic                pg_vld,
    input  logic [31:0]         pg_data,
    output logic                pg_rdy,
    output logic                run,
    input  logic                in_vld,
    input  logic [63:0]         in_data,
    output logic                in_rdy,
    input  logic                rs_vld,
    input  logic [8*RW-1:0]     rs_data,
    output logic                rs_rdy,
    output logic                ob_vld,
    output logic [63:0]         ob_data,
    input  logic                ob_rdy,
    output logic                or_vld,
    output logic [8*RW-1:0]     or_data,
    input  logic                or_rdy,
    output logic                err
);
    localparam int LAW = GW + SB;
    localparam int BW  = (NBK > 1) ? $clog2(NBK) : 1;

    // ---- program loader; its write strobes and buses (suffix _p) reach the consumers PGST cycles later through registered broadcast trees
    // (eng_bcast): the code row address one copy per PE (it reaches every block RAM of the PE code memory), the code row and N_neg buses one copy per
    // group of PGRP PEs, strobes and the lane parameter buses one chain.  The code memory registers its write strobe and address once per block RAM
    // (lpe_cmem), so those two trees are CMWL stages shorter and the code row meets them at the RAM.  `run` is delayed PGST cycles and registered once
    // more (run_s) before it can start a pixel, so the last write has landed before the engine reads it.  The trees with copies have stages of fanout
    // at most PGFO (PGFO_BUS for the wide code row bus), so every hop spans a small part of the PE array.  Load time is not throughput: the program
    // image is written once.
    localparam int PGRP = 3;                        // an int8 PE (8 DSPs, 5 code block RAMs) is large: a leaf copy serves 3 PEs
    localparam int PGST = 4;
    localparam int CMWL = 1;                        // lpe_cmem write strobe / address registers
    localparam int PGFO = 3;
    localparam int PGFO_BUS = 2;
    localparam int NGR  = (NPE + PGRP - 1) / PGRP;
    logic                cw_we_p [NPE], nw_we_p [NPE];
    logic [AW-1:0]       cw_addr_p, nw_addr_p;
    logic [KB*10-1:0]    cw_data_p;
    logic [NW-1:0]       nw_data_p;
    logic [AW-1:0]       cfg_rows [NPE], cfg_mrow [NPE];
    logic [4:0]          cfg_c0 [NPE], cfg_nch;
    logic [5:0]          cfg_gbase [NPE], cfg_nout [NPE];
    logic                run_p, lp_wa [1], tp_wa [1];
    wire                 lp_we_p = lp_wa[0], tp_we_p = tp_wa[0];
    logic [LAW-1:0]      lp_addr_p, tp_addr_p;
    logic [NL*58-1:0]    lp_data_p;
    logic [NL*21-1:0]    tp_data_p;
    eng_pg #(.NPE(NPE), .KB(KB), .AW(AW), .NW(NW), .NL(NL), .LAW(LAW)) u_pg (
        .clk, .rst_n, .pg_vld, .pg_data, .pg_rdy, .run(run_p), .cw_we(cw_we_p), .cw_addr(cw_addr_p), .cw_data(cw_data_p), .nw_we(nw_we_p),
        .nw_addr(nw_addr_p), .nw_data(nw_data_p), .cfg_rows, .cfg_c0, .cfg_mrow, .cfg_gbase, .cfg_nout, .cfg_nch,
        .cfg_period(), .sw_we(), .sw_addr(), .sw_data(), .lp_we(lp_wa), .lp_addr(lp_addr_p), .lp_data(lp_data_p), .tp_we(tp_wa), .tp_addr(tp_addr_p), .tp_data(tp_data_p));

    localparam int BUSW = KB * 10 + NW + AW;
    localparam int LPW  = 2 + LAW + NL * 58 + LAW + NL * 21;
    logic [NPE-1:0]      cwe_d, cwe_q [1], nwe_d, nwe_q [1];
    logic [BUSW-1:0]     bus_d, bus_q [NGR];
    logic [AW-1:0]       cwa_q [NPE];
    logic [LPW:0]        lp_d, lp_q [1];
    always_comb begin
        for (int p = 0; p < NPE; p++) begin cwe_d[p] = cw_we_p[p]; nwe_d[p] = nw_we_p[p]; end
        bus_d = {cw_data_p, nw_data_p, nw_addr_p};
        lp_d  = {run_p, lp_we_p, lp_addr_p, lp_data_p, tp_we_p, tp_addr_p, tp_data_p};
    end
    eng_bcast #(.W(NPE),     .NC(1),   .ST(PGST - CMWL)) u_bc_cwe (.clk, .d(cwe_d), .q(cwe_q));
    eng_bcast #(.W(NPE),     .NC(1),   .ST(PGST)) u_bc_we  (.clk, .d(nwe_d), .q(nwe_q));
    eng_bcast #(.W(BUSW),    .NC(NGR), .ST(PGST), .FO(PGFO_BUS)) u_bc_bus (.clk, .d(bus_d), .q(bus_q));
    eng_bcast #(.W(AW),      .NC(NPE), .ST(PGST - CMWL), .FO(PGFO)) u_bc_cwa (.clk, .d(cw_addr_p), .q(cwa_q));
    eng_bcast #(.W(LPW + 1), .NC(1),   .ST(PGST)) u_bc_lp  (.clk, .d(lp_d),  .q(lp_q));
    logic                lp_we, tp_we;
    logic [LAW-1:0]      lp_addr, tp_addr;
    logic [NL*58-1:0]    lp_data;
    logic [NL*21-1:0]    tp_data;
    assign {run, lp_we, lp_addr, lp_data, tp_we, tp_addr, tp_data} = lp_q[0];

    // ---- window former and PE chain
    logic            pix_rdy, start, ready, acc_start, nb_free;
    logic            mk_we;
    logic [CHW-1:0]  mk_addr;
    logic [7:0]      mk_data;
    logic [CHW-1:0]  a_sel   [NPE];
    logic [2:0]      a_plane [NPE];
    logic [KB*8-1:0] a_in    [NPE];
    logic [4:0]      a_sel5  [NPE];
    logic            ld_we [NPE], nl_we [NPE];
    logic [AW-1:0]   ld_addr [NPE], nl_addr [NPE];
    logic [KB*10-1:0] ld_code [NPE];
    logic [NW-1:0]   nl_nneg [NPE];
    logic            o_vld [NPE], room [NPE], resv [NPE];
    logic [PAW-1:0]  o_seg [NPE];
    logic [8*ACC_W-1:0] o_sum [NPE];
    for (genvar p = 0; p < NPE; p++) begin : g_ld
        assign ld_we[p] = cwe_q[0][p]; assign nl_we[p] = nwe_q[0][p];
        assign {ld_code[p], nl_nneg[p], nl_addr[p]} = bus_q[p / PGRP];
        assign ld_addr[p] = cwa_q[p];
        assign a_sel5[p] = 5'(a_sel[p]);
    end
    logic run_s;                                    // run, registered next to the start logic (static after the load)
    always_ff @(posedge clk) run_s <= run;
    assign start     = run_s && pix_rdy && nb_free;
    assign acc_start = start && ready;
    localparam int WGRP = 2;                        // patch-data leaf per 2 PEs (win GRP): an int8 PE is large, so 4 patch buffers span too much die
    localparam int WPFO = 3;                        // patch-data tree fanout per copy (win PFO): the int8 PE array is wide, so a copy serves fewer subtrees
    win #(.K(K), .S(S), .W(W), .H(H), .NB(NB), .INB(8), .NPE(NPE), .AHEAD(AHEAD), .GRP(WGRP), .PFO(WPFO)) u_win (
        .clk, .rst_n, .in_vld, .in_data, .in_rdy, .start(acc_start), .pix_rdy, .mk_we, .mk_addr, .mk_data,
        .a_sel(a_sel5), .a_plane, .a_in);
    lpe_i8_chain #(.NPE(NPE), .KB(KB), .ACC_W(ACC_W), .DEPTH(DEPTH), .PAW(PAW), .AHEAD(AHEAD)) u_chain (
        .clk, .rst_n, .ld_we, .ld_addr, .ld_code, .nl_we, .nl_addr, .nl_nneg, .cfg_rows, .cfg_nch, .cfg_c0, .cfg_mrow,
        .mk_we, .mk_addr, .mk_data, .start, .room, .resv, .ready, .a_sel, .a_plane, .a_in, .o_vld, .o_seg, .o_sum);

    // ---- group buffers, pixel RAM, lane stage, output stage
    logic [NBK-1:0]      full;
    logic [GW+BW-1:0]    raw_addr;
    logic [8*ACC_W-1:0]  raw_q;
    logic                lane_done;
    logic [BW-1:0]       lane_bank;
    eng_col #(.NPE(NPE), .NG(NG), .ACC_W(ACC_W), .PAW(PAW), .DH(DH), .NBK(NBK)) u_col (
        .clk, .rst_n, .o_vld, .o_seg, .o_sum, .cfg_gbase, .cfg_nout, .room, .resv, .acc_start, .nb_free, .lane_done, .lane_bank, .full,
        .rd_addr(raw_addr), .rd_q(raw_q), .err);

    logic                res_ok, res_start, res_done, can_issue, iss, o_v, o_b [NL], o_lv [NL];
    logic [PB+GW-1:0]    res_addr;
    logic [8*RW-1:0]     res_q;
    logic [GW-1:0]       iss_g, o_g;
    logic [SB-1:0]       o_s;
    logic signed [RW-1:0] o_y [NL];
    if (KIND == 2) begin : g_res
        eng_res #(.NG(NG), .NPIX(NPIX), .RW(RW)) u_res (
            .clk, .rst_n, .ng_m1(GW'(NG - 1)), .rs_vld, .rs_data, .rs_rdy, .lane_start(res_start), .res_ok, .rd_done(res_done), .rd_addr(res_addr), .rd_q(res_q));
    end else begin : g_nores
        assign rs_rdy = 1'b0;
        assign res_ok = 1'b1;
        assign res_q  = '0;
    end
    eng_lane #(.KIND(KIND), .NL(NL), .NG(NG), .NPIX(NPIX), .ACC_W(ACC_W), .RW(RW), .NBK(NBK)) u_lane (
        .clk, .rst_n, .full, .raw_addr, .raw_q, .lane_done, .lane_bank, .lp_we, .lp_addr, .lp_data, .tp_we, .tp_addr, .tp_data,
        .res_ok, .res_start, .res_addr, .res_q, .res_done, .can_issue, .iss, .iss_g, .o_v, .o_g, .o_s, .o_lv, .o_y, .o_b);
    eng_out #(.KIND(KIND), .NL(NL), .NG(NG), .RW(RW)) u_out (
        .clk, .rst_n, .iss, .iss_g, .can_issue, .o_v, .o_g, .o_s, .o_lv, .o_y, .o_b, .ob_vld, .ob_data, .ob_rdy, .or_vld, .or_data, .or_rdy);
endmodule

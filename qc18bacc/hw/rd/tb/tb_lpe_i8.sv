// tb_lpe_i8: bit-exact bench of lpe_i8_chain (NPE int8 leaf PEs + merge chain) on the vectors of export_lpe_i8.py (+dir=DIR).
// WIN = 1 (run_win.sh): the window mux is replaced by the real window former `win` (rtl/win.sv) fed with the previous layer's stream; tb_win_drv checks every a_in patch.
// Plays the engine: loads every PE's code rows and N_neg rows, writes the plane masks of each pixel (plane patch != 0, derived here from
// the activation words) into the idle mask bank while the previous pixel runs, holds `start` until the chain is ready (zero bubble),
// models the window mux (a_sel / a_plane of PE p -> that plane patch of the pixel on a_in AHEAD + 1 cycles later) and compares every output
// of every PE (segment index, 8 raw lane sums) with the golden words in order.  Also checks that a lead-in sum is never overwritten before
// the previous PE used it.  Prints "LPE_I8_TB ... PASS" only with 0 mismatches and exactly the expected number of outputs per PE; the
// cycles per pixel of the lockstep chain are printed as CYC.
module tb_lpe_i8 #(
    parameter int NPE    = 5,
    parameter int KB     = 36,
    parameter int ACC_W  = 19,
    parameter int AHEAD  = 4,
    parameter int DEPTH  = 64,
    parameter int PAW    = 6,
    parameter int MAXACT = 1 << 17,
    parameter int MAXEXP = 1 << 14,
    parameter int WIN    = 0,                                           // 1: the window former (win, geometry WK WS WW WH WNB INB) feeds the PEs and writes the plane masks, vectors of export_win.py
    parameter int WK     = 3,
    parameter int WS     = 1,
    parameter int WW     = 8,
    parameter int WH     = 8,
    parameter int WNB    = 8
);
    localparam int AW  = $clog2(DEPTH);
    localparam int CHW = 5;
    localparam int NW  = 7;
    localparam int EW  = PAW + 8*ACC_W;

    logic clk = 1'b0, rst_n = 1'b0;
    always #5 clk = ~clk;

    logic                ld_we    [NPE];
    logic [AW-1:0]       ld_addr  [NPE];
    logic [KB*10-1:0]    ld_code  [NPE], ld_cd [NPE];   // ld_cd: the code row in the cycle of ld_we / ld_addr; ld_code one cycle later (lpe_cmem)
    always_ff @(posedge clk) ld_code <= ld_cd;
    logic                nl_we    [NPE];
    logic [AW-1:0]       nl_addr  [NPE];
    logic [NW-1:0]       nl_nneg  [NPE];
    logic [AW-1:0]       cfg_rows [NPE];
    logic [CHW-1:0]      cfg_nch;
    logic [CHW-1:0]      cfg_c0   [NPE];
    logic [AW-1:0]       cfg_mrow [NPE];
    logic                mk_we = 1'b0;
    logic [CHW-1:0]      mk_addr = '0;
    logic [7:0]          mk_data = '0;
    logic                start = 1'b0;
    logic                ready;
    logic [CHW-1:0]      a_sel    [NPE];
    logic [2:0]          a_plane  [NPE];
    logic [KB*8-1:0]     a_in     [NPE];
    logic                o_vld    [NPE];
    logic [PAW-1:0]      o_seg    [NPE];
    logic [8*ACC_W-1:0]  o_sum    [NPE];
    logic                room     [NPE];
    logic                resv     [NPE];
    for (genvar p = 0; p < NPE; p++) begin : g_room
        assign room[p] = 1'b1;                                  // no group buffer: the bench takes every group
    end

    logic                w_mk_we;
    logic [CHW-1:0]      w_mk_addr;
    logic [7:0]          w_mk_data;
    lpe_i8_chain #(.NPE(NPE), .KB(KB), .ACC_W(ACC_W), .DEPTH(DEPTH), .PAW(PAW), .AHEAD(AHEAD)) dut (.*,
        .mk_we(mk_we | w_mk_we), .mk_addr(w_mk_we ? w_mk_addr : mk_addr), .mk_data(w_mk_we ? w_mk_data : mk_data));

    logic [31:0]       cfgm  [0:2 + 5*NPE - 1];
    logic [KB*10-1:0]  codem [0:NPE*DEPTH - 1];
    logic [7:0]        nnm   [0:NPE*DEPTH - 1];
    logic [EW-1:0]     expm  [0:NPE*MAXEXP - 1];
    logic [KB*8-1:0]   actm  [0:MAXACT - 1];

    string dir;
    integer npix, nch, cur_pix, started, nrows_max, ei [NPE], nexp [NPE], mism, cyc, total_exp, total_out, t_first, t_last, wait_cyc = 0, idle_cyc = 0, gap = 0;
    logic done = 1'b0;
    logic [CHW-1:0] sq [NPE][AHEAD];
    logic [2:0]     qp [NPE][AHEAD];
    integer pixq [AHEAD];

    function automatic string fn(string base, int p);
        return $sformatf("%s/%s%0d.mem", dir, base, p);
    endfunction

    logic pix_rdy;
    integer win_mism, win_wait = 0, win_delivered;
    if (WIN == 0) begin : g_mux
        // window mux model: the pixel of the item presented now, the (chunk, plane) patch delivered AHEAD + 1 cycles later
        initial for (int p = 0; p < NPE; p++) a_in[p] = '0;
        always @(posedge clk) begin
            pixq[0] <= cur_pix;
            for (int k = 1; k < AHEAD; k++) pixq[k] <= pixq[k-1];
            for (int p = 0; p < NPE; p++) begin
                sq[p][0] <= a_sel[p];
                qp[p][0] <= a_plane[p];
                for (int k = 1; k < AHEAD; k++) begin sq[p][k] <= sq[p][k-1]; qp[p][k] <= qp[p][k-1]; end
                begin
                    integer idx;
                    idx = (pixq[AHEAD-1] * nch + int'(sq[p][AHEAD-1])) * 8 + int'(qp[p][AHEAD-1]);
                    a_in[p] <= (idx >= 0 && idx < MAXACT) ? actm[idx] : '0;
                end
            end
        end
        assign pix_rdy = 1'b1;
        assign w_mk_we = 1'b0;
        assign w_mk_addr = '0;
        assign w_mk_data = '0;
        assign win_mism = 0;
        assign win_delivered = 0;
    end else begin : g_win
        // the window former under test (win) feeds the PEs from the slice stream of in.mem and writes the plane masks; tb_win_drv checks every patch
        logic            in_vld, in_rdy;
        logic [63:0]     in_data;
        logic [4:0]      sel5 [NPE];
        logic            pe_v [NPE];
        wire             acc_start = start && ready;
        for (genvar p = 0; p < NPE; p++) begin : g_p
            assign sel5[p] = 5'(a_sel[p]);
            assign pe_v[p] = dut.g_pe[p].u_pe.s_v;
        end
        win #(.K(WK), .S(WS), .W(WW), .H(WH), .NB(WNB), .INB(8), .NPE(NPE), .AHEAD(AHEAD)) u_win (
            .clk, .rst_n, .in_vld, .in_data, .in_rdy, .start(acc_start), .pix_rdy, .mk_we(w_mk_we), .mk_addr(w_mk_addr), .mk_data(w_mk_data),
            .a_sel(sel5), .a_plane, .a_in);
        tb_win_drv #(.NPE(NPE), .INB(8), .IW(2), .NSLP(WNB * 4)) u_drv (
            .clk, .rst_n, .in_vld, .in_data, .in_rdy, .acc_start, .a_sel(sel5), .a_plane, .a_in, .pe_v);
        assign win_mism = u_drv.mism;
        assign win_delivered = u_drv.delivered;
    end

    // stall cycles of the window former: the PEs are idle (chain ready) and the next pixel is not in place
    always @(posedge clk) if (WIN != 0 && started > 0 && !done && ready && !pix_rdy) win_wait = win_wait + 1;

    // watchdog: a deadlocked window former (seeded fault) must end the run as a FAIL
    integer since_start = 0;
    always @(posedge clk) begin
        since_start <= (start && ready) ? 0 : since_start + 1;
        if (since_start == 200000) begin
            $display("LPE_I8_TB watchdog: no pixel start for %0d cycles FAIL", since_start);
            $finish;
        end
    end

    // checker
    always @(posedge clk) begin
        cyc = cyc + 1;
        for (int p = 0; p < NPE; p++)
            if (o_vld[p]) begin
                logic [EW-1:0] e;
                e = expm[p*MAXEXP + ei[p]];
                if (ei[p] >= nexp[p]) begin
                    mism = mism + 1;
                    if (mism < 10) $display("EXTRA out pe %0d #%0d seg %0d", p, ei[p], o_seg[p]);
                end else if ({o_seg[p], o_sum[p]} !== e) begin
                    mism = mism + 1;
                    if (mism < 10) $display("MISMATCH pe %0d out %0d: seg %0d sum %0h  exp seg %0d sum %0h",
                                            p, ei[p], o_seg[p], o_sum[p], e[8*ACC_W +: PAW], e[0 +: 8*ACC_W]);
                end
                ei[p] = ei[p] + 1;
                total_out = total_out + 1;
            end
    end

    // lead-in sums: never captured while the consumer (previous PE) has taken the previous one (lead-out item issued) but not read it yet;
    // count the cycles a lead-out segment waits for its carry and the cycles all PEs are idle (start bubble)
    for (genvar g = 0; g < NPE; g++) begin : g_mon
        if (g > 0) begin : g_cap
            always @(posedge clk)
                if (dut.g_pe[g].u_pe.u_acc.cap_p[0] && dut.g_pe[g-1].u_pe.carry_pend) begin
                    mism = mism + 1;
                    $display("OVERWRITE lead-in sum of pe %0d captured before pe %0d read the previous one", g, g - 1);
                end
        end
        always @(posedge clk) if (dut.g_pe[g].u_pe.u_seq.busy && dut.g_pe[g].u_pe.u_seq.wait_c) wait_cyc = wait_cyc + 1;
    end
    always @(posedge clk) begin
        logic all_idle;
        all_idle = 1'b1;
        for (int p = 0; p < NPE; p++) all_idle &= dut.rdy[p];
        if (all_idle && started > 0 && !done) idle_cyc = idle_cyc + 1;
    end
    // the pixel of the window mux changes in the cycle the PEs start it (go_q, the cycle before row 0 is presented)
    always @(posedge clk) if (dut.g_pe[0].go_q) begin cur_pix <= started; started <= started + 1; end

    task automatic write_masks(input int pix);
        for (int c = 0; c < nch; c++) begin
            logic [7:0] m;
            for (int b = 0; b < 8; b++) m[b] = |actm[(pix * nch + c) * 8 + b];
            mk_we <= 1'b1; mk_addr <= CHW'(c); mk_data <= m;
            @(posedge clk);
        end
        mk_we <= 1'b0;
    endtask

    initial begin
        if (!$value$plusargs("dir=%s", dir)) $fatal(1, "+dir=DIR missing");
        if (!$value$plusargs("gap=%d", gap)) gap = 0;
        $readmemh({dir, "/cfg.mem"}, cfgm);
        npix = cfgm[0]; nch = cfgm[1];
        nrows_max = 0; total_exp = 0;
        for (int p = 0; p < NPE; p++) begin
            $readmemh(fn("code", p), codem, p*DEPTH, (p+1)*DEPTH - 1);
            $readmemh(fn("nneg", p), nnm, p*DEPTH, (p+1)*DEPTH - 1);
            $readmemh(fn("exp", p), expm, p*MAXEXP, (p+1)*MAXEXP - 1);
            cfg_rows[p] = AW'(cfgm[2 + 5*p]); cfg_c0[p] = CHW'(cfgm[3 + 5*p]); cfg_mrow[p] = AW'(cfgm[6 + 5*p]);
            nexp[p] = cfgm[5 + 5*p]; ei[p] = 0; total_exp += nexp[p];
            if (int'(cfgm[2 + 5*p]) > nrows_max) nrows_max = cfgm[2 + 5*p];
            ld_we[p] = 1'b0; nl_we[p] = 1'b0; ld_addr[p] = '0; nl_addr[p] = '0; ld_cd[p] = '0; nl_nneg[p] = '0;

        end
        $readmemh({dir, "/act.mem"}, actm);
        cfg_nch = CHW'(nch);
        started = 0; cur_pix = 0; mism = 0; cyc = 0; total_out = 0; t_first = 0; t_last = 0;
        repeat (4) @(posedge clk);
        rst_n <= 1'b1;
        repeat (2) @(posedge clk);
        for (int r = 0; r < nrows_max; r++) begin                                     // program load
            for (int p = 0; p < NPE; p++) begin
                ld_we[p] <= (r < int'(cfgm[2 + 5*p])); nl_we[p] <= (r < int'(cfgm[2 + 5*p]));
                ld_addr[p] <= AW'(r); nl_addr[p] <= AW'(r);
                ld_cd[p] <= codem[p*DEPTH + r]; nl_nneg[p] <= NW'(nnm[p*DEPTH + r]);
            end
            @(posedge clk);
        end
        for (int p = 0; p < NPE; p++) begin ld_we[p] <= 1'b0; nl_we[p] <= 1'b0; end
        repeat (4) @(posedge clk);
        for (int k = 0; k < npix; k++) begin
            if (WIN == 0) begin write_masks(k); @(posedge clk); end                     // the mask tree of the chain: a write lands 2 cycles later
            while (!pix_rdy) @(posedge clk);                                           // window former: next pixel and its masks ready
            start <= 1'b1;
            forever begin @(posedge clk); if (ready) break; end                       // start high in this cycle, ready sampled at the edge
            start <= 1'b0;
            if (WIN != 0) @(posedge clk);                                              // pix_rdy falls one cycle after an accepted start
            repeat (gap) @(posedge clk);
            if (k == 0) t_first = cyc;
            t_last = cyc;
        end
        repeat (2) @(posedge clk);
        forever begin @(posedge clk); if (ready) break; end                             // the last pixel has run
        done = 1'b1;
        repeat (100) @(posedge clk);
        for (int p = 0; p < NPE; p++) if (ei[p] != nexp[p]) begin
            mism = mism + 1;
            $display("COUNT pe %0d outputs %0d expected %0d", p, ei[p], nexp[p]);
        end
        $display("CYC pixels %0d cycles_per_pixel %0.2f (first start to last start, lockstep chain), carry-wait cycles (all PEs) %0d, all-idle cycles per pixel %0.2f", npix,
                 npix > 1 ? real'(t_last - t_first) / real'(npix - 1) : 0.0, wait_cyc, real'(idle_cyc) / real'(npix));
        if (WIN != 0) $display("WIN_TB patches delivered %0d patch mismatches %0d window stall cycles (PEs ready, next pixel not in place, after the first pixel) %0d",
                               win_delivered, win_mism, win_wait);
        mism = mism + win_mism;
        $display("LPE_I8_TB npe %0d pixels %0d nch %0d outputs %0d of %0d mismatches %0d %s", NPE, npix, nch, total_out, total_exp, mism,
                 (mism == 0 && total_out == total_exp && total_exp > 0 && (WIN == 0 || win_delivered > 0)) ? "PASS" : "FAIL");
        $finish;
    end
endmodule

// tb_lpe: bit-exact bench of lpe_chain (NPE leaf PEs + merge chain) on the vectors of export_lpe.py (+dir=DIR).
// WIN = 1 (run_win.sh): the window mux is replaced by the real window former `win` (rtl/win.sv) fed with the previous layer's stream; tb_win_drv checks every a_in patch.
// Plays the engine: loads every PE's code rows and segment words, starts a pixel every PERIOD cycles (PERIOD = the largest ROWS
// + +gap=N, default 0 = zero-bubble), models the window mux (a_sel of PE p -> its chunk of the pixel on a_in AHEAD + 1 cycles
// later) and compares every output of every PE (segment index, compare bits, 8 raw lane sums) with the golden words in order.
// Prints "LPE_TB ... PASS" only with 0 mismatches and exactly the expected number of outputs per PE.
module tb_lpe #(
    parameter int NPE    = 5,
    parameter int KB     = 36,
    parameter int ACC_W  = 11,
    parameter int AHEAD  = 4,
    parameter int DEPTH  = 512,
    parameter int PDEPTH = 64,
    parameter int MAXACT = 1 << 16,
    parameter int MAXEXP = 1 << 15,
    parameter int WIN    = 0,                                           // 1: the window former (win, geometry WK WS WW WH WNB) feeds the PEs, vectors of export_win.py
    parameter int WK     = 3,
    parameter int WS     = 1,
    parameter int WW     = 32,
    parameter int WH     = 32,
    parameter int WNB    = 2
);
    localparam int AW  = $clog2(DEPTH);
    localparam int PAW = $clog2(PDEPTH);
    localparam int RW  = AW + 1;
    localparam int CHW = 5;
    localparam int PRW = 9*ACC_W + 8;
    localparam int EW  = 16 + 8*ACC_W;

    logic clk = 1'b0, rst_n = 1'b0;
    always #5 clk = ~clk;

    logic                ld_we    [NPE];
    logic [AW-1:0]       ld_addr  [NPE];
    logic [KB*10-1:0]    ld_code  [NPE], ld_cd [NPE];   // ld_cd: the code row in the cycle of ld_we / ld_addr; ld_code one cycle later (lpe_cmem)
    always_ff @(posedge clk) ld_code <= ld_cd;
    logic                pl_we    [NPE];
    logic [PAW-1:0]      pl_addr  [NPE];
    logic [PRW-1:0]      pl_data  [NPE];
    logic [RW-1:0]       cfg_rows [NPE];
    logic [CHW-1:0]      cfg_nch;
    logic [CHW-1:0]      cfg_c0   [NPE];
    logic                start = 1'b0;
    logic [CHW-1:0]      a_sel    [NPE];
    logic [KB*8-1:0]     a_in     [NPE];
    logic                o_vld    [NPE];
    logic [PAW-1:0]      o_seg    [NPE];
    logic [7:0]          o_bit    [NPE];
    logic [8*ACC_W-1:0]  o_sum    [NPE];

    lpe_chain #(.NPE(NPE), .KB(KB), .ACC_W(ACC_W), .DEPTH(DEPTH), .PDEPTH(PDEPTH), .AHEAD(AHEAD)) dut (.*);

    logic [31:0]       cfgm  [0:2 + 4*NPE - 1];
    logic [KB*10-1:0]  codem [0:NPE*DEPTH - 1];
    logic [PRW-1:0]    parm  [0:NPE*PDEPTH - 1];
    logic [EW-1:0]     expm  [0:NPE*MAXEXP - 1];
    logic [KB*8-1:0]   actm  [0:MAXACT - 1];

    string dir;
    integer npix, nch, period, gap, started, cur_pix, nrows_max, nseg_max, ei [NPE], nexp [NPE], mism, cyc, total_exp, total_out;
    logic start_d = 1'b0;
    logic [CHW-1:0] sq [NPE][AHEAD];
    integer pixq [AHEAD];

    function automatic string fn(string base, int p);
        return $sformatf("%s/%s%0d.mem", dir, base, p);
    endfunction

    logic pix_rdy;
    integer win_mism, win_wait = 0, win_delivered;
    if (WIN == 0) begin : g_mux
        // window mux model: the pixel of the row presented now, the chunk a_sel, delivered AHEAD + 1 cycles later
        initial for (int p = 0; p < NPE; p++) a_in[p] = '0;
        always @(posedge clk) begin
            start_d <= start;                                                       // lpe_chain registers start once
            if (start_d) begin cur_pix <= started; started <= started + 1; end
            pixq[0] <= cur_pix;
            for (int k = 1; k < AHEAD; k++) pixq[k] <= pixq[k-1];
            for (int p = 0; p < NPE; p++) begin
                sq[p][0] <= a_sel[p];
                for (int k = 1; k < AHEAD; k++) sq[p][k] <= sq[p][k-1];
                begin
                    integer idx;
                    idx = pixq[AHEAD-1] * nch + int'(sq[p][AHEAD-1]);
                    a_in[p] <= (idx >= 0 && idx < MAXACT) ? actm[idx] : '0;
                end
            end
        end
        assign pix_rdy = 1'b1;
        assign win_mism = 0;
        assign win_delivered = 0;
    end else begin : g_win
        // the window former under test (win) feeds the PEs from the slice stream of in.mem; tb_win_drv checks every delivered patch
        logic            in_vld, in_rdy;
        logic [31:0]     in_data;
        logic [4:0]      sel5 [NPE];
        logic [2:0]      pl3  [NPE];
        logic            pe_v [NPE];
        for (genvar p = 0; p < NPE; p++) begin : g_p
            assign sel5[p] = a_sel[p];
            assign pl3[p]  = 3'd0;
            assign pe_v[p] = dut.g_pe[p].u_pe.s_v;
        end
        win #(.K(WK), .S(WS), .W(WW), .H(WH), .NB(WNB), .INB(1), .NPE(NPE), .AHEAD(AHEAD)) u_win (
            .clk, .rst_n, .in_vld, .in_data, .in_rdy, .start, .pix_rdy, .mk_we(), .mk_addr(), .mk_data(),
            .a_sel(sel5), .a_plane(pl3), .a_in);
        tb_win_drv #(.NPE(NPE), .INB(1), .IW(1), .NSLP(WNB)) u_drv (
            .clk, .rst_n, .in_vld, .in_data, .in_rdy, .acc_start(start), .a_sel(sel5), .a_plane(pl3), .a_in, .pe_v);
        assign win_mism = u_drv.mism;
        assign win_delivered = u_drv.delivered;
    end

    // watchdog: a deadlocked window former (seeded fault) must end the run as a FAIL
    integer since_start = 0;
    always @(posedge clk) begin
        since_start <= start ? 0 : since_start + 1;
        if (since_start == 200000) begin
            $display("LPE_TB watchdog: no pixel start for %0d cycles FAIL", since_start);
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
                end else if ({8'(o_seg[p]), o_bit[p], o_sum[p]} !== e) begin
                    mism = mism + 1;
                    if (mism < 10) $display("MISMATCH pe %0d out %0d: seg %0d bit %02h sum %0h  exp seg %0d bit %02h sum %0h",
                                            p, ei[p], o_seg[p], o_bit[p], o_sum[p], e[8*ACC_W+8 +: 8], e[8*ACC_W +: 8], e[0 +: 8*ACC_W]);
                end
                ei[p] = ei[p] + 1;
                total_out = total_out + 1;
            end
    end

    initial begin
        if (!$value$plusargs("dir=%s", dir)) $fatal(1, "+dir=DIR missing");
        if (!$value$plusargs("gap=%d", gap)) gap = 0;
        $readmemh({dir, "/cfg.mem"}, cfgm);
        npix = cfgm[0]; nch = cfgm[1];
        nrows_max = 0; nseg_max = 0; total_exp = 0;
        for (int p = 0; p < NPE; p++) begin
            $readmemh(fn("code", p), codem, p*DEPTH, (p+1)*DEPTH - 1);
            $readmemh(fn("par", p), parm, p*PDEPTH, (p+1)*PDEPTH - 1);
            $readmemh(fn("exp", p), expm, p*MAXEXP, (p+1)*MAXEXP - 1);
            cfg_rows[p] = RW'(cfgm[2 + 4*p]); cfg_c0[p] = CHW'(cfgm[3 + 4*p]);
            nexp[p] = cfgm[5 + 4*p]; ei[p] = 0; total_exp += nexp[p];
            if (int'(cfgm[2 + 4*p]) > nrows_max) nrows_max = cfgm[2 + 4*p];
            if (int'(cfgm[4 + 4*p]) > nseg_max) nseg_max = cfgm[4 + 4*p];
            ld_we[p] = 1'b0; pl_we[p] = 1'b0; ld_addr[p] = '0; pl_addr[p] = '0; ld_cd[p] = '0; pl_data[p] = '0;

        end
        $readmemh({dir, "/act.mem"}, actm);
        cfg_nch = CHW'(nch);
        period = nrows_max + gap;
        started = 0; cur_pix = 0; mism = 0; cyc = 0; total_out = 0;
        repeat (4) @(posedge clk);
        rst_n <= 1'b1;
        repeat (2) @(posedge clk);
        for (int r = 0; r < ((nrows_max > nseg_max) ? nrows_max : nseg_max); r++) begin   // program load
            for (int p = 0; p < NPE; p++) begin
                ld_we[p] <= (r < int'(cfgm[2 + 4*p]));
                ld_addr[p] <= AW'(r);
                ld_cd[p] <= codem[p*DEPTH + r];
                pl_we[p] <= (r < int'(cfgm[4 + 4*p]));
                pl_addr[p] <= PAW'(r);
                pl_data[p] <= parm[p*PDEPTH + r];
            end
            @(posedge clk);
        end
        for (int p = 0; p < NPE; p++) begin ld_we[p] <= 1'b0; pl_we[p] <= 1'b0; end
        repeat (4) @(posedge clk);
        for (int k = 0; k < npix; k++) begin
            while (!pix_rdy) begin @(posedge clk); if (k > 0) win_wait = win_wait + 1; end   // window former: next pixel not ready (stall)
            start <= 1'b1;
            @(posedge clk);
            start <= 1'b0;
            repeat (period - 1) @(posedge clk);
        end
        repeat (AHEAD + 40) @(posedge clk);
        for (int p = 0; p < NPE; p++) if (ei[p] != nexp[p]) begin
            mism = mism + 1;
            $display("COUNT pe %0d outputs %0d expected %0d", p, ei[p], nexp[p]);
        end
        if (WIN != 0) $display("WIN_TB patches delivered %0d patch mismatches %0d window stall cycles (PEs ready, next pixel not in place, after the first pixel) %0d",
                               win_delivered, win_mism, win_wait);
        mism = mism + win_mism;
        $display("LPE_TB npe %0d pixels %0d nch %0d period %0d outputs %0d of %0d mismatches %0d %s", NPE, npix, nch, period,
                 total_out, total_exp, mism, (mism == 0 && total_out == total_exp && total_exp > 0 && (WIN == 0 || win_delivered > 0)) ? "PASS" : "FAIL");
        $finish;
    end
endmodule

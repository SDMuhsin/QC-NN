// tb_chip: whole-network bench of rd_chip on the vectors of gen_chip.py (+dir=DIR; the package rd_cfg of the same run is compiled in).
// Plays the host: streams the program (pg.mem), then the pixels of all images back to back (px.mem) as fast as the chip takes them (+pace=N: pixel i of
// image k not before cycle t0 + k N, for the FIFO sizing run), takes the logits with a ready that is low with probability +bp=PERCENT.
// Checks: every tapped inter-layer stream word by word (tb_tap, golden of dataflow.do_pass), the logit words, and the class of every image
// (argmax over classes of logit x fscale in fp64, first maximum, as torch) against the golden class.  Reports the image interval at the output
// (steady state: the mean over the second half of the images), the latency (first pixel in -> last logit out) and, per FIFO, the most words held
// (tb_fmon).  PASS = every tap PASS (run_chip.sh), every logit and class equal, every image out, `err` low.
// +define+RD_GLS: ports only (no taps, no FIFO monitors), for the functional netlist of the routed design (impl/saif.sh).
// +define+RD_VSAIF (VCS): toggle counts of the whole DUT over the steady-state window [logits of image K done, logits of image K + N done)
// -> SAIF +vsaif=FILE (+vsaif_from=K, default 8; +vsaif_n=N, default 8), line CHIP_VSAIF; the run goes on to the last image (CHIP_TB checks
// the class of every image).  +images=M: only the first M images of DIR (shorter runs; with RD_GLS only, the taps expect every image).
module tb_chip;
    logic clk = 1'b0, rst_n = 1'b0;
    always #5 clk = ~clk;
    logic        pg_vld = 1'b0, pg_rdy, px_vld, px_rdy, lo_vld, lo_rdy, run, err;
    logic [31:0] pg_data = '0;
    logic [23:0] px_data;
    logic [39:0] lo_data;
    rd_chip dut (.*);
`ifndef RD_GLS
    bind rd_fifo tb_fmon #(.N(AW + 3), .D(D)) u_mon (.clk, .lvl);
`endif
`ifdef RD_VSAIF
    string  vsaif_fn;
    integer vsaif_k, vsaif_n, vsaif_c0;
    initial begin
        if (!$value$plusargs("vsaif=%s", vsaif_fn)) vsaif_fn = "rd_chip_win.saif";
        if (!$value$plusargs("vsaif_from=%d", vsaif_k)) vsaif_k = 8;
        if (!$value$plusargs("vsaif_n=%d", vsaif_n)) vsaif_n = 8;
    end
`endif

    localparam int MAXPG = 1 << 20, MAXPX = 1 << 18, NCLS = 100;
    logic [31:0] pgm [0:MAXPG-1];
    logic [23:0] pxm [0:MAXPX-1];
    real         fsc [NCLS];
    integer      gcls [0:4095], glab [0:4095];
    integer      images, n_pg, n_px, bp, pace, ip, cyc, nlo, ncls_ok, nacc, t0;
    integer      t_in [0:4095], t_out [0:4095];
    string       dir;
    initial begin
        integer f, d;
        logic [63:0] b;
        if (!$value$plusargs("dir=%s", dir)) $fatal(1, "+dir=DIR missing");
        if (!$value$plusargs("bp=%d", bp)) bp = 0;
        if (!$value$plusargs("pace=%d", pace)) pace = 0;
        f = $fopen({dir, "/meta.txt"}, "r");
        d = $fscanf(f, "%d %d %d\n", images, n_pg, n_px);
        $fclose(f);
        if ($value$plusargs("images=%d", d) && d > 0 && d < images) begin n_px = n_px / images * d; images = d; end
        f = $fopen({dir, "/cls.txt"}, "r");
        for (int i = 0; i < images; i++) d = $fscanf(f, "%d %d\n", gcls[i], glab[i]);
        $fclose(f);
        f = $fopen({dir, "/fscale.mem"}, "r");
        for (int j = 0; j < NCLS; j++) begin d = $fscanf(f, "%h\n", b); fsc[j] = $bitstoreal(b); end
        $fclose(f);
        $readmemh({dir, "/pg.mem"}, pgm);
        $readmemh({dir, "/px.mem"}, pxm);
        ip = 0; cyc = 0; nlo = 0; ncls_ok = 0; nacc = 0; t0 = -1;
        repeat (4) @(posedge clk);
        rst_n <= 1'b1;
        repeat (8) @(posedge clk);
        for (int i = 0; i < n_pg; i++) begin
            pg_vld <= 1'b1; pg_data <= pgm[i];
            @(posedge clk);
            while (!pg_rdy) @(posedge clk);
        end
        pg_vld <= 1'b0;
    end
    wire paced = pace == 0 || t0 < 0 || cyc >= t0 + (ip / 1024) * pace;
    assign px_vld  = rst_n && ip < n_px && paced;
    assign px_data = (ip < n_px) ? pxm[ip] : '0;
    always @(posedge clk) begin
        cyc <= cyc + 1;
        lo_rdy <= ($urandom_range(99) >= bp);
        if (cyc % 50000 == 0) begin
            $display("PROGRESS cycle %0d run %b pixels in %0d images out %0d", cyc, run, ip, nlo);
            $fflush;
        end
        if (px_vld && px_rdy) begin
            if (ip % 1024 == 0) begin t_in[ip / 1024] = cyc; if (t0 < 0) t0 = cyc; end
            ip <= ip + 1;
        end
    end

`ifndef RD_GLS
    // ---- streams
    tb_tap #("stem_ob", 32) t_so (.clk, .vld(dut.u_stem.ob_vld), .rdy(dut.u_stem.ob_rdy), .data(dut.u_stem.ob_data));
    for (genvar g = 0; g < 8; g++) begin : g_sy
        tb_tap #("stem_y", 136, g) t (.clk, .vld(dut.u_stem.y_vld[g]), .rdy(dut.u_stem.y_rdy[g]), .data(dut.u_stem.y_data[g]));
    end
    tb_tap #("b0c1_ob", 32) t_b0c1 (.clk, .vld(dut.u_b0.u_c1.ob_vld), .rdy(dut.u_b0.u_c1.ob_rdy), .data(dut.u_b0.u_c1.ob_data));
    tb_tap #("b0c2_ob", 32) t_b0c2 (.clk, .vld(dut.u_b0.u_c2.ob_vld), .rdy(dut.u_b0.u_c2.ob_rdy), .data(dut.u_b0.u_c2.ob_data));
    tb_tap #("b1c1_ob", 32) t_b1c1 (.clk, .vld(dut.u_b1.u_c1.ob_vld), .rdy(dut.u_b1.u_c1.ob_rdy), .data(dut.u_b1.u_c1.ob_data));
    tb_tap #("b1c2_ob", 32) t_b1c2 (.clk, .vld(dut.u_b1.u_c2.ob_vld), .rdy(dut.u_b1.u_c2.ob_rdy), .data(dut.u_b1.u_c2.ob_data));
    tb_tap #("b2c1_ob", 32) t_b2c1 (.clk, .vld(dut.u_b2.u_c1.ob_vld), .rdy(dut.u_b2.u_c1.ob_rdy), .data(dut.u_b2.u_c1.ob_data));
    tb_tap #("b2c2_ob", 32) t_b2c2 (.clk, .vld(dut.u_b2.u_c2.ob_vld), .rdy(dut.u_b2.u_c2.ob_rdy), .data(dut.u_b2.u_c2.ob_data));
    tb_tap #("b3c1_ob", 32) t_b3c1 (.clk, .vld(dut.u_b3.u_c1.ob_vld), .rdy(dut.u_b3.u_c1.ob_rdy), .data(dut.u_b3.u_c1.ob_data));
    tb_tap #("b3c2_ob", 32) t_b3c2 (.clk, .vld(dut.u_b3.u_c2.ob_vld), .rdy(dut.u_b3.u_c2.ob_rdy), .data(dut.u_b3.u_c2.ob_data));
    tb_tap #("b4c1_ob", 32) t_b4c1 (.clk, .vld(dut.u_b4.u_c1.ob_vld), .rdy(dut.u_b4.u_c1.ob_rdy), .data(dut.u_b4.u_c1.ob_data));
    tb_tap #("b4c2_ob", 32) t_b4c2 (.clk, .vld(dut.u_b4.u_c2.ob_vld), .rdy(dut.u_b4.u_c2.ob_rdy), .data(dut.u_b4.u_c2.ob_data));
    tb_tap #("b5c1_ob", 32) t_b5c1 (.clk, .vld(dut.u_b5.u_c1.ob_vld), .rdy(dut.u_b5.u_c1.ob_rdy), .data(dut.u_b5.u_c1.ob_data));
    tb_tap #("b7c1_ob", 32) t_b7c1 (.clk, .vld(dut.u_b7.u_c1.ob_vld), .rdy(dut.u_b7.u_c1.ob_rdy), .data(dut.u_b7.u_c1.ob_data));
    tb_tap #("b6hm_ob", 64) t_hm (.clk, .vld(dut.u_b6.u_hm.ob_vld), .rdy(dut.u_b6.u_hm.ob_rdy), .data(dut.u_b6.u_hm.ob_data));
    tb_tap #("b6c1_ob", 64) t_b6c1 (.clk, .vld(dut.u_b6.u_c1.ob_vld), .rdy(dut.u_b6.u_c1.ob_rdy), .data(dut.u_b6.u_c1.ob_data));
    tb_tap #("b6sc_or", 152) t_b6sc (.clk, .vld(dut.u_b6.u_sc.or_vld), .rdy(dut.u_b6.u_sc.or_rdy), .data(dut.u_b6.u_sc.or_data));
    tb_tap #("b6c2_ob", 32) t_b6c2b (.clk, .vld(dut.u_b6.u_c2.ob_vld), .rdy(dut.u_b6.u_c2.ob_rdy), .data(dut.u_b6.u_c2.ob_data[31:0]));
    tb_tap #("b6c2_or", 152) t_b6c2r (.clk, .vld(dut.u_b6.u_c2.or_vld), .rdy(dut.u_b6.u_c2.or_rdy), .data(dut.u_b6.u_c2.or_data));
    tb_tap #("lo", 40) t_lo (.clk, .vld(lo_vld), .rdy(lo_rdy), .data(lo_data));
    for (genvar p = 0; p < rd_cfg::B0C2.npe; p++) begin : g_b0
        tb_tap #("b0c2_or", 136, p) t (.clk, .vld(dut.u_b0.u_c2.or_vld[p]), .rdy(dut.u_b0.u_c2.or_rdy[p]), .data(dut.u_b0.u_c2.or_data[p]));
    end
    for (genvar p = 0; p < rd_cfg::B1C2.npe; p++) begin : g_b1
        tb_tap #("b1c2_or", 136, p) t (.clk, .vld(dut.u_b1.u_c2.or_vld[p]), .rdy(dut.u_b1.u_c2.or_rdy[p]), .data(dut.u_b1.u_c2.or_data[p]));
    end
    for (genvar p = 0; p < rd_cfg::B2SC.npe; p++) begin : g_b2s
        tb_tap #("b2sc_or", 136, p) t (.clk, .vld(dut.u_b2.u_sc.or_vld[p]), .rdy(dut.u_b2.u_sc.or_rdy[p]), .data(dut.u_b2.u_sc.or_data[p]));
    end
    for (genvar p = 0; p < rd_cfg::B2C2.npe; p++) begin : g_b2
        tb_tap #("b2c2_or", 136, p) t (.clk, .vld(dut.u_b2.u_c2.or_vld[p]), .rdy(dut.u_b2.u_c2.or_rdy[p]), .data(dut.u_b2.u_c2.or_data[p]));
    end
    for (genvar p = 0; p < rd_cfg::B3C2.npe; p++) begin : g_b3
        tb_tap #("b3c2_or", 136, p) t (.clk, .vld(dut.u_b3.u_c2.or_vld[p]), .rdy(dut.u_b3.u_c2.or_rdy[p]), .data(dut.u_b3.u_c2.or_data[p]));
    end
    for (genvar p = 0; p < rd_cfg::B4SC.npe; p++) begin : g_b4s
        tb_tap #("b4sc_or", 136, p) t (.clk, .vld(dut.u_b4.u_sc.or_vld[p]), .rdy(dut.u_b4.u_sc.or_rdy[p]), .data(dut.u_b4.u_sc.or_data[p]));
    end
    for (genvar p = 0; p < rd_cfg::B4C2.npe; p++) begin : g_b4
        tb_tap #("b4c2_or", 136, p) t (.clk, .vld(dut.u_b4.u_c2.or_vld[p]), .rdy(dut.u_b4.u_c2.or_rdy[p]), .data(dut.u_b4.u_c2.or_data[p]));
    end
    for (genvar p = 0; p < rd_cfg::B5C2.npe; p++) begin : g_b5
        tb_tap #("b5c2_or", 136, p) t (.clk, .vld(dut.u_b5.u_c2.or_vld[p]), .rdy(dut.u_b5.u_c2.or_rdy[p]), .data(dut.u_b5.u_c2.or_data[p]));
    end
    for (genvar p = 0; p < rd_cfg::B7C2.npe; p++) begin : g_b7
        tb_tap #("b7c2_or", 136, p) t (.clk, .vld(dut.u_b7.u_c2.or_vld[p]), .rdy(dut.u_b7.u_c2.or_rdy[p]), .data(dut.u_b7.u_c2.or_data[p]));
    end

`endif

    // ---- logits: class per image
    real    best;
    integer bj, last_prog = 0, idle = 0;
    always @(posedge clk) begin
        if (lo_vld && lo_rdy) begin
            real v;
            integer j;
            j = int'(lo_data[38:32]);
            v = real'($signed(lo_data[31:0])) * fsc[j];
            if (j == 0 || v > best) begin best = v; bj = j; end
            if (lo_data[39]) begin
                t_out[nlo] = cyc;
                if (bj == gcls[nlo]) ncls_ok = ncls_ok + 1;
                else $display("CLASS MISMATCH image %0d: %0d exp %0d", nlo, bj, gcls[nlo]);
                if (bj == glab[nlo]) nacc = nacc + 1;
                nlo = nlo + 1;
`ifdef RD_VSAIF
                if (nlo == vsaif_k + 1) begin $set_toggle_region(tb_chip.dut); $toggle_start; vsaif_c0 = cyc; end
                if (nlo == vsaif_k + vsaif_n + 1) begin
                    $toggle_stop;
                    $toggle_report(vsaif_fn, 1.0e-12, "tb_chip.dut");
                    $display("CHIP_VSAIF %0s images %0d .. %0d cycles %0d .. %0d (%0d, %0.1f per image) class equal %0d of %0d, err %b", vsaif_fn,
                             vsaif_k, vsaif_k + vsaif_n, vsaif_c0, cyc, cyc - vsaif_c0, real'(cyc - vsaif_c0) / vsaif_n, ncls_ok, nlo, err);
                end
`endif
            end
        end
        if (nlo + ip != last_prog) begin last_prog = nlo + ip; idle = 0; end else idle = idle + 1;
        if (nlo == images || idle == 400000) begin
            integer h;
            real ss;
            h = images / 2;
            ss = (nlo == images && images > h + 1) ? real'(t_out[images - 1] - t_out[h]) / (images - 1 - h) : 0.0;
            $display("CHIP_TB images %0d of %0d out, class equal %0d, label accuracy %0d / %0d, err %b%s", nlo, images, ncls_ok, nacc, nlo, err,
                     idle == 400000 ? " WATCHDOG (no logit for 400000 cycles)" : "");
            for (int i = 0; i < nlo; i++)
                $display("IMG %0d in %0d out %0d latency %0d interval %0d", i, t_in[i], t_out[i], t_out[i] - t_in[i], i > 0 ? t_out[i] - t_out[i - 1] : 0);
            $display("CYC steady-state interval %0.1f cycles per image (output, images %0d .. %0d), first latency %0d, total %0d cycles", ss, h, images - 1,
                     nlo > 0 ? t_out[0] - t_in[0] : -1, cyc - t0);
            $display("CHIP_TB %s", (nlo == images && ncls_ok == images && !err) ? "PASS" : "FAIL");
            $finish;
        end
    end
endmodule

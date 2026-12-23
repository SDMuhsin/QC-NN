// tb_eng: whole-layer bench of the layer engine eng_i8 (b6.c1 / b6.sc / b6.c2) on the vectors of export_eng.py (+dir=DIR).
// Plays the host: streams the program image (pg.mem) beat by beat, then the input stream (in.mem, window words of all images back to back) and, for KIND 2,
// the residual stream (rs.mem), both as fast as the engine accepts them, and takes the output streams ob / or with a ready that is low with probability
// +bp=PERCENT (default 0).  Every output word of every image is compared with the golden word (outb.mem / outr.mem) in order, over its full width (64 b of ob, 152 b of or); PASS = 0 mismatches, every
// expected word seen, no extra word, `err` low.  Reports the image-to-image interval (first pixel start of image i + 1 minus image i), the stall cycles by
// cause (chain ready but no start: window not ready / pixel bank busy; lane stage waiting for the residual / for output room; PE carry waits) and the
// all-idle cycles of the PE chain per pixel.
module tb_eng #(
    parameter int KIND = 2, parameter int NPE = 27, parameter int K = 3, parameter int S = 1, parameter int W = 4, parameter int H = 4,
    parameter int NB = 16, parameter int NL = 3, parameter int DH = 2, parameter int NBK = 3,
    parameter int MAXPG = 1 << 18, parameter int MAXIN = 1 << 18, parameter int MAXO = 1 << 16
);
    localparam int NPIX = (H / S) * (W / S);
    logic clk = 1'b0, rst_n = 1'b0;
    always #5 clk = ~clk;

    logic        pg_vld = 1'b0, pg_rdy, run, in_vld, in_rdy, rs_vld, rs_rdy, ob_vld, or_vld, ob_rdy, or_rdy, err;
    logic [31:0] pg_data = '0;
    logic [63:0] in_data, ob_data;
    logic [151:0] rs_data, or_data;
    eng_i8 #(.KIND(KIND), .NPE(NPE), .K(K), .S(S), .W(W), .H(H), .NB(NB), .NL(NL), .DH(DH), .NBK(NBK)) dut (.*);

    logic [31:0]  pgm [0:MAXPG-1];
    logic [63:0]  inm [0:MAXIN-1];
    logic [151:0] rsm [0:MAXIN-1];
    logic [63:0]  obm [0:MAXO-1];
    logic [151:0] orm [0:MAXO-1];
    integer images, npix_img, n_in, n_rs, n_ob, n_or, n_pg, bp;
    integer ip, rp, oi_b, oi_r, mism, cyc, extra;
    logic   trace;
    string dir;

    // ---- host: program, input streams
    initial begin
        if (!$value$plusargs("dir=%s", dir)) $fatal(1, "+dir=DIR missing");
        if (!$value$plusargs("bp=%d", bp)) bp = 0;
        trace = $test$plusargs("trace");
        begin
            integer fm, d;
            fm = $fopen({dir, "/meta.txt"}, "r");
            d = $fscanf(fm, "%d %d %d %d %d %d %d\n", images, npix_img, n_in, n_rs, n_ob, n_or, n_pg);
            $fclose(fm);
        end
        $readmemh({dir, "/pg.mem"}, pgm);
        $readmemh({dir, "/in.mem"}, inm);
        if (KIND == 2) $readmemh({dir, "/rs.mem"}, rsm);
        if (n_ob > 0) $readmemh({dir, "/outb.mem"}, obm);
        if (n_or > 0) $readmemh({dir, "/outr.mem"}, orm);
        ip = 0; rp = 0; oi_b = 0; oi_r = 0; mism = 0; cyc = 0; extra = 0;
        repeat (4) @(posedge clk);
        rst_n <= 1'b1;
        repeat (2) @(posedge clk);
        for (int i = 0; i < n_pg; i++) begin
            pg_vld <= 1'b1; pg_data <= pgm[i];
            @(posedge clk);
            while (!pg_rdy) @(posedge clk);
        end
        pg_vld <= 1'b0;
    end
    assign in_vld  = rst_n && run && ip < n_in && in_rdy;      // win_lb contract: a word is offered only while in_rdy is high
    assign in_data = (ip < n_in) ? inm[ip] : '0;
    assign rs_vld  = rst_n && run && rp < n_rs;
    assign rs_data = (rp < n_rs) ? rsm[rp] : '0;
    always @(posedge clk) begin
        cyc <= cyc + 1;
        if (in_vld && in_rdy) ip <= ip + 1;
        if (rs_vld && rs_rdy) rp <= rp + 1;
    end
    always @(posedge clk) begin
        ob_rdy <= ($urandom_range(99) >= bp);
        or_rdy <= ($urandom_range(99) >= bp);
    end

    // ---- checker
    always @(posedge clk) begin
        if (ob_vld && ob_rdy) begin
            if (oi_b >= n_ob) extra = extra + 1;
            else if (ob_data !== obm[oi_b]) begin
                mism = mism + 1;
                if (mism < 10) $display("MISMATCH ob word %0d: %h exp %h", oi_b, ob_data, obm[oi_b]);
            end
            oi_b = oi_b + 1;
        end
        if (or_vld && or_rdy) begin
            if (oi_r >= n_or) extra = extra + 1;
            else if (or_data !== orm[oi_r]) begin
                mism = mism + 1;
                if (mism < 10) $display("MISMATCH or word %0d: %h exp %h", oi_r, or_data, orm[oi_r]);
            end
            oi_r = oi_r + 1;
        end
    end

    // ---- statistics: first pixel start of every image, stall causes
    integer pixn = 0, t_img [0:63], t_first = 0, t_last = 0;
    integer win_wait = 0, bank_wait = 0, res_wait = 0, out_wait = 0, carry_wait = 0, slot_wait = 0, idle_cyc = 0;
    always @(posedge clk) if (dut.acc_start) begin
        if (pixn % NPIX == 0 && pixn / NPIX < 64) t_img[pixn / NPIX] = cyc;
        if (pixn == 0) t_first = cyc;
        pixn <= pixn + 1;
    end
    always @(posedge clk) begin
        logic all_idle;
        all_idle = 1'b1;
        for (int p = 0; p < NPE; p++) all_idle &= dut.u_chain.rdy[p];
        if (pixn > 0) begin
            if (dut.ready && dut.run && !dut.acc_start) begin
                if (!dut.pix_rdy) win_wait <= win_wait + 1;
                else if (!dut.nb_free) bank_wait <= bank_wait + 1;
            end
            if (!dut.u_lane.act && dut.u_lane.full[dut.u_lane.lb] && !dut.u_lane.res_ok) res_wait <= res_wait + 1;
            if (dut.u_lane.act && dut.u_lane.s == '0 && !dut.u_lane.can_issue) out_wait <= out_wait + 1;
            if (all_idle) idle_cyc <= idle_cyc + 1;
        end
    end

    // ---- per-pixel trace (+trace): cycle of the pixel start, of the chain going idle again, of the pixel RAM bank becoming full, of the lane stage starting
    // and finishing the pixel; printed as `PIX k start idle full lane_start lane_done input_words_taken` (cycles; pixels in raster order, images back to back)
    localparam int MAXPIX = 4096;
    integer t_ip [0:MAXPIX-1], t_st [0:MAXPIX-1], t_id [0:MAXPIX-1], t_fu [0:MAXPIX-1], t_ls [0:MAXPIX-1], t_ld [0:MAXPIX-1];
    integer n_id = 0, n_fu = 0, n_ls = 0, n_ld = 0;
    logic   chain_busy = 1'b0, all_rdy;
    logic [NBK-1:0] full_q = '0;
    always_comb begin
        all_rdy = 1'b1;
        for (int p = 0; p < NPE; p++) all_rdy &= dut.u_chain.rdy[p];
    end
    always @(posedge clk) begin
        if (dut.acc_start && pixn < MAXPIX) begin t_st[pixn] = cyc; t_ip[pixn] = ip; end
        if (chain_busy && all_rdy) begin chain_busy <= 1'b0; if (n_id < MAXPIX) t_id[n_id] = cyc; n_id = n_id + 1; end
        else if (!all_rdy) chain_busy <= 1'b1;
        full_q <= dut.full;
        for (int b = 0; b < NBK; b++) if (dut.full[b] && !full_q[b]) begin if (n_fu < MAXPIX) t_fu[n_fu] = cyc; n_fu = n_fu + 1; end
        if (dut.u_lane.start_pix) begin if (n_ls < MAXPIX) t_ls[n_ls] = cyc; n_ls = n_ls + 1; end
        if (dut.lane_done)        begin if (n_ld < MAXPIX) t_ld[n_ld] = cyc; n_ld = n_ld + 1; end
    end

    for (genvar p = 0; p < NPE; p++) begin : g_cw
        always @(posedge clk) if (dut.u_chain.g_pe[p].u_pe.u_seq.busy && dut.u_chain.g_pe[p].u_pe.u_seq.wait_c) carry_wait = carry_wait + 1;
        always @(posedge clk) if (dut.u_chain.g_pe[p].u_pe.u_seq.busy && dut.u_chain.g_pe[p].u_pe.u_seq.need && !dut.u_chain.g_pe[p].u_pe.u_seq.room) slot_wait = slot_wait + 1;
    end

    // ---- end of run
    integer idle_run = 0, last_prog = 0;
    logic finished = 1'b0;
    always @(posedge clk) begin
        if (!finished && n_pg > 0 && oi_b >= n_ob && oi_r >= n_or && (n_ob + n_or) > 0) begin
            finished = 1'b1;
            t_last = cyc;
            repeat (60) @(posedge clk);
            $display("ENG_TB kind %0d npe %0d nl %0d images %0d pixels %0d: out words ob %0d of %0d or %0d of %0d, extra %0d, mismatches %0d, err %b", KIND, NPE, NL,
                     images, pixn, oi_b, n_ob, oi_r, n_or, extra, mism, err);
            for (int i = 1; i < images; i++) $display("IMG %0d first pixel start %0d interval to image %0d: %0d cycles", i - 1, t_img[i-1], i - 1, t_img[i] - t_img[i-1]);
            $display("CYC total %0d cycles from the first pixel start to the last output word, %0d images, %0.1f cycles per image (all images incl. fill)", t_last - t_first,
                     images, real'(t_last - t_first) / images);
            $display("STALL chain ready without start: window not ready %0d, pixel bank busy %0d; lane stage: waiting residual %0d, output room %0d; PE carry waits %0d, group-slot waits %0d; all-PE idle cycles per pixel %0.2f",
                     win_wait, bank_wait, res_wait, out_wait, carry_wait, slot_wait, real'(idle_cyc) / pixn);
            if (trace) for (int k = 0; k < pixn && k < MAXPIX; k++) $display("PIX %0d %0d %0d %0d %0d %0d %0d", k, t_st[k], t_id[k], t_fu[k], t_ls[k], t_ld[k], t_ip[k]);
            $display("ENG_TB %s", (mism == 0 && extra == 0 && !err && pixn == images * NPIX && oi_b == n_ob && oi_r == n_or) ? "PASS" : "FAIL");
            $finish;
        end
        if (oi_b + oi_r != last_prog) begin last_prog = oi_b + oi_r; idle_run = 0; end
        else idle_run = idle_run + 1;
        if (idle_run == 300000) begin
            $display("ENG_TB watchdog: no output word for %0d cycles (pixels started %0d, words ob %0d or %0d) FAIL", idle_run, pixn, oi_b, oi_r);
            $finish;
        end
    end
endmodule

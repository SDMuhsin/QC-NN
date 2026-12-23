// tb_bin: whole-layer bench of the binary layer engine eng_bin on the vectors of export_bin.py (+dir=DIR).
// Plays the host: streams the program image (pg.mem), then the input stream (in.mem, window slices of all images back to back) and, for a layer with a residual input, the
// residual stream of every PE (rs<p>.mem), as fast as the engine accepts them, and takes the output streams (ob, or<p>) with a ready that is low with probability +bp=PERCENT
// (default 0).  Every output word of every image is compared with the golden word in order over its full width (32 b of ob, 136 b of or); PASS = 0 mismatches, every expected word
// seen, no extra word, `err` low.  Reports the image-to-image interval (first pixel start of image i + 1 minus image i) and the cycles pixel starts were held back, by cause.
module tb_bin #(
    parameter int NPE = 5, parameter int K = 3, parameter int S = 1, parameter int W = 32, parameter int H = 32, parameter int NB = 2, parameter int COUT = 64,
    parameter int NL = 4, parameter int DH = 2, parameter int DG = 16, parameter int NOB = 2, parameter int PXT = 1, parameter int GWK = 4,
    parameter bit HAS_RES = 1'b0, parameter bit HAS_Y = 1'b0, parameter bit HAS_B = 1'b0, parameter int OMODE = 0, parameter int RMODE = 0,
    parameter int MAXPG = 1 << 20, parameter int MAXIN = 1 << 18, parameter int MAXRS = 1 << 17, parameter int MAXO = 1 << 17
);
    localparam int NPIX = (H / S) * (W / S);
    localparam int RW = 17;
    logic clk = 1'b0, rst_n = 1'b0;
    always #5 clk = ~clk;

    logic        pg_vld = 1'b0, pg_rdy, run, in_vld, in_rdy, ob_vld, ob_rdy, err;
    logic [31:0] pg_data = '0, in_data, ob_data;
    logic        rs_vld [NPE], rs_rdy [NPE], or_vld [NPE], or_rdy [NPE];
    logic [8*RW-1:0] rs_data [NPE], or_data [NPE];
    eng_bin #(.NPE(NPE), .K(K), .S(S), .W(W), .H(H), .NB(NB), .COUT(COUT), .NL(NL), .DH(DH), .DG(DG), .NOB(NOB), .PXT(PXT), .GWK(GWK),
              .HAS_RES(HAS_RES), .HAS_Y(HAS_Y), .HAS_B(HAS_B), .OMODE(OMODE), .RMODE(RMODE)) dut (.*);

    logic [31:0]     pgm [0:MAXPG-1];
    logic [31:0]     inm [0:MAXIN-1];
    logic [8*RW-1:0] rsm [0:NPE*MAXRS-1];
    logic [8*RW-1:0] orm [0:NPE*MAXRS-1];
    logic [31:0]     obm [0:MAXO-1];
    integer images, npix_img, n_in, n_ob, n_pg, bp;
    integer n_rs [NPE], n_or [NPE], rp [NPE], oi_r [NPE];
    integer ip, oi_b, mism, cyc, extra;
    logic   trace;
    string dir;

    function automatic string fn(string base, int p);
        return $sformatf("%s/%s%0d.mem", dir, base, p);
    endfunction

    // ---- host: program, input streams
    initial begin
        if (!$value$plusargs("dir=%s", dir)) $fatal(1, "+dir=DIR missing");
        if (!$value$plusargs("bp=%d", bp)) bp = 0;
        trace = $test$plusargs("trace");
        begin
            integer fm, d;
            fm = $fopen({dir, "/meta.txt"}, "r");
            d = $fscanf(fm, "%d %d %d %d %d\n", images, npix_img, n_in, n_ob, n_pg);
            $fclose(fm);
            fm = $fopen({dir, "/cnt.txt"}, "r");
            for (int p = 0; p < NPE; p++) d = $fscanf(fm, "%d %d\n", n_rs[p], n_or[p]);
            $fclose(fm);
        end
        $readmemh({dir, "/pg.mem"}, pgm);
        $readmemh({dir, "/in.mem"}, inm);
        for (int p = 0; p < NPE; p++) begin
            if (HAS_RES) $readmemh(fn("rs", p), rsm, p * MAXRS, (p + 1) * MAXRS - 1);
            if (HAS_Y) $readmemh(fn("or", p), orm, p * MAXRS, (p + 1) * MAXRS - 1);
            rp[p] = 0; oi_r[p] = 0;
        end
        if (n_ob > 0) $readmemh({dir, "/outb.mem"}, obm);
        ip = 0; oi_b = 0; mism = 0; cyc = 0; extra = 0;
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
    for (genvar p = 0; p < NPE; p++) begin : g_p
        assign rs_vld[p]  = rst_n && run && rp[p] < n_rs[p];
        assign rs_data[p] = (rp[p] < n_rs[p]) ? rsm[p * MAXRS + rp[p]] : '0;
        always @(posedge clk) begin
            if (rs_vld[p] && rs_rdy[p]) rp[p] <= rp[p] + 1;
            or_rdy[p] <= ($urandom_range(99) >= bp);
        end
    end
    always @(posedge clk) begin
        cyc <= cyc + 1;
        if (in_vld && in_rdy) ip <= ip + 1;
        ob_rdy <= ($urandom_range(99) >= bp);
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
        for (int p = 0; p < NPE; p++)
            if (or_vld[p] && or_rdy[p]) begin
                if (oi_r[p] >= n_or[p]) extra = extra + 1;
                else if (or_data[p] !== orm[p * MAXRS + oi_r[p]]) begin
                    mism = mism + 1;
                    if (mism < 10) $display("MISMATCH or pe %0d word %0d: %h exp %h", p, oi_r[p], or_data[p], orm[p * MAXRS + oi_r[p]]);
                end
                oi_r[p] = oi_r[p] + 1;
            end
    end

    // ---- statistics: first pixel start of every image, cycles a pixel start was held back (PEs free, window ready) by cause
    integer pixn = 0, t_img [0:255], t_first = 0, t_last = 0;
    integer win_wait = 0, bank_wait = 0, ok_wait = 0, res_wait = 0, out_wait = 0;
    always @(posedge clk) if (dut.start) begin
        if (pixn % NPIX == 0 && pixn / NPIX < 256) t_img[pixn / NPIX] = cyc;
        if (pixn == 0) t_first = cyc;
        pixn <= pixn + 1;
    end
    wire held = pixn > 0 && dut.run && dut.wc == '0 && !dut.start;
    always @(posedge clk) if (held) begin
        if (!dut.pix_rdy) win_wait <= win_wait + 1;
        else if (!dut.bank_ok) bank_wait <= bank_wait + 1;
        else if (!dut.all_ok) ok_wait <= ok_wait + 1;
    end
    for (genvar p = 0; p < NPE; p++) begin : g_st
        if (HAS_RES) begin : g_r
            always @(posedge clk) if (held && dut.pix_rdy && dut.bank_ok && !dut.ok_s[p]) begin
                if (!dut.g_bl[p].g_r.u_bl.res_ok) res_wait <= res_wait + 1;
                else out_wait <= out_wait + 1;
            end
        end else begin : g_nr
            always @(posedge clk) if (held && dut.pix_rdy && dut.bank_ok && !dut.ok_s[p]) out_wait <= out_wait + 1;
        end
    end

    // ---- end of run
    integer idle_run = 0, last_prog = 0, done_r;
    logic finished = 1'b0;
    always @(posedge clk) begin
        done_r = (oi_b >= n_ob);
        for (int p = 0; p < NPE; p++) done_r &= (oi_r[p] >= n_or[p]);
        if (!finished && n_pg > 0 && done_r && pixn > 0) begin
            integer tot_or, tot_exp;
            finished = 1'b1;
            t_last = cyc;
            repeat (80) @(posedge clk);
            tot_or = 0; tot_exp = 0;
            for (int p = 0; p < NPE; p++) begin tot_or += oi_r[p]; tot_exp += n_or[p]; end
            $display("BIN_TB npe %0d nl %0d images %0d pixels %0d: out words ob %0d of %0d or %0d of %0d, extra %0d, mismatches %0d, err %b", NPE, NL,
                     images, pixn, oi_b, n_ob, tot_or, tot_exp, extra, mism, err);
            for (int i = 1; i < images; i++) $display("IMG %0d first pixel start %0d interval to image %0d: %0d cycles", i - 1, t_img[i-1], i - 1, t_img[i] - t_img[i-1]);
            $display("CYC total %0d cycles from the first pixel start to the last output word, %0d images, %0.1f cycles per image (all images incl. fill)", t_last - t_first,
                     images, real'(t_last - t_first) / images);
            $display("STALL pixel start held back (PEs free): window not ready %0d, map bank %0d; consumer room %0d (residual %0d, output fifo %0d)",
                     win_wait, bank_wait, ok_wait, res_wait, out_wait);
            $display("BIN_TB %s", (mism == 0 && extra == 0 && !err && pixn == images * NPIX && oi_b == n_ob && tot_or == tot_exp) ? "PASS" : "FAIL");
            $finish;
        end
        begin
            integer prog_n;
            prog_n = oi_b;
            for (int p = 0; p < NPE; p++) prog_n += oi_r[p];
            if (prog_n != last_prog) begin last_prog = prog_n; idle_run = 0; end
            else idle_run = idle_run + 1;
        end
        if (idle_run == 300000) begin
            $display("BIN_TB watchdog: no output word for %0d cycles (pixels started %0d, ob %0d) FAIL", idle_run, pixn, oi_b);
            $finish;
        end
    end
endmodule

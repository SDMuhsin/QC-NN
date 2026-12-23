// tb_hm: whole-layer bench of the head stage eng_hm (b6.hm) on the vectors of export_bin.py (+dir=DIR): plays the host (program image, then the group stream of the previous block as
// fast as the engine accepts it), takes the plane-pair words with a ready that is low with probability +bp=PERCENT (default 0) and compares every word of every image with the golden
// word over its full 64 b.  Prints the same BIN_TB / IMG / CYC lines as tb_bin (the interval is measured from the first input word of an image).
module tb_hm #(
    parameter int NG = 32, parameter int NL = 8, parameter int DH = 2,
    parameter int MAXPG = 1 << 18, parameter int MAXIN = 1 << 17, parameter int MAXO = 1 << 17
);
    localparam int RW = 17;
    logic clk = 1'b0, rst_n = 1'b0;
    always #5 clk = ~clk;
    logic        pg_vld = 1'b0, pg_rdy, run, in_vld, in_rdy, ob_vld, ob_rdy, err;
    logic [31:0] pg_data = '0;
    logic [8*RW-1:0] in_data;
    logic [63:0] ob_data;
    eng_hm #(.NG(NG), .NL(NL), .DH(DH)) dut (.*);

    logic [31:0]     pgm [0:MAXPG-1];
    logic [8*RW-1:0] inm [0:MAXIN-1];
    logic [63:0]     obm [0:MAXO-1];
    integer images, npix_img, n_in, n_ob, n_pg, bp, ip, oi, mism, cyc, extra;
    string dir;

    initial begin
        if (!$value$plusargs("dir=%s", dir)) $fatal(1, "+dir=DIR missing");
        if (!$value$plusargs("bp=%d", bp)) bp = 0;
        begin
            integer fm, d;
            fm = $fopen({dir, "/meta.txt"}, "r");
            d = $fscanf(fm, "%d %d %d %d %d\n", images, npix_img, n_in, n_ob, n_pg);
            $fclose(fm);
        end
        $readmemh({dir, "/pg.mem"}, pgm);
        $readmemh({dir, "/in.mem"}, inm);
        $readmemh({dir, "/outb.mem"}, obm);
        ip = 0; oi = 0; mism = 0; cyc = 0; extra = 0;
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
    assign in_vld  = rst_n && run && ip < n_in;
    assign in_data = (ip < n_in) ? inm[ip] : '0;
    integer t_img [0:255], t_first = -1, t_last = 0;
    logic finished = 1'b0;
    always @(posedge clk) begin
        cyc <= cyc + 1;
        ob_rdy <= ($urandom_range(99) >= bp);
        if (in_vld && in_rdy) begin
            if (ip % (npix_img * NG) == 0) begin t_img[ip / (npix_img * NG)] = cyc; if (t_first < 0) t_first = cyc; end
            ip <= ip + 1;
        end
        if (ob_vld && ob_rdy) begin
            if (oi >= n_ob) extra = extra + 1;
            else if (ob_data !== obm[oi]) begin
                mism = mism + 1;
                if (mism < 10) $display("MISMATCH ob word %0d: %h exp %h", oi, ob_data, obm[oi]);
            end
            oi = oi + 1;
        end
        if (!finished && n_pg > 0 && oi >= n_ob && n_ob > 0) begin
            finished = 1'b1;
            t_last = cyc;
            repeat (60) @(posedge clk);
            $display("BIN_TB hm nl %0d images %0d: out words ob %0d of %0d, extra %0d, mismatches %0d, err %b", NL, images, oi, n_ob, extra, mism, err);
            for (int i = 1; i < images; i++) $display("IMG %0d first pixel start %0d interval to image %0d: %0d cycles", i - 1, t_img[i-1], i - 1, t_img[i] - t_img[i-1]);
            $display("CYC total %0d cycles from the first input word to the last output word, %0d images, %0.1f cycles per image (all images incl. fill)", t_last - t_first,
                     images, real'(t_last - t_first) / images);
            $display("BIN_TB %s", (mism == 0 && extra == 0 && !err && oi == n_ob) ? "PASS" : "FAIL");
            $finish;
        end
        if (cyc > 4000000) begin
            $display("BIN_TB watchdog: %0d of %0d output words after %0d cycles FAIL", oi, n_ob, cyc);
            $finish;
        end
    end
endmodule

// Self-check bench of qf_seq.  The DUT is one qf_seq, only its ports are used; the bench plays the top around it:
// loads the layer table, pulses go, returns wr_last and head_busy as the vectors draw them, disturbs it with go
// pulses / table writes while busy and resets, and checks every cycle against the records of
// fp16acc.compile.schedule (vectors of gen_seq.py, format there).
// Netlist mode (QBT_GLS; qc18bacc/fpga/run.sh blocksim): the DUT is the routed netlist module qf_seq as is (no
// parameters; Vivado writes the packed output rd_word as three 8-b ports \rd_word[2] , \rd_word[1] , \rd_word[0] ,
// connected by name; the other port widths are checked); WR_LAT and GO_WAIT for the checks are then those of the
// vector header.  RTL mode: WR_LAT from qf_mem_pkg, GO_WAIT the bench parameter (given to the DUT); vectors with
// another header are refused.  No timescale of its own; the first input change comes T0 = 10 time units after start.
//   +cfg        prints "QF_SEQ_CFG wr_lat <WR_LAT> go_wait <GO_WAIT>" and stops (the run script passes these to
//               gen_seq.py and compares them with the header of pre-made vectors)
//   +vec=<f>    runs the vector file <f> (seq.txt)
// Checks, cycle by cycle (outputs seen after each clock edge, inputs set before the next one):
//   - before go and between images: idle = 1, every enable (pe_valid, pe_first, rd_en, pe_capture, pe_shift, ln_vld,
//     rs_en) and head_start 0; after a reset (from the cycle after the first reset edge on) the same;
//   - go (only while idle = 1) in cycle t0: idle = 0 from t0 + 1 until the cycle in which head_busy is first back at
//     0 (cycle v), idle = 1 in v + 1;
//   - the first command of pass 0 in [t0 + GO_WAIT, t0 + GO_WAIT + 8]; within a pass the cycles are consecutive and
//     equal to the records: every enable bit always, the chunk fields under pe_valid, ln_tag / ln_relu / p_addr under
//     ln_vld, rs_* under rs_en (!==: an X fails);
//   - wr_last d cycles after the tag.last command (cycle t; the real pulse); the vectors add pulses that must be
//     ignored: before the tag.last command, in its cycle, a second one after the real pulse, one in the first cycles
//     of a pass; the first command of the next pass, or head_start
//     after the last pass, in [lo, lo + 8], lo = max(t + WR_LAT, F + 1), F = the flush group's last cycle; every
//     enable 0 in between;
//   - exactly one head_start per image (a 1-cycle pulse), none elsewhere.
// Lines "QF_SEQ_STAT ..." (start / barrier lengths, cycles go -> head_start); last line
// "QF_SEQ_TB [GLS ]vectors <cycles> checks <M> err <E> PASS|FAIL"; exit non-zero on FAIL (also with zero checks,
// with a malformed or truncated vector file: the header's line count is checked, and on a protocol timeout).
module tb_qf_seq;
    import qf_mem_pkg::WR_LAT;
    parameter int GO_WAIT = 16;
    localparam int T0 = 10;
    localparam int NF = 29;                         // fields of a record (textio.SCHED_FIELDS)
    // field indices of a record
    localparam int F_KIND = 0, F_PAS = 1, F_PE_VALID = 3, F_PE_FIRST = 4, F_RD_EN = 5, F_RD_MAP = 6, F_RD_WORD = 7,
                   F_RD_RMASK = 10, F_RD_TILE = 13, F_RD_HL = 14, F_W_ADDR = 15, F_PE_CAPTURE = 16, F_PE_SHIFT = 17,
                   F_LN_VLD = 18, F_TAG_LAST = 19, F_TAG_MAP = 20, F_TAG_WORD = 21, F_TAG_COL = 22, F_LN_RELU = 23,
                   F_P_ADDR = 24, F_RS_EN = 25, F_RS_MAP = 26, F_RS_WORD = 27, F_RS_COL = 28;
    localparam int K_CYCLE = 0, K_BARRIER = 1, K_HEAD = 2;
`ifdef QBT_GLS
    localparam string MODE = "GLS ";
`else
    localparam string MODE = "";
`endif

    logic        clk = 0, rst_n, lt_we, go, wr_last, head_busy;
    logic [4:0]  lt_addr;
    logic [48:0] lt_data;
    logic        idle, pe_valid, pe_first, rd_en, rd_tile, pe_capture, pe_shift, ln_vld, ln_relu, rs_en, head_start;
    logic [1:0]  rd_map, rd_hl, rs_map;
    logic [2:0][7:0] rd_word;
    logic [2:0]  rd_rmask;
    logic [14:0] w_addr;
    logic [15:0] ln_tag;
    logic [9:0]  p_addr;
    logic [7:0]  rs_word;
    logic [4:0]  rs_col;

`ifdef QBT_GLS
    qf_seq dut (.clk, .rst_n, .lt_we, .lt_addr, .lt_data, .go, .idle, .pe_valid, .pe_first, .rd_en, .rd_map,
                .\rd_word[2] (rd_word[2]), .\rd_word[1] (rd_word[1]), .\rd_word[0] (rd_word[0]), .rd_rmask, .rd_tile,
                .rd_hl, .w_addr, .pe_capture, .pe_shift, .ln_vld, .ln_tag, .ln_relu, .p_addr, .rs_en, .rs_map, .rs_word,
                .rs_col, .wr_last, .head_start, .head_busy);
`else
    qf_seq #(.GO_WAIT(GO_WAIT))
        dut (.clk, .rst_n, .lt_we, .lt_addr, .lt_data, .go, .idle, .pe_valid, .pe_first, .rd_en, .rd_map, .rd_word,
             .rd_rmask, .rd_tile, .rd_hl, .w_addr, .pe_capture, .pe_shift, .ln_vld, .ln_tag, .ln_relu, .p_addr, .rs_en,
             .rs_map, .rs_word, .rs_col, .wr_last, .head_start, .head_busy);
`endif

    int fd, nlines, nread, cyc, nchk, nerr, wr_lat, go_wait;
    string line;
    // statistics
    int n_img, n_pass, n_rec, st_min = 1 << 30, st_max = -1, bar_min = 1 << 30, bar_max = -1, gh_min = 1 << 30,
        gh_max = -1;

    // the current run
    int nwr, nimg, ndist, rst_pass, rst_rec, rst_len, nrec;
    int rec[];                                      // nrec x NF
    int gap[], hrise[], hlen[], goedge[], npass[];
    int dly[][32], xa[][32], xb[][32], xc[][32], xe[][32];       // per pass: delay, extra wr_last pulses (gen_seq.py)
    int d_img[], d_off[], d_go[], d_we[], d_addr[];
    logic [48:0] d_data[];

    // ---- vector file
    task automatic fail_now(input string msg);
        $display("QF_SEQ_TB ERROR %s (cycle %0d)", msg, cyc);
        $display("QF_SEQ_TB %svectors %0d checks %0d err %0d FAIL", MODE, cyc, nchk, nerr + 1);
        $fatal(1, "QF_SEQ_TB FAIL");
    endtask

    task automatic get_line();
        if ($fgets(line, fd) == 0) fail_now($sformatf("vector file short: %0d lines read of %0d", nread, nlines));
        nread++;
    endtask

    task automatic read_run();
        string kw;
        int a;
        logic [48:0] v;
        get_line();
        if ($sscanf(line, "%s %d %d %d %d %d %d %d", kw, nwr, nimg, ndist, rst_pass, rst_rec, rst_len, nrec) != 8 ||
            kw != "run" || nimg < 1 || nrec < 1)
            fail_now($sformatf("malformed run line %0d", nread));
        rec = new[nrec * NF];
        gap = new[nimg]; hrise = new[nimg]; hlen = new[nimg]; goedge = new[nimg]; npass = new[nimg];
        dly = new[nimg]; xa = new[nimg]; xb = new[nimg]; xc = new[nimg]; xe = new[nimg];
        d_img = new[ndist]; d_off = new[ndist]; d_go = new[ndist]; d_we = new[ndist]; d_addr = new[ndist];
        d_data = new[ndist];
        // table writes: one per cycle, while idle
        for (int i = 0; i < nwr; i++) begin : wr
            get_line();
            if ($sscanf(line, "%d %h", a, v) != 2 || a < 0 || a > 31)
                fail_now($sformatf("malformed table write, line %0d", nread));
            lt_we = 1; lt_addr = 5'(a); lt_data = v;
            idle_cycle();
        end
        lt_we = 0;
        for (int i = 0; i < nimg; i++) begin : img
            get_line();
            if ($sscanf(line, "%d %d %d %d %d", gap[i], hrise[i], hlen[i], goedge[i], npass[i]) != 5 ||
                npass[i] < 1 || npass[i] > 32)
                fail_now($sformatf("malformed image line %0d", nread));
            for (int p = 0; p < npass[i]; p++) begin : d
                get_line();
                if ($sscanf(line, "%d %d %d %d %d", dly[i][p], xa[i][p], xb[i][p], xc[i][p], xe[i][p]) != 5)
                    fail_now($sformatf("malformed delay, line %0d", nread));
            end
        end
        for (int i = 0; i < ndist; i++) begin : disturb
            get_line();
            if ($sscanf(line, "%d %d %d %d %d %h", d_img[i], d_off[i], d_go[i], d_we[i], d_addr[i], d_data[i]) != 6)
                fail_now($sformatf("malformed disturbance, line %0d", nread));
        end
        for (int i = 0; i < nrec; i++) begin : r
            int j;
            get_line();
            j = i * NF;
            if ($sscanf(line, "%d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d",
                        rec[j], rec[j+1], rec[j+2], rec[j+3], rec[j+4], rec[j+5], rec[j+6], rec[j+7], rec[j+8],
                        rec[j+9], rec[j+10], rec[j+11], rec[j+12], rec[j+13], rec[j+14], rec[j+15], rec[j+16],
                        rec[j+17], rec[j+18], rec[j+19], rec[j+20], rec[j+21], rec[j+22], rec[j+23], rec[j+24],
                        rec[j+25], rec[j+26], rec[j+27], rec[j+28]) != NF)
                fail_now($sformatf("malformed record, line %0d", nread));
        end
    endtask

    // ---- clock and checks
    task automatic tick();
        #5 clk = 1;
        #1;
        #4 clk = 0;
        cyc++;
    endtask

    function automatic logic [7:0] enables();
        return {pe_valid, pe_first, rd_en, pe_capture, pe_shift, ln_vld, rs_en, head_start};
    endfunction

    task automatic chk(input string what, input logic [15:0] got, input int exp);
        nchk++;
        if ({16'd0, got} !== exp) begin : bad
            nerr++;
            if (nerr <= 12) $display("MISMATCH cycle %0d %s %h exp %h", cyc, what, got, 16'(exp));
        end
    endtask

    // idle = 1 and every enable 0 in this cycle
    task automatic chk_quiet(input logic want_idle);
        chk("idle", 16'(idle), int'(want_idle));
        chk("enables", 16'(enables()), 0);
    endtask

    task automatic idle_cycle();
        chk_quiet(1'b1);
        tick();
    endtask

    // this cycle's outputs against record i
    task automatic chk_rec(input int i);
        int j = i * NF;
        chk("pe_valid", 16'(pe_valid), rec[j+F_PE_VALID]);
        chk("pe_first", 16'(pe_first), rec[j+F_PE_FIRST]);
        chk("rd_en", 16'(rd_en), rec[j+F_RD_EN]);
        chk("pe_capture", 16'(pe_capture), rec[j+F_PE_CAPTURE]);
        chk("pe_shift", 16'(pe_shift), rec[j+F_PE_SHIFT]);
        chk("ln_vld", 16'(ln_vld), rec[j+F_LN_VLD]);
        chk("rs_en", 16'(rs_en), rec[j+F_RS_EN]);
        chk("head_start", 16'(head_start), 0);
        chk("idle", 16'(idle), 0);
        if (rec[j+F_PE_VALID] != 0) begin : ch
            chk("rd_map", 16'(rd_map), rec[j+F_RD_MAP]);
            for (int k = 0; k < 3; k++) begin : w
                chk($sformatf("rd_word%0d", k), 16'(rd_word[k]), rec[j+F_RD_WORD+k]);
                chk($sformatf("rd_rmask%0d", k), 16'(rd_rmask[k]), rec[j+F_RD_RMASK+k]);
            end
            chk("rd_tile", 16'(rd_tile), rec[j+F_RD_TILE]);
            chk("rd_hl", 16'(rd_hl), rec[j+F_RD_HL]);
            chk("w_addr", 16'(w_addr), rec[j+F_W_ADDR]);
        end
        if (rec[j+F_LN_VLD] != 0) begin : dr
            chk("ln_tag", ln_tag, rec[j+F_TAG_LAST] << 15 | rec[j+F_TAG_MAP] << 13 | rec[j+F_TAG_WORD] << 5 |
                rec[j+F_TAG_COL]);
            chk("ln_relu", 16'(ln_relu), rec[j+F_LN_RELU]);
            chk("p_addr", 16'(p_addr), rec[j+F_P_ADDR]);
        end
        if (rec[j+F_RS_EN] != 0) begin : rs
            chk("rs_map", 16'(rs_map), rec[j+F_RS_MAP]);
            chk("rs_word", 16'(rs_word), rec[j+F_RS_WORD]);
            chk("rs_col", 16'(rs_col), rec[j+F_RS_COL]);
        end
    endtask

    // ---- one image: go .. idle again (abort: stop with a reset at cycle rst_rec of pass rst_pass)
    task automatic image(input int m, input bit abort);
        int t0, n, k = 0, p = 0, pc = 0, lo, hi, tw = -1, tp = 0, fo = -1, u = -1, v = -1;
        bit xp;
        bit run = 0, head = 0;
        for (int i = 0; i < gap[m]; i++) idle_cycle();
        if (idle !== 1'b1) fail_now("idle = 0 where go is due");
        t0 = cyc;
        lo = t0 + go_wait;
        hi = lo + 8;
        forever begin : cycle
            n = cyc;
            go = n == t0; wr_last = 0; lt_we = 0; head_busy = 0; xp = 0;
            for (int i = 0; i < ndist; i++) begin : disturb
                if (d_img[i] == m && t0 + d_off[i] == n) begin : apply
                    go |= d_go[i] != 0;
                    if (d_we[i] != 0) begin : we
                        lt_we = 1; lt_addr = 5'(d_addr[i]); lt_data = d_data[i];
                    end
                end
            end
            if (head) begin : hd
                if (n == v + 1) begin : done
                    chk_quiet(1'b1);
                    go = 0; lt_we = 0;
                    break;
                end
                chk_quiet(1'b0);
                head_busy = n >= u + hrise[m] && n < v;
                if (n == v && goedge[m] != 0) begin : edge_dist
                    go = 1; lt_we = 1; lt_addr = 5'(rec[F_PAS]); lt_data = ~49'(0);
                end
            end else begin : body
                if (!run) begin : wait_
                    if (rec[k*NF+F_KIND] == K_BARRIER) begin : bar
                        lo = (tw + wr_lat > fo + 1) ? tw + wr_lat : fo + 1;
                        hi = lo + 8;
                        k++;
                    end
                    if (enables() != 0) begin : start
                        if (n < lo || n > hi) begin : win
                            nerr++;
                            $display("MISMATCH cycle %0d pass %0d starts outside [%0d, %0d]", n, p, lo, hi);
                        end
                        if (p == 0) begin : st
                            st_min = n - t0 < st_min ? n - t0 : st_min;
                            st_max = n - t0 > st_max ? n - t0 : st_max;
                        end else begin : br
                            bar_min = n - lo < bar_min ? n - lo : bar_min;
                            bar_max = n - lo > bar_max ? n - lo : bar_max;
                        end
                        if (rec[k*NF+F_KIND] == K_HEAD) begin : hs
                            chk("head_start", 16'(head_start), 1);
                            chk("enables", 16'(enables() & 8'hFE), 0);
                            chk("idle", 16'(idle), 0);
                            u = n;
                            v = u + hrise[m] + hlen[m];
                            head = 1;
                            gh_min = n - t0 < gh_min ? n - t0 : gh_min;
                            gh_max = n - t0 > gh_max ? n - t0 : gh_max;
                            n_img++;
                        end else begin : ps
                            run = 1;
                            pc = 0;
                        end
                    end else begin : quiet
                        if (n > hi) fail_now($sformatf("pass %0d (or head_start) not started by cycle %0d", p, hi));
                        chk_quiet(n == t0);
                    end
                end
                if (run) begin : cmd
                    chk_rec(k);
                    n_rec++;
                    if (pc == xa[m][p] || pc == xe[m][p]) xp = 1;
                    if (rec[k*NF+F_LN_VLD] != 0 && rec[k*NF+F_TAG_LAST] != 0) begin : tl
                        tw = n + dly[m][p];
                        tp = p;
                        xp |= xb[m][p] != 0;
                    end
                    if (abort && p == rst_pass && pc == rst_rec) begin : rst
                        rst_n = 0;
                        go = 0; lt_we = 0;
                        tick();
                        for (int i = 1; i < rst_len; i++) idle_cycle();
                        rst_n = 1;
                        for (int i = 0; i < 4; i++) idle_cycle();
                        break;
                    end
                    k++;
                    pc++;
                    if (rec[k*NF+F_KIND] != K_CYCLE) begin : pass_end
                        run = 0;
                        fo = n;
                        p++;
                        n_pass++;
                    end
                end
                wr_last = n == tw || xp || (tw >= 0 && xc[m][tp] != 0 && n == tw + xc[m][tp]);
            end
            tick();
        end
        go = 0; wr_last = 0; lt_we = 0; head_busy = 0;
    endtask

    initial begin : main
        string sf, kw;
        int nruns;
`ifdef QBT_GLS
        if ($bits(dut.lt_data) != 49 || $bits(dut.w_addr) != 15 || $bits(dut.ln_tag) != 16 ||
            $bits(dut.p_addr) != 10 || $bits(dut.rs_col) != 5)
            $fatal(1, "QF_SEQ_TB GLS: netlist qf_seq port widths differ from the interface");
`endif
        if ($test$plusargs("cfg")) begin : cfg
            $display("QF_SEQ_CFG wr_lat %0d go_wait %0d", WR_LAT, GO_WAIT);
            $finish;
        end else begin : vectors
            if (!$value$plusargs("vec=%s", sf)) $fatal(1, "need +vec=");
            fd = $fopen(sf, "r");
            if (fd == 0) $fatal(1, "cannot open %s", sf);
            cyc = 0; nchk = 0; nerr = 0; nread = 0;
            get_line();
            if ($sscanf(line, "%s %d %d %d %d", kw, wr_lat, go_wait, nlines, nruns) != 5 || kw != "QF_SEQ_VEC")
                fail_now("no QF_SEQ_VEC header");
`ifndef QBT_GLS
            if (wr_lat != WR_LAT || go_wait != GO_WAIT)
                fail_now($sformatf("vectors made for wr_lat %0d go_wait %0d, bench WR_LAT %0d GO_WAIT %0d", wr_lat,
                                   go_wait, WR_LAT, GO_WAIT));
`endif
            #T0;
            rst_n = 0; lt_we = 0; go = 0; wr_last = 0; head_busy = 0; lt_addr = '0; lt_data = '0;
            repeat (3) tick();
            rst_n = 1;
            for (int r = 0; r < nruns; r++) begin : run
                read_run();
                for (int i = 0; i < 3; i++) idle_cycle();
                if (rst_len > 0) image(0, 1);
                for (int m = 0; m < nimg; m++) image(m, 0);
            end
            for (int i = 0; i < 3; i++) idle_cycle();
            if (nread != nlines || $fgets(line, fd) != 0)
                fail_now($sformatf("vector file: %0d lines read, header says %0d", nread, nlines));
            $display("QF_SEQ_STAT runs %0d images %0d passes %0d records %0d start %0d..%0d barrier lo+%0d..lo+%0d go_to_head %0d..%0d",
                     nruns, n_img, n_pass, n_rec, st_min, st_max, bar_min, bar_max, gh_min, gh_max);
            $display("QF_SEQ_TB %svectors %0d checks %0d err %0d %s", MODE, cyc, nchk, nerr,
                     (nerr == 0 && nchk > 0) ? "PASS" : "FAIL");
            if (nerr != 0 || nchk == 0) $fatal(1, "QF_SEQ_TB FAIL");
            $finish;
        end
    end
endmodule

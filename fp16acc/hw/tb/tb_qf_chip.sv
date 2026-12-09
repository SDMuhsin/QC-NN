// Chip bench of qf_chip (QC ResNet-18, binary16 activations): reset, one program load, then the images one after the
// other, every port output checked cycle by cycle against the vectors of fp16acc.compile.export (formats in
// fp16acc/compile/textio.py).  Its contract with the flow (plusargs, output files, PASS lines, SAIF hook) is the
// section "Contract of the bench and the RTL-sim script (qf_chip)" of fp16acc/fpga/README.md; it is the sign-off
// gate of the chip in RTL simulation (run_tb_qf_chip.sh) and on the routed netlist (QBT_GLS).
//
// Plusargs: +prog=<prog dir> +n=<N> +dir0=<img dir> .. +dir<N-1>= +out=<dir> [+tag=<s>] [+abort=<c>] [+hback=<c>]
//           [+plain] [+vsaif=<file> under QBT_VSAIF].  Logits received for image i (its complete run):
//           <out>/logits_img<i><tag>.txt, the format of logits.txt (one signed decimal per line, class 0 first; x = never
//           received).
// Vectors, all checked before the first clock edge (a missing, short, long or malformed file is a $fatal):
//   prog/prog.txt 30 688 host writes, sel 0..4; prog/timeout.txt one positive decimal; per image img.txt 1 024 host
//   writes, sel 5; logits.txt 100 signed decimals; RTL mode also writes.txt, 76 800 core writes (map <= 2).  Every
//   address below 2^(width of its sel).  Two images with equal img.txt or equal logits.txt are refused (a lost image
//   write would be invisible); "distinct <N>" on the last line.
// Sequence (default, the same in both modes and under QBT_VSAIF; it needs N >= 3 images, because X1 / X2 use the
// data of images 1 / 2 and image 1 runs with a silent host: with N < 3 and no +plain the bench refuses to start).  A
// reset = rst_n low for 16 edges, st_idle must be 0 in the last of them, release, st_idle observed 1 within
// RST_RISE_MAX = 64 cycles (line "QF_CHIP reset <label> rise <cycles from the release>").  A run of image i = img.txt
// one write per cycle, h_go in the next cycle, collect.
//   1. power-on reset (label reset); prog.txt one write per cycle (the program is never reloaded);
//   2. with st_idle observed 1, a reset from idle (ireset);
//   3. aborted attempt X1 with the data of image 1: ABORT_C cycles after its h_go (default 20 000, +abort=<c>,
//      c >= 1) a reset (abort; conv phase).  There no logit of X1 may have been received and, in RTL mode, 0 < core
//      writes of X1 < 76 800, else FAIL ("conv-phase point not in the conv phase");
//   4. image 0, complete; F0 = cycle of its first logit - cycle of its h_go;
//   5. aborted attempt X2 with the data of image 2: F0 - HBACK cycles after its h_go (HBACK default 2 000,
//      +hback=<c>, 1 <= c < F0) a reset (habort; head phase).  There no logit of X2 may have been received and, in RTL
//      mode, all 76 800 core writes of X2 must have been observed, else FAIL ("head-phase point not in the head phase");
//   6. images 1 .. N-1, complete, back to back.
// X1 / X2 use other image data than the run that follows them, so that a chip answering with state of the aborted
// image fails.  An abort point not reached before the attempt's 100th logit is a FAIL, never a skip.  The logits and
// core writes of X1 / X2 are checked against their image's vectors up to the reset (MISMATCH lines name them "img <i>
// X1|X2"), not counted; after a release any lo_vld / cw_vld is "outside an image".
// Host contract: the host presents writes and h_go only in cycles in which the port shows st_idle = 1; after its h_go
// it presents nothing until st_idle has fallen and risen again.  Whatever is presented in a cycle in which the port
// shows st_idle = 0 (during an image, during the head, during and after a reset until st_idle rises) is ignored by
// the chip, with no effect on this or any later image.
// Checks (each failed one counted, with a MISMATCH line naming image, cycle and item; the first 10 printed; a level
// item, err or st_idle, counts once per run of consecutive bad cycles):
//   err = 0 in every cycle out of reset; st_idle 1 from its rise to the next h_go; after h_go it falls within 8
//   cycles and stays 0 until the 100th logit; exactly 100 lo_vld with lo_idx 0, 1, .. 99 in order and lo_val equal
//   to logits.txt (!==: an X fails); no lo_vld outside an image or beyond the 100th; the 100th within timeout cycles
//   of h_go; st_idle back to 1 within 64 cycles of the 100th.  RTL mode also: every dut.u_top.cw_vld cycle in order
//   against writes.txt (map, word, col, data; the line number is printed), 76 800 per image, none outside an image.
//   A timeout, an idle that never comes back, or no idle after reset ends the run at once (FAIL line, $fatal).
// Hammer (tests the "ignored" clause above; part of the default sequence): in every busy period (from the first
// st_idle 0 observed after a legal h_go, or after a reset assertion, until st_idle is observed 1 again) EXCEPT that of
// the complete run of image 1, in every cycle in which st_idle was observed 0, the bench presents for the next edge
// junk: h_we and h_go from two LFSR bits, never both 0 (00 becomes 11), i.e. a junk write alone, a junk h_go alone or
// both; sel 0..5 in turn, an address within that sel's width, data from an xorshift LFSR, new every cycle, on the
// inputs whether or not h_we is 1.  Elsewhere it presents exactly the legal stream; the monitor starts an image on
// its own legal h_go only.
// From the h_go of the complete run of image 1 to that of image 2 the host is silent apart from the legal stream, so
// that the SAIF window (the same two h_go) holds the nominal host activity and one image is checked with a silent host.
// SAIF window (QBT_VSAIF): from 1 time unit after the falling clock edge before the h_go edge of image 1 (cycle c0) to 1
// unit after the falling edge before the h_go edge of image 2 (cycle c1): N = c1 - c0 whole clock periods, no clk edge
// at either end; inside: the rising edges of cycles c0 .. c1 - 1 and the falling edge after each, 2 N clk toggles.
// Line "QF_CHIP hammer ..." gives the junk cycles in total and per pattern (write only, go only, both), then per
// hammered busy period the first junk edge minus the observed fall and the last junk edge minus the observed rise (0:
// the last cycle the port showed 0 was hit; "cut": ended by a reset).
// +plain: diagnosis only: power-on reset, program, images 0 .. N-1 once each with a silent host (no ireset, X1, X2, no
// hammer; +abort / +hback refused).  It never satisfies a gate: the last line ends in PLAIN (all checks held) or FAIL,
// the word PASS is not in it, and the exit status is non-zero.
// Cycle numbers count rising clock edges from the first one; an output is observed 1 time unit after each edge, an
// input changes 5 units before the next.  No timescale of its own: the first input change is T0 = 10 time units
// after start (after glbl's 100 ns power-on GSR at the flow's 1 us unit), the clock period is 10 units.
// Progress: every HB = 16384 clock cycles one line "TB_HEARTBEAT cycle <c> phase <reset|prog|img<i> load|run|done>
// logits <received for the current image> err <failed checks so far>", flushed at once (the simulator's output goes
// through a pipe and a routed-netlist run takes hours); it matches no gate or echo pattern of the flow.
// Last line: "QF_CHIP_TB [GLS ]images <N> done <D> err <E> timeout <T> logits <L> [writes <W>] cycles <C>
// abort <c> habort <h> hammer distinct <N> PASS|FAIL"; under +plain "... cycles <C> distinct <N> PLAIN|FAIL".  D = images
// whose complete run completed, E = failed checks (those of X1 / X2 included; also on the line "QF_CHIP aborted
// attempts err <n>"), T = 1 after a timeout, L / W = logits / core writes (RTL mode) received in the complete runs
// (X1 / X2 not counted), C = clock cycles, h = F0 - HBACK, the X2 reset point used (-1: not reached).  Exit status 0
// only after a PASS.
module tb_qf_chip;
    localparam int MAXI = 8;                     // images per run
    localparam int HB = 16384;                   // clock cycles between two TB_HEARTBEAT lines
    localparam int NPROG = 30688;                // host writes of prog.txt (counts of fp16acc/compile/README.md)
    localparam int NIMGW = 1024;                 // host writes of img.txt
    localparam int NLOG = 100;                   // logits per image
    localparam int NWR = 76800;                  // core writes per image
    localparam int RST_EDGES = 16, FALL_MAX = 8, RISE_MAX = 64, NPRINT = 10, T0 = 10;
    localparam int ABORT_C = 20000;              // default X1 (conv-phase) reset point: cycles after its h_go (+abort=<c>)
    localparam int HBACK = 2000;                 // default X2 (head-phase) reset point: F0 - HBACK cycles after its h_go
    localparam int RST_RISE_MAX = 64;            // reset release -> st_idle observed 1, at most
    localparam int XS = MAXI;                    // statistics slot of X1 / X2 (never reported per image)
`ifdef QBT_GLS
    localparam string MODE = "GLS ";
`else
    localparam string MODE = "";
`endif
    typedef struct packed {logic [2:0] sel; logic [15:0] addr; logic [127:0] data;} hw_t;
    typedef struct packed {logic [1:0] map; logic [7:0] word; logic [4:0] col; logic [127:0] data;} cw_t;
    typedef enum int {P_RST, P_IDLE, P_GO, P_RUN, P_DONE} ph_t;   // after release / idle / go given / idle fell / 100 logits
    typedef enum int {A_CONV, A_HEAD, A_FULL} at_t;                // run: X1 (conv-phase reset) / X2 (head-phase) / complete

    logic         clk = 0, rst_n, h_we, h_go;
    logic [2:0]   h_sel;
    logic [15:0]  h_addr;
    logic [127:0] h_data;
    logic         st_idle, lo_vld, err;
    logic [6:0]   lo_idx;
    logic [63:0]  lo_val;

    qf_chip dut (.clk, .rst_n, .h_we, .h_sel, .h_addr, .h_data, .h_go, .st_idle, .lo_vld, .lo_idx, .lo_val, .err);

    // ---- vectors
    string  pdir, odir, otag, dir [MAXI];
    int     N, T, abort_c, hback_c, f0 = -1, habort_c = -1;
    bit     plain;
    hw_t    prog [$];
    hw_t    img [MAXI][$];
    longint xlg [MAXI][NLOG];
`ifndef QBT_GLS
    cw_t    xwr [MAXI][$];
`endif
    // ---- monitor state
    ph_t    ph = P_RST;
    typedef enum int {S_RST, S_PROG, S_LOAD, S_RUN, S_DONE} stg_t;   // what the host is doing, for the heartbeat
    stg_t   stg = S_RST;
    int     cyc = 0, cur = 0, goc = -1, firstc, lastc, nlg, nwr, nerr = 0, nmm = 0, ndone = 0;
    logic [$clog2(MAXI + 1) - 1:0] slot = '0;     // statistics slot of the current run
    string  alab = "";                            // " X1" / " X2" during an aborted attempt
    bit     fell, timeout = 0, w_err = 0, w_idle = 0, w_run = 0, go_legal = 0;
    // hammer: busy period open / hammered / st_idle 0 seen in it / last observation 0; junk edges; LFSR; per-period log
    bit     h_arm = 0, h_ham = 0, h_zero = 0, h_obs0 = 0;
    int     h_fall, h_first, h_last, h_sel_j = 0, njw = 0, njg = 0, njwg = 0;   // junk cycles: write only / go only / both
    logic [31:0] h_lfsr = 32'h2545f491;
    string  h_label, h_log = "";
    // per complete run of image i, slot i; slot XS: X1 / X2 (cur = the image whose vectors are checked)
    logic [63:0] rlg [MAXI + 1][NLOG];
    bit     got [MAXI + 1][NLOG];
    int     go_i [MAXI + 1], fall_i [MAXI + 1], last_i [MAXI + 1], rise_i [MAXI + 1], nlg_i [MAXI + 1], nwr_i [MAXI + 1],
            err_i [MAXI + 1];
`ifdef QBT_VSAIF
    string  vsaif;
    int     vs_c0;
`endif

    // ---- strict text parsing (no reliance on $sscanf conversions of wide or signed values)
    function automatic void tokens(input string s, ref string t[$]);
        int a;
        t.delete();
        a = -1;
        for (int i = 0; i <= s.len(); i++) begin
            byte c;
            c = i < s.len() ? s[i] : 8'h20;
            if (c == 8'h20 || c == 8'h09 || c == 8'h0a || c == 8'h0d) begin
                if (a >= 0) t.push_back(s.substr(a, i - 1));
                a = -1;
            end else if (a < 0) a = i;
        end
    endfunction

    function automatic bit dec_ok(input string s, input bit sgn);     // [-]1..18 digits
        int a;
        a = (sgn && s.len() > 1 && s[0] == "-") ? 1 : 0;
        if (s.len() - a < 1 || s.len() - a > 18) return 0;
        for (int i = a; i < s.len(); i++) if (s[i] < "0" || s[i] > "9") return 0;
        return 1;
    endfunction

    function automatic longint dec_val(input string s);
        longint v;
        int a;
        v = 0;
        a = s[0] == "-" ? 1 : 0;
        for (int i = a; i < s.len(); i++) v = v * 10 + longint'(s[i]) - 48;
        return a != 0 ? -v : v;
    endfunction

    function automatic bit hex_ok(input string s, input int n);       // exactly n hex digits
        if (s.len() != n) return 0;
        for (int i = 0; i < n; i++)
            if (!((s[i] >= "0" && s[i] <= "9") || (s[i] >= "a" && s[i] <= "f") || (s[i] >= "A" && s[i] <= "F"))) return 0;
        return 1;
    endfunction

    function automatic logic [127:0] hex_val(input string s);
        logic [127:0] v;
        v = '0;
        for (int i = 0; i < s.len(); i++) begin
            byte c;
            c = s[i];
            v = {v[123:0], 4'(c <= 8'h39 ? c - 8'h30 : c <= 8'h46 ? c - 8'h37 : c - 8'h57)};   // 0-9, A-F, a-f
        end
        return v;
    endfunction

    // address width of each host select (fp16acc/compile/README.md, "Host port and memories")
    function automatic int aw(input int sel);
        case (sel)
            0: return 5;
            1: return 15;
            2: return 12;
            3: return 13;
            4: return 7;
            5: return 10;
            default: return 0;
        endcase
    endfunction

    task automatic refuse(input string what);
        $display("QF_CHIP_TB REFUSED %s", what);
        $fatal(1, "QF_CHIP_TB refused: %s", what);
    endtask

    task automatic open_r(input string f, output int fd);
        fd = $fopen(f, "r");
        if (fd == 0) refuse($sformatf("cannot open %s", f));
    endtask

    // the host writes of <f>: exactly n lines `<sel dec> <addr 4 hex> <data 32 hex>`, sel in [slo, shi], addr < 2^aw(sel)
    task automatic read_host(input string f, input int n, input int slo, input int shi, ref hw_t q[$]);
        int fd, ln, sel;
        string line, t[$];
        logic [127:0] a;
        q.delete();
        open_r(f, fd);
        ln = 0;
        while ($fgets(line, fd) != 0) begin
            ln++;
            if (ln > n) refuse($sformatf("%s: more than %0d lines", f, n));
            tokens(line, t);
            if (t.size() != 3 || !dec_ok(t[0], 0) || !hex_ok(t[1], 4) || !hex_ok(t[2], 32))
                refuse($sformatf("%s line %0d malformed", f, ln));
            sel = int'(dec_val(t[0]));
            a = hex_val(t[1]);
            if (sel < slo || sel > shi) refuse($sformatf("%s line %0d: sel %0d outside %0d..%0d", f, ln, sel, slo, shi));
            if ((a >> aw(sel)) != 0) refuse($sformatf("%s line %0d: addr %h wider than %0d b for sel %0d", f, ln, a, aw(sel), sel));
            q.push_back(hw_t'({3'(sel), 16'(a), hex_val(t[2])}));
        end
        $fclose(fd);
        if (ln != n) refuse($sformatf("%s: %0d lines, need %0d", f, ln, n));
    endtask

    task automatic read_logits(input string f, input int i);
        int fd, ln;
        string line, t[$];
        open_r(f, fd);
        ln = 0;
        while ($fgets(line, fd) != 0) begin
            ln++;
            if (ln > NLOG) refuse($sformatf("%s: more than %0d lines", f, NLOG));
            tokens(line, t);
            if (t.size() != 1 || !dec_ok(t[0], 1)) refuse($sformatf("%s line %0d malformed", f, ln));
            xlg[i][ln - 1] = dec_val(t[0]);
        end
        $fclose(fd);
        if (ln != NLOG) refuse($sformatf("%s: %0d lines, need %0d", f, ln, NLOG));
    endtask

`ifndef QBT_GLS
    task automatic read_writes(input string f, ref cw_t q[$]);
        int fd, ln;
        longint m, w, c;
        string line, t[$];
        q.delete();
        open_r(f, fd);
        ln = 0;
        while ($fgets(line, fd) != 0) begin
            ln++;
            if (ln > NWR) refuse($sformatf("%s: more than %0d lines", f, NWR));
            tokens(line, t);
            if (t.size() != 4 || !dec_ok(t[0], 0) || !dec_ok(t[1], 0) || !dec_ok(t[2], 0) || !hex_ok(t[3], 32))
                refuse($sformatf("%s line %0d malformed", f, ln));
            m = dec_val(t[0]);
            w = dec_val(t[1]);
            c = dec_val(t[2]);
            if (m > 2 || w > 255 || c > 31) refuse($sformatf("%s line %0d: map / word / col out of range", f, ln));
            q.push_back(cw_t'({2'(m), 8'(w), 5'(c), hex_val(t[3])}));
        end
        $fclose(fd);
        if (ln != NWR) refuse($sformatf("%s: %0d lines, need %0d", f, ln, NWR));
    endtask
`endif

    task automatic read_vectors();
        int fd;
        string line, t[$];
        hw_t q[$];
        read_host({pdir, "/prog.txt"}, NPROG, 0, 4, prog);
        open_r({pdir, "/timeout.txt"}, fd);
        if ($fgets(line, fd) == 0) refuse({pdir, "/timeout.txt is empty"});
        tokens(line, t);
        if (t.size() != 1 || !dec_ok(t[0], 0) || dec_val(t[0]) < 1 || dec_val(t[0]) > 64'd1_000_000_000 || $fgets(line, fd) != 0)
            refuse({pdir, "/timeout.txt: need one positive decimal on one line"});
        $fclose(fd);
        T = int'(dec_val(t[0]));
        for (int i = 0; i < N; i++) begin
            read_host({dir[i], "/img.txt"}, NIMGW, 5, 5, q);
            img[i] = q;
            read_logits({dir[i], "/logits.txt"}, i);
`ifndef QBT_GLS
            read_writes({dir[i], "/writes.txt"}, xwr[i]);
`endif
        end
        for (int i = 0; i < N; i++)
            for (int j = i + 1; j < N; j++) begin
                bit same_in, same_out;
                same_in = 1;
                same_out = 1;
                for (int k = 0; k < NIMGW; k++) if (img[i][k] != img[j][k]) same_in = 0;
                for (int k = 0; k < NLOG; k++) if (xlg[i][k] != xlg[j][k]) same_out = 0;
                if (same_in || same_out)
                    refuse($sformatf("images %0d (%s) and %0d (%s) have equal %s", i, dir[i], j, dir[j],
                                     same_in ? string'("img.txt") : string'("logits.txt")));
            end
    endtask

    // ---- checks
    function automatic string where_();
        return goc < 0 ? $sformatf("img %0d%s cycle %0d (before any h_go)", cur, alab, cyc)
                       : $sformatf("img %0d%s cycle %0d (+%0d after h_go)", cur, alab, cyc, cyc - goc);
    endfunction

    task automatic mm(input string what);
        nerr++;
        err_i[slot]++;
        if (nmm < NPRINT) begin
            $display("MISMATCH %s %s", where_(), what);
            $fflush;
        end
        nmm++;
    endtask

    // a level item (err, st_idle): one failed check per run of consecutive bad cycles, so that the printed lines show
    // the distinct failures rather than one condition cycle after cycle
    // (returns the new state of the episode flag)
    task automatic mm_lvl(input bit bad, input bit was, input string what, output bit now_bad);
        if (bad && !was) mm(what);
        now_bad = bad;
    endtask

    task automatic write_logits();
        for (int i = 0; i < N; i++) begin
            int fd;
            fd = $fopen($sformatf("%s/logits_img%0d%s.txt", odir, i, otag), "w");
            if (fd == 0) $fatal(1, "QF_CHIP_TB cannot write %s/logits_img%0d%s.txt", odir, i, otag);
            for (int k = 0; k < NLOG; k++)
                if (got[i][k]) $fwrite(fd, "%0d\n", $signed(rlg[i][k]));
                else $fwrite(fd, "x\n");
            $fclose(fd);
        end
    endtask

    task automatic report();
        bit pass;
        int nl;
        string wr, ab, ok;
        nl = 0;
        for (int i = 0; i < N; i++) nl += nlg_i[i];
        pass = nerr == 0 && ndone == N && timeout == 0;
        ok = plain ? string'("PLAIN") : string'("PASS");   // a +plain run never prints PASS
        write_logits();
        for (int i = 0; i < N; i++)
            $display("QF_CHIP img %0d %s go %0d fall +%0d last_logit +%0d idle +%0d logits %0d/%0d writes %0d err %0d %s", i,
                     dir[i], go_i[i], fall_i[i], last_i[i], rise_i[i], nlg_i[i], NLOG, nwr_i[i], err_i[i],
                     (i < ndone && err_i[i] == 0) ? ok : "FAIL");
        wr = "";
`ifndef QBT_GLS
        begin
            int nw;
            nw = 0;
            for (int i = 0; i < N; i++) nw += nwr_i[i];
            wr = $sformatf(" writes %0d", nw);
        end
`endif
        ab = "";
        if (!plain) begin
            ab = $sformatf(" abort %0d habort %0d hammer", abort_c, habort_c);
            $display("QF_CHIP aborted attempts err %0d", err_i[XS]);
            $write("QF_CHIP hammer junk %0d cycles (write only %0d, go only %0d, both %0d);", njw + njg + njwg, njw, njg,
                   njwg);
            $display(" per busy period, first junk - observed fall .. last junk - observed rise:%s", h_log);
        end
        $display("QF_CHIP_TB %simages %0d done %0d err %0d timeout %0d logits %0d%s cycles %0d%s distinct %0d %s", MODE, N,
                 ndone, nerr, timeout, nl, wr, cyc, ab, N, pass ? ok : "FAIL");
        if (!pass) $fatal(1, "QF_CHIP_TB FAIL");
        if (plain) $fatal(1, "QF_CHIP_TB PLAIN: a +plain run is a diagnosis, never a gate");
        $finish;
    endtask

    // a protocol dead end: the MISMATCH line (always printed), the FAIL line, stop
    task automatic dead(input string what);
        nerr++;
        err_i[slot]++;
        $display("MISMATCH %s %s", where_(), what);
        $fflush;
        report();
    endtask

    task automatic image_start();
        goc = cyc;
        go_i[slot] = cyc;
        ph = P_GO;
        nlg = 0;
        nwr = 0;
        firstc = -1;
        fell = 0;
        fall_i[slot] = -1;
        last_i[slot] = -1;
        rise_i[slot] = -1;
        nlg_i[slot] = 0;
        nwr_i[slot] = 0;
        for (int k = 0; k < NLOG; k++) got[slot][k] = 0;
    endtask

    // everything observed after one rising edge (skipped while rst_n is low)
    task automatic mon();
        if (rst_n !== 1'b1) return;
        if (go_legal) image_start();
        mm_lvl(err !== 1'b0, w_err, $sformatf("err %b (must be 0 in every cycle)", err), w_err);
        // logits
        if (lo_vld === 1'b1) begin
            if (ph == P_GO || ph == P_RUN) begin
                if (lo_idx !== 7'(nlg)) mm($sformatf("logit %0d: lo_idx %0d (order 0, 1, .. 99)", nlg, lo_idx));
                if (!$isunknown(lo_idx) && int'(lo_idx) < NLOG) begin
                    if (lo_val !== 64'(xlg[cur][lo_idx]))
                        mm($sformatf("logit class %0d: lo_val %0d exp %0d", lo_idx, $signed(lo_val), xlg[cur][lo_idx]));
                    rlg[slot][lo_idx] = lo_val;
                    got[slot][lo_idx] = 1;
                end
                if (nlg == 0) firstc = cyc;
                nlg++;
                nlg_i[slot] = nlg;
                if (nlg == NLOG) begin
                    if (!fell && ph == P_GO && st_idle !== 1'b0) mm("st_idle did not fall before the 100th logit");
                    lastc = cyc;
                    last_i[slot] = cyc - goc;
                    ph = P_DONE;
                end
            end else
                mm($sformatf("lo_vld (lo_idx %0d) %s", lo_idx, ph == P_DONE ? string'("beyond the 100th logit") : string'("outside an image")));
        end else if (lo_vld !== 1'b0) mm($sformatf("lo_vld %b", lo_vld));
`ifndef QBT_GLS
        // core writes
        if (dut.u_top.cw_vld === 1'b1) begin
            cw_t c;
            c = cw_t'({dut.u_top.cw_map, dut.u_top.cw_word, dut.u_top.cw_col, dut.u_top.cw_data});
            if (ph == P_RST || ph == P_IDLE) mm("core write (cw_vld) outside an image");
            else if (nwr >= NWR) mm($sformatf("core write %0d: more than %0d", nwr + 1, NWR));
            else if (c !== xwr[cur][nwr])
                mm($sformatf("core write %0d (writes.txt line %0d): map %0d word %0d col %0d data %h, exp map %0d word %0d col %0d data %h",
                             nwr + 1, nwr + 1, c.map, c.word, c.col, c.data, xwr[cur][nwr].map, xwr[cur][nwr].word,
                             xwr[cur][nwr].col, xwr[cur][nwr].data));
            if (ph != P_RST && ph != P_IDLE) begin
                nwr++;
                nwr_i[slot] = nwr;
            end
        end else if (dut.u_top.cw_vld !== 1'b0) mm($sformatf("cw_vld %b", dut.u_top.cw_vld));
`endif
        // st_idle
        case (ph)
            P_RST:  if (st_idle === 1'b1) ph = P_IDLE;
            P_GO:   if (st_idle === 1'b0) begin
                        fell = 1;
                        fall_i[slot] = cyc - goc;
                        ph = P_RUN;
                    end else if (cyc - goc >= FALL_MAX) begin
                        mm($sformatf("st_idle %b: did not fall within %0d cycles of h_go", st_idle, FALL_MAX));
                        ph = P_RUN;
                    end
            P_DONE: if (st_idle === 1'b1) begin
                        rise_i[slot] = cyc - lastc;
                        ph = P_IDLE;
`ifndef QBT_GLS
                        if (nwr != NWR) mm($sformatf("%0d core writes, need %0d", nwr, NWR));
`endif
                        ndone++;
                    end else if (cyc - lastc >= RISE_MAX)
                        dead($sformatf("st_idle %b: not back to 1 within %0d cycles of the 100th logit", st_idle, RISE_MAX));
            default: ;
        endcase
        mm_lvl(ph == P_IDLE && st_idle !== 1'b1, w_idle, $sformatf("st_idle %b while idle (before h_go)", st_idle), w_idle);
        mm_lvl(ph == P_RUN && st_idle !== 1'b0, w_run, $sformatf("st_idle %b before the 100th logit", st_idle), w_run);
        if ((ph == P_GO || ph == P_RUN) && cyc - goc >= T) begin
            timeout = 1;
            dead($sformatf("timeout: %0d of %0d logits %0d cycles after h_go (prog/timeout.txt)", nlg, NLOG, T));
        end
    endtask

    task automatic tick();
        #5 clk = 1;
        #1;
        cyc++;
        mon();
        h_observe();
        if (cyc % HB == 0) heartbeat();
        #4 clk = 0;
    endtask

    task automatic heartbeat();
        string p;
        case (stg)
            S_RST:  p = "reset";
            S_PROG: p = "prog";
            S_LOAD: p = $sformatf("img%0d load", cur);
            S_RUN:  p = ph == P_DONE ? $sformatf("img%0d done", cur) : $sformatf("img%0d run", cur);
            default: p = $sformatf("img%0d done", cur);
        endcase
        $display("TB_HEARTBEAT cycle %0d phase %s logits %0d err %0d", cyc, p, nlg, nerr);
        $fflush;
    endtask

    // ---- hammer
    // a busy period starts (legal h_go, reset assertion), hammered or not; one still open (cut by a reset of the
    // sequence) is logged as such
    task automatic h_open(input string label, input bit ham);
        if (h_arm && h_first >= 0) h_log = {h_log, $sformatf(" %s %0d..cut", h_label, h_first - h_fall)};
        h_arm = 1;
        h_ham = ham;
        h_zero = 0;
        h_first = -1;
        h_label = label;
    endtask

    task automatic h_observe();
        h_obs0 = st_idle === 1'b0;
        if (!h_arm) return;
        if (h_obs0 && !h_zero) begin
            h_zero = 1;
            h_fall = cyc;
        end else if (st_idle === 1'b1 && h_zero) begin
            h_arm = 0;
            if (h_ham) begin
                if (h_first < 0) h_log = {h_log, $sformatf(" %s none", h_label)};
                else h_log = {h_log, $sformatf(" %s %0d..%0d", h_label, h_first - h_fall, h_last - cyc)};
            end
        end
    endtask

    function automatic logic [31:0] h_step();
        h_lfsr ^= h_lfsr << 13;
        h_lfsr ^= h_lfsr >> 17;
        h_lfsr ^= h_lfsr << 5;
        return h_lfsr;
    endfunction

    // one cycle without a legal input; with st_idle observed 0 in a hammered busy period: a junk write, a junk h_go or both
    task automatic busy_tick();
        if (h_ham && h_arm && h_zero && h_obs0) begin
            logic [1:0] pat;
            pat = 2'(h_step());
            if (pat == 2'b00) pat = 2'b11;
            h_we = pat[0];
            h_go = pat[1];
            h_sel = 3'(h_sel_j);
            h_addr = 16'(h_step() & ((32'd1 << aw(h_sel_j)) - 1));
            h_data = {h_step(), h_step(), h_step(), h_step()};
            h_sel_j = (h_sel_j + 1) % 6;
            if (h_first < 0) h_first = cyc + 1;
            h_last = cyc + 1;
            if (pat == 2'b01) njw++;
            else if (pat == 2'b10) njg++;
            else njwg++;
            tick();
            h_we = 0;
            h_go = 0;
        end else tick();
    endtask

    task automatic host_write(input hw_t w);
        h_we = 1;
        h_sel = w.sel;
        h_addr = w.addr;
        h_data = w.data;
        tick();
        h_we = 0;
    endtask

    // rst_n low for RST_EDGES edges (st_idle must be 0 in the last one), release, wait for st_idle (at most RST_RISE_MAX
    // cycles)
    task automatic do_reset(input string label);
        int rcyc;
        stg = S_RST;
        h_open(label, !plain);
        rst_n = 0;
        h_we = 0;
        h_go = 0;
        h_sel = '0;
        h_addr = '0;
        h_data = '0;
        repeat (RST_EDGES) busy_tick();
        if (st_idle !== 1'b0) mm($sformatf("st_idle %b in the last cycle of reset (must be 0)", st_idle));
        rcyc = cyc;                                  // the first edge with rst_n = 1 is rcyc + 1
        rst_n = 1;
        ph = P_RST;
        for (int c = 0; ph != P_IDLE; c++) begin
            if (c >= RST_RISE_MAX) dead($sformatf("st_idle not 1 within %0d cycles of the reset release", RST_RISE_MAX));
            busy_tick();
        end
        $display("QF_CHIP reset %s rise %0d", label, cyc - rcyc);
        $fflush;
    endtask

    // one run with the data of image i: load, h_go, then (kind) X1: a reset ABORT_C cycles after the h_go; X2: a reset
    // F0 - HBACK cycles after it (head phase checked); complete: to the 100th logit and the idle rise
    task automatic attempt(input int i, input at_t kind);
        int pt;
        cur = i;
        slot = $bits(slot)'(kind == A_FULL ? i : XS);
        alab = kind == A_CONV ? " X1" : kind == A_HEAD ? " X2" : "";
        stg = S_LOAD;
        for (int k = 0; k < NIMGW; k++) host_write(img[i][k]);
`ifdef QBT_VSAIF
        // window start / stop 1 time unit after this falling-edge instant (no clk edge there: see the README SAIF hook)
        if (kind == A_FULL && i == 1) begin
            vs_c0 = cyc + 1;
            fork
                begin
                    #1;
                    $set_toggle_region(tb_qf_chip.dut);
                    $toggle_start;
                end
            join_none
        end
        if (kind == A_FULL && i == 2)
            fork
                begin
                    #1;
                    $toggle_stop;
                    $toggle_report(vsaif, 1.0e-12, "tb_qf_chip.dut");
                    $display("QF_CHIP_VSAIF %0s cycles %0d..%0d (%0d)", vsaif, vs_c0, cyc + 1, cyc + 1 - vs_c0);
                    $fflush;
                end
            join_none
`endif
        pt = kind == A_CONV ? abort_c : f0 - hback_c;
        if (kind == A_HEAD) begin
            if (pt < 1) dead($sformatf("+hback=%0d: not below F0 = %0d", hback_c, f0));
            habort_c = pt;
        end
        stg = S_RUN;
        h_go = 1;
        go_legal = 1;
        h_open(kind == A_CONV ? "x1" : kind == A_HEAD ? "x2" : $sformatf("img%0d", i),
               !plain && !(kind == A_FULL && i == 1));
        tick();
        h_go = 0;
        go_legal = 0;
        while (ph != P_IDLE) begin
            if (kind != A_FULL && cyc - goc >= pt) break;
            busy_tick();
        end
        if (kind == A_FULL && i == 0) f0 = firstc - goc;
        if (kind != A_FULL) begin
            if (ph == P_DONE || ph == P_IDLE)
                dead($sformatf("abort point +%0d not reached: the 100th logit came first", pt));
            if (kind == A_CONV && nlg != 0)
                dead($sformatf("conv-phase point +%0d not in the conv phase: %0d logits received", pt, nlg));
`ifndef QBT_GLS
            if (kind == A_CONV && (nwr == 0 || nwr >= NWR))
                dead($sformatf("conv-phase point +%0d not in the conv phase: %0d of %0d core writes", pt, nwr, NWR));
`endif
            if (kind == A_HEAD && nlg != 0)
                dead($sformatf("head-phase point +%0d not in the head phase: %0d logits received", pt, nlg));
`ifndef QBT_GLS
            if (kind == A_HEAD && nwr != NWR)
                dead($sformatf("head-phase point +%0d not in the head phase: %0d of %0d core writes", pt, nwr, NWR));
`endif
            do_reset(kind == A_CONV ? "abort" : "habort");
            alab = "";
        end
    endtask

    initial begin : main
        if (!$value$plusargs("prog=%s", pdir)) $fatal(1, "QF_CHIP_TB need +prog=<prog dir>");
        if (!$value$plusargs("n=%d", N)) $fatal(1, "QF_CHIP_TB need +n=<images>");
        if (N < 1 || N > MAXI) $fatal(1, "QF_CHIP_TB +n=%0d: need 1..%0d images", N, MAXI);
        for (int i = 0; i < N; i++)
            if (!$value$plusargs($sformatf("dir%0d=%%s", i), dir[i])) $fatal(1, "QF_CHIP_TB need +dir%0d=", i);
        if (!$value$plusargs("out=%s", odir)) $fatal(1, "QF_CHIP_TB need +out=<dir>");
        if (!$value$plusargs("tag=%s", otag)) otag = "";
        plain = $test$plusargs("plain");
        if (!$value$plusargs("abort=%d", abort_c)) abort_c = ABORT_C;
        else if (plain) $fatal(1, "QF_CHIP_TB +abort with +plain: +plain has no aborts");
        else if (abort_c < 1) $fatal(1, "QF_CHIP_TB +abort=%0d: need >= 1", abort_c);
        if (!$value$plusargs("hback=%d", hback_c)) hback_c = HBACK;
        else if (plain) $fatal(1, "QF_CHIP_TB +hback with +plain: +plain has no aborts");
        else if (hback_c < 1) $fatal(1, "QF_CHIP_TB +hback=%0d: need >= 1", hback_c);
`ifdef QBT_VSAIF
        if (!$value$plusargs("vsaif=%s", vsaif)) $fatal(1, "QF_CHIP_TB need +vsaif=<file> (QBT_VSAIF)");
        if (N < 3) $fatal(1, "QF_CHIP_TB QBT_VSAIF needs 3 images or more (window: image 1)");
`endif
        read_vectors();
        if (N < 3 && !plain)
            refuse({$sformatf("+n=%0d: the default sequence needs 3 images or more (X1 / X2 use the data of images 1 / 2, ",
                              N), "image 1 runs with a silent host); +plain runs any number"});
        for (int i = 0; i <= XS; i++) begin
            go_i[i] = -1; fall_i[i] = -1; last_i[i] = -1; rise_i[i] = -1; nlg_i[i] = 0; nwr_i[i] = 0; err_i[i] = 0;
            for (int k = 0; k < NLOG; k++) got[i][k] = 0;
        end
        #T0;
        do_reset("reset");
        stg = S_PROG;
        foreach (prog[k]) host_write(prog[k]);
        if (!plain) begin
            do_reset("ireset");                        // from idle: the monitor has checked st_idle = 1 up to here
            attempt(1, A_CONV);
        end
        attempt(0, A_FULL);
        if (!plain) attempt(2, A_HEAD);
        for (int i = 1; i < N; i++) attempt(i, A_FULL);
        stg = S_DONE;
        repeat (RISE_MAX) tick();                      // no stray output after the last image
        report();
    end
endmodule

// Chip bench of qf_chip (QC ResNet-18, binary16 activations): reset, one program load, then the images one after the
// other, every port output checked cycle by cycle against the vectors of fp16acc.compile.export (formats in
// fp16acc/compile/textio.py).  Its contract with the flow (plusargs, output files, PASS lines, SAIF hook) is the
// section "Contract of the bench and the RTL-sim script (qf_chip)" of fp16acc/fpga/README.md; it is the sign-off
// gate of the chip in RTL simulation (run_tb_qf_chip.sh) and on the routed netlist (QBT_GLS).
//
// Plusargs: +prog=<prog dir> +n=<N> +dir0=<img dir> .. +dir<N-1>= +out=<dir> [+tag=<s>] [+abort=<c>] [+hammer]
//           [+vsaif=<file> under QBT_VSAIF].  Logits received for image i: <out>/logits_img<i><tag>.txt, the format of
//           logits.txt (one signed decimal per line, class 0 first; x = never received).
// Vectors, all checked before the first clock edge (a missing, short, long or malformed file is a $fatal):
//   prog/prog.txt 30 688 host writes, sel 0..4; prog/timeout.txt one positive decimal; per image img.txt 1 024 host
//   writes, sel 5; logits.txt 100 signed decimals; RTL mode also writes.txt, 76 800 core writes (map <= 2).  Every
//   address below 2^(width of its sel).  Two images with equal img.txt or equal logits.txt are refused (a lost image
//   write would be invisible); "distinct <N>" on the last line.
// Sequence: rst_n low for 16 edges, st_idle must be 0 in the last of them, release, wait for st_idle (at most
// timeout cycles); prog.txt one write per cycle; per image: img.txt one write per cycle, h_go in the next cycle,
// collect, wait for st_idle; the next image follows at once, the program is never reloaded.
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
// +abort=<c>: c cycles after the h_go of image 0 rst_n goes low for 16 edges (same reset checks), then ALL images
// run again from image 0 without a program reload; the PASS line then carries "abort <c>".
// +hammer (tests the "ignored" clause above; may be combined with +abort): in every cycle in which st_idle was
// observed 0 inside a busy period (from the first 0 observed after a legal h_go, or after a reset assertion, until
// st_idle is observed 1 again) the bench presents for the next edge h_go = 1 and a junk write: sel 0..5 in turn, an
// address within that sel's width, data from an xorshift LFSR, new every cycle.  Elsewhere it presents exactly the
// legal stream; the monitor starts an image on its own legal h_go only.  Expected: the same PASS (with "hammer" on
// the last line) and the same logits; line "QF_CHIP hammer ..." gives per busy period the first junk edge minus the
// observed fall and the last junk edge minus the observed rise (0: the last cycle the port showed 0 was hit).
// Cycle numbers count rising clock edges from the first one; an output is observed 1 time unit after each edge, an
// input changes 4 units before the next.  No timescale of its own: the first input change is T0 = 10 time units
// after start (after glbl's 100 ns power-on GSR at the flow's 1 us unit), the clock period is 10 units.
// Progress: every HB = 16384 clock cycles one line "TB_HEARTBEAT cycle <c> phase <reset|prog|img<i> load|run|done>
// logits <received for the current image> err <failed checks so far>", flushed at once (the simulator's output goes
// through a pipe and a routed-netlist run takes hours); it matches no gate or echo pattern of the flow.
// Last line: "QF_CHIP_TB [GLS ]images <N> done <D> err <E> ... distinct <N> PASS|FAIL" (E = failed checks); exit
// status 0 only after a PASS.
module tb_qf_chip;
    localparam int MAXI = 8;                     // images per run
    localparam int HB = 16384;                   // clock cycles between two TB_HEARTBEAT lines
    localparam int NPROG = 30688;                // host writes of prog.txt (counts of fp16acc/compile/README.md)
    localparam int NIMGW = 1024;                 // host writes of img.txt
    localparam int NLOG = 100;                   // logits per image
    localparam int NWR = 76800;                  // core writes per image
    localparam int RST_EDGES = 16, FALL_MAX = 8, RISE_MAX = 64, NPRINT = 10, T0 = 10;
`ifdef QBT_GLS
    localparam string MODE = "GLS ";
`else
    localparam string MODE = "";
`endif
    typedef struct packed {logic [2:0] sel; logic [15:0] addr; logic [127:0] data;} hw_t;
    typedef struct packed {logic [1:0] map; logic [7:0] word; logic [4:0] col; logic [127:0] data;} cw_t;
    typedef enum int {P_RST, P_IDLE, P_GO, P_RUN, P_DONE} ph_t;   // after release / idle / go given / idle fell / 100 logits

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
    int     N, T, abort_c;
    bit     hammer;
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
    int     cyc = 0, cur = 0, goc = -1, lastc, nlg, nwr, nerr = 0, nmm = 0, ndone = 0;
    bit     fell, timeout = 0, aborted = 0, w_err = 0, w_idle = 0, w_run = 0, go_legal = 0;
    // +hammer: busy period open / st_idle 0 seen in it / last observation 0; junk edges; LFSR; per-period log
    bit     h_arm = 0, h_zero = 0, h_obs0 = 0;
    int     h_fall, h_first, h_last, h_sel_j = 0, njunk = 0;
    logic [31:0] h_lfsr = 32'h2545f491;
    string  h_label, h_log = "";
    logic [63:0] rlg [MAXI][NLOG];
    bit     got [MAXI][NLOG];
    int     go_i [MAXI], fall_i [MAXI], last_i [MAXI], rise_i [MAXI], nlg_i [MAXI], nwr_i [MAXI], err_i [MAXI];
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
        return goc < 0 ? $sformatf("img %0d cycle %0d (before any h_go)", cur, cyc)
                       : $sformatf("img %0d cycle %0d (+%0d after h_go)", cur, cyc, cyc - goc);
    endfunction

    task automatic mm(input string what);
        nerr++;
        err_i[cur]++;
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
        string wr, ab;
        nl = 0;
        for (int i = 0; i < N; i++) nl += nlg_i[i];
        pass = nerr == 0 && ndone == N && timeout == 0;
        write_logits();
        for (int i = 0; i < N; i++)
            $display("QF_CHIP img %0d %s go %0d fall +%0d last_logit +%0d idle +%0d logits %0d/%0d writes %0d err %0d %s", i,
                     dir[i], go_i[i], fall_i[i], last_i[i], rise_i[i], nlg_i[i], NLOG, nwr_i[i], err_i[i],
                     (i < ndone && err_i[i] == 0) ? "PASS" : "FAIL");
        wr = "";
`ifndef QBT_GLS
        begin
            int nw;
            nw = 0;
            for (int i = 0; i < N; i++) nw += nwr_i[i];
            wr = $sformatf(" writes %0d", nw);
        end
`endif
        ab = abort_c > 0 ? $sformatf(" abort %0d", abort_c) : "";
        if (hammer) begin
            ab = {ab, " hammer"};
            $display("QF_CHIP hammer junk %0d cycles; per busy period, first junk - observed fall .. last junk - observed rise:%s",
                     njunk, h_log);
        end
        $display("QF_CHIP_TB %simages %0d done %0d err %0d timeout %0d logits %0d%s cycles %0d%s distinct %0d %s", MODE, N,
                 ndone, nerr, timeout, nl, wr, cyc, ab, N, pass ? "PASS" : "FAIL");
        if (!pass) $fatal(1, "QF_CHIP_TB FAIL");
        $finish;
    endtask

    // a protocol dead end: the MISMATCH line (always printed), the FAIL line, stop
    task automatic dead(input string what);
        nerr++;
        err_i[cur]++;
        $display("MISMATCH %s %s", where_(), what);
        $fflush;
        report();
    endtask

    task automatic image_start();
        goc = cyc;
        go_i[cur] = cyc;
        ph = P_GO;
        nlg = 0;
        nwr = 0;
        fell = 0;
        fall_i[cur] = -1;
        last_i[cur] = -1;
        rise_i[cur] = -1;
        nlg_i[cur] = 0;
        nwr_i[cur] = 0;
        for (int k = 0; k < NLOG; k++) got[cur][k] = 0;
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
                    rlg[cur][lo_idx] = lo_val;
                    got[cur][lo_idx] = 1;
                end
                nlg++;
                nlg_i[cur] = nlg;
                if (nlg == NLOG) begin
                    if (!fell && ph == P_GO && st_idle !== 1'b0) mm("st_idle did not fall before the 100th logit");
                    lastc = cyc;
                    last_i[cur] = cyc - goc;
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
                nwr_i[cur] = nwr;
            end
        end else if (dut.u_top.cw_vld !== 1'b0) mm($sformatf("cw_vld %b", dut.u_top.cw_vld));
`endif
        // st_idle
        case (ph)
            P_RST:  if (st_idle === 1'b1) ph = P_IDLE;
            P_GO:   if (st_idle === 1'b0) begin
                        fell = 1;
                        fall_i[cur] = cyc - goc;
                        ph = P_RUN;
                    end else if (cyc - goc >= FALL_MAX) begin
                        mm($sformatf("st_idle %b: did not fall within %0d cycles of h_go", st_idle, FALL_MAX));
                        ph = P_RUN;
                    end
            P_DONE: if (st_idle === 1'b1) begin
                        rise_i[cur] = cyc - lastc;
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

    // ---- +hammer
    // a busy period starts (legal h_go, reset assertion); one still open (cut by an abort) is logged as such
    task automatic h_open(input string label);
        if (h_arm && h_first >= 0) h_log = {h_log, $sformatf(" %s %0d..cut", h_label, h_first - h_fall)};
        h_arm = 1;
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
            if (hammer) begin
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

    // one cycle without a legal input; with +hammer and st_idle observed 0 in a busy period: junk write + h_go
    task automatic busy_tick();
        if (hammer && h_arm && h_zero && h_obs0) begin
            h_we = 1;
            h_go = 1;
            h_sel = 3'(h_sel_j);
            h_addr = 16'(h_step() & ((32'd1 << aw(h_sel_j)) - 1));
            h_data = {h_step(), h_step(), h_step(), h_step()};
            h_sel_j = (h_sel_j + 1) % 6;
            if (h_first < 0) h_first = cyc + 1;
            h_last = cyc + 1;
            njunk++;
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

    // rst_n low for RST_EDGES edges (st_idle must be 0 in the last one), release, wait for st_idle (at most T cycles)
    task automatic do_reset(input string label);
        stg = S_RST;
        h_open(label);
        rst_n = 0;
        h_we = 0;
        h_go = 0;
        h_sel = '0;
        h_addr = '0;
        h_data = '0;
        repeat (RST_EDGES) busy_tick();
        if (st_idle !== 1'b0) mm($sformatf("st_idle %b in the last cycle of reset (must be 0)", st_idle));
        rst_n = 1;
        ph = P_RST;
        for (int c = 0; ph != P_IDLE; c++) begin
            if (c >= T) dead($sformatf("st_idle not 1 within %0d cycles of the reset release", T));
            busy_tick();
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
        if (!$value$plusargs("abort=%d", abort_c)) abort_c = 0;
        else if (abort_c < 1) $fatal(1, "QF_CHIP_TB +abort=%0d: need >= 1", abort_c);
        hammer = $test$plusargs("hammer");
`ifdef QBT_VSAIF
        if (!$value$plusargs("vsaif=%s", vsaif)) $fatal(1, "QF_CHIP_TB need +vsaif=<file> (QBT_VSAIF)");
        if (N < 3) $fatal(1, "QF_CHIP_TB QBT_VSAIF needs 3 images or more (window: image 1)");
`endif
        read_vectors();
        for (int i = 0; i < N; i++) begin
            go_i[i] = -1; fall_i[i] = -1; last_i[i] = -1; rise_i[i] = -1; nlg_i[i] = 0; nwr_i[i] = 0; err_i[i] = 0;
            for (int k = 0; k < NLOG; k++) got[i][k] = 0;
        end
        #T0;
        do_reset("reset");
        stg = S_PROG;
        foreach (prog[k]) host_write(prog[k]);
        for (int i = 0; i < N; i++) begin
            cur = i;
            stg = S_LOAD;
            for (int k = 0; k < NIMGW; k++) host_write(img[i][k]);
`ifdef QBT_VSAIF
            if (i == 1) begin
                $set_toggle_region(tb_qf_chip.dut);
                $toggle_start;
                vs_c0 = cyc + 1;
            end
            if (i == 2) begin
                $toggle_stop;
                $toggle_report(vsaif, 1.0e-12, "tb_qf_chip.dut");
                $display("QF_CHIP_VSAIF %0s cycles %0d..%0d (%0d)", vsaif, vs_c0, cyc + 1, cyc + 1 - vs_c0);
                $fflush;
            end
`endif
            stg = S_RUN;
            h_go = 1;
            go_legal = 1;
            h_open($sformatf("img%0d", i));
            tick();
            h_go = 0;
            go_legal = 0;
            while (ph != P_IDLE) begin
                if (i == 0 && abort_c > 0 && !aborted && cyc - goc >= abort_c) break;
                busy_tick();
            end
            if (i == 0 && abort_c > 0 && !aborted) begin
                if (ph == P_IDLE) $fatal(1, "QF_CHIP_TB +abort=%0d: image 0 ended %0d cycles after h_go", abort_c, cyc - goc);
                aborted = 1;
                do_reset("abort");
                for (int k = 0; k < NLOG; k++) got[0][k] = 0;
                nlg_i[0] = 0;
                nwr_i[0] = 0;
                i = -1;                                  // all images again from image 0
            end
        end
        stg = S_DONE;
        repeat (RISE_MAX) tick();                      // no stray output after the last image
        report();
    end
endmodule

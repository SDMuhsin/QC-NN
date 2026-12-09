// Stand-in qf_chip for the self-test of the chip bench tb_qf_chip (test_tb_qf_chip.sh): not synthesisable, never a
// design.  Same ports as the chip; its inner instance u_top carries the core-write signals cw_* that the bench reads in
// RTL mode.  It behaves as a correct chip by replay, so that the bench can be shown to PASS on correct behaviour and to
// FAIL on each seeded fault without the real chip:
//   * reset: rst_n asynchronous into a 2-flop synchroniser; st_idle = 0 from the first edge after rst_n falls until
//     UP cycles after the synchroniser releases, then 1.  Memories (the received program) survive a reset.
//   * while idle it records the host writes and checks them against its own reading of the files: the 30 688 writes of
//     prog.txt in order, exactly once (a write that differs, a missing one or a reload spoils the program), then 1 024
//     image writes (sel 5) per image.  On h_go it looks the received image up among the candidate img.txt files; with a
//     complete program and a known image it replays that image's writes.txt on cw_* and logits.txt on lo_*, otherwise it
//     misbehaves (no core write, every logit 0).  Writes and go while busy are ignored.
//   * spacing after the go edge (offset t): st_idle 0 at t = 3; core writes from t = 20 in bursts of 32 per 36 cycles
//     (the last at t = 86 419); a head phase of HEAD = 3 000 cycles without output (longer than the bench's default
//     HBACK, so that its head-phase reset lands in it); logits from t = 89 420, 2 or 3 cycles apart; st_idle 1 five
//     cycles after the last logit.
// The files are read here with plain $fscanf, independently of the bench's parser, so that a parsing error of the bench
// cannot be mirrored by its stand-in.
// Plusargs: +qs_prog=<prog dir> +qs_n=<K> +qs_img0=<dir> .. +qs_img<K-1>= (candidate images), +qs_fault=<name>,
// +qs_fimg=<g> (the fault acts on the image of go number g counted from 0 since time 0; default 3: the complete run of
// image 1 in the bench's default sequence, after X1, image 0 and X2).  Faults:
//   logit_val (class 37 off by one), logit_miss (no 100th logit), logit_extra (a 101st: class 0 again),
//   logit_swap (classes 10 and 11 in swapped order), lo_stray (a logit 3 cycles after the image's idle rise),
//   err_pulse (err 1 for one cycle at t = 1000), idle_never (never idle again), idle_nofall (st_idle stays 1),
//   fall9 (st_idle falls at t = 9), rise65 (st_idle rises 65 cycles after the last logit), late (last logit at
//   t = timeout + 1), edge (no fault: fall at 8, last logit at t = timeout, rise after 64: every limit exactly met),
//   wr_data / wr_addr (core write 40 001: data bit 0 / word bit 0 flipped), wr_miss (it is dropped), wr_extra (it is
//   repeated), wr_stray (a core write 3 cycles after the image's idle rise), noprog (program writes ignored),
//   rst_idle (st_idle stays 1 during reset; acts on every reset), busy_accept_go / busy_accept_we (act on the host
//   h_go / the host write presented in the last cycle its st_idle output is still 0, after every image and every reset:
//   a port that lets that one input through one cycle early; only the bench's hammer presents anything there).
//   Reset recovery (act on every reset):
//   rst_conv / rst_head (a reset that arrives while the core writes run / in the head phase, all writes replayed and
//   no logit yet, is not seen by the image engine: the replay goes on through and after the reset), rst_hold (a reset
//   that arrives while idle leaves st_idle at 1), rst_slow (a reset during an image mutes the outputs, but st_idle
//   returns only when the aborted image would have ended), img_stale (after a reset during an image, the next image
//   is answered with the writes and logits of the aborted one).
module qf_chip (input clk, rst_n, h_we, input [2:0] h_sel, input [15:0] h_addr, input [127:0] h_data, input h_go,
                output st_idle, lo_vld, output [6:0] lo_idx, output [63:0] lo_val, output err);
    qf_chip_standin u_top (.clk, .rst_n, .h_we, .h_sel, .h_addr, .h_data, .h_go, .st_idle, .lo_vld, .lo_idx, .lo_val, .err);
endmodule

module qf_chip_standin (input clk, rst_n, h_we, input [2:0] h_sel, input [15:0] h_addr, input [127:0] h_data, input h_go,
                        output logic st_idle, lo_vld, output logic [6:0] lo_idx, output logic [63:0] lo_val, output logic err);
    localparam int MAXC = 8, NPROG = 30688, NIMGW = 1024, NLOG = 100, NWR = 76800, WIDX = 40000;
    localparam int UP = 5, FALL = 3, W0 = 20, BURST = 32, BPER = 36, HEAD = 3000,
                   L0 = W0 + NWR / BURST * BPER + HEAD, RISE = 5;
    localparam int S_RST = 0, S_IDLE = 1, S_BUSY = 2;

    logic         cw_vld;
    logic [1:0]   cw_map;
    logic [7:0]   cw_word;
    logic [4:0]   cw_col;
    logic [127:0] cw_data;

    string        fault, pdir, cdir [MAXC];
    int           ncand, fimg, T;
    logic [146:0] prog [$];                      // {sel, addr, data}
    logic [143:0] cimg [MAXC][$];                // {addr, data}
    logic [142:0] cwr [MAXC][$];                 // {map, word, col, data}
    longint       clg [MAXC][NLOG];

    function automatic bit is(input string f);
        return fault == f;
    endfunction

    initial begin : files
        int fd, sel, n;
        logic [15:0] a;
        logic [127:0] d;
        logic [1:0] m;
        logic [7:0] w;
        logic [4:0] c;
        if (!$value$plusargs("qs_fault=%s", fault)) fault = "none";
        if (!$value$plusargs("qs_fimg=%d", fimg)) fimg = 3;
        if (!$value$plusargs("qs_prog=%s", pdir)) $fatal(1, "qf_chip stand-in: need +qs_prog=");
        if (!$value$plusargs("qs_n=%d", ncand) || ncand < 1 || ncand > MAXC) $fatal(1, "qf_chip stand-in: need +qs_n=1..%0d", MAXC);
        fd = $fopen({pdir, "/prog.txt"}, "r");
        if (fd == 0) $fatal(1, "qf_chip stand-in: no %s/prog.txt", pdir);
        while ($fscanf(fd, "%d %h %h\n", sel, a, d) == 3) prog.push_back({3'(sel), a, d});
        $fclose(fd);
        fd = $fopen({pdir, "/timeout.txt"}, "r");
        if (fd == 0 || $fscanf(fd, "%d", T) != 1) $fatal(1, "qf_chip stand-in: no %s/timeout.txt", pdir);
        $fclose(fd);
        for (int k = 0; k < ncand; k++) begin
            if (!$value$plusargs($sformatf("qs_img%0d=%%s", k), cdir[k])) $fatal(1, "qf_chip stand-in: need +qs_img%0d=", k);
            fd = $fopen({cdir[k], "/img.txt"}, "r");
            if (fd == 0) $fatal(1, "qf_chip stand-in: no %s/img.txt", cdir[k]);
            while ($fscanf(fd, "%d %h %h\n", sel, a, d) == 3) cimg[k].push_back({a, d});
            $fclose(fd);
            fd = $fopen({cdir[k], "/writes.txt"}, "r");
            if (fd == 0) $fatal(1, "qf_chip stand-in: no %s/writes.txt", cdir[k]);
            while ($fscanf(fd, "%d %d %d %h\n", m, w, c, d) == 4) cwr[k].push_back({m, w, c, d});
            $fclose(fd);
            fd = $fopen({cdir[k], "/logits.txt"}, "r");
            if (fd == 0) $fatal(1, "qf_chip stand-in: no %s/logits.txt", cdir[k]);
            n = 0;
            while (n < NLOG && $fscanf(fd, "%d\n", clg[k][n]) == 1) n++;
            $fclose(fd);
        end
    end

    logic rs1, rs2;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) {rs2, rs1} <= 2'b00;
        else {rs2, rs1} <= {rs1, 1'b1};

    int st = S_RST, up, t, it, gon = 0, k, wi, li, lnext, rise_t, fall_t, np = 0;
    int stale;                                   // 1 + candidate index of the image aborted by the last reset, 0 = none
    bit fi, extra_w, extra_l, stray, prog_bad = 0, cont, mute, hold;   // cont: the engine goes on through this reset
    logic [143:0] cap [$];

    // rst_conv / rst_head / rst_slow: the image engine does not see a reset that arrives now (while busy)
    function automatic bit rst_missed();
        return (is("rst_conv") && wi < NWR) || (is("rst_head") && wi == NWR && li == 0) || is("rst_slow");
    endfunction

    // the planned time of logit li + 1 after logit li at time t0
    function automatic int next_logit(input int i, input int t0);
        if (i + 1 == NLOG - 1 && fi && is("late")) return T + 1;
        if (i + 1 == NLOG - 1 && fi && is("edge")) return T;
        return t0 + 2 + (i % 4 == 3 ? 1 : 0);
    endfunction

    task automatic emit_logit(input int idx);
        if (mute) return;
        lo_vld <= 1;
        lo_idx <= 7'(idx);
        lo_val <= k < 0 ? 64'd0 : 64'(clg[k][idx]) ^ ((fi && is("logit_val") && idx == 37) ? 64'd1 : 64'd0);
    endtask

    task automatic emit_write(input int i);
        logic [142:0] v;
        v = cwr[k][i];
        if (fi && i == WIDX && is("wr_data")) v[0] = ~v[0];
        if (fi && i == WIDX && is("wr_addr")) v[133] = ~v[133];
        if (mute) return;
        cw_vld <= 1;
        {cw_map, cw_word, cw_col, cw_data} <= v;
    endtask

    task automatic start();
        bit ok;
        fi = gon == fimg;
        gon++;
        ok = np == NPROG && !prog_bad && cap.size() == NIMGW;
        k = -1;
        if (ok)
            for (int c = 0; c < ncand; c++) if (cap.size() == cimg[c].size() && cap == cimg[c]) k = c;
        if (k < 0)
            $display("QS_STANDIN go %0d: program %0d/%0d writes%s, %0d image writes, image %s: misbehaving", gon - 1, np,
                     NPROG, prog_bad ? string'(" (spoilt)") : string'(""), cap.size(), ok ? string'("unknown") : string'("not looked up"));
        if (k >= 0 && stale > 0 && is("img_stale")) k = stale - 1;   // the aborted image answers
        stale = 0;
        mute = 0;
        cap.delete();
        st = S_BUSY;
        t = 0;
        wi = 0;
        li = 0;
        lnext = L0;
        rise_t = -1;
        extra_w = fi && is("wr_extra");
        extra_l = fi && is("logit_extra");
        fall_t = !fi ? FALL : is("idle_nofall") ? -1 : is("fall9") ? 9 : is("edge") ? 8 : FALL;
    endtask

    // the host inputs we / go of this edge, taken while idle (and, under busy_accept_*, in the edge at which st_idle
    // rises: the input presented in the last cycle the port still showed 0)
    task automatic host_in(input bit we, go);
        if (we) begin
            if (h_sel <= 3'd4) begin
                if (!is("noprog")) begin
                    if (np < NPROG && prog[np] == {h_sel, h_addr, h_data}) np++;
                    else prog_bad = 1;
                end
            end else if (h_sel == 3'd5 && cap.size() < NIMGW) cap.push_back({h_addr, h_data});
            else prog_bad = 1;
        end
        if (go) start();
    endtask

    task automatic early_in();
        if (is("busy_accept_go")) host_in(1'b0, h_go);
        if (is("busy_accept_we")) host_in(h_we, 1'b0);
    endtask

    always @(posedge clk) begin : model
        lo_vld <= 0;
        cw_vld <= 0;
        err <= 0;
        if (!rs2 && !cont && st == S_BUSY && rst_missed()) begin   // the engine goes on through this reset
            cont = 1;
            mute = is("rst_slow");
        end
        if (rs2) cont = 0;
        if (!rs2 && !cont) begin
            if (st != S_RST) begin                     // the first cycle of this reset
                hold = st == S_IDLE;
                stale = st == S_BUSY ? k + 1 : 0;
            end
            st = S_RST;
            up = 0;
            cap.delete();
            st_idle <= is("rst_idle") || (is("rst_hold") && hold);
        end else
            case (st)
                S_RST: begin
                    up++;
                    if (up == UP) begin
                        st = S_IDLE;
                        st_idle <= 1;
                        it = 0;
                        stray = 0;
                        early_in();
                    end
                end
                S_IDLE: begin
                    it++;
                    if (stray && it == 3) begin
                        if (is("lo_stray")) begin lo_vld <= 1; lo_idx <= 0; lo_val <= 64'(clg[0][0]); end
                        if (is("wr_stray")) emit_write_any();
                    end
                    host_in(h_we, h_go);
                end
                default: begin                   // S_BUSY
                    t++;
                    if (t == fall_t) st_idle <= 0;
                    if (fi && is("err_pulse") && t == 1000) err <= 1;
                    if (k >= 0 && wi < NWR && t >= W0 && (t - W0) % BPER < BURST) begin
                        if (!(fi && is("wr_miss") && wi == WIDX)) emit_write(wi);
                        if (extra_w && wi == WIDX) extra_w = 0;
                        else wi++;
                    end
                    if (li < NLOG && t == lnext) begin
                        if (fi && is("logit_swap") && (li == 10 || li == 11)) emit_logit(21 - li);
                        else if (!(fi && is("logit_miss") && li == NLOG - 1)) emit_logit(li);
                        lnext = next_logit(li, t);
                        li++;
                        if (li == NLOG && !extra_l)
                            rise_t = (fi && is("idle_never")) ? -1 : t + ((fi && is("edge")) ? 64 : (fi && is("rise65")) ? 65 : RISE);
                    end else if (li == NLOG && extra_l && t == lnext) begin
                        emit_logit(0);
                        extra_l = 0;
                        rise_t = t + RISE;
                    end
                    if (t == rise_t) begin
                        st_idle <= 1;
                        st = S_IDLE;
                        it = 0;
                        stray = fi;
                        early_in();
                    end
                end
            endcase
    end

    // a core write outside an image (wr_stray): the first write of the last image
    task automatic emit_write_any();
        cw_vld <= 1;
        {cw_map, cw_word, cw_col, cw_data} <= cwr[k < 0 ? 0 : k][0];
    endtask
endmodule

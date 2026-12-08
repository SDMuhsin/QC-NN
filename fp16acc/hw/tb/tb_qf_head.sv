// Self-check bench of qf_head.  The DUT is instantiated without parameters and only its ports are observed.  The
// pixel-read port is answered by a behavioural stand-in of map X: a memory xm[word][col] read when x_en = 1, its word
// on x_data FETCH_LAT (qf_mem_pkg) cycles later, 0 when x_en was 0.
// Netlist mode (QBT_GLS; qc18bacc/fpga/run.sh blocksim): the DUT is the routed netlist module qf_head (no
// parameters).  No timescale of its own (the flow compiles at 1 us): the first input change comes after T0, i.e.
// after glbl's 100 ns power-on GSR.
//   +cfg       prints "QF_HEAD_CFG ng <HEAD_NG> nk <HEAD_NK>" (qf_mem_pkg: the sizes gen_head.py assumes; it writes
//              its line to cfg.txt, and a vector directory with another line is refused) and stops
//   +vec=<d>   <d>/cmd.txt: commands of gen_head.py, one per line:
//     X <word> <col> <data>    stand-in memory word (bench side, no clock)
//     W <addr> <data>          one host write of the FC weight RAM (fcw_we for one cycle)
//     B <addr> <data>          one host write of the bias RAM (fcb_we for one cycle)
//     E <k> <logit>            expected logit of class k (64-b hex) for the next G
//     G <mode> <label>         run: mode 0 one start; 1 one start plus starts while busy (ignored); 2 two starts,
//                              the second in the first cycle with busy = 0
// Per honoured start: exactly 100 lo_vld, lo_idx = 0, 1, .., 99 in order, every lo_val == expected (!==), busy = 1
// the cycle after start and until the last lo_vld, busy = 0 the cycle after it, last lo_vld exactly
// qf_head_cycles() cycles after the start cycle.  No lo_vld outside a run.
// Prints "QF_HEAD_TB logits <L>", then the last line "QF_HEAD_TB vectors <R> checks <M> err <E> PASS|FAIL"
// (netlist mode: "QF_HEAD_TB GLS vectors ..."; R = honoured runs); exits non-zero on FAIL.
module tb_qf_head;
    import qf_mem_pkg::*;
    localparam int T0 = 10;             // time units before the first input change
`ifdef QBT_GLS
    localparam string MODE = "GLS ";
`else
    localparam string MODE = "";
`endif

    logic          clk = 0, rst_n = 0, start = 0;
    logic          busy, x_en, fcw_we = 0, fcb_we = 0, lo_vld;
    logic [7:0]    x_word;
    logic [4:0]    x_col;
    logic [127:0]  x_data;
    logic [12:0]   fcw_addr = 0;
    logic [63:0]   fcw_data = 0;
    logic [6:0]    fcb_addr = 0, lo_idx;
    logic [47:0]   fcb_data = 0;
    logic [63:0]   lo_val;

    qf_head u_dut (.*);

    // stand-in for the maps' pixel-read port
    logic [127:0] xm [256][32];
    logic [127:0] xd [FETCH_LAT];
    always_ff @(posedge clk) begin : xport
        xd[0] <= x_en ? xm[x_word][x_col] : '0;
        for (int j = 1; j < FETCH_LAT; j++) xd[j] <= xd[j-1];
    end
    assign x_data = xd[FETCH_LAT-1];

    logic [63:0] ev [100];
    int fc, nrun, nlo, nchk, nerr, cyc;
    string vd, op, label;

    task automatic check(input bit ok, input string what);
        nchk++;
        if (!ok) begin : bad
            nerr++;
            if (nerr <= 10) $display("MISMATCH %s: %s", label, what);
        end
    endtask

    // one clock; returns after the edge with the outputs of the new cycle settled
    task automatic tick();
        #5 clk = 1;
        #1;
        #4 clk = 0;
        cyc++;
    endtask

    // drive one honoured start, then (mode 1) ignored starts while busy; returns when busy has fallen
    task automatic run_one(input int mode);
        int t0, got, last;
        start = 1;
        t0 = cyc;
        tick();
        start = 0;
        check(busy === 1'b1, "busy not set the cycle after start");
        got = 0; last = -1;
        while (busy === 1'b1 && cyc - t0 < qf_head_cycles() + 20) begin : cycle
            if (lo_vld === 1'b1) begin : logit
                check(got < 100, "more than 100 lo_vld");
                check(lo_idx === 7'(got), $sformatf("lo_idx %0d, expected %0d", lo_idx, got));
                if (got < 100) check(lo_val === ev[got], $sformatf("class %0d: lo_val %h, expected %h", got, lo_val,
                                                                     ev[got]));
                got++; nlo++;
                last = cyc;
            end
            start = (mode == 1) && ($urandom % 512 == 0 || got == 100);
            tick();
            start = 0;
        end
        check(got == 100, $sformatf("%0d lo_vld per start", got));
        check(last - t0 == qf_head_cycles(), $sformatf("last logit after %0d cycles, expected %0d", last - t0,
                                                       qf_head_cycles()));
        check(busy === 1'b0 && cyc == last + 1, "busy does not fall the cycle after the last lo_vld");
        check(lo_vld === 1'b0, "lo_vld after the last logit");
        nrun++;
    endtask

    initial begin : main
        int word, col, k, mode;
        logic [127:0] d;
        logic [63:0]  v;
        if ($test$plusargs("cfg")) begin : cfg
            $display("QF_HEAD_CFG ng %0d nk %0d", HEAD_NG, HEAD_NK);
            $finish;
        end
        if (!$value$plusargs("vec=%s", vd)) $fatal(1, "need +vec=<vector directory>");
        fc = $fopen({vd, "/cmd.txt"}, "r");
        if (fc == 0) $fatal(1, "cannot open %s/cmd.txt", vd);
        nrun = 0; nlo = 0; nchk = 0; nerr = 0; cyc = 0; label = "reset";
        #T0;
        for (int i = 0; i < 4; i++) tick();
        rst_n = 1;
        tick();
        check(busy === 1'b0 && lo_vld === 1'b0, "busy / lo_vld after reset");
        while ($fscanf(fc, "%s", op) == 1) begin : cmd
            case (op)
                "X": begin : xw
                    if ($fscanf(fc, "%h %h %h", word, col, d) != 3) $fatal(1, "bad X");
                    xm[word][col] = d;
                end
                "W": begin : ww
                    if ($fscanf(fc, "%h %h", word, v) != 2) $fatal(1, "bad W");
                    fcw_we = 1; fcw_addr = 13'(word); fcw_data = v;
                    tick();
                    fcw_we = 0;
                    check(lo_vld === 1'b0, "lo_vld while idle");
                end
                "B": begin : bw
                    if ($fscanf(fc, "%h %h", word, v) != 2) $fatal(1, "bad B");
                    fcb_we = 1; fcb_addr = 7'(word); fcb_data = v[47:0];
                    tick();
                    fcb_we = 0;
                end
                "E": begin : ew
                    if ($fscanf(fc, "%d %h", k, v) != 2) $fatal(1, "bad E");
                    ev[k] = v;
                end
                "G": begin : go
                    if ($fscanf(fc, "%d %s", mode, label) != 2) $fatal(1, "bad G");
                    run_one(mode);
                    if (mode == 2) run_one(0);
                    for (int i = 0; i < 3; i++) begin : idle
                        tick();
                        check(lo_vld === 1'b0 && busy === 1'b0, "activity after the run");
                    end
                end
                default: $fatal(1, "unknown command %s", op);
            endcase
        end
        $display("QF_HEAD_TB logits %0d", nlo);
        $display("QF_HEAD_TB %svectors %0d checks %0d err %0d %s", MODE, nrun, nchk, nerr,
                 (nerr == 0 && nchk > 0 && nlo > 0) ? "PASS" : "FAIL");
        if (nerr != 0 || nchk == 0 || nlo == 0) $fatal(1, "QF_HEAD_TB FAIL");
        $finish;
    end
endmodule

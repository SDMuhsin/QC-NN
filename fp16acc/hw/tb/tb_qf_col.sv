// Self-check bench of qf_col.  Harness: 3 x (ROWS+2) x 8 qf_fx expand a binary16 window into the column's win
// (magnitudes zero-extended to MW bits); the DUT is one qf_col; only its ports are used.  Parameters ROWS, KB, MW, ACC_W
// (run_tb_col.sh: defaults).  Netlist mode (QBT_GLS; qc18bacc/fpga/run.sh blocksim): the DUT is the routed netlist module
// qf_col (no parameters: it keeps those it was synthesised with, checked on its port widths); qf_fx stays RTL.  No
// timescale of its own: run.sh compiles it at 1 us, so the first input change (after T0) and the first clock edge come
// after glbl's 100 ns power-on GSR.
//   +cfg              prints "QF_COL_CFG rows <ROWS> kb <KB> mw <MW> acc_w <ACC_W> lat <qf_pkg::qf_col_lat(KB)>" and stops
//                     (the run script passes these to the generators: the vectors match the compiled bench)
//   +stim=<f> +exp=<f> vectors of gen_col.py (format there): line 1 of stim = "<ROWS> <KB> <ACC_W> <LAT>" (vectors made
//                     for another configuration are refused), then per cycle ctl {rst_n, valid, first, capture, shift},
//                     cd, window (hex); expected per cycle after the clock edge: <defined 0/1> <sh_out hex>
// Every sh_out lane word is compared (!==, so an X fails) after every edge where the vectors define it.
// Prints "QF_COL_TB vectors <N> checks <M> err <E> PASS|FAIL" (netlist mode: "QF_COL_TB GLS vectors ..."); exits non-zero
// on FAIL (also with zero checks).
module tb_qf_col;
    import qf_pkg::*;
    parameter int ROWS  = 16;
    parameter int KB    = 9;
    parameter int MW    = 40;
    parameter int ACC_W = 52;
    localparam int NW   = 3 * (ROWS + 2) * 8;    // window words
    localparam int T0   = 10;                   // time units before the first input change
`ifdef QBT_GLS
    localparam string MODE = "GLS ";
`else
    localparam string MODE = "";
`endif

    logic clk = 0, rst_n, valid, first, capture, shift;
    logic [8*KB-1:0]       cd;
    logic [NW*16-1:0]      h;
    logic [NW*(MW+1)-1:0]  win;
    logic [8*ACC_W-1:0]    sh_out;

    for (genvar q = 0; q < NW; q++) begin : g_fx
        logic [39:0] mag;
        qf_fx u_fx (.h(h[16*q +: 16]), .sgn(win[(MW+1)*q + MW]), .mag);
        assign win[(MW+1)*q +: MW] = MW'(mag);
    end

    qf_col
`ifndef QBT_GLS
        #(.ROWS(ROWS), .KB(KB), .MW(MW), .ACC_W(ACC_W))
`endif
        dut (.clk, .rst_n, .cd, .win, .valid, .first, .capture, .shift, .sh_out);

    logic [4:0]          ctl;
    logic [8*ACC_W-1:0]  e;
    int fs, fe, n, nchk, nerr, d, vr, vk, va, vl;
    string sf, ef;

    initial begin : run
`ifdef QBT_GLS
        if ($bits(dut.cd) != 8*KB || $bits(dut.win) != NW*(MW+1) || $bits(dut.sh_out) != 8*ACC_W)
            $fatal(1, "QF_COL_TB GLS: netlist qf_col ports cd / win / sh_out of %0d / %0d / %0d bits, bench ROWS %0d KB %0d MW %0d ACC_W %0d",
                   $bits(dut.cd), $bits(dut.win), $bits(dut.sh_out), ROWS, KB, MW, ACC_W);
`endif
        if ($test$plusargs("cfg")) begin : cfg
            $display("QF_COL_CFG rows %0d kb %0d mw %0d acc_w %0d lat %0d", ROWS, KB, MW, ACC_W, qf_col_lat(KB));
            $finish;
        end else begin : vectors
            if (!$value$plusargs("stim=%s", sf) || !$value$plusargs("exp=%s", ef)) $fatal(1, "need +stim= +exp=");
            fs = $fopen(sf, "r"); fe = $fopen(ef, "r");
            if (fs == 0 || fe == 0) $fatal(1, "cannot open stim / exp");
            if ($fscanf(fs, "%d %d %d %d", vr, vk, va, vl) != 4 || vr != ROWS || vk != KB || va != ACC_W || vl != qf_col_lat(KB))
                $fatal(1, "QF_COL_TB vectors %s made for rows %0d kb %0d acc_w %0d lat %0d, bench rows %0d kb %0d acc_w %0d lat %0d",
                       sf, vr, vk, va, vl, ROWS, KB, ACC_W, qf_col_lat(KB));
            n = 0; nchk = 0; nerr = 0;
            #T0;
            while ($fscanf(fs, "%h", ctl) == 1) begin : cycle
                if ($fscanf(fs, "%h %h", cd, h) != 2) $fatal(1, "stim short at cycle %0d", n);
                {rst_n, valid, first, capture, shift} = ctl;
                #5 clk = 1;
                #1;
                if ($fscanf(fe, "%d %h", d, e) != 2) $fatal(1, "exp short at cycle %0d", n);
                if (d != 0) begin : cmp
                    for (int i = 0; i < 8; i++) begin : lane
                        nchk++;
                        if (sh_out[ACC_W*i +: ACC_W] !== e[ACC_W*i +: ACC_W]) begin : bad
                            nerr++;
                            if (nerr <= 10) $display("MISMATCH cycle %0d lane %0d sh_out %h exp %h", n, i,
                                                     sh_out[ACC_W*i +: ACC_W], e[ACC_W*i +: ACC_W]);
                        end
                    end
                end
                #4 clk = 0;
                n++;
            end
            $display("QF_COL_TB %svectors %0d checks %0d err %0d %s", MODE, n, nchk, nerr, (nerr == 0 && nchk > 0) ? "PASS" : "FAIL");
            if (nerr != 0 || nchk == 0) $fatal(1, "QF_COL_TB FAIL");
            $finish;
        end
    end
endmodule

// Self-check bench of qf_fx + qf_pe.  Harness: per PE, 8 KB binary16 words -> 8 KB qf_fx -> a (magnitudes zero-
// extended to MW bits); NPE qf_pe in a chain (PE p.sh_in = PE (p+1).sh_out, last sh_in = 0, PE 0 = chain output); all
// PEs share the controls, each has its own words and codes.  Parameters KB, MW, ACC_W, NPE (run_tb.sh: -G).
// Netlist mode (QBT_GLS; qc18bacc/fpga/run.sh blocksim): the PEs are the routed netlist module qf_pe (no parameters:
// it keeps those it was synthesised with, which must be KB / MW / ACC_W here: checked on its port widths); qf_fx stays
// RTL.  No timescale of its own: run.sh compiles it at 1 us, so the first input change (after T0) and the first clock
// edge come after glbl's 100 ns power-on GSR.
//   +cfg              prints "QF_PE_CFG kb <KB> mw <MW> acc_w <ACC_W> npe <NPE> lat <qf_pkg::qf_pe_lat(KB)>" and stops
//                     (the run script passes these to gen.py: the vectors always match the compiled bench)
//   +stim=<f> +exp=<f> vectors of gen.py: per cycle ctl {rst_n, valid, first, capture, shift}, then per PE the words
//                     and codes (hex); expected per PE after the clock edge: <defined 0/1> <sh_out hex>
// Every sh_out lane word of every PE is compared (!==, so an X fails) after every edge where the reference defines it.
// Prints "QF_PE_TB vectors <N> checks <M> err <E> PASS|FAIL" (netlist mode: "QF_PE_TB GLS vectors ..."); exits non-zero
// on FAIL.
module tb_qf_pe;
    import qf_pkg::*;
    parameter int KB    = 9;
    parameter int MW    = 40;
    parameter int ACC_W = 52;
    parameter int NPE   = 2;
    localparam int AW   = KB*8*(MW+1);
    localparam int T0   = 10;               // time units before the first input change
`ifdef QBT_GLS
    localparam string MODE = "GLS ";
`else
    localparam string MODE = "";
`endif

    logic clk = 0, rst_n, valid, first, capture, shift;
    logic [KB*8*16-1:0]  h  [NPE];
    logic [KB*10-1:0]    c  [NPE];
    logic [AW-1:0]       a  [NPE];
    logic [8*ACC_W-1:0]  so [NPE + 1];
    assign so[NPE] = '0;

    for (genvar p = 0; p < NPE; p++) begin : g_pe
        for (genvar n = 0; n < KB*8; n++) begin : g_fx
            logic [39:0] mag;
            qf_fx u_fx (.h(h[p][16*n +: 16]), .sgn(a[p][(MW+1)*n + MW]), .mag);
            assign a[p][(MW+1)*n +: MW] = MW'(mag);
        end
        qf_pe
`ifndef QBT_GLS
            #(.KB(KB), .MW(MW), .ACC_W(ACC_W))
`endif
            u_pe (.clk, .rst_n, .a(a[p]), .c(c[p]), .valid, .first, .capture, .shift, .sh_in(so[p+1]), .sh_out(so[p]));
    end

    logic [4:0]          ctl;
    logic [8*ACC_W-1:0]  e;
    int fs, fe, n, nchk, nerr, d;
    string sf, ef;

    initial begin : run
`ifdef QBT_GLS
        if ($bits(g_pe[0].u_pe.a) != AW || $bits(g_pe[0].u_pe.c) != KB*10 || $bits(g_pe[0].u_pe.sh_out) != 8*ACC_W)
            $fatal(1, "QF_PE_TB GLS: netlist qf_pe ports a / c / sh_out of %0d / %0d / %0d bits, bench KB %0d MW %0d ACC_W %0d",
                   $bits(g_pe[0].u_pe.a), $bits(g_pe[0].u_pe.c), $bits(g_pe[0].u_pe.sh_out), KB, MW, ACC_W);
`endif
        if ($test$plusargs("cfg")) begin
            $display("QF_PE_CFG kb %0d mw %0d acc_w %0d npe %0d lat %0d", KB, MW, ACC_W, NPE, qf_pe_lat(KB));
            $finish;
        end
        if (!$value$plusargs("stim=%s", sf) || !$value$plusargs("exp=%s", ef)) $fatal(1, "need +stim= +exp=");
        fs = $fopen(sf, "r"); fe = $fopen(ef, "r");
        if (fs == 0 || fe == 0) $fatal(1, "cannot open stim / exp");
        n = 0; nchk = 0; nerr = 0;
        #T0;
        while ($fscanf(fs, "%h", ctl) == 1) begin : cycle
            for (int p = 0; p < NPE; p++) begin : rd
                if ($fscanf(fs, "%h %h", h[p], c[p]) != 2) $fatal(1, "stim short at cycle %0d", n);
            end
            {rst_n, valid, first, capture, shift} = ctl;
            #5 clk = 1;
            #1;
            for (int p = 0; p < NPE; p++) begin : chk
                if ($fscanf(fe, "%d %h", d, e) != 2) $fatal(1, "exp short at cycle %0d", n);
                if (d != 0) begin : cmp
                    for (int i = 0; i < 8; i++) begin : lane
                        nchk++;
                        if (so[p][ACC_W*i +: ACC_W] !== e[ACC_W*i +: ACC_W]) begin : bad
                            nerr++;
                            if (nerr <= 10) $display("MISMATCH cycle %0d PE %0d lane %0d sh_out %h exp %h", n, p, i,
                                                     so[p][ACC_W*i +: ACC_W], e[ACC_W*i +: ACC_W]);
                        end
                    end
                end
            end
            #4 clk = 0;
            n++;
        end
        $display("QF_PE_TB %svectors %0d checks %0d err %0d %s", MODE, n, nchk, nerr, (nerr == 0 && nchk > 0) ? "PASS" : "FAIL");
        if (nerr != 0 || nchk == 0) $fatal(1, "QF_PE_TB FAIL");
        $finish;
    end
endmodule

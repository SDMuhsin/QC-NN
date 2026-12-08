// Self-check bench of qf_lane; the DUT is instantiated without parameters and observed only at its ports.
// Netlist mode (QBT_GLS; qc18bacc/fpga/run.sh blocksim): the DUT is the routed netlist module qf_lane (no parameters).
// No timescale of its own (the flow compiles at 1 us): the first input change comes after T0, i.e. after glbl's
// 100 ns power-on GSR.
//   +cfg       prints "QF_LANE_CFG lat <qf_pkg::qf_lane_lat()>" and stops (the run script gives the latency to
//              gen_lane.py, which writes the same line to cfg.txt; a vector directory with another line is refused)
//   +vec=<d>   vectors of gen_lane.py in <d>: stim.txt per cycle ctl {rst_n, vld}, acc gm gs h r relu (hex);
//              exp.txt after that cycle's clock edge: y_vld, y (hex), sat
// After every edge y_vld is compared with the expected (delayed, reset-cleared) valid, and with y_vld = 1 y and sat
// are compared, all with !==.  Last line "QF_LANE_TB vectors <N> checks <M> err <E> PASS|FAIL" (netlist mode:
// "QF_LANE_TB GLS vectors ..."; N = cycles with vld = 1, M = comparisons); exits non-zero on FAIL; zero checked
// outputs is a FAIL.
module tb_qf_lane;
    import qf_pkg::*;
    localparam int T0 = 10;             // time units before the first input change
`ifdef QBT_GLS
    localparam string MODE = "GLS ";
`else
    localparam string MODE = "";
`endif

    logic               clk = 0, rst_n, vld, relu, y_vld, sat;
    logic signed [51:0] acc;
    logic signed [17:0] gm;
    logic [5:0]         gs;
    logic signed [31:0] h;
    logic [15:0]        r, y;

    qf_lane u_dut (.clk, .rst_n, .vld, .acc, .gm, .gs, .h, .r, .relu, .y_vld, .y, .sat);

    logic [1:0]  ctl;
    logic        e_vld, e_sat;
    logic [15:0] e_y;
    int fs, fe, n, nvec, nout, nchk, nerr;
    string vd;

    initial begin : run
        if ($test$plusargs("cfg")) begin : cfg
            $display("QF_LANE_CFG lat %0d", qf_lane_lat());
            $finish;
        end
        if (!$value$plusargs("vec=%s", vd)) $fatal(1, "need +vec=<vector directory>");
        fs = $fopen({vd, "/stim.txt"}, "r"); fe = $fopen({vd, "/exp.txt"}, "r");
        if (fs == 0 || fe == 0) $fatal(1, "cannot open %s/stim.txt, exp.txt", vd);
        n = 0; nvec = 0; nout = 0; nchk = 0; nerr = 0;
        #T0;
        while ($fscanf(fs, "%h %h %h %h %h %h %h", ctl, acc, gm, gs, h, r, relu) == 7) begin : cycle
            {rst_n, vld} = ctl;
            nvec += int'(ctl == 2'b11);
            #5 clk = 1;
            #1;
            if ($fscanf(fe, "%d %h %d", e_vld, e_y, e_sat) != 3) $fatal(1, "exp short at cycle %0d", n);
            nchk++;
            if (y_vld !== e_vld) begin : bad_vld
                nerr++;
                if (nerr <= 10) $display("MISMATCH cycle %0d y_vld %b exp %b", n, y_vld, e_vld);
            end
            if (e_vld) begin : cmp
                nout++;
                nchk += 2;
                if (y !== e_y || sat !== e_sat) begin : bad_y
                    nerr++;
                    if (nerr <= 10) $display("MISMATCH cycle %0d y %h sat %b exp %h %b", n, y, sat, e_y, e_sat);
                end
            end
            #4 clk = 0;
            n++;
        end
        $display("QF_LANE_TB %svectors %0d checks %0d err %0d %s", MODE, nvec, nchk, nerr,
                 (nerr == 0 && nout > 0) ? "PASS" : "FAIL");
        if (nerr != 0 || nout == 0) $fatal(1, "QF_LANE_TB FAIL");
        $finish;
    end
endmodule

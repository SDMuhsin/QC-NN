// Self-check bench of qf_lane (Verilator --binary); the DUT is instantiated without parameters and observed only at
// its ports, so the same bench runs on a netlist.
//   +lat               prints "QF_LANE_LAT <qf_pkg::qf_lane_lat()>" and stops (the run script passes it to gen_lane.py)
//   +stim=<f> +exp=<f> vectors of gen_lane.py: per cycle ctl {rst_n, vld}, acc gm gs h r relu (hex); expected after
//                      that cycle's clock edge: y_vld, y (hex), sat
// After every edge y_vld is compared with the expected (delayed, reset-cleared) valid, and with y_vld = 1 y and sat
// are compared, all with !==.  Prints "QF_LANE_TB vectors <N> checks <M> err <E> PASS|FAIL" (N = cycles with
// vld = 1, M = comparisons); exits non-zero on FAIL; zero checked outputs is a FAIL.
module tb_qf_lane;
    import qf_pkg::*;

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
    string sf, ef;

    initial begin : run
        if ($test$plusargs("lat")) begin : lat
            $display("QF_LANE_LAT %0d", qf_lane_lat());
            $finish;
        end
        if (!$value$plusargs("stim=%s", sf) || !$value$plusargs("exp=%s", ef)) $fatal(1, "need +stim= +exp=");
        fs = $fopen(sf, "r"); fe = $fopen(ef, "r");
        if (fs == 0 || fe == 0) $fatal(1, "cannot open stim / exp");
        n = 0; nvec = 0; nout = 0; nchk = 0; nerr = 0;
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
        $display("QF_LANE_TB vectors %0d checks %0d err %0d %s", nvec, nchk, nerr,
                 (nerr == 0 && nout > 0) ? "PASS" : "FAIL");
        if (nerr != 0 || nout == 0) $fatal(1, "QF_LANE_TB FAIL");
        $finish;
    end
endmodule

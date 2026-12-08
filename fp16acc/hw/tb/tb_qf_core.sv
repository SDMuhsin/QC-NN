// Self-check bench of qf_core.  The DUT is one qf_core; only its ports are used.  Netlist mode (QBT_GLS;
// qc18bacc/fpga/run.sh blocksim): the DUT is the routed netlist module qf_core as is (port widths checked).  No timescale
// of its own: run.sh compiles it at 1 us, so the first input change (after T0) and the first clock edge come after
// glbl's 100 ns power-on GSR.
//   +cfg              prints "QF_CORE_CFG lat <qf_core_lat()> col_lat <qf_col_lat(9)> lane_lat <qf_lane_lat()>" and
//                     stops (the run script passes these to the generators: the vectors match the compiled bench)
//   +stim=<f> +exp=<f> vectors of gen_core.py (format there): both files start with "<LAT> <COL_LAT> <LANE_LAT> <N>"
//                     (vectors made for another latency are refused) and must hold exactly N cycle lines (a short or a
//                     long file fails)
// Every cycle, after the clock edge, y_vld is compared with the expected valid; on every expected valid also y (per
// channel), y_tag and y_sat; all with !== (an X fails).
// Prints "QF_CORE_TB vectors <N> checks <M> err <E> PASS|FAIL" (netlist mode: "QF_CORE_TB GLS vectors ..."); exits
// non-zero on FAIL (also with zero checks).
module tb_qf_core;
    import qf_pkg::*;
    localparam int NW = 3 * 18 * 8;                 // window words
    localparam int T0 = 10;                         // time units before the first input change
`ifdef QBT_GLS
    localparam string MODE = "GLS ";
`else
    localparam string MODE = "";
`endif

    logic clk = 0, rst_n, pe_valid, pe_first, pe_capture, pe_shift, ln_vld, ln_relu;
    logic [NW*16-1:0] win16;
    logic [71:0]      cd;
    logic [15:0]      ln_tag;
    logic [8*56-1:0]  ln_par;
    logic [8*16-1:0]  ln_res;
    logic             y_vld, y_sat;
    logic [15:0]      y_tag;
    logic [8*16-1:0]  y;

    qf_core dut (.clk, .rst_n, .win16, .cd, .pe_valid, .pe_first, .pe_capture, .pe_shift, .ln_vld, .ln_tag, .ln_relu,
                 .ln_par, .ln_res, .y_vld, .y_tag, .y, .y_sat);

    logic [6:0]      ctl;
    logic            ev, es;
    logic [15:0]     et;
    logic [8*16-1:0] ey;
    int fs, fe, n, ncyc, nchk, nerr, h1, h2, h3, h4, h5, h6, h7, h8, extra;
    string sf, ef;

    task automatic miss(input string what, input logic [15:0] got, input logic [15:0] want);
        nerr++;
        if (nerr <= 10) $display("MISMATCH cycle %0d %s %h exp %h", n, what, got, want);
    endtask

    initial begin : run
`ifdef QBT_GLS
        if ($bits(dut.win16) != NW*16 || $bits(dut.ln_par) != 8*56 || $bits(dut.y) != 8*16 || $bits(dut.y_tag) != 16)
            $fatal(1, "QF_CORE_TB GLS: netlist qf_core ports win16 / ln_par / y / y_tag of %0d / %0d / %0d / %0d bits",
                   $bits(dut.win16), $bits(dut.ln_par), $bits(dut.y), $bits(dut.y_tag));
`endif
        if ($test$plusargs("cfg")) begin : cfg
            $display("QF_CORE_CFG lat %0d col_lat %0d lane_lat %0d", qf_core_lat(), qf_col_lat(9), qf_lane_lat());
            $finish;
        end else begin : vectors
            if (!$value$plusargs("stim=%s", sf) || !$value$plusargs("exp=%s", ef)) $fatal(1, "need +stim= +exp=");
            fs = $fopen(sf, "r"); fe = $fopen(ef, "r");
            if (fs == 0 || fe == 0) $fatal(1, "cannot open stim / exp");
            if ($fscanf(fs, "%d %d %d %d", h1, h2, h3, h4) != 4 || $fscanf(fe, "%d %d %d %d", h5, h6, h7, h8) != 4 ||
                h1 != qf_core_lat() || h2 != qf_col_lat(9) || h3 != qf_lane_lat() || h4 < 1 ||
                {h5, h6, h7, h8} != {h1, h2, h3, h4})
                $fatal(1, "QF_CORE_TB vectors %s / %s made for lat %0d / %0d col_lat %0d / %0d lane_lat %0d / %0d, %0d / %0d cycles; bench lat %0d col_lat %0d lane_lat %0d",
                       sf, ef, h1, h5, h2, h6, h3, h7, h4, h8, qf_core_lat(), qf_col_lat(9), qf_lane_lat());
            ncyc = h4;
            n = 0; nchk = 0; nerr = 0;
            #T0;
            while (n < ncyc) begin : cycle
                if ($fscanf(fs, "%h %h %h %h %h %h", ctl, ln_tag, cd, win16, ln_par, ln_res) != 6)
                    $fatal(1, "QF_CORE_TB stim short at cycle %0d of %0d", n, ncyc);
                {rst_n, pe_valid, pe_first, pe_capture, pe_shift, ln_vld, ln_relu} = ctl;
                #5 clk = 1;
                #1;
                if ($fscanf(fe, "%d %d %h %h", ev, es, et, ey) != 4)
                    $fatal(1, "QF_CORE_TB exp short at cycle %0d of %0d", n, ncyc);
                nchk++;
                if (y_vld !== ev) miss("y_vld", 16'(y_vld), 16'(ev));
                if (ev) begin : data
                    nchk += 10;
                    if (y_tag !== et) miss("y_tag", y_tag, et);
                    if (y_sat !== es) miss("y_sat", 16'(y_sat), 16'(es));
                    for (int i = 0; i < 8; i++) begin : chan
                        if (y[16*i +: 16] !== ey[16*i +: 16]) miss($sformatf("y[%0d]", i), y[16*i +: 16], ey[16*i +: 16]);
                    end
                end
                #4 clk = 0;
                n++;
            end
            if ($fscanf(fs, "%h", extra) == 1 || $fscanf(fe, "%h", extra) == 1)
                $fatal(1, "QF_CORE_TB stim / exp longer than its %0d cycles", ncyc);
            $display("QF_CORE_TB %svectors %0d checks %0d err %0d %s", MODE, n, nchk, nerr, (nerr == 0 && nchk > 0) ? "PASS" : "FAIL");
            if (nerr != 0 || nchk == 0) $fatal(1, "QF_CORE_TB FAIL");
            $finish;
        end
    end
endmodule

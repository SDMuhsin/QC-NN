// Bench of rqw_lane (Verilator --binary) on the vectors of gen_rqw.py:
//   +stim=<file>  per cycle: vld acc sgn bias m k omode r t   (hex; the late fields omode / r / t belong to the element RQW_LATE cycles earlier)
//   +exp=<file>   per valid element, in order: y b            (hex)
// The bench presents the early fields of cycle n at cycle n and delays the late fields by RQW_LATE cycles; every valid output is compared with the next
// expected row.  After the last line RQW_LAT + 2 idle cycles flush the pipeline.  Prints "RQW_TB ... PASS | FAIL" (PASS: 0 mismatches and as many
// outputs as valid inputs).
module tb_rqw;
    import rqw_pkg::*;
    logic clk = 0, rst_n = 0, vld = 0, sgn = 0, vld_o, b_o;
    logic signed [18:0] acc = 0, r = 0, y_o, ey;
    logic signed [19:0] bias = 0;
    logic        [30:0] m = 0;
    logic        [5:0]  k = 0;
    logic        [1:0]  omode = 0;
    logic signed [20:0] t = 0;
    logic        [1:0]  l_om [RQW_LATE];
    logic [18:0] l_r [RQW_LATE];
    logic [20:0] l_t [RQW_LATE];
    int fs, fe, n, nin, nout, nerr, i;
    logic eb;
    string sf, ef;

    rqw_lane dut (.*);

    // one clock cycle: late fields of the element RQW_LATE cycles ago, rising edge, compare a valid output with the next expected row
    task automatic cycle(input logic [1:0] f_o, input logic [18:0] f_r, input logic [20:0] f_t);
        omode = l_om[RQW_LATE-1]; r = l_r[RQW_LATE-1]; t = l_t[RQW_LATE-1];
        for (i = RQW_LATE - 1; i > 0; i--) begin l_om[i] = l_om[i-1]; l_r[i] = l_r[i-1]; l_t[i] = l_t[i-1]; end
        l_om[0] = f_o; l_r[0] = f_r; l_t[0] = f_t;
        #5 clk = 1;
        #1;
        if (vld_o) begin
            if ($fscanf(fe, "%h %h\n", ey, eb) != 2) $fatal(1, "exp file short at cycle %0d", n);
            nout++;
            if (y_o !== ey || b_o !== eb) begin
                nerr++;
                if (nerr <= 10) $display("MISMATCH cycle %0d y %0d b %b exp %0d %b", n, y_o, b_o, ey, eb);
            end
        end
        #4 clk = 0;
        n++;
    endtask

    logic f_v;
    logic [18:0] f_r;
    logic [20:0] f_t;
    logic [1:0]  f_o;
    initial begin
        if (!$value$plusargs("stim=%s", sf) || !$value$plusargs("exp=%s", ef)) $fatal(1, "need +stim= +exp=");
        fs = $fopen(sf, "r"); fe = $fopen(ef, "r");
        if (fs == 0 || fe == 0) $fatal(1, "cannot open stim / exp");
        n = 0; nin = 0; nout = 0; nerr = 0;
        for (i = 0; i < RQW_LATE; i++) begin l_om[i] = 0; l_r[i] = 0; l_t[i] = 0; end
        repeat (3) begin #5 clk = 1; #5 clk = 0; end
        rst_n = 1;
        while ($fscanf(fs, "%h %h %h %h %h %h %h %h %h\n", f_v, acc, sgn, bias, m, k, f_o, f_r, f_t) == 9) begin
            vld = f_v;
            if (f_v) nin++;
            cycle(f_o, f_r, f_t);
        end
        repeat (RQW_LAT + 2) begin
            vld = 0;
            cycle(2'd0, 19'd0, 21'd0);
        end
        $display("RQW_TB cycles %0d inputs %0d outputs %0d errors %0d %s", n, nin, nout, nerr, (nerr == 0 && nin == nout && nin > 0) ? "PASS" : "FAIL");
        $finish;
    end
endmodule

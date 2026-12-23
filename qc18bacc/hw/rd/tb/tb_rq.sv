// Bench of rq_lane (Verilator --binary) on the vectors of hw/tb/gen_f.py (stim.txt / exp.txt), unchanged files:
//   +stim=<file>  per cycle: ctl{rst_n, vld, relu, sgn} acc bias lo hi m sh h sv rmode omode t, hex
//   +exp=<file>   per cycle after the clock edge, golden latency 3: <defined> <vld_o> <y_o hex> <b_o>
// gen_f.py presents the late fields one cycle after the early ones and expects the result after 3 edges; rq_lane takes the late
// fields at n + RQ_LATE and answers after RQ_LAT edges.  The bench therefore delays the late fields by RQ_LATE - 1 cycles and
// compares with the expected row of RQ_LAT - 3 cycles earlier.  lo / hi / relu are not ports of rq_lane; relu is checked against
// the lane contract instead (ReLU only together with omode 2, h = 0, rmode 0).
// Prints "RQ_TB ... PASS | FAIL".
module tb_rq;
    import rq_pkg::*;
    localparam int MW = 28, XD = RQ_LAT - 3, LD = RQ_LATE - 1;
    logic clk = 0, rst_n, vld, sgn, relu, vld_o, b_o;
    logic signed [19:0] acc;
    logic signed [15:0] bias, lo, hi, h, t, hf, tf;
    logic        [MW-1:0] m;
    logic        [3:0]  sel, shf;
    logic signed [16:0] sv, svf, y_o;
    logic        [1:0]  rmode, omode, rmf, omf;
    logic [3:0] ctl;
    // late fields of the last LD lines, expected rows of the last XD lines
    logic [3:0] l_sel [LD];  logic signed [15:0] l_h [LD], l_t [LD];  logic signed [16:0] l_sv [LD];  logic [1:0] l_rm [LD], l_om [LD];
    logic        x_d [XD], x_v [XD], x_b [XD];
    logic signed [16:0] x_y [XD];
    logic        ev, eb, relu_d;
    logic signed [16:0] ey;
    int fs, fe, n, nchk, nerr, nct, d, i;
    string sf, ef;

    rq_lane #(.MW(MW)) dut (.*);

    initial begin
        if (!$value$plusargs("stim=%s", sf) || !$value$plusargs("exp=%s", ef)) $fatal(1, "need +stim= +exp=");
        fs = $fopen(sf, "r"); fe = $fopen(ef, "r");
        if (fs == 0 || fe == 0) $fatal(1, "cannot open stim / exp");
        n = 0; nchk = 0; nerr = 0; nct = 0; relu_d = 0;
        for (i = 0; i < LD; i++) begin l_sel[i] = 0; l_h[i] = 0; l_t[i] = 0; l_sv[i] = 0; l_rm[i] = 0; l_om[i] = 0; end
        for (i = 0; i < XD; i++) begin x_d[i] = 0; x_v[i] = 0; x_b[i] = 0; x_y[i] = 0; end
        while ($fscanf(fs, "%h %h %h %h %h %h %h %h %h %h %h %h\n", ctl, acc, bias, lo, hi, m, shf, hf, svf, rmf, omf, tf)
               == 12) begin
            {rst_n, vld, relu, sgn} = ctl;
            if (relu_d && !(omf == 2 && hf == 0 && rmf == 0)) begin
                nct++;
                if (nct <= 10) $display("CONTRACT relu cycle %0d omode %0d h %0d rmode %0d", n, omf, hf, rmf);
            end
            relu_d = relu;
            sel = l_sel[LD-1]; h = l_h[LD-1]; sv = l_sv[LD-1]; rmode = l_rm[LD-1]; omode = l_om[LD-1]; t = l_t[LD-1];
            for (i = LD - 1; i > 0; i--) begin
                l_sel[i] = l_sel[i-1]; l_h[i] = l_h[i-1]; l_sv[i] = l_sv[i-1]; l_rm[i] = l_rm[i-1]; l_om[i] = l_om[i-1];
                l_t[i] = l_t[i-1];
            end
            l_sel[0] = shf; l_h[0] = hf; l_sv[0] = svf; l_rm[0] = rmf; l_om[0] = omf; l_t[0] = tf;
            #5 clk = 1;
            #1;
            if ($fscanf(fe, "%d %h %h %h\n", d, ev, ey, eb) != 4) $fatal(1, "exp file short at cycle %0d", n);
            if (x_d[XD-1]) begin
                nchk++;
                if (vld_o !== x_v[XD-1] || y_o !== x_y[XD-1] || b_o !== x_b[XD-1]) begin
                    nerr++;
                    if (nerr <= 10) $display("MISMATCH cycle %0d vld %b y %h b %b exp %b %h %b", n, vld_o, y_o, b_o,
                                             x_v[XD-1], x_y[XD-1], x_b[XD-1]);
                end
            end
            for (i = XD - 1; i > 0; i--) begin x_d[i] = x_d[i-1]; x_v[i] = x_v[i-1]; x_y[i] = x_y[i-1]; x_b[i] = x_b[i-1]; end
            x_d[0] = (d != 0); x_v[0] = ev; x_y[0] = ey; x_b[0] = eb;
            #4 clk = 0;
            n++;
        end
        $display("RQ_TB MW=%0d cycles %0d checked %0d errors %0d contract %0d %s", MW, n, nchk, nerr, nct,
                 (nerr == 0 && nct == 0 && nchk > 0) ? "PASS" : "FAIL");
        $finish;
    end
endmodule

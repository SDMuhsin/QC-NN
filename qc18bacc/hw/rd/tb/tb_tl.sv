// tb_tl: exhaustive bench of the threshold lane eng_tl (the comparator side of compile/binthr.py): every threshold thr in [-2^10, 2^10] (12 b signed) x both directions (channel j has inv = j & 1)
// x every raw sum in [-2^10, 2^10 - 1] (11 b signed), 8 channels in parallel = 2049 x 2 x 2048 compares against b = (acc >= thr) ^ inv.  PASS = 0 mismatches and every result seen.
module tb_tl;
    localparam int ACC_W = 11, TW = ACC_W + 1, RWD = TW + 1, LO = -(1 << (ACC_W - 1)), HI = (1 << (ACC_W - 1)) - 1;
    logic clk = 1'b0, rst_n = 1'b0;
    always #5 clk = ~clk;

    logic                o_vld = 1'b0, tp_we = 1'b0, by_v, ok_start;
    logic [8*ACC_W-1:0]  o_sum = '0;
    logic [8*RWD-1:0]    tp_data = '0;
    logic [0:0]          tp_addr = '0;
    logic [0:0]          by_g;
    logic [0:0]          by_x;
    logic [7:0]          by_d;
    eng_tl #(.ACC_W(ACC_W), .GWK(1), .GWG(1), .PXT(1)) dut (
        .clk, .rst_n, .cfg_g0(1'b0), .cfg_nout(6'd1), .ok_start, .o_vld, .o_sum, .tp_we, .tp_addr, .tp_data, .by_v, .by_g, .by_x, .by_d);

    // expected byte, delayed to the sampling edge of the result (lane latency 2 + the bench's own sampling)
    logic [7:0] exp_d [0:2];
    logic       exp_v [0:2];
    logic [7:0] ref_now;
    integer mism = 0, seen = 0, t, a, j;
    logic signed [TW-1:0] th;
    always @(posedge clk) begin
        exp_d[1] <= exp_d[0]; exp_v[1] <= exp_v[0];
        exp_d[2] <= exp_d[1]; exp_v[2] <= exp_v[1];
        if (by_v) begin
            seen <= seen + 1;
            if (!exp_v[2] || by_d !== exp_d[2]) mism <= mism + 1;
        end else if (exp_v[2]) mism <= mism + 1;
    end

    initial begin
        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        exp_v[0] = 1'b0; exp_d[0] = '0;
        for (t = -(1 << (ACC_W - 1)); t <= (1 << (ACC_W - 1)); t++) begin
            th = TW'(t);
            for (j = 0; j < 8; j++) tp_data[RWD*j +: RWD] = {j[0], th};
            @(negedge clk); tp_we = 1'b1;
            @(negedge clk); tp_we = 1'b0;
            repeat (3) @(negedge clk);
            for (a = LO; a <= HI; a++) begin
                for (j = 0; j < 8; j++) o_sum[ACC_W*j +: ACC_W] = ACC_W'(a);
                for (j = 0; j < 8; j++) ref_now[j] = ((a >= t) ^ j[0]);
                o_vld = 1'b1; exp_v[0] = 1'b1; exp_d[0] = ref_now;
                @(negedge clk);
            end
            o_vld = 1'b0; exp_v[0] = 1'b0;
            repeat (3) @(negedge clk);
        end
        $display("TL_TB seen %0d of %0d, mismatches %0d", seen, 2049 * 2048, mism);
        if (mism == 0 && seen == 2049 * 2048) $display("TL_TB PASS"); else $display("TL_TB FAIL");
        $finish;
    end
endmodule

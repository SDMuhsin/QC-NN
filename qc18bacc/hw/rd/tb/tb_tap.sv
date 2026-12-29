// tb_tap: stream checker of the chip bench (tb_chip): compares every word of one valid / ready stream inside rd_chip, in order and over its full width,
// with the golden words of gen_chip.py (+dir=DIR: taps.txt "name words width", t_<name>.mem; name = NAME, or NAME followed by IDX when IDX >= 0).
// At the end of the simulation it prints  TAP <name> PASS|FAIL words <seen> of <expected> [mismatches, extra words, first mismatch].
module tb_tap #(
    parameter string NAME = "",
    parameter int    W    = 32,
    parameter int    IDX  = -1
) (
    input  logic         clk,
    input  logic         vld,
    input  logic         rdy,
    input  logic [W-1:0] data
);
    logic [W-1:0] gold [$];
    integer n_exp = -1, seen = 0, mism = 0, extra = 0, first = -1;
    logic [W-1:0] first_got, first_exp;
    string name;
    initial begin
        string dir, nm;
        integer f, n, w, r;
        logic [W-1:0] v;
        name = (IDX < 0) ? NAME : $sformatf("%s%0d", NAME, IDX);
        if (!$value$plusargs("dir=%s", dir)) $fatal(1, "+dir=DIR missing");
        f = $fopen({dir, "/taps.txt"}, "r");
        while ($fscanf(f, "%s %d %d\n", nm, n, w) == 3) if (nm == name) n_exp = n;
        $fclose(f);
        if (n_exp < 0) $fatal(1, "tap %s not in taps.txt", name);
        f = $fopen({dir, "/t_", name, ".mem"}, "r");
        for (int i = 0; i < n_exp; i++) begin
            r = $fscanf(f, "%h\n", v);
            gold.push_back(v);
        end
        $fclose(f);
    end
    always @(posedge clk)
        if (vld && rdy) begin
            if (seen >= n_exp) extra = extra + 1;
            else if (data !== gold[seen]) begin
                if (mism == 0) begin first = seen; first_got = data; first_exp = gold[seen]; end
                mism = mism + 1;
            end
            seen = seen + 1;
        end
    final begin
        if (mism == 0 && extra == 0 && seen == n_exp) $display("TAP %s PASS words %0d of %0d", name, seen, n_exp);
        else $display("TAP %s FAIL words %0d of %0d mismatches %0d extra %0d%s", name, seen, n_exp, mism, extra,
                      first >= 0 ? $sformatf(" first at word %0d: %h exp %h", first, first_got, first_exp) : "");
    end
endmodule

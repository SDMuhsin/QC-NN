// eng_bcast: registered, replicated broadcast tree of a wide bus: `q[c]` = `d` delayed by ST clock cycles, one copy per consumer group c.
// With NC > 1 the stages form a fanout-limited tree: the last stage holds NC copies, every earlier stage ceil(n / FB) copies of the n of the next one,
// copy c of a stage (n copies) loading from copy c m / n of the stage before (m copies; stage 0 from `d`): every copy drives a contiguous, balanced
// range of at most FB copies (FB = FO, or less with BAL; consumer groups are numbered along the PE chain, so a range is one region and each hop is short).  The copies are
// DONT_TOUCH: they are equivalent registers, which synthesis (keep_equivalent_registers) keeps but placement would otherwise merge back
// (equivalent driver rewiring); then every bit of `q[c]` must have a load.  With NC = 1 the stages stay free for fanout replication by
// phys_opt, and bits that are not used are removed.  Every stage is a routing register: flip-flops, never an SRL (a chain of ST >= 3 plain
// registers would otherwise be inferred as one).  BAL = 1 spreads the fanout over all ST stages: every copy drives at most FB copies, the smallest
// fanout (>= 2, <= FO) whose ST - 1 hops still reach NC copies, so a tree with stages to spare has shorter hops near the leaves.
module eng_bcast #(
    parameter int W   = 8,
    parameter int NC  = 1,
    parameter int ST  = 2,
    parameter int FO  = 6,
    parameter bit BAL = 1'b0
) (
    input  logic          clk,
    input  logic [W-1:0]  d,
    output logic [W-1:0]  q [NC]
);
    function automatic int bfo();                          // fanout per copy
        int r = FO;
        for (int f = FO - 1; f >= 2; f--) begin
            int p = 1;
            for (int k = 1; k < ST; k++) p = p * f;
            if (p >= NC) r = f;
        end
        return BAL ? r : FO;
    endfunction
    localparam int FB = bfo();
    function automatic int ncopy(input int s);            // copies of tree stage s
        int n = NC;
        for (int k = ST - 1; k > s; k--) n = (n + FB - 1) / FB;
        return n;
    endfunction
    if (NC > 1) begin : g_tree
        wire  [W-1:0] t [ST][NC];                         // t[s][c]: copy c of stage s (c < ncopy(s))
        for (genvar s = 0; s < ST; s++) begin : g_s
            for (genvar c = 0; c < ncopy(s); c++) begin : g_c
                (* dont_touch = "true", shreg_extract = "no" *) logic [W-1:0] r;
                if (s == 0) begin : g_in
                    always_ff @(posedge clk) r <= d;
                end else begin : g_up
                    always_ff @(posedge clk) r <= t[s-1][c * ncopy(s - 1) / ncopy(s)];
                end
                assign t[s][c] = r;
            end
        end
        for (genvar c = 0; c < NC; c++) begin : g_q
            assign q[c] = t[ST-1][c];
        end
    end else begin : g_one
        (* shreg_extract = "no" *) logic [W-1:0] r [ST];
        always_ff @(posedge clk) begin
            r[0] <= d;
            for (int s = 1; s < ST; s++) r[s] <= r[s-1];
        end
        assign q[0] = r[ST-1];
    end
endmodule

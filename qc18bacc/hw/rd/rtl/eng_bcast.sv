// eng_bcast: registered, replicated broadcast tree of a wide bus: `q[c]` = `d` delayed by ST clock cycles, one copy per consumer group c.
// Stage 1 holds NC copies (one per group, each loaded from `d`), every further stage a copy per group loaded from the same group's previous copy, so
// no register drives more than one register per group stage and the last stage drives only the loads of its own group.  The copies are kept apart
// (keep) so synthesis does not merge them back into one high-fanout register.  Bits of `q[c]` that group c does not use are removed as unused.
module eng_bcast #(
    parameter int W  = 8,
    parameter int NC = 1,
    parameter int ST = 2
) (
    input  logic          clk,
    input  logic [W-1:0]  d,
    output logic [W-1:0]  q [NC]
);
    (* keep = "true" *) logic [W-1:0] r [ST][NC];
    always_ff @(posedge clk)
        for (int c = 0; c < NC; c++) begin
            r[0][c] <= d;
            for (int s = 1; s < ST; s++) r[s][c] <= r[s-1][c];
        end
    for (genvar c = 0; c < NC; c++) begin : g_c
        assign q[c] = r[ST-1][c];
    end
endmodule

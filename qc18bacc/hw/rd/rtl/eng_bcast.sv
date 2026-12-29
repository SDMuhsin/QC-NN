// eng_bcast: registered, replicated broadcast tree of a wide bus: `q[c]` = `d` delayed by ST clock cycles, one copy per consumer group c.
// Stage 1 holds NC copies (one per group, each loaded from `d`), every further stage a copy per group loaded from the same group's previous copy, so
// no register drives more than one register per group stage and the last stage drives only the loads of its own group.  With NC > 1 the copies
// are DONT_TOUCH: they are equivalent registers, which synthesis (keep_equivalent_registers) keeps but placement would otherwise merge back
// (equivalent driver rewiring); then every bit of `q[c]` must have a load.  With NC = 1 the stages stay free for fanout replication by phys_opt,
// and bits that are not used are removed.
module eng_bcast #(
    parameter int W  = 8,
    parameter int NC = 1,
    parameter int ST = 2
) (
    input  logic          clk,
    input  logic [W-1:0]  d,
    output logic [W-1:0]  q [NC]
);
    for (genvar c = 0; c < NC; c++) begin : g_c
        if (NC > 1) begin : g_rep
            (* dont_touch = "true" *) logic [ST*W-1:0] r;
            always_ff @(posedge clk) r <= {r[0 +: (ST-1)*W], d};
            assign q[c] = r[(ST-1)*W +: W];
        end else begin : g_one
            logic [ST*W-1:0] r;
            always_ff @(posedge clk) r <= {r[0 +: (ST-1)*W], d};
            assign q[c] = r[(ST-1)*W +: W];
        end
    end
endmodule

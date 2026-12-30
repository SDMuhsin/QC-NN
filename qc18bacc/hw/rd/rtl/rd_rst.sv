// rd_rst: two-level reset tree of the chip (rd_chip).  The reset input (active low, asynchronous to clk) passes a 2-register synchroniser and one root
// register; level 1: one registered replica per group of GS consecutive engines (pipeline neighbours, so a group sits in one region of the die); level 2:
// per engine ST registered stages fed by its group's replica, the last two with a fanout limit (synthesis replicates the last stage per 48 loads, so each
// copy sits next to its loads: a FIFO read-address copy or a counter of the engine, and the stage before it per 6 of those copies, so no single register
// drives the copies across the engine; the stages before give the copies room to spread).  Every engine gets its own copy rst_n[e]; the engines reset
// control state only.  Root fanout NE / GS, group fanout GS.  The group replicas and the engine stages before the last two are equivalent registers:
// DONT_TOUCH, so implementation does not merge them (equivalent driver rewiring) and hand one engine's last stages the loads of other engines; the
// last two stages stay free for fanout replication.
module rd_rst #(
    parameter int NE   = 1,
    parameter int GS   = 4,
    parameter int ST   = 4
) (
    input  logic clk,
    input  logic rst_n_in,
    output logic rst_n [NE]
);
    localparam int NG = (NE + GS - 1) / GS;
    if (ST < 3) begin : g_bad_st
        $error("rd_rst: ST must be >= 3 (at least one DONT_TOUCH stage before the two free fanout stages)");
    end
    (* ASYNC_REG = "TRUE" *) logic s0, s1;
    logic root;
    always_ff @(posedge clk) begin
        s0   <= rst_n_in;
        s1   <= s0;
        root <= s1;
    end
    (* dont_touch = "true" *) logic [NG-1:0] grp;
    always_ff @(posedge clk) grp <= {NG{root}};
    for (genvar e = 0; e < NE; e++) begin : g_e
        (* dont_touch = "true", shreg_extract = "no" *) logic [ST-3:0] r;
        (* max_fanout = 6, shreg_extract = "no" *)  logic q1;
        (* max_fanout = 48, shreg_extract = "no" *) logic q;
        always_ff @(posedge clk) begin
            r[0] <= grp[e / GS];
            for (int s = 1; s < ST - 2; s++) r[s] <= r[s - 1];
            q1 <= r[ST - 3];
            q  <= q1;
        end
        assign rst_n[e] = q;
    end
endmodule

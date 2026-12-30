// rd_rst: two-level reset tree of the chip (rd_chip).  The reset input (active low, asynchronous to clk) passes a 2-register synchroniser and one root
// register; level 1: one registered replica per group of GS consecutive engines (pipeline neighbours, so a group sits in one region of the die); level 2:
// per engine ST registered stages fed by its group's replica, the last stage with a fanout limit (synthesis replicates it per 48 loads, so each copy
// sits next to its loads: a FIFO read-address copy or a counter of the engine; the stages before it give the copies room to spread).  Every engine
// gets its own copy rst_n[e]; the engines reset control state only.  Root fanout NE / GS, group fanout GS.  The group replicas and the engine stages
// before the last are equivalent registers: DONT_TOUCH, so implementation does not merge them (equivalent driver rewiring) and hand one engine's
// last stage the loads of other engines; the last stage itself stays free for fanout replication.
module rd_rst #(
    parameter int NE   = 1,
    parameter int GS   = 4,
    parameter int ST   = 3
) (
    input  logic clk,
    input  logic rst_n_in,
    output logic rst_n [NE]
);
    localparam int NG = (NE + GS - 1) / GS;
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
        (* dont_touch = "true" *) logic [ST-2:0] r;
        (* max_fanout = 48 *) logic q;
        always_ff @(posedge clk) begin
            r[0] <= grp[e / GS];
            for (int s = 1; s < ST - 1; s++) r[s] <= r[s - 1];
            q <= r[ST - 2];
        end
        assign rst_n[e] = q;
    end
endmodule

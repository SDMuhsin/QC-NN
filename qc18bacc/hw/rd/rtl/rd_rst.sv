// rd_rst: two-level reset tree of the chip (rd_chip).  The reset input (active low, asynchronous to clk) passes a 2-register synchroniser and one root
// register; level 1: one registered replica per group of GS consecutive engines (pipeline neighbours, so a group sits in one region of the die); level 2:
// per engine ST registered stages fed by its group's replica, the last stage with a fanout limit (synthesis replicates it per MAXF loads).  Every engine
// gets its own copy rst_n[e]; the engines reset control state only.  Root fanout NE / GS, group fanout GS.
module rd_rst #(
    parameter int NE   = 1,
    parameter int GS   = 4,
    parameter int ST   = 2,
    parameter int MAXF = 128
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
    (* keep = "true" *) logic grp [NG];
    always_ff @(posedge clk) for (int g = 0; g < NG; g++) grp[g] <= root;
    for (genvar e = 0; e < NE; e++) begin : g_e
        (* keep = "true" *) logic r [ST - 1];
        (* max_fanout = MAXF *) logic q;
        always_ff @(posedge clk) begin
            r[0] <= grp[e / GS];
            for (int s = 1; s < ST - 1; s++) r[s] <= r[s - 1];
            q <= r[ST - 2];
        end
        assign rst_n[e] = q;
    end
endmodule

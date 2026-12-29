// rd_pgd: program load path of the chip (rd_chip): one 32 b beat stream (valid / ready) is distributed to the NE engines' program ports.
// Stream format: a header beat {engine e[31:24], n[23:0]} followed by the n beats of engine e (its own program image: eng_pg records, or the rd_cls
// image), any number of such segments.  The beats reach engine e through a registered replicated broadcast (eng_bcast: one copy of {strobe, data} per
// engine, ST stages) into a DF-word FIFO next to the engine; the demux sends a beat only with a credit for that FIFO, and the FIFO's pops come back as
// a registered pulse (2 stages), so no path crosses the chip unregistered.  Load time is not throughput (the program is written once).
// Reset: counters, credits, valid bits only.
module rd_pgd #(
    parameter int NE = 1,
    parameter int DF = 16,
    parameter int ST = 2
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        pg_vld,
    input  logic [31:0] pg_data,
    output logic        pg_rdy,
    output logic        e_vld  [NE],
    output logic [31:0] e_data [NE],
    input  logic        e_rdy  [NE]
);
    localparam int EW = (NE > 1) ? $clog2(NE) : 1;
    localparam int CW = $clog2(DF + 1);
    logic [23:0]   cnt;
    logic [EW-1:0] eid;
    logic [CW-1:0] cred;
    logic          ret [NE];
    wire           hdr = cnt == '0;
    assign pg_rdy = rst_n && (hdr || cred != '0);
    wire           beat = pg_vld && pg_rdy && !hdr;
    always_ff @(posedge clk) begin
        if (!rst_n) begin cnt <= '0; eid <= '0; cred <= CW'(DF); end
        else begin
            if (pg_vld && pg_rdy && hdr) begin cnt <= pg_data[23:0]; eid <= EW'(pg_data[31:24]); cred <= CW'(DF); end
            if (beat) cnt <= cnt - 24'd1;
            if (!(pg_vld && pg_rdy && hdr)) cred <= cred - CW'(beat) + CW'(ret[eid]);
        end
    end
    // registered broadcast of {strobe vector, data}
    logic [NE+31:0] bd, bq [NE];
    always_comb begin
        bd = '0;
        bd[31:0] = pg_data;
        if (beat) bd[32 + int'(eid)] = 1'b1;
    end
    eng_bcast #(.W(NE + 32), .NC(NE), .ST(ST)) u_bc (.clk, .d(bd), .q(bq));
    for (genvar e = 0; e < NE; e++) begin : g_e
        logic f_vld, pop, p1, p2;
        rd_fifo #(.W(32), .D(DF), .L(1)) u_f (.clk, .rst_n, .i_vld(bq[e][32 + e]), .i_data(bq[e][31:0]), .i_rdy(),
                                            .o_vld(f_vld), .o_data(e_data[e]), .o_rdy(e_rdy[e]), .lvl());
        assign e_vld[e] = f_vld;
        assign pop = f_vld && e_rdy[e];
        always_ff @(posedge clk) begin
            p1 <= rst_n && pop;
            p2 <= rst_n && p1;
        end
        assign ret[e] = p2;
    end
endmodule

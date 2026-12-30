// rd_pgd: program load path of the chip (rd_chip): one 32 b beat stream (valid / ready) is distributed to the NE engines' program ports.
// Stream format: a header beat {engine e[31:24], n[23:0]} followed by the n beats of engine e (its own program image: eng_pg records, or the rd_cls
// image), any number of such segments.  The beats reach engine e through a registered replicated broadcast (eng_bcast: one copy of {strobe, data} per
// engine, ST stages) into a DF-word FIFO and a register slice (rd_rs: the engine sees registers only); the demux sends a beat only with a credit for
// that FIFO, and the FIFO's pops come back as a registered pulse (2 stages), so no path crosses the chip unregistered.  Load time is not throughput
// (the program is written once).  Reset: counters, credits, valid bits only; the FIFO, the register slice of engine e and its pop pulse take that
// engine's reset copy f_rst_n[e] (rd_rst: released in the same cycle as rst_n; the FIFO registers it once more, rd_fifo), which sits next to the engine.
module rd_pgd #(
    parameter int NE = 1,
    parameter int DF = 16,
    parameter int ST = 3
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        f_rst_n [NE],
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
    // registered broadcast: per engine {its strobe, data}
    for (genvar e = 0; e < NE; e++) begin : g_e
        logic        f_vld, s_rdy, pop, p1, p2;
        logic [31:0] f_data;
        logic [32:0] bq [1];
        eng_bcast #(.W(33), .NC(1), .ST(ST)) u_bc (.clk, .d({beat && int'(eid) == e, pg_data}), .q(bq));
        rd_fifo #(.W(32), .D(DF), .L(1)) u_f (.clk, .rst_n(f_rst_n[e]), .i_vld(bq[0][32]), .i_data(bq[0][31:0]), .i_rdy(),
                                            .o_vld(f_vld), .o_data(f_data), .o_rdy(s_rdy), .lvl());
        rd_rs #(.W(32)) u_rs (.clk, .rst_n(f_rst_n[e]), .i_vld(f_vld), .i_data(f_data), .i_rdy(s_rdy), .o_vld(e_vld[e]), .o_data(e_data[e]), .o_rdy(e_rdy[e]));
        assign pop = f_vld && s_rdy;
        always_ff @(posedge clk) begin
            p1 <= f_rst_n[e] && pop;
            p2 <= rst_n && p1;
        end
        assign ret[e] = p2;
    end
endmodule

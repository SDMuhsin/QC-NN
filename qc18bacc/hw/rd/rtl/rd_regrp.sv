// rd_regrp: group-stream regrouping link of the chip (rd_chip): NP producer streams -> NQ consumer streams of the same map, one word = one group of 8 channels.
// Producer port p carries, for every pixel in raster order, the groups PS[p] .. PS[p] + PN[p] - 1 ascending (an engine PE's output groups, or the one
// stream of an engine); consumer port q needs the groups QS[q] .. QS[q] + QN[q] - 1 in the same order (a PE's residual groups, or a whole-map stream).
// The ranges of each side are disjoint, so a producer range overlaps a run of consecutive consumer ranges and the overlap graph has no cycle.
// Every overlapping pair (p, q) gets a link FIFO of DL words (LUTRAM, registered read); producer p sends the word of group g to the link of the consumer
// owning g, consumer q takes group g from the link of the producer owning g, both by a group counter that wraps per pixel (no tags, the order is fixed).
// Each consumer port then has an elastic output FIFO of DQ words (style SQ, read latency LQ; the skew buffer of a residual path, sized from the chip bench).
// Ranges are packed 8-b fields (PS[8 p +: 8] = start group of port p).  Reset: counters, FIFO pointers and valid bits only.
module rd_regrp #(
    parameter int              NP = 1,
    parameter int              NQ = 1,
    parameter int              W  = 136,
    parameter logic [8*NP-1:0] PS = '0,
    parameter logic [8*NP-1:0] PN = '0,
    parameter logic [8*NQ-1:0] QS = '0,
    parameter logic [8*NQ-1:0] QN = '0,
    parameter int              DL = 4,
    parameter int              DQ = 16,
    parameter int              LQ = 1,
    parameter int              SQ = rd_pkg::RS_DIST,          // RAM style code of the output FIFOs (rd_pkg::fstyle)
    parameter int              QAW = $clog2(DQ)
) (
    input  logic          clk,
    input  logic          rst_n,
    input  logic          p_vld  [NP],
    input  logic [W-1:0]  p_data [NP],
    output logic          p_rdy  [NP],
    output logic          q_vld  [NQ],
    output logic [W-1:0]  q_data [NQ],
    input  logic          q_rdy  [NQ],
    output logic [QAW+2:0] q_lvl [NQ]
);
    function automatic int ps(int p); return int'(PS[8 * p +: 8]); endfunction
    function automatic int pn(int p); return int'(PN[8 * p +: 8]); endfunction
    function automatic int qs(int q); return int'(QS[8 * q +: 8]); endfunction
    function automatic int qn(int q); return int'(QN[8 * q +: 8]); endfunction
    function automatic bit ov(int p, int q);
        return pn(p) != 0 && qn(q) != 0 && ps(p) < qs(q) + qn(q) && qs(q) < ps(p) + pn(p);
    endfunction

    logic          li_vld [NP][NQ], li_rdy [NP][NQ], lo_vld [NP][NQ], lo_rdy [NP][NQ];
    logic [W-1:0]  lo_data [NP][NQ];
    logic [7:0]    gp [NP], gq [NQ];


    // producer side: route by the group counter
    for (genvar p = 0; p < NP; p++) begin : g_p
        logic       to_q [NQ];                 // one-hot destination of group gp, a register (loaded with the next group's destination)
        logic       to_n [NQ];
        wire  [7:0] gp_n = (int'(gp[p]) == ps(p) + pn(p) - 1) ? 8'(ps(p)) : gp[p] + 8'd1;
        always_comb
            for (int q = 0; q < NQ; q++) to_n[q] = ov(p, q) && int'(gp_n) >= qs(q) && int'(gp_n) < qs(q) + qn(q);
        always_ff @(posedge clk)
            if (!rst_n) begin
                gp[p] <= 8'(ps(p));
                for (int q = 0; q < NQ; q++) to_q[q] <= ov(p, q) && ps(p) >= qs(q) && ps(p) < qs(q) + qn(q);
            end else if (p_vld[p] && p_rdy[p]) begin
                gp[p] <= gp_n;
                for (int q = 0; q < NQ; q++) to_q[q] <= to_n[q];
            end
        always_comb begin
            p_rdy[p] = 1'b0;
            for (int q = 0; q < NQ; q++) begin
                li_vld[p][q] = p_vld[p] && to_q[q];
                p_rdy[p]    |= to_q[q] && li_rdy[p][q];
            end
        end
    end
    // links
    for (genvar p = 0; p < NP; p++) begin : g_lp
        for (genvar q = 0; q < NQ; q++) begin : g_lq
            if (ov(p, q)) begin : g_l
                rd_fifo #(.W(W), .D(DL), .L(1)) u_l (.clk, .rst_n, .i_vld(li_vld[p][q]), .i_data(p_data[p]), .i_rdy(li_rdy[p][q]),
                    .o_vld(lo_vld[p][q]), .o_data(lo_data[p][q]), .o_rdy(lo_rdy[p][q]), .lvl());
            end else begin : g_n
                assign li_rdy[p][q] = 1'b0;
                assign lo_vld[p][q] = 1'b0;
                assign lo_data[p][q] = '0;
            end
        end
    end
    // consumer side: merge by the group counter, then the output FIFO
    for (genvar q = 0; q < NQ; q++) begin : g_q
        logic         m_vld, m_rdy;
        logic         from_p [NP];             // one-hot source of group gq, a register (as to_q)
        logic         from_n [NP];
        logic [W-1:0] m_data;
        wire  [7:0]   gq_n = (int'(gq[q]) == qs(q) + qn(q) - 1) ? 8'(qs(q)) : gq[q] + 8'd1;
        always_comb
            for (int p = 0; p < NP; p++) from_n[p] = ov(p, q) && int'(gq_n) >= ps(p) && int'(gq_n) < ps(p) + pn(p);
        always_ff @(posedge clk)
            if (!rst_n) begin
                gq[q] <= 8'(qs(q));
                for (int p = 0; p < NP; p++) from_p[p] <= ov(p, q) && qs(q) >= ps(p) && qs(q) < ps(p) + pn(p);
            end else if (m_vld && m_rdy) begin
                gq[q] <= gq_n;
                for (int p = 0; p < NP; p++) from_p[p] <= from_n[p];
            end
        always_comb begin
            m_vld = 1'b0;
            m_data = '0;
            for (int p = 0; p < NP; p++) begin
                m_vld  |= from_p[p] && lo_vld[p][q];
                m_data |= from_p[p] ? lo_data[p][q] : '0;
                lo_rdy[p][q] = from_p[p] && m_rdy;
            end
        end
        if (qn(q) != 0) begin : g_o
            rd_fifo #(.W(W), .D(DQ), .L(LQ), .STYLE(SQ)) u_o (.clk, .rst_n, .i_vld(m_vld), .i_data(m_data), .i_rdy(m_rdy),
                .o_vld(q_vld[q]), .o_data(q_data[q]), .o_rdy(q_rdy[q]), .lvl(q_lvl[q]));
        end else begin : g_no
            assign m_rdy     = 1'b0;
            assign q_vld[q]  = 1'b0;
            assign q_data[q] = '0;
            assign q_lvl[q]  = '0;
        end
    end
endmodule

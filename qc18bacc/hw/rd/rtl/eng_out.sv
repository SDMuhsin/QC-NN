// eng_out: output stage of the layer engine: assembles the lane results into the stream format of the next stage and applies the output back-pressure.
//   KIND 0 (b6.c1, int8 map y in [0, 127]) : `ob` words = the window former's input words of the next layer (win_lb contract: image, pixel, chunk of
//          32 channels, plane pair j innermost; word = {slice of plane 2 j + 1, slice of plane 2 j}, bit i of a slice = bit of channel 32 chunk + i)
//   KIND 1 (b6.sc, r)                      : `or` words = one group (8 channels x RW b, channel 8 g + i at [RW i +: RW]) per word, pixel raster order,
//          groups ascending (the residual format of eng_res)
//   KIND 2 (b6.c2)                         : `ob` words = binary map slices (32 channels per word, bit i = b of channel 32 chunk + i, window input of a
//          1-bit layer) and `or` words = the group stream of the saturated sum y (RW b sign-extended)
// Assembly: a chunk register (4 groups) / a group register collects the results of a group's NS slots, is pushed to a FIFO (chunk entries DQ,
// group entries DG) in the cycle after its last result and drained by the stream handshake.  Credit: `used` counts FIFO entries plus entries still
// in the lane pipeline (reserved when the lane stage issues the group that completes them); `can_issue` = every stream has room for one more.
module eng_out #(
    parameter int KIND = 2,
    parameter int NL   = 3,
    parameter int NG   = 64,
    parameter int RW   = 19,
    parameter int NS   = (8 + NL - 1) / NL,
    parameter int GW   = $clog2(NG),
    parameter int SB   = (NS > 1) ? $clog2(NS) : 1,
    parameter int DQ   = 4,
    parameter int DG   = 8
) (
    input  logic                    clk,
    input  logic                    rst_n,
    input  logic                    iss,
    input  logic [GW-1:0]           iss_g,
    output logic                    can_issue,
    input  logic                    o_v,
    input  logic [GW-1:0]           o_g,
    input  logic [SB-1:0]           o_s,
    input  logic                    o_lv [NL],
    input  logic signed [RW-1:0]    o_y  [NL],
    input  logic                    o_b  [NL],
    output logic                    ob_vld,
    output logic [63:0]             ob_data,
    input  logic                    ob_rdy,
    output logic                    or_vld,
    output logic [8*RW-1:0]         or_data,
    input  logic                    or_rdy
);
    wire last_s = (int'(o_s) == NS - 1);
    wire [1:0] q = 2'(o_g);

    // ---- group stream (KIND 1, 2)
    logic ur_room;
    if (KIND != 0) begin : g_grp
        logic [8*RW-1:0] gr;
        logic            gp, gpop, gempty;
        logic [8*RW-1:0] gq;
        logic [$clog2(DG):0] used;
        always_ff @(posedge clk) begin
            for (int l = 0; l < NL; l++)
                for (int k = 0; k < NS; k++)
                    if (o_lv[l] && int'(o_s) == k && k * NL + l < 8) gr[(k * NL + l) * RW +: RW] <= o_y[l];
            gp <= rst_n && o_v && last_s;
            if (!rst_n) used <= '0;
            else used <= used + ($clog2(DG)+1)'(iss) - ($clog2(DG)+1)'(gpop);
        end
        eng_fifo #(8 * RW, DG) u_f (.clk, .rst_n, .push(gp), .din(gr), .pop(gpop), .dout(gq), .empty(gempty));
        assign gpop    = or_vld && or_rdy;
        assign or_vld  = !gempty;
        assign or_data = gq;
        assign ur_room = (int'(used) < DG);
    end else begin : g_nogrp
        assign or_vld  = 1'b0;
        assign or_data = '0;
        assign ur_room = 1'b1;
    end

    // ---- chunk stream (KIND 0: int8 planes, KIND 2: binary slices)
    logic ub_room;
    if (KIND == 0) begin : g_chk
        logic [255:0] cr, cq;
        logic         cp, cpop, cempty;
        logic [1:0]   wj;
        logic [3:0]   used;
        always_ff @(posedge clk) begin
            for (int l = 0; l < NL; l++)
                for (int k = 0; k < NS; k++)
                    for (int c = 0; c < 4; c++)
                        if (o_lv[l] && int'(o_s) == k && int'(q) == c && k * NL + l < 8) cr[(8 * c + k * NL + l) * 8 +: 8] <= o_y[l][7:0];
            cp <= rst_n && o_v && last_s && q == 2'd3;
            if (!rst_n) begin used <= '0; wj <= '0; end
            else begin
                used <= used + 4'(iss && iss_g[1:0] == 2'd3) - 4'(cpop);
                if (ob_vld && ob_rdy) wj <= wj + 1'b1;
            end
        end
        eng_fifo #(256, DQ) u_f (.clk, .rst_n, .push(cp), .din(cr), .pop(cpop), .dout(cq), .empty(cempty));
        logic [31:0] lo, hi;
        always_comb begin
            for (int i = 0; i < 32; i++) begin
                lo[i] = cq[8 * i + 2 * int'(wj)];
                hi[i] = cq[8 * i + 2 * int'(wj) + 1];
            end
        end
        assign ob_vld  = !cempty;
        assign ob_data = {hi, lo};
        assign cpop    = ob_vld && ob_rdy && wj == 2'd3;
        assign ub_room = (int'(used) < DQ);
    end else if (KIND == 2) begin : g_bin
        logic [31:0] br, bq;
        logic        bp, bpop, bempty;
        logic [3:0]  used;
        always_ff @(posedge clk) begin
            for (int l = 0; l < NL; l++)
                for (int k = 0; k < NS; k++)
                    for (int c = 0; c < 4; c++)
                        if (o_lv[l] && int'(o_s) == k && int'(q) == c && k * NL + l < 8) br[8 * c + k * NL + l] <= o_b[l];
            bp <= rst_n && o_v && last_s && q == 2'd3;
            if (!rst_n) used <= '0;
            else used <= used + 4'(iss && iss_g[1:0] == 2'd3) - 4'(bpop);
        end
        eng_fifo #(32, DQ) u_f (.clk, .rst_n, .push(bp), .din(br), .pop(bpop), .dout(bq), .empty(bempty));
        assign bpop    = ob_vld && ob_rdy;
        assign ob_vld  = !bempty;
        assign ob_data = {32'd0, bq};
        assign ub_room = (int'(used) < DQ);
    end else begin : g_nochk
        assign ob_vld  = 1'b0;
        assign ob_data = '0;
        assign ub_room = 1'b1;
    end
    assign can_issue = ur_room && ub_room;
endmodule

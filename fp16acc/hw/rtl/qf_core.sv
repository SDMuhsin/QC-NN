// qf_core: datapath core of the binary16-activation accelerator: 432 qf_fx expanders on the incoming binary16 window,
// one qf_col (16 PEs x 8 output channels, 3x3 window, 9 block codes), and 8 qf_lane (one per output channel) on PE 0's
// shadow, with the lane parameters / residual / relu / tag carried alongside the column in delay lines.
//
// Ports: all inputs of one cycle belong together.  win16 = 3 x 18 x 8 binary16 words, already masked at the map
// borders, word ((wr * 18 + wc) * 8 + n) at [16 * that +: 16] (the word order of qf_col.win); cd = 9 block codes (block
// j at [8j+7 : 8j]); pe_valid / pe_first / pe_capture / pe_shift as qf_col.  ln_vld comes with a pe_capture or a
// pe_shift of the same cycle: the 8 accumulators PE 0's shadow holds once that capture / shift has acted are laned
// (channel i <- lane i of the shadow) with that cycle's ln_par (channel i at [56i +: 56] = {gm[17:0], gs[5:0], h[31:0]},
// two's complement), ln_res (channel i at [16i +: 16]; zero when there is no residual) and ln_relu.  Outputs
// qf_pkg::qf_core_lat() cycles after the inputs: y_vld = ln_vld, y_tag = ln_tag, y (channel i at [16i +: 16]),
// y_sat = OR of the 8 lanes' saturation.
//
// Stages (CL = qf_col_lat(9) = 7, LL = qf_lane_lat() = 12; qf_core_lat() = CL + LL + 3 = 22 cycles):
//   X     432 qf_fx in front of one register (fx: ~3 LUT levels from the port); cd and pe_* take the same register
//   C     qf_col: X's outputs reach PE 0's shadow CL + 1 edges later; sh_out holds it for the next edge
//   ln    ln_par / ln_res / ln_relu and ln_vld: CL + 2 registers, so they meet sh_out at the lane input registers
//   L     8 x qf_lane (LL registers, DSP48E2 product); ln_tag waits CL + 2 + LL registers
//   Y     output register: y, y_tag, y_sat (OR of 8), y_vld
// rst_n (synchronous) clears only the valid / control registers: X's pe_valid / pe_capture / pe_shift, the ln_vld
// line, those inside qf_col / qf_lane, and y_vld.  The data registers and delay lines have no reset (SRL-mappable).
//
// Resources [E] (routed facts: one qf_pe 13 001 LUT / 13 177 FF; estimates: qf_fx ~100 LUT, qf_lane ~1 100 LUT +
// ~820 FF + 2 DSP48E2, qf_col broadcast ~300 LUT / ~37 000 FF):
//   X    432 qf_fx ~43 200 LUT; 432 x 41 + 76 = 17 788 FF
//   C    qf_col ~208 300 LUT, ~247 900 FF
//   ln   577 b x 9 and 16 b x 21 as SRL16 / SRL32: ~600 LUT (SLICEM); ln_vld 9 FF
//   L    8 qf_lane ~8 800 LUT, ~6 600 FF, 16 DSP48E2
//   Y    146 FF
//   total ~261 000 LUT, ~272 400 FF, 16 DSP48E2, 0 BRAM / URAM.
module qf_core
    import qf_pkg::*;
(
    input  logic                  clk,
    input  logic                  rst_n,
    input  logic [3*18*8*16-1:0]  win16,
    input  logic [71:0]           cd,
    input  logic                  pe_valid,
    input  logic                  pe_first,
    input  logic                  pe_capture,
    input  logic                  pe_shift,
    input  logic                  ln_vld,
    input  logic [15:0]           ln_tag,
    input  logic                  ln_relu,
    input  logic [8*56-1:0]       ln_par,
    input  logic [8*16-1:0]       ln_res,
    output logic                  y_vld,
    output logic [15:0]           y_tag,
    output logic [8*16-1:0]       y,
    output logic                  y_sat
);
    localparam int ROWS  = 16;
    localparam int KB    = 9;
    localparam int MW    = 40;                        // qf_fx magnitude width
    localparam int ACC_W = 52;                        // qf_lane's accumulator input
    localparam int WW    = MW + 1;                    // window word {sgn, mag}
    localparam int NW    = 3 * (ROWS + 2) * 8;        // window words
    localparam int LD    = qf_col_lat(KB) + 2;        // ln registers up to the lane inputs
    localparam int TD    = LD + qf_lane_lat();        // ln_tag registers up to the output register
    localparam int LNW   = 8 * 56 + 8 * 16 + 1;       // {ln_relu, ln_res, ln_par}

    // ---- X: expanders, then one register for the window, the codes and the column controls
    logic [NW*WW-1:0] win_x;
    for (genvar q = 0; q < NW; q++) begin : g_fx
        qf_fx u_fx (.h(win16[16*q +: 16]), .sgn(win_x[WW*q + MW]), .mag(win_x[WW*q +: MW]));
    end

    logic [NW*WW-1:0] win_q;
    logic [8*KB-1:0]  cd_q;
    logic             valid_q, first_q, capture_q, shift_q;
    always_ff @(posedge clk) begin : x_stage
        win_q   <= win_x;
        cd_q    <= cd;
        first_q <= pe_first;
        if (!rst_n) {valid_q, capture_q, shift_q} <= 3'b000;
        else        {valid_q, capture_q, shift_q} <= {pe_valid, pe_capture, pe_shift};
    end

    // ---- C: the column
    logic [8*ACC_W-1:0] sh_out;
    qf_col #(.ROWS(ROWS), .KB(KB), .MW(MW), .ACC_W(ACC_W)) u_col (
        .clk, .rst_n, .cd(cd_q), .win(win_q), .valid(valid_q), .first(first_q), .capture(capture_q), .shift(shift_q),
        .sh_out);

    // ---- ln: lane operands and valid, LD registers (data without reset, valid with)
    logic [LNW-1:0] ln_q [LD];
    always_ff @(posedge clk) begin : ln_data
        ln_q[0] <= {ln_relu, ln_res, ln_par};
        for (int s = 1; s < LD; s++) begin : stage
            ln_q[s] <= ln_q[s-1];
        end
    end

    logic [LD-1:0] lv_q;
    always_ff @(posedge clk) begin : ln_valid
        if (!rst_n) lv_q <= '0;
        else        lv_q <= {lv_q[LD-2:0], ln_vld};
    end

    logic [15:0] tag_q [TD];
    always_ff @(posedge clk) begin : tag_line
        tag_q[0] <= ln_tag;
        for (int s = 1; s < TD; s++) begin : stage
            tag_q[s] <= tag_q[s-1];
        end
    end

    // ---- L: one lane per channel; channel i <- shadow lane i, parameter entry i, residual channel i
    logic [8*56-1:0] par_l;
    logic [8*16-1:0] res_l;
    logic            relu_l;
    assign {relu_l, res_l, par_l} = ln_q[LD-1];

    logic [8*16-1:0] y_l;
    logic [7:0]      sat_l, vld_l;
    for (genvar i = 0; i < 8; i++) begin : g_lane
        qf_lane u_lane (
            .clk, .rst_n, .vld(lv_q[LD-1]),
            .acc($signed(sh_out[ACC_W*i +: ACC_W])),
            .gm($signed(par_l[56*i + 38 +: 18])),
            .gs(par_l[56*i + 32 +: 6]),
            .h($signed(par_l[56*i +: 32])),
            .r(res_l[16*i +: 16]),
            .relu(relu_l),
            .y_vld(vld_l[i]), .y(y_l[16*i +: 16]), .sat(sat_l[i]));
    end

    // ---- Y: output register.  The 8 lane valid pipelines are identical (synthesis merges equivalent registers); the
    // AND reads every one of them.
    always_ff @(posedge clk) begin : y_stage
        y     <= y_l;
        y_sat <= |sat_l;
        y_tag <= tag_q[TD-1];
        if (!rst_n) y_vld <= 1'b0;
        else        y_vld <= &vld_l;
    end
endmodule

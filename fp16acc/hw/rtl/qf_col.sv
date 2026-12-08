// qf_col: one column of the binary16-activation QC accelerator = ROWS qf_pe (output pixels 0 .. ROWS-1 of a tile row,
// 8 output channels each) on one 3-row window and one set of KB = 9 block codes (a 3x3 convolution, or a 1x1 one
// with codes in slot 4 only).
//
// Inputs (all at input time, together): cd = 9 x 8-b block codes, block j = 3 kh + kw (tap row kh, tap column kw) at
// [8j+7 : 8j]; win = the window {sgn, mag[MW-1:0]} (qf_fx format) of window row wr (map row y - 1 + wr), window column
// wc (0 .. ROWS+1), channel n at word ((wr * (ROWS+2) + wc) * 8 + n); valid / first / capture / shift with the
// semantics of qf_pe.
// Wiring: PE p, block j reads window row kh, column p + kw (all 8 channels); every PE gets the same 9 codes, each
// decoded by qbc_dec (8-b block code -> 10-b PE code; imported from the 1-bit design).
// Chain: PE p.sh_in = PE (p+1).sh_out, PE ROWS-1 sh_in = 0; sh_out = PE 0's shadow (lane i at [ACC_W*i +: ACC_W]):
// one capture + ROWS-1 shifts drain pixels 0 .. ROWS-1 in order.
// Latency: everything goes through the same BC = qf_col_lat(KB) - qf_pe_lat(KB) broadcast stages, then the PE; the
// total is qf_pkg::qf_col_lat(KB).  rst_n: synchronous, clears valid / capture / shift in the control registers only.
//
// Broadcast stages (BC = 2) and estimate [E] (ROWS 16, KB 9, MW 40; qbc_dec = 10 functions of 8 inputs):
//   B0         qbc_dec x 9 in front of the input register (2 LUT levels from the port), window, controls
//                                                                                     LUT  ~270  FF 17 806
//   B1 .. BC-1 window copy (each word feeds <= 3 adjacent PEs); last stage: one copy of the decoded codes and the
//              controls per PE (the column-wide hop is FF -> FF without LUT; a copy drives one PE: fanout <= 8)
//                                                                                     LUT     0  FF 19 216
//   PEs        16 x qf_pe (routed alone: 13 001 LUT, 13 177 FF)                       LUT 208 016  FF 210 832
//   total ~208 300 LUT, ~247 900 FF.
module qf_col
    import qf_pkg::*;
#(
    parameter int ROWS  = 16,
    parameter int KB    = 9,
    parameter int MW    = 40,
    parameter int ACC_W = 52
) (
    input  logic                            clk,
    input  logic                            rst_n,
    input  logic [8*KB-1:0]                 cd,
    input  logic [3*(ROWS+2)*8*(MW+1)-1:0]  win,
    input  logic                            valid,
    input  logic                            first,
    input  logic                            capture,
    input  logic                            shift,
    output logic [8*ACC_W-1:0]              sh_out
);
    localparam int BC   = qf_col_lat(KB) - qf_pe_lat(KB);   // broadcast stages
    localparam int WW   = MW + 1;                            // window word {sgn, mag}
    localparam int WC   = ROWS + 2;                          // window columns
    localparam int WINW = 3 * WC * 8 * WW;

    // the window has 3 rows and 3 tap columns: 9 blocks; the stage layout below needs 2 stages or more
    if (KB != 9) begin : g_kb_not_9
        $fatal(1, "qf_col: KB = %0d, a 3x3 window has 9 blocks", KB);
    end
    if (BC < 2) begin : g_bc_below_2
        $fatal(1, "qf_col: qf_col_lat - qf_pe_lat = %0d broadcast stages, qf_col needs >= 2", BC);
    end

    // ---- B0: decode in front of the input register
    logic [KB*10-1:0] dec;
    for (genvar j = 0; j < KB; j++) begin : g_dec
        qbc_dec u_dec (.code(cd[8*j +: 8]), .pe(dec[10*j +: 10]));
    end

    // shared code / control stages 0 .. BC-2 (stage s takes c_d[s] / ctl_d[s]); stage BC-1 is per PE (g_pe)
    logic [KB*10-1:0] c_q   [BC-1];
    logic [3:0]       ctl_q [BC-1];               // {valid, first, capture, shift}
    logic [KB*10-1:0] c_d   [BC];
    logic [3:0]       ctl_d [BC];
    always_comb begin : stage_in
        c_d[0]   = dec;
        ctl_d[0] = {valid, first, capture, shift};
        for (int s = 1; s < BC; s++) begin : link
            c_d[s]   = c_q[s-1];
            ctl_d[s] = ctl_q[s-1];
        end
    end
    always_ff @(posedge clk) begin : shared
        for (int s = 0; s < BC - 1; s++) begin : stage
            c_q[s]      <= c_d[s];
            ctl_q[s][2] <= ctl_d[s][2];
            if (!rst_n) {ctl_q[s][3], ctl_q[s][1:0]} <= 3'b000;
            else        {ctl_q[s][3], ctl_q[s][1:0]} <= {ctl_d[s][3], ctl_d[s][1:0]};
        end
    end

    // window stages 0 .. BC-1
    logic [WINW-1:0] w_q [BC];
    always_ff @(posedge clk) begin : window
        w_q[0] <= win;
        for (int s = 1; s < BC; s++) begin : stage
            w_q[s] <= w_q[s-1];
        end
    end

    // ---- the PEs, each with its own copy of the codes and controls (stage BC-1), chained PE 0 <- PE 1 <- ...
    logic [8*ACC_W-1:0] sh [ROWS + 1];
    assign sh[ROWS] = '0;
    assign sh_out   = sh[0];
    for (genvar p = 0; p < ROWS; p++) begin : g_pe
        logic [KB*10-1:0] c_pe;
        logic [3:0]       ctl_pe;
        always_ff @(posedge clk) begin : copy
            c_pe      <= c_d[BC-1];
            ctl_pe[2] <= ctl_d[BC-1][2];
            if (!rst_n) {ctl_pe[3], ctl_pe[1:0]} <= 3'b000;
            else        {ctl_pe[3], ctl_pe[1:0]} <= {ctl_d[BC-1][3], ctl_d[BC-1][1:0]};
        end
        // block j = 3 kh + kw <- window row kh, column p + kw: its 8 words are contiguous in win and in a
        logic [KB*8*WW-1:0] a;
        for (genvar j = 0; j < KB; j++) begin : g_blk
            assign a[8*WW*j +: 8*WW] = w_q[BC-1][8*WW*((j / 3) * WC + p + j % 3) +: 8*WW];
        end
        qf_pe #(.KB(KB), .MW(MW), .ACC_W(ACC_W)) u_pe (
            .clk, .rst_n, .a, .c(c_pe), .valid(ctl_pe[3]), .first(ctl_pe[2]), .capture(ctl_pe[1]), .shift(ctl_pe[0]),
            .sh_in(sh[p+1]), .sh_out(sh[p]));
    end
endmodule

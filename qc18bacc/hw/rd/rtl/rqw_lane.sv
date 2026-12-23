// rqw_lane: wide requant lane of the clean-sheet accelerator B (block-6 int8 layers), one output per cycle, two DSP48E2.  Bit-exact to the
// golden program.lane_w (qb_lane #(20, 31, 21), IntBin's 31 b m0 / sh), per channel row (sgn, bias, m, k = sh - 1):
//   x  = bias + (sgn ? -acc : acc)                                   (20 b signed, |x| < 2^19, compiler contract)
//   q  = (x m) >> k,   y = clamp19((q + 1) >> 1)                    (exact 51 b product, arithmetic shifts, k 0 .. 62)
//   omode 0 (c1)  : y_o = clamp(y, 0, 127)          b_o = 0
//   omode 1 (sc)  : y_o = y                         b_o = 0
//   omode 2 (c2)  : s = y + r;  y_o = clamp(s, +-32767), b_o = y_o > t
// Pipeline (rqw_pkg): edge 1 A / B, 2 M, 3 P1, 4 P2 (rqw_mac), 5-7 shift by 16 k[5:4], 4 k[3:2], k[1:0] (one 4:1 mux level each, 51 b),
// 8 round + overflow detect, 9 clamp, 10 + r, 11 mode clamp, 12 compare.  Early fields at cycle n, late fields (omode, r, t) at n + RQW_LATE.
// rst_n: synchronous, clears the valid pipeline only; the data path is not gated.
module rqw_lane
    import rqw_pkg::*;
#(
    parameter int AW = 19, XW = 20, MW = 31, RW = 19, TW = 21
) (
    input  logic                 clk, rst_n, vld,
    input  logic signed [AW-1:0] acc,
    input  logic                 sgn,
    input  logic signed [XW-1:0] bias,
    input  logic        [MW-1:0] m,
    input  logic        [5:0]    k,
    input  logic        [1:0]    omode,           // cycle n + RQW_LATE
    input  logic signed [RW-1:0] r,
    input  logic signed [TW-1:0] t,
    output logic                 vld_o,
    output logic signed [RW-1:0] y_o,
    output logic                 b_o
);
    localparam int PW = XW + MW;
    logic signed [XW-1:0] x;
    always_comb begin
`ifdef RQW_MUT_SGN
        x = XW'(bias) + XW'(acc);                                    // seeded fault: gain sign ignored
`else
        x = sgn ? XW'(bias) - XW'(acc) : XW'(bias) + XW'(acc);
`endif
    end
    logic signed [PW-1:0] p;
    rqw_mac #(XW, MW) u_mac (.clk, .x, .m, .p);

    logic [5:0] kd [4:6];
    logic signed [PW-1:0] v1, v2, q;
    logic signed [19:0] y1n, y1;
    logic               ovpn, ovnn, ovp, ovn;
    logic signed [18:0] yc, ycn;
    logic signed [19:0] s, sn;
    logic        [1:0]  om10, om11;
    logic signed [TW-1:0] t10, t11;
    logic signed [18:0] y11, y11n;
    logic [11:0] vd;
    logic [5:0]  ka [1:3];
    rqw_rnd u_rnd (.q, .y1(y1n), .ovp(ovpn), .ovn(ovnn));
    rqw_clp u_clp (.y1, .ovp, .ovn, .y(ycn));
    rqw_add u_add (.yc, .r, .omode, .s(sn));
    rqw_cmp u_cmp (.s, .omode(om10), .y(y11n));
    always_ff @(posedge clk) begin
        ka[1] <= k; ka[2] <= ka[1]; ka[3] <= ka[2];
        kd[4] <= ka[3]; kd[5] <= kd[4]; kd[6] <= kd[5];
        v1 <= p >>> {kd[4][5:4], 4'b0000};
        v2 <= v1 >>> {kd[5][3:2], 2'b00};
        q  <= v2 >>> kd[6][1:0];
        y1 <= y1n; ovp <= ovpn; ovn <= ovnn;
        yc <= ycn;
        s  <= sn; om10 <= omode; t10 <= t;
        y11 <= y11n; om11 <= om10; t11 <= t10;
        vd <= {vd[10:0], rst_n & vld};
        y_o <= y11;
`ifdef RQW_MUT_CMP
        b_o <= (om11 == 2'd2) && (TW'(y11) >= t11);                  // seeded fault: >= instead of >
`else
        b_o <= (om11 == 2'd2) && (TW'(y11) > t11);
`endif
    end
    assign vld_o = vd[11] & rst_n;
endmodule

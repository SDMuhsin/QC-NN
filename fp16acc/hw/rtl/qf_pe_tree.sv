// qf_pe_tree: exact sum of one lane's NT ones'-complement term words (qf_pe_rot format) = sum_n w_n + #(w_n < 0),
// as a registered ternary adder tree.  Operand NT of level 0 is the negation count (popcount of the word sign bits),
// so the +1 of every negated word costs one narrow operand instead of NT carry-ins.
//   level l -> l + 1: groups of 3 operands (W0 + 2l bits, signed) -> one sum of W0 + 2(l + 1) bits, registered.
//   An a + b + c on CARRY8 maps to one LUT6_2 per bit (3:2 compressor in the LUT, second carry on the chain) [E].
// LUT [E] at NT = 18, W0 = 41: level 1: 6 x 43 + popcount ~12, level 2: 2 x 45, level 3: 47 (with the count)
// = ~407 per lane; FF: 6 x 43 + 5, 2 x 45 + 5, 47.
module qf_pe_tree
    import qf_pkg::*;
#(
    parameter int NT = 18,
    parameter int W0 = 41,
    localparam int N0 = NT + 1,
    localparam int LV = qf_tree_lv(N0),
    localparam int SW = W0 + 2 * LV
) (
    input  logic              clk,
    input  logic [NT*W0-1:0]  w,    // term word n at [W0*n +: W0], bit W0-1 = sign
    output logic [SW-1:0]     s     // signed lane sum, registered (LV register levels)
);
    localparam int R0  = qf_tree_off(N0, W0, 1);             // registered levels 1..LV, level l at off(l) - R0
    localparam int TOT = qf_tree_off(N0, W0, LV + 1) - R0;
    logic [N0*W0-1:0] t0;           // level 0: the term words + the negation count
    logic [TOT-1:0]   t;            // registered levels

    logic [NT-1:0] sgn;
    always_comb begin : neg_bits
        for (int n = 0; n < NT; n++) sgn[n] = w[W0*n + W0-1];
    end
    assign t0 = {W0'($countones(sgn)), w};

    for (genvar l = 0; l < LV; l++) begin : g_lv
        localparam int NI = qf_tree_n(N0, l);
        localparam int NO = qf_tree_n(N0, l + 1);
        localparam int WI = W0 + 2 * l;
        localparam int WO = WI + 2;
        localparam int OO = qf_tree_off(N0, W0, l + 1) - R0;
        logic [NI*WI-1:0] src;
        if (l == 0) begin : g_src0
            assign src = t0;
        end else begin : g_srcn
            assign src = t[qf_tree_off(N0, W0, l) - R0 +: NI*WI];
        end
        for (genvar g = 0; g < NO; g++) begin : g_add
            localparam int NG = (NI - 3 * g < 3) ? NI - 3 * g : 3;   // operands in this group (1..3)
            logic signed [WO-1:0] sum;
            always_comb begin : add3
                sum = '0;
                for (int m = 0; m < NG; m++) sum = sum + {{2{src[WI*(3*g + m) + WI-1]}}, src[WI*(3*g + m) +: WI]};
            end
            always_ff @(posedge clk) begin : reg_sum
                t[OO + WO*g +: WO] <= sum;
            end
        end
    end
    assign s = t[TOT-SW +: SW];
endmodule

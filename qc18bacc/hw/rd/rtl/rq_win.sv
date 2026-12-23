// rq_win: window shift of the exact product and the sum with the per-channel constant h and the residual.
//   q = p >>> (SB - 1 + sel) (SB = 17), y = q >>> 1, s = y + h + rs + q[0]      (== (p + 2^(s'-1)) >> s' + h + rs, s' = SB + sel)
// The shift is two explicit 4:1 mux levels (coarse by 4 sel[3:2], fine by sel[1:0]), one LUT6 per bit; only the 19 b window
// [16 + sel, 16 + sel + 18] of p is formed (contract |y| < 2^17).  The rounding bit q[0] is the carry-in of the 3-operand add.
module rq_win (
    input  logic signed [47:0] p,
    input  logic        [3:0]  sel,
    input  logic signed [15:0] h,
    input  logic signed [16:0] rs,
    output logic signed [18:0] s
);
    logic [49:0] pe;
    logic [21:0] c;
    logic [18:0] w;
    logic        rnd;
    always_comb begin
        pe = 50'(p);                                        // sign extension: the window reaches bit 16 + 15 + 18 = 49
        for (int k = 0; k < 22; k++) begin
            case (sel[3:2])
                2'd0:    c[k] = pe[16 + k];
                2'd1:    c[k] = pe[20 + k];
                2'd2:    c[k] = pe[24 + k];
                default: c[k] = pe[28 + k];
            endcase
        end
        for (int j = 0; j < 19; j++) begin
            case (sel[1:0])
                2'd0:    w[j] = c[j];
                2'd1:    w[j] = c[j + 1];
                2'd2:    w[j] = c[j + 2];
                default: w[j] = c[j + 3];
            endcase
        end
`ifdef RQ_MUT_RND
        rnd = 1'b0;                                         // seeded fault: no rounding
`else
        rnd = w[0];
`endif
        s = 19'($signed(w[18:1])) + 19'(h) + 19'(rs) + 19'(rnd);
    end
endmodule

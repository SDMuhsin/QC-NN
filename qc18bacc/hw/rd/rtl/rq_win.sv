// rq_win: window shift of the exact product and the sum with the per-channel constant h and the residual, two pipeline stages.
//   q = p >>> (SB - 1 + sel) (SB = 17), y = q >>> 1, s = y + h + rs + q[0]      (== (p + 2^(s'-1)) >> s' + h + rs, s' = SB + sel)
// Stage 1 (inputs at cycle t): the shift as two explicit 4:1 mux levels (coarse by 4 sel[3:2], fine by sel[1:0]), one LUT6 per bit, only the
// 19 b window [16 + sel, 16 + sel + 18] of p is formed (contract |y| < 2^17); in parallel hr = h + rs.  Stage 2: s = window + hr with the rounding
// bit q[0] as the carry-in of a two-operand add.  s is in a register after the second edge (cycle t + 2).
module rq_win (
    input  logic               clk,
    input  logic signed [47:0] p,
    input  logic        [3:0]  sel,
    input  logic signed [15:0] h,
    input  logic signed [16:0] rs,
    output logic signed [18:0] s
);
    logic [49:0] pe;
    logic [21:0] c;
    logic [18:0] w, wq;
    logic signed [18:0] hr;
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
    end
    logic rnd;
`ifdef RQ_MUT_RND
    assign rnd = 1'b0;                                      // seeded fault: no rounding
`else
    assign rnd = wq[0];
`endif
    always_ff @(posedge clk) begin
        wq <= w;
        hr <= 19'(h) + 19'(rs);
        s  <= 19'($signed(wq[18:1])) + hr + 19'(rnd);
    end
endmodule

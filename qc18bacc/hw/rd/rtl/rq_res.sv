// rq_res: residual select of the p2 golden (no multiplier): rs = 0 | sv (conv-shortcut r) | relu(sv) (identity, j = 0) |
// (relu(sv) + 1) >> 1 (identity, j = -1, round half up).
module rq_res (
    input  logic signed [16:0] sv,
    input  logic        [1:0]  rmode,
    output logic signed [16:0] rs
);
    logic [15:0] pr;
    always_comb begin
        pr = sv[16] ? 16'd0 : sv[15:0];
        case (rmode)
`ifdef RQ_MUT_RES
            2'd0, 2'd1: rs = '0;                                    // seeded fault: no residual on a conv-shortcut block
`else
            2'd0: rs = '0;
            2'd1: rs = sv;
`endif
            2'd2: rs = {1'b0, pr};
`ifdef RQ_MUT_RND3
            default: rs = 17'({1'b0, pr}) >> 1;                     // seeded fault: j = -1 without round half up
`else
            default: rs = 17'({1'b0, pr} + 17'd1) >> 1;
`endif
        endcase
    end
endmodule

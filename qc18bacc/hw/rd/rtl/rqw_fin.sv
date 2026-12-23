// rqw_fin: output stages of the wide lane (golden: program.lane_w).  omode 0: y = clamp(yc, 0, 127) (c1, int8 map); 1: y = yc (sc, r);
// 2: y = sat(yc + r, +-32767), b = y > t (c2, residual + threshold).
//   rqw_add: s = yc + r (omode 2) or yc (20 b)           rqw_cmp: clamp by mode (y, 19 b)           b: compare (registered by the lane)
module rqw_add (
    input  logic signed [18:0] yc,
    input  logic signed [18:0] r,
    input  logic        [1:0]  omode,
    output logic signed [19:0] s
);
    always_comb begin
`ifdef RQW_MUT_RES
        s = 20'(yc);                                                 // seeded fault: residual dropped
`else
        s = (omode == 2'd2) ? 20'(yc) + 20'(r) : 20'(yc);
`endif
    end
endmodule

module rqw_cmp (
    input  logic signed [19:0] s,
    input  logic        [1:0]  omode,
    output logic signed [18:0] y
);
    always_comb begin
        case (omode)
            2'd0: y = s[19] ? 19'sd0 : (s > 20'sd127) ? 19'sd127 : 19'(s);
            2'd1: y = 19'(s);
            default: y = (s > 20'sd32767) ? 19'sd32767 : (s < -20'sd32767) ? -19'sd32767 : 19'(s);
        endcase
`ifdef RQW_MUT_U8
        if (omode == 2'd0) y = s[19] ? 19'sd0 : 19'(s);               // seeded fault: no upper clamp of the int8 output
`endif
    end
endmodule

// rqw_rnd: round and overflow detect of the shifted product q = P >>> k (51 b signed, k = sh - 1):  y = ((q + 1) >> 1) = (q >>> 1) + q[0],
// clamp to 19 b signed [-2^18, 2^18 - 1].  Combinational; the lane registers (y1, ovp, ovn) and clamps in the next stage (rqw_clp).
//   u = q >>> 1 is in range iff u[49:18] = q[50:19] are all equal; y1 = u[18:0] + q[0] (20 b) can reach 2^18 (then clamped as well).
module rqw_rnd (
    input  logic signed [50:0] q,
    output logic signed [19:0] y1,
    output logic               ovp, ovn
);
    always_comb begin
        ovp = !q[50] && (|q[49:19]);
        ovn =  q[50] && !(&q[49:19]);
`ifdef RQW_MUT_RND
        y1  = 20'($signed(q[19:1]));                                 // seeded fault: no rounding
`else
        y1  = 20'($signed(q[19:1])) + 20'(q[0]);
`endif
    end
endmodule

// rqw_clp: the 19 b clamp of the rounded value (y1, ovp, ovn from rqw_rnd).
module rqw_clp (
    input  logic signed [19:0] y1,
    input  logic               ovp, ovn,
    output logic signed [18:0] y
);
    logic hi;
    always_comb begin
        hi = ovp || (!y1[19] && y1[18]);
`ifdef RQW_MUT_SAT
        hi = 1'b0;                                                   // seeded fault: no upper clamp
`endif
        y  = hi ? 19'sh3ffff : ovn ? -19'sh40000 : y1[18:0];
    end
endmodule

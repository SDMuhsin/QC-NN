// qf_fx: IEEE binary16 activation -> sign + 40-bit fixed-point magnitude, LSB = 2^-24 (the binary16 subnormal
// quantum), so every finite binary16 value, subnormals included, is exact and every later sum can be exact.
//   E = h[14:10], F = h[9:0];  M = (E == 0) ? F : 1024 + F;  sh = (E == 0) ? 0 : min(E, 30) - 1;  mag = M << sh
//   sgn = h[15]  (value = (-1)^sgn * mag; -0 gives sgn = 1, mag = 0).
// E = 31 (inf / NaN patterns) is read as E = 30: no producer in the design writes E = 31.
// Combinational; about 100 LUT per instance (11-bit mantissa through a 5-stage log shifter, 2 muxes per LUT6_2) [E].
module qf_fx (
    input  logic [15:0] h,
    output logic        sgn,
    output logic [39:0] mag
);
    logic [4:0]  e;
    logic [10:0] m;
    logic [4:0]  sh;
    always_comb begin : fx
        e   = h[14:10];
        m   = {e != 5'd0, h[9:0]};
        sh  = (e == 5'd0) ? 5'd0 : ((e == 5'd31) ? 5'd29 : e - 5'd1);
        mag = 40'(m) << sh;
        sgn = h[15];
    end
endmodule

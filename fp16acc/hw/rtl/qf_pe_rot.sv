// qf_pe_rot: one ternary term (k, t) of one block for all 8 lanes, registered: w[i] = t * (+/- mag of word (i + k)
// mod 8), as a 41-bit ones'-complement word {e, mag ^ {MW{e}}} (value mag, or -mag - 1 when e = 1); the missing +1 of
// every negated word is added later in the lane tree as a count of words with bit MW set.  Inactive term (t[0] = 0):
// w = 0.
//   e_n = sgn_n ^ t[1] is formed by the parent before its input register, so that every rotate stage stays a 5-input
//   function and two output bits share one LUT6_2:
//   stage A (k[2], rotate by 4) applies e:   y[i] = k[2] ? x[i+4] ^ e[i+4] : x[i] ^ e[i]   (x[i], x[i+4], e[i],
//                                            e[i+4], k[2]: the pair i, i+4 shares one LUT6_2)
//   stage B (k[1], rotate by 2):             z[i] = k[1] ? y[i+2] : y[i]                    (pair i, i+2: 4 inputs)
//   stage C (k[0], rotate by 1) + gate t[0]: w[i] = t[0] & (k[0] ? z[i+1] : z[i])          (pair i, i+1: 5 inputs)
// LUT [E]: 3 stages x 8 lanes x (MW+1) bits / 2 = 492 per term at MW = 40; FF: 8 x (MW+1) = 328.
module qf_pe_rot #(
    parameter int MW = 40
) (
    input  logic                  clk,
    input  logic [8*MW-1:0]       mag,   // word n at [MW*n +: MW]
    input  logic [7:0]            e,     // word n negated (sgn ^ t[1])
    input  logic [2:0]            k,
    input  logic                  act,   // t[0]
    output logic [8*(MW+1)-1:0]   w      // lane i at [(MW+1)*i +: MW+1], registered
);
    localparam int WW = MW + 1;
    logic [WW-1:0] x [8];
    logic [WW-1:0] y [8];
    logic [WW-1:0] z [8];
    logic [WW-1:0] r [8];
    always_comb begin : rot
        for (int n = 0; n < 8; n++) x[n] = {e[n], mag[MW*n +: MW] ^ {MW{e[n]}}};
        for (int i = 0; i < 8; i++) y[i] = k[2] ? x[(i + 4) % 8] : x[i];
        for (int i = 0; i < 8; i++) z[i] = k[1] ? y[(i + 2) % 8] : y[i];
        for (int i = 0; i < 8; i++) r[i] = act ? (k[0] ? z[(i + 1) % 8] : z[i]) : '0;
    end
    always_ff @(posedge clk) begin : reg_w
        for (int i = 0; i < 8; i++) w[WW*i +: WW] <= r[i];
    end
endmodule

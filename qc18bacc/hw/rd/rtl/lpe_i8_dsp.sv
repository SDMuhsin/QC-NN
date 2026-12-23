// lpe_i8_dsp: one lane of the int8 leaf PE as ONE directly instantiated DSP48E2 (pre-adder, multiplier, accumulator with the carry load).
//   AD  = D + A                  (INMODE 00100: D and A enabled, A2 path, B2 path; A = -N_neg, D = popcount)
//   M   = AD x B                 (27 x 18 multiplier, B = the plane weight)
//   P  <= Z + M                  (X = Y = M, W = 0; Z = 0 first item of a segment, P accumulate, C = carry load)
// Registers (all inside the DSP, input at cycle c):  AREG / DREG (c), ADREG (c + 1), BREG = 2 (c, c + 1), MREG (c + 2), PREG (c + 3):  P is
// visible in cycle c + 4.  OPMODEREG = CREG = 1: opmode and c are presented in cycle c + 2 (the cycle the product is in AD x B), the ALU uses
// them in cycle c + 3 together with the M register.
// opmode (OPMODE = {W[1:0], Z[2:0], Y[1:0], X[1:0]}): 0_0000_0101 P <= M; 0_0010_0101 P <= P + M; 0_0011_0101 P <= C + M;
//   0_0010_0000 P <= P (hold, X = Y = 0).  Everything else (ALUMODE 0, CARRYIN 0, no pattern detect, no SIMD) is tied off here.
// Why an instance and not inferred RTL: Vivado inference covers pre-add, multiply and a fixed accumulate, but not a dynamic Z mux {0, C, P};
// Yosys infers only the multiply (see hw/rd/tb/synth_yosys.sh).  The simulation model hw/rd/tb/dsp48e2_model.sv covers exactly this mode set.
module lpe_i8_dsp (
    input  logic        clk,
    input  logic [26:0] d,
    input  logic [29:0] a,
    input  logic [17:0] b,
    input  logic [47:0] c,
    input  logic [8:0]  opmode,
    output logic [47:0] p
);
    DSP48E2 #(
        .A_INPUT("DIRECT"), .B_INPUT("DIRECT"), .AMULTSEL("AD"), .BMULTSEL("B"), .PREADDINSEL("A"), .USE_MULT("MULTIPLY"),
        .USE_SIMD("ONE48"), .USE_PATTERN_DETECT("NO_PATDET"),
        .AREG(1), .ACASCREG(1), .BREG(2), .BCASCREG(2), .CREG(1), .DREG(1), .ADREG(1), .MREG(1), .PREG(1),
        .INMODEREG(1), .OPMODEREG(1), .ALUMODEREG(1), .CARRYINREG(1), .CARRYINSELREG(1)
    ) u_dsp (
        .CLK(clk), .A(a), .B(b), .C(c), .D(d), .INMODE(5'b00100), .OPMODE(opmode), .ALUMODE(4'b0000),
        .CARRYIN(1'b0), .CARRYINSEL(3'b000), .CARRYCASCIN(1'b0), .MULTSIGNIN(1'b0),
        .ACIN(30'd0), .BCIN(18'd0), .PCIN(48'd0),
        .CEA1(1'b1), .CEA2(1'b1), .CEAD(1'b1), .CEALUMODE(1'b1), .CEB1(1'b1), .CEB2(1'b1), .CEC(1'b1), .CECARRYIN(1'b1),
        .CECTRL(1'b1), .CED(1'b1), .CEINMODE(1'b1), .CEM(1'b1), .CEP(1'b1),
        .RSTA(1'b0), .RSTALLCARRYIN(1'b0), .RSTALUMODE(1'b0), .RSTB(1'b0), .RSTC(1'b0), .RSTCTRL(1'b0), .RSTD(1'b0),
        .RSTINMODE(1'b0), .RSTM(1'b0), .RSTP(1'b0),
        .P(p), .ACOUT(), .BCOUT(), .PCOUT(), .CARRYCASCOUT(), .CARRYOUT(), .MULTSIGNOUT(), .OVERFLOW(), .UNDERFLOW(),
        .PATTERNDETECT(), .PATTERNBDETECT(), .XOROUT());
endmodule

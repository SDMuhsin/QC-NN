// SIMULATION MODEL of the Xilinx DSP48E2 primitive, written for this repository; it is NOT the Xilinx unisim model and has not been checked against
// it.  It models only the mode of hw/rd/rtl/lpe_i8_dsp.sv and stops the simulation ($fatal) on any other parameter or control value:
//   parameters : AMULTSEL AD, BMULTSEL B, PREADDINSEL A, USE_MULT MULTIPLY, AREG 1, BREG 2, CREG 1, DREG 1, ADREG 1, MREG 1, PREG 1,
//                INMODEREG / OPMODEREG / ALUMODEREG 1, direct inputs, no SIMD, no pattern detect;
//   controls   : INMODE 00100 (AD = D + A, A2 and B2 paths), ALUMODE 0, CARRYIN 0, OPMODE W = 0, X = Y = (M or 0, together), Z = 0 / P / C,
//                clock enables 1, resets 0 (not modelled).
// Pipeline: A, D, B1, INMODE at the first edge, AD (and B2) at the second, M at the third, P at the fourth: P is visible 4 cycles after the
// inputs; OPMODE and C are registered once and used with the M register.  Vivado must confirm the mapping of lpe_i8_dsp at the route step.
module DSP48E2 #(
    parameter A_INPUT = "DIRECT", parameter B_INPUT = "DIRECT", parameter AMULTSEL = "A", parameter BMULTSEL = "B",
    parameter PREADDINSEL = "A", parameter USE_MULT = "MULTIPLY", parameter USE_SIMD = "ONE48", parameter USE_PATTERN_DETECT = "NO_PATDET",
    parameter integer AREG = 1, parameter integer ACASCREG = 1, parameter integer BREG = 1, parameter integer BCASCREG = 1,
    parameter integer CREG = 1, parameter integer DREG = 1, parameter integer ADREG = 1, parameter integer MREG = 1, parameter integer PREG = 1,
    parameter integer INMODEREG = 1, parameter integer OPMODEREG = 1, parameter integer ALUMODEREG = 1, parameter integer CARRYINREG = 1,
    parameter integer CARRYINSELREG = 1
) (
    input  logic        CLK,
    input  logic [29:0] A, ACIN,
    input  logic [17:0] B, BCIN,
    input  logic [47:0] C, PCIN,
    input  logic [26:0] D,
    input  logic [4:0]  INMODE,
    input  logic [8:0]  OPMODE,
    input  logic [3:0]  ALUMODE,
    input  logic        CARRYIN, CARRYCASCIN, MULTSIGNIN,
    input  logic [2:0]  CARRYINSEL,
    input  logic        CEA1, CEA2, CEAD, CEALUMODE, CEB1, CEB2, CEC, CECARRYIN, CECTRL, CED, CEINMODE, CEM, CEP,
    input  logic        RSTA, RSTALLCARRYIN, RSTALUMODE, RSTB, RSTC, RSTCTRL, RSTD, RSTINMODE, RSTM, RSTP,
    output logic [47:0] P,
    output logic [29:0] ACOUT,
    output logic [17:0] BCOUT,
    output logic [47:0] PCOUT,
    output logic        CARRYCASCOUT, MULTSIGNOUT, OVERFLOW, UNDERFLOW, PATTERNDETECT, PATTERNBDETECT,
    output logic [3:0]  CARRYOUT,
    output logic [7:0]  XOROUT
);
    initial begin
        if (A_INPUT != "DIRECT" || B_INPUT != "DIRECT" || AMULTSEL != "AD" || BMULTSEL != "B" || PREADDINSEL != "A" || USE_MULT != "MULTIPLY" ||
            USE_SIMD != "ONE48" || USE_PATTERN_DETECT != "NO_PATDET" || AREG != 1 || ACASCREG != 1 || BREG != 2 || BCASCREG != 2 || CREG != 1 ||
            DREG != 1 || ADREG != 1 || MREG != 1 || PREG != 1 || INMODEREG != 1 || OPMODEREG != 1 || ALUMODEREG != 1 || CARRYINREG != 1 ||
            CARRYINSELREG != 1)
            $fatal(1, "DSP48E2 sim model: parameter set not modelled");
    end

    logic signed [29:0] a2;
    logic signed [26:0] d_r, ad, ad_r;
    logic signed [17:0] b1, b2;
    logic signed [44:0] m;
    logic signed [47:0] c_r;
    logic        [8:0]  op_r;
    logic signed [47:0] x, z, alu;
    logic signed [47:0] p_r;

    assign P = p_r;
    assign ACOUT = '0; assign BCOUT = '0; assign PCOUT = p_r;
    assign CARRYCASCOUT = 1'b0; assign MULTSIGNOUT = 1'b0; assign OVERFLOW = 1'b0; assign UNDERFLOW = 1'b0;
    assign PATTERNDETECT = 1'b0; assign PATTERNBDETECT = 1'b0; assign CARRYOUT = '0; assign XOROUT = '0;

    always_comb begin
        case (op_r[3:0])
            4'b0101: x = 48'(m);
            4'b0000: x = '0;
            default: begin x = '0; $fatal(1, "DSP48E2 sim model: OPMODE X/Y %b not modelled", op_r[3:0]); end
        endcase
        case (op_r[6:4])
            3'b000:  z = '0;
            3'b010:  z = p_r;
            3'b011:  z = c_r;
            default: begin z = '0; $fatal(1, "DSP48E2 sim model: OPMODE Z %b not modelled", op_r[6:4]); end
        endcase
        if (op_r[8:7] != 2'b00) $fatal(1, "DSP48E2 sim model: OPMODE W not modelled");
        alu = z + x;
        ad  = 27'(a2) + d_r;                                                    // INMODE 00100: AD = D + A
    end

    always_ff @(posedge CLK) begin
        if (INMODE != 5'b00100) $fatal(1, "DSP48E2 sim model: INMODE %b not modelled", INMODE);
        if (ALUMODE != 4'b0000 || CARRYIN || CARRYINSEL != 3'b000) $fatal(1, "DSP48E2 sim model: ALUMODE / CARRYIN not modelled");
        a2   <= signed'(A);
        d_r  <= signed'(D);
        b1   <= signed'(B);
        b2   <= b1;
        c_r  <= signed'(C);
        op_r <= OPMODE;
        m    <= 45'(ad_r * b2);
        ad_r <= ad;
        p_r  <= alu;
    end
endmodule

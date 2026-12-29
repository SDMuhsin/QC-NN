// Route-gate harness (out-of-context implementation only, not chip RTL): wraps the layer engines (eng_bin, eng_hm, eng_i8) with
// stimulus and observation so that a generated top (gate/mktop.py) can place every engine of the network together, chained as in the network.
// Real interfaces only: program / input / residual streams and ready signals come from a 512-b LFSR (fixed non-zero start value, din mixed in;
// registered, rotated view per engine / PE),
// nothing is constant.  Engine outputs reach gt_obs (a registered observation stage outside the engine hierarchy) only through ports.
// gt_link : registered stream link (2-entry skid) between engines; GATE = 1: destination valid only while its ready is high (win contract).
// gt_fork : the same for one source and two window-former sinks (both see valid only while both are ready).
// Reset: every wrapper and link registers its reset input once more into a max_fanout register (the top drives one replica per consumer), so
// the harness reset is a registered, replicated tree and does not reach the engines through one high-fanout net.
module gt_stim #(parameter int NPE = 1, parameter int ROT = 0, parameter int IW = 32, parameter int RW = 136) (
    input  logic               clk, seed,
    output logic               pg_vld,
    output logic [31:0]        pg_data,
    output logic               in_raw,
    output logic [IW-1:0]      in_data,
    output logic [NPE-1:0]     rs_vld,
    output logic [NPE*RW-1:0]  rs_data,
    output logic               ob_rdy,
    output logic [NPE-1:0]     or_rdy
);
    localparam int R = (ROT * 97 + 13) % 512;
    // fixed non-zero power-up value (flop INIT), different per engine: the LFSR runs whatever din (seed) does
    logic [511:0] w = {16{32'h9E3779B9 ^ (32'(ROT) * 32'h85EBCA6B)}};
    wire  [511:0] r = (w >> R) | (w << (512 - R));
    always_ff @(posedge clk) begin
        w       <= {w[510:0], w[511] ^ w[509] ^ w[506] ^ w[503] ^ seed};
        pg_vld  <= r[0];
        pg_data <= r[1 +: 32];
        in_raw  <= r[40];
        for (int i = 0; i < IW; i++) in_data[i] <= r[(41 + i) % 512] ^ r[(200 + 3 * i) % 512];
        ob_rdy  <= r[270] | r[271];
    end
    for (genvar p = 0; p < NPE; p++) begin : g_p
        localparam int RP = (p * 61 + ROT * 97 + 29) % 512;
        wire [511:0] rp = (w >> RP) | (w << (512 - RP));
        always_ff @(posedge clk) begin
            rs_vld[p]             <= rp[110];
            for (int i = 0; i < RW; i++) rs_data[p * RW + i] <= rp[(111 + i) % 512];
            or_rdy[p]             <= rp[300] | rp[301];
        end
    end
endmodule

module gt_obs #(parameter int OW = 223) (
    input  logic          clk,
    input  logic [OW-1:0] x,
    output logic [31:0]   o
);
    localparam int N2 = (OW + 5) / 6;
    logic [OW-1:0] q1;
    logic [N2-1:0] q2;
    always_ff @(posedge clk) begin
        q1 <= x;
        for (int g = 0; g < N2; g++) begin
            logic a; a = 1'b0;
            for (int k = 0; k < 6; k++) if (g * 6 + k < OW) a ^= q1[g * 6 + k];
            q2[g] <= a;
        end
        for (int j = 0; j < 32; j++) begin
            logic a; a = 1'b0;
            for (int g = j; g < N2; g += 32) a ^= q2[g];
            o[j] <= a;
        end
    end
endmodule

module gt_link #(parameter int W = 64, parameter bit GATE = 1'b0) (
    input  logic         clk, rst_i,
    input  logic         s_vld,
    input  logic [W-1:0] s_data,
    output logic         s_rdy,
    output logic         d_vld,
    output logic [W-1:0] d_data,
    input  logic         d_rdy
);
    logic         rst_n;
    logic         v0, v1;
    logic [W-1:0] r0, r1;
    always_ff @(posedge clk) rst_n <= rst_i;
    assign s_rdy  = !v1;
    assign d_vld  = GATE ? (v0 && d_rdy) : v0;
    assign d_data = r0;
    wire pop  = d_vld && d_rdy;
    wire push = s_vld && !v1;
    always_ff @(posedge clk) begin
        if (!rst_n) begin v0 <= 1'b0; v1 <= 1'b0; end
        else begin
            if (pop) begin
                if (v1) begin r0 <= r1; v0 <= 1'b1; v1 <= push; if (push) r1 <= s_data; end
                else begin r0 <= s_data; v0 <= push; end
            end else if (push) begin
                if (v0) begin r1 <= s_data; v1 <= 1'b1; end
                else begin r0 <= s_data; v0 <= 1'b1; end
            end
        end
    end
endmodule

module gt_fork #(parameter int W = 64) (
    input  logic         clk, rst_i,
    input  logic         s_vld,
    input  logic [W-1:0] s_data,
    output logic         s_rdy,
    output logic         a_vld, b_vld,
    output logic [W-1:0] d_data,
    input  logic         a_rdy, b_rdy
);
    logic both, d_vld;
    assign both  = a_rdy && b_rdy;
    assign a_vld = d_vld;
    assign b_vld = d_vld;
    gt_link #(.W(W), .GATE(1'b1)) u_l (.clk, .rst_i, .s_vld, .s_data, .s_rdy, .d_vld, .d_data, .d_rdy(both));
endmodule

// eng_bin + stimulus + observation; IN_EXT / OB_EXT = in / ob stream through ports, RS_NX / OR_NX = PEs 0 .. N-1 of rs / or through ports
module gt_ebin #(
    parameter int NPE = 5, K = 3, S = 1, W = 32, H = 32, NB = 2, COUT = 64, NL = 4, DH = 2, DG = 16, NOB = 2, PXT = 3, GWK = 4,
    parameter bit HAS_RES = 1'b0, HAS_Y = 1'b0, HAS_B = 1'b0,
    parameter int OMODE = 0, RMODE = 0,
    parameter bit IN_EXT = 1'b0, OB_EXT = 1'b0,
    parameter int RS_NX = 0, OR_NX = 0, ROT = 0
) (
    input  logic                clk, rst_i, seed_i,
    input  logic                xin_vld,
    input  logic [31:0]         xin_data,
    output logic                xin_rdy,
    input  logic [NPE-1:0]      xrs_vld,
    input  logic [NPE*136-1:0]  xrs_data,
    output logic [NPE-1:0]      xrs_rdy,
    output logic [NPE-1:0]      xor_vld,
    output logic [NPE*136-1:0]  xor_data,
    input  logic [NPE-1:0]      xor_rdy,
    output logic                xob_vld,
    output logic [31:0]         xob_data,
    input  logic                xob_rdy,
    output logic [31:0]         o
);
    (* max_fanout = 64 *) logic rst_n;
    logic seed;
    always_ff @(posedge clk) begin rst_n <= rst_i; seed <= seed_i; end
    logic                 pg_vld, in_raw, ob_rdy_s, in_vld_s;
    logic [31:0]          pg_data, in_data_s;
    logic [NPE-1:0]       rs_vld_s, or_rdy_s;
    logic [NPE*136-1:0]   rs_data_s;
    gt_stim #(.NPE(NPE), .ROT(ROT), .IW(32), .RW(136)) u_stim (.clk, .seed, .pg_vld, .pg_data, .in_raw, .in_data(in_data_s), .rs_vld(rs_vld_s), .rs_data(rs_data_s),
        .ob_rdy(ob_rdy_s), .or_rdy(or_rdy_s));
    logic pg_rdy, run, in_rdy, err, ob_vld, in_vld, ob_rdy;
    logic [31:0] ob_data, in_data;
    logic        rs_vld [NPE], rs_rdy [NPE], or_vld [NPE], or_rdy [NPE];
    logic [135:0] rs_data [NPE], or_data [NPE];
    always_ff @(posedge clk) in_vld_s <= in_raw && in_rdy;
    assign in_vld   = IN_EXT ? xin_vld : in_vld_s;
    assign in_data  = IN_EXT ? xin_data : in_data_s;
    assign xin_rdy  = in_rdy;
    assign ob_rdy   = OB_EXT ? xob_rdy : ob_rdy_s;
    assign xob_vld  = ob_vld;
    assign xob_data = ob_data;
    for (genvar p = 0; p < NPE; p++) begin : g_io
        assign rs_vld[p]  = (p < RS_NX) ? xrs_vld[p] : rs_vld_s[p];
        assign rs_data[p] = (p < RS_NX) ? xrs_data[p*136 +: 136] : rs_data_s[p*136 +: 136];
        assign xrs_rdy[p] = rs_rdy[p];
        assign or_rdy[p]  = (p < OR_NX) ? xor_rdy[p] : or_rdy_s[p];
        assign xor_vld[p] = or_vld[p];
        assign xor_data[p*136 +: 136] = or_data[p];
    end
    eng_bin #(.NPE(NPE), .K(K), .S(S), .W(W), .H(H), .NB(NB), .COUT(COUT), .NL(NL), .DH(DH), .DG(DG), .NOB(NOB), .PXT(PXT), .GWK(GWK),
              .HAS_RES(HAS_RES), .HAS_Y(HAS_Y), .HAS_B(HAS_B), .OMODE(OMODE), .RMODE(RMODE)) u_eng (
        .clk, .rst_n, .pg_vld, .pg_data, .pg_rdy, .run, .in_vld, .in_data, .in_rdy, .rs_vld, .rs_data, .rs_rdy, .or_vld, .or_data, .or_rdy,
        .ob_vld, .ob_data, .ob_rdy, .err);
    localparam int OW = 4 + 33 + 138 * NPE;
    logic [OW-1:0] x;
    always_comb begin
        x = '0;
        x[0] = pg_rdy; x[1] = run; x[2] = err; x[3] = IN_EXT ? 1'b0 : in_rdy;
        if (!OB_EXT) x[4 +: 33] = {ob_vld, ob_data};
        for (int p = 0; p < NPE; p++) begin
            if (p >= OR_NX) x[37 + p * 138 +: 137] = {or_vld[p], or_data[p]};
            if (p >= RS_NX) x[37 + p * 138 + 137] = rs_rdy[p];
        end
    end
    gt_obs #(.OW(OW)) u_obs (.clk, .x, .o);
endmodule

// eng_hm (head of block 6) + stimulus + observation; in = 136 b group words, ob = 64 b plane-pair words
module gt_ehm #(parameter int NG = 32, NL = 8, DH = 4, parameter bit IN_EXT = 1'b0, OB_EXT = 1'b0, parameter int ROT = 0) (
    input  logic          clk, rst_i, seed_i,
    input  logic          xin_vld,
    input  logic [135:0]  xin_data,
    output logic          xin_rdy,
    output logic          xob_vld,
    output logic [63:0]   xob_data,
    input  logic          xob_rdy,
    output logic [31:0]   o
);
    (* max_fanout = 64 *) logic rst_n;
    logic seed;
    always_ff @(posedge clk) begin rst_n <= rst_i; seed <= seed_i; end
    logic          pg_vld, in_raw, ob_rdy_s, in_vld_s;
    logic [31:0]   pg_data;
    logic [135:0]  in_data_s, rsd;
    logic [0:0]    rsv, orr;
    gt_stim #(.NPE(1), .ROT(ROT), .IW(136), .RW(136)) u_stim (.clk, .seed, .pg_vld, .pg_data, .in_raw, .in_data(in_data_s), .rs_vld(rsv), .rs_data(rsd),
        .ob_rdy(ob_rdy_s), .or_rdy(orr));
    logic pg_rdy, run, in_rdy, err, ob_vld;
    logic [63:0] ob_data;
    always_ff @(posedge clk) in_vld_s <= in_raw && in_rdy;
    assign xin_rdy  = in_rdy;
    assign xob_vld  = ob_vld;
    assign xob_data = ob_data;
    eng_hm #(.NG(NG), .NL(NL), .DH(DH)) u_eng (.clk, .rst_n, .pg_vld, .pg_data, .pg_rdy, .run,
        .in_vld(IN_EXT ? xin_vld : in_vld_s), .in_data(IN_EXT ? xin_data : in_data_s), .in_rdy,
        .ob_vld, .ob_data, .ob_rdy(OB_EXT ? xob_rdy : ob_rdy_s), .err);
    logic [68:0] x;
    assign x = {pg_rdy, run, IN_EXT ? 1'b0 : in_rdy, err, OB_EXT ? 65'd0 : {ob_vld, ob_data}};
    gt_obs #(.OW(69)) u_obs (.clk, .x, .o);
endmodule

// eng_i8 (block 6 int8 pass) + stimulus + observation; in / ob = 64 b, rs / or = 8 x RW b; *_EXT = stream through ports
module gt_ei8 #(
    parameter int KIND = 2, NPE = 27, K = 3, S = 1, W = 4, H = 4, NB = 16, NL = 3, DH = 2, RW = 19,
    parameter bit IN_EXT = 1'b0, RS_EXT = 1'b0, OB_EXT = 1'b0, OR_EXT = 1'b0, parameter int ROT = 0
) (
    input  logic            clk, rst_i, seed_i,
    input  logic            xin_vld,
    input  logic [63:0]     xin_data,
    output logic            xin_rdy,
    input  logic            xrs_vld,
    input  logic [8*RW-1:0] xrs_data,
    output logic            xrs_rdy,
    output logic            xob_vld,
    output logic [63:0]     xob_data,
    input  logic            xob_rdy,
    output logic            xor_vld,
    output logic [8*RW-1:0] xor_data,
    input  logic            xor_rdy,
    output logic [31:0]     o
);
    (* max_fanout = 64 *) logic rst_n;
    logic seed;
    always_ff @(posedge clk) begin rst_n <= rst_i; seed <= seed_i; end
    logic            pg_vld, in_raw, ob_rdy_s, in_vld_s;
    logic [31:0]     pg_data;
    logic [63:0]     in_data_s;
    logic [0:0]      rs_vld_s, or_rdy_s;
    logic [8*RW-1:0] rs_data_s;
    gt_stim #(.NPE(1), .ROT(ROT), .IW(64), .RW(8 * RW)) u_stim (.clk, .seed, .pg_vld, .pg_data, .in_raw, .in_data(in_data_s), .rs_vld(rs_vld_s), .rs_data(rs_data_s),
        .ob_rdy(ob_rdy_s), .or_rdy(or_rdy_s));
    logic pg_rdy, run, in_rdy, rs_rdy, ob_vld, or_vld, err;
    logic [63:0] ob_data;
    logic [8*RW-1:0] or_data;
    always_ff @(posedge clk) in_vld_s <= in_raw && in_rdy;
    assign xin_rdy  = in_rdy;
    assign xrs_rdy  = rs_rdy;
    assign xob_vld  = ob_vld;
    assign xob_data = ob_data;
    assign xor_vld  = or_vld;
    assign xor_data = or_data;
    eng_i8 #(.KIND(KIND), .NPE(NPE), .K(K), .S(S), .W(W), .H(H), .NB(NB), .NL(NL), .DH(DH), .RW(RW)) u_eng (
        .clk, .rst_n, .pg_vld, .pg_data, .pg_rdy, .run,
        .in_vld(IN_EXT ? xin_vld : in_vld_s), .in_data(IN_EXT ? xin_data : in_data_s), .in_rdy,
        .rs_vld(RS_EXT ? xrs_vld : rs_vld_s[0]), .rs_data(RS_EXT ? xrs_data : rs_data_s), .rs_rdy,
        .ob_vld, .ob_data, .ob_rdy(OB_EXT ? xob_rdy : ob_rdy_s),
        .or_vld, .or_data, .or_rdy(OR_EXT ? xor_rdy : or_rdy_s[0]), .err);
    localparam int OW = 5 + 65 + 1 + 8 * RW;
    logic [OW-1:0] x;
    assign x = {pg_rdy, run, err, IN_EXT ? 1'b0 : in_rdy, RS_EXT ? 1'b0 : rs_rdy,
                OB_EXT ? 65'd0 : {ob_vld, ob_data}, OR_EXT ? {(1 + 8 * RW){1'b0}} : {or_vld, or_data}};
    gt_obs #(.OW(OW)) u_obs (.clk, .x, .o);
endmodule

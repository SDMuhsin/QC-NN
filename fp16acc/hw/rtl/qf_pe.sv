// qf_pe: one PE of the binary16-activation QC accelerator = one output pixel x 8 output channels (lanes), word-
// parallel: every cycle adds the 2 KB ternary terms of KB 8x8 QC blocks to 8 exact fixed-point accumulators.
//
// Inputs per cycle: a = 8 KB activations {sgn, mag[MW-1:0]} (qf_fx format, word n of block j at index 8j + n),
// c = KB decoded codes, block j at [10j+9:10j] = {k1[2:0], t1[1:0], k2[2:0], t2[1:0]}.  A term (k, t) is active iff
// t[0], negative iff t[1] & t[0]; it adds t * (-1)^sgn * mag of word (i + k) mod 8 of its block to lane i.
// Controls, all acting LAT = qf_pkg::qf_pe_lat(KB) clock edges after the edge that samples them:
//   valid:   acc <= (first ? 0 : acc) + this cycle's terms (exact, mod 2^ACC_W); valid = 0: acc holds, first ignored.
//   capture: shadow <= acc as it is after every input of earlier cycles, not this cycle's (so the capture of a
//            finished tile goes with the first of the next: zero-bubble tile switch).
//   shift:   (ignored when capture = 1) shadow <= sh_in, all 8 lanes in parallel.  sh_in is taken when the shift acts
//            (it is the next PE's sh_out, which acts with the same latency), so back-to-back shifts drain a chain
//            PE 0 <- PE 1 <- ... one PE per cycle.
//   sh_out = shadow, lane i at [ACC_W*i +: ACC_W].
// rst_n: synchronous, clears valid / capture / shift in the control pipeline only (acc and shadow are not reset).
//
// Pipeline (KB = 9, MW = 40, ACC_W = 52; LAT = 5) and LUT / FF estimate per stage [E] (LUT6_2 dual-output packing,
// ternary adders = 1 LUT6_2 per bit on CARRY8):
//   S0   input registers; e = sgn ^ t[1] per (block, term, word) formed before them  LUT    72   FF  3 096
//   S1   18 x qf_pe_rot: sign + 3-stage log rotate + gate, registered              LUT 8 856   FF  5 904
//   S2.. qf_pe_tree per lane: 3 registered ternary levels (19 -> 7 -> 3 -> 1)        LUT 3 256   FF  3 240
//   S5   acc (gated adder, first) + shadow (capture ? acc : sh_in, CE)             LUT   624   FF    832
//   control pipeline                                                               LUT    ~5   FF     20
//   total ~12 800 LUT (~89 per term slot of 144), ~13 100 FF.
module qf_pe
    import qf_pkg::*;
#(
    parameter int KB    = 9,
    parameter int MW    = 40,
    parameter int ACC_W = 52
) (
    input  logic                    clk,
    input  logic                    rst_n,
    input  logic [KB*8*(MW+1)-1:0]  a,
    input  logic [KB*10-1:0]        c,
    input  logic                    valid,
    input  logic                    first,
    input  logic                    capture,
    input  logic                    shift,
    input  logic [8*ACC_W-1:0]      sh_in,
    output logic [8*ACC_W-1:0]      sh_out
);
    localparam int LAT = qf_pe_lat(KB);
    localparam int NT  = 2 * KB;              // term slots per lane
    localparam int WW  = MW + 1;              // ones'-complement term word
    localparam int SW  = WW + 2 * qf_tree_lv(NT + 1);

    // qf_fx magnitudes are 40 bits: a narrower MW would drop their top bits, so such a PE does not elaborate
    if (MW < 40) begin : g_mw_below_40
        $fatal(1, "qf_pe: MW = %0d, qf_fx magnitudes need MW >= 40", MW);
    end

    // ---- S0: input registers (magnitudes, per-term word signs, rotate amounts, activity, controls)
    logic [KB*8*MW-1:0] mag_q;
    logic [NT*8-1:0]    e_q;                  // term m = 2j + n (n = 0: k1 / t1), word w at [8m + w]
    logic [NT*3-1:0]    k_q;
    logic [NT-1:0]      act_q;
    always_ff @(posedge clk) begin : s0
        for (int j = 0; j < KB; j++) begin : blk
            for (int n = 0; n < 2; n++) begin : term
                logic [4:0] kt;
                kt = (n == 0) ? c[10*j+5 +: 5] : c[10*j +: 5];
                k_q[3*(2*j+n) +: 3] <= kt[4:2];
                act_q[2*j+n]         <= kt[0];
                for (int w = 0; w < 8; w++) e_q[8*(2*j+n) + w] <= a[WW*(8*j+w) + MW] ^ kt[1];
            end
            for (int w = 0; w < 8; w++) mag_q[MW*(8*j+w) +: MW] <= a[WW*(8*j+w) +: MW];
        end
    end

    // control pipeline: {valid, first, capture, shift}; stage LAT-1 acts at the S5 update; ctl_d[s] = input of stage s
    logic [3:0] ctl_q [LAT];
    logic [3:0] ctl_d [LAT];
    always_comb begin : ctl_in
        ctl_d[0] = {valid, first, capture, shift};
        for (int s = 1; s < LAT; s++) ctl_d[s] = ctl_q[s-1];
    end
    always_ff @(posedge clk) begin : ctl_pipe
        for (int s = 0; s < LAT; s++) begin : stage
            ctl_q[s][2] <= ctl_d[s][2];
            if (!rst_n) {ctl_q[s][3], ctl_q[s][1:0]} <= 3'b000;
            else        {ctl_q[s][3], ctl_q[s][1:0]} <= {ctl_d[s][3], ctl_d[s][1:0]};
        end
    end

    // ---- S1: one rotator per (block, term)
    logic [NT*8*WW-1:0] w_q;                  // term m, lane i at [WW*(8m + i) +: WW]
    for (genvar m = 0; m < NT; m++) begin : g_term
        qf_pe_rot #(.MW(MW)) u_rot (
            .clk, .mag(mag_q[MW*8*(m/2) +: MW*8]), .e(e_q[8*m +: 8]), .k(k_q[3*m +: 3]), .act(act_q[m]),
            .w(w_q[WW*8*m +: WW*8]));
    end

    // ---- S2 .. S(LAT-1): per-lane adder tree;  S(LAT): accumulator + shadow
    for (genvar i = 0; i < 8; i++) begin : g_lane
        logic [NT*WW-1:0] lw;
        for (genvar m = 0; m < NT; m++) begin : g_gather
            assign lw[WW*m +: WW] = w_q[WW*(8*m + i) +: WW];
        end
        logic [SW-1:0] s;
        qf_pe_tree #(.NT(NT), .W0(WW)) u_tree (.clk, .w(lw), .s);
        qf_pe_acc #(.SW(SW), .ACC_W(ACC_W)) u_acc (
            .clk, .s, .valid(ctl_q[LAT-1][3]), .first(ctl_q[LAT-1][2]), .capture(ctl_q[LAT-1][1]),
            .shift(ctl_q[LAT-1][0]), .sh_in(sh_in[ACC_W*i +: ACC_W]), .shd(sh_out[ACC_W*i +: ACC_W]));
    end
endmodule

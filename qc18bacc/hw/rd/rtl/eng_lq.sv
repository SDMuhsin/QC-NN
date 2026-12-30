// eng_lq: lane pipeline shared by the layer engines (eng_lane: pixel scheduler of the int8 engine eng_i8; eng_bl: per-PE group scheduler of the binary engine
// eng_bin): NL requant lanes, their parameter RAMs and the tag pipeline that aligns early fields, late fields, the residual and the results.
// A scheduler issues one SLOT per cycle (`go`, tag g = group, s = slot, x = tag of the pixel, `last` on the final slot of a pixel): slot s of lane l is
// channel s NL + l of the 8-channel group `g` (absent when the index is >= 8).  Per slot
//   raw word   : `raw_q`, 8 lanes x ACC_W b of the group, valid ED - 1 = 2 cycles after `go` (the scheduler reads its store with the slot's group)  -> acc by slot
//   parameters : LP RAM {g, s} (NL x LPW b, early fields), read at `go`;  TP RAM {g, s} (NL x TPW b, late fields), read LATE - 1 cycles later
//   residual   : `res_q` (8 channels x RW b), valid 2 cycles after the address `res_addr` = {x, g} of the slot, presented LATE cycles after `go`
// Results appear LAT cycles after the lane's early fields, tagged (o_g, o_s) of their slot.  `res_done` pulses at the slot flagged `last`, when its residual has been read.
// DIST: the parameter RAMs are distributed RAM (a few entries of a wide word), else block RAM (the int8 engines; the binary engines per rq_pkg::RQ_LP_DIST).
// LANE 0: rqw_lane (2 DSP48E2, int8 layers; OMODE = omode 0 c1 / 1 sc / 2 c2; LPW 58 {sgn, bias, m, k}, TPW 21 {t}, TP RAM only for OMODE 2)
// LANE 1: rq_lane  (1 DSP48E2, binary layers; OMODE, RMODE fixed per layer; LPW 45 {sgn, bias 16 b, m 28 b}, TPW 36 {sel 4 b, h 16 b, t 16 b}, residual `sv` RW = 17 b)
module eng_lq
    import rqw_pkg::*;
    import rq_pkg::*;
#(
    parameter int LANE  = 0,
    parameter int OMODE = 2,
    parameter int RMODE = 0,
    parameter int NL    = 3,
    parameter int GW    = 6,
    parameter int PB    = 4,
    parameter int ACC_W = 19,
    parameter int RW    = 19,
    parameter int LPW   = (LANE == 0) ? 58 : 45,
    parameter int TPW   = (LANE == 0) ? 21 : 36,
    parameter int HAS_T = (LANE == 1) || (OMODE == 2),
    parameter int NS    = (8 + NL - 1) / NL,
    parameter int SB    = (NS > 1) ? $clog2(NS) : 1,
    parameter int LAW   = GW + SB,
    parameter bit DIST  = 1'b0
) (
    input  logic                    clk,
    input  logic                    rst_n,
    input  logic                    go,
    input  logic [GW-1:0]           g,
    input  logic [SB-1:0]           s,
    input  logic [PB-1:0]           x,
    input  logic                    last,
    input  logic [8*ACC_W-1:0]      raw_q,
    input  logic                    lp_we,
    input  logic [LAW-1:0]          lp_addr,
    input  logic [NL*LPW-1:0]       lp_data,
    input  logic                    tp_we,
    input  logic [LAW-1:0]          tp_addr,
    input  logic [NL*TPW-1:0]       tp_data,
    output logic [PB+GW-1:0]        res_addr,
    input  logic [8*RW-1:0]         res_q,
    output logic                    res_done,
    output logic                    o_v,
    output logic [GW-1:0]           o_g,
    output logic [SB-1:0]           o_s,
    output logic [PB-1:0]           o_x,
    output logic                    o_lv [NL],
    output logic signed [RW-1:0]    o_y  [NL],
    output logic                    o_b  [NL]
);
    localparam int LATE = (LANE == 0) ? RQW_LATE : RQ_LATE;
    localparam int LAT  = (LANE == 0) ? RQW_LAT : RQ_LAT;
    localparam int ED   = 3;                            // cycles from go to the lane inputs: RAM array read, RAM output register, lane input register (absorbed by the lane DSPs)
    localparam int TD   = LAT + ED;                     // tag stage of the late fields' addresses = LATE; of the lane inputs = ED; of the results = ED + LAT

    // tag pipeline: tag stage i is the slot issued i cycles ago
    logic          tv [0:TD];
    logic [GW-1:0] tg [0:TD];
    logic [SB-1:0] ts [0:TD];
    logic [PB-1:0] tx [0:TD];
    logic          tl [0:TD];
    always_comb begin
        tv[0] = go; tg[0] = g; ts[0] = s; tx[0] = x; tl[0] = go && last;
    end
    always_ff @(posedge clk) begin
        for (int i = 1; i <= TD; i++) begin
            tv[i] <= rst_n && tv[i-1]; tg[i] <= tg[i-1]; ts[i] <= ts[i-1]; tx[i] <= tx[i-1]; tl[i] <= tl[i-1];
        end
    end

    // parameter RAMs: the early fields of a slot are at the lanes ED cycles after its `go`, in line with the raw word, the late fields LATE cycles after them.
    // DIST (distributed RAM, a few entries of a wide word): the read address is the tag of the slot ED - 1 cycles after `go`: one register after the RAM, no
    // delay line of data.  Block RAM: read at `go`, then the RAM output register and the lane input register (absorbed by the RAM / the lane DSPs).
    logic [NL*LPW-1:0] pq;
    logic [NL*TPW-1:0] tq;
    if (DIST) begin : g_lpd
        (* ram_style = "distributed" *) logic [NL*LPW-1:0] lp_mem [0:(1 << LAW)-1];
        always_ff @(posedge clk) begin
            if (lp_we) lp_mem[lp_addr] <= lp_data;
            pq <= lp_mem[{tg[ED-1], ts[ED-1]}];
        end
    end else begin : g_lpb
        (* ram_style = "block" *) logic [NL*LPW-1:0] lp_mem [0:(1 << LAW)-1];
        logic [ED-1:0][NL*LPW-1:0] pqp;                       // packed: plain registers (an unpacked array is a memory to the synthesis tools)
        always_ff @(posedge clk) begin
            if (lp_we) lp_mem[lp_addr] <= lp_data;
            pqp[0] <= lp_mem[{g, s}];
        end
        always_ff @(posedge clk) for (int i = 1; i < ED; i++) pqp[i] <= pqp[i-1];
        assign pq = pqp[ED-1];
    end
    if (HAS_T && DIST) begin : g_td
        (* ram_style = "distributed" *) logic [NL*TPW-1:0] tp_mem [0:(1 << LAW)-1];
        always_ff @(posedge clk) begin
            if (tp_we) tp_mem[tp_addr] <= tp_data;
            tq <= tp_mem[{tg[LATE+ED-1], ts[LATE+ED-1]}];
        end
    end else if (HAS_T) begin : g_t
        (* ram_style = "block" *) logic [NL*TPW-1:0] tp_mem [0:(1 << LAW)-1];
        logic [ED-1:0][NL*TPW-1:0] tqp;
        (* dont_touch = "true" *) logic [LAW-1:0] ta;          // read address: the tag of stage LATE in a register of its own, next to the RAMs
        always_ff @(posedge clk) begin
            ta <= {tg[LATE-1], ts[LATE-1]};
            if (tp_we) tp_mem[tp_addr] <= tp_data;
            tqp[0] <= tp_mem[ta];
        end
        always_ff @(posedge clk) for (int i = 1; i < ED; i++) tqp[i] <= tqp[i-1];
        assign tq = tqp[ED-1];
    end else begin : g_nt
        assign tq = '0;
    end
    assign res_addr = {tx[LATE], tg[LATE]};
    assign res_done = tv[LATE] && tl[LATE];

    // lanes
    logic [8*RW-1:0]         res_i;
    always_ff @(posedge clk) res_i <= res_q;
    logic signed [ACC_W-1:0] acc_l [NL];
    logic                    lv    [NL];
    logic signed [RW-1:0]    r_l   [NL];
    // lane inputs of stage ED: the raw word's channel of the slot is selected from raw_q and registered (acc_l, lv), so the lane's input adder feeds
    // the DSP straight from a register; the select comes from a DONT_TOUCH copy per lane of the slot tag of stage ED - 1 (tsl, tvl: loaded from
    // stage ED - 2).  Stage LATE + ED (residual): res_q registered, then selected by a DONT_TOUCH copy per lane of the tag (tsr).
    for (genvar l = 0; l < NL; l++) begin : g_sel
        (* dont_touch = "true" *) logic          tvl;
        (* dont_touch = "true" *) logic [SB-1:0] tsl, tsr;
        logic signed [ACC_W-1:0] acc_n;
        logic                    hit;
        always_comb begin
            acc_n = '0; hit = 1'b0; r_l[l] = '0;
            for (int k = 0; k < NS; k++) begin
                if (int'(tsl) == k && k * NL + l < 8) begin
                    acc_n = raw_q[(k * NL + l) * ACC_W +: ACC_W];
                    hit   = 1'b1;
                end
                if (int'(tsr) == k && k * NL + l < 8) r_l[l] = res_i[(k * NL + l) * RW +: RW];
            end
        end
        always_ff @(posedge clk) begin
            tvl      <= rst_n && tv[ED-2];
            tsl      <= ts[ED-2];
            tsr      <= ts[LATE + ED - 1];
            acc_l[l] <= acc_n;
            lv[l]    <= rst_n && tvl && hit;
        end
    end
    for (genvar l = 0; l < NL; l++) begin : g_lane
        if (LANE == 0) begin : g_w
            wire [57:0] pf = pq[LPW*l +: 58];
            rqw_lane #(.AW(ACC_W), .RW(RW)) u_lane (
                .clk, .rst_n, .vld(lv[l]), .acc(acc_l[l]), .sgn(pf[57]), .bias(pf[56:37]), .m(pf[36:6]), .k(pf[5:0]),
                .omode(2'(OMODE)), .r(r_l[l]), .t(tq[TPW*l +: 21]), .vld_o(o_lv[l]), .y_o(o_y[l]), .b_o(o_b[l]));
        end else begin : g_n
            wire [44:0] pf = pq[LPW*l +: 45];
            wire [35:0] tf = tq[TPW*l +: 36];
            rq_lane #(.MW(28)) u_lane (
                .clk, .rst_n, .vld(lv[l]), .acc(20'(acc_l[l])), .sgn(pf[44]), .bias(pf[43:28]), .m(pf[27:0]), .sel(tf[35:32]), .h(tf[31:16]),
                .sv(r_l[l]), .rmode(2'(RMODE)), .omode(2'(OMODE)), .t(tf[15:0]), .vld_o(o_lv[l]), .y_o(o_y[l]), .b_o(o_b[l]));
        end
    end
    assign o_v = tv[TD];
    assign o_g = tg[TD];
    assign o_s = ts[TD];
    assign o_x = tx[TD];
endmodule

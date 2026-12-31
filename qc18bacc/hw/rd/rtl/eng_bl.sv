// eng_bl: lane stage of ONE leaf PE of the binary layer engine eng_bin for a pass with an integer output (b*.sc: r, b*.c2: y; compare-only passes use eng_tl, no lane).  The PE (lpe) finishes a group (8 output channels, raw sums o_sum) every NCH rows at the earliest and
// cannot be stalled; this stage turns every finished group into results at that rate without a shared collector:
//   input FIFO   DH entries of {raw sums, group number kk of the pixel, pixel tag}, written by the PE, read by the slot sequencer
//   sequencer    one slot per cycle: a group takes NS = ceil(8 / NL) slots (eng_lq, NL rq_lanes of this PE: slot s of lane l = channel s NL + l of the group)
//   eng_lq       lanes, parameter RAMs {kk, s} of this PE, residual (HAS_RES: eng_res ring of this PE's groups, stream rs), results tagged (kk, s, pixel)
//   outputs      OUT 1: group stream or (eng_out, KIND 1: 8 channels x RW b per word, the PE's groups in pixel order); OUT 2: plane-pair words ob (eng_out, KIND 0: the int8 map y in
//                [0, 127] as the window input of an int8 layer, groups ascending: the head stage eng_hm, no PE: groups pushed while in_room); HAS_B: byte of compare bits per finished
//                group (by_*: global group index cfg_g0 + kk, pixel tag) for eng_bits
// Admission control replaces back-pressure: the engine starts a pixel (pix_start) only when `ok_start` of every PE is high: the output FIFO has room for the PE's cfg_nout
// groups (credit reserved at the start, returned when a group is taken) and the residual ring holds the pixel's groups (HAS_RES).  Once started, a pixel never waits.
// The sequencer stalls at a slot 0 without output room (can_issue) all the same: with OUT 2 that is the only back-pressure (the producer pushes only while in_room).
// `err` (sticky; also a fatal assertion in simulation) = the input FIFO overflowed: the lanes are too few for the group rate of this PE (the program's PE split decides DH, NL).
module eng_bl #(
    parameter int NL      = 4,
    parameter int ACC_W   = 11,
    parameter int RW      = 17,
    parameter int DH      = 2,
    parameter int GWK     = 4,              // bits of kk (cfg_nout <= 2^GWK)
    parameter int GWG     = 6,              // bits of the global group index
    parameter int PXT     = 3,              // bits of the pixel tag (also the residual ring: 2^PXT pixels)
    parameter bit HAS_RES = 1'b0,
    parameter int OUT     = 1,              // 1: group stream or, 2: plane words ob
    parameter bit HAS_B   = 1'b0,
    parameter int RMODE   = 0,
    parameter int OMODE   = 0,
    parameter int DG      = 16,
    parameter bit LP_DIST = rq_pkg::RQ_LP_DIST, // lane parameter RAMs: 1 distributed, 0 block RAM
    parameter int NS      = (8 + NL - 1) / NL,
    parameter int SB      = (NS > 1) ? $clog2(NS) : 1,
    parameter int LAW     = GWK + SB,
    parameter int EW      = (DH > 1) ? $clog2(DH) : 1,
    parameter int CW      = $clog2(DH + 1),
    parameter int CR      = $clog2(DG) + 1
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic [GWG-1:0]      cfg_g0,
    input  logic [5:0]          cfg_nout,
    input  logic                pix_start,
    output logic                ok_start,
    input  logic                o_vld,
    input  logic [8*ACC_W-1:0]  o_sum,
    input  logic                lp_we,
    input  logic [LAW-1:0]      lp_addr,
    input  logic [NL*45-1:0]    lp_data,
    input  logic                tp_we,
    input  logic [LAW-1:0]      tp_addr,
    input  logic [NL*36-1:0]    tp_data,
    input  logic                rs_vld,
    input  logic [8*RW-1:0]     rs_data,
    output logic                rs_rdy,
    output logic                or_vld,
    output logic [8*RW-1:0]     or_data,
    input  logic                or_rdy,
    output logic                ob_vld,
    output logic [63:0]         ob_data,
    input  logic                ob_rdy,
    output logic                in_room,
    output logic                by_v,
    output logic [GWG-1:0]      by_g,
    output logic [PXT-1:0]      by_x,
    output logic [7:0]          by_d,
    output logic                err
);
    wire [GWK-1:0] nm1 = GWK'(cfg_nout - 6'd1);

    // ---- input FIFO: the PE writes (kk counts its groups of the pixel, pxo its pixels), the sequencer reads the head
    logic [8*ACC_W-1:0] es [DH];
    logic [GWK-1:0]     ek [DH];
    logic [PXT-1:0]     ex [DH];
    logic               el [DH];                    // the entry is the PE's last group of its pixel (ek == cfg_nout - 1), flagged at the write
    logic [EW-1:0]      wp, rp;
    logic [CW-1:0]      cnt;
    logic [GWK-1:0]     kk;
    logic [PXT-1:0]     pxo;
    logic               act, pop, can_issue;
    logic [SB-1:0]      s;
    wire last_slot = (int'(s) == NS - 1);
    wire go        = act && (s != '0 || can_issue);
    assign pop     = go && last_slot;
    assign in_room = (int'(cnt) < DH);
    wire [EW-1:0] rp_n = (int'(rp) == DH - 1) ? '0 : rp + 1'b1;      // next read pointer (rp and its copies rpd)
    // entry sums: written one cycle after o_vld from a registered copy (isum), by write strobes registered per entry and lane (iwe: DONT_TOUCH,
    // ACC_W loads each); the sequencer reads an entry two cycles after its o_vld at the earliest (cnt -> act -> go), so the later write is never missed
    logic [8*ACC_W-1:0] isum;
    (* dont_touch = "true" *) logic [7:0] iwe [DH];
    always_ff @(posedge clk) begin
        isum <= o_sum;
        for (int e = 0; e < DH; e++) iwe[e] <= {8{rst_n && o_vld && int'(wp) == e}};
        for (int e = 0; e < DH; e++)
            for (int i = 0; i < 8; i++)
                if (iwe[e][i]) es[e][ACC_W*i +: ACC_W] <= isum[ACC_W*i +: ACC_W];
    end
    always_ff @(posedge clk) begin
        if (o_vld) begin ek[wp] <= kk; ex[wp] <= pxo; el[wp] <= (kk == nm1); end
        if (!rst_n) begin
            wp <= '0; rp <= '0; cnt <= '0; kk <= '0; pxo <= '0; act <= 1'b0; s <= '0; err <= 1'b0;
        end else begin
            if (o_vld) begin
                wp <= (int'(wp) == DH - 1) ? '0 : wp + 1'b1;
                if (kk == nm1) begin kk <= '0; pxo <= pxo + 1'b1; end
                else kk <= kk + 1'b1;
                if (int'(cnt) == DH) err <= 1'b1;
            end
            if (pop) rp <= rp_n;
            cnt <= cnt + CW'(o_vld) - CW'(pop);
            if (!act) begin
                if (cnt != '0) begin act <= 1'b1; s <= '0; end
            end else if (go) begin
                if (last_slot) begin s <= '0; act <= (int'(cnt) > 1); end
                else s <= s + 1'b1;
            end
        end
    end
    logic [8*ACC_W-1:0] raw_q, raw_a;
    // rpd: DONT_TOUCH copies of rp for the wide sum select, one per channel i (ACC_W select loads each, next to that channel's raw_a bits), so rp
    // drives only the tag select (ek, ex: the lane parameter RAM address); loaded exactly as rp (same reset, enable and next value rp_n: flip-flops only)
    for (genvar i = 0; i < 8; i++) begin : g_rd
        (* dont_touch = "true" *) logic [EW-1:0] rpd;
        logic [ACC_W-1:0] ra;
        always_ff @(posedge clk) begin
            if (!rst_n) rpd <= '0;
            else if (pop) rpd <= rp_n;
            ra <= es[rpd][ACC_W*i +: ACC_W];
        end
        assign raw_a[ACC_W*i +: ACC_W] = ra;
    end
    always_ff @(posedge clk) raw_q <= raw_a;       // the word of the slot issued by go is on raw_q two cycles later (eng_lq)

    // ---- lanes
    logic                 res_done, o_v, o_lv [NL], o_b [NL];
    logic [GWK-1:0]       o_g;
    logic [SB-1:0]        o_s;
    logic [PXT-1:0]       o_x;
    logic signed [RW-1:0] o_y [NL];
    logic [PXT+GWK-1:0]   res_addr;
    logic [8*RW-1:0]      res_q;
    eng_lq #(.LANE(1), .OMODE(OMODE), .RMODE(RMODE), .NL(NL), .GW(GWK), .PB(PXT), .ACC_W(ACC_W), .RW(RW), .DIST(LP_DIST)) u_lq (
        .clk, .rst_n, .go, .g(ek[rp]), .s, .x(ex[rp]), .last(last_slot && el[rp]), .raw_q, .lp_we, .lp_addr, .lp_data, .tp_we, .tp_addr, .tp_data,
        .res_addr, .res_q, .res_done, .o_v, .o_g, .o_s, .o_x, .o_lv, .o_y, .o_b);

    // ---- residual ring (this PE's groups of the pixels, stream order = consumption order)
    logic res_ok;
    if (HAS_RES) begin : g_res
        eng_res #(.NG(1 << GWK), .NPIX(1 << PXT), .RW(RW)) u_res (
            .clk, .rst_n, .ng_m1(nm1), .rs_vld, .rs_data, .rs_rdy, .lane_start(pix_start), .res_ok, .rd_done(res_done), .rd_addr(res_addr), .rd_q(res_q));
    end else begin : g_nores
        assign rs_rdy = 1'b0;
        assign res_ok = 1'b1;
        assign res_q  = '0;
    end

    // ---- group stream and its credit
    logic [CR-1:0] ocred;
    if (OUT == 2) begin : g_pl
        eng_out #(.KIND(0), .NL(NL), .NG(1 << GWK), .RW(RW), .DQ(8)) u_out (
            .clk, .rst_n, .iss(go && s == '0), .iss_g(ek[rp]), .can_issue, .o_v, .o_g, .o_s, .o_lv, .o_y, .o_b,
            .ob_vld, .ob_data, .ob_rdy, .or_vld(), .or_data(), .or_rdy(1'b1));
        assign or_vld   = 1'b0;
        assign or_data  = '0;
        assign ocred    = '0;
        assign ok_start = (cfg_nout == '0 || res_ok);
    end else begin : g_y
        eng_out #(.KIND(1), .NL(NL), .NG(1 << GWK), .RW(RW), .DG(DG)) u_out (
            .clk, .rst_n, .iss(go && s == '0), .iss_g(ek[rp]), .can_issue, .o_v, .o_g, .o_s, .o_lv, .o_y, .o_b,
            .ob_vld(), .ob_data(), .ob_rdy(1'b1), .or_vld, .or_data, .or_rdy);
        assign ob_vld  = 1'b0;
        assign ob_data = '0;
        always_ff @(posedge clk) begin
            if (!rst_n) ocred <= CR'(DG);
            else ocred <= ocred - (pix_start ? CR'(cfg_nout) : '0) + CR'(or_vld && or_rdy);
        end
        assign ok_start = (cfg_nout == '0 || res_ok) && (int'(ocred) >= int'(cfg_nout));
    end

    // ---- byte of compare bits per finished group
    if (HAS_B) begin : g_b
        logic [7:0]       br;
        logic [GWG-1:0]   bg;
        logic [PXT-1:0]   bx;
        logic             bp;
        always_ff @(posedge clk) begin
            for (int l = 0; l < NL; l++)
                for (int k = 0; k < NS; k++)
                    if (o_lv[l] && int'(o_s) == k && k * NL + l < 8) br[k * NL + l] <= o_b[l];
            bp <= rst_n && o_v && int'(o_s) == NS - 1;
            bg <= cfg_g0 + GWG'(o_g);
            bx <= o_x;
        end
        assign by_v = bp;
        assign by_g = bg;
        assign by_x = bx;
        assign by_d = br;
    end else begin : g_nb
        assign by_v = 1'b0;
        assign by_g = '0;
        assign by_x = '0;
        assign by_d = '0;
    end

`ifndef SYNTHESIS
    always @(posedge clk) if (rst_n) begin
        if (o_vld && int'(cnt) == DH) $fatal(1, "eng_bl: the PE finished a group with its input FIFO full (DH %0d, NL %0d: lanes too few for the group rate)", DH, NL);
    end
`endif
endmodule

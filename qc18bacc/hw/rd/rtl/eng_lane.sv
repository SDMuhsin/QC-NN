// eng_lane: requant stage of the layer engine: NL wide lanes (rqw_lane) read the pixel RAM of eng_col group by group and requantise the raw sums.
// Slot schedule: the lane stage handles one pixel at a time (bank lb cycles through the NBK banks in pixel order), group g = 0 .. NG - 1, NS = ceil(8 / NL) slots per group, one slot per
// cycle; slot s of lane l is channel 8 g + s NL + l of the group (absent when the index is >= 8).  Per slot the stage reads
//   raw word   : pixel RAM {lb, g}  (8 lanes x ACC_W b)            -> acc of the lanes (NS:1 mux by slot)
//   parameters : LP RAM {g, s} (NL x {sgn, bias, m0, k})            -> early fields of the lanes
//   T          : TP RAM {g, s}, residual: eng_res {pixel, g}        -> late fields, read RQW_LATE - 1 cycles after the early ones (address from the tag pipe)
// The slots of a group are issued only when the output stage has room for the group (can_issue, checked at slot 0): a stalled output never loses data.
// A pixel is started when its raw sums are complete (full[lb]) and, with a residual input, the residual of the pixel is in (res_ok).
// Results appear RQW_LAT cycles after the lane's early fields, tagged (g, s) of their slot.
module eng_lane
    import rqw_pkg::*;
#(
    parameter int KIND  = 2,            // 0: c1 (int8 map clamp), 1: sc (r), 2: c2 (residual, saturate, threshold)
    parameter int NL    = 3,
    parameter int NG    = 64,
    parameter int NPIX  = 16,
    parameter int ACC_W = 19,
    parameter int RW    = 19,
    parameter int NS    = (8 + NL - 1) / NL,
    parameter int GW    = $clog2(NG),
    parameter int SB    = (NS > 1) ? $clog2(NS) : 1,
    parameter int PB    = $clog2(NPIX),
    parameter int LAW   = GW + SB,
    parameter int NBK   = 2,            // pixel RAM banks of eng_col
    parameter int BW    = (NBK > 1) ? $clog2(NBK) : 1
) (
    input  logic                    clk,
    input  logic                    rst_n,
    // pixel RAM of eng_col
    input  logic [NBK-1:0]          full,
    output logic [GW+BW-1:0]        raw_addr,
    input  logic [8*ACC_W-1:0]      raw_q,
    output logic                    lane_done,
    output logic [BW-1:0]           lane_bank,
    // lane parameter RAMs (loaded by eng_pg)
    input  logic                    lp_we,
    input  logic [LAW-1:0]          lp_addr,
    input  logic [NL*58-1:0]        lp_data,
    input  logic                    tp_we,
    input  logic [LAW-1:0]          tp_addr,
    input  logic [NL*21-1:0]        tp_data,
    // residual store of eng_res (KIND 2)
    input  logic                    res_ok,
    output logic                    res_start,
    output logic [PB+GW-1:0]        res_addr,
    input  logic [8*RW-1:0]         res_q,
    output logic                    res_done,
    // output stage
    input  logic                    can_issue,
    output logic                    iss,
    output logic [GW-1:0]           iss_g,
    output logic                    o_v,
    output logic [GW-1:0]           o_g,
    output logic [SB-1:0]           o_s,
    output logic                    o_lv [NL],
    output logic signed [RW-1:0]    o_y  [NL],
    output logic                    o_b  [NL]
);
    localparam int LATE = RQW_LATE, ED = 3, TD = RQW_LAT + ED;   // tag stage of the late fields' addresses = LATE; of the lane inputs (RAM address + ED cycles) = ED; of the results = ED + RQW_LAT
    logic             act;
    logic [BW-1:0]    lb;
    logic [GW-1:0]    g;
    logic [SB-1:0]    s;
    logic [PB-1:0]    px;
    wire last_slot = (int'(g) == NG - 1) && (int'(s) == NS - 1);
    wire go        = act && (s != '0 || can_issue);
    wire start_pix = !act && full[lb] && res_ok;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            act <= 1'b0; lb <= '0; g <= '0; s <= '0; px <= '0;
        end else if (start_pix) begin
            act <= 1'b1; g <= '0; s <= '0;
        end else if (go) begin
            if (last_slot) begin act <= 1'b0; lb <= (int'(lb) == NBK - 1) ? '0 : lb + 1'b1; px <= px + 1'b1; end
            else if (int'(s) == NS - 1) begin s <= '0; g <= g + 1'b1; end
            else s <= s + 1'b1;
        end
    end
    assign raw_addr  = {lb, g};
    assign lane_done = go && last_slot;
    assign lane_bank = lb;
    assign res_start = start_pix;
    assign iss       = go && s == '0;
    assign iss_g     = g;

    // tag pipeline: tag stage i is the slot issued i cycles ago
    logic          tv [0:TD];
    logic [GW-1:0] tg [0:TD];
    logic [SB-1:0] ts [0:TD];
    logic [PB-1:0] tx [0:TD];
    logic          tl [0:TD];
    always_comb begin
        tv[0] = go; tg[0] = g; ts[0] = s; tx[0] = px; tl[0] = go && last_slot;
    end
    always_ff @(posedge clk) begin
        for (int i = 1; i <= TD; i++) begin
            tv[i] <= rst_n && tv[i-1]; tg[i] <= tg[i-1]; ts[i] <= ts[i-1]; tx[i] <= tx[i-1]; tl[i] <= tl[i-1];
        end
    end

    // RAM reads (pixel RAM, parameter RAMs, residual store): array read, block RAM output register, then the lane input register (absorbed by the lane DSPs):
    // the word of an address is at the lanes ED = 3 cycles later; the threshold RAM exists for KIND 2 only
    (* ram_style = "block" *) logic [NL*58-1:0] lp_mem [0:(1 << LAW)-1];
    logic [NL*58-1:0] pq, pq_a, pq_b;
    logic [NL*21-1:0] tq;
    always_ff @(posedge clk) begin
        if (lp_we) lp_mem[lp_addr] <= lp_data;
        pq_a <= lp_mem[{g, s}];
        pq_b <= pq_a;
        pq   <= pq_b;
    end
    if (KIND == 2) begin : g_t
        (* ram_style = "block" *) logic [NL*21-1:0] tp_mem [0:(1 << LAW)-1];
        logic [NL*21-1:0] tq_a, tq_b;
        always_ff @(posedge clk) begin
            if (tp_we) tp_mem[tp_addr] <= tp_data;
            tq_a <= tp_mem[{tg[LATE], ts[LATE]}];
            tq_b <= tq_a;
            tq   <= tq_b;
        end
    end else begin : g_nt
        assign tq = '0;
    end
    assign res_addr = {tx[LATE], tg[LATE]};
    assign res_done = tv[LATE] && tl[LATE];

    // lanes
    logic [8*ACC_W-1:0] raw_r;
    logic [8*RW-1:0]    res_r;
    always_ff @(posedge clk) begin raw_r <= raw_q; res_r <= res_q; end
    logic signed [ACC_W-1:0] acc_l [NL];
    logic                    lv    [NL];
    logic signed [RW-1:0]    r_l   [NL];
    always_comb begin
        for (int l = 0; l < NL; l++) begin
            acc_l[l] = '0; lv[l] = 1'b0; r_l[l] = '0;
            for (int k = 0; k < NS; k++) begin
                if (int'(ts[ED]) == k && k * NL + l < 8) begin
                    acc_l[l] = raw_r[(k * NL + l) * ACC_W +: ACC_W];
                    lv[l]    = tv[ED];
                end
                if (KIND == 2 && int'(ts[LATE + ED]) == k && k * NL + l < 8) r_l[l] = res_r[(k * NL + l) * RW +: RW];
            end
        end
    end
    for (genvar l = 0; l < NL; l++) begin : g_lane
        wire [57:0] pf = pq[58*l +: 58];
        rqw_lane #(.AW(ACC_W), .RW(RW)) u_lane (
            .clk, .rst_n, .vld(lv[l]), .acc(acc_l[l]), .sgn(pf[57]), .bias(pf[56:37]), .m(pf[36:6]), .k(pf[5:0]),
            .omode(2'(KIND)), .r(r_l[l]), .t(tq[21*l +: 21]), .vld_o(o_lv[l]), .y_o(o_y[l]), .b_o(o_b[l]));
    end
    assign o_v = tv[TD];
    assign o_g = tg[TD];
    assign o_s = ts[TD];
endmodule

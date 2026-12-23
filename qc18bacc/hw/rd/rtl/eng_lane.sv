// eng_lane: requant stage of the int8 layer engine: NL wide lanes (rqw_lane, in eng_lq) read the pixel RAM of eng_col group by group and requantise the raw sums.
// Slot schedule: the lane stage handles one pixel at a time (bank lb cycles through the NBK banks in pixel order), group g = 0 .. NG - 1, NS = ceil(8 / NL) slots per group, one slot per
// cycle; slot s of lane l is channel 8 g + s NL + l of the group (absent when the index is >= 8).  Per slot (eng_lq: ED = 3 cycles from the slot to the lanes: RAM read, RAM output register,
// lane input register) it reads
//   raw word   : pixel RAM {lb, g}  (8 lanes x ACC_W b)            -> acc of the lanes (NS:1 mux by slot)
//   parameters : LP RAM {g, s} (NL x {sgn, bias, m0, k})            -> early fields of the lanes
//   T          : TP RAM {g, s}, residual: eng_res {pixel, g}        -> late fields, read RQW_LATE - 1 cycles after the early ones (address from the tag pipe)
// The slots of a group are issued only when the output stage has room for the group (can_issue, checked at slot 0): a stalled output never loses data.
// A pixel is started when its raw sums are complete (full[lb]) and, with a residual input, the residual of the pixel is in (res_ok).
// Results appear RQW_LAT cycles after the lane's early fields, tagged (g, s) of their slot.
module eng_lane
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

    eng_lq #(.LANE(0), .OMODE(KIND), .NL(NL), .GW(GW), .PB(PB), .ACC_W(ACC_W), .RW(RW)) u_lq (
        .clk, .rst_n, .go, .g, .s, .x(px), .last(last_slot), .raw_q, .lp_we, .lp_addr, .lp_data, .tp_we, .tp_addr, .tp_data,
        .res_addr, .res_q, .res_done, .o_v, .o_g, .o_s, .o_x(), .o_lv, .o_y, .o_b);
endmodule

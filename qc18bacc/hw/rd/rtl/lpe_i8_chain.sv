// lpe_i8_chain: NPE int8 leaf PEs of one layer engine with the partial-sum merge chain (see lpe_i8): carry_in of PE p = part_sum of PE
// p + 1, carry_vld / carry_ack / part_ack the matching handshake (the last PE has no carry).  PE p owns the units
// [p ROWS, (p + 1) ROWS) of the layer, group-major, chunk-minor.
// Start handshake (valid / ready, `ready` is a register): the engine holds `start` until `start && ready`; one cycle later every PE gets its
// own registered start pulse (go_q of g_pe, local fanout only), so all PEs begin a pixel in the same cycle.  `ready` is raised from the idle
// flags of the PEs through a registered tree (groups of up to GRP PEs: two LUT levels, then one AND), no chain-wide combinational path:
// the cost is a start bubble per pixel (last item issued -> ready: busy falls, tree, ready register; ready -> row 0 presented: go_q, seq),
// 4 cycles per pixel in which every PE is idle (bench CYC line "all-idle cycles per pixel" 3.97; i8rate.PIX_BUBBLE, charged by rdpipe).
// Mask writes (mk_*) reach the PEs through a two-stage tree; none may be issued in the cycle of an accepted start or the cycle before.
// room / resv (per PE): group-slot handshake with the owner of the PE's output buffer (eng_col), see lpe_i8_seq; a bench without a buffer ties room high.
// `armed` drops at an accepted start and is set again only after the tree has seen a busy PE, so the registered tree (it still shows
// the old idle flags for a few cycles) cannot give a second start.
module lpe_i8_chain #(
    parameter int NPE   = 5,
    parameter int KB    = 36,
    parameter int ACC_W = 19,
    parameter int DEPTH = 64,
    parameter int PAW   = 6,
    parameter int AHEAD = 4,
    parameter int AW    = $clog2(DEPTH),
    parameter int CHW   = 5,
    parameter int NW    = 7,
    parameter int GRP   = 32
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic                ld_we    [NPE],
    input  logic [AW-1:0]       ld_addr  [NPE],
    input  logic [KB*10-1:0]    ld_code  [NPE],
    input  logic                nl_we    [NPE],
    input  logic [AW-1:0]       nl_addr  [NPE],
    input  logic [NW-1:0]       nl_nneg  [NPE],
    input  logic [AW-1:0]       cfg_rows [NPE],
    input  logic [CHW-1:0]      cfg_nch,
    input  logic [CHW-1:0]      cfg_c0   [NPE],
    input  logic [AW-1:0]       cfg_mrow [NPE],
    input  logic                mk_we,
    input  logic [CHW-1:0]      mk_addr,
    input  logic [7:0]          mk_data,
    input  logic                start,
    input  logic                room     [NPE],
    output logic                resv     [NPE],
    output logic                ready,
    output logic [CHW-1:0]      a_sel    [NPE],
    output logic [2:0]          a_plane  [NPE],
    input  logic [KB*8-1:0]     a_in     [NPE],
    output logic                o_vld    [NPE],
    output logic [PAW-1:0]      o_seg    [NPE],
    output logic [8*ACC_W-1:0]  o_sum    [NPE]
);
    localparam int NG = (NPE + GRP - 1) / GRP;

    logic [8*ACC_W-1:0] part     [NPE + 1];
    logic               part_vld [NPE + 1];
    logic               ack      [NPE];
    logic               rdy      [NPE];
    assign part[NPE]     = '0;
    assign part_vld[NPE] = 1'b0;

    // ---- mask write port: a two-stage registered tree with one leaf per PE (eng_bcast, DONT_TOUCH: the port spans the PE array): a write issued
    // in cycle t reaches the PEs in t + 2, a start accepted in t reaches them in t + 1 (go_q), so a write issued in the cycle of an accepted start
    // or the cycle before would land in or after the go cycle (asserted: it is not allowed)
    // The word carries one more bit, computed here once for all PEs: the mask has at most one plane (the sequencer's last-item flag of a new mask).
    localparam int MKW = 1 + CHW + 9;
    logic [MKW-1:0] mk_q [NPE];
    wire            mk_one = (mk_data & (mk_data - 8'd1)) == 8'd0;
    eng_bcast #(.W(MKW), .NC(NPE), .ST(2)) u_bc_mk (.clk, .d({rst_n && mk_we, mk_addr, mk_one, mk_data}), .q(mk_q));

    // ---- ready tree: group idle flags (registered), all-idle, armed
    logic [NG-1:0] idle_g;
    logic          all_idle, armed, acc_start;
    always_ff @(posedge clk)
        for (int g = 0; g < NG; g++) begin
            logic a;
            a = 1'b1;
            for (int p = g * GRP; p < NPE && p < (g + 1) * GRP; p++) a &= rdy[p];
            idle_g[g] <= a;
        end
    assign all_idle  = &idle_g;
    assign acc_start = start && ready;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            ready <= 1'b0; armed <= 1'b1;
        end else begin
            ready <= all_idle && armed && !acc_start;
            armed <= acc_start ? 1'b0 : (armed || !all_idle);
        end
    end

`ifndef SYNTHESIS
    logic mk_we_d;
    always @(posedge clk) begin
        mk_we_d <= rst_n && mk_we;
        if (rst_n && (mk_we || mk_we_d) && acc_start) $error("lpe_i8_chain: mask write in the cycle of an accepted start or the cycle before");
    end
`endif

    for (genvar p = 0; p < NPE; p++) begin : g_pe
        // the PE's own start pulse register, DONT_TOUCH so implementation keeps one copy per PE; its mask write port (leaf p of the tree)
        (* dont_touch = "true" *) logic go_q;
        always_ff @(posedge clk) go_q <= rst_n && acc_start;
        wire            mk_we_q = mk_q[p][MKW-1];
        wire [CHW-1:0]  mk_addr_q = mk_q[p][9 +: CHW];
        wire [8:0]      mk_data_q = mk_q[p][8:0];
        lpe_i8 #(.KB(KB), .ACC_W(ACC_W), .DEPTH(DEPTH), .PAW(PAW), .AHEAD(AHEAD), .MERGE(p != NPE - 1)) u_pe (
            .clk, .rst_n,
            .ld_we(ld_we[p]), .ld_addr(ld_addr[p]), .ld_code(ld_code[p]),
            .nl_we(nl_we[p]), .nl_addr(nl_addr[p]), .nl_nneg(nl_nneg[p]),
            .cfg_rows(cfg_rows[p]), .cfg_nch, .cfg_c0(cfg_c0[p]), .cfg_mrow(cfg_mrow[p]),
            .mk_we(mk_we_q), .mk_addr(mk_addr_q), .mk_data(mk_data_q),
            .start(go_q), .ready(rdy[p]),
            .a_sel(a_sel[p]), .a_plane(a_plane[p]), .a_in(a_in[p]),
            .carry_in(part[p + 1]), .carry_vld(part_vld[p + 1]), .carry_ack(ack[p]), .room(room[p]), .resv(resv[p]),
            .o_vld(o_vld[p]), .o_seg(o_seg[p]), .o_sum(o_sum[p]),
            .part_ack(p == 0 ? 1'b0 : ack[p - 1]), .part_vld(part_vld[p]), .part_sum(part[p]));
    end
endmodule

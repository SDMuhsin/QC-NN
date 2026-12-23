// lpe_i8_chain: NPE int8 leaf PEs of one layer engine with the partial-sum merge chain (see lpe_i8): carry_in of PE p = part_sum of PE
// p + 1, carry_vld / carry_ack / part_ack the matching handshake (the last PE has no carry).  PE p owns the units
// [p ROWS, (p + 1) ROWS) of the layer, group-major, chunk-minor.  `start` is shared and gated by every PE's ready, so the PEs of the
// chain always start a pixel in the same cycle; `ready` = all PEs ready (the engine may hold start high).
module lpe_i8_chain #(
    parameter int NPE   = 5,
    parameter int KB    = 36,
    parameter int ACC_W = 19,
    parameter int DEPTH = 64,
    parameter int PAW   = 6,
    parameter int AHEAD = 4,
    parameter int AW    = $clog2(DEPTH),
    parameter int CHW   = 5,
    parameter int NW    = 7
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
    output logic                ready,
    output logic [CHW-1:0]      a_sel    [NPE],
    output logic [2:0]          a_plane  [NPE],
    input  logic [KB*8-1:0]     a_in     [NPE],
    output logic                o_vld    [NPE],
    output logic [PAW-1:0]      o_seg    [NPE],
    output logic [8*ACC_W-1:0]  o_sum    [NPE]
);
    logic [8*ACC_W-1:0] part     [NPE + 1];
    logic               part_vld [NPE + 1];
    logic               ack      [NPE];
    logic               rdy      [NPE];
    assign part[NPE]     = '0;
    assign part_vld[NPE] = 1'b0;
    always_comb begin
        ready = 1'b1;
        for (int p = 0; p < NPE; p++) ready &= rdy[p];
    end
    for (genvar p = 0; p < NPE; p++) begin : g_pe
        lpe_i8 #(.KB(KB), .ACC_W(ACC_W), .DEPTH(DEPTH), .PAW(PAW), .AHEAD(AHEAD), .MERGE(p != NPE - 1)) u_pe (
            .clk, .rst_n,
            .ld_we(ld_we[p]), .ld_addr(ld_addr[p]), .ld_code(ld_code[p]),
            .nl_we(nl_we[p]), .nl_addr(nl_addr[p]), .nl_nneg(nl_nneg[p]),
            .cfg_rows(cfg_rows[p]), .cfg_nch, .cfg_c0(cfg_c0[p]), .cfg_mrow(cfg_mrow[p]),
            .mk_we, .mk_addr, .mk_data,
            .start(start && ready), .ready(rdy[p]),
            .a_sel(a_sel[p]), .a_plane(a_plane[p]), .a_in(a_in[p]),
            .carry_in(part[p + 1]), .carry_vld(part_vld[p + 1]), .carry_ack(ack[p]),
            .o_vld(o_vld[p]), .o_seg(o_seg[p]), .o_sum(o_sum[p]),
            .part_ack(p == 0 ? 1'b0 : ack[p - 1]), .part_vld(part_vld[p]), .part_sum(part[p]));
    end
endmodule

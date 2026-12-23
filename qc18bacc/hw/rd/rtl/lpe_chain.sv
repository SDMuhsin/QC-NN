// lpe_chain: NPE leaf PEs of one layer engine with the partial-sum merge chain: carry_in of PE p = part_sum of PE p + 1 (the
// last PE has no carry).  PE p owns the units [p ROWS, (p + 1) ROWS) of the layer in the units order group-major, chunk-minor
// (see lpe.sv).  The window former of the engine is outside: per PE it takes a_sel[p] and returns the chunk on a_in[p]
// AHEAD + 1 cycles later.  `start` is shared by all PEs; every PE gets its own registered copy (no chain-wide fanout, no combinational path from the
// engine to the PE counters), one cycle later than the engine's start, in the same cycle for all PEs.
module lpe_chain #(
    parameter int NPE   = 5,
    parameter int KB    = 36,
    parameter int ACC_W = 11,
    parameter int DEPTH = 512,
    parameter int PDEPTH = 64,
    parameter int AHEAD = 4,
    parameter int AW    = $clog2(DEPTH),
    parameter int PAW   = $clog2(PDEPTH),
    parameter int RW    = AW + 1,
    parameter int CHW   = 5,
    parameter int PRW   = 9*ACC_W + 8
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic                ld_we    [NPE],
    input  logic [AW-1:0]       ld_addr  [NPE],
    input  logic [KB*10-1:0]    ld_code  [NPE],
    input  logic                pl_we    [NPE],
    input  logic [PAW-1:0]      pl_addr  [NPE],
    input  logic [PRW-1:0]      pl_data  [NPE],
    input  logic [RW-1:0]       cfg_rows [NPE],
    input  logic [CHW-1:0]      cfg_nch,
    input  logic [CHW-1:0]      cfg_c0   [NPE],
    input  logic                start,
    output logic [CHW-1:0]      a_sel    [NPE],
    input  logic [KB*8-1:0]     a_in     [NPE],
    output logic                o_vld    [NPE],
    output logic [PAW-1:0]      o_seg    [NPE],
    output logic [7:0]          o_bit    [NPE],
    output logic [8*ACC_W-1:0]  o_sum    [NPE]
);
    logic [8*ACC_W-1:0] part [NPE + 1];
    logic               part_vld [NPE];
    logic               start_q  [NPE];
    assign part[NPE] = '0;
    always_ff @(posedge clk) for (int p = 0; p < NPE; p++) start_q[p] <= rst_n && start;
    for (genvar p = 0; p < NPE; p++) begin : g_pe
        lpe #(.KB(KB), .ACC_W(ACC_W), .DEPTH(DEPTH), .PDEPTH(PDEPTH), .AHEAD(AHEAD), .MERGE(p != NPE - 1)) u_pe (
            .clk, .rst_n,
            .ld_we(ld_we[p]), .ld_addr(ld_addr[p]), .ld_code(ld_code[p]),
            .pl_we(pl_we[p]), .pl_addr(pl_addr[p]), .pl_data(pl_data[p]),
            .cfg_rows(cfg_rows[p]), .cfg_nch, .cfg_c0(cfg_c0[p]), .start(start_q[p]),
            .a_sel(a_sel[p]), .a_in(a_in[p]), .carry_in(part[p + 1]),
            .o_vld(o_vld[p]), .o_seg(o_seg[p]), .o_bit(o_bit[p]), .o_sum(o_sum[p]),
            .part_vld(part_vld[p]), .part_sum(part[p]));
    end
endmodule

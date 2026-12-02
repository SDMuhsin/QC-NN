// FPGA implementation of qb_top's / qb_head's / qb_seq's memories qbt_rfsp / qbt_rf2p (define QB_TECH compiles the
// behavioural ones of hw/rtl/qb_top.sv out; same module names, parameters and ports as asic/tech/qb_mem_tech.sv).
//   qbt_rfsp (1RW): block RAM in no-change mode (enable = ren | we; a write cycle holds q, as the behavioural model);
//                   the FC store 128 x 3232 (qb_head QB_HEAD_FW = 128) is UltraRAM.
//   qbt_rf2p (1R + 1W, per-bit write mask wm): one distributed (LUT) RAM per bit, written when we & wm[i]; read data
//                   registered on ren.  Block RAM has byte enables only and the S / B masks are bit-granular (17-bit
//                   fields).  Same-address read + write in one cycle returns the old word (the macro / behavioural
//                   model: X; flagged by conf either way).
module qbt_rfsp #(parameter int W = 128, parameter int N = 128) (
    input  logic                 clk, ren, we,
    input  logic [$clog2(N)-1:0] a,
    input  logic [W-1:0]         wd,
    output logic [W-1:0]         q
);
    if (W == 128 && N == 3232) begin : g_u
        (* ram_style = "ultra" *) logic [W-1:0] mem [N];
        always_ff @(posedge clk) if (ren || we) begin
            if (we) mem[a] <= wd;
            else q <= mem[a];
        end
    end else begin : g_b
        (* ram_style = "block" *) logic [W-1:0] mem [N];
        always_ff @(posedge clk) if (ren || we) begin
            if (we) mem[a] <= wd;
            else q <= mem[a];
        end
    end
endmodule

module qbt_rf2p #(parameter int W = 128, parameter int N = 256) (
    input  logic                 clk, ren, we,
    input  logic [$clog2(N)-1:0] ra, wa,
    input  logic [W-1:0]         wd, wm,
    output logic [W-1:0]         q,
    output logic                 conf
);
    assign conf = ren && we && ra == wa;
    for (genvar i = 0; i < W; i++) begin : g_bit
        (* ram_style = "distributed" *) logic mem [N];
        always_ff @(posedge clk) if (we && wm[i]) mem[wa] <= wd[i];
        always_ff @(posedge clk) if (ren) q[i] <= mem[ra];
    end
endmodule

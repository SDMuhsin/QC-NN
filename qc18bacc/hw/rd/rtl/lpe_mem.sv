// lpe_cmem: code memory of one leaf PE: DEPTH rows x KB 10-b PE codes, simple dual port, block RAM with both output
// registers (array read register c_r + BRAM output register code_q).  The read address comes AST cycles early (addr_e) and passes AST registers per
// slice of SLW bits (one block RAM wide, DONT_TOUCH copies: the first ones between the PE and the RAM, the last next to the RAM): the code of
// `addr_e` is on code_q AST + 2 cycles later.
// Write port = program load (static during a run): we and waddr are registered once per slice (next to its RAM, so the program-loader strobe and
// address reach a few registers per PE instead of every RAM pin); wdata is presented one cycle after we / waddr (the cycle the row is written).
module lpe_cmem #(
    parameter int KB    = 36,
    parameter int DEPTH = 512,
    parameter int AST   = 2,           // read address registers per slice (>= 1)
    parameter int AW    = $clog2(DEPTH)
) (
    input  logic                clk,
    input  logic                we,
    input  logic [AW-1:0]       waddr,
    input  logic [KB*10-1:0]    wdata,
    input  logic [AW-1:0]       addr_e,
    output logic [KB*10-1:0]    code_q
);
    localparam int CWD = KB * 10;
    localparam int SLW = 72;
    localparam int NSL = (CWD + SLW - 1) / SLW;
    for (genvar s = 0; s < NSL; s++) begin : g_sl
        localparam int LO = s * SLW;
        localparam int CW = (CWD - LO < SLW) ? CWD - LO : SLW;
        (* ram_style = "block" *) logic [CW-1:0] mem [0:DEPTH-1];
        (* dont_touch = "true", shreg_extract = "no" *) logic [AST-1:0][AW-1:0] ar;   // flip-flops: each stage is a routing hop, never an SRL
        (* dont_touch = "true" *) logic [AW-1:0] wa;
        (* dont_touch = "true" *) logic          wq;
        logic [CW-1:0] c_r;
        always_ff @(posedge clk) begin
            wq <= we; wa <= waddr;
            if (wq) mem[wa] <= wdata[LO +: CW];
            ar[0] <= addr_e;
            for (int k = 1; k < AST; k++) ar[k] <= ar[k-1];
            c_r <= mem[ar[AST-1]];
            code_q[LO +: CW] <= c_r;
        end
    end
endmodule

// lpe_pmem: per-segment parameter table of one leaf PE (LUTRAM, registered read: pr_q = word of `addr` one cycle later).
// Word = {ofs, inv[7:0], thr[7:0]}: thr[i] (ACC_W b signed, lane i at [ACC_W*i +: ACC_W]), inv[i], ofs (ACC_W b signed = -N_neg
// of the group; used by segments that start at chunk 0).  Compare: bit_i = (sum_i >= thr_i) ^ inv_i.
module lpe_pmem #(
    parameter int PRW   = 116,
    parameter int DEPTH = 64,
    parameter int AW    = $clog2(DEPTH)
) (
    input  logic              clk,
    input  logic              we,
    input  logic [AW-1:0]     waddr,
    input  logic [PRW-1:0]    wdata,
    input  logic [AW-1:0]     addr,
    output logic [PRW-1:0]    pr_q
);
    (* ram_style = "distributed" *) logic [PRW-1:0] mem [0:DEPTH-1];
    always_ff @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        pr_q <= mem[addr];
    end
endmodule

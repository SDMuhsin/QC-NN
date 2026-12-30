// eng_tl: threshold lane stage of ONE leaf PE of the binary layer engine eng_bin, for a pass whose output is the compare bit only (b*.c1: no residual, no integer output).
// The golden output of such a channel is b = (sgn acc >= T), a compare of the raw sum with a per-channel integer (compile/binthr.py proves the form exact for every raw sum of
// the ACC_W-bit domain): with the gain sign folded into the row, b = (acc >= thr) ^ inv, thr signed ACC_W + 1 b, inv 1 b.  No multiplier, no DSP: a finished group (8 channels,
// raw sums o_sum) meets its row {inv, thr} x 8 of the PE's threshold RAM (distributed RAM, one word per group of the PE, written by eng_pg: LANET, address kk) and 8 comparators
// make the byte of compare bits in one pass, so the group rate of the PE is never limited and nothing queues (no input FIFO, no slot sequencer, no credit: ok_start = 1).
// Timing: the group is on o_sum / o_vld at cycle 0 (kk, pixel tag = the PE's counters); cycle 1: sum, tag and threshold row registered; cycle 2: the byte, with its global group
// index cfg_g0 + kk and the pixel tag, on by_* for eng_bits.
module eng_tl #(
    parameter int ACC_W = 11,
    parameter int GWK   = 4,                // bits of kk (cfg_nout <= 2^GWK)
    parameter int GWG   = 6,                // bits of the global group index
    parameter int PXT   = 3,                // bits of the pixel tag
    parameter int TW    = ACC_W + 1,        // threshold width (signed)
    parameter int RWD   = TW + 1            // row bits per channel: {inv, thr}
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic [GWG-1:0]      cfg_g0,
    input  logic [5:0]          cfg_nout,
    output logic                ok_start,
    input  logic                o_vld,
    input  logic [8*ACC_W-1:0]  o_sum,
    input  logic                tp_we,
    input  logic [GWK-1:0]      tp_addr,
    input  logic [8*RWD-1:0]    tp_data,
    output logic                by_v,
    output logic [GWG-1:0]      by_g,
    output logic [PXT-1:0]      by_x,
    output logic [7:0]          by_d
);
    wire [GWK-1:0] nm1 = GWK'(cfg_nout - 6'd1);
    logic [GWK-1:0] kk;
    logic [PXT-1:0] pxo;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            kk <= '0; pxo <= '0;
        end else if (o_vld) begin
            if (kk == nm1) begin kk <= '0; pxo <= pxo + 1'b1; end
            else kk <= kk + 1'b1;
        end
    end
    assign ok_start = 1'b1;

    // threshold rows: LUTRAM in chunks of RCH bits (two LUTRAM slices at depth 32), each read with its own DONT_TOUCH copy of the group counter kk
    // (kr), so no counter bit drives the address of the whole row
    localparam int RCH = 28;
    localparam int NRC = (8 * RWD + RCH - 1) / RCH;
    logic [8*RWD-1:0]   row_r;
    for (genvar c = 0; c < NRC; c++) begin : g_tp
        localparam int LO = c * RCH;
        localparam int CK = (8 * RWD - LO < RCH) ? 8 * RWD - LO : RCH;
        (* ram_style = "distributed" *) logic [CK-1:0] tp_mem [0:(1 << GWK)-1];
        (* dont_touch = "true" *) logic [GWK-1:0] kr;
        always_ff @(posedge clk) begin
            if (!rst_n) kr <= '0;
            else if (o_vld) kr <= (kr == nm1) ? '0 : kr + 1'b1;
            if (tp_we) tp_mem[tp_addr] <= tp_data[LO +: CK];
            row_r[LO +: CK] <= tp_mem[kr];
        end
    end
    logic [8*ACC_W-1:0] sum_r;
    logic [GWK-1:0]     k_r;
    logic [PXT-1:0]     x_r;
    logic               v_r;
    always_ff @(posedge clk) begin
        sum_r <= o_sum;
        k_r   <= kk;
        x_r   <= pxo;
        v_r   <= rst_n && o_vld;
    end
    logic [7:0] cmp;
    always_comb begin
        for (int j = 0; j < 8; j++) begin
`ifdef TL_MUT_INV
            cmp[j] = $signed(sum_r[ACC_W*j +: ACC_W]) >= $signed(row_r[RWD*j +: TW]);                          // seeded fault: gain direction ignored
`else
            cmp[j] = ($signed(sum_r[ACC_W*j +: ACC_W]) >= $signed(row_r[RWD*j +: TW])) ^ row_r[RWD*j + TW];
`endif
        end
    end
    always_ff @(posedge clk) begin
        by_v <= rst_n && v_r;
        by_g <= cfg_g0 + GWG'(k_r);
        by_x <= x_r;
        by_d <= cmp;
    end
endmodule

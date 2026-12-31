// eng_fifo: show-ahead FIFO of D + 1 entries (D a power of two): a head register `dout` (valid while !empty) plus D entries of LUTRAM behind it.
// The head is loaded from the RAM (the word after the popped one) or, when the RAM is empty, straight from `din`, so a word pushed in cycle t is the
// head in cycle t + 1 (as with an asynchronous LUTRAM read of the head) and `dout` / `empty` come from registers: the reader sees no RAM read path.
// The head valid flag hv is stored active high (power-up value 0 = empty, as wp == rp of the pointers).
// A RAM wider than RCH bits (about 32 LUTRAM cells per chunk: 28 b up to depth 64, 14 b deeper) is stored as chunks, each written and read with
// its own DONT_TOUCH copies (wa, ra) of the pointers, loaded as the pointers (same reset, enable and incremented value: flip-flops only), so no pointer
// register drives every RAM cell; wp / rp keep the compares.
module eng_fifo #(
    parameter int W = 32,
    parameter int D = 4,
    parameter int AW = $clog2(D)
) (
    input  logic         clk,
    input  logic         rst_n,
    input  logic         push,
    input  logic [W-1:0] din,
    input  logic         pop,
    output logic [W-1:0] dout,
    output logic         empty
);
    localparam int RCH = (D > 64) ? 14 : 28;
    localparam int NCH = (W + RCH - 1) / RCH;
    logic [AW:0] wp, rp;
    wire         m_ne = (wp != rp);                              // the RAM holds a word
    logic        hv;
    assign empty = !hv;
    wire         load = !hv || pop;                              // the head takes the next word
    wire         byp  = load && !m_ne;                           // ... from din (RAM empty)
    wire         wr   = push && !byp;                            // RAM write
    wire         rd   = load && m_ne;                            // RAM read into the head
    wire  [AW:0] wp_i = wp + 1'b1;
    wire  [AW:0] rp_i = rp + 1'b1;
    always_ff @(posedge clk) begin
        if (!rst_n) begin wp <= '0; rp <= '0; hv <= 1'b0; end
        else begin
            if (wr) wp <= wp_i;
            if (rd) rp <= rp_i;
            if (load) hv <= m_ne || push;
        end
    end
    if (NCH == 1) begin : g_one
        (* ram_style = "distributed" *) logic [W-1:0] mem [0:D-1];
        always_ff @(posedge clk) begin
            if (wr) mem[wp[AW-1:0]] <= din;
            if (load) dout <= m_ne ? mem[rp[AW-1:0]] : din;
        end
    end else begin : g_ch
        for (genvar k = 0; k < NCH; k++) begin : g_k
            localparam int LO = k * RCH;
            localparam int CK = (W - LO < RCH) ? W - LO : RCH;
            (* ram_style = "distributed" *) logic [CK-1:0] mem [0:D-1];
            (* dont_touch = "true" *) logic [AW-1:0] wa, ra;
            logic [CK-1:0] hq;                                   // this chunk of the head register
            always_ff @(posedge clk) begin
                if (!rst_n) begin wa <= '0; ra <= '0; end
                else begin
                    if (wr) wa <= wp_i[AW-1:0];
                    if (rd) ra <= rp_i[AW-1:0];
                end
                if (wr) mem[wa] <= din[LO +: CK];
                if (load) hq <= m_ne ? mem[ra] : din[LO +: CK];
            end
            assign dout[LO +: CK] = hq;
        end
    end
endmodule

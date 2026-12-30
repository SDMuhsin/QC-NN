// eng_fifo: show-ahead FIFO of D + 1 entries (D a power of two): a head register `dout` (valid while !empty) plus D entries of LUTRAM behind it.
// The head is loaded from the RAM (the word after the popped one) or, when the RAM is empty, straight from `din`, so a word pushed in cycle t is the
// head in cycle t + 1 (as with an asynchronous LUTRAM read of the head) and `dout` / `empty` come from registers: the reader sees no RAM read path.
// The head valid flag hv is stored active high (power-up value 0 = empty, as wp == rp of the pointers).
// The RAM is stored as chunks of RCH bits (about 32 LUTRAM cells: 28 b up to depth 64, 14 b deeper), each written and read with its own DONT_TOUCH
// copies (wa, ra) of the pointers, so a pointer register drives one chunk instead of every RAM cell; wp / rp keep the full-flag compare.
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
    always_ff @(posedge clk) begin
        if (!rst_n) begin wp <= '0; rp <= '0; hv <= 1'b0; end
        else begin
            if (wr) wp <= wp + 1'b1;
            if (rd) rp <= rp + 1'b1;
            if (load) hv <= m_ne || push;
        end
    end
    for (genvar k = 0; k < NCH; k++) begin : g_k
        localparam int LO = k * RCH;
        localparam int CK = (W - LO < RCH) ? W - LO : RCH;
        (* ram_style = "distributed" *) logic [CK-1:0] mem [0:D-1];
        (* dont_touch = "true" *) logic [AW-1:0] wa, ra;
        always_ff @(posedge clk) begin
            if (wr) mem[wa] <= din[LO +: CK];
            if (load) dout[LO +: CK] <= m_ne ? mem[ra] : din[LO +: CK];
            if (!rst_n) begin wa <= '0; ra <= '0; end
            else begin
                if (wr) wa <= wa + 1'b1;
                if (rd) ra <= ra + 1'b1;
            end
        end
    end
endmodule

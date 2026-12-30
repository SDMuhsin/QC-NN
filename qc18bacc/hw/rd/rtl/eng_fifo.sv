// eng_fifo: show-ahead FIFO of D + 1 entries (D a power of two): a head register `dout` (valid while !empty) plus D entries of LUTRAM behind it.
// The head is loaded from the RAM (the word after the popped one) or, when the RAM is empty, straight from `din`, so a word pushed in cycle t is the
// head in cycle t + 1 (as with an asynchronous LUTRAM read of the head) and `dout` / `empty` come from registers: the reader sees no RAM read path.
// The head valid flag hv is stored active high (power-up value 0 = empty, as wp == rp of the pointers).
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
    (* ram_style = "distributed" *) logic [W-1:0] mem [0:D-1];
    logic [AW:0] wp, rp;
    wire         m_ne = (wp != rp);                              // the RAM holds a word
    logic        hv;
    assign empty = !hv;
    wire         load = !hv || pop;                              // the head takes the next word
    wire         byp  = load && !m_ne;                           // ... from din (RAM empty)
    always_ff @(posedge clk) begin
        if (push && !byp) mem[wp[AW-1:0]] <= din;
        if (load) dout <= m_ne ? mem[rp[AW-1:0]] : din;
        if (!rst_n) begin wp <= '0; rp <= '0; hv <= 1'b0; end
        else begin
            if (push && !byp)  wp <= wp + 1'b1;
            if (load && m_ne)  rp <= rp + 1'b1;
            if (load) hv <= m_ne || push;
        end
    end
endmodule

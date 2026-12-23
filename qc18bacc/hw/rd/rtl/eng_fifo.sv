// eng_fifo: show-ahead FIFO of D entries (power of two), registered write, asynchronous read (LUTRAM); `dout` is the head while !empty.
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
    assign empty = (wp == rp);
    assign dout  = mem[rp[AW-1:0]];
    always_ff @(posedge clk) begin
        if (push) mem[wp[AW-1:0]] <= din;
        if (!rst_n) begin wp <= '0; rp <= '0; end
        else begin
            if (push) wp <= wp + 1'b1;
            if (pop)  rp <= rp + 1'b1;
        end
    end
endmodule

// tb_fmon: occupancy monitor of the chip bench, bound into every rd_fifo (tb_chip): records the most words the FIFO held and prints at the end
//   FIFO <hierarchical path> max <n> depth <D> now <words held at the end>
module tb_fmon #(
    parameter int N = 8,
    parameter int D = 1
) (
    input  logic         clk,
    input  logic [N-1:0] lvl
);
    integer mx = 0;
    always @(posedge clk) if (int'(lvl) > mx) mx <= int'(lvl);
    final $display("FIFO %m max %0d depth %0d now %0d", mx, D, int'(lvl));
endmodule

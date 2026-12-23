// win_sdp: simple dual port block RAM with both output registers (array read register c_r + BRAM output register q): the word of `addr`
// is on q two cycles later.  Used for the line-buffer copies (32 b) and the per-PE patch buffers (288 b) of the window former.
module win_sdp #(
    parameter int WIDTH = 32,
    parameter int DEPTH = 256,
    parameter int AW    = $clog2(DEPTH)
) (
    input  logic             clk,
    input  logic             we,
    input  logic [AW-1:0]    waddr,
    input  logic [WIDTH-1:0] wdata,
    input  logic [AW-1:0]    addr,
    output logic [WIDTH-1:0] q
);
    (* ram_style = "block" *) logic [WIDTH-1:0] mem [0:DEPTH-1];
    logic [WIDTH-1:0] c_r;
    always_ff @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        c_r <= mem[addr];
        q   <= c_r;
    end
endmodule

// win_pbuf: patch buffer of ONE leaf PE (lpe / lpe_i8): two banks (the output row being run / the row being prepared) x WO pixels x NC chunks x NP planes
// of 288-b patches, block RAM (one patch read per cycle).  Only the low PW bits of a patch are stored (1x1: the NB 32-b slices, the rest of the
// patch is zero by construction and read as zero), so no block RAM holds constant data.  Written by the former (write bus replicated per
// PE group), read with the PE's own a_sel / a_plane: address = {bank, ox, chunk, plane}, the bank and pixel come from the engine pointer
// of the PE group (updated for the cycle the first row of a pixel is presented).  Read pipeline: address register, array read, BRAM output
// register, AHEAD - 2 delay registers: a_in is valid AHEAD + 1 cycles after the cycle a_sel was presented (the lpe contract).
module win_pbuf
    import win_pkg::*;
#(
    parameter int WO    = 32,
    parameter int NC    = 2,
    parameter int NP    = 1,
    parameter int AHEAD = 4,
    parameter int PW    = 288,
    parameter int AW    = 1 + lg(WO) + lg(NC) + lg(NP)
) (
    input  logic                clk,
    input  logic                we,
    input  logic [AW-1:0]       waddr,
    input  logic [287:0]        wdata,
    input  logic                bank,
    input  logic [lg1(WO)-1:0]  ox,
    input  logic [4:0]          a_sel,
    input  logic [2:0]          a_plane,
    output logic [287:0]        a_in
);
    logic [AW-1:0]  addr_r;
    logic [PW-1:0]  q;
    (* shreg_extract = "no" *) logic [PW-1:0] dly [AHEAD-2];    // routing registers: flip-flops, not SRL LUTs
    always_ff @(posedge clk) begin
        addr_r <= AW'(pack4(int'(bank), int'(ox), int'(a_sel) & (NC - 1), int'(a_plane) & (NP - 1), lg(WO), lg(NC), lg(NP)));
        dly[0] <= q;
        for (int k = 1; k < AHEAD - 2; k++) dly[k] <= dly[k-1];
    end
    win_sdp #(.WIDTH(PW), .DEPTH(2 * WO * NC * NP)) u_ram (.clk, .we, .waddr, .wdata(wdata[PW-1:0]), .addr(addr_r), .q);
    assign a_in = 288'(dly[AHEAD-3]);
endmodule

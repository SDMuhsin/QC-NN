// qf_ram: generic simple-dual-port RAM, one write port (we, wa, wd) and one read port (ren, ra -> q), inferred as
// block RAM with its output register in use.
//   read:  ren = 1 at edge e: the array word ra is latched into the read register; q shows it from edge
//          e + RAM_LAT (qf_mem_pkg) on and holds it until the next enabled read reaches the output (the output
//          register is clock-enabled by the delayed ren, i.e. the block RAM REGCE pin).
//   write: we = 1 at edge e: word wa <= wd.
// An enabled read never meets a write of the same address in the same cycle (the callers' contract; the block
// RAM's collision result is undefined); simulation checks it.  Content after configuration is 0 (no INIT).
// Resources: ceil(W / 72) RAMB36 per 512 words for W > 36 (256 x 128: 2 RAMB36); RAM_LAT is 2 by construction.
module qf_ram
    import qf_mem_pkg::*;
#(
    parameter int W = 128,
    parameter int N = 256
) (
    input  logic                  clk,
    input  logic                  ren,
    input  logic [$clog2(N)-1:0]  ra,
    output logic [W-1:0]          q,
    input  logic                  we,
    input  logic [$clog2(N)-1:0]  wa,
    input  logic [W-1:0]          wd
);
    (* ram_style = "block" *) logic [W-1:0] mem [N];
    logic [W-1:0] rd;
    logic         ren_q;

    if (RAM_LAT != 2) begin : g_lat_chk
        $error("qf_ram is built with 2 read stages; qf_mem_pkg::RAM_LAT = %0d", RAM_LAT);
    end

    always_ff @(posedge clk) begin : wr
        if (we) mem[wa] <= wd;
    end

    always_ff @(posedge clk) begin : rd_port
        if (ren) rd <= mem[ra];
        ren_q <= ren;
        if (ren_q) q <= rd;
    end

`ifndef SYNTHESIS
    always_ff @(posedge clk) begin : chk_rdw
        if (ren && we && ra == wa) $error("qf_ram: enabled read of address %0d meets a write of it", ra);
    end
`endif
endmodule

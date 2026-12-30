// win_mk: plane masks of the int8 engines.  mask(pixel, chunk) bit b = the 288-b patch of plane b is not all zero (lpe_i8_seq skips such a
// plane).  The patch former writes the flag of every emitted patch into 8 one-bit LUTRAMs (one per plane, 2 banks x WO x NC entries,
// the bank of the output row); after a pixel is started the feeder copies the masks of the NEXT pixel (nx_*) into the idle mask bank of
// the PEs (mk_we / mk_addr / mk_data, one chunk per cycle) once its row is complete, and raises `done`.  The writes start 3 cycles after the
// accepted start and end two cycles before `done`: lpe_i8_chain carries them to the PEs through a two-stage tree and forbids a mask write in the
// cycle of an accepted start or the cycle before.
module win_mk
    import win_pkg::*;
#(
    parameter int WO = 4,
    parameter int NC = 8
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic                w_vld,
    input  logic                w_bank,
    input  logic [lg1(WO)-1:0]  w_ox,
    input  logic [lg1(NC)-1:0]  w_c,
    input  logic [2:0]          w_b,
    input  logic                w_nz,
    input  logic                start,
    input  logic                nx_bank,
    input  logic [lg1(WO)-1:0]  nx_ox,
    input  logic                row_ok,
    output logic                mk_we,
    output logic [4:0]          mk_addr,
    output logic [7:0]          mk_data,
    output logic                done
);
    localparam int D = 2 * WO * NC;
    localparam int MAW = 1 + lg(WO) + lg(NC);
    logic [lg1(NC)-1:0] c;
    wire  [MAW-1:0] wa = MAW'(pack4(int'(w_bank), int'(w_ox), int'(w_c), 0, lg(WO), lg(NC), 0));
    logic [7:0] rd;
    for (genvar b = 0; b < 8; b++) begin : g_pl
        (* ram_style = "distributed" *) logic mem [0:D-1];
        always_ff @(posedge clk) if (w_vld && w_b == 3'(b)) mem[wa] <= w_nz;
        assign rd[b] = mem[MAW'(pack4(int'(nx_bank), int'(nx_ox), int'(c), 0, lg(WO), lg(NC), 0))];
    end

    logic [2:0]         quiet;
    logic               busy, fin, fin2;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            busy <= 1'b0; fin <= 1'b0; fin2 <= 1'b0; done <= 1'b0; quiet <= 3'd0; mk_we <= 1'b0; c <= '0;
        end else begin
            mk_we <= busy;
            fin   <= busy && c == NC - 1;
            fin2  <= fin;
            if (fin2) done <= 1'b1;
            if (start) begin
                done <= 1'b0; busy <= 1'b0; fin <= 1'b0; fin2 <= 1'b0; quiet <= 3'd0;
            end else begin
                if (quiet != 3'd7) quiet <= quiet + 3'd1;
                if (!busy && !done && !fin && !fin2 && quiet >= 3'd3 && row_ok) begin busy <= 1'b1; c <= '0; end
                else if (busy) begin
                    c <= c + 1'b1;
                    if (c == NC - 1) busy <= 1'b0;
                end
            end
        end
        mk_addr <= 5'(c);
        mk_data <= rd;
    end
endmodule

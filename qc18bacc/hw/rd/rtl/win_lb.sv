// win_lb: input side of the window former: writes the word stream of the previous layer into a ring of 4 input-row slots and holds NCOPY
// identical copies of the ring (one read port each: the three rows of a 3x3 window are read in the same cycle, 1 copy for 1x1).
// Stream contract: slice = 32 channels of ONE bit plane; a word = IW slices (IW = 1 binary, 2 for the int8 maps of block 6: plane 2 j in
// bits [31:0], plane 2 j + 1 in [63:32]; plane 7 = two's-complement sign), words in the order  row, pixel x, chunk c (32 channels), plane
// pair j  (j innermost); in_vld only when in_rdy.  Two slices per cycle are needed because block 6 inputs are 8 planes x 256 channels x 64 pixels
// = 4,096 slices per image against 3,529 cycles per image at the rdpipe rate.
// Ring: one 32-b RAM per slice lane (plane parity), row slot = row mod 4 (H is a multiple of 4), address {slot, x, c, j} (win_pkg.pack4); the
// read side picks the lane of its plane (rsel, delayed with the 2-cycle read).
// Flow control: row Y (counted across images, 16 b, wrapping) may be written only while Y <= lim; the former sets lim = S x (output row) + 2,
// the highest row that does not overwrite a slot of the window it is reading (rows S O - 1 .. S O + 1).  `done` = completed rows (the last
// word is in the RAM when it is incremented plus one cycle).  in_rdy is a register computed from the row the NEXT word belongs to, so the
// first word of a row is never accepted on a stale permission.
module win_lb
    import win_pkg::*;
#(
    parameter int W     = 32,
    parameter int NB    = 2,
    parameter int INB   = 1,
    parameter int NCOPY = 3,
    parameter int IW    = (INB > 1) ? 2 : 1,
    parameter int NJ    = INB / IW,
    parameter int LAW   = 2 + lg(W) + lg(NB) + lg(NJ)
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic                in_vld,
    input  logic [32*IW-1:0]    in_data,
    output logic                in_rdy,
    input  logic [15:0]         lim,
    output logic [15:0]         done,
    input  logic [LAW-1:0]      ra   [NCOPY],
    input  logic [lg1(IW)-1:0]  rsel,
    output logic [31:0]         rq   [NCOPY]
);
    logic [lg1(W)-1:0]   wx;
    logic [lg1(NB)-1:0]  wc;
    logic [lg1(NJ)-1:0]  wj;
    logic [15:0]         rowg;
    wire  acc      = in_vld && in_rdy;
    wire  last_pos = (wj == NJ - 1) && (wc == NB - 1) && (wx == W - 1);
    wire  row_end  = acc && last_pos;
    wire [15:0] ahead0 = lim - rowg;                    // permission of the next word for both outcomes of this cycle, from registers only:
    wire [15:0] ahead1 = lim - rowg - 16'd1;            // the stream handshake (row_end) then selects with one LUT
    wire        rdy_n  = row_end ? !ahead1[15] : !ahead0[15];

    logic            we_r, last_r;
    logic [LAW-1:0]  wa_r;
    logic [32*IW-1:0] wd_r;
    always_ff @(posedge clk) begin
        wa_r <= LAW'(pack4(int'(rowg[1:0]), int'(wx), int'(wc), int'(wj), lg(W), lg(NB), lg(NJ)));      // address / data registers: no reset
        wd_r <= in_data;
        if (!rst_n) begin
            wx <= '0; wc <= '0; wj <= '0; rowg <= '0; done <= '0; we_r <= 1'b0; last_r <= 1'b0; in_rdy <= 1'b0;
        end else begin
            in_rdy <= rdy_n;
            we_r   <= acc;
            last_r <= row_end;
            if (acc) begin
                if (wj == NJ - 1) begin
                    wj <= '0;
                    if (wc == NB - 1) begin
                        wc <= '0;
                        if (wx == W - 1) begin wx <= '0; rowg <= rowg + 16'd1; end
                        else wx <= wx + 1'b1;
                    end else wc <= wc + 1'b1;
                end else wj <= wj + 1'b1;
            end
            if (we_r && last_r) done <= done + 16'd1;
        end
    end

    logic [31:0] lane_q [NCOPY][IW];
    for (genvar k = 0; k < NCOPY; k++) begin : g_copy
        for (genvar l = 0; l < IW; l++) begin : g_lane
            win_sdp #(.WIDTH(32), .DEPTH(4 * W * NB * NJ)) u_ring (
                .clk, .we(we_r), .waddr(wa_r), .wdata(wd_r[32*l +: 32]), .addr(ra[k]), .q(lane_q[k][l]));
        end
    end
    logic [lg1(IW)-1:0] rsel_d [2];
    always_ff @(posedge clk) begin
        rsel_d[0] <= rsel;
        rsel_d[1] <= rsel_d[0];
    end
    always_comb
        for (int k = 0; k < NCOPY; k++) rq[k] = lane_q[k][IW == 1 ? 0 : int'(rsel_d[1])];

`ifndef SYNTHESIS
    always @(posedge clk) if (rst_n && in_vld && !in_rdy) $error("win_lb: word offered while in_rdy is low");
`endif
endmodule

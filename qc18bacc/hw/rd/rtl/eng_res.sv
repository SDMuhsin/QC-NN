// eng_res: residual (skip) store of a layer engine with a residual input (b6.c2: the sc-branch sum r).  The residual arrives as a word stream
// (one word = the 8 channels of a group, RW b each, pixel raster order, groups ascending: the format of the group stream of a KIND 1 engine) and is
// kept for the whole image (ring of NPIX pixels, one RAM word per (pixel, group)): the lane stage reads (pixel, group) when the group's requant
// output is formed, some cycles after it issued the group.
//   rs_rdy : the pixel being written is not an unconsumed pixel of the ring (written - consumed < NPIX)
//   res_ok : the pixel the lane stage is about to start is completely written (written != issued)
//   rd_done: pulse of the lane stage when it has read the last group of a pixel (the pixel's slots are free)
// ng_m1 = index of the last group of a pixel (NG - 1 for a whole-pixel store; eng_bin: the PE's number of groups per pixel - 1, set by the program).
module eng_res #(
    parameter int NG   = 64,
    parameter int NPIX = 16,
    parameter int RW   = 19,
    parameter int GW   = $clog2(NG),
    parameter int PB   = $clog2(NPIX),
    parameter int DW   = 8 * RW
) (
    input  logic            clk,
    input  logic            rst_n,
    input  logic [GW-1:0]   ng_m1,
    input  logic            rs_vld,
    input  logic [DW-1:0]   rs_data,
    output logic            rs_rdy,
    input  logic            lane_start,         // the lane stage issues a pixel: counts pixels issued
    output logic            res_ok,
    input  logic            rd_done,
    input  logic [PB+GW-1:0] rd_addr,
    output logic [DW-1:0]   rd_q
);
    logic [15:0]   wpix, ipix;
    logic [GW-1:0] wg;

    // rs_rdy: a register loaded with its next value (exact), from compares of the fill on registers and one LUT of the handshake.  The fill
    // (written - consumed pixels, 0 .. NPIX) is its own small counter, so each compare is one LUT of registers
    localparam int FW = PB + 1;
    logic [FW-1:0] fill;
    wire        w_inc = rs_vld && rs_rdy && wg == ng_m1;
    wire        rdy_n = (w_inc && !rd_done) ? (fill < FW'(NPIX - 1)) : ((rd_done && !w_inc) ? (fill <= FW'(NPIX)) : (fill < FW'(NPIX)));
    assign res_ok = (wpix != ipix);
    // the store in slices of SLW bits (one block RAM wide: as many block RAMs as one wide array), each written with its own strobe rs_vld && wr,
    // wr a DONT_TOUCH copy of rs_rdy (same reset and next value), so no register drives the write enables of every block RAM
    localparam int SLW = 72;
    localparam int NSL = (DW + SLW - 1) / SLW;
    for (genvar s = 0; s < NSL; s++) begin : g_sl
        localparam int LO = s * SLW;
        localparam int CW = (DW - LO < SLW) ? DW - LO : SLW;
        (* ram_style = "block" *) logic [CW-1:0] mem [0:NG*NPIX-1];
        (* dont_touch = "true" *) logic wr;
        logic [CW-1:0] mq, q;
        always_ff @(posedge clk) begin
            wr <= rst_n ? rdy_n : 1'b1;
            if (rs_vld && wr) mem[{wpix[PB-1:0], wg}] <= rs_data[LO +: CW];
            mq <= mem[rd_addr];
            q  <= mq;                                    // block RAM output register: the word of rd_addr is on rd_q two cycles later
        end
        assign rd_q[LO +: CW] = q;
    end
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            wpix <= '0; fill <= '0; ipix <= '0; wg <= '0; rs_rdy <= 1'b1;
        end else begin
            rs_rdy <= rdy_n;
            fill   <= fill + FW'(w_inc) - FW'(rd_done);
            if (rs_vld && rs_rdy) begin
                if (wg == ng_m1) begin wg <= '0; wpix <= wpix + 16'd1; end
                else wg <= wg + 1'b1;
            end
            if (lane_start) ipix <= ipix + 16'd1;
        end
    end
endmodule

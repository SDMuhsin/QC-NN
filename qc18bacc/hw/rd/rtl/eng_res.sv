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
    logic [15:0]   wpix, rpix, ipix;
    logic [DW-1:0] mem_q;
    logic [GW-1:0] wg;
    (* ram_style = "block" *) logic [DW-1:0] mem [0:NG*NPIX-1];

    // rs_rdy: a register loaded with its next value (exact), from compares of the fill on registers and one LUT of the handshake
    wire [15:0] fill  = wpix - rpix;
    wire        w_inc = rs_vld && rs_rdy && wg == ng_m1;
    wire        rdy_n = (w_inc && !rd_done) ? (fill < 16'(NPIX - 1)) : ((rd_done && !w_inc) ? (fill <= 16'(NPIX)) : (fill < 16'(NPIX)));
    assign res_ok = (wpix != ipix);
    always_ff @(posedge clk) begin
        if (rs_vld && rs_rdy) mem[{wpix[PB-1:0], wg}] <= rs_data;
        mem_q <= mem[rd_addr];
        rd_q  <= mem_q;                                  // block RAM output register: the word of rd_addr is on rd_q two cycles later
        if (!rst_n) begin
            wpix <= '0; rpix <= '0; ipix <= '0; wg <= '0; rs_rdy <= 1'b1;
        end else begin
            rs_rdy <= rdy_n;
            if (rs_vld && rs_rdy) begin
                if (wg == ng_m1) begin wg <= '0; wpix <= wpix + 16'd1; end
                else wg <= wg + 1'b1;
            end
            if (rd_done) rpix <= rpix + 16'd1;
            if (lane_start) ipix <= ipix + 16'd1;
        end
    end
endmodule

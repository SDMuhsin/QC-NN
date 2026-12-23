// lpe_i8_seq: item sequencer of the int8 leaf PE (lpe_i8).  Same row / segment / lead-in / lead-out structure as lpe_seq (a PE owns
// the work units [r0, r0 + ROWS) of its layer, unit u = group * NCH + chunk, cfg_c0 = r0 mod NCH), but every row is run once per
// executed bit plane of its chunk: an item = (row, plane), planes in ascending order, one item per cycle.
//   plane mask  : 8 b per (pixel, chunk), bit b = the 288-b plane-b patch of the chunk is not all zero (zero-plane skip: such an
//                 item contributes exactly 0, see dataflow.pe_array).  The engine writes the masks of the next pixel into the idle
//                 bank of the mask table (mk_*) while the PE runs the current one; `start` swaps the banks.
//   empty row   : a chunk whose mask is 0 still takes one cycle (a dummy item carrying the segment flags, plane = 0, contributes 0).
//   cycles / row: max(1, popcount(mask)).
//   lead-out    : the first item of the lead-out segment (it ends before chunk NCH - 1: its group continues in the next PE) adds
//                 the next PE's lead-in sum (`cm`).  It waits (no item) until that sum is valid (carry_vld); the lead-out segment
//                 starts at row cfg_mrow (= ROWS - 1 + 1 when there is none, i.e. never equal to a row index).
//                 The guard is needed: the carry is read 11 cycles after the item is issued, the next PE's lead-in sum is valid
//                 DLY + 4 cycles after its last lead-in item, so a lead-in that ends within ~2 cycles of the lead-out start (e.g.
//                 chunk 0 empty, the other chunks dense) would be read before it is written; directed test: run_lpe_i8.sh --directed.
//   mask write  : mk_we writes the bank that the next `start` will read: the last mask write must be at least one cycle before the
//                 cycle in which `start` is accepted (the read is asynchronous and does not see a write of the same cycle).
//   start       : accepted when `ready` (idle, or the last item of the last row is issued in this cycle: zero bubble); row 0 is
//                 presented in the next cycle.  The engine starts all PEs of a layer in the same cycle (engine: start only when
//                 every PE is ready).
module lpe_i8_seq #(
    parameter int RW  = 6,      // row counter width (ROWS < 2^RW, cfg_mrow = 2^RW - 1 = no lead-out)
    parameter int CHW = 5,      // chunk index width (NCH < 2^CHW)
    parameter int PAW = 6       // segment index width
) (
    input  logic            clk,
    input  logic            rst_n,
    input  logic            start,
    output logic            ready,
    input  logic [RW-1:0]   cfg_rows,
    input  logic [CHW-1:0]  cfg_nch,
    input  logic [CHW-1:0]  cfg_c0,
    input  logic [RW-1:0]   cfg_mrow,
    input  logic            mk_we,
    input  logic [CHW-1:0]  mk_addr,
    input  logic [7:0]      mk_data,
    input  logic            carry_vld,
    output logic            v,
    output logic [RW-1:0]   row,
    output logic [CHW-1:0]  chunk,
    output logic [2:0]      plane,
    output logic            dummy, seg_first, seg_last, lead, cm,
    output logic [PAW-1:0]  seg
);
    logic            busy, lead_r, rf, rb;
    logic [RW-1:0]   j;
    logic [CHW-1:0]  cc;
    logic [PAW-1:0]  gi;
    logic [7:0]      mrem;

    wire             last_row = (j == cfg_rows - 1'b1);
    wire             last_chk = (cc == cfg_nch - 1'b1);
    wire             wait_c   = rf && (j == cfg_mrow) && !carry_vld;      // lead-out segment: next PE's sum not there yet
    wire             iss      = busy && !wait_c;
    wire [7:0]       mrem_n   = mrem & (mrem - 8'd1);                      // mask without its lowest plane
    wire             last_it  = (mrem_n == 8'd0);
    wire             go       = start && ready;
    wire [CHW-1:0]   ccn      = last_chk ? '0 : cc + 1'b1;
    logic [7:0]      mk_q;

    lpe_i8_mk #(.CHW(CHW)) u_mk (
        .clk, .we(mk_we), .waddr(mk_addr), .wdata(mk_data), .wbank(~rb),
        .rbank(go ? ~rb : rb), .raddr(go ? cfg_c0 : ccn), .rdata(mk_q));

    always_comb begin
        plane = 3'd0;
        for (int b = 7; b >= 0; b--) if (mrem[b]) plane = 3'(b);
    end

    assign ready     = !busy || (iss && last_it && last_row);
    assign v         = iss;
    assign row       = j;
    assign chunk     = cc;
    assign seg       = gi;
    assign lead      = lead_r;
    assign dummy     = (mrem == 8'd0);
    assign seg_first = rf && ((j == '0) || (cc == '0));
    assign seg_last  = last_it && (last_row || last_chk);
    assign cm        = rf && (j == cfg_mrow);

    always_ff @(posedge clk) begin
        if (!rst_n) busy <= 1'b0;
        else if (go) busy <= 1'b1;
        else if (iss && last_it && last_row) busy <= 1'b0;
        if (go) begin
            j <= '0; cc <= cfg_c0; gi <= '0; lead_r <= (cfg_c0 != '0); mrem <= mk_q; rf <= 1'b1; rb <= ~rb;
        end else if (iss) begin
            if (!last_it) begin
                mrem <= mrem_n; rf <= 1'b0;
            end else begin
                if (seg_last) begin gi <= gi + 1'b1; lead_r <= 1'b0; end
                j <= j + 1'b1; cc <= ccn; mrem <= mk_q; rf <= 1'b1;
            end
        end
        if (!rst_n) rb <= 1'b0;
    end
endmodule

// lpe_i8_mk: plane-mask table of lpe_i8_seq, two banks (pixel being run / pixel being prepared) x 2^CHW chunks x 8 b, LUTRAM
// (asynchronous read, synchronous write).
module lpe_i8_mk #(
    parameter int CHW = 5
) (
    input  logic            clk,
    input  logic            we,
    input  logic [CHW-1:0]  waddr,
    input  logic [7:0]      wdata,
    input  logic            wbank,
    input  logic            rbank,
    input  logic [CHW-1:0]  raddr,
    output logic [7:0]      rdata
);
    (* ram_style = "distributed" *) logic [7:0] mem [0:2*(1 << CHW)-1];
    always_ff @(posedge clk) if (we) mem[{wbank, waddr}] <= wdata;
    assign rdata = mem[{rbank, raddr}];
endmodule

// lpe_i8_seq: item sequencer of the int8 leaf PE (lpe_i8).  Same row / segment / lead-in / lead-out structure as lpe_seq (a PE owns
// the work units [r0, r0 + ROWS) of its layer, unit u = group * NCH + chunk, cfg_c0 = r0 mod NCH), but every row is run once per
// executed bit plane of its chunk: an item = (row, plane), planes in ascending order, one item per cycle.
//   plane mask  : 8 b per (pixel, chunk), bit b = the 288-b plane-b patch of the chunk is not all zero (zero-plane skip: such an
//                 item contributes exactly 0, see dataflow.pe_array).  The engine writes the masks of the next pixel into the idle
//                 bank of the mask table (mk_*) while the PE runs the current one; `start` swaps the banks.  Each entry carries a
//                 9th bit, written with the mask: the mask has at most one plane (the chain computes it once for all PEs).
//   empty row   : a chunk whose mask is 0 still takes one cycle (a dummy item carrying the segment flags, plane = 0, contributes 0).
//   cycles / row: max(1, popcount(mask)).
//   lead-out    : the first item of the lead-out segment (it ends before chunk NCH - 1: its group continues in the next PE) adds
//                 the next PE's lead-in sum (`cm`).  It waits (no item) until that sum is valid (carry_vld); the lead-out segment
//                 starts at row cfg_mrow (= 2^RW - 1, never a row index, when there is none).  `take` = the cycle the item is issued:
//                 the next PE clears its valid then (a valid is never read twice, the next pixel's guard cannot see this one's).
//                 The guard is needed: the carry is read DLY + 2 cycles after the item is issued, the next PE's lead-in sum is valid
//                 DLY + 5 cycles after its last lead-in item, so a lead-in that ends within a few cycles of the lead-out start
//                 (e.g. chunk 0 empty, the other chunks dense) would be read before it is written; directed test: run_lpe_i8.sh --directed.
//   group slot  : the last item of every segment that the PE outputs (not a lead-in segment, which goes to the previous PE) is issued only while `room`
//                 is high (a free slot in the engine's group buffer, eng_col); `resv` pulses in the cycle it is issued and takes the slot.  Without
//                 room the PE idles (the accumulator holds on a cycle without an item), so a buffer can never overflow, whatever the PE count.
//   mask write  : mk_we writes the bank that the next `start` will read; the read is asynchronous and does not see a write of the same
//                 cycle, so the last mask write must be at least one cycle before the cycle `start` is applied (asserted).
//   start       : a one-cycle pulse while idle (`ready` = !busy; asserted); row 0 is presented in the next cycle.  The chain
//                 (lpe_i8_chain) registers the start handshake and gives all PEs of a layer the pulse in the same cycle.
module lpe_i8_seq #(
    parameter int RW  = 6,      // row counter width (ROWS < 2^RW - 1, cfg_mrow = 2^RW - 1 = no lead-out)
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
    input  logic [8:0]      mk_data,         // {at most one plane in the mask, mask}
    input  logic            carry_vld,
    input  logic            room,
    output logic            take,
    output logic            resv,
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

    // the compares of the counters are registers (lr: j == cfg_rows - 1, lc: cc == cfg_nch - 1, li: mrem has at most one plane; and the two
    // combinations the issue condition needs: lrc = lr || lc, atm = rf && j == cfg_mrow, the first item of the lead-out segment), loaded with the
    // compare of the counters' next value: at start from the configuration, on a row step from the current counters against registered configuration
    // constants (rows_m2 = cfg_rows - 2, nch_m2 = cfg_nch - 2, mrow_m1 = cfg_mrow - 1, all modulo the counter width: j + 1 == x  <=>  j == x - 1);
    // li from the table bit with a new mask, else (a plane dropped) from at most two planes in mrem; atm clears on a plane step (rf falls).  The
    // configuration is written by the program load only, long before a start, so the constants are settled.  The issue condition is then one or
    // two LUTs of registers.
    logic            lr, lc, lrc, atm, li;
    logic [RW-1:0]   rows_m2, mrow_m1;
    logic [CHW-1:0]  nch_m2;
    always_ff @(posedge clk) begin
        rows_m2 <= cfg_rows - RW'(2);
        mrow_m1 <= cfg_mrow - RW'(1);
        nch_m2  <= cfg_nch - CHW'(2);
    end
    wire             last_row = lr;
    wire             last_chk = lc;
    wire             at_mrow  = atm;                                       // first item of the lead-out segment
    wire             wait_c   = at_mrow && !carry_vld;                     // next PE's sum not there yet
    wire [7:0]       mrem_n   = mrem & (mrem - 8'd1);                      // mask without its lowest plane
    wire             last_it  = li;
    wire             need     = last_it && lrc && !lead_r;                 // the item completes a group that this PE outputs: needs a group-buffer slot
    wire             iss      = busy && !wait_c && (room || !need);
    assign           resv     = iss && need;
    wire             go       = start;
    wire [CHW-1:0]   ccn      = last_chk ? '0 : cc + 1'b1;
    wire             lr_go    = (cfg_rows == RW'(1)), lc_go = (cfg_c0 == cfg_nch - 1'b1);     // lr / lc at start
    wire             lr_st    = (j == rows_m2), lc_st = lc ? (cfg_nch == CHW'(1)) : (cc == nch_m2);   // lr / lc after a row step
    logic [8:0]      mk_q;

    lpe_i8_mk #(.CHW(CHW)) u_mk (
        .clk, .we(mk_we), .waddr(mk_addr), .wdata(mk_data), .wbank(~rb),
        .rbank(go ? ~rb : rb), .raddr(go ? cfg_c0 : ccn), .rdata(mk_q));

    always_comb begin
        plane = 3'd0;
        for (int b = 7; b >= 0; b--) if (mrem[b]) plane = 3'(b);
    end

    assign ready     = !busy;
    assign take      = iss && at_mrow;
    assign v         = iss;
    assign row       = j;
    assign chunk     = cc;
    assign seg       = gi;
    assign lead      = lead_r;
    assign dummy     = (mrem == 8'd0);
    assign seg_first = rf && ((j == '0) || (cc == '0));
    assign seg_last  = last_it && lrc;
    assign cm        = at_mrow;

    always_ff @(posedge clk) begin
        if (!rst_n) busy <= 1'b0;
        else if (go) busy <= 1'b1;
        else if (iss && last_it && last_row) busy <= 1'b0;
        if (go) begin
            j <= '0; cc <= cfg_c0; gi <= '0; lead_r <= (cfg_c0 != '0); mrem <= mk_q[7:0]; rf <= 1'b1; rb <= ~rb;
            lr <= lr_go; lc <= lc_go; lrc <= lr_go || lc_go; atm <= (cfg_mrow == '0); li <= mk_q[8];
        end else if (iss) begin
            if (!last_it) begin
                mrem <= mrem_n; rf <= 1'b0; atm <= 1'b0; li <= ($countones(mrem) <= 2);
            end else begin
                if (seg_last) begin gi <= gi + 1'b1; lead_r <= 1'b0; end
                j <= j + 1'b1; cc <= ccn; mrem <= mk_q[7:0]; rf <= 1'b1;
                lr <= lr_st; lc <= lc_st; lrc <= lr_st || lc_st; atm <= (j == mrow_m1); li <= mk_q[8];
            end
        end
        if (!rst_n) rb <= 1'b0;
    end

`ifndef SYNTHESIS
    always @(posedge clk) if (rst_n) begin
        if (start && busy) $error("lpe_i8_seq: start while busy (the chain gives start only to idle PEs)");
        if (start && mk_we) $error("lpe_i8_seq: mask write in the cycle of start (the read does not see it)");
    end
`endif
endmodule

// lpe_i8_mk: plane-mask table of lpe_i8_seq, two banks (pixel being run / pixel being prepared) x 2^CHW chunks x 9 b, LUTRAM
// (asynchronous read, synchronous write).
module lpe_i8_mk #(
    parameter int CHW = 5
) (
    input  logic            clk,
    input  logic            we,
    input  logic [CHW-1:0]  waddr,
    input  logic [8:0]      wdata,
    input  logic            wbank,
    input  logic            rbank,
    input  logic [CHW-1:0]  raddr,
    output logic [8:0]      rdata
);
    (* ram_style = "distributed" *) logic [8:0] mem [0:2*(1 << CHW)-1];
    always_ff @(posedge clk) if (we) mem[{wbank, waddr}] <= wdata;
    assign rdata = mem[{rbank, raddr}];
endmodule

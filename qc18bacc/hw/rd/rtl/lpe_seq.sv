// lpe_seq: row sequencer of one leaf PE (lpe).  One pixel = a run of ROWS consecutive code rows (one row per cycle).
// The PE owns the global work units [r0, r0 + ROWS) of its layer, unit u = group * NCH + chunk (group = 8 output channels,
// chunk = 288 input bits = KB code bytes); cfg_c0 = r0 mod NCH is the chunk of local row 0.
// A segment = a maximal run of rows of one group inside this PE.  seg_first / seg_last mark its ends, `seg` is its index
// (0, 1, ..) in the pixel run.  Only the first segment can be a lead-in (starts at chunk cfg_c0 > 0: the earlier chunks of the
// group are in the previous PE); only the last one can be a lead-out (ends before chunk NCH - 1: the later chunks are in the
// next PE).  Requires ROWS >= NCH (a group is cut at most once per PE end).
//   emit (lead-in end)  : the segment's raw sum is handed to the previous PE (part_sum)
//   finish              : every other segment end; mrg = lead-out end (adds carry_in of the next PE)
//   ofs_en              : segment starts at chunk 0, its accumulator starts at -N_neg of the group instead of 0
// `start` loads the counters; row 0 is presented in the next cycle.  start may be given in the cycle of the last row
// (period = ROWS, zero bubble); an earlier start would restart the run: asserted (the engine never does that).
module lpe_seq #(
    parameter int RW  = 10,     // row counter width
    parameter int CHW = 5,      // chunk index width (NCH < 2^CHW)
    parameter int PAW = 6       // segment index width
) (
    input  logic            clk,
    input  logic            rst_n,
    input  logic            start,
    input  logic [RW-1:0]   cfg_rows,
    input  logic [CHW-1:0]  cfg_nch,
    input  logic [CHW-1:0]  cfg_c0,
    output logic            v,
    output logic [RW-1:0]   row,
    output logic [CHW-1:0]  chunk,
    output logic            seg_first, seg_last, ofs_en, lead, mrg,
    output logic [PAW-1:0]  seg
);
    logic           busy, lead_r;
    logic [RW-1:0]  j;
    logic [CHW-1:0] cc;
    logic [PAW-1:0] gi;
    // cfg_rows - 1 and cfg_nch - 1 registered (the configuration is static for many cycles before a start), so the row / chunk end compares are
    // equality tests of registers
    logic [RW-1:0]  rows_m1;
    logic [CHW-1:0] nch_m1;
    always_ff @(posedge clk) begin
        rows_m1 <= cfg_rows - 1'b1;
        nch_m1  <= cfg_nch - 1'b1;
    end

    wire last_row = (j == rows_m1);
    wire last_chk = (cc == nch_m1);

    assign v         = busy;
    assign row       = j;
    assign chunk     = cc;
    assign seg       = gi;
    assign lead      = lead_r;
    assign seg_first = (j == '0) || (cc == '0);
    assign seg_last  = last_row || last_chk;
    assign ofs_en    = seg_first && (cc == '0);
    assign mrg       = last_row && !last_chk && !lead_r;

    always_ff @(posedge clk) begin
        if (!rst_n) busy <= 1'b0;
        else if (start) busy <= 1'b1;
        else if (busy && last_row) busy <= 1'b0;
        if (start) begin
            j <= '0; cc <= cfg_c0; gi <= '0; lead_r <= (cfg_c0 != '0);
        end else if (busy) begin
            j  <= j + 1'b1;
            cc <= last_chk ? '0 : cc + 1'b1;
            if (seg_last) begin gi <= gi + 1'b1; lead_r <= 1'b0; end
        end
    end

`ifndef SYNTHESIS
    always @(posedge clk) if (rst_n && start && busy && !last_row) $error("lpe_seq: start before the last row of the running pixel (the run would restart)");
`endif
endmodule

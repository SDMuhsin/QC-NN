// qf_mem_pkg: the latencies of the memory side (qf_ram, qf_maps, qf_head).  This package is the only producer of
// RAM_LAT, FETCH_LAT and WR_LAT; every other block and every bench reads them from here.
//
//   RAM_LAT    qf_ram: ren / ra at a clock edge -> q valid RAM_LAT edges later (block RAM array read register +
//              block RAM output register).
//   FETCH_LAT  qf_maps, end to end and equal for the window read (rd_* -> win16) and the pixel read (rs_* -> rs_data):
//              a command presented in cycle c gives its data in cycle c + FETCH_LAT.  Stages: one address / enable
//              register (replicated per RAM), the RAM (RAM_LAT), the map-select register, the column-select / mask
//              register (= the win16 / rs_data output register).
//   WR_LAT     qf_maps: a write presented at the write port in cycle c is returned by any read command presented in
//              cycle c + WR_LAT or later.  Stages: the write-port register and the per-(map, copy) replicated write
//              register; the RAM writes at the edge that ends the second.  A read command reaches the RAM one cycle
//              after it is presented, so WR_LAT = MAPS_WR_REG + 1 - MAPS_RD_REG; a read of that word presented in
//              cycle c + WR_LAT - 1 would meet the write at the RAM (forbidden, asserted in qf_ram).
//   qf_head_cycles()  qf_head: from the cycle in which an honoured start is high to the cycle in which the last of
//              the 100 lo_vld is high (see qf_head for the schedule).
package qf_mem_pkg;
    localparam int RAM_LAT     = 2;
    localparam int MAPS_RD_REG = 1;                       // qf_maps address / enable register stages
    localparam int MAPS_SEL    = 2;                       // qf_maps map-select + column-select / mask stages
    localparam int MAPS_WR_REG = 2;                       // qf_maps write register stages
    localparam int FETCH_LAT   = MAPS_RD_REG + RAM_LAT + MAPS_SEL;
    // read by the sequencer / top and by the qf_maps bench; a lint of qf_head alone does not see a user
    /* verilator lint_off UNUSEDPARAM */
    localparam int WR_LAT      = MAPS_WR_REG + 1 - MAPS_RD_REG;
    /* verilator lint_on UNUSEDPARAM */

    // qf_head schedule: 65 slots of HEAD_NK cycles (slot s pools group s, s < HEAD_NG, and runs the FC of group
    // s - 1, s >= 1); a FC item reaches the logit register HEAD_FC_STAGES + RAM_LAT cycles after its command.
    localparam int HEAD_NG        = 64;                   // channel groups of 8 (512 channels)
    localparam int HEAD_NK        = 100;                  // classes = cycles per slot
    localparam int HEAD_FC_STAGES = 9;                    // command register + 8 stages after the FC weight RAM

    function automatic int qf_head_cycles();
        return 1 + HEAD_NG * HEAD_NK + (HEAD_NK - 1) + RAM_LAT + HEAD_FC_STAGES;
    endfunction
endpackage

// qf_mem_pkg: the latencies of the memory side (qf_ram, qf_maps, qf_head).  This package is the only producer of
// RAM_LAT, FETCH_LAT and WR_LAT; every other block and every bench reads them from here.
//
//   RAM_LAT    qf_ram: ren / ra at a clock edge -> q valid RAM_LAT edges later (block RAM array read register +
//              block RAM output register).
//   FETCH_LAT  qf_maps, end to end and equal for the window read (rd_* -> win16) and the pixel read (rs_* -> rs_data):
//              a command presented in cycle c gives its data in cycle c + FETCH_LAT.  Stages: MAPS_RD_REG command
//              registers (the broadcast register per (map, copy), then the address / enable register per RAM), the
//              RAM (RAM_LAT), MAPS_SEL select registers (map select, column select / mask = the win16 / rs_data
//              output register).
//   WR_LAT     qf_maps: a write presented at the write port in cycle c is returned by any read command presented in
//              cycle c + WR_LAT or later.  Stages: MAPS_WR_REG registers (the write-port register, the broadcast
//              register per (map, copy), the per-(map, copy) write register); the RAM writes at the edge that ends
//              the last.  A read command reaches the RAM MAPS_RD_REG cycles after it is presented, so
//              WR_LAT = MAPS_WR_REG + 1 - MAPS_RD_REG; a read of that word presented in cycle c + WR_LAT - 1 would
//              meet the write at the RAM (forbidden, asserted in qf_ram).
//   qf_head_cycles()  qf_head: from the cycle in which an honoured start is high to the cycle in which the last of
//              the 100 lo_vld is high (see qf_head for the schedule).
package qf_mem_pkg;
    localparam int RAM_LAT     = 2;
    localparam int MAPS_RD_REG = 2;                       // qf_maps read-command register stages
    localparam int MAPS_SEL    = 2;                       // qf_maps map-select + column-select / mask stages
    localparam int MAPS_WR_REG = 3;                       // qf_maps write register stages
    // FETCH_LAT, WR_LAT and SEQ_GO_WAIT are read by the top and the benches; a lint of qf_seq or qf_head alone does not see a user
    /* verilator lint_off UNUSEDPARAM */
    localparam int FETCH_LAT   = MAPS_RD_REG + RAM_LAT + MAPS_SEL;
    localparam int WR_LAT      = MAPS_WR_REG + 1 - MAPS_RD_REG;
    // qf_seq: cycles from an accepted go to the first command; the chip top checks host write latency + WR_LAT <= SEQ_GO_WAIT
    localparam int SEQ_GO_WAIT = 16;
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

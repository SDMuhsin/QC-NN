# Source lists (compile order) of the layer engines, sourced by run_eng.sh, syn_eng.sh, run_bin.sh and syn_bin.sh.  Usage: <list> <rtl dir>
#   lane_src : both requant lanes (rqw_lane of the int8 engine, rq_lane of the binary engine) and their packages
#   eng_src  : the parts both engines share (program loader, residual store, fifo, lane pipeline, output stage); their broadcast trees (eng_bcast) come with win_src
lane_src() {
    local r=$1
    echo "$r/rqw_pkg.sv $r/rqw_mac.sv $r/rqw_rnd.sv $r/rqw_fin.sv $r/rqw_lane.sv $r/rq_pkg.sv $r/rq_res.sv $r/rq_win.sv $r/rq_fin.sv $r/rq_mac.sv $r/rq_lane.sv"
}
eng_src() {
    local r=$1
    echo "$r/eng_pg.sv $r/eng_res.sv $r/eng_fifo.sv $r/eng_lq.sv $r/eng_out.sv"
}

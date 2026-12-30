# Source list of the window former (win, with the broadcast register tree eng_bcast it shares with the engines) and its bench driver, in compile order; sourced by run_win.sh, run_lpe.sh and run_lpe_i8.sh
# (tb_lpe / tb_lpe_i8 instantiate win in their WIN = 1 branch, so every build needs the files).  Usage: win_src <rtl dir> <tb dir>
win_src() {
    local r=$1 t=$2
    echo "$r/eng_bcast.sv $r/win_pkg.sv $r/win_sdp.sv $r/win_lb.sv $r/win_fmt.sv $r/win_mk.sv $r/win_pbuf.sv $r/win.sv $t/tb_win_drv.sv"
}

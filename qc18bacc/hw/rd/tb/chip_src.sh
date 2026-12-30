# Synthesis source list (compile order) of the chip rd_chip, sourced by run_chip.sh and syn_chip.sh; the implementation flow takes the same list.
#   chip_src <rtl dir> <tb dir> <rd_cfg.sv>    (rd_cfg.sv: the generated configuration package of gen_chip.py)
# Simulation adds the DSP48E2 model (tb/dsp48e2_model.sv) and the bench files; synthesis takes DSP48E2 from the vendor library.
chip_src() {
    local r=$1 t=$2 cfg=$3
    . "$t/win_src.sh"
    . "$t/eng_src.sh"
    echo "$r/lpe_seq.sv $r/lpe_mem.sv $r/lpe_sel.sv $r/lpe_acc.sv $r/lpe.sv $r/lpe_chain.sv"
    echo "$r/lpe_i8_seq.sv $r/lpe_i8_dsp.sv $r/lpe_i8_acc.sv $r/lpe_i8.sv $r/lpe_i8_chain.sv"
    lane_src "$r"
    win_src "$r" "$t" | sed "s# $t/tb_win_drv.sv##"
    eng_src "$r"
    echo "$r/eng_bl.sv $r/eng_tl.sv $r/eng_bits.sv $r/eng_bin.sv $r/eng_hm.sv $r/eng_col.sv $r/eng_lane.sv $r/eng_i8.sv"
    echo "$r/rd_pkg.sv $cfg $r/rd_fifo.sv $r/rd_rs.sv $r/rd_regrp.sv $r/rd_wlink.sv $r/rd_rst.sv $r/rd_pgd.sv $r/rd_stem.sv $r/rd_cls.sv"
    echo "$r/rd_bin.sv $r/rd_blk_id.sv $r/rd_blk_cs.sv $r/rd_b6.sv $r/rd_chip.sv"
}

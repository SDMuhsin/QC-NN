# Per-PE floorplan of qb_chip (opt-in: run.sh impl with QB_FPGA_FLOOR=pe; sourced by flow.tcl, applied after link, before
# opt / place).  Mechanism [M] (xcvu23p, 10 ns route): critical paths > 80 % routed wire, vertical long wires 73-82 % used
# across Y100-450; the placer smears each PE over ~5 vertical clusters (median per-PE sigma Y 94 slices), ~74 % of the long
# vertical row-crossings.  The floorplan keeps each PE compact; everything else stays free.
#   PE (r, c) of the 16 x 8 array (cell .../g_r[r].g_c[c].u_pe of module qbc_pe, found in the linked design) -> its own
#   NON-exclusive, hard (IS_SOFT false) pblock pe_r<r>_c<c> of qb_floor_pe_w x qb_floor_pe_h SLICE sites (SLICEL and SLICEM: the PE has no
#   LUTRAM / SRL / DSP / BRAM).  Column c is a block of 8 x 2 PEs (row r at (r % 8, r / 8) in every block); the 8 column
#   blocks lie 2 across x 4 down from SLICE_X0Y0.  The SLICE_X / Y grid numbers slice columns only, so a DSP / BRAM
#   column crossing a rectangle is simply not in it; every rectangle must hold all its w x h SLICE sites (checked).
# Fails closed: not exactly 16 x 8 distinct PEs whose names parse to (row, col), a rectangle with missing SLICE sites, a
# pblock without cells.
set qb_floor_pe_w 12
set qb_floor_pe_h 44

proc qb_floor_pe {} {
    global qb_floor_pe_w qb_floor_pe_h
    set w $qb_floor_pe_w; set h $qb_floor_pe_h
    set pes [get_cells -quiet -hier -filter {ORIG_REF_NAME == qbc_pe || REF_NAME == qbc_pe}]
    if {[llength $pes] != 128} { error "QB_FPGA_FLOOR: [llength $pes] qbc_pe cells, 128 (16 x 8) expected" }
    set ns 0
    foreach pe $pes {
        if {![regexp {g_r\[(\d+)\]\.g_c\[(\d+)\]\.u_pe$} $pe -> r c] || $r > 15 || $c > 7 || [info exists seen($r,$c)]} {
            error "QB_FPGA_FLOOR: PE cell '$pe' does not parse to a new (row 0-15, col 0-7)"
        }
        set seen($r,$c) 1
        set x0 [expr {(($c % 2) * 8 + $r % 8) * $w}]
        set y0 [expr {(($c / 2) * 2 + $r / 8) * $h}]
        set pb [create_pblock pe_r${r}_c${c}]
        set_property IS_SOFT false $pb                  ;# hard containment: a new pblock is soft in Vivado 2024.2 [M]
        resize_pblock $pb -add SLICE_X${x0}Y${y0}:SLICE_X[expr {$x0 + $w - 1}]Y[expr {$y0 + $h - 1}]
        add_cells_to_pblock $pb $pe
        set n [llength [get_sites -quiet -of_objects $pb -filter {SITE_TYPE =~ SLICE*}]]
        if {$n != $w * $h} { error "QB_FPGA_FLOOR: $pb holds $n SLICE sites, [expr {$w * $h}] expected (missing sites in its rectangle)" }
        incr ns $n
    }
    set nc [llength [get_cells -quiet -hier -filter {IS_PRIMITIVE && PBLOCK =~ pe_r*}]]
    if {$nc == 0} { error "QB_FPGA_FLOOR: no leaf cells in the PE pblocks" }
    puts "QB_FPGA_FLOOR pe pblocks 128 cells $nc sites $ns"
}

# qb_floor_util: over the PE pblocks (after placement), min / max of the CLB row of report_utilization -pblocks (one pblock per
# call; reports in rpt/place_util_pblocks.rpt): Util% (Used / Available; Used includes the non-assigned logic placed in the
# pblock) and own_pct (Parent / Available: the slices holding the PE's own cells)
proc qb_floor_util {} {
    set f [open rpt/place_util_pblocks.rpt w]
    set u {}; set o {}
    foreach pb [get_pblocks pe_r*] {
        set r [report_utilization -pblocks $pb -return_string]
        puts $f $r
        if {![regexp -line {^\|\s*CLB\s*\|\s*(\d+)\s*\|(?:[^|]*\|){5}\s*(\d+)\s*\|\s*([0-9.]+)\s*\|\s*$} $r -> par av v]} {
            close $f; error "QB_FPGA_FLOOR: no CLB row (Parent, Available, Util%) for $pb"
        }
        lappend u $v; lappend o [format %.2f [expr {100.0 * $par / $av}]]
    }
    close $f
    set u [lsort -real $u]; set o [lsort -real $o]
    puts "QB_FPGA_FLOOR_UTIL pe pblocks [llength $u] clb_util_pct min [lindex $u 0] max [lindex $u end] own_pct min [lindex $o 0] max [lindex $o end]"
}

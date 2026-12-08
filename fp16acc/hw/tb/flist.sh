# Sourced by the RTL-mode bench scripts (run_tb.sh, run_tb_col.sh).
# flist <file list>: its sources, absolute, in order; `-f <list>` is expanded in place, `//` comments and blank lines
# skipped; the syntax of qc18bacc/fpga/qb_chip.f restricted to sources and -f (a define or -x is refused: the flow's
# file lists of the blocks have none).  Exit status non-zero on a missing file.
flist() {
    local d a b
    d=$(dirname "$1")
    sed 's#//.*##' "$1" | while read -r a b || [ -n "$a" ]; do
        case $a in
        '') ;;
        -f) flist "$d/$b" || return 1 ;;
        -*|+*) echo "flist: $1: '$a' (sources and -f only)" >&2; return 1 ;;
        *)  realpath -e "$d/$a" || return 1 ;;
        esac
    done
}

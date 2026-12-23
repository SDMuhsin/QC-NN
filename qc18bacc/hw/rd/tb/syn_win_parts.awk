# per-part cell counts of a not-flattened Yosys stat of win (syn_win.sh): module name -> part, counts of LUT / FF / LUTRAM / RAMB36 / RAMB18
/^=== / {
    name = $2; key = name
    sub(/\$.*/, "", key)
    if (name ~ /u_pb\.u_ram/) key = "win_pbuf RAMs (all PEs)"
    else if (name ~ /u_ring/) key = "win_lb ring RAMs (all copies)"
    else if (key == "win_pbuf") key = "win_pbuf registers (all PEs)"
    seen[key] = 1
}
/design hierarchy/ { exit }
$1 ~ /^[0-9]+$/ && $2 ~ /^LUT[1-6]$/ { l[key] += $1 }
$1 ~ /^[0-9]+$/ && $2 ~ /^FD/ { f[key] += $1 }
$1 ~ /^[0-9]+$/ && $2 ~ /^RAM(32|64|128|256)/ { m[key] += $1 }
$1 ~ /^[0-9]+$/ && $2 == "RAMB36E2" { b[key] += $1 }
$1 ~ /^[0-9]+$/ && $2 == "RAMB18E2" { e[key] += $1 }
END { for (k in seen) if (k != "design") printf "  %-30s LUT %6d FF %6d LUTRAM %4d B36 %3d B18 %3d\n", k, l[k], f[k], m[k], b[k], e[k] }

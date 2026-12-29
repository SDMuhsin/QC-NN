# Strategy spread: congestion relief (high CLB fill): placer spreads logic, router uses alternate CLB routing; fanout replication as dflt.
set S(synth)     {-keep_equivalent_registers}
set S(opt)       {-hier_fanout_limit 512}
set S(place)     {-directive AltSpreadLogic_high}
set S(physopt)   {-directive AggressiveFanoutOpt}
set S(route)     {-directive AlternateCLBRouting}
set S(postroute) {-directive AggressiveExplore}

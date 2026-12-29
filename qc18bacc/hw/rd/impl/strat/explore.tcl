# Strategy explore: timing-driven exploration at every step (longer runtime): placer and router Explore, phys_opt AggressiveExplore before and after route.
set S(synth)     {-keep_equivalent_registers}
set S(opt)       {-directive Explore}
set S(place)     {-directive Explore}
set S(physopt)   {-directive AggressiveExplore}
set S(route)     {-directive AggressiveExplore}
set S(postroute) {-directive AggressiveExplore}

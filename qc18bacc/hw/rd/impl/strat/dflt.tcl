# Strategy dflt: the options of the level-1 route gates (rd1 .. rd6): default directives, registered replicas kept, fanout-driven replication.
# S(<step>) = extra options of that step's command (synth_design, opt_design, place_design, phys_opt_design, route_design, post-route phys_opt_design).
set S(synth)     {-keep_equivalent_registers}
set S(opt)       {-hier_fanout_limit 512}
set S(place)     {}
set S(physopt)   {-directive AggressiveFanoutOpt}
set S(route)     {}
set S(postroute) {}

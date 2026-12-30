// rq_pkg: timing contract of the requant lane rq_lane (the PE / parameter side aligns its fields to these).
//   early fields (acc, sgn, bias, m, vld) of an element at cycle n,
//   late fields (sel, h, sv, rmode, omode, t) of the same element at cycle n + RQ_LATE,
//   result (vld_o, y_o, b_o) visible after the RQ_LAT-th clock edge counted from the one that ends cycle n.
package rq_pkg;
    localparam int RQ_LATE = 3;
    localparam int RQ_LAT  = 6;
    // RAM style of the binary lane parameter RAMs (eng_lq DIST of eng_bl, default of eng_bin / eng_hm LP_DIST): 0 = block RAM (read at `go`, BRAM output register,
    // lane input register), 1 = distributed RAM.  Same latency either way (eng_lq ED).
    localparam bit RQ_LP_DIST = 1'b0;
endpackage

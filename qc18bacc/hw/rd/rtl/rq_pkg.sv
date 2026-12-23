// rq_pkg: timing contract of the requant lane rq_lane (the PE / parameter side aligns its fields to these).
//   early fields (acc, sgn, bias, m, vld) of an element at cycle n,
//   late fields (sel, h, sv, rmode, omode, t) of the same element at cycle n + RQ_LATE,
//   result (vld_o, y_o, b_o) visible after the RQ_LAT-th clock edge counted from the one that ends cycle n.
package rq_pkg;
    localparam int RQ_LATE = 2;
    localparam int RQ_LAT  = 5;
endpackage

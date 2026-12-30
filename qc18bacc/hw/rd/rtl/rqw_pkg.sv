// rqw_pkg: timing contract of the wide requant lane rqw_lane (block-6 int8 layers b6.c1 / b6.sc / b6.c2).
//   early fields (acc, sgn, bias, m, k, vld) of an element at cycle n,
//   late fields (omode, r, t) of the same element at cycle n + RQW_LATE,
//   result (vld_o, y_o, b_o) visible after the RQW_LAT-th clock edge counted from the one that ends cycle n.
package rqw_pkg;
    localparam int RQW_LATE = 10;
    localparam int RQW_LAT  = 13;
endpackage

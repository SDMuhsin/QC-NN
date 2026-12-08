// qf_pkg: the shape of the qf_pe adder tree and the PE latency.  qf_pe_lat() is the only producer of the PE latency;
// the parent and the bench read it from here.
//
// The per-lane tree reduces N operands with ternary adders, one register per level: level l has qf_tree_n(N, l)
// operands of width W0 + 2l (a group of 3 signed words needs exactly 2 more bits), qf_tree_lv(N) levels in total.
package qf_pkg;
    function automatic int qf_ceil3(input int n);
        return (n + 2) / 3;
    endfunction

    // operands at level l (level 0 = the tree input)
    function automatic int qf_tree_n(input int n, input int l);
        int m;
        m = n;
        for (int i = 0; i < l; i++) m = qf_ceil3(m);
        return m;
    endfunction

    // number of ternary levels that reduce n operands to one
    function automatic int qf_tree_lv(input int n);
        int m, lv;
        m = n; lv = 0;
        while (m > 1) begin m = qf_ceil3(m); lv++; end
        return lv;
    endfunction

    // bit offset of level l in the flat bus that holds all levels (level m: qf_tree_n(n, m) words of w0 + 2m bits)
    function automatic int qf_tree_off(input int n, input int w0, input int l);
        int o;
        o = 0;
        for (int m = 0; m < l; m++) o += qf_tree_n(n, m) * (w0 + 2 * m);
        return o;
    endfunction

    // qf_pe latency: an input sampled at clock edge e reaches acc / shadow at edge e + qf_pe_lat(KB).
    // Stages: input register, rotate register, one register per tree level (2 KB words + the negation count), then
    // the accumulator / shadow update.
    function automatic int qf_pe_lat(input int kb);
        return 2 + qf_tree_lv(2 * kb + 1);
    endfunction

    // qf_lane latency: an input presented in cycle c (sampled at that cycle's clock edge) gives y / sat / y_vld in
    // cycle c + qf_lane_lat().  Stages: input / DSP A-B, DSP M, DSP P, product sum + residual shift, T (qf_lane);
    // |T|, >> GS, leading zeros, normalise, round bit, round add, format (qf_lane_rne).
    function automatic int qf_lane_lat();
        return 12;
    endfunction

    // qf_col latency: an input sampled at clock edge e reaches PE 0's acc / shadow at edge e + qf_col_lat(KB).
    // Stages: 2 broadcast registers (decoded codes / window / controls at the column input, then the per-PE copies),
    // then qf_pe.  qf_col builds its broadcast stages from this function.
    function automatic int qf_col_lat(input int kb);
        return 2 + qf_pe_lat(kb);
    endfunction

    // qf_core latency: y_vld = ln_vld delayed by qf_core_lat() cycles (= registers on the valid path), y / y_tag / y_sat
    // with it.  Registers: the qf_fx / control input stage (1), the column up to PE 0's shadow (qf_col_lat(9) + 1),
    // qf_lane (qf_lane_lat()), the output register (1).  ln_par / ln_res / ln_relu / ln_vld wait the first two terms
    // in delay lines and meet sh_out at the lane inputs.
    function automatic int qf_core_lat();
        return qf_col_lat(9) + qf_lane_lat() + 3;
    endfunction
endpackage

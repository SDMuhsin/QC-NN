// rd_pkg: types of the chip configuration (rd_chip; the values come from the generated package rd_cfg, written by hw/rd/tb/gen_chip.py from a checkpoint)
// and the FIFO style rule of the inter-layer links.
package rd_pkg;
    // eng_bin generics of a binary pass (export_bin.engine) and the output group range of every PE: PE p owns groups ps[8 p +: 8] .. + pn[8 p +: 8] - 1
    typedef struct packed {
        int npe, k, s, w, h, nb, cout, nl, dh, dg, nob, pxt, gwk, has_res, has_y, has_b, omode, rmode;
        logic [511:0] ps, pn;
    } bin_t;
    // eng_i8 generics of a block-6 pass (export_eng.engine)
    typedef struct packed {
        int kind, npe, k, s, w, h, nb, cout, nl, dh;
    } i8_t;
    // eng_hm generics (export_bin.hm_engine)
    typedef struct packed {
        int ng, nl, dh;
    } hm_t;

    // RAM of a link FIFO of d words of w b: LUTRAM up to 64 deep; block RAM for narrow words up to 1,024 deep (one or two B36); else ultra RAM
    // (unused by the engines; 72 b x 4,096 per URAM), read latency 1 (LUTRAM + register), 2 (block RAM + DOB_REG) or 4 (ultra RAM + OREG + two fabric registers: the URAM clock-to-out is long, the first one sits next to the URAM)
    // (integer codes, not strings: rd_fifo selects a RAM declaration with a literal ram_style attribute per code)
    localparam int RS_DIST = 0, RS_BLOCK = 1, RS_ULTRA = 2;
    function automatic int fstyle(int w, int d);
        if (d <= 64) return RS_DIST;
        if (d <= 1024 && w <= 72) return RS_BLOCK;
        return RS_ULTRA;
    endfunction
    function automatic int flat(int w, int d);
        return fstyle(w, d) == RS_DIST ? 1 : (fstyle(w, d) == RS_BLOCK ? 2 : 4);
    endfunction
endpackage

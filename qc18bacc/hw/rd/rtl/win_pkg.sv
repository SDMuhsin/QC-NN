// win_pkg: constants, bit-width and address-packing helpers of the window former (win).  All dimensions of the network (W, NB, planes, chunks) are
// powers of two, so every memory address is a concatenation of counter fields: no multiplier, no adder.
package win_pkg;
    // write-field register stages per patch-buffer slice (win_pbuf): the patch data tree of win is longer by the same number of cycles
    localparam int PB_WST = 2;

    // log2 of a power of two (0 for 1)
    function automatic int lg(input int n);
        return (n <= 1) ? 0 : $clog2(n);
    endfunction

    // counter width, at least 1
    function automatic int lg1(input int n);
        return (n <= 2) ? 1 : $clog2(n);
    endfunction

    // {a, b, c, d} with b, c, d of widths wb, wc, wd bits (a on top)
    function automatic int pack4(input int a, input int b, input int c, input int d, input int wb, input int wc, input int wd);
        return (a << (wb + wc + wd)) | (b << (wc + wd)) | (c << wd) | d;
    endfunction
endpackage

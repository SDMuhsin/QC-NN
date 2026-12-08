// qf_pe_acc: one lane's accumulator and shadow register.  acc <= (first ? 0 : acc) + sext(s) when valid (one gated
// adder, 1 LUT per bit); shadow <= capture ? acc (old) : sh_in when capture | shift (2 bits per LUT6_2).
module qf_pe_acc #(
    parameter int SW    = 47,
    parameter int ACC_W = 52
) (
    input  logic               clk,
    input  logic [SW-1:0]      s,          // signed tree sum
    input  logic               valid, first, capture, shift,
    input  logic [ACC_W-1:0]   sh_in,
    output logic [ACC_W-1:0]   shd
);
    logic [ACC_W-1:0] acc;
    logic [ACC_W-1:0] sx;                  // s sign-extended (or cut) to ACC_W bits: the sum is mod 2^ACC_W either way
    if (ACC_W > SW) begin : g_sext
        assign sx = {{(ACC_W-SW){s[SW-1]}}, s};
    end else begin : g_cut
        assign sx = s[ACC_W-1:0];
    end
    always_ff @(posedge clk) begin : upd
        if (valid)            acc <= (first ? '0 : acc) + sx;
        if (capture)          shd <= acc;
        else if (shift)       shd <= sh_in;
    end
endmodule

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
    always_ff @(posedge clk) begin : upd
        if (valid)            acc <= (first ? '0 : acc) + ACC_W'($signed(s));
        if (capture)          shd <= acc;
        else if (shift)       shd <= sh_in;
    end
endmodule

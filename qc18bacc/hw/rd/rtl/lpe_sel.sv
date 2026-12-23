// lpe_sel: select + popcount of one leaf PE (8 lanes x 2 KB term slots; KB = 36: 8 x 72 = 576 slots), three register stages.
// Per term (code byte j, slot n): trit t in {00 = 0, 01 = +1, 11 = -1}, shift k:  x[i] = t[0] & (a[8 j + (i + k) mod 8] ^ t[1]),
// u_i = popcount of the 2 KB slots of lane i  (= #{t = +1, a = 1} + #{t = -1, a = 0}); the per-row -N_neg offset is applied by
// lpe_acc.  Timing: a_in is sampled one cycle before code_q is valid (the BRAM output register of lpe_cmem), so a_q and code_q
// are aligned; xr 1 cycle later, ps 2, pt 3 cycles after code_q.
// Popcount in groups of 18 slots (one 18-input tree), then the group counts are added per lane.
module lpe_sel #(
    parameter int KB = 36,
    parameter int PW = $clog2(2*KB + 1)
) (
    input  logic                clk,
    input  logic [KB*8-1:0]     a_in,
    input  logic [KB*10-1:0]    code_q,
    output logic [8*PW-1:0]     pt
);
    localparam int NS = KB * 2;
    localparam int NG = (NS + 17) / 18;

    logic [KB*8-1:0] a_q;
    logic [NS-1:0]   xr [8];
    logic [4:0]      ps [8][NG];

    always_ff @(posedge clk) begin
        a_q <= a_in;
        for (int i = 0; i < 8; i++)
            for (int j = 0; j < KB; j++) begin
                logic [2:0] k1, k2;
                logic [1:0] t1, t2;
                k1 = code_q[j*10 + 7 +: 3];  t1 = code_q[j*10 + 5 +: 2];
                k2 = code_q[j*10 + 2 +: 3];  t2 = code_q[j*10 + 0 +: 2];
                xr[i][2*j]     <= t1[0] & (a_q[j*8 + ((i + int'(k1)) & 7)] ^ t1[1]);
                xr[i][2*j + 1] <= t2[0] & (a_q[j*8 + ((i + int'(k2)) & 7)] ^ t2[1]);
            end
        for (int i = 0; i < 8; i++)
            for (int g = 0; g < NG; g++) begin
                logic [17:0] m;
                m = '0;
                for (int b = 0; b < 18; b++) if (g * 18 + b < NS) m[b] = xr[i][g * 18 + b];
                ps[i][g] <= 5'($countones(m));
            end
        for (int i = 0; i < 8; i++) begin
            logic [PW-1:0] s;
            s = '0;
            for (int g = 0; g < NG; g++) s = s + PW'(ps[i][g]);
            pt[PW*i +: PW] <= s;
        end
    end
endmodule

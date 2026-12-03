// qb_rtree: register tree (FPGA Fmax, broadcast nets): d -> S register stages -> N leaf copies q[W i +: W], each leaf
// = d delayed by S cycles.  Stage k (1..S) holds nc(k) copies, nc(k) = 2^floor(log2(N) k / S) (at most N), nc(S) = N;
// copy i of stage k is driven by copy i nc(k - 1) / nc(k) of stage k - 1, so each stage fans out by about N^(1/S) and
// leaf i serves a contiguous index range (the caller maps leaf i to one physical group: a PE column, a lane band).
// S = 0: q = N copies of d (wires).  RST = 1: asynchronous active-low reset of every stage to 0 (for copies of a
// pipeline whose registers reset; the leaves then equal those registers from reset on).  Every copy is a separate
// register; the FPGA flow keeps them (synth_design -keep_equivalent_registers).
module qb_rtree #(parameter int W = 1, parameter int N = 1, parameter int S = 1, parameter bit RST = 0) (
    input  logic           clk, rst_n,
    input  logic [W-1:0]   d,
    output logic [N*W-1:0] q
);
    function automatic int nc(input int k);
        int c;
        if (k >= S) return N;
        c = 1 << (($clog2(N) * k) / S);
        return c < N ? c : N;
    endfunction
    logic [W-1:0] t [S + 1][N];
    assign t[0][0] = d;
    for (genvar k = 1; k <= S; k++) begin : g_s
        for (genvar i = 0; i < nc(k); i++) begin : g_c
            localparam int P = i * nc(k - 1) / nc(k);
            if (RST) begin : g_r
                always_ff @(posedge clk or negedge rst_n) if (!rst_n) t[k][i] <= '0; else t[k][i] <= t[k - 1][P];
            end else begin : g_n
                always_ff @(posedge clk) t[k][i] <= t[k - 1][P];
            end
        end
    end
    for (genvar i = 0; i < N; i++) begin : g_q
        assign q[W * i +: W] = t[S][S == 0 ? 0 : i];
    end
endmodule

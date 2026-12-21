// qb_rep.sv: register helpers of the FPGA build: qb_rep (copies of a register), qb_lram (distributed RAM), qb_rtree (register tree).
// qb_rep: N parallel copies of one register (FPGA Fmax: high-fanout distribution registers).  Every copy has the
// same d, the same load enable en and the same reset as the register it copies, so every copy equals that register in
// every cycle (no added latency).  The caller wires copy i only to one consumer group (a PE column, a lane group, an S
// bank, a line-buffer band), so each copy's net stays local and the shared d net has only N loads.
// RST = 1: asynchronous active-low reset to RV (copies of a register with that reset); RST = 0: no reset.
// The copies are equivalent registers; KEEP stops synthesis from merging them back into one (the FPGA flow also runs
// synth_design -keep_equivalent_registers); later fanout optimisation (opt / phys_opt replication) stays allowed.
module qb_rep #(parameter int W = 1, parameter int N = 1, parameter bit RST = 0, parameter logic [W-1:0] RV = '0) (
    input  logic                clk, rst_n, en,
    input  logic [W-1:0]        d,
    output logic [N-1:0][W-1:0] q
);
    for (genvar i = 0; i < N; i++) begin : g_c
        (* keep = "true" *) logic [W-1:0] r;
        if (RST) begin : g_r
            always_ff @(posedge clk or negedge rst_n) if (!rst_n) r <= RV; else if (en) r <= d;
        end else begin : g_n
            always_ff @(posedge clk) if (en) r <= d;
        end
        assign q[i] = r;
    end
endmodule

// qb_lram: distributed (LUT) RAM of W bit lanes, one write port (we / wa / wd) and NR read ports (ra[k]),
// 16 words (the address is 4 b); every read port is a LUT-RAM asynchronous read (mem[ra[k]]) sampled by an output flip-flop (q[k], one clock edge later).  A
// same-cycle read of the address being written returns the old word (read first).  The W lanes sit in the same slice
// group, so the write nets are local (one RAM32M16-class memory per 2 lanes).  Nothing may rely on reset values.
module qb_lram #(parameter int W = 32, parameter int NR = 5) (
    input  logic                  clk, we,
    input  logic [3:0]            wa,
    input  logic [W-1:0]          wd,
    input  logic [NR-1:0][3:0]    ra,
    output logic [NR-1:0][W-1:0]  q
);
    (* ram_style = "distributed" *) logic [W-1:0] mem [16];
    always_ff @(posedge clk) if (we) mem[wa] <= wd;
    for (genvar k = 0; k < NR; k++) begin : g_r
`ifdef QBA2_MUT_WF
        always_ff @(posedge clk) q[k] <= we && wa == ra[k] ? wd : mem[ra[k]];    // mutant: write first
`else
        always_ff @(posedge clk) q[k] <= mem[ra[k]];
`endif
    end
endmodule

// qb_rtree: an L-stage registered distribution tree of one value (FPGA Fmax: a broadcast to N local sink groups with no
// net of fanout above F copies): stage j = 1..L holds n(j) = ceil(N / F^(L - j)) register copies (n(L) = N), copy i of
// stage j is loaded from copy i n(j-1) / n(j) of stage j - 1 (stage 0 = d) every cycle, so q[i] = d delayed by L cycles.
// The caller wires q[i] to one sink group, ordered so that the children of one stage-(L-1) copy are neighbours.  Every
// copy is a qb_rep (KEEP: synthesis does not merge the equivalent copies).
module qb_rtree #(parameter int W = 1, parameter int N = 1, parameter int F = 8, parameter int L = 1, parameter bit RST = 0,
                  parameter logic [W-1:0] RV = '0) (
    input  logic                clk, rst_n,
    input  logic [W-1:0]        d,
    output logic [N-1:0][W-1:0] q
);
    function automatic int nst(int j);
        int n = N;
        for (int k = j; k < L; k++) n = (n + F - 1) / F;
        return n;
    endfunction
    initial if (L < 1 || F < 2) $fatal(1, "qb_rtree: needs L >= 1 and F >= 2");
    logic [L:0][N-1:0][W-1:0] t;                       // t[j][i] = copy i of stage j (i < n(j)); t[0][0] = d
    assign t[0] = (N * W)'(d);
    for (genvar j = 1; j <= L; j++) begin : g_s
        for (genvar i = 0; i < N; i++) begin : g_c
            if (i < nst(j)) begin : g_r
                qb_rep #(.W(W), .N(1), .RST(RST), .RV(RV)) u_r (.clk, .rst_n, .en(1'b1),
                                                                 .d(t[j - 1][i * nst(j - 1) / nst(j)]), .q(t[j][i]));
            end else begin : g_z
                assign t[j][i] = '0;
            end
        end
    end
    assign q = t[L];
endmodule

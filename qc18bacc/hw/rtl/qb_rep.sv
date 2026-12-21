// qb_rep.sv: register helpers of the FPGA build: qb_rep (copies of a register), qb_sdp (block RAM), qb_rtree (register tree).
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

// qb_sdp: simple dual-port RAM, one clock, write port (we / wa / wd) and read port (ra, no enable) with the output
// registered twice (rq = mem[ra] two clock edges later): block RAM with the output register DOB_REG = 1 (the read data
// register of the RAM and its output register).  A same-cycle read of the address being written returns the old word
// (read first).  Nothing may rely on reset values: the array and the registers have none.
module qb_sdp #(parameter int W = 64, parameter int AW = 9) (
    input  logic          clk, we,
    input  logic [AW-1:0] wa, ra,
    input  logic [W-1:0]  wd,
    output logic [W-1:0]  rq
);
    (* ram_style = "block" *) logic [W-1:0] mem [2**AW];
    logic [W-1:0] r1, r2;
    always_ff @(posedge clk) begin
        if (we) mem[wa] <= wd;
        r1 <= mem[ra];
        r2 <= r1;
    end
    assign rq = r2;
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

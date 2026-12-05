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

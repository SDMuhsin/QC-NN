// rd_fifo: elastic valid / ready FIFO of the chip's inter-layer links (rd_chip), D entries (power of two) in a RAM of style STYLE plus an OB-entry register
// output buffer, so both sides see registered state only:
//   i_rdy = the RAM is not full (pointer compare);  o_vld = the output buffer is not empty;  o_data = its head register.
// A RAM read is issued when the RAM holds a word and the output buffer has a free slot for it counting the reads in flight (credit), with L cycles of
// read latency: L = 1 a registered read (LUTRAM + register), L = 2 a block / ultra RAM read plus its output register (DOB_REG / OREG), nothing between them.
// Full throughput (one word per cycle in and out) with OB = L + 2: a slot freed by a pop is refilled L + 2 cycles later (credit register, L read stages,
// buffer write).  lvl = words held (RAM + reads in flight + output buffer): the occupancy the chip bench
// records per link (rd_cls also gates its FC start on it; elsewhere unused and removed by synthesis).  Reset clears pointers, credits and valid bits only (control state); the RAM, the read pipeline data and the
// buffer data are not reset.
module rd_fifo #(
    parameter int    W     = 32,
    parameter int    D     = 16,
    parameter int    L     = 1,
    parameter string STYLE = "distributed",
    parameter int    AW    = (D > 1) ? $clog2(D) : 1,
    parameter int    OB    = L + 2
) (
    input  logic          clk,
    input  logic          rst_n,
    input  logic          i_vld,
    input  logic [W-1:0]  i_data,
    output logic          i_rdy,
    output logic          o_vld,
    output logic [W-1:0]  o_data,
    input  logic          o_rdy,
    output logic [AW+2:0] lvl
);
    localparam int CW = $clog2(OB + 1);
    (* ram_style = STYLE *) logic [W-1:0] mem [D];
    logic [AW:0]   wp, rp;
    logic [CW-1:0] cred, ocnt;
    logic [L-1:0]  rv;
    logic [W-1:0]  rd [L];
    logic [W-1:0]  ob [OB];
    logic [$clog2(OB)-1:0] oh, ot;

    wire [AW:0] used = wp - rp;                                    // words in the RAM (pointer difference modulo 2 D)
    wire push = i_vld && i_rdy;
    wire pop  = o_vld && o_rdy;
    wire iss  = (wp != rp) && (cred != '0);
    assign i_rdy  = used != (AW + 1)'(D);
    assign o_vld  = ocnt != '0;
    assign o_data = ob[oh];

    // RAM and read pipeline (no reset: data)
    always_ff @(posedge clk) begin
        if (push) mem[wp[AW-1:0]] <= i_data;
        if (iss)  rd[0] <= mem[rp[AW-1:0]];
        for (int k = 1; k < L; k++) rd[k] <= rd[k-1];
        if (rv[L-1]) ob[ot] <= rd[L-1];
    end
    // control
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            wp <= '0; rp <= '0; rv <= '0; cred <= CW'(OB); ocnt <= '0; oh <= '0; ot <= '0;
        end else begin
            if (push) wp <= wp + 1'b1;
            if (iss)  rp <= rp + 1'b1;
            rv   <= L'({rv, iss});
            cred <= cred - CW'(iss) + CW'(pop);
            ocnt <= ocnt + CW'(rv[L-1]) - CW'(pop);
            if (rv[L-1]) ot <= (int'(ot) == OB - 1) ? '0 : ot + 1'b1;
            if (pop)     oh <= (int'(oh) == OB - 1) ? '0 : oh + 1'b1;
        end
    end
    // occupancy (bench statistic)
    always_comb begin
        lvl = (AW + 3)'(used) + (AW + 3)'(ocnt);
        for (int k = 0; k < L; k++) lvl += (AW + 3)'(rv[k]);
    end
endmodule

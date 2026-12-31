// rd_fifo: elastic valid / ready FIFO of the chip's inter-layer links (rd_chip), D entries (power of two) in a RAM of style STYLE (rd_pkg code) plus an OB-entry register
// output buffer, so both sides see registered state only:
//   i_rdy = the RAM is not full (a flag register);  o_vld = the output buffer is not empty;  o_data = its head register.
// A RAM read is issued when the RAM holds a word and the output buffer has a free slot for it counting the reads in flight (credit), with L cycles of
// read latency: L = 1 a registered read (LUTRAM + register), L = 2 a block RAM read plus its output register (DOB_REG), L = 4 an ultra RAM read, its
// output register (OREG) and two fabric registers (rd_pkg::flat).  The flags i_rdy, `ne` (the RAM holds a word) and `cz` (credit left) are registers loaded
// with their next value (exact: the same cycles as the pointer compares), each from flags of the current state and one LUT of the handshake inputs, so
// a far producer's valid or consumer's ready meets one LUT before a register and the RAM read enable is one AND of two registers.
// Full throughput (one word per cycle in and out) with OB = L + 2: a slot freed by a pop is refilled L + 2 cycles later (credit register, L read stages,
// buffer write).  lvl = words held (RAM + reads in flight + output buffer): the occupancy the chip bench
// records per link (rd_cls also gates its FC start on it; elsewhere unused and removed by synthesis).  Reset clears pointers, credits and valid bits only (control state); the RAM, the read pipeline data and the
// buffer data are not reset.
module rd_fifo #(
    parameter int    W     = 32,
    parameter int    D     = 16,
    parameter int    L     = 1,
    parameter int    STYLE = rd_pkg::RS_DIST,     // RAM style code (rd_pkg::fstyle): distributed / block / ultra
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
    logic [AW:0]   wp, rp;
    logic [CW-1:0] cred, ocnt;
    logic [L-1:0]  rv;
    localparam int PW = $clog2(OB);
    logic [PW-1:0] oh, ot;

    // local reset: rst_n registered twice (DONT_TOUCH, no SRL: the first stage can sit between the engine's reset copy and the FIFO), so the engine
    // reset net reaches one register per FIFO; the FIFO leaves reset two cycles after its engine, long before the first word (a producer emits
    // nothing before its program is loaded)
    (* dont_touch = "true", shreg_extract = "no" *) logic rl0, rl_n;
    always_ff @(posedge clk) begin rl0 <= rst_n; rl_n <= rl0; end
    logic       ne, cz;
    wire [AW:0] used = wp - rp;                                    // words in the RAM (pointer difference modulo 2 D)
    wire [AW:0] wp_i = wp + 1'b1;                                 // next write pointer (wp and the chunk copies wa)
    wire [AW:0] rp_i = rp + 1'b1;                                 // next read pointer (rp and the chunk copies ra)
    wire push = i_vld && i_rdy;
    wire pop  = o_vld && o_rdy;
    wire iss  = ne && cz;
    // next flag values: used' = used + push - iss, cred' = cred - iss + pop, ocnt' = ocnt + rv[L-1] - pop; the compares of used / cred / ocnt
    // are on registers only.  o_vld (ocnt' != 0) is such a flag too, so the consumer sees a register
    wire u_nf  = used != (AW + 1)'(D), u_nf1 = used != (AW + 1)'(D - 1), u_n1 = used != (AW + 1)'(1);
    wire c_n1  = cred != CW'(1);
    wire rdy_n = push ? (iss ? u_nf : u_nf1) : (iss || u_nf);
    wire ne_n  = push ? (iss ? ne : 1'b1) : (iss ? u_n1 : ne);
    wire cz_n  = pop ? (iss ? cz : 1'b1) : (iss ? c_n1 : cz);
    wire ov_n  = rv[L-1] || (pop ? ocnt != CW'(1) : o_vld);

    // RAM (one declaration per style, each with a literal ram_style) and its read register r0; then L - 1 more read stages (no reset: data)
    logic [W-1:0] r0, rl;
    if (STYLE == rd_pkg::RS_BLOCK) begin : g_block
        (* ram_style = "block" *) logic [W-1:0] mem [D];
        always_ff @(posedge clk) begin
            if (push) mem[wp[AW-1:0]] <= i_data;
            if (iss)  r0 <= mem[rp[AW-1:0]];
        end
    end else if (STYLE == rd_pkg::RS_ULTRA) begin : g_ultra
        (* ram_style = "ultra" *) logic [W-1:0] mem [D];
        always_ff @(posedge clk) begin
            if (push) mem[wp[AW-1:0]] <= i_data;
            if (iss)  r0 <= mem[rp[AW-1:0]];
        end
    end else begin : g_dist
        // the read address reaches one LUT per data bit: a wide word is stored as chunks of RCH bits, each chunk RAM read with its own
        // DONT_TOUCH copy (ra) of rp[AW-1:0] (RCH a multiple of the 14 / 7 bits of one LUTRAM slice at depth 32 / 64: no extra slices; 28 b = 2 / 4
        // slices, so a copy reaches a few slices next to each other) and reset by its own DONT_TOUCH register (rh: active high, no inverter, released
        // one cycle after rl_n, before the first possible read), so the engine reset net does not reach every copy.  The write side likewise: each
        // chunk is written at its own DONT_TOUCH copy (wa) of wp[AW-1:0] with its own write strobe i_vld && wr, wr a DONT_TOUCH copy of i_rdy
        // (loaded exactly as wp / i_rdy: same reset, enable and next value; ra likewise takes rp's next value: flip-flops only, no counter per copy),
        // so the strobe is one LUT per chunk next to it, not one LUT driving every LUTRAM write enable of the word
        localparam int RCH = 28;
        localparam int NRA = (W + RCH - 1) / RCH;
        if (NRA == 1) begin : g_r1
            (* ram_style = "distributed" *) logic [W-1:0] mem [D];
            always_ff @(posedge clk) begin
                if (push) mem[wp[AW-1:0]] <= i_data;
                if (iss)  r0 <= mem[rp[AW-1:0]];
            end
        end else begin : g_rn
            for (genvar k = 0; k < NRA; k++) begin : g_k
                localparam int LO = k * RCH;
                localparam int CK = (W - LO < RCH) ? W - LO : RCH;
                (* ram_style = "distributed" *) logic [CK-1:0] mem [D];
                (* dont_touch = "true" *) logic [AW-1:0] ra, wa;
                (* dont_touch = "true" *) logic          rh, wr;
                logic [CK-1:0] q;
                wire           we = i_vld && wr;
                always_ff @(posedge clk) begin
                    rh <= !rl_n;
                    if (rh)       ra <= '0;
                    else if (iss) ra <= rp_i[AW-1:0];
                    if (!rl_n) begin
                        wa <= '0; wr <= 1'b1;
                    end else begin
                        if (push) wa <= wp_i[AW-1:0];
                        wr <= rdy_n;
                    end
                    if (we)  mem[wa] <= i_data[LO +: CK];
                    if (iss) q <= mem[ra];
                end
                assign r0[LO +: CK] = q;
            end
        end
    end
    if (L == 1) begin : g_l1
        assign rl = r0;
    end else begin : g_ln
        (* shreg_extract = "no" *) logic [L-2:0][W-1:0] rd;   // packed flip-flops, never an SRL (the first can be the OREG of an ultra RAM, the next sit next to it)
        always_ff @(posedge clk) begin
            rd[0] <= r0;
            for (int k = 1; k < L - 1; k++) rd[k] <= rd[k-1];
        end
        assign rl = rd[L-2];
    end
    // output buffer (OB entries, a small LUTRAM): written by rv[L-1] at the tail ot, read at the head oh.  A buffer wider than OCH bits is stored as
    // chunks of OCH bits (one LUTRAM slice), each written and read with its own DONT_TOUCH copies of the strobe and both pointers (wv, wt, hd),
    // loaded exactly as rv[L-1], ot and oh (same reset, enables and next values, so the next-value logic is shared: flip-flops only), so no
    // register drives every bit and the head copy reaches one slice
    localparam int OCH = 14;
    localparam int NOC = (W + OCH - 1) / OCH;
    wire          wv_d = (L == 1) ? iss : rv[(L > 1) ? L - 2 : 0];       // next rv[L-1] out of reset
    wire [PW-1:0] ot_i = (int'(ot) == OB - 1) ? '0 : ot + 1'b1;
    wire [PW-1:0] oh_i = (int'(oh) == OB - 1) ? '0 : oh + 1'b1;
    if (NOC == 1) begin : g_ob1
        logic [W-1:0] ob [OB];
        always_ff @(posedge clk) if (rv[L-1]) ob[ot] <= rl;
        assign o_data = ob[oh];
    end else begin : g_obn
        for (genvar k = 0; k < NOC; k++) begin : g_k
            localparam int LO = k * OCH;
            localparam int CK = (W - LO < OCH) ? W - LO : OCH;
            (* ram_style = "distributed" *) logic [CK-1:0] ob [OB];
            (* dont_touch = "true" *) logic          wv;
            (* dont_touch = "true" *) logic [PW-1:0] wt, hd;
            always_ff @(posedge clk) begin
                if (!rl_n) begin
                    wv <= 1'b0; wt <= '0; hd <= '0;
                end else begin
                    wv <= wv_d;
                    if (rv[L-1]) wt <= ot_i;
                    if (pop)     hd <= oh_i;
                end
                if (wv) ob[wt] <= rl[LO +: CK];
            end
            assign o_data[LO +: CK] = ob[hd];
        end
    end
    // control
    always_ff @(posedge clk) begin
        if (!rl_n) begin
            wp <= '0; rp <= '0; rv <= '0; cred <= CW'(OB); ocnt <= '0; oh <= '0; ot <= '0; i_rdy <= 1'b1; ne <= 1'b0; cz <= 1'b1; o_vld <= 1'b0;
        end else begin
            if (rv[L-1]) ot <= ot_i;
            if (pop)     oh <= oh_i;
            i_rdy <= rdy_n;
            ne    <= ne_n;
            cz    <= cz_n;
            o_vld <= ov_n;
            if (push) wp <= wp_i;
            if (iss)  rp <= rp_i;
            rv   <= L'({rv, iss});
            cred <= cred - CW'(iss) + CW'(pop);
            ocnt <= ocnt + CW'(rv[L-1]) - CW'(pop);
        end
    end
    // occupancy (bench statistic)
    always_comb begin
        lvl = (AW + 3)'(used) + (AW + 3)'(ocnt);
        for (int k = 0; k < L; k++) lvl += (AW + 3)'(rv[k]);
    end
endmodule

// eng_col: result collector of the layer engine.  Takes the raw group sums (8 lanes x ACC_W b) of every PE of the lpe_i8_chain (o_vld / o_seg /
// o_sum, group = gbase of the PE + segment index), buffers them and writes them one per cycle into a banked pixel RAM (bank = pixel number mod NBK)
// that the requant lanes read.
//   per PE   : DH entries in registers (no write mux: an entry loads only from the PE), a FIFO in arrival order.  Slots are handed out by credit: a PE
//              issues the last item of a group only while `room[p]` is high (free[p] != 0) and `resv[p]` takes the slot, the arbiter's pop gives it back.
//              So at most DH groups of a PE are on their way to or in the buffer, an arriving group always finds an entry, whatever the PE count or the
//              burst of finished groups: the arbiter writes one group per cycle, a PE that finishes groups faster simply idles (back-pressure into
//              the PE chain).  An arrival at a full buffer cannot happen; it is checked (`err`, sticky, and a fatal assertion in simulation).
//   arbiter  : lowest PE index with a non-empty buffer (carry-chain lowest-set-bit), registered one-hot select -> its copies per PE group -> AND-OR of the entries per PE group -> OR of the
//              groups -> RAM write: 5 cycles, one group per cycle.
//   banks    : NBK pixel banks used round robin (3 cost no more block RAM than 2: the RAM is 3 wide x 512 deep, a bank is NG deep).  `full[b]` = all NG groups of the pixel in bank b are written (set at the RAM write, cleared by the lane stage when it has issued the last
//              read of the pixel).  `busy[b]` = bank b is assigned to a started pixel until the lane stage is done with it: the sequencer starts the
//              next pixel only when its bank is not busy (nb_free), so a PE never writes a bank that is still read.
module eng_col #(
    parameter int NPE   = 5,
    parameter int NG    = 64,
    parameter int ACC_W = 19,
    parameter int PAW   = 6,
    parameter int DH    = 2,
    parameter int NBK   = 2,
    parameter int GW    = $clog2(NG),
    parameter int SW    = 8 * ACC_W,
    parameter int EW    = (DH > 1) ? $clog2(DH) : 1,
    parameter int CW    = $clog2(DH + 1),
    parameter int BW    = (NBK > 1) ? $clog2(NBK) : 1
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic                o_vld     [NPE],
    input  logic [PAW-1:0]      o_seg     [NPE],
    input  logic [SW-1:0]       o_sum     [NPE],
    input  logic [5:0]          cfg_gbase [NPE],
    input  logic [5:0]          cfg_nout  [NPE],
    output logic                room      [NPE],
    input  logic                resv      [NPE],
    input  logic                acc_start,
    output logic                nb_free,
    input  logic                lane_done,
    input  logic [BW-1:0]       lane_bank,
    output logic [NBK-1:0]      full,
    input  logic [GW+BW-1:0]    rd_addr,
    output logic [SW-1:0]       rd_q,
    output logic                err
);
    logic [SW-1:0]  es [NPE][DH];
    logic [GW-1:0]  eg [NPE][DH];
    logic [BW-1:0]  eb [NPE][DH];
    logic [EW-1:0]  wp [NPE], rp [NPE];
    logic [BW-1:0]  pbank [NPE];
    logic [CW-1:0]  cnt [NPE], free [NPE];
    logic [5:0]     oc [NPE];
    logic [NPE-1:0] ne, g1;
    logic [DH-1:0]  sel_q [NPE];
    logic           pop [NPE];

    always_comb begin
        for (int p = 0; p < NPE; p++) begin
            ne[p]   = (cnt[p] != '0);
            room[p] = (free[p] != '0);
        end
        g1 = ne & (~ne + 1'b1);
        for (int p = 0; p < NPE; p++) pop[p] = g1[p];
    end

    // entry sums: written one cycle after o_vld from a registered copy of the PE's sum (isum), by write strobes registered per entry and per lane
    // (iwe: DONT_TOUCH, ACC_W loads each, next to the entry); the arbiter reads an entry three cycles after o_vld at the earliest (cnt -> pop -> sel_q -> sql),
    // so the later write is never missed.  Group and bank tags are written at o_vld (few bits).
    logic [SW-1:0]  isum [NPE];
    for (genvar p = 0; p < NPE; p++) begin : g_in
        (* dont_touch = "true" *) logic [7:0] iwe [DH];
        always_ff @(posedge clk) begin
            isum[p] <= o_sum[p];
            for (int e = 0; e < DH; e++) iwe[e] <= {8{rst_n && o_vld[p] && int'(wp[p]) == e}};
            for (int e = 0; e < DH; e++)
                for (int i = 0; i < 8; i++)
                    if (iwe[e][i]) es[p][e][ACC_W*i +: ACC_W] <= isum[p][ACC_W*i +: ACC_W];
        end
    end

    always_ff @(posedge clk) begin
        for (int p = 0; p < NPE; p++) begin
            if (o_vld[p]) begin
                eg[p][wp[p]] <= GW'(cfg_gbase[p]) + GW'(o_seg[p]);
                eb[p][wp[p]] <= pbank[p];
            end
            if (!rst_n) begin
                wp[p] <= '0; rp[p] <= '0; pbank[p] <= '0; cnt[p] <= '0; free[p] <= CW'(DH); oc[p] <= '0; sel_q[p] <= '0;
            end else begin
                if (o_vld[p]) begin
                    wp[p] <= (int'(wp[p]) == DH - 1) ? '0 : wp[p] + 1'b1;
                    if (oc[p] == cfg_nout[p] - 6'd1) begin oc[p] <= '0; pbank[p] <= (int'(pbank[p]) == NBK - 1) ? '0 : pbank[p] + 1'b1; end
                    else oc[p] <= oc[p] + 6'd1;
                end
                if (pop[p]) rp[p] <= (int'(rp[p]) == DH - 1) ? '0 : rp[p] + 1'b1;
                cnt[p]  <= cnt[p] + CW'(o_vld[p]) - CW'(pop[p]);
                free[p] <= free[p] + CW'(pop[p]) - CW'(resv[p]);
                for (int e = 0; e < DH; e++) sel_q[p][e] <= g1[p] && (int'(rp[p]) == e);
            end
        end
    end

    // stage 2: the entry select of the pop (sel_q, next to the arbiter) copied to the PE groups: one DONT_TOUCH copy per lane for the sums (sql:
    // ACC_W AND-OR inputs each) and one per group for the tags (sqt), so the arbiter's lowest-set-bit chain ends in a register next to it and the
    // hop to the entries is register to register; stage 3: AND-OR of the selected entry inside each group of GP PEs (GP DH <= 6 entries: one or two
    // LUT levels next to the entries), registered; stage 4: OR of the group words, registered; stage 5: RAM write.  An entry is read two cycles
    // after its pop; its slot (credit returned at the pop) is written again only after the PE has issued and finished a new group.
    localparam int GP  = (DH >= 6) ? 1 : 6 / DH;
    localparam int NGP = (NPE + GP - 1) / GP;
    logic [SW-1:0] gs [NGP];
    logic [GW-1:0] gg [NGP];
    logic [BW-1:0] gb [NGP];
    logic          gv [NGP];
    for (genvar k = 0; k < NGP; k++) begin : g_grp
        localparam int P0 = k * GP, P1 = (P0 + GP > NPE) ? NPE : P0 + GP;
        (* dont_touch = "true" *) logic [7:0] sql [P1 - P0][DH];
        logic [DH-1:0] sqt [P1 - P0];
        always_ff @(posedge clk) begin
            for (int p = P0; p < P1; p++) begin
                for (int e = 0; e < DH; e++) sql[p - P0][e] <= {8{rst_n && sel_q[p][e]}};
                sqt[p - P0] <= rst_n ? sel_q[p] : '0;
            end
        end
        always_ff @(posedge clk) begin
            logic [SW-1:0] a;
            logic [GW-1:0] ag;
            logic [BW-1:0] ab;
            logic          av;
            a = '0; ag = '0; ab = '0; av = 1'b0;
            for (int p = P0; p < P1; p++)
                for (int e = 0; e < DH; e++) begin
                    for (int i = 0; i < 8; i++) a[ACC_W*i +: ACC_W] |= {ACC_W{sql[p - P0][e][i]}} & es[p][e][ACC_W*i +: ACC_W];
                    ag |= {GW{sqt[p - P0][e]}} & eg[p][e];
                    ab |= {BW{sqt[p - P0][e]}} & eb[p][e];
                    av |= sqt[p - P0][e];
                end
            gs[k] <= a; gg[k] <= ag; gb[k] <= ab; gv[k] <= rst_n && av;
        end
    end
    logic [SW-1:0] cws;
    logic [GW-1:0] cgg;
    logic [BW-1:0] cgb;
    logic          cwv;
    always_ff @(posedge clk) begin
        logic [SW-1:0] a;
        logic [GW-1:0] ag;
        logic [BW-1:0] ab;
        logic          av;
        a = '0; ag = '0; ab = '0; av = 1'b0;
        for (int k = 0; k < NGP; k++) begin
            a |= gs[k]; ag |= gg[k]; ab |= gb[k]; av |= gv[k];
        end
        cws <= a; cgg <= ag; cgb <= ab; cwv <= rst_n && av;
    end

    (* ram_style = "block" *) logic [SW-1:0] mem [0:(1 << BW) * NG - 1];
    logic [SW-1:0] mem_q;
    always_ff @(posedge clk) begin
        if (cwv) mem[{cgb, cgg}] <= cws;
        mem_q <= mem[rd_addr];
        rd_q  <= mem_q;                                  // block RAM output register: the word of rd_addr is on rd_q two cycles later
    end

    // err: the per-PE invariant terms registered, then the sticky OR
    logic [NPE-1:0] et;
    always_ff @(posedge clk)
        for (int p = 0; p < NPE; p++) et[p] <= rst_n && ((o_vld[p] && int'(cnt[p]) == DH) || (resv[p] && !room[p]));
    logic [GW-1:0] wc [NBK];
    logic [NBK-1:0] busy;
    logic [BW-1:0] nb;
    assign nb_free = !busy[nb];
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            for (int b = 0; b < NBK; b++) wc[b] <= '0;
            full <= '0; busy <= '0; nb <= '0; err <= 1'b0;
        end else begin
            if (cwv) begin
                wc[cgb] <= (int'(wc[cgb]) == NG - 1) ? '0 : wc[cgb] + 1'b1;
                if (int'(wc[cgb]) == NG - 1) full[cgb] <= 1'b1;
            end
            if (lane_done) begin full[lane_bank] <= 1'b0; busy[lane_bank] <= 1'b0; end
            if (acc_start) begin busy[nb] <= 1'b1; nb <= (int'(nb) == NBK - 1) ? '0 : nb + 1'b1; end
            if (et != '0) err <= 1'b1;
        end
    end

`ifndef SYNTHESIS
    always @(posedge clk) if (rst_n) begin
        for (int p = 0; p < NPE; p++) begin
            if (o_vld[p] && int'(cnt[p]) == DH) $fatal(1, "eng_col: PE %0d produced a group with its buffer full (credit broken)", p);
            if (resv[p] && !room[p])            $fatal(1, "eng_col: PE %0d took a group slot without room", p);
        end
    end
`endif
endmodule

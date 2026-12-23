// eng_col: result collector of the layer engine.  Takes the raw group sums (8 lanes x ACC_W b) of every PE of the lpe_i8_chain (o_vld / o_seg /
// o_sum, group = gbase of the PE + segment index), buffers them and writes them one per cycle into a double-buffered pixel RAM (bank = pixel parity)
// that the requant lanes read.
//   per PE   : DH = 2 entries in registers (no write mux: an entry loads only from the PE).  Entry full when written again = `err` (sticky): a PE
//              produced a third group before the first was taken; see the header of eng_i8 for the condition.
//   arbiter  : lowest PE index with a non-empty buffer (carry-chain lowest-set-bit), registered one-hot select -> AND-OR of the entries -> RAM write:
//              3 cycles, one group per cycle.
//   banks    : `full[b]` = all NG groups of the pixel in bank b are written (set at the RAM write, cleared by the lane stage when it has issued the last
//              read of the pixel).  `busy[b]` = bank b is assigned to a started pixel until the lane stage is done with it: the sequencer starts the
//              next pixel only when its bank is not busy (nb_free), so a PE never writes a bank that is still read.
module eng_col #(
    parameter int NPE   = 5,
    parameter int NG    = 64,
    parameter int ACC_W = 19,
    parameter int PAW   = 6,
    parameter int GW    = $clog2(NG),
    parameter int SW    = 8 * ACC_W
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic                o_vld     [NPE],
    input  logic [PAW-1:0]      o_seg     [NPE],
    input  logic [SW-1:0]       o_sum     [NPE],
    input  logic [5:0]          cfg_gbase [NPE],
    input  logic [5:0]          cfg_nout  [NPE],
    input  logic                acc_start,
    output logic                nb_free,
    input  logic                lane_done,
    input  logic                lane_bank,
    output logic [1:0]          full,
    input  logic [GW:0]         rd_addr,
    output logic [SW-1:0]       rd_q,
    output logic                err
);
    localparam int DH = 2;
    logic [SW-1:0]  es [NPE][DH];
    logic [GW-1:0]  eg [NPE][DH];
    logic           eb [NPE][DH];
    logic           wp [NPE], rp [NPE], pbank [NPE];
    logic [1:0]     cnt [NPE];
    logic [5:0]     oc [NPE];
    logic [NPE-1:0] ne, g1;
    logic [DH-1:0]  sel_q [NPE];
    logic           pop [NPE];

    always_comb begin
        for (int p = 0; p < NPE; p++) ne[p] = (cnt[p] != 2'd0);
        g1 = ne & (~ne + 1'b1);
        for (int p = 0; p < NPE; p++) pop[p] = g1[p];
    end

    always_ff @(posedge clk) begin
        for (int p = 0; p < NPE; p++) begin
            if (o_vld[p]) begin
                es[p][wp[p]] <= o_sum[p];
                eg[p][wp[p]] <= GW'(cfg_gbase[p]) + GW'(o_seg[p]);
                eb[p][wp[p]] <= pbank[p];
            end
            if (!rst_n) begin
                wp[p] <= 1'b0; rp[p] <= 1'b0; pbank[p] <= 1'b0; cnt[p] <= 2'd0; oc[p] <= '0; sel_q[p] <= '0;
            end else begin
                if (o_vld[p]) begin
                    wp[p] <= ~wp[p];
                    if (oc[p] == cfg_nout[p] - 6'd1) begin oc[p] <= '0; pbank[p] <= ~pbank[p]; end
                    else oc[p] <= oc[p] + 6'd1;
                end
                if (pop[p]) rp[p] <= ~rp[p];
                cnt[p] <= cnt[p] + 2'(o_vld[p]) - 2'(pop[p]);
                for (int e = 0; e < DH; e++) sel_q[p][e] <= g1[p] && (int'(rp[p]) == e);
            end
        end
    end

    // stage 2: AND-OR of the selected entry; stage 3: RAM write
    logic [SW-1:0] cws;
    logic [GW-1:0] cgg;
    logic          cgb, cwv;
    always_ff @(posedge clk) begin
        logic [SW-1:0] a;
        logic [GW-1:0] ag;
        logic          ab, av;
        a = '0; ag = '0; ab = 1'b0; av = 1'b0;
        for (int p = 0; p < NPE; p++)
            for (int e = 0; e < DH; e++) begin
                a  |= {SW{sel_q[p][e]}} & es[p][e];
                ag |= {GW{sel_q[p][e]}} & eg[p][e];
                ab |= sel_q[p][e] & eb[p][e];
                av |= sel_q[p][e];
            end
        cws <= a; cgg <= ag; cgb <= ab; cwv <= rst_n && av;
    end

    (* ram_style = "block" *) logic [SW-1:0] mem [0:2*NG-1];
    always_ff @(posedge clk) begin
        if (cwv) mem[{cgb, cgg}] <= cws;
        rd_q <= mem[rd_addr];
    end

    logic [GW-1:0] wc [2];
    logic [1:0]    busy;
    logic          nb;
    assign nb_free = !busy[nb];
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            wc[0] <= '0; wc[1] <= '0; full <= 2'b00; busy <= 2'b00; nb <= 1'b0; err <= 1'b0;
        end else begin
            if (cwv) begin
                wc[cgb] <= (int'(wc[cgb]) == NG - 1) ? '0 : wc[cgb] + 1'b1;
                if (int'(wc[cgb]) == NG - 1) full[cgb] <= 1'b1;
            end
            if (lane_done) begin full[lane_bank] <= 1'b0; busy[lane_bank] <= 1'b0; end
            if (acc_start) begin busy[nb] <= 1'b1; nb <= ~nb; end
            for (int p = 0; p < NPE; p++) if (o_vld[p] && cnt[p] == 2'(DH)) err <= 1'b1;
        end
    end
endmodule

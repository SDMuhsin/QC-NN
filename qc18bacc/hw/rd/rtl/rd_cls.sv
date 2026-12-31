// rd_cls: classifier engine of the rate-matched layer pipeline (rd_chip): the group stream of the last pass (b7.c2 sum y, 8 channels x 17 b per word, pixel
// raster order, groups ascending, NPX pixels x NC / 8 groups per image) -> global pool -> int8 FC -> the logit stream.  Exact integer semantics of the golden
// head (dataflow.head):
//   pq[c]  = lane_w(sum over the NPX pixels of relu(y[px, c]), pool_m0, pool_sh, u8)   (one wide lane rqw_lane, omode 0: clamp [0, 127])
//   lg[j]  = sum_c pq[c] W8[j, c] + fbq[j]                                              (int32; the per-class fp64 scale fscale is outside the integer datapath)
// Pool: per group a LUTRAM accumulator row (8 x 20 b) is read, added and written per word; the last pixel's sums go to a hold RAM that the lane converts
// one channel per cycle (NC cycles per image) into one of two pq banks (32 LUTRAMs, channel c in RAM c mod 32 at {bank, c / 32}).
// FC: NMAC = 32 int8 MACs per cycle, one weight row (32 x 8 b) per cycle from the weight RAM (ultra RAM, row j NM + k = W8[j, 32 k .. 32 k + 31]),
// NM = NC / 32 rows per class; the bank of pq is free again after its last class.  Logit stream lo: {last, class[6:0], lg[31:0]}, valid / ready, from an
// output FIFO, then a registered output slice; the FC starts an image only when the FIFO has room for all NCLS logits.
// Program (pg, 32 b beats, then `run`): pool m0, pool sh - 1, the NCLS NM weight rows (8 beats each, little endian), the NCLS biases.
// Reset: counters, flags, valid bits only.
module rd_cls #(
    parameter int NPX  = 16,
    parameter int NC   = 512,
    parameter int NCLS = 100,
    parameter int RW   = 17,
    parameter int DO   = 128
) (
    input  logic            clk,
    input  logic            rst_n,
    input  logic            pg_vld,
    input  logic [31:0]     pg_data,
    output logic            pg_rdy,
    output logic            run,
    input  logic            in_vld,
    input  logic [8*RW-1:0] in_data,
    output logic            in_rdy,
    output logic            lo_vld,
    output logic [39:0]     lo_data,
    input  logic            lo_rdy
);
    localparam int NG  = NC / 8;
    localparam int GW  = $clog2(NG);
    localparam int PXW = $clog2(NPX);
    localparam int NM  = NC / 32;
    localparam int MW  = $clog2(NM);
    localparam int NR  = NCLS * NM;
    localparam int RAW = $clog2(NR);
    localparam int JW  = $clog2(NCLS);
    localparam int NPG = 2 + 8 * NR + NCLS;
    localparam int SW  = 20;

    // ---------------------------------------------------------------- program
    logic [30:0]  m0;
    logic [5:0]   kk;
    logic [$clog2(NPG):0] pc;
    logic [2:0]   wb;
    logic [255:0] wrow;
    logic [RAW-1:0] wa;
    logic         wwe;
    logic [JW-1:0] ba;
    (* ram_style = "ultra" *) logic [255:0] wmem [NR];
    (* ram_style = "distributed" *) logic [31:0] bmem [NCLS];
    // pg_rdy: a register that falls in the cycle the last program beat is accepted (na counts accepted beats), so no beat after the program is taken
    logic [$clog2(NPG):0] na;
    always_ff @(posedge clk) begin
        if (!rst_n) begin na <= '0; pg_rdy <= 1'b1; end
        else if (pg_vld && pg_rdy) begin
            na <= na + 1'b1;
            if (na == NPG - 1) pg_rdy <= 1'b0;
        end
    end
    // an accepted beat is registered first (pacc, pdat): the beat FIFO of rd_pgd then drives one register, not the enables of the weight row, the
    // lane parameters and the bias RAM (load time only); the weight row shift register takes its enable from DONT_TOUCH copies of pacc, one per
    // 32-b beat slot (pacw: 32 loads each instead of 256 on one register)
    logic        pacc;
    logic [31:0] pdat;
    (* dont_touch = "true" *) logic [7:0] pacw;
    always_ff @(posedge clk) begin
        pacc <= rst_n && pg_vld && pg_rdy;
        pacw <= {8{rst_n && pg_vld && pg_rdy}};
        pdat <= pg_data;
    end
    always_ff @(posedge clk) begin
        if (pacc && pc == '0) m0 <= pdat[30:0];
        if (pacc && pc == 1)  kk <= pdat[5:0];
        for (int b = 0; b < 8; b++) if (pacw[b]) wrow[32 * b +: 32] <= (b == 7) ? pdat : wrow[32 * (b + 1) +: 32];
        if (wwe) wmem[wa] <= wrow;
        if (pacc && pc >= 2 + 8 * NR) bmem[ba] <= pdat;
    end
    always_ff @(posedge clk) begin
        if (!rst_n) begin pc <= '0; wb <= '0; wa <= '0; wwe <= 1'b0; ba <= '0; run <= 1'b0; end
        else begin
            wwe <= pacc && pc >= 2 && pc < 2 + 8 * NR && wb == 3'd7;
            if (wwe) wa <= wa + 1'b1;
            if (pacc) begin
                pc <= pc + 1'b1;
                if (pc >= 2 && pc < 2 + 8 * NR) wb <= wb + 3'd1;
                if (pc >= 2 + 8 * NR) ba <= ba + 1'b1;
                if (pc == NPG - 1) run <= 1'b1;
            end
        end
    end

    // ---------------------------------------------------------------- pool: accumulator rows, hold RAM of the last pixel (per channel, g_ch below)
    logic [GW-1:0]  gi;
    logic [PXW-1:0] pxi;
    logic           cv_busy;                       // the lane is converting the hold RAM
    logic [8*SW-1:0] sum;
    assign in_rdy = run && !(pxi == PXW'(NPX - 1) && cv_busy);
    wire  iacc = in_vld && in_rdy;
    // two stages per word: (1) the accumulator row of group gi read into a register with the word and its flags, (2) add and write back (and the hold
    // row of the last pixel).  The next read of the same row comes NG >= 2 words later, after its write.
    if (NG < 2) begin : g_ng_chk
        $error("rd_cls: the two-stage pool needs NG >= 2 groups");
    end
    logic            a_v, a_first, a_last, a_end;
    logic [GW-1:0]   a_g;
    logic [8*RW-1:0] a_d;
    logic [8*SW-1:0] a_r;
    always_ff @(posedge clk) begin
        a_v     <= rst_n && iacc;
        a_first <= pxi == '0;
        a_last  <= pxi == PXW'(NPX - 1);
        a_end   <= pxi == PXW'(NPX - 1) && gi == GW'(NG - 1);
        a_g     <= gi;
        a_d     <= in_data;
    end
    always_comb
        for (int i = 0; i < 8; i++) begin
            logic signed [RW-1:0] v;
            v = a_d[RW * i +: RW];
            sum[SW * i +: SW] = (a_first ? SW'(0) : a_r[SW * i +: SW]) + (v[RW-1] ? SW'(0) : SW'(v));
        end
    logic          cv_go;
    logic [GW+2:0] cc;                             // channel being converted
    always_ff @(posedge clk) begin
        if (!rst_n) begin gi <= '0; pxi <= '0; cv_go <= 1'b0; end
        else begin
            cv_go <= a_v && a_end;
            if (iacc) begin
                gi <= gi + 1'b1;
                if (gi == GW'(NG - 1)) pxi <= pxi + 1'b1;
            end
        end
    end

    // ---------------------------------------------------------------- pool requant lane -> pq banks
    logic          pfull [2];                      // bank holds a complete pq of an image not yet consumed by the FC
    logic          cb, fb;                         // bank the lane writes, bank the FC reads

    wire           cv_v = cv_busy && !pfull[cb];
    always_ff @(posedge clk) begin
        if (!rst_n) begin cv_busy <= 1'b0; cc <= '0; end
        else begin
            if (cv_go) cv_busy <= 1'b1;
            if (cv_v) begin
                cc <= cc + 1'b1;
                if (cc == (GW + 3)'(NC - 1)) cv_busy <= 1'b0;
            end
        end
    end
    // pool RAMs, one accumulator row RAM (pm) and one hold RAM (hm) of SW b per channel i, each read at its own DONT_TOUCH copies of the read
    // addresses (gr: gi; hr: the group of cc), loaded exactly as gi / cc (same reset, enable and next value: flip-flops only), so no register
    // drives the read ports of all 8 SW LUTRAM bits; the writes share a_g
    logic [8*SW-1:0] hrow;
    for (genvar i = 0; i < 8; i++) begin : g_ch
        (* ram_style = "distributed" *) logic [SW-1:0] pm [NG];
        (* ram_style = "distributed" *) logic [SW-1:0] hm [NG];
        (* dont_touch = "true" *) logic [GW-1:0] gr, hr;
        always_ff @(posedge clk) begin
            if (!rst_n) begin
                gr <= '0; hr <= '0;
            end else begin
                if (iacc) gr <= gi + 1'b1;
                if (cv_v) hr <= GW'((cc + 1'b1) >> 3);
            end
            a_r[SW * i +: SW] <= pm[gr];
            if (a_v) pm[a_g] <= sum[SW * i +: SW];
            if (a_v && a_last) hm[a_g] <= sum[SW * i +: SW];
        end
        assign hrow[SW * i +: SW] = hm[hr];
    end
    // lane input register: the hold row read and the channel select of cc land in a register before the lane (its DSP A input), with the
    // channel and bank tags (qc, qb) of that cycle
    logic            av, ab;
    logic [SW-1:0]   aa;
    logic [GW+2:0]   ac;
    always_ff @(posedge clk) begin
        av <= rst_n && cv_v;
        aa <= hrow[SW * cc[2:0] +: SW];
        ac <= cc;
        ab <= cb;
    end
    logic                     qv;
    logic signed [18:0]       qy;
    logic [GW+2:0]            qc [rqw_pkg::RQW_LAT + 1];
    logic                     qb [rqw_pkg::RQW_LAT + 1];
    assign qc[0] = ac;
    assign qb[0] = ab;
    for (genvar k = 0; k < rqw_pkg::RQW_LAT; k++) begin : g_qc
        always_ff @(posedge clk) begin qc[k + 1] <= qc[k]; qb[k + 1] <= qb[k]; end
    end
    rqw_lane #(.AW(SW + 1)) u_lane (.clk, .rst_n, .vld(av), .acc((SW + 1)'(aa)), .sgn(1'b0), .bias(20'sd0), .m(m0), .k(kk),
                                    .omode(2'd0), .r(19'sd0), .t(21'sd0), .vld_o(qv), .y_o(qy), .b_o());
    wire [GW+2:0] qcc = qc[rqw_pkg::RQW_LAT];
    wire          qbb = qb[rqw_pkg::RQW_LAT];
    logic [6:0]   x2 [32];                          // pq chunk read by the FC (one 7-b column RAM per MAC), cycle 2
    logic [MW-1:0] fk;                              // FC row within the class: chunk index
    localparam int NPA = 4;                         // read address copies (cycle 1), one per 8 column RAMs
    logic [MW:0]  pa [NPA];
    eng_bcast #(.W(MW + 1), .NC(NPA), .ST(1)) u_bc_pa (.clk, .d({fb, fk}), .q(pa));
    // write side: the lane result {valid, bank, channel, value} registered once per group of 32 / NPA column RAMs (one copy next to its RAMs); the
    // write lands one cycle after qv, two cycles before the FC can read the bank (pfull, then f_run, then the read address pa)
    localparam int QWW = 1 + 1 + GW + 3 + 7;
    logic [QWW-1:0] qw [NPA];
    eng_bcast #(.W(QWW), .NC(NPA), .ST(1)) u_bc_qw (.clk, .d({qv, qbb, qcc, qy[6:0]}), .q(qw));
    for (genvar n = 0; n < 32; n++) begin : g_pq
        (* ram_style = "distributed" *) logic [6:0] pq [2 * NM];
        wire           wv = qw[n / (32 / NPA)][QWW-1];
        wire           wb = qw[n / (32 / NPA)][QWW-2];
        wire [GW+2:0]  wc = qw[n / (32 / NPA)][7 +: GW + 3];
        wire [6:0]     wy = qw[n / (32 / NPA)][6:0];
        always_ff @(posedge clk) begin
            if (wv && wc[4:0] == 5'(n)) pq[{wb, wc[GW+2:5]}] <= wy;
            x2[n] <= pq[pa[n / (32 / NPA)]];
        end
    end

    // ---------------------------------------------------------------- FC sequencer: row j NM + k per cycle
    // The FC starts an image only when the logit FIFO has room for its NCLS logits plus every logit still in the pipeline: a row issued in cycle t
    // reaches the FIFO (lo_v) in t + FL + 1 and its occupancy (olvl_w) in t + FL + 2, so at most FL + 1 logits are not yet counted (OFM = FL + 2).
    localparam int FL  = 10;                        // f[FL]: ps valid (pipeline below)
    localparam int OFM = FL + 2;
    logic           f_run;
    logic [JW-1:0]  fj;
    logic [RAW-1:0] fa;
    wire  [$clog2(DO)+2:0] olvl_w;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            f_run <= 1'b0; fj <= '0; fk <= '0; fa <= '0; cb <= 1'b0; fb <= 1'b0; pfull[0] <= 1'b0; pfull[1] <= 1'b0;
        end else begin
            if (qv && qcc == (GW + 3)'(NC - 1)) begin pfull[qbb] <= 1'b1; cb <= !cb; end
            if (!f_run && pfull[fb] && olvl_w <= ($clog2(DO) + 3)'(DO - NCLS - OFM)) begin f_run <= 1'b1; fj <= '0; fk <= '0; fa <= '0; end
            if (f_run) begin
                fa <= fa + 1'b1;
                fk <= fk + 1'b1;
                if (fk == MW'(NM - 1)) begin
                    fk <= '0;
                    fj <= fj + 1'b1;
                    if (fj == JW'(NCLS - 1)) begin f_run <= 1'b0; pfull[fb] <= 1'b0; fb <= !fb; end
                end
            end
        end
    end
    // pipeline: cycle 0 address (fa, fk, fj), 1 RAM / pq read address copies (pa), 2 RAM output register (weights w2) / pq column (x2), 3 fabric
    // registers of both (w3, x3: DONT_TOUCH, so they stay slice registers between the RAMs and the DSPs), 4 .. 6 the 32 products, each in one
    // DSP48E2 (input registers w4 / x4 = AREG / BREG, pm = MREG, pr = PREG), 7 a fabric copy of the products (pf, next to the adder tree, so the
    // DSPs keep PREG and the hop out of the DSP column is register to register), 8 NS partial sums (pp), 9 NQ sums of those (pq), 10 sum (ps), then
    // accumulate; every adder stage sums at most 4 terms (two carry-chain levels).  The bias of the class is read from its LUTRAM one stage early
    // (bq, at f[FL - 1]), so the accumulate starts from registers
    localparam int NS = 8;                          // partial sums of 32 / NS products
    localparam int NQ = 2;                          // sums of NS / NQ partial sums
    logic [255:0] w1, w2;
    (* dont_touch = "true" *) logic [255:0] w3;
    (* dont_touch = "true" *) logic [6:0]   x3 [32];
    typedef struct packed { logic v; logic first; logic last; logic [JW-1:0] j; } fm_t;
    fm_t          f0;
    fm_t          f [1:FL];
    assign f0 = '{v: f_run, first: fk == '0, last: fk == MW'(NM - 1), j: fj};
    always_ff @(posedge clk) begin
        if (f_run) w1 <= wmem[fa];
        w2 <= w1;
        w3 <= w2;
        x3 <= x2;
    end
    logic signed [7:0]    w4 [32];                  // DSP A / B input registers
    logic signed [7:0]    x4 [32];
    (* use_dsp = "yes" *) logic signed [15:0] pm [32];
    logic signed [15:0]   pr [32];                  // products (int8 x u7 fits 16 b), sign-extended to SW in the adder tree
    logic signed [15:0]   pf [32];
    logic signed [SW-1:0] pp [NS];
    logic signed [SW-1:0] pq [NQ];
    logic signed [SW-1:0] ps;
    logic signed [31:0] fac, bq;
    always_ff @(posedge clk) begin
        for (int n = 0; n < 32; n++) begin
            w4[n] <= w3[8 * n +: 8];
            x4[n] <= {1'b0, x3[n]};
            pm[n] <= w4[n] * x4[n];
            pr[n] <= pm[n];
            pf[n] <= pr[n];
        end
        for (int i = 0; i < NS; i++) begin
            logic signed [SW-1:0] s;
            s = '0;
            for (int n = 0; n < 32 / NS; n++) s = s + pf[32 / NS * i + n];
            pp[i] <= s;
        end
        for (int i = 0; i < NQ; i++) begin
            logic signed [SW-1:0] s;
            s = '0;
            for (int n = 0; n < NS / NQ; n++) s = s + pp[NS / NQ * i + n];
            pq[i] <= s;
        end
        begin
            logic signed [SW-1:0] s;
            s = '0;
            for (int i = 0; i < NQ; i++) s = s + pq[i];
            ps <= s;
        end
    end
    always_ff @(posedge clk) begin
        if (!rst_n) for (int k = 1; k <= FL; k++) f[k] <= '0;
        else begin
            f[1] <= f0;
            for (int k = 2; k <= FL; k++) f[k] <= f[k-1];
        end
    end
    logic         lo_v;
    logic [39:0]  lo_d;
    always_ff @(posedge clk) begin
        bq <= bmem[f[FL-1].j];
        if (f[FL].v) fac <= (f[FL].first ? bq : fac) + 32'(ps);
        lo_d <= {f[FL].j == JW'(NCLS - 1), 7'(f[FL].j), (f[FL].first ? bq : fac) + 32'(ps)};
    end
    always_ff @(posedge clk) lo_v <= rst_n && f[FL].v && f[FL].last;
    logic lo_ir;
    logic         f_vld, sk_v;
    logic [39:0]  f_data, sk_d;
    rd_fifo #(.W(40), .D(DO), .L(1)) u_lo (.clk, .rst_n, .i_vld(lo_v), .i_data(lo_d), .i_rdy(lo_ir), .o_vld(f_vld), .o_data(f_data), .o_rdy(!sk_v), .lvl(olvl_w));
    // registered output slice (skid buffer): lo_vld / lo_data come from registers and lo_rdy reaches register enables only; the FIFO is popped while
    // the skid register is empty, which holds the word taken in the cycle lo_rdy fell
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            lo_vld <= 1'b0; sk_v <= 1'b0;
        end else if (lo_rdy || !lo_vld) begin
            lo_vld <= sk_v || f_vld;
            sk_v   <= 1'b0;
        end else if (f_vld && !sk_v) begin
            sk_v   <= 1'b1;
        end
        if (lo_rdy || !lo_vld) lo_data <= sk_v ? sk_d : f_data;
        if (!(lo_rdy || !lo_vld) && f_vld && !sk_v) sk_d <= f_data;
    end
    // the start gate above guarantees room: a logit never meets a full FIFO (checked in simulation; i_rdy has no other use)
`ifndef SYNTHESIS
    always @(posedge clk) if (rst_n && lo_v && !lo_ir) $error("rd_cls: logit FIFO full at a logit (FC start gate margin broken)");
`endif
endmodule

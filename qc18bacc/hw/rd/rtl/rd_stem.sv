// rd_stem: stem engine of the rate-matched layer pipeline (rd_chip): image pixels -> the first activation (stem conv 3 x 3, 3 -> 64 channels, ternary
// weights hardwired, int8 input) -> the stem's two output streams:
//   y  : 8 group ports, port g = group g (channels 8 g .. 8 g + 7, 17 b each: the S stream of block 0, the residual of b0.c2), one word per pixel
//   ob : 32 b binary slices (B1, the window input of b0.c1), 2 per pixel (channels 0 - 31, 32 - 63), bit k = channel 32 c + k
// Input px: one pixel per beat, {ch2, ch1, ch0} 8 b each (uint8 RGB), raster order, image after image.  Datapath (exact golden semantics: dataflow.load_image +
// pe_stem_packed + the stem lane program.lane_s8; the generator rd_cfg supplies the constants from the checkpoint):
//   q    = LUT[ch][pixel]  (int8, per channel table, hardwired ROM), written into a 4-row ring (LUTRAM, 32 columns x 24 b per row)
//   acc  = sum over the 3 x 3 window (zero padded) and 3 channels of w * q, w in {-1, 0, +1} (constant adder trees, one per output channel)
//   y, b = rq_lane(acc, sgn, bias, m, sel, T), omode 0: y = sat16, b = y > T
// Schedule: a 3 x 3 window column step every PP cycles (33 steps per output row: column 0 preload + 32 pixels), so a pixel every PP cycles and
// 33 PP cycles per row; NLG = ceil(8 / PP) rq_lanes per group take a pixel's 64 sums in PP slots (24 lanes at PP 3).  The ring holds rows O - 1 .. O + 2
// of output row O: a new input row is written only when its ring row is free (input back-pressure px_rdy, registered), an output row starts when its rows are in.
// A pixel is started only with a free slot (credit) in every output FIFO, so the lane results never wait.  Reset: counters, credits, valid bits only.
module rd_stem #(
    parameter int                 PP   = 3,
    parameter int                 DS   = 16,
    parameter logic [6143:0]      LUT  = '0,
    parameter logic [64*27-1:0]   WP   = '0,
    parameter logic [64*27-1:0]   WN   = '0,
    parameter logic [63:0]        SGN  = '0,
    parameter logic [64*16-1:0]   BIAS = '0,
    parameter logic [64*28-1:0]   M    = '0,
    parameter logic [64*4-1:0]    SEL  = '0,
    parameter logic [64*16-1:0]   T    = '0,
    parameter int                 NLG  = (8 + PP - 1) / PP
) (
    input  logic          clk,
    input  logic          rst_n,
    input  logic          px_vld,
    input  logic [23:0]   px_data,
    output logic          px_rdy,
    output logic          y_vld  [8],
    output logic [135:0]  y_data [8],
    input  logic          y_rdy  [8],
    output logic          ob_vld,
    output logic [31:0]   ob_data,
    input  logic          ob_rdy
);
    localparam int RQ_LATE = rq_pkg::RQ_LATE, RQ_LAT = rq_pkg::RQ_LAT;
    localparam int CW = $clog2(DS + 1);

    // ---------------------------------------------------------------- input: LUT, ring write
    // The ring is stored once per window row it is read for (ring r: read port of window row r), each copy written with its own DONT_TOUCH write
    // address and strobe (a_w, we_w), so a write port register reaches one copy's LUTRAMs only.
    logic [15:0] rw, ro;                         // global input row being written, global output row being read
    logic [4:0]  wx;
    logic [23:0] q_w;
    logic [2:0]  ahead;                          // rw - ro (0 .. 3: a row is written only while ahead <= 2, read only once written)
    wire         row_w   = px_vld && px_rdy && wx == 5'd31;
    wire         row_r;                          // output row ro done (reader below)
    wire  [2:0]  ahead_n = ahead + 3'(row_w) - 3'(row_r);
    logic [23:0] rq_r [3];                       // ring r read at the address of window row r (reader below)
    // read address of ring r: a DONT_TOUCH register {gr[1:0], st[4:0]} per ring (gr = ro + r - 1, the ring row of window row r), loaded exactly as
    // ro / st (same reset, enables and next values), so the reader's step counter does not drive the read address pins of all three rings
    logic [6:0]  ra_r [3];
    logic        go, stl;                        // reader: column step start, last step of the row (reader below)
    for (genvar r = 0; r < 3; r++) begin : g_ring
        (* ram_style = "distributed" *) logic [23:0] ring [128];
        (* dont_touch = "true" *) logic [6:0] a_w;
        (* dont_touch = "true" *) logic       we_w;
        (* dont_touch = "true" *) logic [6:0] a_r;
        always_ff @(posedge clk) begin
            a_w  <= {rw[1:0], wx};
            we_w <= rst_n && px_vld && px_rdy;
            if (we_w) ring[a_w] <= q_w;
            if (!rst_n) a_r <= {2'(r - 1), 5'd0};
            else if (go) begin
                a_r[4:0] <= stl ? 5'd0 : a_r[4:0] + 5'd1;
                if (stl) a_r[6:5] <= a_r[6:5] + 2'd1;
            end
        end
        assign ra_r[r] = a_r;
        assign rq_r[r] = ring[ra_r[r]];
    end
    always_ff @(posedge clk)
        for (int c = 0; c < 3; c++) q_w[8 * c +: 8] <= LUT[8 * (256 * c + int'(px_data[8 * c +: 8])) +: 8];
    always_ff @(posedge clk) begin
        if (!rst_n) begin rw <= '0; wx <= '0; ahead <= '0; px_rdy <= 1'b0; end
        else begin
            ahead  <= ahead_n;
            px_rdy <= ahead_n <= 3'd2;               // registered output: the condition of the next cycle's (rw, ro)
            if (px_vld && px_rdy) wx <= wx + 5'd1;
            if (row_w) rw <= rw + 16'd1;
        end
    end

    // ---------------------------------------------------------------- reader: window column steps
    logic [5:0]  st;                             // column step 0 .. 32 of row ro (step k reads column k, emits pixel k - 1 for k >= 1)
    logic [$clog2(PP)-1:0] ph;
    logic        cred_ok;
    wire  [4:0]  ry   = ro[4:0];
    // row_in: the window rows of output row ro are in the ring (rows written beyond ro: >= 2, >= 1 for the last row of an image), a register
    // loaded from `ahead` (= rw - ro) and ro of the cycle before, i.e. the rows whose ring write is done (it lands one cycle after rw counts them).
    // Exact: row_in is only used with ph == 0, and ro never changes in the cycle before one (it changes after a go, which is followed by ph != 0,
    // PP >= 2).  stz / stl: st == 0 / st == 32 as registers, so go is one LUT of registers ahead of the window registers' enables.
    logic        row_in, stz;
    logic        cred_ok_n;                      // next value of cred_ok (credits below)
    wire         row_in_n = (ry == 5'd31) ? ahead >= 3'd1 : ahead >= 3'd2;
    wire  [$clog2(PP)-1:0] ph_n = (go || ph != '0) ? ((int'(ph) == PP - 1) ? '0 : ph + 1'b1) : ph;
    wire         stz_n    = go ? stl : stz;
    assign go    = (ph == '0) && (stz ? row_in : cred_ok);
    assign row_r = go && stl;
    // the window registers are held in NWC copies, copy h feeding the adder trees of channels 64 h / NWC .. 64 (h + 1) / NWC - 1 (each bit
    // reaches the trees of fewer channels); every copy loads the next window computed from copy 0 (flip-flops only); DONT_TOUCH, so the
    // equivalent copies are not merged.  Each copy has its own load enable go_c and column-0 / 1 clear stz_c, one LUT of its own DONT_TOUCH
    // copies of ph, stz, row_in and cred_ok (loaded exactly as those: same reset and next values), so no single LUT drives every window register.
    localparam int NWC = 3;
    logic [23:0] win [NWC][3][3];                // [copy][window row][column: 0 = x - 1, 1 = x, 2 = x + 1]
    logic [23:0] col [3];
    always_comb
        for (int r = 0; r < 3; r++) begin
            col[r] = rq_r[r];
            if ((r == 0 && ry == 5'd0) || (r == 2 && ry == 5'd31) || stl) col[r] = '0;
        end
    for (genvar h = 0; h < NWC; h++) begin : g_wc
        (* dont_touch = "true" *) logic [23:0] w [3][3];
        (* dont_touch = "true" *) logic [$clog2(PP)-1:0] ph_c;
        (* dont_touch = "true" *) logic stz_c, row_in_c, cred_ok_c;
        wire go_c = (ph_c == '0) && (stz_c ? row_in_c : cred_ok_c);
        always_ff @(posedge clk) begin
            if (!rst_n) begin ph_c <= '0; stz_c <= 1'b1; row_in_c <= 1'b0; cred_ok_c <= 1'b0; end
            else begin ph_c <= ph_n; stz_c <= stz_n; row_in_c <= row_in_n; cred_ok_c <= cred_ok_n; end
            if (go_c)
                for (int r = 0; r < 3; r++) begin
                    w[r][0] <= stz_c ? '0 : win[0][r][1];
                    w[r][1] <= stz_c ? '0 : win[0][r][2];
                    w[r][2] <= col[r];
                end
        end
        assign win[h] = w;
    end
    logic e1, e2;
    always_ff @(posedge clk) begin
        if (!rst_n) begin ro <= '0; st <= '0; stz <= 1'b1; stl <= 1'b0; ph <= '0; e1 <= 1'b0; row_in <= 1'b0; end
        else begin
            row_in <= row_in_n;
            e1 <= go && !stz;
            ph  <= ph_n;
            stz <= stz_n;
            if (go) begin
                st  <= stl ? '0 : st + 6'd1;
                stl <= (st == 6'd31);
            end
            if (row_r) ro <= ro + 16'd1;
        end
    end

    // ---------------------------------------------------------------- constant adder trees: per channel, per window row, then the row sum
    // acc load enable = e2, one DONT_TOUCH copy per pair of channels (26 loads each)
    logic signed [11:0] part [64][3];
    logic signed [12:0] acc [64];
    (* dont_touch = "true" *) logic [31:0] e2g;
    always_ff @(posedge clk) e2g <= {32{rst_n && e1}};
    always_ff @(posedge clk) begin
        for (int c = 0; c < 64; c++)
            for (int r = 0; r < 3; r++) begin
                logic signed [11:0] s;
                s = '0;
                for (int k = 0; k < 3; k++)
                    for (int ch = 0; ch < 3; ch++) begin
                        int i;
                        i = (c * 9 + 3 * r + k) * 3 + ch;
                        if (WP[i]) s = s + 12'(signed'(win[c * NWC / 64][r][k][8 * ch +: 8]));
                        if (WN[i]) s = s - 12'(signed'(win[c * NWC / 64][r][k][8 * ch +: 8]));
                    end
                part[c][r] <= s;
            end
        for (int c = 0; c < 64; c++) if (e2g[c / 2]) acc[c] <= 13'(part[c][0]) + 13'(part[c][1]) + 13'(part[c][2]);
    end

    // ---------------------------------------------------------------- lanes: NLG per group, slot s takes channel lch(g, l, s)
    // Lane inputs are registered from per-lane constant tables indexed by the one-hot slot sv (one LUT level, constant indices only), one cycle
    // before the lane: the rq_mac DSP then takes A (m) from a register (AREG) and B (x = bias +- acc) after one adder.
    function automatic int lch(int g, int l, int s);   // channel of lane l of group g in slot s (beyond 8 g + 7: repeats 8 g + 7, not assembled)
        return (NLG * s + l > 7) ? 8 * g + 7 : 8 * g + NLG * s + l;
    endfunction
    logic [PP-1:0] sv;                           // one-hot slot of the pixel registered into the lane inputs this cycle (one copy per lane: svl)
    logic [$clog2(PP)-1:0] sl, sd [RQ_LAT + 1];  // sd[0], vd[0]: slot / valid at the lane inputs
    logic          vd [RQ_LAT + 1];
    always_comb begin
        sl = '0;
        for (int s = 0; s < PP; s++) if (sv[s]) sl = $clog2(PP)'(s);
    end
    always_ff @(posedge clk) begin
        if (!rst_n) begin e2 <= 1'b0; sv <= '0; end
        else begin
            e2 <= e1;
            sv <= PP'({sv, e2});
        end
    end
    always_ff @(posedge clk) begin
        sd[0] <= sl;
        vd[0] <= rst_n && |sv;
    end
    for (genvar k = 0; k < RQ_LAT; k++) begin : g_sd
        always_ff @(posedge clk) begin
            sd[k + 1] <= sd[k];
            vd[k + 1] <= rst_n && vd[k];
        end
    end
    logic signed [16:0] ly [8][NLG];
    logic               lb [8][NLG];
    for (genvar g = 0; g < 8; g++) begin : g_g
        for (genvar l = 0; l < NLG; l++) begin : g_l
            logic signed [12:0] a;                       // early fields, registered
            logic               sg;
            logic signed [15:0] bi, tt;
            logic [27:0]        mm;
            logic [3:0]         se;
            // load enable = |sv and the slot select sv, both registered from sv's next value, one DONT_TOUCH copy per lane (ce, svl: 58 loads
            // each, next to the lane); svl only selects the slot (one-hot while ce is high: the lowest set slot, the last slot as the default)
            (* dont_touch = "true" *) logic ce;
            (* dont_touch = "true" *) logic [PP-1:0] svl;
            always_ff @(posedge clk) begin
                ce  <= rst_n && |PP'({sv, e2});
                svl <= rst_n ? PP'({sv, e2}) : '0;
            end
            always_ff @(posedge clk)
                if (ce)
                    for (int s = PP - 1; s >= 0; s--)
                        if (svl[s] || s == PP - 1) begin
                            a  <= acc[lch(g, l, s)];
                            sg <= SGN[lch(g, l, s)];
                            bi <= BIAS[16 * lch(g, l, s) +: 16];
                            mm <= M[28 * lch(g, l, s) +: 28];
                        end
            always_comb begin                            // late fields, from the slot RQ_LATE cycles after the lane inputs
                se = '0;
                tt = '0;
                for (int s = 0; s < PP; s++)
                    if (int'(sd[RQ_LATE]) == s) begin
                        se = SEL[4 * lch(g, l, s) +: 4];
                        tt = T[16 * lch(g, l, s) +: 16];
                    end
            end
            rq_lane u_lane (.clk, .rst_n, .vld(vd[0]), .acc(20'(a)), .sgn(sg), .bias(bi), .m(mm), .sel(se), .h(16'sd0), .sv(17'sd0), .rmode(2'd0), .omode(2'd0),
                            .t(tt), .vld_o(), .y_o(ly[g][l]), .b_o(lb[g][l]));
        end
    end

    // ---------------------------------------------------------------- pixel assembly, output FIFOs, credits
    // per group g: channel c = NLG s + l takes the result of lane l in slot s; its write enable ye = vd[RQ_LAT] && so == s, registered one stage
    // early, one DONT_TOUCH copy per group and channel (18 loads: the channel's result and compare bit)
    logic [135:0] yw [8];
    logic [7:0]   bw [8];
    logic [63:0]  bwv;
    logic         wr_px;
    wire  [$clog2(PP)-1:0] so = sd[RQ_LAT];
    for (genvar g = 0; g < 8; g++) begin : g_a
        for (genvar c = 0; c < 8; c++) begin : g_c
            (* dont_touch = "true" *) logic ye;
            logic signed [16:0] yc;
            logic               bc;
            always_ff @(posedge clk) begin
                ye <= rst_n && vd[RQ_LAT - 1] && int'(sd[RQ_LAT - 1]) == c / NLG;
                if (ye) begin yc <= ly[g][c % NLG]; bc <= lb[g][c % NLG]; end
            end
            assign yw[g][17 * c +: 17] = yc;
            assign bw[g][c] = bc;
        end
        assign bwv[8 * g +: 8] = bw[g];
    end
    always_ff @(posedge clk) wr_px <= rst_n && vd[RQ_LAT] && int'(so) == PP - 1;
    logic [CW-1:0] cy [8], cb;
    logic          yp [8], bp_, yi_rdy [8], bi_rdy;
    logic          bo_vld, bo_rdy, half;
    logic [63:0]   bo_data;
    for (genvar g = 0; g < 8; g++) begin : g_y
        rd_fifo #(.W(136), .D(DS), .L(1)) u_y (.clk, .rst_n, .i_vld(wr_px), .i_data(yw[g]), .i_rdy(yi_rdy[g]),
                                             .o_vld(y_vld[g]), .o_data(y_data[g]), .o_rdy(y_rdy[g]), .lvl());
        assign yp[g] = y_vld[g] && y_rdy[g];
    end
    rd_fifo #(.W(64), .D(DS), .L(1)) u_b (.clk, .rst_n, .i_vld(wr_px), .i_data(bwv), .i_rdy(bi_rdy),
                                        .o_vld(bo_vld), .o_data(bo_data), .o_rdy(bo_rdy), .lvl());
    assign ob_vld  = bo_vld;
    assign ob_data = half ? bo_data[63:32] : bo_data[31:0];
    assign bo_rdy  = ob_rdy && half;
    assign bp_     = bo_vld && bo_rdy;
    // cred_ok: every output FIFO has a credit, registered from the counters of the cycle before (one cycle stale).  Exact for the decrements: a
    // start (go) needs ph == 0 and is followed by PP - 1 >= 1 cycles with ph != 0, so the flag seen at the next possible start already counts it;
    // a returned credit is seen one cycle later (conservative).
    if (PP < 2) begin : g_pp_chk
        $error("rd_stem: the registered credit flag needs PP >= 2");
    end
    wire start_px = go && st != '0;
    always_comb begin
        cred_ok_n = cb != '0;
        for (int g = 0; g < 8; g++) if (cy[g] == '0) cred_ok_n = 1'b0;
    end
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            for (int g = 0; g < 8; g++) cy[g] <= CW'(DS);
            cb <= CW'(DS); half <= 1'b0; cred_ok <= 1'b0;
        end else begin
            cred_ok <= cred_ok_n;
            for (int g = 0; g < 8; g++) cy[g] <= cy[g] - CW'(start_px) + CW'(yp[g]);
            cb <= cb - CW'(start_px) + CW'(bp_);
            if (ob_vld && ob_rdy) half <= !half;
        end
    end
    // a pixel is written only into FIFOs whose credit was taken at its start
`ifndef SYNTHESIS
    always @(posedge clk) if (rst_n && wr_px && !bi_rdy) $error("rd_stem: output FIFO overflow");
`endif
endmodule

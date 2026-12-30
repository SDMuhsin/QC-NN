// rd_chip: full chip of the rate-matched layer pipeline (redesign B): one engine per layer pass, every engine's output stream feeding the next through
// elastic registered FIFOs, images streamed back to back.
//   px (pixels) -> rd_stem -> b0, b1 (rd_blk_id) -> b2 (rd_blk_cs) -> b3 -> b4 (rd_blk_cs) -> b5 -> b6 (rd_b6: hm, int8 c1 / sc / c2) -> b7 -> rd_cls -> lo (logits)
// Residual paths: stem y -> b0.c2, b0.c2 y -> b1.c2, b2.c2 y -> b3.c2, b4.c2 y -> b5.c2, b5.c2 y -> hm, b6.c2 y -> b7.c2, b7.c2 y -> rd_cls (rd_regrp links);
// b1.c2 / b3.c2 y are not read (the next block's sc result replaces them).
// Ports: px  one pixel per beat {ch2, ch1, ch0} (uint8), raster order, accepted once every engine runs;
//        lo  logits {last, class[6:0], int32}, 100 per image (the per-class fp64 scale of the golden is outside the integer datapath);
//        pg  program stream (rd_pgd: per engine a header {engine, n} and its n beats; engine ids rd_cfg::E_*);  run = every engine has its program;
//        err sticky OR of the engines' invariant flags.
// Configuration: package rd_cfg (generated from a checkpoint by hw/rd/tb/gen_chip.py): engine records, stem constants, link depths D_*.
// Reset: rd_rst (synchroniser + registered replicas, one per engine); only control state is reset.
module rd_chip
    import rd_pkg::*;
(
    input  logic        clk,
    input  logic        rst_n,
    input  logic        pg_vld,
    input  logic [31:0] pg_data,
    output logic        pg_rdy,
    input  logic        px_vld,
    input  logic [23:0] px_data,
    output logic        px_rdy,
    output logic        lo_vld,
    output logic [39:0] lo_data,
    input  logic        lo_rdy,
    output logic        run,
    output logic        err
);
    localparam int NE = rd_cfg::NE;
    localparam int RW = 17;
    // ---------------------------------------------------------------- reset tree: 0 program path, 1 stem, 2 + e engine e
    logic rs [NE + 2];
    rd_rst #(.NE(NE + 2)) u_rst (.clk, .rst_n_in(rst_n), .rst_n(rs));
    // ---------------------------------------------------------------- program path
    logic        ev [NE], er [NE], eru [NE];
    logic [31:0] ed [NE];
    logic rs_e [NE];
    for (genvar e = 0; e < NE; e++) begin : g_rse
        assign rs_e[e] = rs[2 + e];
    end
    rd_pgd #(.NE(NE)) u_pgd (.clk, .rst_n(rs[0]), .f_rst_n(rs_e), .pg_vld, .pg_data, .pg_rdy, .e_vld(ev), .e_data(ed), .e_rdy(er));
    // run: every engine's flag through two registers (the first at the engine, the second on the way), then a registered AND per group of RG engines,
    // then the AND of the groups (load-time only: latency is free); run and px_rdy see registers only
    localparam int RG  = 6;
    localparam int NRG = (NE + RG - 1) / RG;
    logic           eru_r [NE], eru_q [NE];
    logic [NRG-1:0] run_g;
    always_ff @(posedge clk) begin
        if (!rs[0]) begin
            run <= 1'b0; run_g <= '0;
            for (int e = 0; e < NE; e++) begin eru_r[e] <= 1'b0; eru_q[e] <= 1'b0; end
        end else begin
            for (int e = 0; e < NE; e++) begin eru_r[e] <= eru[e]; eru_q[e] <= eru_r[e]; end
            for (int g = 0; g < NRG; g++) begin
                run_g[g] <= 1'b1;
                for (int e = g * RG; e < NE && e < (g + 1) * RG; e++) if (!eru_q[e]) run_g[g] <= 1'b0;
            end
            run <= &run_g;
        end
    end

    // ---------------------------------------------------------------- stem
    logic         sy_vld [8], sy_rdy [8], so_vld, so_rdy, spx_rdy;
    logic [135:0] sy_data [8];
    logic [31:0]  so_data;
    rd_stem #(.LUT(rd_cfg::STEM_LUT), .WP(rd_cfg::STEM_WP), .WN(rd_cfg::STEM_WN), .SGN(rd_cfg::STEM_SGN), .BIAS(rd_cfg::STEM_BIAS), .M(rd_cfg::STEM_M),
              .SEL(rd_cfg::STEM_SEL), .T(rd_cfg::STEM_T)) u_stem (.clk, .rst_n(rs[1]), .px_vld(px_vld && run), .px_data, .px_rdy(spx_rdy),
              .y_vld(sy_vld), .y_data(sy_data), .y_rdy(sy_rdy), .ob_vld(so_vld), .ob_data(so_data), .ob_rdy(so_rdy));
    assign px_rdy = spx_rdy && run;

    // ---------------------------------------------------------------- binary blocks 0 .. 5
    localparam bin_t B0C2 = rd_cfg::B0C2, B1C2 = rd_cfg::B1C2, B2C2 = rd_cfg::B2C2, B3C2 = rd_cfg::B3C2, B4C2 = rd_cfg::B4C2, B5C2 = rd_cfg::B5C2,
                     B7C2 = rd_cfg::B7C2;
    logic             b0_obv, b0_obr, b1_obv, b1_obr, b2_obv, b2_obr, b3_obv, b3_obr, b4_obv, b4_obr, b6_obv, b6_obr;
    logic [31:0]      b0_obd, b1_obd, b2_obd, b3_obd, b4_obd, b6_obd;
    logic             b0_orv [B0C2.npe], b0_orr [B0C2.npe], b1_orv [B1C2.npe], b1_orr [B1C2.npe], b2_orv [B2C2.npe], b2_orr [B2C2.npe];
    logic             b3_orv [B3C2.npe], b3_orr [B3C2.npe], b4_orv [B4C2.npe], b4_orr [B4C2.npe], b5_orv [B5C2.npe], b5_orr [B5C2.npe];
    logic             b7_orv [B7C2.npe], b7_orr [B7C2.npe];
    logic [8*RW-1:0]  b0_ord [B0C2.npe], b1_ord [B1C2.npe], b2_ord [B2C2.npe], b3_ord [B3C2.npe], b4_ord [B4C2.npe], b5_ord [B5C2.npe], b7_ord [B7C2.npe];
    logic             eb [8];
    for (genvar p = 0; p < B1C2.npe; p++) begin : g_b1o
        assign b1_orr[p] = 1'b1;
    end
    for (genvar p = 0; p < B3C2.npe; p++) begin : g_b3o
        assign b3_orr[p] = 1'b1;
    end
    // a block's program / reset / run ports are the slices of its engines (consecutive ids, first rd_cfg::E_B<n>C1 / E_B6HM)

    rd_blk_id #(.C1(rd_cfg::B0C1), .C2(B0C2), .NP(8), .PS(64'h0706050403020100), .PN(64'h0101010101010101), .DW1(rd_cfg::D_W_B0C1),
                .DW2(rd_cfg::D_W_B0C2), .DR(rd_cfg::D_R_B0C2)) u_b0 (
        .clk, .rst_n(rs[2 + rd_cfg::E_B0C1 +: 2]), .pg_vld(ev[rd_cfg::E_B0C1 +: 2]), .pg_data(ed[rd_cfg::E_B0C1 +: 2]), .pg_rdy(er[rd_cfg::E_B0C1 +: 2]), .run(eru[rd_cfg::E_B0C1 +: 2]), .in_vld(so_vld), .in_data(so_data), .in_rdy(so_rdy),
        .rp_vld(sy_vld), .rp_data(sy_data), .rp_rdy(sy_rdy), .ob_vld(b0_obv), .ob_data(b0_obd), .ob_rdy(b0_obr),
        .or_vld(b0_orv), .or_data(b0_ord), .or_rdy(b0_orr), .err(eb[0]));
    rd_blk_id #(.C1(rd_cfg::B1C1), .C2(B1C2), .NP(B0C2.npe), .PS(B0C2.ps[8*B0C2.npe-1:0]), .PN(B0C2.pn[8*B0C2.npe-1:0]), .DW1(rd_cfg::D_W_B1C1),
                .DW2(rd_cfg::D_W_B1C2), .DR(rd_cfg::D_R_B1C2)) u_b1 (
        .clk, .rst_n(rs[2 + rd_cfg::E_B1C1 +: 2]), .pg_vld(ev[rd_cfg::E_B1C1 +: 2]), .pg_data(ed[rd_cfg::E_B1C1 +: 2]), .pg_rdy(er[rd_cfg::E_B1C1 +: 2]), .run(eru[rd_cfg::E_B1C1 +: 2]), .in_vld(b0_obv), .in_data(b0_obd), .in_rdy(b0_obr),
        .rp_vld(b0_orv), .rp_data(b0_ord), .rp_rdy(b0_orr), .ob_vld(b1_obv), .ob_data(b1_obd), .ob_rdy(b1_obr),
        .or_vld(b1_orv), .or_data(b1_ord), .or_rdy(b1_orr), .err(eb[1]));
    rd_blk_cs #(.C1(rd_cfg::B2C1), .SC(rd_cfg::B2SC), .C2(B2C2), .DW1(rd_cfg::D_W_B2C1), .DW2(rd_cfg::D_W_B2C2), .DR(rd_cfg::D_R_B2C2)) u_b2 (
        .clk, .rst_n(rs[2 + rd_cfg::E_B2C1 +: 3]), .pg_vld(ev[rd_cfg::E_B2C1 +: 3]), .pg_data(ed[rd_cfg::E_B2C1 +: 3]), .pg_rdy(er[rd_cfg::E_B2C1 +: 3]), .run(eru[rd_cfg::E_B2C1 +: 3]), .in_vld(b1_obv), .in_data(b1_obd), .in_rdy(b1_obr),
        .ob_vld(b2_obv), .ob_data(b2_obd), .ob_rdy(b2_obr), .or_vld(b2_orv), .or_data(b2_ord), .or_rdy(b2_orr), .err(eb[2]));
    rd_blk_id #(.C1(rd_cfg::B3C1), .C2(B3C2), .NP(B2C2.npe), .PS(B2C2.ps[8*B2C2.npe-1:0]), .PN(B2C2.pn[8*B2C2.npe-1:0]), .DW1(rd_cfg::D_W_B3C1),
                .DW2(rd_cfg::D_W_B3C2), .DR(rd_cfg::D_R_B3C2)) u_b3 (
        .clk, .rst_n(rs[2 + rd_cfg::E_B3C1 +: 2]), .pg_vld(ev[rd_cfg::E_B3C1 +: 2]), .pg_data(ed[rd_cfg::E_B3C1 +: 2]), .pg_rdy(er[rd_cfg::E_B3C1 +: 2]), .run(eru[rd_cfg::E_B3C1 +: 2]), .in_vld(b2_obv), .in_data(b2_obd), .in_rdy(b2_obr),
        .rp_vld(b2_orv), .rp_data(b2_ord), .rp_rdy(b2_orr), .ob_vld(b3_obv), .ob_data(b3_obd), .ob_rdy(b3_obr),
        .or_vld(b3_orv), .or_data(b3_ord), .or_rdy(b3_orr), .err(eb[3]));
    rd_blk_cs #(.C1(rd_cfg::B4C1), .SC(rd_cfg::B4SC), .C2(B4C2), .DW1(rd_cfg::D_W_B4C1), .DW2(rd_cfg::D_W_B4C2), .DR(rd_cfg::D_R_B4C2)) u_b4 (
        .clk, .rst_n(rs[2 + rd_cfg::E_B4C1 +: 3]), .pg_vld(ev[rd_cfg::E_B4C1 +: 3]), .pg_data(ed[rd_cfg::E_B4C1 +: 3]), .pg_rdy(er[rd_cfg::E_B4C1 +: 3]), .run(eru[rd_cfg::E_B4C1 +: 3]), .in_vld(b3_obv), .in_data(b3_obd), .in_rdy(b3_obr),
        .ob_vld(b4_obv), .ob_data(b4_obd), .ob_rdy(b4_obr), .or_vld(b4_orv), .or_data(b4_ord), .or_rdy(b4_orr), .err(eb[4]));
    rd_blk_id #(.C1(rd_cfg::B5C1), .C2(B5C2), .NP(B4C2.npe), .PS(B4C2.ps[8*B4C2.npe-1:0]), .PN(B4C2.pn[8*B4C2.npe-1:0]), .DW1(rd_cfg::D_W_B5C1),
                .DW2(rd_cfg::D_W_B5C2), .DR(rd_cfg::D_R_B5C2)) u_b5 (
        .clk, .rst_n(rs[2 + rd_cfg::E_B5C1 +: 2]), .pg_vld(ev[rd_cfg::E_B5C1 +: 2]), .pg_data(ed[rd_cfg::E_B5C1 +: 2]), .pg_rdy(er[rd_cfg::E_B5C1 +: 2]), .run(eru[rd_cfg::E_B5C1 +: 2]), .in_vld(b4_obv), .in_data(b4_obd), .in_rdy(b4_obr),
        .rp_vld(b4_orv), .rp_data(b4_ord), .rp_rdy(b4_orr), .ob_vld(), .ob_data(), .ob_rdy(1'b1),
        .or_vld(b5_orv), .or_data(b5_ord), .or_rdy(b5_orr), .err(eb[5]));

    // ---------------------------------------------------------------- block 6 (int8)
    logic             b6_orv, b6_orr;
    logic [151:0]     b6_ord;
    rd_b6 #(.HM(rd_cfg::B6HM), .C1(rd_cfg::B6C1), .SC(rd_cfg::B6SC), .C2(rd_cfg::B6C2), .NP(B5C2.npe), .PS(B5C2.ps[8*B5C2.npe-1:0]),
            .PN(B5C2.pn[8*B5C2.npe-1:0]), .DH(rd_cfg::D_R_HM), .DW1(rd_cfg::D_W_B6C1), .DW2(rd_cfg::D_W_B6C2), .DR(rd_cfg::D_R_B6C2)) u_b6 (
        .clk, .rst_n(rs[2 + rd_cfg::E_B6HM +: 4]), .pg_vld(ev[rd_cfg::E_B6HM +: 4]), .pg_data(ed[rd_cfg::E_B6HM +: 4]), .pg_rdy(er[rd_cfg::E_B6HM +: 4]), .run(eru[rd_cfg::E_B6HM +: 4]), .rp_vld(b5_orv), .rp_data(b5_ord), .rp_rdy(b5_orr),
        .ob_vld(b6_obv), .ob_data(b6_obd), .ob_rdy(b6_obr), .or_vld(b6_orv), .or_data(b6_ord), .or_rdy(b6_orr), .err(eb[6]));

    // ---------------------------------------------------------------- block 7: residual = b6.c2 y (19 b saturated to 16 b: the low 17 b of each channel)
    logic         r7_vld [1], r7_rdy [1];
    logic [135:0] r7_data [1];
    assign r7_vld[0] = b6_orv;
    assign b6_orr    = r7_rdy[0];
    for (genvar i = 0; i < 8; i++) begin : g_r7
        assign r7_data[0][17 * i +: 17] = b6_ord[19 * i +: 17];
    end
    rd_blk_id #(.C1(rd_cfg::B7C1), .C2(B7C2), .NP(1), .PS(8'd0), .PN(8'(B7C2.cout / 8)), .DW1(rd_cfg::D_W_B7C1), .DW2(rd_cfg::D_W_B7C2),
                .DR(rd_cfg::D_R_B7C2)) u_b7 (
        .clk, .rst_n(rs[2 + rd_cfg::E_B7C1 +: 2]), .pg_vld(ev[rd_cfg::E_B7C1 +: 2]), .pg_data(ed[rd_cfg::E_B7C1 +: 2]), .pg_rdy(er[rd_cfg::E_B7C1 +: 2]), .run(eru[rd_cfg::E_B7C1 +: 2]), .in_vld(b6_obv), .in_data(b6_obd), .in_rdy(b6_obr),
        .rp_vld(r7_vld), .rp_data(r7_data), .rp_rdy(r7_rdy), .ob_vld(), .ob_data(), .ob_rdy(1'b1),
        .or_vld(b7_orv), .or_data(b7_ord), .or_rdy(b7_orr), .err(eb[7]));

    // ---------------------------------------------------------------- classifier
    logic         c_vld [1], c_rdy [1];
    logic [135:0] c_data [1];
    rd_regrp #(.NP(B7C2.npe), .NQ(1), .W(136), .PS(B7C2.ps[8*B7C2.npe-1:0]), .PN(B7C2.pn[8*B7C2.npe-1:0]), .QS(8'd0), .QN(8'(B7C2.cout / 8)),
               .DQ(rd_cfg::D_R_CLS), .LQ(flat(136, rd_cfg::D_R_CLS)), .SQ(fstyle(136, rd_cfg::D_R_CLS))) u_rc (
        .clk, .rst_n(rs[2 + rd_cfg::E_CLS]), .p_vld(b7_orv), .p_data(b7_ord), .p_rdy(b7_orr), .q_vld(c_vld), .q_data(c_data), .q_rdy(c_rdy), .q_lvl());
    rd_cls #(.NPX(B7C2.h * B7C2.w), .NC(B7C2.cout)) u_cls (.clk, .rst_n(rs[2 + rd_cfg::E_CLS]), .pg_vld(ev[rd_cfg::E_CLS]), .pg_data(ed[rd_cfg::E_CLS]),
        .pg_rdy(er[rd_cfg::E_CLS]), .run(eru[rd_cfg::E_CLS]), .in_vld(c_vld[0]), .in_data(c_data[0]), .in_rdy(c_rdy[0]), .lo_vld, .lo_data, .lo_rdy);

    // ---------------------------------------------------------------- error flag (sticky): each block's flag through two registers (the blocks span the
    // die: the first sits at the block, the second on the way to the OR), then the OR
    logic eb_r [8], eb_q [8];
    always_ff @(posedge clk) begin
        if (!rs[0]) begin
            err <= 1'b0;
            for (int k = 0; k < 8; k++) begin eb_r[k] <= 1'b0; eb_q[k] <= 1'b0; end
        end else begin
            for (int k = 0; k < 8; k++) begin eb_r[k] <= eb[k]; eb_q[k] <= eb_r[k]; end
            for (int k = 0; k < 8; k++) if (eb_q[k]) err <= 1'b1;
        end
    end
endmodule

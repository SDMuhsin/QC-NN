// qf_head: network head = exact global pooling + int8 FC + logit stream, on the final map X.
//   psum[c]  = sum over the 16 pixels (4 x 4) of fx(x[c]), c = 0 .. 511 (fx: binary16 -> fixed point, LSB 2^-24,
//              as qf_fx).  Held as 45-b two's complement: for X >= 0 (every relu map) this is the unsigned 44-b psum
//              (|psum| <= 16 (2^40 - 2^29) < 2^44); a negative word is honoured too, so the head is exact on any map.
//   logit[k] = sum_c W8[k][c] * psum[c] + B[k], k = 0 .. 99, exact, 64-b two's complement (|logit| < 2^61).
// X is read pixel by pixel through x_en / x_word / x_col (the maps' pixel-read port; word of (group g, row y) =
// g * 4 + y, column x, channel 8g + i at [16i +: 16]); x_data is the read data FETCH_LAT (qf_mem_pkg) cycles later.
// FC weights / bias are loaded by the host while the head is idle:
//   fcw: addr = {g[5:0], k[6:0]}, data[8i+7 : 8i] = W8[k][8g + i] (int8)      -> FC weight RAM 8192 x 64
//   fcb: addr = k,                data[47:0]      = B[k] (48-b signed)        -> bias RAM 128 x 48
// start is honoured only when busy = 0; busy rises the cycle after it and falls the cycle after the last lo_vld.
// Logits leave as 100 consecutive lo_vld, lo_idx ascending 0 .. 99, lo_val = logit.
//
// Schedule: after an honoured start, 65 slots s = 0 .. 64 of NK = 100 cycles, cycle k of a slot:
//   slot s < 64:  k < 16: read pixel (y, x) = (k / 4, k % 4) of group s; the 8 channel sums accumulate in psum.
//   slot s >= 1:  FC of group g = s - 1: item k reads the weight word (g, k) and adds the 8 products W8[k][8g+i] *
//                 psum[i] of group g to class k's accumulator; that psum is loaded into the DSP A registers when
//                 item (g, 0) reaches them
//                 (psum of group g is complete long before: FETCH_LAT - RAM_LAT <= NK - 18 is checked).
// The 100 class accumulators are a ring of NK 64-b words (the sum register + a 99-deep shift register, SRL): the
// item (g, k) meets class k's partial sum exactly NK cycles after item (g - 1, k) left it; group 0 adds B[k]
// instead (preset at every start); group 63's sums are the logits.
// Cycles from the start cycle to the last lo_vld = qf_mem_pkg::qf_head_cycles() =
//   1 + 64 * 100 + 99 + RAM_LAT + 9 (6 511 at RAM_LAT = 2); FETCH_LAT does not enter (it hides in slot 0).
// FC pipeline after the command register (cycle e: FC weight RAM read enable): e + RAM_LAT weight word -> M1
// operand registers (DSP A / B registers) -> M2 products (MREG) -> M3 (PREG) -> T1 .. T3 adder tree of the low
// and high partial products -> T4 dot = lo + (hi << 26) -> S class sum (= lo_val register).
// Multipliers: psum (45 b) x W8 (8 b) as two products per channel, each declared at its real width so that it fits
// one DSP48E2 (27 x 18): low 27-b signed {0, psum[25:0]} x 8-b signed W8 -> 35-b product; high 19-b signed
// psum[44:26] x 8-b signed W8 -> 27-b product.  16 DSP48E2 in all (to be checked in the synthesis report).
// Resources [E]: 16 DSP48E2; BRAM: FC weights 16 RAMB36 (8K x 4 per RAMB36), bias 1 RAMB18; ring 64 x 99 SRL
// (~256 LUTM); LUT ~1.6 K (8 qf_fx ~0.8 K, psum add/sub 0.4 K, tree 0.3 K, class adder 64, control); FF ~2.5 K.
module qf_head
    import qf_mem_pkg::*;
(
    input  logic          clk,
    input  logic          rst_n,
    input  logic          start,
    output logic          busy,
    output logic          x_en,
    output logic [7:0]    x_word,
    output logic [4:0]    x_col,
    input  logic [127:0]  x_data,
    input  logic          fcw_we,
    input  logic [12:0]   fcw_addr,
    input  logic [63:0]   fcw_data,
    input  logic          fcb_we,
    input  logic [6:0]    fcb_addr,
    input  logic [47:0]   fcb_data,
    output logic          lo_vld,
    output logic [6:0]    lo_idx,
    output logic [63:0]   lo_val
);
    localparam int NG = HEAD_NG;
    localparam int NK = HEAD_NK;
    localparam int SA = RAM_LAT + 7;      // tag stage of the class-sum register input (S)

    if (FETCH_LAT - RAM_LAT > NK - 18 || NG != 64 || NK != 100 || HEAD_FC_STAGES != 9) begin : g_chk
        $error("qf_head schedule: needs FETCH_LAT - RAM_LAT <= NK - 18, 64 groups, 100 classes, 9 FC stages");
    end

    // ---- slot counters
    logic       run;
    logic [6:0] s;                        // slot 0 .. 64
    logic [6:0] k;                        // cycle in slot 0 .. 99
    always_ff @(posedge clk) begin : sched
        if (!rst_n) begin : rst
            busy <= 1'b0;
            run  <= 1'b0;
            s    <= '0;
            k    <= '0;
        end else if (start && !busy) begin : go
            busy <= 1'b1;
            run  <= 1'b1;
            s    <= '0;
            k    <= '0;
        end else begin : step
            if (run) begin : cnt
                if (k == 7'(NK - 1)) begin : wrap
                    k <= '0;
                    s <= s + 7'd1;
                    if (s == 7'(NG)) run <= 1'b0;
                end else begin : inc
                    k <= k + 7'd1;
                end
            end
            if (lo_vld && lo_idx == 7'(NK - 1)) busy <= 1'b0;
        end
    end

    // ---- command register: pixel read of group s, FC item (s - 1, k)
    logic       x_first;
    logic       fc_v;
    logic [5:0] fc_g;
    logic [6:0] fc_k;
    always_ff @(posedge clk) begin : cmd
        x_en    <= rst_n && run && s < 7'(NG) && k < 7'd16;
        x_first <= k == 7'd0;
        x_word  <= {s[5:0], k[3:2]};
        x_col   <= {3'b000, k[1:0]};
        fc_v    <= rst_n && run && s != 7'd0;
        fc_g    <= s[5:0] - 6'd1;
        fc_k    <= k;
    end

    // ---- pooling: x_data FETCH_LAT after x_en -> P1 register -> P2 fx -> P3 psum (45-b two's complement)
    logic [1:0] xp [FETCH_LAT];           // {valid, first of group}, stage j = cycle x_en + 1 + j
    always_ff @(posedge clk) begin : x_pipe
        xp[0] <= {rst_n && x_en, x_first};
        for (int j = 1; j < FETCH_LAT; j++) begin : stage
            xp[j] <= {rst_n && xp[j-1][1], xp[j-1][0]};
        end
    end

    logic [127:0]      xr;
    logic [1:0]        xv1, xv2;
    logic [7:0]        sg2;
    logic [7:0][39:0]  mg2;
    logic [7:0]        sg_c;
    logic [7:0][39:0]  mg_c;
    logic [7:0][44:0]  psum;
    for (genvar i = 0; i < 8; i++) begin : g_fx
        qf_fx u_fx (.h(xr[16*i +: 16]), .sgn(sg_c[i]), .mag(mg_c[i]));
    end
    always_ff @(posedge clk) begin : pool
        xr  <= x_data;
        xv1 <= xp[FETCH_LAT-1];
        sg2 <= sg_c;
        mg2 <= mg_c;
        xv2 <= xv1;
        for (int i = 0; i < 8; i++) begin : chan
            logic [44:0] t;               // +/- fx, 45-b two's complement
            t = sg2[i] ? 45'd0 - {5'b00000, mg2[i]} : {5'b00000, mg2[i]};
            if (xv2[1]) psum[i] <= (xv2[0] ? 45'd0 : psum[i]) + t;
        end
    end

    // ---- FC weight / bias RAMs
    logic [63:0] wq;
    logic [47:0] bq;
    qf_ram #(.W(64), .N(8192)) u_fcw (
        .clk, .ren(fc_v), .ra({fc_g, fc_k}), .q(wq), .we(fcw_we), .wa(fcw_addr), .wd(fcw_data));

    // FC tag pipeline: {valid, first group, last group, k}; stage j = cycle e + j (e = weight RAM read cycle)
    typedef struct packed {
        logic       v;
        logic       first;
        logic       last;
        logic [6:0] k;
    } tag_t;
    tag_t tg0;                            // stage 0: the command register
    tag_t tg [1:SA];
    assign tg0 = '{v: fc_v, first: fc_g == 6'd0, last: fc_g == 6'(NG - 1), k: fc_k};
    always_ff @(posedge clk) begin : tag_pipe
        tg[1] <= '{v: rst_n && tg0.v, first: tg0.first, last: tg0.last, k: tg0.k};
        for (int j = 2; j <= SA; j++) begin : stage
            tg[j] <= '{v: rst_n && tg[j-1].v, first: tg[j-1].first, last: tg[j-1].last, k: tg[j-1].k};
        end
    end

    // bias read timed so that B[k] is at the RAM output in the cycle item k enters S
    qf_ram #(.W(48), .N(128)) u_fcb (
        .clk, .ren(tg[7].v && tg[7].first), .ra(tg[7].k), .q(bq), .we(fcb_we), .wa(fcb_addr), .wd(fcb_data));

    // ---- M1: DSP A / B registers per product (A = psum of the group in the FC, loaded with item k = 0)
    logic signed [26:0] alo [8];              // {0, psum[25:0]}
    logic signed [18:0] ahi [8];              // psum[44:26]
    logic signed [7:0]  blo [8], bhi [8];     // W8, one register per DSP48E2
    always_ff @(posedge clk) begin : m1
        for (int i = 0; i < 8; i++) begin : chan
            blo[i] <= wq[8*i +: 8];
            bhi[i] <= wq[8*i +: 8];
            if (tg[RAM_LAT].v && tg[RAM_LAT].k == 7'd0) begin : ld
                alo[i] <= {1'b0, psum[i][25:0]};
                ahi[i] <= psum[i][44:26];
            end
        end
    end

    // ---- M2 / M3: products, MREG + PREG
    logic signed [34:0] plo [8], plo_p [8];   // W8 * {0, psum[25:0]}: 27 x 8 b
    logic signed [26:0] phi [8], phi_p [8];   // W8 * psum[44:26]: 19 x 8 b
    always_ff @(posedge clk) begin : mul
        for (int i = 0; i < 8; i++) begin : chan
            plo[i]   <= alo[i] * blo[i];
            phi[i]   <= ahi[i] * bhi[i];
            plo_p[i] <= plo[i];
            phi_p[i] <= phi[i];
        end
    end

    // ---- T1 .. T3: adder trees (8 -> 1) of the low and high products; T4: dot
    logic signed [35:0] lo4 [4];
    logic signed [36:0] lo2 [2];
    logic signed [37:0] lo1;
    logic signed [27:0] hi4 [4];
    logic signed [28:0] hi2 [2];
    logic signed [29:0] hi1;
    logic signed [63:0] dot;
    always_ff @(posedge clk) begin : tree
        for (int j = 0; j < 4; j++) begin : t1
            lo4[j] <= {plo_p[2*j][34], plo_p[2*j]} + {plo_p[2*j+1][34], plo_p[2*j+1]};
            hi4[j] <= {phi_p[2*j][26], phi_p[2*j]} + {phi_p[2*j+1][26], phi_p[2*j+1]};
        end
        for (int j = 0; j < 2; j++) begin : t2
            lo2[j] <= {lo4[2*j][35], lo4[2*j]} + {lo4[2*j+1][35], lo4[2*j+1]};
            hi2[j] <= {hi4[2*j][27], hi4[2*j]} + {hi4[2*j+1][27], hi4[2*j+1]};
        end
        lo1 <= {lo2[0][36], lo2[0]} + {lo2[1][36], lo2[1]};
        hi1 <= {hi2[0][28], hi2[0]} + {hi2[1][28], hi2[1]};
        dot <= {{26{lo1[37]}}, lo1} + {{8{hi1[29]}}, hi1, 26'd0};
    end

    // ---- S: class sum ring (sum register + NK - 1 shift stages) and the logit stream
    logic [63:0] sum;
    logic [63:0] ring [NK - 1];
    always_ff @(posedge clk) begin : acc
        sum <= (tg[SA].first ? {{16{bq[47]}}, bq} : ring[NK-2]) + dot;
        ring[0] <= sum;
        for (int j = 1; j < NK - 1; j++) begin : sh
            ring[j] <= ring[j-1];
        end
        lo_vld <= rst_n && tg[SA].v && tg[SA].last;
        lo_idx <= tg[SA].k;
    end
    assign lo_val = sum;
endmodule

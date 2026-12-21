// Directed bench of the qb_act2 line buffers (qba2_lbb) behind the loader arbiter (qba2_arb): two stub contexts request
// loader steps (one of the map port, one of the S port, in all four combinations of port assignment and tile age, with
// random gaps, so that map and S requests collide in many cycles); a granted step becomes a line-buffer write event
// 3 cycles later with its data (as qba2_ctx: ev2, rdq / sdq).  The model never makes both ports request a write in
// one cycle, so this is the only test of the arbitration.  Checks:
//   * at most one grant per cycle, and when both contexts request the grant is the older tile's (independent rule);
//   * every request is granted exactly once (none lost, none repeated);
//   * after each phase every written row reads back as the golden line through the 5 relative-slot read copies, for
//     both contexts and all 8 window bases (slot k of base b = physical row (b + k) mod 8), 4 clock edges after the address.
//   * a read of a word in the cycle it is written returns the old word, the next read the new one (read first).
// Mutants: QBA2_MUT_ARB (younger tile first) fails the age check, QBA2_MUT_ARB1 (both ports granted, one write lost)
// fails the grant and read-back checks, QBA2_MUT_WF (write-first RAM) fails the read-during-write check.  Prints QB_LB_TB ... PASS / FAIL.
module tb_qba2_lb;
    import qba2_lb_pkg::*;
    localparam int NREQ = 400;                                    // requests per context and phase
    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    logic [1:0]  lreq, lmap, lgnt;
    logic [15:0] l_seq0, l_seq1;
    qba2_arb u_arb (.lreq, .lmap, .l_seq0, .l_seq1, .lgnt);

    // stub contexts: request i of context c writes (map port: quarter i % 4 of row (i / 4) % 8, every 5th line a pad line;
    // S port: row i % 8) with the data of hash(phase, c, i)
    typedef struct packed { logic v; logic zero; logic [2:0] row; logic [1:0] q; logic [31:0] id; } ev_t;
    ev_t evp [2][3];
    int  n_req [2], n_gnt [2], phase, errs, cycles_both, cycles_conf;
    logic [31:0] lfsr;
    logic [1:0]  gap;

    function automatic logic [2047:0] data(input logic [31:0] id);
        logic [2047:0] d;
        for (int w = 0; w < 64; w++) d[32 * w +: 32] = (id + 32'(w)) * 32'h9e3779b1 ^ (id << 7) ^ 32'(w * 32'h85ebca6b);
        return d;
    endfunction

    qba2_wev_t     wev [2];
    logic [511:0]  rdq;
    logic [2047:0] sdq;
    always_comb begin
        wev[0] = '0;  wev[1] = '0;  rdq = data(32'hdead0001)[511:0];  sdq = data(32'hdead0002);
        for (int c = 0; c < 2; c++) if (evp[c][2].v) begin
            wev[c] = '{v: 1'b1, s: !lmap[c], zero: evp[c][2].zero, q: evp[c][2].q, row: evp[c][2].row};
            if (lmap[c]) rdq = data(evp[c][2].id)[511:0]; else sdq = data(evp[c][2].id);
        end
    end
    logic        rctx;
    logic [2:0]  rbase;
    logic [16383:0] m;
    qba2_lbb u_lbb (.clk, .rst_n, .wev(wev[1].v ? wev[1] : wev[0]), .wctx(wev[1].v), .rdq, .sdq, .rctx, .rbase, .m);

    logic [511:0] gold [2][8][4];
    wire old1 = l_seq1 < l_seq0;
    // requests: context c requests while it has steps left, except in random gaps
    always_comb begin
        lreq[0] = n_req[0] < NREQ && gap[0];
        lreq[1] = n_req[1] < NREQ && gap[1];
    end
    always @(posedge clk) begin
        lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
        gap  <= lfsr[3:2] == 2'd0 ? 2'b01 : lfsr[3:2] == 2'd1 ? 2'b10 : 2'b11;     // both request in half of the cycles
        if (rst_n) begin
            // rules checked on this cycle's request / grant
            if (lgnt == 2'b11) begin errs++; $display("QB_LB_TB ERR cycle both granted"); end
            if (lreq == 2'b11 && lgnt != (old1 ? 2'b10 : 2'b01)) begin errs++; $display("QB_LB_TB ERR age: lgnt %b old1 %b", lgnt, old1); end
            if (lreq != 2'b00 && lgnt == 2'b00) begin errs++; $display("QB_LB_TB ERR no grant for request %b", lreq); end
            if ((lgnt & ~lreq) != 2'b00) begin errs++; $display("QB_LB_TB ERR grant without request"); end
            if (lreq == 2'b11 && lmap[0] != lmap[1]) cycles_conf++;
            if (lreq == 2'b11) cycles_both++;
            for (int c = 0; c < 2; c++) begin
                evp[c][1] <= evp[c][0];  evp[c][2] <= evp[c][1];  evp[c][0] <= '0;
                if (lgnt[c]) begin
                    evp[c][0] <= '{v: 1'b1, zero: lmap[c] && n_req[c] % 5 == 4, row: lmap[c] ? 3'(n_req[c] / 4) : 3'(n_req[c]),
                                   q: 2'(n_req[c]), id: 32'(phase * 4096 + c * 2048 + n_req[c])};
                    n_req[c] <= n_req[c] + 1;  n_gnt[c] <= n_gnt[c] + 1;
                end
            end
            // golden line buffer at the write event
            for (int c = 0; c < 2; c++) if (evp[c][2].v) begin
                if (lmap[c]) gold[c][evp[c][2].row][evp[c][2].q] = evp[c][2].zero ? 512'd0 : data(evp[c][2].id)[511:0];
                else for (int q = 0; q < 4; q++) gold[c][evp[c][2].row][q] = data(evp[c][2].id)[512 * q +: 512];
            end
        end
    end

    task automatic tick();
        @(posedge clk); #1;
    endtask

    task automatic readback();
        logic [16383:0] mm;
        for (int c = 0; c < 2; c++) for (int b = 0; b < 8; b++) begin
            rctx = 1'(c);  rbase = 3'(b);
            repeat (5) tick();
            mm = m;
            for (int k = 0; k < 5; k++) for (int q = 0; q < 4; q++)
                if (mm[2048 * k + 512 * q +: 512] !== gold[c][(b + k) % 8][q]) begin
                    errs++;
                    if (errs < 10) $display("QB_LB_TB ERR read ctx %0d base %0d slot %0d quarter %0d", c, b, k, q);
                end
            if (mm[16383:10240] !== '0) begin errs++; $display("QB_LB_TB ERR slots 5..7 not zero"); end
        end
    endtask

    // Read-during-write of the same word (the ordering the chip relies on: read first).  An S word is written to row 2 of
    // context 0 while slot 0 reads that row: the read in the cycle of the RAM write returns the old word, the next read the
    // new one.  With the write-first mutant QBA2_MUT_WF the old word never appears.
    task automatic rdw();
        logic [2047:0] old, nw;
        for (int q = 0; q < 4; q++) old[512 * q +: 512] = gold[0][2][q];
        nw = data(32'hbeef0001);
        rctx = 1'b0;  rbase = 3'd2;
        evp[0][2] = '{v: 1'b1, zero: 1'b0, row: 3'd2, q: 2'd0, id: 32'hbeef0001};
        tick();  tick();  tick();
        if (m[2047:0] !== old) begin errs++; $display("QB_LB_TB ERR read-during-write: not the old word (read first)"); end
        tick();
        if (m[2047:0] !== nw) begin errs++; $display("QB_LB_TB ERR read after write: not the new word"); end
    endtask

    initial begin
        lfsr =32'hace1ace1;  gap = 2'b11;  errs = 0;  cycles_both = 0;  cycles_conf = 0;
        n_req[0] = 0;  n_req[1] = 0;  n_gnt[0] = 0;  n_gnt[1] = 0;  rctx = 0;  rbase = 0;
        for (int c = 0; c < 2; c++) for (int r = 0; r < 8; r++) for (int q = 0; q < 4; q++) gold[c][r][q] = 'x;
        for (int c = 0; c < 2; c++) for (int s = 0; s < 3; s++) evp[c][s] = '0;
        repeat (3) tick();
        rst_n = 1;
        for (phase = 0; phase < 4; phase++) begin
            lmap   = phase[0] ? 2'b10 : 2'b01;                    // ports: context 0 map + 1 S, or the reverse
            l_seq0 = phase[1] ? 16'd9 : 16'd5;                    // tile age: context 0 older, or context 1 older
            l_seq1 = phase[1] ? 16'd5 : 16'd9;
            n_req[0] = 0;  n_req[1] = 0;  n_gnt[0] = 0;  n_gnt[1] = 0;
            // the rows of a phase are written afresh: the readback covers every row (400 map lines = 100 rows, 400 S words)
            while (n_gnt[0] < NREQ || n_gnt[1] < NREQ) tick();
            repeat (6) tick();
            if (n_gnt[0] != NREQ || n_gnt[1] != NREQ) begin errs++; $display("QB_LB_TB ERR grants %0d %0d", n_gnt[0], n_gnt[1]); end
            readback();
        end
        rdw();
        $display("QB_LB_TB phases 4 requests %0d per context and phase, cycles with both contexts requesting %0d (map + S: %0d) err %0d %s",
                 NREQ, cycles_both, cycles_conf, errs, errs == 0 && cycles_conf > 0 ? "PASS" : "FAIL");
        $finish;
    end
    initial begin #50000000; $display("QB_LB_TB timeout FAIL"); $finish; end
endmodule

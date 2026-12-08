// qf_seq: the sequencer of the binary16-activation QC accelerator.  It owns the layer table (32 descriptors of 49 b)
// and issues, cycle by cycle, the command stream of one image: the records of fp16acc.compile.schedule (`commands`),
// one per cycle and pass by pass, then the head start.  Every output is a register.
//
// Descriptor: [14:0] wbase, [24:15] pbase, [30:25] G-1, [36:31] R-1, [38:37] HL (H = W = 4 << HL), [39] stride2 s,
// [41:40] src, [43:42] dst, [45:44] res, [46] res_en, [47] relu, [48] last.  Passes run from address 0 up to and
// including the first descriptor with last = 1.
// Pass: groups (y, t, r) for y = 0, 1+s, .. < H, t < NT (2 if H = 32), r < R, each of GL = max(G, 16) cycles c, then
// a flush group of 16 cycles.  Chunk part (c < G, not in the flush group): rd_word[k] = c H + y - 1 + k (mod 256),
// rd_rmask[k] = (0 <= y - 1 + k < H), w_addr = wbase + r G + c.  Drain part (c < 16, from the second group on, for the
// previous group y', t', r'): ln_vld for c < NP = min(H, 16) and (s = 0 or c even),
// tag = {last, dst, r' Hout + (y' >> s), (16 t' + c) >> s}, p_addr = pbase + r', rs_word = r' H + y',
// rs_col = 16 t' + c; tag.last on the last laned cycle of the flush group.  Every address is a counter or an
// accumulator (no multiplier): wrow = wbase + r G (+G per r), rw0 = c H + y - 1 (+H per cycle),
// tw = r Hout + (y >> s) (+Hout per r), rsw = r H + y (+H per r), pa = pbase + r.
//
// Control (state register st, idle is its own register):
//   IDLE   idle = 1; lt_we writes the table, go is honoured (both ignored in every other state).
//   LOAD   reads the descriptor of pass pidx (cycle 1: table -> dsc; from cycle 2 the derived fields and the walk
//          counters are valid), waits for the gate, then RUN (or HPULSE after the pass with last = 1).  Gate: after go
//          (cycle t0) a - t0 >= GO_WAIT - 2, after the accepted wr_last (cycle t) a - t >= WR_LAT - 2 (a = launch
//          cycle; the first command reaches the ports 2 cycles later: walk register + output register).
//   RUN    one walk step per cycle (c, flush, y, t, r and the accumulators; prev* = the group being drained); after
//          the flush group's last cycle -> LOAD of pass pidx + 1.
//   HPULSE head_start (at the ports in the next cycle); HEAD1 waits for head_busy = 1, HEAD0 for head_busy = 0, then
//          IDLE (idle = 1 from the next cycle).
//   wr_last is accepted from the cycle after the tag.last command is at the ports (wr_arm, set from the output
//   registers) until the launch; an earlier or a second pulse is ignored.
// Timing in cycles: start (go -> first command) = max(GO_WAIT, 4); barrier: first command of the next pass (or
// head_start) at max(t + WR_LAT, t + 3, F + 3), F = the flush group's last cycle (contract: within
// [max(t + WR_LAT, F + 1), + 8]).
// rst_n (synchronous): IDLE, idle = 1, every enable and head_start 0, the gate cleared; the table keeps its contents.
//
// Table: `lt`, 32 x 49 written only in IDLE and read in LOAD into the register dsc: distributed RAM (LUT RAM: one
// write port, the read address pidx a register, the read data registered = dsc, which holds the running pass).
// Stages: table read (dsc) -> walk registers (counters, accumulators, derived fields) -> output registers.  The
// deepest path is one 15-b add (w_addr = wrow + c) or the 6-b group-end compare driving the walk enables.
// Estimate [E] (yosys synth_xilinx, not Vivado): 184 LUT + 4 RAM32M16 (32 LUTM, the table), 296 FF (dsc 49, walk
// ~130, outputs 98, control ~20), 40 CARRY4-equivalents.
module qf_seq
    import qf_mem_pkg::WR_LAT, qf_mem_pkg::SEQ_GO_WAIT;
#(
    parameter int GO_WAIT = SEQ_GO_WAIT
) (
    input  logic            clk,
    input  logic            rst_n,
    input  logic            lt_we,
    input  logic [4:0]      lt_addr,
    input  logic [48:0]     lt_data,
    input  logic            go,
    output logic            idle,
    output logic            pe_valid,
    output logic            pe_first,
    output logic            rd_en,
    output logic [1:0]      rd_map,
    output logic [2:0][7:0] rd_word,
    output logic [2:0]      rd_rmask,
    output logic            rd_tile,
    output logic [1:0]      rd_hl,
    output logic [14:0]     w_addr,
    output logic            pe_capture,
    output logic            pe_shift,
    output logic            ln_vld,
    output logic [15:0]     ln_tag,
    output logic            ln_relu,
    output logic [9:0]      p_addr,
    output logic            rs_en,
    output logic [1:0]      rs_map,
    output logic [7:0]      rs_word,
    output logic [4:0]      rs_col,
    input  logic            wr_last,
    output logic            head_start,
    input  logic            head_busy
);
    // gate thresholds on a - t (the counter gcnt is 1 in the cycle after go / wr_last, so a threshold of 1 is met
    // at once)
    localparam int GO_TH = GO_WAIT > 3 ? GO_WAIT - 2 : 1;
    localparam int WR_TH = WR_LAT > 3 ? WR_LAT - 2 : 1;
    localparam int GMAX  = GO_TH > WR_TH ? GO_TH : WR_TH;
    localparam int GW    = $clog2(GMAX + 2);

    if (GO_WAIT < 1) begin : g_go_wait_below_1
        $fatal(1, "qf_seq: GO_WAIT = %0d, must be >= 1", GO_WAIT);
    end

    typedef enum logic [2:0] {S_IDLE, S_LOAD, S_RUN, S_HPULSE, S_HEAD1, S_HEAD0} state_t;
    state_t st;

    // ---- layer table (LUT RAM) and the descriptor register
    (* ram_style = "distributed" *) logic [48:0] lt [32];
    logic [48:0] dsc;
    logic [4:0]  pidx;                      // pass being loaded / run
    always_ff @(posedge clk) begin : table_wr
        if (lt_we && idle) lt[lt_addr] <= lt_data;
    end
    always_ff @(posedge clk) begin : table_rd
        if (st == S_LOAD) dsc <= lt[pidx];
    end
    wire [14:0] d_wbase = dsc[14:0];
    wire [9:0]  d_pbase = dsc[24:15];
    wire [5:0]  d_gm1   = dsc[30:25];
    wire [5:0]  d_rm1   = dsc[36:31];
    wire [1:0]  d_hl    = dsc[38:37];
    wire        d_s     = dsc[39];
    wire [1:0]  d_src   = dsc[41:40];
    wire [1:0]  d_dst   = dsc[43:42];
    wire [1:0]  d_res   = dsc[45:44];
    wire        d_res_en = dsc[46];
    wire        d_relu  = dsc[47];
    wire        d_last  = dsc[48];

    // ---- derived fields, registered in LOAD (valid from its second cycle on)
    logic [6:0] g;                          // G
    logic [5:0] h, hout;                    // H, H >> s
    logic [4:0] hm1, ylast;                 // H - 1, last group row H - 1 - s
    logic [5:0] glm1;                       // GL - 1 = max(G, 16) - 1
    logic       nt2;                        // two tiles (H = 32)
    logic [3:0] npm1, lastc;                // NP - 1, last laned cycle NP - 1 - s
    always_ff @(posedge clk) begin : derive
        if (st == S_LOAD) begin
            g     <= {1'b0, d_gm1} + 7'd1;
            h     <= 6'd4 << d_hl;
            hout  <= (6'd4 << d_hl) >> d_s;
            hm1   <= 5'((6'd4 << d_hl) - 6'd1);
            ylast <= 5'((6'd4 << d_hl) - 6'd1 - {5'd0, d_s});
            glm1  <= d_gm1 < 6'd15 ? 6'd15 : d_gm1;
            nt2   <= d_hl == 2'd3;
            npm1  <= d_hl == 2'd0 ? 4'd3 : d_hl == 2'd1 ? 4'd7 : 4'd15;
            lastc <= (d_hl == 2'd0 ? 4'd3 : d_hl == 2'd1 ? 4'd7 : 4'd15) - {3'd0, d_s};
        end
    end

    // ---- gate: go / wr_last seen and the cycles since
    logic          dv;                      // dsc holds the descriptor of pidx
    logic          gseen, gsel_go, wr_arm;
    logic [GW-1:0] gcnt;
    wire gate_ok = gseen && (gsel_go ? gcnt >= GW'(GO_TH) : gcnt >= GW'(WR_TH));
    wire launch  = st == S_LOAD && dv && gate_ok;
    always_ff @(posedge clk) begin : gate
        if (!rst_n) begin
            gseen  <= 1'b0;
            wr_arm <= 1'b0;
        end else if (st == S_IDLE) begin
            wr_arm  <= 1'b0;
            gseen   <= go;
            gsel_go <= 1'b1;
            gcnt    <= GW'(1);
        end else if (launch) begin
            gseen   <= 1'b0;
            wr_arm  <= 1'b0;
            gsel_go <= 1'b0;
        end else begin
            if (ln_vld && ln_tag[15]) wr_arm <= 1'b1;
            if (wr_arm && wr_last && !gseen) begin
                gseen <= 1'b1;
                gcnt  <= GW'(1);
            end else if (gseen && gcnt != '1) begin
                gcnt  <= gcnt + GW'(1);
            end
        end
    end

    // ---- walk: group counters, accumulators of the current group, registers of the previous (drained) group
    logic [5:0]  c;
    logic        flush, hasprev, t, pt;
    logic [4:0]  y;
    logic [5:0]  r;
    logic [14:0] wrow;                      // wbase + r G
    logic [9:0]  pa, ppa;                   // pbase + r
    logic [7:0]  tw, ptw;                   // r Hout + (y >> s)
    logic [7:0]  rsw, prsw;                 // r H + y
    logic [7:0]  rw0;                       // c H + y - 1
    wire         gend = flush ? c == 6'd15 : c == glm1;
    wire [4:0]   ynx  = y + 5'd1 + {4'd0, d_s};
    wire [7:0]   y8   = {3'd0, y};
    wire [7:0]   ynx8 = {3'd0, ynx};
    always_ff @(posedge clk) begin : walk
        if (st == S_LOAD) begin
            c       <= 6'd0;
            flush   <= 1'b0;
            hasprev <= 1'b0;
            y       <= 5'd0;
            t       <= 1'b0;
            r       <= 6'd0;
            wrow    <= d_wbase;
            pa      <= d_pbase;
            tw      <= 8'd0;
            rsw     <= 8'd0;
            rw0     <= 8'hFF;
        end else if (st == S_RUN) begin
            if (!gend) begin
                c   <= c + 6'd1;
                rw0 <= rw0 + {2'd0, h};
            end else begin
                c <= 6'd0;
                if (!flush) begin
                    hasprev <= 1'b1;
                    ptw     <= tw;
                    prsw    <= rsw;
                    ppa     <= pa;
                    pt      <= t;
                    if (r != d_rm1) begin : next_r
                        r    <= r + 6'd1;
                        wrow <= wrow + {8'd0, g};
                        pa   <= pa + 10'd1;
                        tw   <= tw + {2'd0, hout};
                        rsw  <= rsw + {2'd0, h};
                        rw0  <= y8 - 8'd1;
                    end else begin : next_ty
                        r    <= 6'd0;
                        wrow <= d_wbase;
                        pa   <= d_pbase;
                        if (nt2 && !t) begin
                            t   <= 1'b1;
                            tw  <= y8 >> d_s;
                            rsw <= y8;
                            rw0 <= y8 - 8'd1;
                        end else begin
                            t <= 1'b0;
                            if (y == ylast) begin
                                flush <= 1'b1;
                            end else begin
                                y   <= ynx;
                                tw  <= ynx8 >> d_s;
                                rsw <= ynx8;
                                rw0 <= ynx8 - 8'd1;
                            end
                        end
                    end
                end
            end
        end
    end

    // ---- control
    logic was_last;                         // the pass just run had last = 1
    always_ff @(posedge clk) begin : fsm
        if (!rst_n) begin
            st   <= S_IDLE;
            idle <= 1'b1;
        end else begin
            case (st)
                S_IDLE: if (go) begin
                    st       <= S_LOAD;
                    idle     <= 1'b0;
                    dv       <= 1'b0;
                    pidx     <= 5'd0;
                    was_last <= 1'b0;
                end
                S_LOAD: begin
                    dv <= 1'b1;
                    if (launch) st <= was_last ? S_HPULSE : S_RUN;
                end
                S_RUN: if (gend && flush) begin
                    st       <= S_LOAD;
                    dv       <= 1'b0;
                    pidx     <= pidx + 5'd1;
                    was_last <= d_last;
                end
                S_HPULSE: st <= S_HEAD1;
                S_HEAD1:  if (head_busy) st <= S_HEAD0;
                S_HEAD0:  if (!head_busy) begin
                    st   <= S_IDLE;
                    idle <= 1'b1;
                end
                default: st <= S_IDLE;
            endcase
        end
    end

    // ---- output registers: the command of the walk state
    wire run   = st == S_RUN;
    wire chunk = run && !flush && c <= d_gm1;
    wire drain = run && hasprev && c[5:4] == 2'd0;
    wire lnv   = drain && c[3:0] <= npm1 && !(d_s && c[0]);
    always_ff @(posedge clk) begin : cmd_en
        if (!rst_n) begin
            {pe_valid, rd_en, pe_first, pe_capture, pe_shift, ln_vld, rs_en, head_start} <= '0;
        end else begin
            pe_valid   <= chunk;
            rd_en      <= chunk;
            pe_first   <= chunk && c == 6'd0;
            pe_capture <= drain && c == 6'd0;
            pe_shift   <= drain && c != 6'd0;
            ln_vld     <= lnv;
            rs_en      <= lnv && d_res_en;
            head_start <= st == S_HPULSE;
        end
    end
    always_ff @(posedge clk) begin : cmd_fields
        rd_map   <= d_src;
        for (int k = 0; k < 3; k++) begin : word
            rd_word[k] <= rw0 + 8'(k);
        end
        rd_rmask <= {y != hm1, 1'b1, y != 5'd0};
        rd_tile  <= t;
        rd_hl    <= d_hl;
        w_addr   <= wrow + {9'd0, c};
        ln_tag   <= {flush && c[3:0] == lastc, d_dst, ptw, d_s ? {1'b0, pt, c[3:1]} : {pt, c[3:0]}};
        ln_relu  <= d_relu;
        p_addr   <= ppa;
        rs_map   <= d_res;
        rs_word  <= prsw;
        rs_col   <= {pt, c[3:0]};
    end
endmodule

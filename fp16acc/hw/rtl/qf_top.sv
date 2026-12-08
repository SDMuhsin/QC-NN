// qf_top: the binary16-activation QC ResNet-18 accelerator behind the port registers of qf_chip.  It wires the five
// blocks (qf_seq, qf_maps, qf_core, qf_head and the WGT / PAR memories, qf_ram) and adds only the host write stage,
// the alignment delays and the reset copies.  Ports = those of qf_chip; rst_n is synchronous (qf_chip's reset root).
//
// Host port (formats: fp16acc/compile/layout.py): h_sel 0 layer table (qf_seq), 1 WGT {addr[14:0], data[71:0]},
// 2 PAR {addr[11:0] = {word[9:0], slice[1:0]}, data[111:0]}, 3 FC weights, 4 FC bias (qf_head), 5 image -> map R
// (addr[9:0] = {y, x}: word y, column x, data[127:0]).  A write or h_go is taken only while st_idle = 1 and no
// accepted go is in flight; this gate (H below) is the only one in qf_top (qf_seq gates its table and go as well;
// qf_chip's port gate in front of it matches the host's one-cycle-late view of st_idle).
// st_idle = qf_seq.idle AND rdy: rdy is 0 while the reset root is low and RDY_D cycles after, so a host that waits for
// st_idle = 1 never writes into a block still in reset.
//
// Stages (F = qf_mem_pkg::FETCH_LAT; a qf_seq command is at the qf_seq output registers in cycle c):
//   H     host write stage (HOST_REG = 1): per-memory write enables (sel decoded, gated), address, data, go.
//   maps  rd_* / rs_* straight from qf_seq (while head_busy the pixel-read port carries the head's x_en / x_word /
//         x_col on map X); win16 / rs_data in cycle c + F, registered inside qf_maps.
//   WGT   32 768 x 72 b qf_ram, read address w_addr, enable pe_valid; PAR 4 x qf_ram 1 024 x 112 b (one per host slice:
//         channel 2 s at [55:0], 2 s + 1 at [111:56] of slice s), address p_addr, enable ln_vld.  Padding to F: MEM_PRE
//         address / enable registers in front of the RAM pins, RAM_LAT inside qf_ram, MEM_POST data registers after
//         the RAM output register (MEM_PRE + RAM_LAT + MEM_POST = F): cd / ln_par arrive in cycle c + F.
//   ctl   pe_valid / pe_first / pe_capture / pe_shift / ln_vld: F registers with reset; ln_tag / ln_relu: F registers
//         without reset (SRL).  ln_res = rs_data (0 when rs_en was 0).
//   core  qf_core, qf_pkg::qf_core_lat() cycles: y_vld / y_tag / y / y_sat from its output register in cycle
//         c + F + qf_core_lat() = the core write cw_* at the qf_maps write port (the write mux is one LUT level in
//         front of the qf_maps port register; wr_last = cw_vld & y_tag[15] in that same cycle).
//   Budget of one command: c -> write port c + F + qf_core_lat() = c + 6 + 22 = c + 28; the RAM is written
//   MAPS_WR_REG cycles later; a read of it is allowed from c + 28 + WR_LAT (qf_seq's barrier).
// Go -> first command: go reaches qf_seq HOST_REG cycles after it entered qf_top, and qf_seq (GO_WAIT =
// qf_mem_pkg::SEQ_GO_WAIT) issues the first command SEQ_GO_WAIT .. SEQ_GO_WAIT + 8 cycles after that.  The last host
// write before go entered at least one cycle earlier and is at the qf_maps write port HOST_REG cycles after entry, so
// it is readable from (go at qf_seq) - 1 + WR_LAT on.  Checked at elaboration: HOST_REG + WR_LAT <= SEQ_GO_WAIT; the
// margin is SEQ_GO_WAIT - WR_LAT + 1 = 15 cycles (WGT / PAR writes land at their RAM as early and are read MEM_PRE
// cycles after a command, later still).
// Reset: one register copy of rst_n per block group (seq, core, head, top glue), all at the same depth (skew 0);
// qf_maps and the RAMs have no reset.  Data delay lines have no reset; valids / enables do.
//
// Resources [E] (facts: qf_col 208 779 LUT / 247 994 FF after synthesis; the rest estimates):
//   qf_core ~261 k LUT, ~272 k FF, 16 DSP48E2; qf_maps ~25 k LUT, ~29 k FF, 576 RAMB36; qf_head ~1.6 k LUT, ~2.5 k FF,
//   16 DSP48E2, 16 RAMB36 + 1 RAMB18; qf_seq ~0.2 k LUT, ~0.3 k FF; this module: WGT 64 RAMB36, PAR 16 RAMB36, ~0.7 k
//   LUT (write mux 140, pixel-port mux 15, F-deep data lines as SRL ~0.5 k, decode), ~0.6 k FF (H 160, controls 30,
//   memory pads / delay-line ends ~0.4 k).  Chip ~289 k LUT, ~305 k FF, 672 RAMB36 + 1 RAMB18, 32 DSP48E2, 0 URAM.
module qf_top
    import qf_mem_pkg::*;
    import qf_pkg::qf_core_lat;
(
    input  logic          clk,
    input  logic          rst_n,
    input  logic          h_we,
    input  logic [2:0]    h_sel,
    input  logic [15:0]   h_addr,
    input  logic [127:0]  h_data,
    input  logic          h_go,
    output logic          st_idle,
    output logic          lo_vld,
    output logic [6:0]    lo_idx,
    output logic [63:0]   lo_val,
    output logic          err
);
    localparam int HOST_REG = 1;                       // H: host port -> memory write ports / qf_seq go
    localparam int MEM_PRE  = 1;                       // WGT / PAR address and enable registers
    localparam int MEM_POST = FETCH_LAT - RAM_LAT - MEM_PRE;
    localparam int RST_TREE = 1;                       // reset copies between rst_n and the blocks
    localparam int RDY_D    = RST_TREE + 2;            // rst_n high -> st_idle may rise (tree + 2 cycles margin)
    localparam int F        = FETCH_LAT;

    if (HOST_REG + WR_LAT > SEQ_GO_WAIT) begin : g_go_wait_chk
        $fatal(1, "qf_top: host write latency %0d + WR_LAT %0d > SEQ_GO_WAIT %0d", HOST_REG, WR_LAT, SEQ_GO_WAIT);
    end
    if (MEM_POST < 1 || HOST_REG != 1 || RST_TREE != 1) begin : g_stage_chk
        $fatal(1, "qf_top: the code has one H register and one reset copy, and needs MEM_POST >= 1 (%0d)", MEM_POST);
    end

    // ---- reset copies, one per block group
    (* keep = "true" *) logic rst_seq, rst_core, rst_head, rst_glue;
    always_ff @(posedge clk) begin : rst_tree
        rst_seq  <= rst_n;
        rst_core <= rst_n;
        rst_head <= rst_n;
        rst_glue <= rst_n;
    end

    logic [RDY_D-1:0] rdy;
    always_ff @(posedge clk) begin : rdy_line
        if (!rst_n) rdy <= '0;
        else        rdy <= {rdy[RDY_D-2:0], 1'b1};
    end

    logic seq_idle;
    assign st_idle = seq_idle && rdy[RDY_D-1];

    // ---- H: the host gate (the only one in qf_top) and the host write registers
    logic         go_h;                                // accepted go, on its way to qf_seq
    wire          host_ok = st_idle && !go_h;
    logic         lt_we_h, wgt_we_h, fcw_we_h, fcb_we_h, img_we_h;
    logic [3:0]   par_we_h;
    logic [14:0]  addr_h;                              // the widest host address is WGT's 15 b
    logic [127:0] data_h;
    /* verilator lint_off UNUSEDSIGNAL */
    wire          addr_top = h_addr[15];               // no host memory decodes address bit 15
    /* verilator lint_on UNUSEDSIGNAL */
    always_ff @(posedge clk) begin : host_stage
        addr_h <= h_addr[14:0];
        data_h <= h_data;
        if (!rst_glue) begin
            {go_h, lt_we_h, wgt_we_h, fcw_we_h, fcb_we_h, img_we_h} <= '0;
            par_we_h <= '0;
        end else begin
            go_h     <= h_go && host_ok;
            lt_we_h  <= h_we && host_ok && h_sel == 3'd0;
            wgt_we_h <= h_we && host_ok && h_sel == 3'd1;
            for (int s = 0; s < 4; s++) begin : par_slice
                par_we_h[s] <= h_we && host_ok && h_sel == 3'd2 && h_addr[1:0] == 2'(s);
            end
            fcw_we_h <= h_we && host_ok && h_sel == 3'd3;
            fcb_we_h <= h_we && host_ok && h_sel == 3'd4;
            img_we_h <= h_we && host_ok && h_sel == 3'd5;
        end
    end

    // ---- sequencer
    logic            pe_valid, pe_first, pe_capture, pe_shift, ln_vld, ln_relu;
    logic            rd_en, rd_tile, rs_en, wr_last, head_start, head_busy;
    logic [1:0]      rd_map, rd_hl, rs_map;
    logic [2:0][7:0] rd_word;
    logic [2:0]      rd_rmask;
    logic [14:0]     w_addr;
    logic [15:0]     ln_tag;
    logic [9:0]      p_addr;
    logic [7:0]      rs_word;
    logic [4:0]      rs_col;
    qf_seq u_seq (
        .clk, .rst_n(rst_seq), .lt_we(lt_we_h), .lt_addr(addr_h[4:0]), .lt_data(data_h[48:0]), .go(go_h),
        .idle(seq_idle), .pe_valid, .pe_first, .rd_en, .rd_map, .rd_word, .rd_rmask, .rd_tile, .rd_hl, .w_addr,
        .pe_capture, .pe_shift, .ln_vld, .ln_tag, .ln_relu, .p_addr, .rs_en, .rs_map, .rs_word, .rs_col,
        .wr_last, .head_start, .head_busy);

    // ---- map store: window read from qf_seq, pixel read from qf_seq or (while busy) the head, write mux
    logic                  x_en;
    logic [7:0]            x_word;
    logic [4:0]            x_col;
    logic [3*18*8*16-1:0]  win16;
    logic [127:0]          rs_data;
    logic                  cw_vld;
    logic [1:0]            cw_map;
    logic [7:0]            cw_word;
    logic [4:0]            cw_col;
    logic [127:0]          cw_data;
    logic [15:0]           y_tag;
    logic                  y_sat;
    assign cw_map  = y_tag[14:13];
    assign cw_word = y_tag[12:5];
    assign cw_col  = y_tag[4:0];
    assign wr_last = cw_vld && y_tag[15];
    qf_maps u_maps (
        .clk, .rd_en, .rd_map, .rd_word, .rd_rmask, .rd_tile, .rd_hl, .win16,
        .rs_en(head_busy ? x_en : rs_en), .rs_map(head_busy ? 2'd0 : rs_map), .rs_word(head_busy ? x_word : rs_word),
        .rs_col(head_busy ? x_col : rs_col), .rs_data,
        .wr_vld(cw_vld || img_we_h), .wr_map(cw_vld ? cw_map : 2'd2), .wr_word(cw_vld ? cw_word : {3'd0, addr_h[9:5]}),
        .wr_col(cw_vld ? cw_col : addr_h[4:0]), .wr_data(cw_vld ? cw_data : data_h));

    // ---- WGT / PAR memories: MEM_PRE address registers, qf_ram (RAM_LAT), MEM_POST data registers
    logic        wren_p, pren_p;
    logic [14:0] wa_p;
    logic [9:0]  pa_p;
    always_ff @(posedge clk) begin : mem_pre
        wa_p <= w_addr;
        pa_p <= p_addr;
        if (!rst_glue) {wren_p, pren_p} <= 2'b00;
        else           {wren_p, pren_p} <= {pe_valid, ln_vld};
    end

    logic [71:0]    wgt_q;
    logic [8*56-1:0] par_q;
    qf_ram #(.W(72), .N(32768)) u_wgt (
        .clk, .ren(wren_p), .ra(wa_p), .q(wgt_q), .we(wgt_we_h), .wa(addr_h), .wd(data_h[71:0]));
    for (genvar s = 0; s < 4; s++) begin : g_par
        qf_ram #(.W(112), .N(1024)) u_par (
            .clk, .ren(pren_p), .ra(pa_p), .q(par_q[112*s +: 112]), .we(par_we_h[s]), .wa(addr_h[11:2]),
            .wd(data_h[111:0]));
    end

    logic [71:0]     cd_d  [MEM_POST];
    logic [8*56-1:0] par_d [MEM_POST];
    always_ff @(posedge clk) begin : mem_post
        cd_d[0]  <= wgt_q;
        par_d[0] <= par_q;
        for (int j = 1; j < MEM_POST; j++) begin : stage
            cd_d[j]  <= cd_d[j-1];
            par_d[j] <= par_d[j-1];
        end
    end

    // ---- controls (reset) and tag / relu (no reset) delayed F, to meet win16
    logic [4:0]  ctl_d [F];                            // {pe_valid, pe_first, pe_capture, pe_shift, ln_vld}
    logic [16:0] tg_d  [F];                            // {ln_relu, ln_tag}
    always_ff @(posedge clk) begin : ctl_line
        if (!rst_glue) begin
            for (int j = 0; j < F; j++) begin : clr
                ctl_d[j] <= '0;
            end
        end else begin
            ctl_d[0] <= {pe_valid, pe_first, pe_capture, pe_shift, ln_vld};
            for (int j = 1; j < F; j++) begin : stage
                ctl_d[j] <= ctl_d[j-1];
            end
        end
    end
    always_ff @(posedge clk) begin : tag_line
        tg_d[0] <= {ln_relu, ln_tag};
        for (int j = 1; j < F; j++) begin : stage
            tg_d[j] <= tg_d[j-1];
        end
    end

    // ---- datapath core; its output is the core write
    qf_core u_core (
        .clk, .rst_n(rst_core), .win16, .cd(cd_d[MEM_POST-1]),
        .pe_valid(ctl_d[F-1][4]), .pe_first(ctl_d[F-1][3]), .pe_capture(ctl_d[F-1][2]), .pe_shift(ctl_d[F-1][1]),
        .ln_vld(ctl_d[F-1][0]), .ln_tag(tg_d[F-1][15:0]), .ln_relu(tg_d[F-1][16]), .ln_par(par_d[MEM_POST-1]),
        .ln_res(rs_data), .y_vld(cw_vld), .y_tag, .y(cw_data), .y_sat);

    always_ff @(posedge clk) begin : err_reg
        if (!rst_glue) err <= 1'b0;
        else           err <= err || (cw_vld && y_sat);
    end

    // ---- head: pooling + FC on map X, FC memories written by the host
    qf_head u_head (
        .clk, .rst_n(rst_head), .start(head_start), .busy(head_busy), .x_en, .x_word, .x_col, .x_data(rs_data),
        .fcw_we(fcw_we_h), .fcw_addr(addr_h[12:0]), .fcw_data(data_h[63:0]),
        .fcb_we(fcb_we_h), .fcb_addr(addr_h[6:0]), .fcb_data(data_h[47:0]),
        .lo_vld, .lo_idx, .lo_val);

`ifndef SYNTHESIS
    // The checks run once a reset has been seen and rdy has filled after it (rdy needs RDY_D edges of rst_n = 1, so
    // power-up values of the registers, random in simulation, cannot trigger them); rst_seen is the one simulation
    // variable with a declared start value.
    /* verilator lint_off PROCASSINIT */
    logic rst_seen = 1'b0;
    /* verilator lint_on PROCASSINIT */
    always_ff @(posedge clk) begin : chk_arm
        if (!rst_n) rst_seen <= 1'b1;
    end
    always_ff @(posedge clk) begin : chk_host
        if (rst_seen && rdy[RDY_D-1]) begin
            if (cw_vld && img_we_h) $error("qf_top: a core write and a host image write in one cycle");
            if (!seq_idle && (lt_we_h || wgt_we_h || |par_we_h || fcw_we_h || fcb_we_h || img_we_h))
                $error("qf_top: a host write accepted while not idle");
        end
    end
`endif
endmodule

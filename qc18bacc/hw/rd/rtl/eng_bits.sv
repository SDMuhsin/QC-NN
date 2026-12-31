// eng_bits: binary map assembler of the binary layer engine eng_bin.  The per-PE lane stages (eng_bl / eng_tl) deliver the compare bits of a finished group (8 channels, one byte)
// with the group's global index and the pixel tag.  Every PE writes its own bytes into its own small distributed RAMs: the PE-wide write mux and the map-bit
// flip-flops of a shared map store are gone, the read side keeps one NPE-wide 32 b AND-OR select (and the range compares that form it, register sel1).  There are four byte
// banks per PE, bank j = the groups with index mod 4 = j, entry {pixel bank, group / 4}.  The 32-channel word w of the output stream (ob: the window input words of the next layer,
// channel 32 w + 8 j + i = bit i of group 4 w + j, pixel raster order) is then one read of bank j of the PE that owns group 4 w + j, per byte lane j: a word per cycle, the rate of
// the stream.  The owner of a group is the PE whose range [gbase, gbase + nout) holds it (the PEs hold consecutive groups): the lane select of the next word is registered, the byte
// of every PE is masked by it and OR-ed.  A pixel is complete when every PE that owns groups has delivered its last one (a completion counter per PE against the reader's pixel
// counter); the reader then streams its NW words.  Read pipeline: address / select register -> RAM read, owner mask -> output register (2 cycles), all stages advance together
// with the handshake (ob_rdy).  Credit: `bank_ok` = a bank is free for the next pixel; the engine pulses `pix_start` when it admits a pixel (pixel k uses bank k mod NOB: the PEs tag
// their k-th pixel with k mod NOB), a bank is freed when its last word has been read.  Needs COUT a multiple of 32 and at least 64, NOB a power of two.
// Only control state is reset (pixel counters, valid bits, credit); the RAMs and the data registers are not.
module eng_bits #(
    parameter int NPE  = 5,
    parameter int COUT = 64,
    parameter int NOB  = 2,
    parameter int NG   = COUT / 8,
    parameter int GWG  = $clog2(NG),
    parameter int XB   = (NOB > 1) ? $clog2(NOB) : 1,
    parameter int NW   = COUT / 32,
    parameter int WJ   = (NW > 1) ? $clog2(NW) : 1
) (
    input  logic            clk,
    input  logic            rst_n,
    input  logic            by_v [NPE],
    input  logic [GWG-1:0]  by_g [NPE],
    input  logic [XB-1:0]   by_x [NPE],
    input  logic [7:0]      by_d [NPE],
    input  logic [5:0]      cfg_gbase [NPE],
    input  logic [5:0]      cfg_nout [NPE],
    input  logic            pix_start,
    output logic            bank_ok,
    output logic            ob_vld,
    output logic [31:0]     ob_data,
    input  logic            ob_rdy
);
    localparam int CW = $clog2(NOB + 1);

    logic [XB:0]   rs;                             // pixel the reader works on (modulo 2 NOB); its bank = rs[XB-1:0]
    logic [WJ-1:0] w;                              // next word of that pixel
    logic [XB:0]   pc [NPE];                       // pixels completed by PE p (modulo 2 NOB): pc - rs in [0, NOB]
    logic          has_g [NPE];                    // PE p owns groups (cfg_nout != 0), registered
    logic [CW-1:0] cred;

    // ---- per-PE byte RAMs: bank j of PE p is written only by PE p
    logic [7:0]    rd [NPE][4];
    logic [XB+WJ-1:0] ra;
    for (genvar p = 0; p < NPE; p++) begin : g_pe
        for (genvar j = 0; j < 4; j++) begin : g_bank
            (* ram_style = "distributed" *) logic [7:0] mem [0:(1 << (XB + WJ)) - 1];
            always_ff @(posedge clk) if (by_v[p] && int'(by_g[p][1:0]) == j) mem[{by_x[p], by_g[p][GWG-1:2]}] <= by_d[p];
            assign rd[p][j] = mem[ra];
        end
        // the PE's last group and whether it owns groups, registered from the configuration (written by the program load only, long before
        // the first byte), so the completion strobe is one compare of by_g against a register
        logic [6:0] glast;
        always_ff @(posedge clk) begin
            glast    <= 7'(cfg_gbase[p]) + 7'(cfg_nout[p]) - 7'd1;
            has_g[p] <= (cfg_nout[p] != 6'd0);
        end
        wire last_g = by_v[p] && 7'(by_g[p]) == glast;
        always_ff @(posedge clk) begin
            if (!rst_n) pc[p] <= '0;
            else if (last_g) pc[p] <= pc[p] + 1'b1;
        end
    end

    // ---- reader: pixel rs is complete when every PE with groups has completed more pixels than the reader has finished
    logic pix_ok;
    always_comb begin
        pix_ok = 1'b0;                                              // before the program is loaded no PE owns a group: nothing to read
        for (int p = 0; p < NPE; p++) pix_ok |= has_g[p];
        for (int p = 0; p < NPE; p++) pix_ok &= !has_g[p] || (pc[p] != rs);
    end
    wire adv    = !ob_vld || ob_rdy;
    wire step   = adv && pix_ok;
    wire last_w = (int'(w) == NW - 1);

    // stage 1: read address and owner select of the word issued by `step`
    logic [XB+WJ-1:0] a1;
    logic             v1, l1;
    logic [NPE-1:0]   sel1 [4];
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            rs <= '0; w <= '0; v1 <= 1'b0; ob_vld <= 1'b0; cred <= CW'(NOB);
        end else begin
            cred <= cred - CW'(pix_start) + CW'(adv && v1 && l1);
            if (step) begin
                if (last_w) begin w <= '0; rs <= rs + 1'b1; end
                else w <= w + 1'b1;
            end
            if (adv) begin
                v1     <= step;
                ob_vld <= v1;
            end
        end
        if (adv) begin
            a1 <= {rs[XB-1:0], w};
            l1 <= last_w;
            for (int j = 0; j < 4; j++)
                for (int p = 0; p < NPE; p++)
                    sel1[j][p] <= (4 * int'(w) + j >= int'(cfg_gbase[p])) && (4 * int'(w) + j < int'(cfg_gbase[p]) + int'(cfg_nout[p]));
        end
    end
    assign ra = a1;

    // stage 2: the owner's byte of every lane
    logic [31:0] word;
    always_comb begin
        word = '0;
        for (int j = 0; j < 4; j++)
            for (int p = 0; p < NPE; p++)
                if (sel1[j][p]) word[8 * j +: 8] |= rd[p][j];
    end
    always_ff @(posedge clk) if (adv) ob_data <= word;
    assign bank_ok = (cred != '0);
endmodule

// eng_bits: binary map assembler of the binary layer engine eng_bin.  The per-PE lane stages (eng_bl) deliver the compare bits of a finished group (8 channels, one byte)
// with the group's index and the pixel tag; this module scatters the bytes of all PEs into NOB pixel banks (COUT flip-flops each) and, when all NG = COUT / 8 groups of the
// oldest pixel are in, streams it out as 32-channel slices (ob: the window input words of the next layer, channel 32 w + i = bit i of word w, pixel raster order).
// Credit: `bank_ok` = a bank is free for the next pixel; the engine pulses `pix_start` when it admits a pixel (pixel k uses bank k mod NOB: the PEs tag their k-th pixel with
// k mod NOB), a bank is freed when its last word has been taken.
module eng_bits #(
    parameter int NPE  = 5,
    parameter int COUT = 64,
    parameter int NOB  = 2,
    parameter int NG   = COUT / 8,
    parameter int GWG  = $clog2(NG),
    parameter int XW   = (NOB > 1) ? $clog2(NOB) : 1,
    parameter int NW   = COUT / 32,
    parameter int WJ   = (NW > 1) ? $clog2(NW) : 1
) (
    input  logic            clk,
    input  logic            rst_n,
    input  logic            by_v [NPE],
    input  logic [GWG-1:0]  by_g [NPE],
    input  logic [XW-1:0]   by_x [NPE],
    input  logic [7:0]      by_d [NPE],
    input  logic            pix_start,
    output logic            bank_ok,
    output logic            ob_vld,
    output logic [31:0]     ob_data,
    input  logic            ob_rdy
);
    logic [COUT-1:0]  bits [NOB];                  // bank b, group j = bits[b][8 j +: 8]
    logic [GWG:0]     cnt  [NOB];
    logic [XW-1:0]    hb;
    logic [WJ-1:0]    wj;
    logic [$clog2(NOB+1)-1:0] cred;

    wire last_w = (int'(wj) == NW - 1);
    assign ob_vld  = (int'(cnt[hb]) == NG);
    assign ob_data = bits[hb][32 * int'(wj) +: 32];
    wire   taken   = ob_vld && ob_rdy;
    assign bank_ok = (cred != '0);

    // one byte register per (bank, group): at most one PE finishes a given group of a pixel, so its write data is the AND-OR of the PEs' bytes (no priority chain)
    for (genvar b = 0; b < NOB; b++) begin : g_bank
        for (genvar j = 0; j < NG; j++) begin : g_grp
            logic       we;
            logic [7:0] d, q;
            always_comb begin
                we = 1'b0;
                d  = '0;
                for (int p = 0; p < NPE; p++)
                    if (by_v[p] && int'(by_x[p]) == b && int'(by_g[p]) == j) begin
                        we = 1'b1;
                        d |= by_d[p];
                    end
            end
            always_ff @(posedge clk) if (we) q <= d;
            assign bits[b][8 * j +: 8] = q;
        end
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            for (int b = 0; b < NOB; b++) cnt[b] <= '0;
            hb <= '0; wj <= '0; cred <= ($clog2(NOB+1))'(NOB);
        end else begin
            for (int b = 0; b < NOB; b++) begin
                int n;
                n = 0;
                for (int p = 0; p < NPE; p++) if (by_v[p] && int'(by_x[p]) == b) n++;
                cnt[b] <= cnt[b] + (GWG+1)'(n);
            end
            cred <= cred - ($clog2(NOB+1))'(pix_start) + ($clog2(NOB+1))'(taken && last_w);
            if (taken) begin
                if (last_w) begin
                    wj <= '0;
                    cnt[hb] <= '0;
                    hb <= (int'(hb) == NOB - 1) ? '0 : hb + 1'b1;
                end else wj <= wj + 1'b1;
            end
        end
    end
endmodule

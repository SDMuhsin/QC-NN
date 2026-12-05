// FPGA implementation of qb_top's / qb_head's / qb_seq's memories qbt_rfsp / qbt_rf2p (define QB_TECH compiles the
// behavioural ones of hw/rtl/qb_top.sv out; same module names, parameters and ports as asic/tech/qb_mem_tech.sv).
//   qbt_rfsp (1RW): block RAM in no-change mode (enable = ren | we; a write cycle holds q, as the behavioural model);
//                   the FC store 128 x 3232 (qb_head QB_HEAD_FW = 128) is UltraRAM.
//   qbt_rf2p (1R + 1W, per-bit write mask wm): block RAM, two copies of the array written alike: the read copy mr
//                   (port of ren / ra, read data registered on ren) and the old-word copy mo, read at wa in the write
//                   cycle.  The masks are bit-granular (single bits, every 8th bit, 16- / 32-bit fields), finer than the
//                   9-bit byte enables, so the write is a read-modify-write: the merged word (wd & wm | old & ~wm) is
//                   written one cycle later.  Forwarding keeps the behavioural timing: a write's old word is the
//                   previous write's merged word when it hits the same address the cycle before, and a read of the
//                   address whose delayed write lands in that cycle returns the merged word.  Same-address read +
//                   write in one cycle returns the old word (the macro / behavioural model: X; flagged by conf).
module qbt_rfsp #(parameter int W = 128, parameter int N = 128) (
    input  logic                 clk, ren, we,
    input  logic [$clog2(N)-1:0] a,
    input  logic [W-1:0]         wd,
    output logic [W-1:0]         q
);
    if (W == 128 && N == 3232) begin : g_u
        (* ram_style = "ultra" *) logic [W-1:0] mem [N];
        always_ff @(posedge clk) if (ren || we) begin
            if (we) mem[a] <= wd;
            else q <= mem[a];
        end
    end else begin : g_b
        (* ram_style = "block" *) logic [W-1:0] mem [N];
        always_ff @(posedge clk) if (ren || we) begin
            if (we) mem[a] <= wd;
            else q <= mem[a];
        end
    end
endmodule

module qbt_rf2p #(parameter int W = 128, parameter int N = 256) (
    input  logic                 clk, ren, we,
    input  logic [$clog2(N)-1:0] ra, wa,
    input  logic [W-1:0]         wd, wm,
    output logic [W-1:0]         q,
    output logic                 conf
);
    (* ram_style = "block" *) logic [W-1:0] mr [N];   // read copy
    (* ram_style = "block" *) logic [W-1:0] mo [N];   // old-word copy
    logic                 wp, fw, rf;                // write pending (lands this cycle), its old word = wl, q = qf
    logic [$clog2(N)-1:0] pa;
    logic [W-1:0]         pd, pm, po, wl, mw, qr, qf;
    assign conf = ren && we && ra == wa;
    assign mw = pd & pm | (fw ? wl : po) & ~pm;
    assign q = rf ? qf : qr;
    always_ff @(posedge clk) begin
        wp <= we;
        if (we) begin
            pa <= wa;  pd <= wd;  pm <= wm;  po <= mo[wa];  fw <= wp && pa == wa;
        end
        if (wp) begin
            mr[pa] <= mw;  mo[pa] <= mw;  wl <= mw;
        end
        if (ren) begin
            qr <= mr[ra];  rf <= wp && pa == ra;  qf <= mw;
        end
    end
endmodule

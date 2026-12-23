// tb_win_drv: producer + golden-patch checker of the window-former benches (tb_lpe / tb_lpe_i8 with WIN = 1; vectors of export_win.py, +dir=DIR).
//   producer : streams in.mem (one word of IW 32-b slices per line, win_lb contract) into the window, respecting in_rdy; +inpix=N [+inden=D] paces it at N / D cycles
//              per input pixel (0 = every cycle), the sustained rate of a producer layer.
//   checker  : every item a PE presents (a_sel / a_plane while the PE sequencer is valid) must find, AHEAD + 1 = 5 cycles later on a_in, the
//              golden 288-b patch of (pixel, chunk, plane) = act.mem word ((pix NCH + chunk) INB + plane), pixel = the one started (accepted
//              `acc_start`; the pixel counter is valid in the cycle row 0 is presented, 2 cycles after the start).  Counts deliveries / mismatches.
module tb_win_drv #(
    parameter int NPE    = 1,
    parameter int INB    = 1,
    parameter int IW     = 1,
    parameter int NSLP   = 2,
    parameter int MAXIN  = 1 << 20,
    parameter int MAXACT = 1 << 18
) (
    input  logic            clk,
    input  logic            rst_n,
    output logic            in_vld,
    output logic [32*IW-1:0] in_data,
    input  logic            in_rdy,
    input  logic            acc_start,
    input  logic [4:0]      a_sel   [NPE],
    input  logic [2:0]      a_plane [NPE],
    input  logic [287:0]    a_in    [NPE],
    input  logic            pe_v    [NPE]
);
    logic [32*IW-1:0] inm [0:MAXIN-1];
    logic [287:0] actm [0:MAXACT-1];
    string dir;
    integer nin, nch, pace, den, credit, ip, started, cur_pix, mism, delivered;
    logic st_d;
    logic [287:0] ex [NPE][5];
    logic         ev [NPE][5];
    logic [31:0]  cfg1 [0:1023];

    initial begin
        if (!$value$plusargs("dir=%s", dir)) $fatal(1, "+dir=DIR missing");
        if (!$value$plusargs("inpix=%d", pace)) pace = 0;
        if (!$value$plusargs("inden=%d", den)) den = 1;
        for (int i = 0; i < MAXIN; i++) inm[i] = 'x;
        $readmemh({dir, "/in.mem"}, inm);
        $readmemh({dir, "/act.mem"}, actm);
        $readmemh({dir, "/cfg.mem"}, cfg1);
        nch = cfg1[1];
        nin = 0;
        while (nin < MAXIN && !$isunknown(inm[nin])) nin++;
        ip = 0; credit = 0; started = 0; cur_pix = 0; mism = 0; delivered = 0; st_d = 1'b0;
    end

    wire want = (pace == 0) || (credit >= pace);
    assign in_vld  = rst_n && ip < nin && want && in_rdy;
    assign in_data = (ip < nin) ? inm[ip] : '0;

    always @(posedge clk) begin
        if (in_vld) ip <= ip + 1;
        credit <= (pace == 0) ? 0 : ((credit + NSLP * den - (in_vld ? pace : 0) > 2 * pace) ? 2 * pace : credit + NSLP * den - (in_vld ? pace : 0));
        st_d <= acc_start;
        if (st_d) begin cur_pix <= started; started <= started + 1; end
        for (int p = 0; p < NPE; p++) begin
            ev[p][0] <= pe_v[p];
            ex[p][0] <= actm[(cur_pix * nch + int'(a_sel[p])) * INB + int'(a_plane[p])];
            for (int k = 1; k < 5; k++) begin ev[p][k] <= ev[p][k-1]; ex[p][k] <= ex[p][k-1]; end
            if (ev[p][4]) begin
                delivered = delivered + 1;
                if (a_in[p] !== ex[p][4]) begin
                    mism = mism + 1;
                    if (mism < 10) $display("PATCH MISMATCH pe %0d t %0t", p, $time);
                end
            end
        end
    end
endmodule

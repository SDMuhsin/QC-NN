// Self-check bench of qf_maps.  The DUT is instantiated without parameters and only its ports are observed.
// Netlist mode (QBT_GLS; qc18bacc/fpga/run.sh blocksim): the DUT is the routed netlist module qf_maps (no
// parameters; Vivado writes the packed port rd_word as three 8-b ports \rd_word[2] , \rd_word[1] , \rd_word[0] ,
// so every port is connected by name).  No timescale of its own (the flow compiles at 1 us): the first input change comes after T0, i.e.
// after glbl's 100 ns power-on GSR.
//   +cfg       prints "QF_MAPS_CFG fetch <FETCH_LAT> wr <WR_LAT>" (qf_mem_pkg) and stops (the run script gives them
//              to gen_maps.py, which writes the same line to cfg.txt; a vector directory with another line is refused)
//   +vec=<d>   vectors of gen_maps.py in <d>: stim.txt per cycle the port inputs (hex); exp.txt per cycle, after its
//              clock edge, <win defined> <win16> <rs defined> <rs_data>
// Every 128-b word (window row, window column) of every defined win16 and every defined rs_data is compared (!==).
// Last line "QF_MAPS_TB vectors <N> checks <M> err <E> PASS|FAIL" (netlist mode: "QF_MAPS_TB GLS vectors ...");
// exits non-zero on FAIL (and, in RTL mode, on any assertion of the DUT: a contract violation stops the simulation).
module tb_qf_maps;
    import qf_mem_pkg::*;
    localparam int WINW = 3 * 18 * 8 * 16;
    localparam int T0   = 10;           // time units before the first input change
`ifdef QBT_GLS
    localparam string MODE = "GLS ";
`else
    localparam string MODE = "";
`endif

    logic               clk = 0;
    logic               rd_en, rd_tile, rs_en, wr_vld;
    logic [1:0]         rd_map, rd_hl, rs_map, wr_map;
    logic [2:0][7:0]    rd_word;
    logic [2:0]         rd_rmask;
    logic [7:0]         rs_word, wr_word;
    logic [4:0]         rs_col, wr_col;
    logic [127:0]       rs_data, wr_data;
    logic [WINW-1:0]    win16;

`ifdef QBT_GLS
    qf_maps u_dut (.clk, .rd_en, .rd_map, .\rd_word[2] (rd_word[2]), .\rd_word[1] (rd_word[1]),
                   .\rd_word[0] (rd_word[0]), .rd_rmask, .rd_tile, .rd_hl, .win16, .rs_en, .rs_map, .rs_word, .rs_col,
                   .rs_data, .wr_vld, .wr_map, .wr_word, .wr_col, .wr_data);
`else
    qf_maps u_dut (.*);
`endif

    logic [WINW-1:0] ew;
    logic [127:0]    er;
    int fs, fe, n, nchk, nerr, dw, dr;
    string vd;

    initial begin : run
        if ($test$plusargs("cfg")) begin : cfg
            $display("QF_MAPS_CFG fetch %0d wr %0d", FETCH_LAT, WR_LAT);
            $finish;
        end
        if (!$value$plusargs("vec=%s", vd)) $fatal(1, "need +vec=<vector directory>");
        fs = $fopen({vd, "/stim.txt"}, "r"); fe = $fopen({vd, "/exp.txt"}, "r");
        if (fs == 0 || fe == 0) $fatal(1, "cannot open %s/stim.txt, exp.txt", vd);
        n = 0; nchk = 0; nerr = 0;
        #T0;
        while ($fscanf(fs, "%h %h %h %h %h %h %h %h %h %h %h %h %h %h %h", rd_en, rd_map, rd_word, rd_rmask, rd_tile,
                       rd_hl, rs_en, rs_map, rs_word, rs_col, wr_vld, wr_map, wr_word, wr_col, wr_data) == 15)
        begin : cycle
            #5 clk = 1;
            #1;
            if ($fscanf(fe, "%d %h %d %h", dw, ew, dr, er) != 4) $fatal(1, "exp short at cycle %0d", n);
            if (dw != 0) begin : cmp_win
                for (int j = 0; j < 54; j++) begin : word
                    nchk++;
                    if (win16[128*j +: 128] !== ew[128*j +: 128]) begin : bad
                        nerr++;
                        if (nerr <= 10) $display("MISMATCH cycle %0d win row %0d col %0d got %h exp %h", n, j / 18,
                                                 j % 18, win16[128*j +: 128], ew[128*j +: 128]);
                    end
                end
            end
            if (dr != 0) begin : cmp_rs
                nchk++;
                if (rs_data !== er) begin : bad
                    nerr++;
                    if (nerr <= 10) $display("MISMATCH cycle %0d rs_data got %h exp %h", n, rs_data, er);
                end
            end
            #4 clk = 0;
            n++;
        end
        $display("QF_MAPS_TB %svectors %0d checks %0d err %0d %s", MODE, n, nchk, nerr,
                 (nerr == 0 && nchk > 0) ? "PASS" : "FAIL");
        if (nerr != 0 || nchk == 0) $fatal(1, "QF_MAPS_TB FAIL");
        $finish;
    end
endmodule

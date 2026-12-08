// Self-check bench of qf_maps (Verilator --binary).  The DUT is instantiated without parameters and only its ports
// are observed (the same bench runs on a routed netlist).
//   +lat              prints "QF_MAPS_LAT <FETCH_LAT> <WR_LAT>" (qf_mem_pkg) and stops; run_tb_maps.sh passes them
//                     to gen_maps.py
//   +stim=<f> +exp=<f> vectors of gen_maps.py: per cycle the port inputs (hex); per cycle, after its clock edge,
//                     <win defined> <win16> <rs defined> <rs_data>
// Every 128-b word (window row, window column) of every defined win16 and every defined rs_data is compared (!==).
// Prints "QF_MAPS_TB vectors <N> checks <M> err <E> PASS|FAIL"; exits non-zero on FAIL (and on any assertion of the
// DUT: a contract violation stops the simulation).
module tb_qf_maps;
    import qf_mem_pkg::*;
    localparam int WINW = 3 * 18 * 8 * 16;

    logic               clk = 0;
    logic               rd_en, rd_tile, rs_en, wr_vld;
    logic [1:0]         rd_map, rd_hl, rs_map, wr_map;
    logic [2:0][7:0]    rd_word;
    logic [2:0]         rd_rmask;
    logic [7:0]         rs_word, wr_word;
    logic [4:0]         rs_col, wr_col;
    logic [127:0]       rs_data, wr_data;
    logic [WINW-1:0]    win16;

    qf_maps u_dut (.*);

    logic [WINW-1:0] ew;
    logic [127:0]    er;
    int fs, fe, n, nchk, nerr, dw, dr;
    string sf, ef;

    initial begin : run
        if ($test$plusargs("lat")) begin : lat
            $display("QF_MAPS_LAT %0d %0d", FETCH_LAT, WR_LAT);
            $finish;
        end
        if (!$value$plusargs("stim=%s", sf) || !$value$plusargs("exp=%s", ef)) $fatal(1, "need +stim= +exp=");
        fs = $fopen(sf, "r"); fe = $fopen(ef, "r");
        if (fs == 0 || fe == 0) $fatal(1, "cannot open stim / exp");
        n = 0; nchk = 0; nerr = 0;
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
        $display("QF_MAPS_TB vectors %0d checks %0d err %0d %s", n, nchk, nerr,
                 (nerr == 0 && nchk > 0) ? "PASS" : "FAIL");
        if (nerr != 0 || nchk == 0) $fatal(1, "QF_MAPS_TB FAIL");
        $finish;
    end
endmodule

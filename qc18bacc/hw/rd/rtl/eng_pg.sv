// eng_pg: program loader of the layer engines eng_i8 and eng_bin.  The program image is a stream of 32 b beats (valid / ready), a sequence of records
//   header beat   {type[31:28], pe[27:20], addr[19:0]}, then the payload beats (little endian, beat 0 = bits 31:0):
//     0 CODE   pe, addr = code row            12 beats   360 b  10-b PE codes of the row (lpe_cmem)
//     1 NNEG   pe, addr = code row             1 beat      7 b  N_neg of the row (lpe_i8 nl_*)
//     2 PECFG  pe                              PCB beats        {nout[6], gbase[6], mrow[AW], c0[5], rows[AW]} from bit 0 up (AW = 6: 1 beat, nout[28:23] gbase[22:17] mrow[16:11] c0[10:6] rows[5:0])
//     3 ENGCFG                                 1 beat           {period[20:10], nch[4:0]}  (period: cycles between two pixel starts, eng_bin)
//     4 LANEP  addr = {group, slot}  LPB beats (NL x LPW b)     eng_i8 (LPW 58): per lane {sgn, bias[19:0], m0[30:0], k[5:0]} (rqw_lane row of channel 8 group + NL slot + lane);
//                                                                eng_bin (LPW 45, pe = the PE whose lane RAM it is): {sgn, bias[15:0], m[27:0]} (rq_lane)
//     5 LANET  addr = {group, slot}  TPB beats (NL x TPW b)     eng_i8 (TPW 21): per lane the threshold T of that channel; eng_bin (TPW 36): {sel, h, T}
//     6 SEG    pe, addr = segment                1 beat           ofs of the segment (eng_bin: binary leaf PE segment table, lpe_pmem word {ofs, 0, 0})
//    15 END                                    0 beats          the engine runs from the next cycle on
// A record is written to its target in the cycle after its last beat; `pg_rdy` is low in that cycle.  The configuration registers (PECFG, ENGCFG)
// are plain registers; code / N_neg / segment / lane parameters are write strobes on shared data buses (one strobe per PE; NLP lane parameter RAMs: one per PE in eng_bin, 1 in eng_i8).
module eng_pg #(
    parameter int NPE = 5,
    parameter int KB  = 36,
    parameter int AW  = 6,
    parameter int NW  = 7,
    parameter int NL  = 3,
    parameter int LAW = 8,
    parameter int LPW = 58,
    parameter int TPW = 21,
    parameter int NLP = 1,
    parameter int PRW = 1,
    parameter int OFW = 1,
    parameter int OFP = 0
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic                pg_vld,
    input  logic [31:0]         pg_data,
    output logic                pg_rdy,
    output logic                run,
    output logic                cw_we    [NPE],
    output logic [AW-1:0]       cw_addr,
    output logic [KB*10-1:0]    cw_data,
    output logic                nw_we    [NPE],
    output logic [AW-1:0]       nw_addr,
    output logic [NW-1:0]       nw_data,
    output logic [AW-1:0]       cfg_rows [NPE],
    output logic [4:0]          cfg_c0   [NPE],
    output logic [AW-1:0]       cfg_mrow [NPE],
    output logic [5:0]          cfg_gbase [NPE],
    output logic [5:0]          cfg_nout [NPE],
    output logic [4:0]          cfg_nch,
    output logic [10:0]         cfg_period,
    output logic                sw_we    [NPE],
    output logic [AW-1:0]       sw_addr,
    output logic [PRW-1:0]      sw_data,
    output logic                lp_we    [NLP],
    output logic [LAW-1:0]      lp_addr,
    output logic [NL*LPW-1:0]   lp_data,
    output logic                tp_we    [NLP],
    output logic [LAW-1:0]      tp_addr,
    output logic [NL*TPW-1:0]   tp_data
);
    localparam int LPB  = (NL * LPW + 31) / 32;
    localparam int TPB  = (NL * TPW + 31) / 32;
    localparam int CPB  = (KB * 10 + 31) / 32;
    localparam int PCB  = (2 * AW + 17 + 31) / 32;
    localparam int MAXB = (CPB > LPB) ? ((CPB > TPB) ? CPB : TPB) : ((LPB > TPB) ? LPB : TPB);
    localparam logic [3:0] T_CODE = 4'd0, T_NNEG = 4'd1, T_PECFG = 4'd2, T_ENGCFG = 4'd3, T_LANEP = 4'd4, T_LANET = 4'd5, T_SEG = 4'd6, T_END = 4'd15;

    function automatic int nbeats(input logic [3:0] ty);
        case (ty)
            T_CODE:   return CPB;
            T_NNEG, T_ENGCFG, T_SEG: return 1;
            T_PECFG:  return PCB;
            T_LANEP:  return LPB;
            T_LANET:  return TPB;
            default:  return 0;
        endcase
    endfunction

    typedef enum logic [1:0] {S_HDR, S_PAY, S_WR} st_t;
    st_t            st;
    logic [3:0]     ty;
    logic [7:0]     pe;
    logic [19:0]    ad;
    logic [3:0]     bc;
    logic [32*MAXB-1:0] pl;
    wire [3:0]      hty = pg_data[31:28];

    assign pg_rdy = (st != S_WR);
    // control state (reset): record state, beat count, run
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            st <= S_HDR; run <= 1'b0; bc <= '0;
        end else begin
            case (st)
                S_HDR: if (pg_vld) begin
                    bc <= '0;
                    if (hty == T_END) run <= 1'b1;
                    else st <= S_PAY;
                end
                S_PAY: if (pg_vld) begin
                    bc <= bc + 1'b1;
                    if (int'(bc) == nbeats(ty) - 1) st <= S_WR;
                end
                default: st <= S_HDR;
            endcase
        end
    end
    // record fields and payload (no reset)
    always_ff @(posedge clk) begin
        if (st == S_HDR && pg_vld) begin ty <= hty; pe <= pg_data[27:20]; ad <= pg_data[19:0]; end
        if (st == S_PAY && pg_vld) pl[32*bc +: 32] <= pg_data;
    end

    wire wr = (st == S_WR);
    always_comb begin
        for (int p = 0; p < NPE; p++) begin
            cw_we[p] = wr && ty == T_CODE && int'(pe) == p;
            nw_we[p] = wr && ty == T_NNEG && int'(pe) == p;
            sw_we[p] = wr && ty == T_SEG && int'(pe) == p;
        end
        for (int q = 0; q < NLP; q++) begin
            lp_we[q] = wr && ty == T_LANEP && (NLP == 1 || int'(pe) == q);
            tp_we[q] = wr && ty == T_LANET && (NLP == 1 || int'(pe) == q);
        end
    end
    assign cw_addr = AW'(ad);
    assign cw_data = pl[KB*10-1:0];
    assign nw_addr = AW'(ad);
    assign nw_data = pl[NW-1:0];
    assign sw_addr = AW'(ad);
    assign sw_data = PRW'(pl[OFW-1:0]) << OFP;
    assign lp_addr = LAW'(ad);
    assign lp_data = pl[NL*LPW-1:0];
    assign tp_addr = LAW'(ad);
    assign tp_data = pl[NL*TPW-1:0];

    // PE configuration: the record {strobe, pe, fields} reaches the PE registers one cycle later through one registered copy per group of CGRP PEs
    // (eng_bcast, DONT_TOUCH), so the payload register does not fan out to the registers of every PE
    localparam int CGRP = 6;
    localparam int NCG  = (NPE + CGRP - 1) / CGRP;
    localparam int CFW  = 2 * AW + 17;
    logic [CFW+8:0] cq [NCG];
    eng_bcast #(.W(CFW + 9), .NC(NCG), .ST(1)) u_bc_cfg (.clk, .d({wr && ty == T_PECFG, pe, pl[CFW-1:0]}), .q(cq));
    for (genvar p = 0; p < NPE; p++) begin : g_cfg
        wire           cv = cq[p / CGRP][CFW + 8];
        wire [7:0]     cp = cq[p / CGRP][CFW +: 8];
        wire [CFW-1:0] cf = cq[p / CGRP][CFW-1:0];
        always_ff @(posedge clk)
            if (cv && int'(cp) == p) begin
                cfg_rows[p] <= cf[AW-1:0]; cfg_c0[p] <= cf[AW +: 5]; cfg_mrow[p] <= cf[AW + 5 +: AW]; cfg_gbase[p] <= cf[2 * AW + 5 +: 6]; cfg_nout[p] <= cf[2 * AW + 11 +: 6];
            end
    end
    always_ff @(posedge clk)
        if (wr && ty == T_ENGCFG) begin cfg_nch <= pl[4:0]; cfg_period <= pl[20:10]; end
endmodule

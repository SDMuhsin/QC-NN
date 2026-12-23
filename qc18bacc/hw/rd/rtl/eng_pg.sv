// eng_pg: program loader of the layer engine eng_i8.  The program image is a stream of 32 b beats (valid / ready), a sequence of records
//   header beat   {type[31:28], pe[27:20], addr[19:0]}, then the payload beats (little endian, beat 0 = bits 31:0):
//     0 CODE   pe, addr = code row            12 beats   360 b  10-b PE codes of the row (lpe_cmem)
//     1 NNEG   pe, addr = code row             1 beat      7 b  N_neg of the row (lpe_i8 nl_*)
//     2 PECFG  pe                              1 beat           {nout[28:23], gbase[22:17], mrow[16:11], c0[10:6], rows[5:0]}
//     3 ENGCFG                                 1 beat           nch[4:0]
//     4 LANEP  addr = {group, slot}  LPB beats (NL x 58 b)      per lane {sgn, bias[19:0], m0[30:0], k[5:0]} (rqw_lane row of channel 8 group + NL slot + lane)
//     5 LANET  addr = {group, slot}  TPB beats (NL x 21 b)      per lane the threshold T of that channel
//    15 END                                    0 beats          the engine runs from the next cycle on
// A record is written to its target in the cycle after its last beat; `pg_rdy` is low in that cycle.  The configuration registers (PECFG, ENGCFG)
// are plain registers; code / N_neg / lane parameters are write strobes on shared data buses (one strobe per PE).
module eng_pg #(
    parameter int NPE = 5,
    parameter int KB  = 36,
    parameter int AW  = 6,
    parameter int NW  = 7,
    parameter int NL  = 3,
    parameter int LAW = 8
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
    output logic                lp_we,
    output logic [LAW-1:0]      lp_addr,
    output logic [NL*58-1:0]    lp_data,
    output logic                tp_we,
    output logic [LAW-1:0]      tp_addr,
    output logic [NL*21-1:0]    tp_data
);
    localparam int LPB  = (NL * 58 + 31) / 32;
    localparam int TPB  = (NL * 21 + 31) / 32;
    localparam int CPB  = (KB * 10 + 31) / 32;
    localparam int MAXB = CPB;
    localparam logic [3:0] T_CODE = 4'd0, T_NNEG = 4'd1, T_PECFG = 4'd2, T_ENGCFG = 4'd3, T_LANEP = 4'd4, T_LANET = 4'd5, T_END = 4'd15;

    function automatic int nbeats(input logic [3:0] ty);
        case (ty)
            T_CODE:   return CPB;
            T_NNEG, T_PECFG, T_ENGCFG: return 1;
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
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            st <= S_HDR; run <= 1'b0;
        end else begin
            case (st)
                S_HDR: if (pg_vld) begin
                    ty <= hty; pe <= pg_data[27:20]; ad <= pg_data[19:0]; bc <= '0;
                    if (hty == T_END) run <= 1'b1;
                    else st <= S_PAY;
                end
                S_PAY: if (pg_vld) begin
                    pl[32*bc +: 32] <= pg_data;
                    bc <= bc + 1'b1;
                    if (int'(bc) == nbeats(ty) - 1) st <= S_WR;
                end
                default: st <= S_HDR;
            endcase
        end
    end

    wire wr = (st == S_WR);
    always_comb begin
        for (int p = 0; p < NPE; p++) begin
            cw_we[p] = wr && ty == T_CODE && int'(pe) == p;
            nw_we[p] = wr && ty == T_NNEG && int'(pe) == p;
        end
    end
    assign cw_addr = AW'(ad);
    assign cw_data = pl[KB*10-1:0];
    assign nw_addr = AW'(ad);
    assign nw_data = pl[NW-1:0];
    assign lp_we   = wr && ty == T_LANEP;
    assign lp_addr = LAW'(ad);
    assign lp_data = pl[NL*58-1:0];
    assign tp_we   = wr && ty == T_LANET;
    assign tp_addr = LAW'(ad);
    assign tp_data = pl[NL*21-1:0];

    always_ff @(posedge clk) begin
        if (wr && ty == T_PECFG)
            for (int p = 0; p < NPE; p++)
                if (int'(pe) == p) begin
                    cfg_rows[p] <= pl[AW-1:0]; cfg_c0[p] <= pl[10:6]; cfg_mrow[p] <= pl[16:11]; cfg_gbase[p] <= pl[22:17]; cfg_nout[p] <= pl[28:23];
                end
        if (wr && ty == T_ENGCFG) cfg_nch <= pl[4:0];
    end
endmodule

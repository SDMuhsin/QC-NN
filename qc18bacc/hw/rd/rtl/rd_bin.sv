// rd_bin: a binary layer engine eng_bin configured by one rd_pkg::bin_t record (rd_cfg: the generics of export_bin.engine for that pass).
module rd_bin #(
    parameter rd_pkg::bin_t C   = '0,
    parameter int           NPE = C.npe,
    parameter int           RW  = 17
) (
    input  logic            clk,
    input  logic            rst_n,
    input  logic            pg_vld,
    input  logic [31:0]     pg_data,
    output logic            pg_rdy,
    output logic            run,
    input  logic            in_vld,
    input  logic [31:0]     in_data,
    output logic            in_rdy,
    input  logic            rs_vld  [NPE],
    input  logic [8*RW-1:0] rs_data [NPE],
    output logic            rs_rdy  [NPE],
    output logic            or_vld  [NPE],
    output logic [8*RW-1:0] or_data [NPE],
    input  logic            or_rdy  [NPE],
    output logic            ob_vld,
    output logic [31:0]     ob_data,
    input  logic            ob_rdy,
    output logic            err
);
    eng_bin #(.NPE(C.npe), .K(C.k), .S(C.s), .W(C.w), .H(C.h), .NB(C.nb), .COUT(C.cout), .NL(C.nl), .DH(C.dh), .DG(C.dg), .NOB(C.nob), .PXT(C.pxt),
              .GWK(C.gwk), .HAS_RES(C.has_res[0]), .HAS_Y(C.has_y[0]), .HAS_B(C.has_b[0]), .OMODE(C.omode), .RMODE(C.rmode), .RW(RW)) u_eng (.*);
endmodule

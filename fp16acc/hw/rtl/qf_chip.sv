// qf_chip: the FPGA top of the binary16-activation QC ResNet-18 accelerator: one register on every input and every
// output port, the reset synchroniser and the reset root, then qf_top u_top (the accelerator, synchronous reset).
//
// Ports: rst_n is active low and asynchronous at the pin.  Host: h_we / h_sel / h_addr / h_data one write per cycle
// and h_go, presented only in cycles in which the port shows st_idle = 1; lo_vld / lo_idx / lo_val the 100 logits of
// an image in order; err sticky saturation flag (cleared by reset only).
// Stages: P_IN input registers (the out-of-context port budget is 0.5 x period: nothing but the register at the pin
// and one AND), qf_top, P_OUT output registers.
// Two host gates, because the host sees st_idle one cycle late and its writes reach qf_top one cycle late:
//   port gate (here)  h_we / h_go are taken only in a cycle in which the st_idle OUTPUT register is 1, i.e. exactly
//                     the value the host sees in that cycle: whatever is presented while the port shows 0 has no
//                     effect (qf_top's internal idle is 2 cycles newer and would accept the last 2 such cycles at the
//                     end of an image or of a reset).
//   qf_top gate       internal idle and no go in flight: drops a write or go that follows an accepted go while the
//                     port still shows 1, and is the single gate of qf_top's own contract.
// A compliant host is never refused: the port shows 1 in the cycle of its write / go, and the internal idle cannot
// fall before its go reaches qf_top.  The st_idle register has no reset: it powers up 0 on the FPGA (INIT) and is 0
// from the 3rd edge of a reset on; a random initial 1 in simulation lasts at most those edges, inside the reset.
// Reset: RSYNC = 2 flops (ASYNC_REG) clear asynchronously when rst_n falls and release on the 2nd clock edge after it
// rises; one root register (rst_top) feeds qf_top, which keeps one copy per block group and holds st_idle at 0 until
// every block is out of reset.  st_idle falls at most 3 clock edges after rst_n falls (root, qf_top's ready line,
// output register).  The port registers carry no reset: during reset qf_top drops every host write and holds st_idle,
// lo_vld and err at 0.
// Resources: 2 + 1 FF of reset, 167 input FF, 74 output FF, 2 LUT (the port gate on h_we / h_go).
module qf_chip (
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
    localparam int RSYNC = 2;

    // ---- reset synchroniser and root
    (* ASYNC_REG = "TRUE" *) logic [RSYNC-1:0] rs;
    always_ff @(posedge clk or negedge rst_n) begin : rst_sync
        if (!rst_n) rs <= '0;
        else        rs <= {rs[RSYNC-2:0], 1'b1};
    end
    logic rst_top;
    always_ff @(posedge clk) begin : rst_root
        rst_top <= rs[RSYNC-1];
    end

    // ---- input registers
    logic         we_i, go_i;
    logic [2:0]   sel_i;
    logic [15:0]  addr_i;
    logic [127:0] data_i;
    always_ff @(posedge clk) begin : port_in
        we_i   <= h_we && st_idle;
        sel_i  <= h_sel;
        addr_i <= h_addr;
        data_i <= h_data;
        go_i   <= h_go && st_idle;
    end

    // ---- the accelerator
    logic        idle_t, vld_t, err_t;
    logic [6:0]  idx_t;
    logic [63:0] val_t;
    qf_top u_top (
        .clk, .rst_n(rst_top), .h_we(we_i), .h_sel(sel_i), .h_addr(addr_i), .h_data(data_i), .h_go(go_i),
        .st_idle(idle_t), .lo_vld(vld_t), .lo_idx(idx_t), .lo_val(val_t), .err(err_t));

    // ---- output registers
    always_ff @(posedge clk) begin : port_out
        st_idle <= idle_t;
        lo_vld  <= vld_t;
        lo_idx  <= idx_t;
        lo_val  <= val_t;
        err     <= err_t;
    end
endmodule

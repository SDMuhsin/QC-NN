// rd_rs: register slice of a valid / ready stream (skid buffer, 2 entries): o_vld and o_data are registers, i_rdy is the inverse of one register,
// so a stream that crosses a long distance meets a register on both sides.  Full throughput; no word is dropped or duplicated.
//   output register (o_vld, o_data): loaded when it is empty or popped, from the skid entry if that holds a word, else from the input;
//   skid entry (sv, sd): takes the accepted input word when the output register cannot (stalled); i_rdy = the skid entry is empty.
// Reset: valid bits only.
module rd_rs #(
    parameter int W = 32
) (
    input  logic          clk,
    input  logic          rst_n,
    input  logic          i_vld,
    input  logic [W-1:0]  i_data,
    output logic          i_rdy,
    output logic          o_vld,
    output logic [W-1:0]  o_data,
    input  logic          o_rdy
);
    logic         sv;
    logic [W-1:0] sd;
    assign i_rdy = !sv;
    wire take = i_vld && !sv;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            o_vld <= 1'b0; sv <= 1'b0;
        end else if (o_rdy || !o_vld) begin
            o_vld <= sv || take;
            sv    <= 1'b0;
        end else if (take) begin
            sv    <= 1'b1;
        end
    end
    always_ff @(posedge clk) begin
        if (o_rdy || !o_vld) o_data <= sv ? sd : i_data;
        if (take) sd <= i_data;
    end
endmodule

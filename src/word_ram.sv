// Simulation uses a portable inferred model; ASIC synthesis uses the IHP SRAM macro.
module word_ram (
    input  logic clk, write_enable,
    input  logic [7:0] address,
    input  logic [15:0] write_data,
    output logic [15:0] read_data
);
`ifdef SYNTHESIS
    // RM_IHPSG13_1P_256x16_c2_bm_bist already registers A_DOUT on posedge A_CLK
    // and holds its previous value when A_WEN=1, A_REN=0. Do not add a second
    // output register here or reads become 2-cycle latency vs rtl/word_ram.sv.
    RM_IHPSG13_1P_256x16_c2_bm_bist sram (
        .A_CLK(clk), .A_MEN(1'b1), .A_WEN(write_enable), .A_REN(~write_enable),
        .A_ADDR(address), .A_DIN(write_data), .A_DLY(1'b1), .A_DOUT(read_data),
        .A_BM(16'hffff), .A_BIST_CLK(1'b0), .A_BIST_EN(1'b0), .A_BIST_MEN(1'b0),
        .A_BIST_WEN(1'b0), .A_BIST_REN(1'b0), .A_BIST_ADDR(8'b0),
        .A_BIST_DIN(16'b0), .A_BIST_BM(16'b0)
    );
`else
    logic [15:0] storage [0:255];
    always_ff @(posedge clk) begin
        if (write_enable) storage[address] <= write_data;
        else read_data <= storage[address];
    end
`endif
endmodule

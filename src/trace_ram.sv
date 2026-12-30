// =============================================================================
// File        : trace_ram.sv
// Author      : Aritra Manna
// Date        : 2026-12-31
// Module      : trace_ram
// Description : Single-port 512 x 32 trace SRAM wrapper:
//               1. Under `ifdef SYNTHESIS, instantiates the IHP SG13CMOS5L
//                  512 x 32 SRAM macro (RM_IHPSG13_1P_512x32_c2_bm_bist).
//               2. Under simulation, uses a portable 1-cycle inferred array.
//               3. Do NOT add a second output register: the macro already
//                  registers A_DOUT on posedge A_CLK and holds it on write.
// =============================================================================
module trace_ram #(
    parameter int ADDR_W = 9,
    parameter int DATA_W = 32
) (
    input  logic              clk,
    input  logic              write_enable,
    input  logic [ADDR_W-1:0] address,
    input  logic [DATA_W-1:0] write_data,
    output logic [DATA_W-1:0] read_data
);
`ifdef SYNTHESIS
    // RM_IHPSG13_1P_512x32_c2_bm_bist already registers A_DOUT on posedge A_CLK
    // and holds its previous value when A_WEN=1, A_REN=0.
    RM_IHPSG13_1P_512x32_c2_bm_bist sram (
        .A_CLK(clk),
        .A_MEN(1'b1),
        .A_WEN(write_enable),
        .A_REN(~write_enable),
        .A_ADDR(address),
        .A_DIN(write_data),
        .A_DLY(1'b1),
        .A_DOUT(read_data),
        .A_BM(32'hffff_ffff),
        .A_BIST_CLK(1'b0),
        .A_BIST_EN(1'b0),
        .A_BIST_MEN(1'b0),
        .A_BIST_WEN(1'b0),
        .A_BIST_REN(1'b0),
        .A_BIST_ADDR(9'b0),
        .A_BIST_DIN(32'b0),
        .A_BIST_BM(32'b0)
    );
`else
    localparam int DEPTH = 1 << ADDR_W;
    logic [DATA_W-1:0] storage [0:DEPTH-1];
    always_ff @(posedge clk) begin
        if (write_enable) storage[address] <= write_data;
        else read_data <= storage[address];
    end
`endif
endmodule

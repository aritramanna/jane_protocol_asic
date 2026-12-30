// =============================================================================
// File        : trace_ram.sv
// Author      : Aritra Manna
// Date        : 2026-12-31
// Module      : trace_ram
// Description : Single-port 512 x 32 synchronous trace buffer RAM (simulation).
//               Matches the 1-cycle registered read behavior of the IHP
//               RM_IHPSG13_1P_512x32_c2_bm_bist macro wrapped in src/trace_ram.sv.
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
    localparam int DEPTH = 1 << ADDR_W;
    logic [DATA_W-1:0] storage [0:DEPTH-1];

    always_ff @(posedge clk) begin
        if (write_enable) storage[address] <= write_data;
        else read_data <= storage[address];
    end
endmodule

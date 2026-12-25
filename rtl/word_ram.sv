// =============================================================================
// File        : word_ram.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Module      : word_ram
// Description : Portable synchronous single-port word RAM model:
//               1. Default size is 1024 x 16 bits (ADDR_W=10, DATA_W=16) for
//                  IMEM, DMEM, and the dedicated trace buffer.
//               2. Single-cycle synchronous read latency (read_data updates on
//                  posedge clk when write_enable is low) and holds last value
//                  during write cycles.
//               3. Replaced in src/word_ram.sv with an IHP SG13CMOS5L SRAM
//                  macro wrapper (RM_IHPSG13_1P_1024x16_c2_bm_bist) for PnR.
// Clock/Reset : Synchronous to clk; no reset (firmware initializes used words).
// =============================================================================
module word_ram #(
    parameter int ADDR_W = 10,
    parameter int DATA_W = 16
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
        if (write_enable)
            storage[address] <= write_data;
        else
            read_data <= storage[address];
    end
endmodule

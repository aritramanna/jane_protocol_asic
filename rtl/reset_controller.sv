// =============================================================================
// File        : reset_controller.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Module      : reset_controller
// Description : Reset synchronizer and domain clear generator:
//               1. Combines external rst_n and Tiny Tapeout ena into an
//                  async-assert, sync-release active-low reset_n.
//               2. Decodes system_reset and per-block reset_request[4:0] into
//                  one-cycle synchronous clear strobes (CPU, bit, TX, RX, GPIO).
//               3. Maintains a sticky reset_cause register (bit 7 = external
//                  reset, bit 6 = system reset, bits 4:0 = block resets).
//                  New reset requests take precedence over W1C clears.
// Clock/Reset : clk; async assert / sync release from (rst_n && ena).
// Notes       : Only external reset or deselection resets the SWD transport.
// =============================================================================
module reset_controller #(
    parameter int NUM_RESETS = 5,
    parameter int CAUSE_W    = 8
) (
    input  logic                  clk,
    input  logic                  rst_n,
    input  logic                  ena,
    input  logic                  system_reset,
    input  logic [NUM_RESETS-1:0] reset_request,
    input  logic [CAUSE_W-1:0]    clear_history,
    output logic                  reset_n,
    output logic                  cpu_clear,
    output logic                  bit_clear,
    output logic                  tx_clear,
    output logic                  rx_clear,
    output logic                  pin_clear,
    output logic [CAUSE_W-1:0]    reset_cause
);
    logic reset_meta;
    logic async_n;

    assign async_n = rst_n && ena;
    always_ff @(posedge clk or negedge async_n) begin
        if (!async_n) begin
            reset_meta <= 0;
            reset_n <= 0;
        end else begin
            reset_meta <= 1;
            reset_n <= reset_meta;
        end
    end

    assign cpu_clear = system_reset || reset_request[0];
    assign bit_clear = cpu_clear || reset_request[1];
    assign tx_clear = cpu_clear || reset_request[2];
    assign rx_clear = cpu_clear || reset_request[3];
    assign pin_clear = cpu_clear || reset_request[4];

    // Keep one sticky bit per reset source. A new request wins over W1C.
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) reset_cause <= 8'h80;
        else reset_cause <= (reset_cause & ~clear_history) |
                            {1'b0, system_reset, 1'b0, reset_request};
    end
endmodule

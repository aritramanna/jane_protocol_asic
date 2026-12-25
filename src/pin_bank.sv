// =============================================================================
// File        : pin_bank.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Module      : pin_bank
// Description : Shared pad synchronizer, event detector, and output arbiter:
//               1. Passes all external pad_in signals through a 2-FF
//                  synchronizer to prevent metastability before sampling.
//               2. Tracks sticky rising and falling edge flags while running;
//                  new edges always win over simultaneous W1C clears.
//               3. Muxes per-pin data and output-enable between the GPIO
//                  sequencer and whichever serial/bit engine owns the pin.
//               4. Enforces open-drain behavior (never actively drives high).
// Clock/Reset : clk, active-low async reset_n.
// Notes       : New edges always take precedence over software W1C clears.
// =============================================================================
module pin_bank #(
    parameter int NUM_PINS = 8
) (
    input  logic                clk,
    input  logic                reset_n,
    input  logic                running,
    input  logic                clear,
    input  logic [NUM_PINS-1:0] pad_in,
    input  logic [NUM_PINS-1:0] open_drain,
    input  logic [NUM_PINS-1:0] clear_rise,
    input  logic [NUM_PINS-1:0] clear_fall,
    input  logic [NUM_PINS-1:0] gpio_data,
    input  logic [NUM_PINS-1:0] gpio_oe,
    input  logic [NUM_PINS-1:0] owned,
    input  logic [NUM_PINS-1:0] engine_data,
    input  logic [NUM_PINS-1:0] engine_oe,
    output logic [NUM_PINS-1:0] samples,
    output logic [NUM_PINS-1:0] rising,
    output logic [NUM_PINS-1:0] falling,
    output logic [NUM_PINS-1:0] pad_out,
    output logic [NUM_PINS-1:0] pad_oe
);
    logic [NUM_PINS-1:0] meta, previous;
    logic [NUM_PINS-1:0] value;
    logic [NUM_PINS-1:0] enables;

    assign value = (gpio_data & ~owned) | (engine_data & owned);
    assign enables = (gpio_oe & ~owned) | (engine_oe & owned);
    assign pad_out = value & ~open_drain;
    assign pad_oe = running ? enables & ~(value & open_drain) : 0;

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            meta <= 0;
            samples <= 0;
            previous <= 0;
            rising <= 0;
            falling <= 0;
        end else begin
            meta <= pad_in;
            samples <= meta;
            previous <= samples;
            // A new edge takes precedence over software acknowledgement.
            rising <= running && !clear ? (rising & ~clear_rise) | (samples & ~previous) : 0;
            falling <= running && !clear ? (falling & ~clear_fall) | (~samples & previous) : 0;
        end
    end
endmodule

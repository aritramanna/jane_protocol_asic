// One shared input synchronizer and event history for all pin clients.
module pin_bank (
    input  logic clk, reset_n, running, clear,
    input  logic [7:0] pad_in, open_drain, clear_rise, clear_fall,
    input  logic [7:0] gpio_data, gpio_oe, owned, engine_data, engine_oe,
    output logic [7:0] samples, rising, falling, pad_out, pad_oe
);
    logic [7:0] meta, previous;
    wire [7:0] value = (gpio_data & ~owned) | (engine_data & owned);
    wire [7:0] enables = (gpio_oe & ~owned) | (engine_oe & owned);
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

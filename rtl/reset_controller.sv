// Only external reset or deselection resets the debug transport. All
// functional clears are one-core-clock strobes, synchronous to clk.
module reset_controller (
    input logic clk, rst_n, ena, system_reset,
    input logic [4:0] reset_request,
    input logic [7:0] clear_history,
    output logic reset_n, cpu_clear, bit_clear, tx_clear, rx_clear, pin_clear,
    output logic [7:0] reset_cause
);
    logic reset_meta;
    wire async_n = rst_n && ena;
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

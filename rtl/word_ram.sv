// Portable synchronous 256 x 16 model. Replace the body with an IHP macro
// wrapper for physical implementation. Firmware must initialize used words.
module word_ram (
    input  logic clk, write_enable,
    input  logic [7:0] address,
    input  logic [15:0] write_data,
    output logic [15:0] read_data
);
    logic [15:0] storage [0:255];
    always_ff @(posedge clk) begin
        if (write_enable)
            storage[address] <= write_data;
        else
            read_data <= storage[address];
    end
endmodule

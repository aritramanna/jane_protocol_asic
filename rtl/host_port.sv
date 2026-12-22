// Oversampled mode-0 SPI target. Keep each SCLK half-period >= 5 core
// clocks for synchronization and the synchronous memory read pipeline.
module host_port (
    input  logic clk, reset_n,
    input  logic [2:0] host_pins,
    input  logic [15:0] read_data,
    output logic miso, write_strobe,
    output logic [1:0] space,
    output logic [7:0] address,
    output logic [15:0] write_data
);
    logic [2:0] meta, synced;
    logic old_clock, old_select_n;
    logic [5:0] count;
    logic [15:0] header, payload, snapshot;
    wire rise = synced[0] && !old_clock;
    wire select_n = synced[2];

    assign space = header[9:8];
    assign address = header[7:0];
    assign write_data = payload;
    assign write_strobe = select_n && !old_select_n && count == 32 &&
                          header[15:10] == 0;
    // Snapshot the whole reply on the first data clock, including volatile CSRs.
    assign miso = !select_n && header[15] && count >= 16 && count < 32 &&
                  (count == 16 ? read_data[15] : snapshot[~count[3:0]]);

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            meta <= 3'b100;
            synced <= 3'b100;
            old_clock <= 0;
            old_select_n <= 1;
            count <= 0;
            header <= 0;
            payload <= 0;
            snapshot <= 0;
        end else begin
            meta <= host_pins;
            synced <= meta;
            old_clock <= synced[0];
            old_select_n <= select_n;
            if (select_n) begin
                count <= 0;
            end else if (rise) begin
                // Saturate on an overlong transaction so it cannot wrap.
                if (count < 33) count <= count + 1'b1;
                if (count < 16) header <= {header[14:0], synced[1]};
                else payload <= {payload[14:0], synced[1]};
                if (count == 16) snapshot <= read_data;
            end
        end
    end
endmodule

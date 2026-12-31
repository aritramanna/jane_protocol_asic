// =============================================================================
// File        : host_port.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Module      : host_port
// Description : Oversampled Mode-0 SPI target for host programming when UI4=0:
//               1. Synchronizes SCLK, MOSI, and CS_n through a 2-FF stage.
//               2. Each frame is 2*DATA_W bits (32b): a 16-bit header (bit 15
//                  = read, bits 9:8 = space, bits 7:0 = address) plus 16-bit
//                  payload. Writes commit on CS_n rising edge.
//               3. Snapshots read_data on the first payload clock so volatile
//                  CSRs stay coherent throughout the entire MISO shift-out.
//               4. Saturates the bit counter at 2*DATA_W+1 on overlong frames
//                  so extra clocks cannot wrap and corrupt a transaction.
// Clock/Reset : clk, active-low async reset_n.
// Timing      : Keep each SCLK half-period >= 5 core clocks for the 2-FF
//               synchronizer and synchronous SRAM read pipeline.
// =============================================================================
module host_port #(
    parameter int DATA_W      = 16,
    parameter int ADDR_W      = 8,
    parameter int SPACE_W     = 2,
    parameter int HOST_PINS_W = 3
) (
    input  logic                   clk,
    input  logic                   reset_n,
    input  logic [HOST_PINS_W-1:0] host_pins,
    input  logic [DATA_W-1:0]      read_data,
    output logic                   miso,
    output logic                   write_strobe,
    output logic [SPACE_W-1:0]     space,
    output logic [ADDR_W-1:0]      address,
    output logic [DATA_W-1:0]      write_data
);
    localparam int COUNT_W = $clog2(2 * DATA_W + 2);
    localparam logic [COUNT_W-1:0] DATA_BITS  = COUNT_W'(DATA_W);
    localparam logic [COUNT_W-1:0] FRAME_BITS = COUNT_W'(2 * DATA_W);
    localparam logic [COUNT_W-1:0] COUNT_SAT  = COUNT_W'(2 * DATA_W + 1);
    localparam logic [HOST_PINS_W-1:0] HOST_IDLE = {1'b1, {(HOST_PINS_W-1){1'b0}}};
    logic [HOST_PINS_W-1:0] meta, synced;
    logic old_clock, old_select_n;
    logic [COUNT_W-1:0] count;
    logic [DATA_W-1:0] header, payload, snapshot;
    logic read_msb_q;
    logic rise;
    logic select_n;

    assign rise = synced[0] && !old_clock;
    assign select_n = synced[HOST_PINS_W-1];
    assign space = header[ADDR_W +: SPACE_W];
    assign address = header[ADDR_W-1:0];
    assign write_data = payload;
    assign write_strobe = select_n && !old_select_n && count == FRAME_BITS &&
                          header[DATA_W-1:ADDR_W+SPACE_W] == '0;
    // Register read_data[MSB] before MISO to break host_read/SWD/SRAM->uo_out[0]
    // combinational path; header/address are stable >=5 clks before SCLK rises.
    assign miso = !select_n && header[DATA_W-1] && count >= DATA_BITS && count < FRAME_BITS &&
                  (count == DATA_BITS ? read_msb_q : snapshot[~count[3:0]]);

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            meta <= HOST_IDLE;
            synced <= HOST_IDLE;
            old_clock <= 0;
            old_select_n <= 1;
            count <= '0;
            header <= '0;
            payload <= '0;
            snapshot <= '0;
            read_msb_q <= 1'b0;
        end else begin
            meta <= host_pins;
            synced <= meta;
            old_clock <= synced[0];
            old_select_n <= select_n;
            read_msb_q <= read_data[DATA_W-1];
            if (select_n) begin
                count <= '0;
            end else if (rise) begin
                // Saturate on an overlong transaction so it cannot wrap.
                if (count < COUNT_SAT) count <= count + 1'b1;
                if (count < DATA_BITS) header <= {header[DATA_W-2:0], synced[1]};
                else payload <= {payload[DATA_W-2:0], synced[1]};
                if (count == DATA_BITS) snapshot <= read_data;
            end
        end
    end
endmodule

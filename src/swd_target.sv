// =============================================================================
// File        : swd_target.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Module      : swd_target
// Description : Single-drop SWD debug target (selected when UI4=1):
//               1. Synchronizes SWCLK and SWDIO into the core clock domain;
//                  updates output drive/data only on synchronized falling edges.
//               2. Detects 50+ consecutive high bits as a line reset, clearing
//                  transport state while preserving the CPU and SRAM contents.
//               3. Supports DP reads (IDCODE via dp_read, CTRL/STAT sticky,
//                  RDBUFF posted AP read data) and halfword AP reads/writes.
//               4. Validates parity, address mapping, write permission, and
//                  busy/blocked status, returning OK, WAIT, or FAULT ACKs.
// Clock/Reset : clk, active-low async reset_n (only external reset/deselect).
// =============================================================================
module swd_target #(
    parameter int DEBUG_ADDR_W = 16,
    parameter int DATA_W       = 16,
    parameter int SWD_WORD_W   = 32,
    parameter logic [SWD_WORD_W-1:0] IDENT = 32'h5052_4f31
) (
    input  logic                    clk,
    input  logic                    reset_n,
    input  logic                    selected,
    input  logic                    swclk,
    input  logic                    swdio,
    output logic                    drive,
    output logic                    value,
    output logic [DEBUG_ADDR_W-1:0] address,
    output logic [DATA_W-1:0]       write_data,
    output logic                    write_enable,
    input  logic [DATA_W-1:0]       read_data,
    input  logic                    mapped,
    input  logic                    writable,
    input  logic                    blocked
);
    localparam logic [2:0] OK = 1, WAIT_ACK = 2, FAULT = 4;

    asic_pkg::swd_state_t state;
    logic [1:0] meta, sampled;
    logic old_clock;
    logic rise;
    logic fall;
    logic din;
    logic [5:0] count, ones;
    logic [6:1] request;
    logic [2:0] ack;
    logic [SWD_WORD_W-1:0] shift;
    logic [DATA_W-1:0] posted;
    logic parity, sticky;
    logic ap;
    logic reading;
    logic [1:0] offset;
    logic transfer;
    logic valid_request;
    logic invalid_write;
    logic commit;

    assign rise = sampled[1] && !old_clock;
    assign fall = !sampled[1] && old_clock;
    assign din = sampled[0];
    assign ap = request[1];
    assign reading = request[2];
    assign offset = request[4:3];
    assign transfer = ap && offset == 3;
    assign valid_request = din && !request[6] && !(^request[5:1]);
    assign invalid_write = |shift[SWD_WORD_W-1:DATA_W];
    assign commit = selected && rise && state == asic_pkg::SWD_WRITE_PARITY && din == parity;
    assign write_enable = commit && transfer && !invalid_write && mapped && writable && !blocked;
    assign write_data = shift[DATA_W-1:0];

    // AP reads are posted. Read DP RDBUFF to collect the most recent result.
    // Preselecting the memory from TAR gives synchronous RAM time to settle.

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            meta <= 0;
            sampled <= 0;
            old_clock <= 0;
            drive <= 0;
            value <= 0;
            state <= asic_pkg::SWD_IDLE;
            count <= 0;
            request <= 0;
            ones <= 0;
            ack <= OK;
            shift <= 0;
            posted <= 0;
            address <= 0;
            sticky <= 0;
            parity <= 0;
        end else begin
            meta <= {swclk, swdio};
            sampled <= meta;
            old_clock <= sampled[1];
            if (!selected) begin
                drive <= 0;
                state <= asic_pkg::SWD_IDLE;
                ones <= 0;
            end else if (fall) begin
                drive <= state == asic_pkg::SWD_ACK || state == asic_pkg::SWD_READ_BITS || state == asic_pkg::SWD_READ_PARITY;
                case (state)
                    asic_pkg::SWD_ACK: value <= ack[count[1:0]];
                    asic_pkg::SWD_READ_BITS: value <= shift[0];
                    asic_pkg::SWD_READ_PARITY: value <= parity;
                    default: value <= 0;
                endcase
            end else if (rise) begin
                if (!din) ones <= 0;
                else if (ones < 50) ones <= ones + 1'b1;
                if (din && ones >= 49) begin
                    state <= asic_pkg::SWD_LINE_RESET;
                    sticky <= 0;
                    posted <= 0;
                    address <= 0;
                end else case (state)
                    asic_pkg::SWD_LINE_RESET: if (!din) state <= asic_pkg::SWD_IDLE;
                    asic_pkg::SWD_IDLE: if (din) begin
                        count <= 1;
                        state <= asic_pkg::SWD_HEADER;
                    end
                    asic_pkg::SWD_HEADER: begin
                        if (count < 7) begin
                            request[count[2:0]] <= din;
                            count <= count + 1'b1;
                        end else if (!valid_request) begin
                            state <= asic_pkg::SWD_IDLE;
                        end else begin
                            state <= asic_pkg::SWD_TURN;
                            ack <= OK;
                            if (ap && (sticky || offset == 2 || (!reading && offset == 0)))
                                ack <= FAULT;
                            else if (transfer && (!mapped || (!reading && !writable)))
                                ack <= FAULT;
                            else if (transfer && blocked) ack <= WAIT_ACK;
                        end
                    end
                    asic_pkg::SWD_TURN: begin
                        state <= asic_pkg::SWD_ACK;
                        count <= 0;
                        if (reading && ack == OK) begin
                            shift <= ap ? {16'b0, posted} : asic_pkg::dp_read(offset, IDENT, sticky, posted);
                            if (ap) case (offset)
                                0: posted <= 1; // fixed halfword size, no increment
                                1: posted <= address;
                                default: posted <= read_data;
                            endcase
                        end
                    end
                    asic_pkg::SWD_ACK: begin
                        count <= count + 1'b1;
                        if (count == 2) begin
                            count <= 0;
                            parity <= 0;
                            state <= (ack == OK && reading) ? asic_pkg::SWD_READ_BITS : asic_pkg::SWD_RETURN_BUS;
                        end
                    end
                    asic_pkg::SWD_READ_BITS, asic_pkg::SWD_WRITE_BITS: begin
                        parity <= parity ^ (reading ? shift[0] : din);
                        shift <= {din, shift[31:1]};
                        count <= count + 1'b1;
                        if (count == 31) state <= reading ? asic_pkg::SWD_READ_PARITY : asic_pkg::SWD_WRITE_PARITY;
                    end
                    asic_pkg::SWD_READ_PARITY: state <= asic_pkg::SWD_RETURN_BUS;
                    asic_pkg::SWD_RETURN_BUS: begin
                        count <= 0;
                        state <= (!reading && ack == OK) ? asic_pkg::SWD_WRITE_BITS : asic_pkg::SWD_IDLE;
                    end
                    asic_pkg::SWD_WRITE_PARITY: begin
                        state <= asic_pkg::SWD_IDLE;
                        if (din != parity) sticky <= 1;
                        else if (ap) begin
                            if (invalid_write) sticky <= 1;
                            else if (offset == 1) address <= shift[15:0];
                            else if (!write_enable) sticky <= 1;
                        end else if (offset == 0 && shift[2]) sticky <= 0;
                        else if (offset == 2 && shift != 0) sticky <= 1;
                    end
                    default: state <= asic_pkg::SWD_IDLE;
                endcase
            end
        end
    end
endmodule

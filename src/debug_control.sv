// =============================================================================
// File        : debug_control.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Module      : debug_control
// Description : Combinational halfword debug aperture bridging swd_target to
//               the CPU, register file, SRAMs, and CSR profile banks:
//               1. Maps control/status registers at 0x0000-0x0030 (CTRL,
//                  STATUS, PC, ENTRY, FAULT, STEP, RESET, STATE, HISTORY, SYS).
//               2. Maps the GPR file starting at REGS_BASE (0x0100, 4B stride).
//               3. Maps IMEM (0x1000), DMEM (0x2000), and CSRs (0x3000,
//                  including extension CSRs 24-30 R/W and 31 R-only) using
//                  the shared host_space/host_address/host_write bus.
//               4. Reports mapped, writable, and blocked before data transfer
//                  so SWD can return FAULT or WAIT ACKs immediately.
// Clock/Reset : Purely combinational.
// =============================================================================
module debug_control #(
    parameter int DEBUG_ADDR_W = 16,
    parameter int DATA_W       = 16,
    parameter int BYTE_W       = 8,
    parameter int ADDR_W       = 8,
    parameter int SPACE_W      = 2,
    parameter int CAUSE_W      = 8,
    parameter int NUM_RESETS   = 5,
    parameter int NUM_REGS     = 16,
    parameter int REGS_BASE    = 32'h0000_0100,
    parameter int PROFILE_END  = 160
) (
    input  logic [DEBUG_ADDR_W-1:0] address,
    input  logic [DATA_W-1:0]       host_read,
    input  logic [DATA_W-1:0]       reg_data,
    input  logic [BYTE_W-1:0]       write_data,
    input  logic                    write_enable,
    input  logic                    running,
    input  logic                    paused,
    input  logic                    stepping,
    input  logic                    busy,
    input  logic                    armed,
    input  logic                    stream_error,
    input  logic [ADDR_W-1:0]       pc,
    input  logic [ADDR_W-1:0]       entry_pc,
    input  logic [ADDR_W-1:0]       fault_pc,
    input  logic [CAUSE_W-1:0]      cause,
    input  logic [CAUSE_W-1:0]      reset_cause,
    output logic [DATA_W-1:0]       read_data,
    output logic                    mapped,
    output logic                    writable,
    output logic                    blocked,
    output logic [SPACE_W-1:0]      host_space,
    output logic [ADDR_W-1:0]       host_address,
    output logic                    host_write,
    output logic                    start_req,
    output logic                    pause_req,
    output logic                    step_req,
    output logic                    fault_clear,
    output logic [NUM_RESETS-1:0]   reset_request,
    output logic                    system_reset,
    output logic [CAUSE_W-1:0]      clear_history
);
    localparam int REGS_SPAN = NUM_REGS * 4;

    logic ctrl;
    logic entry;
    logic imem;
    logic dmem;
    logic csrs;
    logic register_file;
    logic memory_access;
    logic waiting;

    assign ctrl = write_enable && address == 0;
    assign entry = address == 12;
    assign imem = address[DEBUG_ADDR_W-1:ADDR_W+1] == 7'h08;
    assign dmem = address[DEBUG_ADDR_W-1:ADDR_W+1] == 7'h10;
    assign csrs = address[DEBUG_ADDR_W-1:ADDR_W+1] == 7'h18 &&
                  address[ADDR_W:1] < ADDR_W'(PROFILE_END);
    assign register_file = (address >= DEBUG_ADDR_W'(REGS_BASE)) &&
                           (address < DEBUG_ADDR_W'(REGS_BASE + REGS_SPAN)) &&
                           (address[1:0] == 2'b00);
    assign memory_access = imem || dmem || csrs;
    assign waiting = !running || stepping;

    assign host_space = imem ? 0 : dmem ? 1 : 2;
    assign host_address = entry ? 0 : address[8:1];
    assign host_write = write_enable && (entry || memory_access);
    assign start_req = ctrl && !write_data[0];
    assign pause_req = ctrl && write_data[0];
    assign step_req = write_enable && address == 20 && write_data[0];
    assign fault_clear = write_enable && address == 16 && write_data[0];
    assign system_reset = write_enable && address == 48 && write_data[0];
    assign clear_history = (write_enable && address == 44) ? write_data[7:0] : 0;
    assign reset_request = (write_enable && address == 32) ? write_data[4:0] :
                           {4'b0, ctrl && write_data[1]};

    always_comb begin
        read_data = 0;
        mapped = 1;
        writable = 0;
        blocked = 0;
        case (address)
            16'h0000: begin
                read_data = {15'b0, waiting};
                writable = 1;
            end
            16'h0004: read_data = {8'b0, stream_error, stepping, paused,
                                  busy || armed, |cause, waiting, !running, running};
            16'h0008: read_data = {8'b0, pc};
            16'h000c: begin
                read_data = {8'b0, entry_pc};
                writable = 1;
                blocked = running;
            end
            16'h0010: begin
                read_data = |cause ? {fault_pc, cause} : 0;
                writable = 1;
            end
            16'h0014: begin
                writable = 1;
                blocked = running;
            end
            16'h0020, 16'h0030: writable = 1;
            16'h0028: read_data = {13'b0, busy, armed, running};
            16'h002c: begin
                writable = 1;
                read_data = {8'b0, reset_cause};
            end
            default: begin
                if (register_file) read_data = reg_data;
                else if (memory_access && !address[0]) begin
                    blocked = running || (dmem && busy) || (csrs && (busy || armed));
                    writable = !csrs || host_address == 0 ||
                               (host_address >= 4 && host_address <= 8) ||
                               (host_address >= 24 && host_address <= 28) ||
                               host_address == 30 ||
                               host_address >= 32;
                    read_data = host_read;
                end else mapped = 0;
            end
        endcase
    end
endmodule

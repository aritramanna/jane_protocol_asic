// Halfword debug aperture. The datapath and debug port share the existing
// memory and CSR muxes. Host-side errors are returned before data transfer.
module debug_control (
    input logic [15:0] address, host_read, reg_data,
    input logic [7:0] write_data,
    input logic write_enable, running, paused, stepping, busy, armed, stream_error,
    input logic [7:0] pc, entry_pc, cause, fault_pc, reset_cause,
    output logic [15:0] read_data,
    output logic mapped, writable, blocked,
    output logic [1:0] host_space,
    output logic [7:0] host_address,
    output logic host_write,
    output logic start_req, pause_req, step_req, fault_clear,
    output logic [4:0] reset_request,
    output logic system_reset,
    output logic [7:0] clear_history
);
    wire ctrl = write_enable && address == 0;
    wire entry = address == 12;
    wire imem = address[15:9] == 7'h08;
    wire dmem = address[15:9] == 7'h10;
    wire csrs = address[15:9] == 7'h18 && address[8:1] < 160;
    wire register_file = address[15:5] == 11'h008 && address[1:0] == 0;
    wire memory_access = imem || dmem || csrs;
    wire waiting = !running || stepping;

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
                               (host_address >= 4 && host_address <= 8) || host_address >= 32;
                    read_data = host_read;
                end else mapped = 0;
            end
        endcase
    end
endmodule

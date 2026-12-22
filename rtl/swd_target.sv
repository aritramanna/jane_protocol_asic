// Single-drop SWD transport. SWCLK and SWDIO are sampled by the core clock.
// The target only changes its drive on a synchronized falling edge. The host
// samples ACK, data and parity on rising edges. There is one turnaround clock.
module swd_target (
    input  logic clk, reset_n, selected, swclk, swdio,
    output logic drive, value,
    output logic [15:0] address, write_data,
    output logic write_enable,
    input  logic [15:0] read_data,
    input  logic mapped, writable, blocked
);
    typedef enum logic [3:0] {
        IDLE, HEADER, TURN, ACK, READ_BITS, READ_PARITY, RETURN_BUS,
        WRITE_BITS, WRITE_PARITY, LINE_RESET
    } state_t;
    state_t state;
    localparam logic [2:0] OK = 1, WAIT_ACK = 2, FAULT = 4;
    // Custom identification. This is a single halfword access port.
    localparam logic [31:0] IDENT = 32'h5052_4f31;
    logic [1:0] meta, sampled;
    logic old_clock;
    wire rise = sampled[1] && !old_clock;
    wire fall = !sampled[1] && old_clock;
    wire din = sampled[0];
    logic [5:0] count, ones;
    logic [6:1] request;
    logic [2:0] ack;
    logic [31:0] shift;
    logic [15:0] posted;
    logic parity, sticky;
    wire ap = request[1];
    wire reading = request[2];
    wire [1:0] offset = request[4:3];
    wire transfer = ap && offset == 3;
    wire valid_request = din && !request[6] && !(^request[5:1]);
    wire invalid_write = |shift[31:16];
    wire commit = selected && rise && state == WRITE_PARITY && din == parity;
    assign write_enable = commit && transfer && !invalid_write && mapped && writable && !blocked;
    assign write_data = shift[15:0];

    // AP reads are posted. Read DP RDBUFF to collect the most recent result.
    // Preselecting the memory from TAR gives synchronous RAM time to settle.
    function automatic logic [31:0] dp_read(input logic [1:0] index);
        case (index)
            0: dp_read = IDENT;
            1: dp_read = {26'b0, sticky, 5'b0};
            2: dp_read = 32'b0;
            default: dp_read = {16'b0, posted};
        endcase
    endfunction

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            meta <= 0;
            sampled <= 0;
            old_clock <= 0;
            drive <= 0;
            value <= 0;
            state <= IDLE;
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
                state <= IDLE;
                ones <= 0;
            end else if (fall) begin
                drive <= state == ACK || state == READ_BITS || state == READ_PARITY;
                case (state)
                    ACK: value <= ack[count[1:0]];
                    READ_BITS: value <= shift[0];
                    READ_PARITY: value <= parity;
                    default: value <= 0;
                endcase
            end else if (rise) begin
                if (!din) ones <= 0;
                else if (ones < 50) ones <= ones + 1'b1;
                if (din && ones >= 49) begin
                    state <= LINE_RESET;
                    sticky <= 0;
                    posted <= 0;
                    address <= 0;
                end else case (state)
                    LINE_RESET: if (!din) state <= IDLE;
                    IDLE: if (din) begin
                        count <= 1;
                        state <= HEADER;
                    end
                    HEADER: begin
                        if (count < 7) begin
                            request[count[2:0]] <= din;
                            count <= count + 1'b1;
                        end else if (!valid_request) begin
                            state <= IDLE;
                        end else begin
                            state <= TURN;
                            ack <= OK;
                            if (ap && (sticky || offset == 2 || (!reading && offset == 0)))
                                ack <= FAULT;
                            else if (transfer && (!mapped || (!reading && !writable)))
                                ack <= FAULT;
                            else if (transfer && blocked) ack <= WAIT_ACK;
                        end
                    end
                    TURN: begin
                        state <= ACK;
                        count <= 0;
                        if (reading && ack == OK) begin
                            shift <= ap ? {16'b0, posted} : dp_read(offset);
                            if (ap) case (offset)
                                0: posted <= 1; // fixed halfword size, no increment
                                1: posted <= address;
                                default: posted <= read_data;
                            endcase
                        end
                    end
                    ACK: begin
                        count <= count + 1'b1;
                        if (count == 2) begin
                            count <= 0;
                            parity <= 0;
                            state <= (ack == OK && reading) ? READ_BITS : RETURN_BUS;
                        end
                    end
                    READ_BITS, WRITE_BITS: begin
                        parity <= parity ^ (reading ? shift[0] : din);
                        shift <= {din, shift[31:1]};
                        count <= count + 1'b1;
                        if (count == 31) state <= reading ? READ_PARITY : WRITE_PARITY;
                    end
                    READ_PARITY: state <= RETURN_BUS;
                    RETURN_BUS: begin
                        count <= 0;
                        state <= (!reading && ack == OK) ? WRITE_BITS : IDLE;
                    end
                    WRITE_PARITY: begin
                        state <= IDLE;
                        if (din != parity) sticky <= 1;
                        else if (ap) begin
                            if (invalid_write) sticky <= 1;
                            else if (offset == 1) address <= shift[15:0];
                            else if (!write_enable) sticky <= 1;
                        end else if (offset == 0 && shift[2]) sticky <= 0;
                        else if (offset == 2 && shift != 0) sticky <= 1;
                    end
                    default: state <= IDLE;
                endcase
            end
        end
    end
endmodule

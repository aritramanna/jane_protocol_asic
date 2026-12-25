// Single-issue sequencer. next_pc drives the synchronous instruction RAM
// directly. A stalled opcode is fetched again and cannot retire twice.
module sequencer (
    input logic clk, reset_n, go, stop, resume_req, pause_req, step_req,
    input logic cpu_clear, pin_clear, fault_clear,
    input logic [2:0] debug_index,
    output logic [15:0] debug_data,
    output logic [7:0] pc,
    output logic paused, stepping,
    input logic [7:0] entry_pc, event_mask,
    input logic [23:0] watchdog,
    input logic msb_first,
    input logic [15:0] insn, ram_data, csr_data,
    input logic [7:0] samples, rising, falling, owned,
    input logic stream_busy, stream_done, stream_error, armed,
    input logic sample_ready, sample_bit, mismatch, stuff_due, engine_fault,
    input logic [7:0] run_length,
    output logic running, late,
    output logic [7:0] next_pc, fault_pc, cause, message,
    output logic [15:0] age,
    output logic [7:0] gpio_data, gpio_oe, clear_rise, clear_fall,
    output logic ram_write, csr_write,
    output logic [7:0] ram_addr,
    output logic [15:0] bus_data,
    output logic launch, arm, disarm, cell_request, crc_init, crc_bit, clear_run,
    output logic operand_bit
);
    logic [15:0] regs [0:7];
    logic [15:0] tx, rx;
    logic zero, carry, parity;
    assign debug_data = regs[debug_index];
    logic [23:0] elapsed;
    logic [11:0] delay_left;
    logic load_pending;
    // 4-entry hardware return stack for deterministic 1-cycle CALL / RET.
    logic [7:0] ret_stack [0:3];
    logic [2:0] sp;
    wire [3:0] op = insn[15:12];
    wire [2:0] fn = insn[11:9];
    wire [2:0] dst = insn[8:6];
    wire [2:0] src = insn[5:3];
    wire [2:0] wait_pin = insn[9:7];
    logic [7:0] dst_sel;
    logic [15:0] dst_value;
    logic dst_sample;
    wire [15:0] imm = {{7{insn[8]}}, insn[8:0]};
    wire [15:0] target_age = {4'b0, insn[11:0]};
    wire [16:0] address_sum = {1'b0, regs[insn[7:5]]} + {12'b0, insn[4:0]};
    wire tx_bit = msb_first ? tx[15] : tx[0];
    wire pending = |((rising | falling) & event_mask);
    wire [15:0] conditions = {
        !pending, pending, !parity, parity, late, stream_error, stream_done,
        stuff_due, mismatch, !sample_bit, sample_bit, !carry, carry, !zero, zero, 1'b1
    };
    wire [3:0] wait_ok = {falling[wait_pin], rising[wait_pin],
                          samples[wait_pin], !samples[wait_pin]};
    wire busy = stream_busy || armed;
    wire pin_write = op == 4 && fn != 5 && fn != 7;
    wire halt = op == 0 && insn[11:8] == 0;
    logic stall, retire;
    logic [7:0] fault;
    logic [16:0] alu;

    // Decode the instruction destination once. The binary dst bits otherwise
    // drive many independent register and pin muxes across the sequencer.
    always_comb begin
        dst_sel = 8'b0;
        case (dst)
            3'd0: dst_sel = 8'b0000_0001;
            3'd1: dst_sel = 8'b0000_0010;
            3'd2: dst_sel = 8'b0000_0100;
            3'd3: dst_sel = 8'b0000_1000;
            3'd4: dst_sel = 8'b0001_0000;
            3'd5: dst_sel = 8'b0010_0000;
            3'd6: dst_sel = 8'b0100_0000;
            3'd7: dst_sel = 8'b1000_0000;
        endcase
        dst_value = 16'b0;
        dst_sample = 1'b0;
        for (int i = 0; i < 8; i++) begin
            dst_value |= regs[i] & {16{dst_sel[i]}};
            dst_sample |= samples[i] & dst_sel[i];
        end
    end

    assign ram_addr = address_sum[7:0];
    assign bus_data = regs[insn[10:8]];
    assign operand_bit = dst_value[0];
    assign cell_request = running && !pause_req && op == 14 && fn == 1 && armed;
    assign ram_write = retire && op == 12 && insn[11];
    assign csr_write = retire && op == 11 && insn[11];
    assign launch = retire && op == 13;
    assign arm = retire && op == 14 && fn == 0;
    assign disarm = retire && op == 14 && fn == 2;
    assign crc_init = retire && op == 14 && fn == 4;
    assign clear_run = retire && op == 14 && fn == 5;
    assign crc_bit = retire && op == 10 && fn == 6;

    always_comb begin
        case (fn)
            0: alu = {1'b0, regs[src]};
            1: alu = {1'b0, dst_value} + {1'b0, regs[src]};
            2, 6: alu = {1'b0, dst_value} - {1'b0, regs[src]};
            3: alu = {1'b0, dst_value & regs[src]};
            4: alu = {1'b0, dst_value | regs[src]};
            5: alu = {1'b0, dst_value ^ regs[src]};
            default: alu = {1'b0, ~regs[src]};
        endcase
        if (op == 3) alu = {1'b0, regs[fn]} + {1'b0, imm};
    end

    // Watchdog counts consecutive clocks spent on a blocking instruction.
    always_comb begin
        stall = 0;
        fault = 0;
        case (op)
            0: begin
                if (insn[11:8] == 5) begin
                    if (sp == 3'd4) fault = 6; // CALL stack overflow
                end else if (insn[11:8] == 6) begin
                    if (|insn[7:0]) fault = 1; // RET takes no operand
                    else if (sp == 3'd0) fault = 6; // RET stack underflow
                end else if (insn[11:8] > 4) fault = 1;
            end
            4: if (pin_write && |(owned & dst_sel)) fault = 2;
            5: stall = !wait_ok[insn[11:10]];
            6: begin
                if (insn[11:0] == 0) fault = 1;
                stall = (delay_left == 0) ? insn[11:0] > 1 : delay_left > 1;
            end
            7: stall = age < target_age;
            11: if (insn[11] && busy) fault = 2;
            12: begin
                stall = !insn[11] && !load_pending;
                if (stream_busy || |address_sum[16:8]) fault = 3;
            end
            13: if (busy || |insn[8:0]) fault = 2;
            14: case (fn)
                0: if (busy) fault = 2;
                1: begin
                    if (!armed) fault = 4;
                    stall = !sample_ready;
                end
                3: stall = !stream_done;
                default: ;
            endcase
            default: ;
        endcase
        // DISARM on the boundary is the legal way to finish a full last
        // bit. Missing a CELL on any other active boundary is an underrun.
        if (engine_fault && !(op == 14 && fn == 2)) fault = 4;
        if (stall && watchdog != 0 && elapsed >= watchdog - 1'b1) fault = 5;
        retire = running && !stall && fault == 0 && !stop && !cpu_clear && !pause_req;
        next_pc = pc;
        if (go) next_pc = entry_pc;
        else if (retire) begin
            next_pc = pc + 1'b1;
            if (op == 0 && insn[11:8] == 5) next_pc = insn[7:0]; // CALL
            if (op == 0 && insn[11:8] == 6) next_pc = ret_stack[sp[1:0] - 2'd1]; // RET
            if (op == 8 && conditions[insn[11:8]]) next_pc = insn[7:0];
            if (op == 9 && regs[fn] != 1) next_pc = insn[7:0];
        end
        clear_rise = 0;
        clear_fall = 0;
        if (retire && op == 0 && insn[11:8] == 3) begin
            clear_rise = insn[7:0];
            clear_fall = insn[7:0];
        end
        if (retire && op == 5) begin
            if (insn[11:10] == 2) clear_rise[wait_pin] = 1;
            if (insn[11:10] == 3) clear_fall[wait_pin] = 1;
        end
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            paused <= 0;
            stepping <= 0;
            running <= 0;
            pc <= 0;
            cause <= 0;
            fault_pc <= 0;
            gpio_oe <= 0;
            gpio_data <= 0;
            message <= 0;
            age <= 0;
            late <= 0;
            elapsed <= 0;
            delay_left <= 0;
            load_pending <= 0;
            tx <= 0;
            rx <= 0;
            parity <= 0;
            zero <= 0;
            carry <= 0;
            sp <= 0;
            for (int i = 0; i < 4; i++) ret_stack[i] <= 0;
            for (int i = 0; i < 8; i++) regs[i] <= 0;
        end else if (go || cpu_clear) begin
            running <= go;
            paused <= 0;
            stepping <= step_req;
            pc <= entry_pc;
            cause <= 0;
            fault_pc <= 0;
            message <= 0;
            age <= 0;
            late <= 0;
            elapsed <= 0;
            delay_left <= 0;
            load_pending <= 0;
            gpio_oe <= 0;
            gpio_data <= 0;
            tx <= 0;
            rx <= 0;
            parity <= 0;
            zero <= 0;
            carry <= 0;
            sp <= 0;
            for (int i = 0; i < 4; i++) ret_stack[i] <= 0;
            for (int i = 0; i < 8; i++) regs[i] <= 0;
        end else if (resume_req) begin
            // The instruction RAM reloads the suspended PC on this edge.
            running <= 1;
            paused <= 0;
            stepping <= step_req;
        end else if (running && pause_req) begin
            running <= 0;
            paused <= 1;
            stepping <= 0;
            // Debug reads may steal the RAM port. Replay an unfinished LD.
            load_pending <= 0;
        end else if (running) begin
            pc <= next_pc;
            if (fault_clear) cause <= 0;
            if (age != '1) age <= age + 1'b1;
            elapsed <= stall ? elapsed + 1'b1 : 0;
            load_pending <= stall && op == 12;
            delay_left <= 0;
            if (op == 6 && stall)
                delay_left <= (delay_left == 0 ? insn[11:0] : delay_left) - 1'b1;
            // Do not restore stale GPIO enables when a stream finishes.
            gpio_oe <= gpio_oe & ~owned;
            if (stop || halt || fault != 0) begin
                pc <= pc;
                running <= 0;
                paused <= 0;
                stepping <= 0;
                gpio_oe <= 0;
                cause <= fault;
                fault_pc <= pc;
            end else if (retire) begin
                // Count completed instructions, never fetches or stall cycles.
                if (stepping) begin
                    running <= 0;
                    paused <= 1;
                    stepping <= 0;
                end
                case (op)
                    0: begin
                        if (insn[11:8] == 2) age <= 1;
                        if (insn[11:8] == 4) message <= insn[7:0];
                        if (insn[11:8] == 5) begin
                            ret_stack[sp[1:0]] <= pc + 1'b1;
                            sp <= sp + 3'd1;
                        end
                        if (insn[11:8] == 6) sp <= sp - 3'd1;
                    end
                    1: regs[fn] <= {7'b0, insn[8:0]};
                    2, 3: begin
                        if (op == 3) regs[fn] <= alu[15:0];
                        zero <= alu[15:0] == 0;
                        if (op == 3 || fn == 1) carry <= alu[16];
                        else if (fn == 2 || fn == 6) carry <= ~alu[16];
                    end
                    4: begin
                        for (int i = 0; i < 8; i++) begin
                            if (dst_sel[i]) begin
                                if (pin_write) gpio_oe[i] <= fn != 2;
                                case (fn)
                                    0: gpio_data[i] <= 0;
                                    1: gpio_data[i] <= 1;
                                    3: gpio_data[i] <= !gpio_data[i];
                                    4: gpio_data[i] <= regs[src][0];
                                    6: gpio_data[i] <= tx_bit;
                                    default: ;
                                endcase
                            end
                        end
                        case (fn)
                            5: begin
                                regs[src] <= {15'b0, dst_sample};
                                zero <= !dst_sample;
                            end
                            6: begin
                                tx <= msb_first ? tx << 1 : tx >> 1;
                                parity <= parity ^ tx_bit;
                            end
                            7: begin
                                rx <= msb_first ? {rx[14:0], samples[dst]} :
                                                  {samples[dst], rx[15:1]};
                                parity <= parity ^ samples[dst];
                            end
                            default: ; // RELEASE only changes the output enable.
                        endcase
                    end
                    7: if (age > target_age) late <= 1;
                    9: regs[fn] <= regs[fn] - 1'b1;
                    10: case (fn)
                        0: tx <= dst_value;
                        2: rx <= 0;
                        3: parity <= 0;
                        4, 5: begin
                            carry <= fn == 4 ? dst_value[15] : dst_value[0];
                            zero <= fn == 4 ? dst_value[14:0] == 0 : dst_value[15:1] == 0;
                        end
                        7: ; // Register write is decoded below.
                        default: ; // CRCBIT is handled by the bit engine.
                    endcase
                    11: if (!insn[11]) regs[insn[10:8]] <= csr_data;
                    12: if (!insn[11]) regs[insn[10:8]] <= ram_data;
                    15: regs[fn][15:7] <= insn[8:0];
                    default: ;
                endcase
                // Keep register writes local to each decoded destination.
                for (int i = 0; i < 8; i++) begin
                    if (dst_sel[i]) begin
                        case (op)
                            2: if (fn != 6) regs[i] <= alu[15:0];
                            10: case (fn)
                                1: regs[i] <= rx;
                                4: regs[i] <= dst_value << 1;
                                5: regs[i] <= dst_value >> 1;
                                7: regs[i] <= {15'b0, parity};
                                default: ;
                            endcase
                            14: begin
                                if (fn == 6) regs[i] <= {15'b0, sample_bit};
                                if (fn == 7) regs[i] <= {8'b0, run_length};
                            end
                            default: ;
                        endcase
                    end
                end
            end
            if (pin_clear) begin
                gpio_data <= 0;
                gpio_oe <= 0;
            end
        end else begin
            if (pin_clear) begin
                gpio_data <= 0;
                gpio_oe <= 0;
            end
            if (fault_clear) begin
                cause <= 0;
                fault_pc <= 0;
            end
        end
    end
endmodule

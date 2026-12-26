// Readable copy of rtl/sequencer.sv (kept in docs/ so Makefile's `wildcard rtl/*.sv`
// does not pick it up). Arranged strictly top-to-bottom in dataflow order:
//   constants -> state -> decode -> ALU -> control -> outputs -> state update
//
// Single-issue, in-order 16-bit sequencer with no pipeline. next_pc drives the
// synchronous 256x16 instruction SRAM directly so taken branches retire in one
// clock with no delay slots. Blocking ops (WAIT, DELAY, AT, LD, CELL, JOIN)
// hold stall high and re-fetch the same PC without retiring twice.

module sequencer_readable (
    input  logic        clk,
    input  logic        reset_n,
    input  logic        go,
    input  logic        stop,
    input  logic        resume_req,
    input  logic        pause_req,
    input  logic        step_req,
    input  logic        cpu_clear,
    input  logic        pin_clear,
    input  logic        fault_clear,

    input  logic [2:0]  debug_index,
    output logic [15:0] debug_data,
    output logic [7:0]  pc,
    output logic        paused,
    output logic        stepping,

    input  logic [7:0]  entry_pc,
    input  logic [7:0]  event_mask,
    input  logic [23:0] watchdog,
    input  logic        msb_first,

    input  logic [15:0] insn,
    input  logic [15:0] ram_data,
    input  logic [15:0] csr_data,

    input  logic [7:0]  samples,
    input  logic [7:0]  rising,
    input  logic [7:0]  falling,
    input  logic [7:0]  owned,

    input  logic        stream_busy,
    input  logic        stream_done,
    input  logic        stream_error,
    input  logic        armed,
    input  logic        sample_ready,
    input  logic        sample_bit,
    input  logic        mismatch,
    input  logic        stuff_due,
    input  logic        engine_fault,
    input  logic [7:0]  run_length,

    output logic        running,
    output logic        late,
    output logic [7:0]  next_pc,
    output logic [7:0]  fault_pc,
    output logic [7:0]  cause,
    output logic [7:0]  message,
    output logic [15:0] age,

    output logic [7:0]  gpio_data,
    output logic [7:0]  gpio_oe,
    output logic [7:0]  clear_rise,
    output logic [7:0]  clear_fall,

    output logic        ram_write,
    output logic        csr_write,
    output logic [7:0]  ram_addr,
    output logic [15:0] bus_data,

    output logic        launch,
    output logic        arm,
    output logic        disarm,
    output logic        cell_request,
    output logic        crc_init,
    output logic        crc_bit,
    output logic        clear_run,
    output logic        operand_bit
);

    // -------------------------------------------------------------------------
    // Constants
    // -------------------------------------------------------------------------
    localparam logic [3:0] OP_SYS   = 4'd0;  // HALT, NOP, MARK, CLR, SIGNAL
    localparam logic [3:0] OP_LDI   = 4'd1;
    localparam logic [3:0] OP_ALU   = 4'd2;  // MOV, ADD, SUB, AND, OR, XOR, CMP, NOT
    localparam logic [3:0] OP_ADDI  = 4'd3;
    localparam logic [3:0] OP_GPIO  = 4'd4;  // LOW, HIGH, RELEASE, TOGGLE, PUT, GET, OUT, IN
    localparam logic [3:0] OP_WAIT  = 4'd5;  // lo, hi, rise, fall
    localparam logic [3:0] OP_DELAY = 4'd6;
    localparam logic [3:0] OP_AT    = 4'd7;
    localparam logic [3:0] OP_BR    = 4'd8;
    localparam logic [3:0] OP_DJNZ  = 4'd9;
    localparam logic [3:0] OP_SHIFT = 4'd10; // TXLOAD, RXREAD, RXCLR, PARCLR, SHL, SHR, CRCBIT, PARRD
    localparam logic [3:0] OP_CSR   = 4'd11;
    localparam logic [3:0] OP_MEM   = 4'd12; // LD / ST packet SRAM
    localparam logic [3:0] OP_START = 4'd13;
    localparam logic [3:0] OP_BIT   = 4'd14; // ARM, CELL, DISARM, JOIN, CRCINIT, RUNCLR, SAMPLE, TAG
    localparam logic [3:0] OP_LHI   = 4'd15;

    localparam logic [7:0] FAULT_NONE    = 8'd0;
    localparam logic [7:0] FAULT_ILLEGAL = 8'd1; // bad SYS sub-op or DELAY 0
    localparam logic [7:0] FAULT_BUSY    = 8'd2; // pin owned, engine busy, or bad START args
    localparam logic [7:0] FAULT_MEM     = 8'd3; // stream owns RAM or address >= 256
    localparam logic [7:0] FAULT_ENGINE  = 8'd4; // CELL unarmed or bit-engine underrun
    localparam logic [7:0] FAULT_WDT     = 8'd5; // watchdog expired during stall

    // -------------------------------------------------------------------------
    // Architectural state
    // -------------------------------------------------------------------------
    logic [15:0] regs [0:7];
    logic [15:0] tx, rx;
    logic zero, carry, parity; // carry: overflow on ADD/ADDI, no borrow on SUB/CMP
    logic [23:0] elapsed;      // consecutive stall cycles (for watchdog)
    logic [11:0] delay_left;
    logic load_pending;        // high on the 2nd cycle of LD

    // -------------------------------------------------------------------------
    // 1. Instruction decode
    //   op          insn[15:12]  Top-level opcode (OP_SYS..OP_LHI)
    //   fn          insn[11:9]   Sub-op, or dst register for LDI/ADDI/DJNZ/LHI
    //   dst         insn[8:6]    Destination reg (ALU/SHIFT/BIT) or pin index (GPIO)
    //   src         insn[5:3]    Source reg (ALU) or target reg (PUT/GET)
    //   wait_pin    insn[9:7]    Pin index monitored by WAIT
    //   imm         insn[8:0]    9-bit signed immediate for ADDI (-256..+255),
    //                            sign-extended to 16 bits by replicating insn[8]
    //   target_age  insn[11:0]   12-bit unsigned target age for AT (0..4095),
    //                            zero-extended to 16 bits to match `age`
    //   address_sum [base+off]   17-bit unsigned LD/ST address (regs[insn[7:5]] +
    //                            insn[4:0]); bits [16:8] catch >= 256 or wrap-around
    // -------------------------------------------------------------------------
    logic [3:0] op;
    logic [2:0] fn, dst, src, wait_pin;
    logic [15:0] imm, target_age;
    logic [16:0] address_sum;

    assign op = insn[15:12];
    assign fn = insn[11:9];
    assign dst = insn[8:6];
    assign src = insn[5:3];
    assign wait_pin = insn[9:7];
    assign imm = {{7{insn[8]}}, insn[8:0]};
    assign target_age = {4'b0, insn[11:0]};
    assign address_sum = {1'b0, regs[insn[7:5]]} + {12'b0, insn[4:0]};

    // Decode dst once into a one-hot mask for use in ALU, SHIFT, BIT, and GPIO instructions.
    logic [7:0] dst_sel;
    logic [15:0] dst_value;
    logic dst_sample;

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

        // Combine the selected register values and sampled pin states into dst_value and dst_sample
        for (int i = 0; i < 8; i++) begin
            dst_value |= regs[i] & {16{dst_sel[i]}};
            dst_sample |= samples[i] & dst_sel[i];
        end
    end

    logic tx_bit, pending, busy, pin_write, halt;
    logic [15:0] conditions;
    logic [3:0] wait_ok;

    assign tx_bit = msb_first ? tx[15] : tx[0];
    assign pending = |((rising | falling) & event_mask);
    assign busy = stream_busy || armed;
    assign pin_write = (op == OP_GPIO) && (fn != 3'd5) && (fn != 3'd7); // exclude GET, IN
    assign halt = (op == OP_SYS) && (insn[11:8] == 4'd0);

    // Branch conditions indexed by insn[11:8]
    assign conditions = {
        !pending, pending, !parity, parity, late, stream_error, stream_done,
        stuff_due, mismatch, !sample_bit, sample_bit, !carry, carry, !zero, zero, 1'b1
    };

    // WAIT modes: 0=lo, 1=hi, 2=rise, 3=fall
    assign wait_ok = {falling[wait_pin], rising[wait_pin],
                      samples[wait_pin], !samples[wait_pin]};

    // -------------------------------------------------------------------------
    // 2. Execute: 16-bit ALU (bit 16 holds carry / borrow)
    // -------------------------------------------------------------------------
    logic [16:0] alu;

    always_comb begin
        case (fn)
            3'd0:    alu = {1'b0, regs[src]};
            3'd1:    alu = {1'b0, dst_value} + {1'b0, regs[src]};
            3'd2,
            3'd6:    alu = {1'b0, dst_value} - {1'b0, regs[src]};
            3'd3:    alu = {1'b0, dst_value & regs[src]};
            3'd4:    alu = {1'b0, dst_value | regs[src]};
            3'd5:    alu = {1'b0, dst_value ^ regs[src]};
            default: alu = {1'b0, ~regs[src]};
        endcase
        if (op == OP_ADDI)
            alu = {1'b0, regs[fn]} + {1'b0, imm};
    end

    // -------------------------------------------------------------------------
    // 3. Control: stall, fault, retire, next_pc, and sticky-edge clears
    // -------------------------------------------------------------------------
    logic stall, retire;
    logic [7:0] fault;

    always_comb begin
        stall = 1'b0;
        fault = FAULT_NONE;

        case (op)
            OP_SYS: if (insn[11:8] > 4'd4) fault = FAULT_ILLEGAL;
            OP_GPIO: if (pin_write && |(owned & dst_sel)) fault = FAULT_BUSY;
            OP_WAIT: stall = !wait_ok[insn[11:10]];
            OP_DELAY: begin
                if (insn[11:0] == 12'd0) fault = FAULT_ILLEGAL;
                stall = (delay_left == 12'd0) ? (insn[11:0] > 12'd1) : (delay_left > 12'd1);
            end
            OP_AT: stall = (age < target_age);
            OP_CSR: if (insn[11] && busy) fault = FAULT_BUSY;
            OP_MEM: begin
                // LD needs an extra cycle for synchronous SRAM readback
                stall = !insn[11] && !load_pending;
                if (stream_busy || |address_sum[16:8]) fault = FAULT_MEM;
            end
            OP_START: if (busy || |insn[8:0]) fault = FAULT_BUSY;
            OP_BIT: case (fn)
                3'd0: if (busy) fault = FAULT_BUSY;
                3'd1: begin
                    if (!armed) fault = FAULT_ENGINE;
                    stall = !sample_ready;
                end
                3'd3: stall = !stream_done;
                default: ;
            endcase
            default: ;
        endcase

        // DISARM on the active boundary is legal to finish a last bit; any other
        // active boundary without a CELL is an underrun.
        if (engine_fault && !((op == OP_BIT) && (fn == 3'd2)))
            fault = FAULT_ENGINE;

        if (stall && (watchdog != 24'd0) && (elapsed >= watchdog - 1'b1))
            fault = FAULT_WDT;

        retire = running && !stall && (fault == FAULT_NONE) && !stop && !cpu_clear && !pause_req;

        next_pc = pc;
        if (go) begin
            next_pc = entry_pc;
        end else if (retire) begin
            next_pc = pc + 1'b1;
            if ((op == OP_BR) && conditions[insn[11:8]]) next_pc = insn[7:0];
            if ((op == OP_DJNZ) && (regs[fn] != 16'd1)) next_pc = insn[7:0];
        end

        clear_rise = 8'b0;
        clear_fall = 8'b0;
        if (retire && (op == OP_SYS) && (insn[11:8] == 4'd3)) begin
            clear_rise = insn[7:0];
            clear_fall = insn[7:0];
        end
        if (retire && (op == OP_WAIT)) begin
            if (insn[11:10] == 2'd2) clear_rise[wait_pin] = 1'b1;
            if (insn[11:10] == 2'd3) clear_fall[wait_pin] = 1'b1;
        end
    end

    // -------------------------------------------------------------------------
    // 4. Combinational outputs (all inputs computed above)
    // -------------------------------------------------------------------------
    assign debug_data = regs[debug_index];
    assign ram_addr = address_sum[7:0];
    assign bus_data = regs[insn[10:8]];
    assign operand_bit = dst_value[0];

    assign cell_request = running && !pause_req && (op == OP_BIT) && (fn == 3'd1) && armed;
    assign ram_write = retire && (op == OP_MEM) && insn[11];
    assign csr_write = retire && (op == OP_CSR) && insn[11];
    assign launch = retire && (op == OP_START);
    assign arm = retire && (op == OP_BIT) && (fn == 3'd0);
    assign disarm = retire && (op == OP_BIT) && (fn == 3'd2);
    assign crc_init = retire && (op == OP_BIT) && (fn == 3'd4);
    assign clear_run = retire && (op == OP_BIT) && (fn == 3'd5);
    assign crc_bit = retire && (op == OP_SHIFT) && (fn == 3'd6);

    // -------------------------------------------------------------------------
    // 5. State update / writeback
    // -------------------------------------------------------------------------
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            paused <= 1'b0;
            stepping <= 1'b0;
            running <= 1'b0;
            pc <= 8'd0;
            cause <= FAULT_NONE;
            fault_pc <= 8'd0;
            gpio_oe <= 8'd0;
            gpio_data <= 8'd0;
            message <= 8'd0;
            age <= 16'd0;
            late <= 1'b0;
            elapsed <= 24'd0;
            delay_left <= 12'd0;
            load_pending <= 1'b0;
            tx <= 16'd0;
            rx <= 16'd0;
            parity <= 1'b0;
            zero <= 1'b0;
            carry <= 1'b0;
            for (int i = 0; i < 8; i++) regs[i] <= 16'd0;
        end else if (go || cpu_clear) begin
            running <= go;
            paused <= 1'b0;
            stepping <= step_req;
            pc <= entry_pc;
            cause <= FAULT_NONE;
            fault_pc <= 8'd0;
            message <= 8'd0;
            age <= 16'd0;
            late <= 1'b0;
            elapsed <= 24'd0;
            delay_left <= 12'd0;
            load_pending <= 1'b0;
            gpio_oe <= 8'd0;
            gpio_data <= 8'd0;
            tx <= 16'd0;
            rx <= 16'd0;
            parity <= 1'b0;
            zero <= 1'b0;
            carry <= 1'b0;
            for (int i = 0; i < 8; i++) regs[i] <= 16'd0;
        end else if (resume_req) begin
            // IMEM reloads the suspended PC on this edge
            running <= 1'b1;
            paused <= 1'b0;
            stepping <= step_req;
        end else if (running && pause_req) begin
            running <= 1'b0;
            paused <= 1'b1;
            stepping <= 1'b0;
            // Debug reads can borrow the RAM port, so replay an unfinished LD on resume
            load_pending <= 1'b0;
        end else if (running) begin
            pc <= next_pc;
            if (fault_clear) cause <= FAULT_NONE;
            if (age != 16'hFFFF) age <= age + 1'b1;
            elapsed <= stall ? (elapsed + 1'b1) : 24'd0;
            load_pending <= stall && (op == OP_MEM);
            delay_left <= 12'd0;
            if ((op == OP_DELAY) && stall)
                delay_left <= ((delay_left == 12'd0) ? insn[11:0] : delay_left) - 1'b1;

            // Drop GPIO enables for any pin handed off to the stream engine
            gpio_oe <= gpio_oe & ~owned;

            if (stop || halt || (fault != FAULT_NONE)) begin
                pc <= pc;
                running <= 1'b0;
                paused <= 1'b0;
                stepping <= 1'b0;
                gpio_oe <= 8'd0;
                cause <= fault;
                fault_pc <= pc;
            end else if (retire) begin
                if (stepping) begin
                    running <= 1'b0;
                    paused <= 1'b1;
                    stepping <= 1'b0;
                end

                case (op)
                    OP_SYS: begin
                        if (insn[11:8] == 4'd2) age <= 16'd1;      // MARK
                        if (insn[11:8] == 4'd4) message <= insn[7:0];
                    end
                    OP_LDI: regs[fn] <= {7'b0, insn[8:0]};
                    OP_ALU,
                    OP_ADDI: begin
                        if (op == OP_ADDI) regs[fn] <= alu[15:0];
                        zero <= (alu[15:0] == 16'd0);
                        if ((op == OP_ADDI) || (fn == 3'd1))
                            carry <= alu[16];
                        else if ((fn == 3'd2) || (fn == 3'd6))
                            carry <= ~alu[16];
                    end
                    OP_GPIO: begin
                        for (int i = 0; i < 8; i++) begin
                            if (dst_sel[i]) begin
                                if (pin_write) gpio_oe[i] <= (fn != 3'd2); // RELEASE clears OE
                                case (fn)
                                    3'd0: gpio_data[i] <= 1'b0;
                                    3'd1: gpio_data[i] <= 1'b1;
                                    3'd3: gpio_data[i] <= !gpio_data[i];
                                    3'd4: gpio_data[i] <= regs[src][0];
                                    3'd6: gpio_data[i] <= tx_bit;
                                    default: ;
                                endcase
                            end
                        end
                        case (fn)
                            3'd5: begin // GET
                                regs[src] <= {15'b0, dst_sample};
                                zero <= !dst_sample;
                            end
                            3'd6: begin // OUT
                                tx <= msb_first ? (tx << 1) : (tx >> 1);
                                parity <= parity ^ tx_bit;
                            end
                            3'd7: begin // IN
                                rx <= msb_first ? {rx[14:0], samples[dst]}
                                                : {samples[dst], rx[15:1]};
                                parity <= parity ^ samples[dst];
                            end
                            default: ;
                        endcase
                    end
                    OP_AT: if (age > target_age) late <= 1'b1;
                    OP_DJNZ: regs[fn] <= regs[fn] - 1'b1;
                    OP_SHIFT: case (fn)
                        3'd0: tx <= dst_value;
                        3'd2: rx <= 16'd0;
                        3'd3: parity <= 1'b0;
                        3'd4: begin // SHL
                            carry <= dst_value[15];
                            zero <= (dst_value[14:0] == 15'd0);
                        end
                        3'd5: begin // SHR
                            carry <= dst_value[0];
                            zero <= (dst_value[15:1] == 15'd0);
                        end
                        default: ; // RXREAD/PARRD handled via dst_sel below; CRCBIT in bit engine
                    endcase
                    OP_CSR: if (!insn[11]) regs[insn[10:8]] <= csr_data;
                    OP_MEM: if (!insn[11]) regs[insn[10:8]] <= ram_data;
                    OP_LHI: regs[fn][15:7] <= insn[8:0];
                    default: ;
                endcase

                // Shared one-hot register writeback for dst-addressed instructions
                for (int i = 0; i < 8; i++) begin
                    if (dst_sel[i]) begin
                        case (op)
                            OP_ALU: if (fn != 3'd6) regs[i] <= alu[15:0];
                            OP_SHIFT: case (fn)
                                3'd1: regs[i] <= rx;
                                3'd4: regs[i] <= dst_value << 1;
                                3'd5: regs[i] <= dst_value >> 1;
                                3'd7: regs[i] <= {15'b0, parity};
                                default: ;
                            endcase
                            OP_BIT: begin
                                if (fn == 3'd6) regs[i] <= {15'b0, sample_bit};
                                if (fn == 3'd7) regs[i] <= {8'b0, run_length};
                            end
                            default: ;
                        endcase
                    end
                end
            end

            if (pin_clear) begin
                gpio_data <= 8'd0;
                gpio_oe <= 8'd0;
            end
        end else begin
            if (pin_clear) begin
                gpio_data <= 8'd0;
                gpio_oe <= 8'd0;
            end
            if (fault_clear) begin
                cause <= FAULT_NONE;
                fault_pc <= 8'd0;
            end
        end
    end

endmodule

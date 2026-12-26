// =============================================================================
// sequencer_readable.sv
// -----------------------------------------------------------------------------
// Reformatted, documented, behavior-equivalent reference version of
// rtl/sequencer.sv. Placed in docs/ so it does not collide with Makefile's
// `wildcard rtl/*.sv` build list.
//
// Architecture overview:
//   - Single-issue, in-order, 16-bit protocol sequencer (no pipeline).
//   - `next_pc` drives the synchronous 256x16 instruction SRAM directly so
//     taken branches take 1 clock with no hidden delay slots.
//   - Blocking instructions (WAIT, DELAY, AT, LD, CELL, JOIN) assert `stall`
//     and re-fetch the same PC without retiring twice.
//   - `pin_clear`, `cpu_clear`, and `fault_clear` support SWD debug reset
//     without resetting the SWD link itself.
// =============================================================================

module sequencer_readable (
    // ---- Clock, reset, and run/debug control ----
    input  logic        clk,
    input  logic        reset_n,       // Active-low async reset
    input  logic        go,            // Start execution from entry_pc (clears CPU state)
    input  logic        stop,          // External stop request
    input  logic        resume_req,    // Resume from debug pause (reloads PC in IMEM)
    input  logic        pause_req,     // Request debug pause after current boundary
    input  logic        step_req,      // Single-step mode (pause after 1 retired insn)
    input  logic        cpu_clear,     // Reset CPU architectural state without running
    input  logic        pin_clear,     // Force GPIO outputs and OEs to 0
    input  logic        fault_clear,   // Clear latched fault cause (and fault_pc if halted)

    // ---- Debug register readback ----
    input  logic [2:0]  debug_index,   // Register index R0..R7 to inspect
    output logic [15:0] debug_data,    // Value of regs[debug_index]
    output logic [7:0]  pc,            // Current program counter
    output logic        paused,        // High when suspended by debug port
    output logic        stepping,      // High when executing a single-step request

    // ---- Static/CSR configuration ----
    input  logic [7:0]  entry_pc,      // Start address loaded on `go` / `cpu_clear`
    input  logic [7:0]  event_mask,    // Selects pins contributing to `event` branch cond
    input  logic [23:0] watchdog,      // Max consecutive stall cycles (0 = disabled)
    input  logic        msb_first,     // Shift direction for OUT/IN (0 = LSB, 1 = MSB)

    // ---- Instruction, memory, and CSR data inputs ----
    input  logic [15:0] insn,          // Current 16-bit instruction word from IMEM
    input  logic [15:0] ram_data,      // Packet SRAM read data (valid after LD stall)
    input  logic [15:0] csr_data,      // CSR read data

    // ---- Synchronized pins and ownership ----
    input  logic [7:0]  samples,       // Two-stage synchronized pin levels
    input  logic [7:0]  rising,        // Sticky rising-edge flags per pin
    input  logic [7:0]  falling,       // Sticky falling-edge flags per pin
    input  logic [7:0]  owned,         // Mask of pins currently owned by stream engine

    // ---- Stream / bit-engine status inputs ----
    input  logic        stream_busy,   // Autonomous TX/RX stream is active
    input  logic        stream_done,   // Stream completed
    input  logic        stream_error,  // Stream ended with error
    input  logic        armed,         // Bit engine is armed for CELL operations
    input  logic        sample_ready,  // Bit engine reached current CELL sample point
    input  logic        sample_bit,    // Sampled RX bit from bit engine
    input  logic        mismatch,      // TX vs RX mismatch latched at sample point
    input  logic        stuff_due,     // Run length reached bit-stuffing threshold
    input  logic        engine_fault,  // Underrun / missed CELL boundary in bit engine
    input  logic [7:0]  run_length,    // Current consecutive identical bit count

    // ---- Execution status outputs ----
    output logic        running,       // High while fetching/executing instructions
    output logic        late,          // Sticky flag set when AT arrives after target_age
    output logic [7:0]  next_pc,       // Next address driven directly to IMEM
    output logic [7:0]  fault_pc,      // PC latched on stop, HALT, or fault
    output logic [7:0]  cause,         // Fault cause code (0 = none, 1..5 see below)
    output logic [7:0]  message,       // Last byte written by SIGNAL
    output logic [15:0] age,           // Saturating 16-bit cycle counter since MARK

    // ---- GPIO and sticky-edge clear outputs ----
    output logic [7:0]  gpio_data,     // Registered output data for P0..P7
    output logic [7:0]  gpio_oe,       // Registered output enables for P0..P7
    output logic [7:0]  clear_rise,    // Clear pulse for sticky rising-edge flags
    output logic [7:0]  clear_fall,    // Clear pulse for sticky falling-edge flags

    // ---- Packet SRAM / CSR bus interface ----
    output logic        ram_write,     // Store strobe (ST instruction)
    output logic        csr_write,     // CSR write strobe (CSRW instruction)
    output logic [7:0]  ram_addr,      // Unsigned word address for LD/ST
    output logic [15:0] bus_data,      // Write data for ST / CSRW

    // ---- Stream and bit-engine command pulses ----
    output logic        launch,        // START tx/rx,slot
    output logic        arm,           // ARM bit engine
    output logic        disarm,        // DISARM bit engine
    output logic        cell_request,  // Active while executing CELL in armed mode
    output logic        crc_init,      // CRCINIT
    output logic        crc_bit,       // CRCBIT
    output logic        clear_run,     // RUNCLR
    output logic        operand_bit    // regs[dst][0] sent to CELL / CRCBIT
);

    // =========================================================================
    // Constants: Opcodes, Sub-functions, and Fault Codes
    // =========================================================================

    // Top 4-bit opcodes (insn[15:12])
    localparam logic [3:0] OP_SYS    = 4'd0;   // HALT, NOP, MARK, CLR, SIGNAL
    localparam logic [3:0] OP_LDI    = 4'd1;   // Zero-extended 9-bit load immediate
    localparam logic [3:0] OP_ALU    = 4'd2;   // MOV, ADD, SUB, AND, OR, XOR, CMP, NOT
    localparam logic [3:0] OP_ADDI   = 4'd3;   // Signed 9-bit add immediate
    localparam logic [3:0] OP_GPIO   = 4'd4;   // LOW, HIGH, RELEASE, TOGGLE, PUT, GET, OUT, IN
    localparam logic [3:0] OP_WAIT   = 4'd5;   // WAIT lo/hi/rise/fall, pin
    localparam logic [3:0] OP_DELAY  = 4'd6;   // Exact n-cycle delay (1..4095)
    localparam logic [3:0] OP_AT     = 4'd7;   // Wait until age >= target_age
    localparam logic [3:0] OP_BR     = 4'd8;   // Conditional branch
    localparam logic [3:0] OP_DJNZ   = 4'd9;   // Decrement and jump if nonzero
    localparam logic [3:0] OP_SHIFT  = 4'd10;  // TXLOAD, RXREAD, RXCLR, PARCLR, SHL, SHR, CRCBIT, PARRD
    localparam logic [3:0] OP_CSR    = 4'd11;  // CSRR / CSRW
    localparam logic [3:0] OP_MEM    = 4'd12;  // LD / ST packet SRAM word
    localparam logic [3:0] OP_START  = 4'd13;  // START tx/rx, slot
    localparam logic [3:0] OP_BIT    = 4'd14;  // ARM, CELL, DISARM, JOIN, CRCINIT, RUNCLR, SAMPLE, TAG
    localparam logic [3:0] OP_LHI    = 4'd15;  // Load bits [15:7], preserve [6:0]

    // Fault codes latched into `cause`
    localparam logic [7:0] FAULT_NONE    = 8'd0;
    localparam logic [7:0] FAULT_ILLEGAL = 8'd1;  // Unknown SYS fn or DELAY 0
    localparam logic [7:0] FAULT_BUSY    = 8'd2;  // Owned pin write, busy CSRW/START/ARM, bad START args
    localparam logic [7:0] FAULT_MEM     = 8'd3;  // LD/ST while stream busy or address >= 256
    localparam logic [7:0] FAULT_ENGINE  = 8'd4;  // CELL when unarmed, or bit-engine underrun
    localparam logic [7:0] FAULT_WDT     = 8'd5;  // Watchdog expired during stall

    // =========================================================================
    // 1. Internal Architectural State
    // =========================================================================

    logic [15:0] regs [0:7];     // General-purpose registers R0..R7
    logic [15:0] tx, rx;         // 16-bit TX and RX shift registers
    logic        zero;           // Z flag
    logic        carry;          // C flag (1 = overflow on ADD/ADDI, no borrow on SUB/CMP)
    logic        parity;         // Running XOR parity of shifted IN/OUT bits

    logic [23:0] elapsed;        // Consecutive stall cycles (for watchdog)
    logic [11:0] delay_left;     // Remaining cycles for an active DELAY instruction
    logic        load_pending;   // High on the 2nd cycle of LD (waiting for SRAM readback)

    assign debug_data = regs[debug_index];

    // =========================================================================
    // 2. Instruction Field Extraction & Immediate Decode
    // =========================================================================

    wire [3:0]  op         = insn[15:12];
    wire [2:0]  fn         = insn[11:9];   // Sub-op (or dst reg for LDI/ADDI/DJNZ/LHI)
    wire [2:0]  dst        = insn[8:6];    // Dst reg (ALU/SHIFT/BIT) or pin index (GPIO)
    wire [2:0]  src        = insn[5:3];    // Src reg (ALU) or target reg (PUT/GET)
    wire [2:0]  wait_pin   = insn[9:7];    // Pin index for WAIT
    wire [15:0] imm        = {{7{insn[8]}}, insn[8:0]};  // Sign-extended 9-bit immediate
    wire [15:0] target_age = {4'b0, insn[11:0]};         // Unsigned 12-bit age target for AT

    // Unsigned packet SRAM word address: regs[base] + offset
    wire [16:0] address_sum = {1'b0, regs[insn[7:5]]} + {12'b0, insn[4:0]};

    // =========================================================================
    // 3. One-Hot Destination Decode
    // -------------------------------------------------------------------------
    // Decode `dst` once into an 8-bit one-hot mask (`dst_sel`) and pre-mux
    // `dst_value` / `dst_sample`. This avoids repeating separate 8:1 muxes
    // for every register and pin operation across the sequencer.
    // =========================================================================

    logic [7:0]  dst_sel;
    logic [15:0] dst_value;
    logic        dst_sample;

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

        dst_value  = 16'b0;
        dst_sample = 1'b0;
        for (int i = 0; i < 8; i++) begin
            dst_value  |= regs[i]    & {16{dst_sel[i]}};
            dst_sample |= samples[i] & dst_sel[i];
        end
    end

    // =========================================================================
    // 4. Condition Codes, Wait Checks, and Instruction Classification
    // =========================================================================

    wire tx_bit    = msb_first ? tx[15] : tx[0];
    wire pending   = |((rising | falling) & event_mask);
    wire busy      = stream_busy || armed;
    wire pin_write = (op == OP_GPIO) && (fn != 3'd5) && (fn != 3'd7); // Exclude GET, IN
    wire halt      = (op == OP_SYS)  && (insn[11:8] == 4'd0);

    // Branch condition vector indexed by insn[11:8] (conditions 0..15)
    wire [15:0] conditions = {
        !pending,     // 15: !event
         pending,     // 14:  event
        !parity,      // 13: !parity
         parity,      // 12:  parity
         late,        // 11:  late
         stream_error,// 10:  error
         stream_done, //  9:  done
         stuff_due,   //  8:  stuff_due
         mismatch,    //  7:  mismatch
        !sample_bit,  //  6: !sample
         sample_bit,  //  5:  sample
        !carry,       //  4:  NC
         carry,       //  3:  C
        !zero,        //  2:  NZ
         zero,        //  1:  Z
         1'b1         //  0:  always
    };

    // WAIT mode checks indexed by insn[11:10]: 0=lo, 1=hi, 2=rise, 3=fall
    wire [3:0] wait_ok = {
        falling[wait_pin],
        rising[wait_pin],
        samples[wait_pin],
        !samples[wait_pin]
    };

    // =========================================================================
    // 5. Direct Output Assignments (Bus & Engine Interfaces)
    // =========================================================================

    logic       stall;
    logic       retire;
    logic [7:0] fault;
    logic [16:0] alu;

    assign ram_addr     = address_sum[7:0];
    assign bus_data     = regs[insn[10:8]];
    assign operand_bit  = dst_value[0];

    // Bit/stream engine strobes (only pulse when the instruction actually retires)
    assign cell_request = running && !pause_req && (op == OP_BIT) && (fn == 3'd1) && armed;
    assign ram_write    = retire && (op == OP_MEM)   && insn[11];
    assign csr_write    = retire && (op == OP_CSR)   && insn[11];
    assign launch       = retire && (op == OP_START);
    assign arm          = retire && (op == OP_BIT)   && (fn == 3'd0);
    assign disarm       = retire && (op == OP_BIT)   && (fn == 3'd2);
    assign crc_init     = retire && (op == OP_BIT)   && (fn == 3'd4);
    assign clear_run    = retire && (op == OP_BIT)   && (fn == 3'd5);
    assign crc_bit      = retire && (op == OP_SHIFT) && (fn == 3'd6);

    // =========================================================================
    // 6. 16-bit ALU (with 17th bit for carry/borrow)
    // =========================================================================

    always_comb begin
        case (fn)
            3'd0:    alu = {1'b0, regs[src]};                         // MOV
            3'd1:    alu = {1'b0, dst_value} + {1'b0, regs[src]};     // ADD
            3'd2,
            3'd6:    alu = {1'b0, dst_value} - {1'b0, regs[src]};     // SUB, CMP
            3'd3:    alu = {1'b0, dst_value & regs[src]};             // AND
            3'd4:    alu = {1'b0, dst_value | regs[src]};             // OR
            3'd5:    alu = {1'b0, dst_value ^ regs[src]};             // XOR
            default: alu = {1'b0, ~regs[src]};                        // NOT
        endcase

        if (op == OP_ADDI)
            alu = {1'b0, regs[fn]} + {1'b0, imm};
    end

    // =========================================================================
    // 7. Stall, Fault, Retire, Next-PC, and Edge-Clear Control
    // =========================================================================

    always_comb begin
        stall = 1'b0;
        fault = FAULT_NONE;

        case (op)
            OP_SYS: begin
                if (insn[11:8] > 4'd4) fault = FAULT_ILLEGAL;
            end

            OP_GPIO: begin
                // Fault if software tries to drive a pin currently owned by a stream
                if (pin_write && |(owned & dst_sel)) fault = FAULT_BUSY;
            end

            OP_WAIT: begin
                stall = !wait_ok[insn[11:10]];
            end

            OP_DELAY: begin
                if (insn[11:0] == 12'd0) fault = FAULT_ILLEGAL;
                stall = (delay_left == 12'd0) ? (insn[11:0] > 12'd1)
                                              : (delay_left > 12'd1);
            end

            OP_AT: begin
                stall = (age < target_age);
            end

            OP_CSR: begin
                // Profile/CSR writes are illegal while a stream or bit engine is busy
                if (insn[11] && busy) fault = FAULT_BUSY;
            end

            OP_MEM: begin
                // LD takes 2 clocks (1st cycle stalls while SRAM fetches)
                stall = !insn[11] && !load_pending;
                if (stream_busy || |address_sum[16:8]) fault = FAULT_MEM;
            end

            OP_START: begin
                if (busy || |insn[8:0]) fault = FAULT_BUSY;
            end

            OP_BIT: begin
                case (fn)
                    3'd0: if (busy) fault = FAULT_BUSY;                // ARM
                    3'd1: begin                                        // CELL
                        if (!armed) fault = FAULT_ENGINE;
                        stall = !sample_ready;
                    end
                    3'd3: stall = !stream_done;                        // JOIN
                    default: ;
                endcase
            end

            default: ;
        endcase

        // DISARM on the active boundary is the legal way to finish the last bit.
        // Missing a CELL on any other active boundary is a bit-engine underrun.
        if (engine_fault && !((op == OP_BIT) && (fn == 3'd2)))
            fault = FAULT_ENGINE;

        // Watchdog counts consecutive cycles spent stalled on one instruction.
        if (stall && (watchdog != 24'd0) && (elapsed >= watchdog - 1'b1))
            fault = FAULT_WDT;

        // Retire only when running, unstalled, fault-free, and not stopping/pausing.
        retire = running && !stall && (fault == FAULT_NONE) &&
                 !stop && !cpu_clear && !pause_req;

        // Next PC feeds IMEM directly (single-cycle branches, zero delay slots).
        next_pc = pc;
        if (go) begin
            next_pc = entry_pc;
        end else if (retire) begin
            next_pc = pc + 1'b1;
            if ((op == OP_BR)   && conditions[insn[11:8]]) next_pc = insn[7:0];
            if ((op == OP_DJNZ) && (regs[fn] != 16'd1))    next_pc = insn[7:0];
        end

        // Clear sticky edge flags on CLR or qualifying WAIT rise/fall retirement.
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

    // =========================================================================
    // 8. Synchronous State Update
    // =========================================================================

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            // ---- Async reset: clear all state and disable all pin drivers ----
            paused       <= 1'b0;
            stepping     <= 1'b0;
            running      <= 1'b0;
            pc           <= 8'd0;
            cause        <= FAULT_NONE;
            fault_pc     <= 8'd0;
            gpio_oe      <= 8'd0;
            gpio_data    <= 8'd0;
            message      <= 8'd0;
            age          <= 16'd0;
            late         <= 1'b0;
            elapsed      <= 24'd0;
            delay_left   <= 12'd0;
            load_pending <= 1'b0;
            tx           <= 16'd0;
            rx           <= 16'd0;
            parity       <= 1'b0;
            zero         <= 1'b0;
            carry        <= 1'b0;
            for (int i = 0; i < 8; i++) regs[i] <= 16'd0;

        end else if (go || cpu_clear) begin
            // ---- Start execution or clear CPU state from debug/host port ----
            running      <= go;
            paused       <= 1'b0;
            stepping     <= step_req;
            pc           <= entry_pc;
            cause        <= FAULT_NONE;
            fault_pc     <= 8'd0;
            message      <= 8'd0;
            age          <= 16'd0;
            late         <= 1'b0;
            elapsed      <= 24'd0;
            delay_left   <= 12'd0;
            load_pending <= 1'b0;
            gpio_oe      <= 8'd0;
            gpio_data    <= 8'd0;
            tx           <= 16'd0;
            rx           <= 16'd0;
            parity       <= 1'b0;
            zero         <= 1'b0;
            carry        <= 1'b0;
            for (int i = 0; i < 8; i++) regs[i] <= 16'd0;

        end else if (resume_req) begin
            // ---- Resume from pause: IMEM reloads suspended PC on this edge ----
            running  <= 1'b1;
            paused   <= 1'b0;
            stepping <= step_req;

        end else if (running && pause_req) begin
            // ---- Enter debug pause; replay any unfinished LD on resume ----
            running      <= 1'b0;
            paused       <= 1'b1;
            stepping     <= 1'b0;
            load_pending <= 1'b0;

        end else if (running) begin
            // ---- Normal active execution cycle ----
            pc <= next_pc;
            if (fault_clear) cause <= FAULT_NONE;

            // Free-running saturating age counter since last MARK
            if (age != 16'hFFFF) age <= age + 1'b1;

            // Track consecutive stall cycles and 2nd-cycle LD state
            elapsed      <= stall ? (elapsed + 1'b1) : 24'd0;
            load_pending <= stall && (op == OP_MEM);

            // Down-counter for multi-cycle DELAY instructions
            delay_left <= 12'd0;
            if ((op == OP_DELAY) && stall) begin
                delay_left <= ((delay_left == 12'd0) ? insn[11:0] : delay_left) - 1'b1;
            end

            // Never leave stale GPIO output enables behind when a stream takes ownership
            gpio_oe <= gpio_oe & ~owned;

            if (stop || halt || (fault != FAULT_NONE)) begin
                // ---- Halt, external stop, or fault: release all pins immediately ----
                pc       <= pc;
                running  <= 1'b0;
                paused   <= 1'b0;
                stepping <= 1'b0;
                gpio_oe  <= 8'd0;
                cause    <= fault;
                fault_pc <= pc;

            end else if (retire) begin
                // ---- Retire exactly one instruction ----
                if (stepping) begin
                    running  <= 1'b0;
                    paused   <= 1'b1;
                    stepping <= 1'b0;
                end

                case (op)
                    OP_SYS: begin
                        if (insn[11:8] == 4'd2) age     <= 16'd1;      // MARK
                        if (insn[11:8] == 4'd4) message <= insn[7:0];  // SIGNAL
                    end

                    OP_LDI: begin
                        regs[fn] <= {7'b0, insn[8:0]};
                    end

                    OP_ALU,
                    OP_ADDI: begin
                        if (op == OP_ADDI) regs[fn] <= alu[15:0];
                        zero <= (alu[15:0] == 16'd0);
                        if ((op == OP_ADDI) || (fn == 3'd1))
                            carry <= alu[16];                          // ADD / ADDI overflow
                        else if ((fn == 3'd2) || (fn == 3'd6))
                            carry <= ~alu[16];                         // SUB / CMP no-borrow
                    end

                    OP_GPIO: begin
                        // Update selected pin data and output enable
                        for (int i = 0; i < 8; i++) begin
                            if (dst_sel[i]) begin
                                if (pin_write) gpio_oe[i] <= (fn != 3'd2); // RELEASE clears OE
                                case (fn)
                                    3'd0: gpio_data[i] <= 1'b0;            // LOW
                                    3'd1: gpio_data[i] <= 1'b1;            // HIGH
                                    3'd3: gpio_data[i] <= !gpio_data[i];   // TOGGLE
                                    3'd4: gpio_data[i] <= regs[src][0];    // PUT
                                    3'd6: gpio_data[i] <= tx_bit;          // OUT
                                    default: ;
                                endcase
                            end
                        end

                        // Side effects for GET, OUT, IN
                        case (fn)
                            3'd5: begin                                    // GET
                                regs[src] <= {15'b0, dst_sample};
                                zero      <= !dst_sample;
                            end
                            3'd6: begin                                    // OUT
                                tx     <= msb_first ? (tx << 1) : (tx >> 1);
                                parity <= parity ^ tx_bit;
                            end
                            3'd7: begin                                    // IN
                                rx     <= msb_first ? {rx[14:0], samples[dst]}
                                                    : {samples[dst], rx[15:1]};
                                parity <= parity ^ samples[dst];
                            end
                            default: ;
                        endcase
                    end

                    OP_AT: begin
                        if (age > target_age) late <= 1'b1;
                    end

                    OP_DJNZ: begin
                        regs[fn] <= regs[fn] - 1'b1;
                    end

                    OP_SHIFT: begin
                        case (fn)
                            3'd0: tx     <= dst_value;                     // TXLOAD
                            3'd2: rx     <= 16'd0;                         // RXCLR
                            3'd3: parity <= 1'b0;                          // PARCLR
                            3'd4: begin                                    // SHL flags
                                carry <= dst_value[15];
                                zero  <= (dst_value[14:0] == 15'd0);
                            end
                            3'd5: begin                                    // SHR flags
                                carry <= dst_value[0];
                                zero  <= (dst_value[15:1] == 15'd0);
                            end
                            default: ; // RXREAD/PARRD written via dst_sel below; CRCBIT in bit engine
                        endcase
                    end

                    OP_CSR: begin
                        if (!insn[11]) regs[insn[10:8]] <= csr_data;       // CSRR
                    end

                    OP_MEM: begin
                        if (!insn[11]) regs[insn[10:8]] <= ram_data;       // LD
                    end

                    OP_LHI: begin
                        regs[fn][15:7] <= insn[8:0];                       // Preserve bits [6:0]
                    end

                    default: ;
                endcase

                // Register writeback using the shared one-hot destination decode
                for (int i = 0; i < 8; i++) begin
                    if (dst_sel[i]) begin
                        case (op)
                            OP_ALU: begin
                                if (fn != 3'd6) regs[i] <= alu[15:0];      // All except CMP
                            end
                            OP_SHIFT: begin
                                case (fn)
                                    3'd1: regs[i] <= rx;                   // RXREAD
                                    3'd4: regs[i] <= dst_value << 1;       // SHL
                                    3'd5: regs[i] <= dst_value >> 1;       // SHR
                                    3'd7: regs[i] <= {15'b0, parity};      // PARRD
                                    default: ;
                                endcase
                            end
                            OP_BIT: begin
                                if (fn == 3'd6) regs[i] <= {15'b0, sample_bit}; // SAMPLE
                                if (fn == 3'd7) regs[i] <= {8'b0,  run_length}; // TAG
                            end
                            default: ;
                        endcase
                    end
                end
            end

            // Allow debug port to force-clear pins while running
            if (pin_clear) begin
                gpio_data <= 8'd0;
                gpio_oe   <= 8'd0;
            end

        end else begin
            // ---- Halted / idle: handle debug pin and fault clears ----
            if (pin_clear) begin
                gpio_data <= 8'd0;
                gpio_oe   <= 8'd0;
            end
            if (fault_clear) begin
                cause    <= FAULT_NONE;
                fault_pc <= 8'd0;
            end
        end
    end

endmodule

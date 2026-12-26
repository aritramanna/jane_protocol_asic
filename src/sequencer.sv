// =============================================================================
// File        : sequencer.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Module      : sequencer
// Description : Single-issue, non-pipelined 16-bit protocol sequencer:
//               1. Executes 16-bit instructions with a parameterized register
//                  file (default 16 x 16-bit) and deterministic 1-cycle GPIO,
//                  ALU, shift, branch, and CSR operations.
//               2. Includes a parameterized hardware return stack (default 16
//                  entries of {code_page, return_pc}) for 1-cycle cross-page
//                  CALL/RET with overflow/underflow fault capture (FAULT_STACK).
//               3. Supports 4 x 256-word IMEM paging via code_page/next_page,
//                  1024-word DMEM addressing, hardware breakpoint (brk_en/page/pc
//                  with brk_skip on resume/step), and programmable trig_mask.
//               4. Provides cycle-accurate blocking primitives (WAIT, DELAY,
//                  AT, JOIN, CELL) guarded by a programmable stall watchdog.
//                  Captures first fault cause and fault_pc; stalled opcodes
//                  re-fetch cleanly and can never retire twice.
// Clock/Reset : clk, active-low async reset_n; next_imem_addr drives IMEM directly.
// Notes       : A stalled instruction re-fetches and cannot retire twice.
// =============================================================================
module sequencer #(
    parameter int DATA_W      = 16,
    parameter int BYTE_W      = 8,
    parameter int INSN_W      = 16,
    parameter int ADDR_W      = 8,
    parameter int PAGE_W      = 2,
    parameter int DMEM_ADDR_W = 10,
    parameter int NUM_REGS    = 16,
    parameter int NUM_PINS    = 8,
    parameter int STACK_DEPTH = 16,
    parameter int OP_W        = 4,
    parameter int FN_W        = 3,
    parameter int IMM_W       = 8,
    parameter int MEM_OFF_W   = 3,
    parameter int DELAY_W     = 12,
    parameter int WDOG_W      = 24,
    parameter int CAUSE_W     = 8,
    parameter int MSG_W       = 8,
    parameter int AGE_W       = 16
) (
    input  logic                        clk,
    input  logic                        reset_n,
    input  logic                        go,
    input  logic                        stop,
    input  logic                        resume_req,
    input  logic                        pause_req,
    input  logic                        step_req,
    input  logic                        cpu_clear,
    input  logic                        pin_clear,
    input  logic                        fault_clear,
    input  logic [$clog2(NUM_REGS)-1:0] debug_index,
    output logic [DATA_W-1:0]           debug_data,
    output logic [ADDR_W-1:0]           pc,
    output logic                        paused,
    output logic                        stepping,
    input  logic [ADDR_W-1:0]           entry_pc,
    input  logic [PAGE_W-1:0]           cfg_code_page,
    input  logic                        set_code_page,
    input  logic [PAGE_W-1:0]           cfg_next_page,
    input  logic                        set_next_page,
    input  logic                        brk_en,
    input  logic [PAGE_W-1:0]           brk_page,
    input  logic [ADDR_W-1:0]           brk_pc,
    input  logic [NUM_PINS-1:0]         trig_mask,
    input  logic [NUM_PINS-1:0]         event_mask,
    input  logic [$clog2(NUM_PINS)-1:0] side_pin,
    input  logic [WDOG_W-1:0]           watchdog,
    input  logic                        msb_first,
    input  logic [INSN_W-1:0]           insn,
    input  logic [DATA_W-1:0]           ram_data,
    input  logic [DATA_W-1:0]           csr_data,
    input  logic [NUM_PINS-1:0]         samples,
    input  logic [NUM_PINS-1:0]         rising,
    input  logic [NUM_PINS-1:0]         falling,
    input  logic [NUM_PINS-1:0]         owned,
    input  logic                        stream_busy,
    input  logic                        stream_done,
    input  logic                        stream_error,
    input  logic                        armed,
    input  logic                        sample_ready,
    input  logic                        sample_bit,
    input  logic                        mismatch,
    input  logic                        stuff_due,
    input  logic                        engine_fault,
    input  logic [BYTE_W-1:0]           run_length,
    output logic                        running,
    output logic                        late,
    output logic [PAGE_W-1:0]           code_page,
    output logic [PAGE_W-1:0]           next_page,
    output logic [PAGE_W+ADDR_W-1:0]    next_imem_addr,
    output logic                        stall_out,
    output logic                        brk_hit_out,
    output logic [ADDR_W-1:0]           fault_pc,
    output logic [CAUSE_W-1:0]          cause,
    output logic [MSG_W-1:0]            message,
    output logic [AGE_W-1:0]            age,
    output logic [NUM_PINS-1:0]         gpio_data,
    output logic [NUM_PINS-1:0]         gpio_oe,
    output logic [NUM_PINS-1:0]         clear_rise,
    output logic [NUM_PINS-1:0]         clear_fall,
    output logic                        ram_write,
    output logic                        csr_write,
    output logic [DMEM_ADDR_W-1:0]      ram_addr,
    output logic [DATA_W-1:0]           bus_data,
    output logic                        launch,
    output logic                        arm,
    output logic                        disarm,
    output logic                        cell_request,
    output logic                        crc_init,
    output logic                        crc_bit,
    output logic                        clear_run,
    output logic                        operand_bit
);
    localparam int REG_IDX_W   = $clog2(NUM_REGS);
    localparam int PIN_IDX_W   = $clog2(NUM_PINS);
    localparam int STACK_IDX_W = $clog2(STACK_DEPTH);
    localparam int STACK_PTR_W = $clog2(STACK_DEPTH) + 1;

    // -------------------------------------------------------------------------
    // Local signal declarations
    // -------------------------------------------------------------------------
    logic [DATA_W-1:0]      regs [0:NUM_REGS-1];
    logic [DATA_W-1:0]      tx, rx;
    logic                   zero, carry, parity;
    logic [WDOG_W-1:0]      elapsed;
    logic [DELAY_W-1:0]     delay_left;
    logic                   load_pending;
    // Hardware return stack holds {code_page, return_pc} for 1-cycle CALL/RET.
    logic [PAGE_W+ADDR_W-1:0] ret_stack [0:STACK_DEPTH-1];
    logic [STACK_PTR_W-1:0]   sp;
    logic [PAGE_W+ADDR_W-1:0] pop_entry;
    logic                     brk_hit;
    logic                     brk_skip;
    logic [OP_W-1:0]        op;
    logic [FN_W-1:0]        fn;
    logic [REG_IDX_W-1:0]   imm_reg;
    logic [REG_IDX_W-1:0]   dst;
    logic [PIN_IDX_W-1:0]   pin;
    logic [REG_IDX_W-1:0]   src;
    logic [REG_IDX_W-1:0]   mem_reg;
    logic [REG_IDX_W-1:0]   mem_base;
    logic [MEM_OFF_W-1:0]   mem_off;
    logic [PIN_IDX_W-1:0]   wait_pin;
    logic [NUM_PINS-1:0]    pin_sel;
    logic [NUM_PINS-1:0]    side_sel;
    logic                   side_en;
    logic                   side_val;
    logic [REG_IDX_W-1:0]   rd_idx_a;
    logic [REG_IDX_W-1:0]   rd_idx_b;
    logic [DATA_W-1:0]      rd_val_a;
    logic [DATA_W-1:0]      rd_val_b;
    logic                   wr_en;
    logic [REG_IDX_W-1:0]   wr_idx;
    logic [DATA_W-1:0]      wr_data;
    logic                   pin_sample;
    logic [DATA_W-1:0]      imm;
    logic [AGE_W-1:0]       target_age;
    logic [DATA_W:0]        address_sum;
    logic                   tx_bit;
    logic                   pending;
    logic [15:0]            conditions;
    logic [3:0]             wait_ok;
    logic                   busy;
    logic                   pin_write;
    logic                   halt;
    logic                   stall, retire;
    logic [ADDR_W-1:0]      next_pc;
    logic [CAUSE_W-1:0]     fault;
    logic [DATA_W:0]        alu;

    // -------------------------------------------------------------------------
    // Continuous assignments
    // -------------------------------------------------------------------------
    assign debug_data  = regs[debug_index];
    assign op          = insn[INSN_W-1 -: OP_W];
    assign fn          = insn[INSN_W-OP_W-1 -: FN_W];
    assign imm_reg     = insn[INSN_W-OP_W-1 -: REG_IDX_W];
    assign dst         = insn[INSN_W-OP_W-FN_W-1 -: REG_IDX_W];
    assign pin         = insn[INSN_W-OP_W-FN_W-1 -: PIN_IDX_W];
    assign src         = (op == asic_pkg::OP_GPIO) ? insn[2 +: REG_IDX_W]
                                         : insn[1 +: REG_IDX_W];
    assign mem_reg     = insn[INSN_W-OP_W-2 -: REG_IDX_W];
    assign mem_base    = insn[MEM_OFF_W +: REG_IDX_W];
    assign mem_off     = insn[MEM_OFF_W-1:0];
    assign wait_pin    = insn[7 +: PIN_IDX_W];
    assign imm         = {{(DATA_W-IMM_W){insn[IMM_W-1]}}, insn[IMM_W-1:0]};
    assign target_age  = {{(AGE_W-DELAY_W){1'b0}}, insn[DELAY_W-1:0]};
    assign address_sum = {1'b0, rd_val_b} +
                         {{(DATA_W+1-MEM_OFF_W){1'b0}}, mem_off};
    assign tx_bit      = msb_first ? tx[15] : tx[0];
    assign pending     = |((rising | falling) & (event_mask | trig_mask));
    assign pop_entry   = ret_stack[sp[STACK_IDX_W-1:0] - STACK_IDX_W'(1)];
    assign brk_hit     = brk_en && ({code_page, pc} == {brk_page, brk_pc}) && !brk_skip;
    assign brk_hit_out = brk_hit;
    assign stall_out   = stall;
    assign conditions  = {
        !pending, pending, !parity, parity, late, stream_error, stream_done,
        stuff_due, mismatch, !sample_bit, sample_bit, !carry, carry, !zero, zero, 1'b1
    };
    assign wait_ok     = {falling[wait_pin], rising[wait_pin],
                          samples[wait_pin], !samples[wait_pin]};
    assign busy        = stream_busy || armed;
    assign pin_write   = op == asic_pkg::OP_GPIO && fn != 5 && fn != 7;
    assign side_en     = op == asic_pkg::OP_GPIO && insn[1];
    assign side_val    = insn[0];
    assign halt        = op == asic_pkg::OP_SYS && insn[11:8] == 0;

    // -------------------------------------------------------------------------
    // Shared 2-read-port register file and one-hot GPIO pin decode.
    // Collapsing 6 parallel 16:1 read muxes into 2 shared ports cuts mux area
    // and horizontal Metal3 routing congestion substantially.
    // -------------------------------------------------------------------------
    always_comb begin
        case (op)
            asic_pkg::OP_MEM, asic_pkg::OP_CSR: rd_idx_a = mem_reg;
            asic_pkg::OP_ADDI, asic_pkg::OP_DJNZ, asic_pkg::OP_LHI: rd_idx_a = imm_reg;
            default: rd_idx_a = dst;
        endcase
        rd_idx_b = (op == asic_pkg::OP_MEM) ? mem_base : src;
        rd_val_a = regs[rd_idx_a];
        rd_val_b = regs[rd_idx_b];
        pin_sel = '0;
        pin_sel[pin] = 1'b1;
        side_sel = '0;
        side_sel[side_pin] = 1'b1;
        pin_sample = 1'b0;
        for (int i = 0; i < NUM_PINS; i++)
            pin_sample |= samples[i] & pin_sel[i];
    end

    assign ram_addr = address_sum[DMEM_ADDR_W-1:0];
    assign bus_data = rd_val_a;
    assign operand_bit = rd_val_a[0];
    assign cell_request = running && !pause_req && op == asic_pkg::OP_BIT && fn == 1 && armed;
    assign ram_write = retire && op == asic_pkg::OP_MEM && insn[11];
    assign csr_write = retire && op == asic_pkg::OP_CSR && insn[11];
    assign launch = retire && op == asic_pkg::OP_START;
    assign arm = retire && op == asic_pkg::OP_BIT && fn == 0;
    assign disarm = retire && op == asic_pkg::OP_BIT && fn == 2;
    assign crc_init = retire && op == asic_pkg::OP_BIT && fn == 4;
    assign clear_run = retire && op == asic_pkg::OP_BIT && fn == 5;
    assign crc_bit = retire && op == asic_pkg::OP_SHIFT && fn == 6;

    // -------------------------------------------------------------------------
    // ALU datapath (shared by OP_ALU and OP_ADDI)
    // -------------------------------------------------------------------------
    always_comb begin
        case (fn)
            0: alu = {1'b0, rd_val_b};
            1: alu = {1'b0, rd_val_a} + {1'b0, rd_val_b};
            2, 6: alu = {1'b0, rd_val_a} - {1'b0, rd_val_b};
            3: alu = {1'b0, rd_val_a & rd_val_b};
            4: alu = {1'b0, rd_val_a | rd_val_b};
            5: alu = {1'b0, rd_val_a ^ rd_val_b};
            default: alu = {1'b0, ~rd_val_b};
        endcase
        if (op == asic_pkg::OP_ADDI) alu = {1'b0, rd_val_a} + {1'b0, imm};
    end

    // Single shared register-file writeback port (at most one GPR writes/cycle).
    always_comb begin
        wr_en   = 1'b0;
        wr_idx  = dst;
        wr_data = alu[DATA_W-1:0];
        if (retire) begin
            case (op)
                asic_pkg::OP_LDI: begin
                    wr_en   = 1'b1;
                    wr_idx  = imm_reg;
                    wr_data = {{(DATA_W-IMM_W){1'b0}}, insn[IMM_W-1:0]};
                end
                asic_pkg::OP_LHI: begin
                    wr_en   = 1'b1;
                    wr_idx  = imm_reg;
                    wr_data = {insn[IMM_W-1:0], rd_val_a[IMM_W-1:0]};
                end
                asic_pkg::OP_ADDI: begin
                    wr_en   = 1'b1;
                    wr_idx  = imm_reg;
                    wr_data = alu[DATA_W-1:0];
                end
                asic_pkg::OP_DJNZ: begin
                    wr_en   = 1'b1;
                    wr_idx  = imm_reg;
                    wr_data = rd_val_a - 1'b1;
                end
                asic_pkg::OP_ALU: if (fn != 6) begin
                    wr_en   = 1'b1;
                    wr_idx  = dst;
                    wr_data = alu[DATA_W-1:0];
                end
                asic_pkg::OP_GPIO: if (fn == 5) begin
                    wr_en   = 1'b1;
                    wr_idx  = src;
                    wr_data = {15'b0, pin_sample};
                end
                asic_pkg::OP_SHIFT: case (fn)
                    1: begin wr_en = 1'b1; wr_data = rx; end
                    4: begin wr_en = 1'b1; wr_data = rd_val_a << 1; end
                    5: begin wr_en = 1'b1; wr_data = rd_val_a >> 1; end
                    7: begin wr_en = 1'b1; wr_data = {15'b0, parity}; end
                    default: ;
                endcase
                asic_pkg::OP_CSR: if (!insn[11]) begin
                    wr_en   = 1'b1;
                    wr_idx  = mem_reg;
                    wr_data = csr_data;
                end
                asic_pkg::OP_MEM: if (!insn[11]) begin
                    wr_en   = 1'b1;
                    wr_idx  = mem_reg;
                    wr_data = ram_data;
                end
                asic_pkg::OP_BIT: begin
                    if (fn == 6) begin wr_en = 1'b1; wr_data = {15'b0, sample_bit}; end
                    if (fn == 7) begin wr_en = 1'b1; wr_data = {8'b0, run_length}; end
                end
                default: ;
            endcase
        end
    end

    // -------------------------------------------------------------------------
    // Stall, fault detection, next-PC, and edge-clear control
    // Watchdog counts consecutive clocks spent on a blocking instruction.
    // -------------------------------------------------------------------------
    always_comb begin
        stall = 0;
        fault = asic_pkg::FAULT_NONE;
        case (op)
            asic_pkg::OP_SYS: begin
                if (insn[11:8] == 5) begin
                    if (sp == STACK_PTR_W'(STACK_DEPTH)) fault = asic_pkg::FAULT_STACK; // CALL stack overflow
                end else if (insn[11:8] == 6) begin
                    if (|insn[ADDR_W-1:0]) fault = asic_pkg::FAULT_ILLEGAL; // RET takes no operand
                    else if (sp == '0) fault = asic_pkg::FAULT_STACK; // RET stack underflow
                end else if (insn[11:8] > 4) fault = asic_pkg::FAULT_ILLEGAL;
            end
            asic_pkg::OP_GPIO: if ((pin_write && |(owned & pin_sel)) ||
                         (side_en && |(owned & side_sel))) fault = asic_pkg::FAULT_CONFLICT;
            asic_pkg::OP_WAIT: stall = !wait_ok[insn[11:10]];
            asic_pkg::OP_DELAY: begin
                if (insn[11:0] == 0) fault = asic_pkg::FAULT_ILLEGAL;
                stall = (delay_left == 0) ? insn[11:0] > 1 : delay_left > 1;
            end
            asic_pkg::OP_AT: stall = age < target_age;
            asic_pkg::OP_CSR: if (insn[11] && busy) fault = asic_pkg::FAULT_CONFLICT;
            asic_pkg::OP_MEM: begin
                stall = !insn[11] && !load_pending;
                if (stream_busy || |address_sum[DATA_W:DMEM_ADDR_W]) fault = asic_pkg::FAULT_MEM;
            end
            asic_pkg::OP_START: if (busy || |insn[8:0]) fault = asic_pkg::FAULT_CONFLICT;
            asic_pkg::OP_BIT: case (fn)
                0: if (busy) fault = asic_pkg::FAULT_CONFLICT;
                1: begin
                    if (!armed) fault = asic_pkg::FAULT_CELL;
                    stall = !sample_ready;
                end
                3: stall = !stream_done;
                default: ;
            endcase
            default: ;
        endcase
        // DISARM on the boundary is the legal way to finish a full last
        // bit. Missing a CELL on any other active boundary is an underrun.
        if (engine_fault && !(op == asic_pkg::OP_BIT && fn == 2)) fault = asic_pkg::FAULT_CELL;
        if (stall && watchdog != 0 && elapsed >= watchdog - 1'b1) fault = asic_pkg::FAULT_WATCHDOG;
        retire = running && !stall && fault == asic_pkg::FAULT_NONE && !stop && !cpu_clear && !pause_req && !brk_hit;
        next_pc = pc;
        next_imem_addr = {code_page, pc};
        if (go) begin
            next_pc = entry_pc;
            next_imem_addr = {set_code_page ? cfg_code_page : code_page, entry_pc};
        end else if (resume_req) begin
            next_imem_addr = {code_page, pc};
        end else if (retire) begin
            next_pc = pc + 1'b1;
            next_imem_addr = {code_page, pc + 1'b1};
            if (op == asic_pkg::OP_SYS && insn[11:8] == 5) begin // CALL (cross-page via next_page)
                next_pc = insn[7:0];
                next_imem_addr = {next_page, insn[7:0]};
            end
            if (op == asic_pkg::OP_SYS && insn[11:8] == 6) begin // RET (restores page + pc)
                next_pc = pop_entry[ADDR_W-1:0];
                next_imem_addr = pop_entry;
            end
            if (op == asic_pkg::OP_BR && conditions[insn[11:8]]) begin // BR (cross-page via next_page)
                next_pc = insn[7:0];
                next_imem_addr = {next_page, insn[7:0]};
            end
            if (op == asic_pkg::OP_DJNZ && rd_val_a != 1) begin // DJNZ (same page)
                next_pc = insn[7:0];
                next_imem_addr = {code_page, insn[7:0]};
            end
        end
        clear_rise = 0;
        clear_fall = 0;
        if (retire && op == asic_pkg::OP_SYS && insn[11:8] == 3) begin
            clear_rise = insn[7:0];
            clear_fall = insn[7:0];
        end
        if (retire && op == asic_pkg::OP_WAIT) begin
            if (insn[11:10] == 2) clear_rise[wait_pin] = 1;
            if (insn[11:10] == 3) clear_fall[wait_pin] = 1;
        end
    end

    // -------------------------------------------------------------------------
    // Sequential state update and register/stack writeback
    // Priority: async reset > go/cpu_clear > resume > pause > running > idle
    // -------------------------------------------------------------------------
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
            sp <= '0;
            code_page <= '0;
            next_page <= '0;
            brk_skip <= 1'b0;
            for (int i = 0; i < STACK_DEPTH; i++) ret_stack[i] <= '0;
            for (int i = 0; i < NUM_REGS; i++) regs[i] <= '0;
        end else if (go || cpu_clear) begin
            running <= go;
            paused <= 0;
            stepping <= step_req;
            pc <= entry_pc;
            code_page <= set_code_page ? cfg_code_page : code_page;
            next_page <= set_code_page ? cfg_code_page : code_page;
            brk_skip <= 1'b0;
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
            sp <= '0;
            for (int i = 0; i < STACK_DEPTH; i++) ret_stack[i] <= '0;
            for (int i = 0; i < NUM_REGS; i++) regs[i] <= '0;
        end else if (resume_req) begin
            // The instruction RAM reloads the suspended {code_page, pc} on this edge.
            // brk_skip lets RUN/STEP advance off a breakpoint without re-pausing.
            running <= 1;
            paused <= 0;
            stepping <= step_req;
            brk_skip <= 1'b1;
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
            load_pending <= stall && op == asic_pkg::OP_MEM;
            delay_left <= 0;
            if (op == asic_pkg::OP_DELAY && stall)
                delay_left <= (delay_left == 0 ? insn[11:0] : delay_left) - 1'b1;
            // Do not restore stale GPIO enables when a stream finishes.
            gpio_oe <= gpio_oe & ~owned;
            if (stop || fault != asic_pkg::FAULT_NONE) begin
                pc <= pc;
                running <= 0;
                paused <= 0;
                stepping <= 0;
                gpio_oe <= 0;
                cause <= fault;
                fault_pc <= pc;
            end else if (brk_hit) begin
                // Pause before executing the breakpointed instruction.
                pc <= pc;
                running <= 0;
                paused <= 1;
                stepping <= 0;
                load_pending <= 0;
            end else if (halt) begin
                pc <= pc;
                running <= 0;
                paused <= 0;
                stepping <= 0;
                gpio_oe <= 0;
                cause <= asic_pkg::FAULT_NONE;
                fault_pc <= pc;
            end else if (retire) begin
                // Count completed instructions, never fetches or stall cycles.
                brk_skip <= 1'b0;
                if (stepping) begin
                    running <= 0;
                    paused <= 1;
                    stepping <= 0;
                end
                case (op)
                    asic_pkg::OP_SYS: begin
                        if (insn[11:8] == 2) age <= 1;
                        if (insn[11:8] == 4) message <= insn[7:0];
                        if (insn[11:8] == 5) begin
                            ret_stack[sp[STACK_IDX_W-1:0]] <= {code_page, pc + 1'b1};
                            sp <= sp + 1'b1;
                            code_page <= next_page;
                        end
                        if (insn[11:8] == 6) begin
                            sp <= sp - 1'b1;
                            code_page <= pop_entry[ADDR_W +: PAGE_W];
                            next_page <= pop_entry[ADDR_W +: PAGE_W];
                        end
                    end
                    asic_pkg::OP_BR: if (conditions[insn[11:8]]) code_page <= next_page;
                    asic_pkg::OP_ALU, asic_pkg::OP_ADDI: begin
                        zero <= alu[DATA_W-1:0] == '0;
                        if (op == asic_pkg::OP_ADDI || fn == 1) carry <= alu[DATA_W];
                        else if (fn == 2 || fn == 6) carry <= ~alu[DATA_W];
                    end
                    asic_pkg::OP_GPIO: begin
                        // Side-set applies first so primary pin wins on aliasing.
                        if (side_en) begin
                            for (int i = 0; i < NUM_PINS; i++) begin
                                if (side_sel[i]) begin
                                    gpio_oe[i]   <= 1'b1;
                                    gpio_data[i] <= side_val;
                                end
                            end
                        end
                        for (int i = 0; i < NUM_PINS; i++) begin
                            if (pin_sel[i]) begin
                                if (pin_write) gpio_oe[i] <= fn != 2;
                                case (fn)
                                    0: gpio_data[i] <= 0;
                                    1: gpio_data[i] <= 1;
                                    3: gpio_data[i] <= !gpio_data[i];
                                    4: gpio_data[i] <= rd_val_b[0];
                                    6: gpio_data[i] <= tx_bit;
                                    default: ;
                                endcase
                            end
                        end
                        case (fn)
                            5: zero <= !pin_sample;
                            6: begin
                                tx <= msb_first ? tx << 1 : tx >> 1;
                                parity <= parity ^ tx_bit;
                            end
                            7: begin
                                rx <= msb_first ? {rx[14:0], samples[pin]} :
                                                  {samples[pin], rx[15:1]};
                                parity <= parity ^ samples[pin];
                            end
                            default: ; // RELEASE only changes the output enable.
                        endcase
                    end
                    asic_pkg::OP_AT: if (age > target_age) late <= 1;
                    asic_pkg::OP_SHIFT: case (fn)
                        0: tx <= rd_val_a;
                        2: rx <= 0;
                        3: parity <= 0;
                        4, 5: begin
                            carry <= fn == 4 ? rd_val_a[15] : rd_val_a[0];
                            zero <= fn == 4 ? rd_val_a[14:0] == 0 : rd_val_a[15:1] == 0;
                        end
                        default: ; // CRCBIT handled by bit engine; GPR writes below.
                    endcase
                    asic_pkg::OP_CSR: if (insn[11] && set_next_page) next_page <= cfg_next_page;
                    default: ;
                endcase
                if (wr_en) regs[wr_idx] <= wr_data;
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
            if (set_code_page) begin
                code_page <= cfg_code_page;
                next_page <= cfg_code_page;
            end else if (set_next_page) begin
                next_page <= cfg_next_page;
            end
        end
    end
endmodule

// =============================================================================
// File        : sequencer.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Module      : sequencer
// Description : Single-issue, 2-stage pipelined (IF | EX) 16-bit protocol sequencer:
//               1. Stage 1 (IF) drives next_imem_addr into synchronous IMEM and
//                  registers {ex_insn, ex_pc, ex_page, ex_valid} so SRAM clk-to-Q
//                  is isolated from decode, ALU, branch, and CSR paths.
//               2. Stage 2 (EX) executes 16-bit instructions in 1 cycle with a
//                  shared 2R/1W register file (16 x 16-bit) and zero data hazards;
//                  taken BR/DJNZ/CALL/RET flush IF (2 cycles total), while
//                  not-taken branches and stalled instructions have zero bubbles.
//               3. Includes a parameterized hardware return stack (default 16
//                  entries of {code_page, return_pc}) for cross-page CALL/RET
//                  with overflow/underflow fault capture (FAULT_STACK).
//               4. Provides cycle-accurate blocking primitives (WAIT, DELAY,
//                  AT, JOIN, CELL) guarded by a programmable stall watchdog.
//                  Captures first fault cause and fault_pc; stalled opcodes
//                  hold cleanly in EX and can never retire twice.
// Clock/Reset : clk, active-low async reset_n; next_imem_addr drives IMEM directly.
// Notes       : Exports ex_insn-derived exec_* sidebands so raw SRAM insn never
//               fans out into CSRs, stream engines, or host MISO.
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
    parameter int AGE_W       = 16,
    parameter int CSR_ADDR_W  = 7,
    parameter int PROF_IDX_W  = 1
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
    output logic                        running_tx,
    output logic                        running_rx,
    output logic                        running_bit,
    output logic                        running_host,
    output logic                        running_trace,
    output logic                        running_pin,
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
    output logic                        operand_bit,
    output logic [CSR_ADDR_W-1:0]       exec_csr_addr,
    output logic                        exec_is_rx,
    output logic [PROF_IDX_W-1:0]       exec_tx_slot,
    output logic [PROF_IDX_W-1:0]       exec_bit_slot
);
    localparam int REG_IDX_W   = $clog2(NUM_REGS);
    localparam int PIN_IDX_W   = $clog2(NUM_PINS);
    localparam int STACK_IDX_W = $clog2(STACK_DEPTH);
    localparam int STACK_PTR_W = $clog2(STACK_DEPTH) + 1;

    // -------------------------------------------------------------------------
    // Local signal declarations (2-stage IF | EX pipeline)
    // -------------------------------------------------------------------------
    localparam logic [INSN_W-1:0] NOP_INSN = 16'h0100;

    logic [INSN_W-1:0]      ex_insn;
    logic [ADDR_W-1:0]      fetch_pc, ex_pc;
    logic [PAGE_W-1:0]      ex_page;
    logic                   ex_valid;
    logic [DATA_W-1:0]      regs [0:NUM_REGS-1];
    logic [DATA_W-1:0]      tx, rx;
    logic                   zero, carry, parity;
    logic [WDOG_W-1:0]      elapsed;
    logic [DELAY_W-1:0]     delay_left;
    logic                   load_pending;
    // Hardware return stack holds {code_page, return_pc} for cross-page CALL/RET.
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
    logic                   branch_taken;
    logic [PAGE_W+ADDR_W-1:0] branch_target;
    logic [CAUSE_W-1:0]     fault;
    logic [DATA_W:0]        alu;

    // -------------------------------------------------------------------------
    // Continuous assignments (all decode strictly from registered ex_insn)
    // -------------------------------------------------------------------------
    assign pc            = ex_valid ? ex_pc : fetch_pc;
    assign debug_data    = regs[debug_index];
    assign exec_csr_addr = ex_insn[CSR_ADDR_W-1:0];
    assign exec_is_rx    = ex_insn[11];
    assign exec_tx_slot  = ex_insn[9 +: PROF_IDX_W];
    assign exec_bit_slot = ex_insn[PROF_IDX_W-1:0];
    assign op            = ex_insn[INSN_W-1 -: OP_W];
    assign fn            = ex_insn[INSN_W-OP_W-1 -: FN_W];
    assign imm_reg       = ex_insn[INSN_W-OP_W-1 -: REG_IDX_W];
    assign dst           = ex_insn[INSN_W-OP_W-FN_W-1 -: REG_IDX_W];
    assign pin           = ex_insn[INSN_W-OP_W-FN_W-1 -: PIN_IDX_W];
    assign src           = (op == asic_pkg::OP_GPIO) ? ex_insn[2 +: REG_IDX_W]
                                           : ex_insn[1 +: REG_IDX_W];
    assign mem_reg       = ex_insn[INSN_W-OP_W-2 -: REG_IDX_W];
    assign mem_base      = ex_insn[MEM_OFF_W +: REG_IDX_W];
    assign mem_off       = ex_insn[MEM_OFF_W-1:0];
    assign wait_pin      = ex_insn[7 +: PIN_IDX_W];
    assign imm           = {{(DATA_W-IMM_W){ex_insn[IMM_W-1]}}, ex_insn[IMM_W-1:0]};
    assign target_age    = {{(AGE_W-DELAY_W){1'b0}}, ex_insn[DELAY_W-1:0]};
    assign address_sum   = {1'b0, rd_val_b} +
                           {{(DATA_W+1-MEM_OFF_W){1'b0}}, mem_off};
    assign tx_bit        = msb_first ? tx[15] : tx[0];
    assign pending       = |((rising | falling) & (event_mask | trig_mask));
    assign pop_entry     = ret_stack[sp[STACK_IDX_W-1:0] - STACK_IDX_W'(1)];
    assign brk_hit       = ex_valid && brk_en && ({ex_page, ex_pc} == {brk_page, brk_pc}) && !brk_skip;
    assign brk_hit_out   = brk_hit;
    assign stall_out     = ex_valid && stall;
    assign conditions    = {
        !pending, pending, !parity, parity, late, stream_error, stream_done,
        stuff_due, mismatch, !sample_bit, sample_bit, !carry, carry, !zero, zero, 1'b1
    };
    assign wait_ok       = {falling[wait_pin], rising[wait_pin],
                            samples[wait_pin], !samples[wait_pin]};
    assign busy          = stream_busy || armed;
    assign pin_write     = op == asic_pkg::OP_GPIO && fn != 5 && fn != 7;
    assign side_en       = op == asic_pkg::OP_GPIO && ex_insn[1];
    assign side_val      = ex_insn[0];
    assign halt          = ex_valid && op == asic_pkg::OP_SYS && ex_insn[11:8] == 0;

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
    assign cell_request = running && ex_valid && !pause_req && op == asic_pkg::OP_BIT && fn == 1 && armed;
    assign ram_write = retire && op == asic_pkg::OP_MEM && ex_insn[11];
    assign csr_write = retire && op == asic_pkg::OP_CSR && ex_insn[11];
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
                    wr_data = {{(DATA_W-IMM_W){1'b0}}, ex_insn[IMM_W-1:0]};
                end
                asic_pkg::OP_LHI: begin
                    wr_en   = 1'b1;
                    wr_idx  = imm_reg;
                    wr_data = {ex_insn[IMM_W-1:0], rd_val_a[IMM_W-1:0]};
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
                asic_pkg::OP_CSR: if (!ex_insn[11]) begin
                    wr_en   = 1'b1;
                    wr_idx  = mem_reg;
                    wr_data = csr_data;
                end
                asic_pkg::OP_MEM: if (!ex_insn[11]) begin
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
    // Stall, fault detection, branch target, next_imem_addr, and edge clears.
    // All EX decode runs from registered ex_insn; flush bubbles (ex_valid=0)
    // emit no side effects while still catching bit_engine underruns.
    // -------------------------------------------------------------------------
    always_comb begin
        stall = 0;
        fault = asic_pkg::FAULT_NONE;
        if (ex_valid) begin
            case (op)
                asic_pkg::OP_SYS: begin
                    if (ex_insn[11:8] == 5) begin
                        if (sp == STACK_PTR_W'(STACK_DEPTH)) fault = asic_pkg::FAULT_STACK; // CALL stack overflow
                    end else if (ex_insn[11:8] == 6) begin
                        if (|ex_insn[ADDR_W-1:0]) fault = asic_pkg::FAULT_ILLEGAL; // RET takes no operand
                        else if (sp == '0) fault = asic_pkg::FAULT_STACK; // RET stack underflow
                    end else if (ex_insn[11:8] > 4) fault = asic_pkg::FAULT_ILLEGAL;
                end
                asic_pkg::OP_GPIO: if ((pin_write && |(owned & pin_sel)) ||
                             (side_en && |(owned & side_sel))) fault = asic_pkg::FAULT_CONFLICT;
                asic_pkg::OP_WAIT: stall = !wait_ok[ex_insn[11:10]];
                asic_pkg::OP_DELAY: begin
                    if (ex_insn[11:0] == 0) fault = asic_pkg::FAULT_ILLEGAL;
                    stall = (delay_left == 0) ? ex_insn[11:0] > 1 : delay_left > 1;
                end
                asic_pkg::OP_AT: stall = age < target_age;
                asic_pkg::OP_CSR: if (ex_insn[11] && busy) fault = asic_pkg::FAULT_CONFLICT;
                asic_pkg::OP_MEM: begin
                    stall = !ex_insn[11] && !load_pending;
                    if (stream_busy || |address_sum[DATA_W:DMEM_ADDR_W]) fault = asic_pkg::FAULT_MEM;
                end
                asic_pkg::OP_START: if (busy || |ex_insn[8:0]) fault = asic_pkg::FAULT_CONFLICT;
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
        end
        // DISARM on the boundary is the legal way to finish a full last
        // bit. Missing a CELL on any other active boundary is an underrun.
        if (engine_fault && !(ex_valid && op == asic_pkg::OP_BIT && fn == 2)) fault = asic_pkg::FAULT_CELL;
        if (ex_valid && stall && watchdog != 0 && elapsed >= watchdog - 1'b1) fault = asic_pkg::FAULT_WATCHDOG;
        retire = running && ex_valid && !stall && fault == asic_pkg::FAULT_NONE &&
                 !stop && !cpu_clear && !pause_req && !brk_hit;

        branch_taken  = 1'b0;
        branch_target = {code_page, fetch_pc + 1'b1};
        if (retire) begin
            if (op == asic_pkg::OP_SYS && ex_insn[11:8] == 5) begin // CALL (cross-page via next_page)
                branch_taken  = 1'b1;
                branch_target = {next_page, ex_insn[7:0]};
            end else if (op == asic_pkg::OP_SYS && ex_insn[11:8] == 6) begin // RET (restores page + pc)
                branch_taken  = 1'b1;
                branch_target = pop_entry;
            end else if (op == asic_pkg::OP_BR && conditions[ex_insn[11:8]]) begin // BR (cross-page via next_page)
                branch_taken  = 1'b1;
                branch_target = {next_page, ex_insn[7:0]};
            end else if (op == asic_pkg::OP_DJNZ && rd_val_a != 1) begin // DJNZ (same page)
                branch_taken  = 1'b1;
                branch_target = {code_page, ex_insn[7:0]};
            end
        end

        if (go) begin
            next_imem_addr = {set_code_page ? cfg_code_page : code_page, entry_pc};
        end else if (resume_req) begin
            next_imem_addr = {code_page, pc};
        end else if (ex_valid && stall) begin
            next_imem_addr = {code_page, fetch_pc};
        end else if (branch_taken) begin
            next_imem_addr = branch_target;
        end else begin
            next_imem_addr = {code_page, fetch_pc + 1'b1};
        end

        clear_rise = 0;
        clear_fall = 0;
        if (retire && op == asic_pkg::OP_SYS && ex_insn[11:8] == 3) begin
            clear_rise = ex_insn[7:0];
            clear_fall = ex_insn[7:0];
        end
        if (retire && op == asic_pkg::OP_WAIT) begin
            if (ex_insn[11:10] == 2) clear_rise[wait_pin] = 1;
            if (ex_insn[11:10] == 3) clear_fall[wait_pin] = 1;
        end
    end

    // -------------------------------------------------------------------------
    // Replicated `running` state flops to eliminate cross-die buf_1 fanout chains.
    // All 7 flops are formally identical (driven by running_next on every clk);
    // (* keep = "true" *) stops Yosys opt_merge from collapsing them back into 1.
    // -------------------------------------------------------------------------
    logic running_next;
    (* keep = "true" *) logic running_core_q;
    (* keep = "true" *) logic running_tx_q, running_rx_q, running_bit_q;
    (* keep = "true" *) logic running_host_q, running_trace_q, running_pin_q;
    assign running       = running_core_q;
    assign running_tx    = running_tx_q;
    assign running_rx    = running_rx_q;
    assign running_bit   = running_bit_q;
    assign running_host  = running_host_q;
    assign running_trace = running_trace_q;
    assign running_pin   = running_pin_q;

    always_comb begin
        running_next = running_core_q;
        if (go || cpu_clear) begin
            running_next = go;
        end else if (resume_req) begin
            running_next = 1'b1;
        end else if (running_core_q && pause_req) begin
            running_next = 1'b0;
        end else if (running_core_q) begin
            if (stop || fault != asic_pkg::FAULT_NONE)  running_next = 1'b0;
            else if (!ex_valid)               running_next = 1'b1;
            else if (brk_hit || halt)         running_next = 1'b0;
            else if (retire && stepping)      running_next = 1'b0;
        end
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            running_core_q  <= 1'b0;
            running_tx_q    <= 1'b0;
            running_rx_q    <= 1'b0;
            running_bit_q   <= 1'b0;
            running_host_q  <= 1'b0;
            running_trace_q <= 1'b0;
            running_pin_q   <= 1'b0;
        end else begin
            running_core_q  <= running_next;
            running_tx_q    <= running_next;
            running_rx_q    <= running_next;
            running_bit_q   <= running_next;
            running_host_q  <= running_next;
            running_trace_q <= running_next;
            running_pin_q   <= running_next;
        end
    end

    // -------------------------------------------------------------------------
    // Sequential state update (IF pipeline regs + EX state/writeback)
    // Priority: async reset > go/cpu_clear > resume > pause > running > idle
    // -------------------------------------------------------------------------
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            paused <= 0;
            stepping <= 0;
            fetch_pc <= '0;
            ex_pc <= '0;
            ex_page <= '0;
            ex_valid <= 1'b0;
            ex_insn <= NOP_INSN;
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
            paused <= 0;
            stepping <= step_req;
            fetch_pc <= entry_pc;
            ex_pc <= entry_pc;
            ex_page <= set_code_page ? cfg_code_page : code_page;
            ex_valid <= 1'b0;
            ex_insn <= NOP_INSN;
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
            // Reload suspended {code_page, pc} into IMEM and fill EX on next cycle.
            // brk_skip lets RUN/STEP advance off a breakpoint without re-pausing.
            paused <= 0;
            stepping <= step_req;
            ex_valid <= 1'b0;
            brk_skip <= 1'b1;
        end else if (running && pause_req) begin
            paused <= 1;
            stepping <= 0;
            fetch_pc <= pc;
            ex_valid <= 1'b0;
            // Debug reads may steal the RAM port. Replay an unfinished LD.
            load_pending <= 0;
        end else if (running) begin
            if (fault_clear) cause <= 0;
            if (age != '1) age <= age + 1'b1;
            elapsed <= (ex_valid && stall) ? elapsed + 1'b1 : 0;
            load_pending <= ex_valid && stall && op == asic_pkg::OP_MEM;
            delay_left <= 0;
            if (ex_valid && op == asic_pkg::OP_DELAY && stall)
                delay_left <= (delay_left == 0 ? ex_insn[11:0] : delay_left) - 1'b1;
            // Do not restore stale GPIO enables when a stream finishes.
            gpio_oe <= gpio_oe & ~owned;
            if (stop || fault != asic_pkg::FAULT_NONE) begin
                fetch_pc <= pc;
                ex_valid <= 1'b0;
                paused <= 0;
                stepping <= 0;
                gpio_oe <= 0;
                cause <= fault;
                fault_pc <= pc;
            end else if (!ex_valid) begin
                // Stage-1 fill / post-branch bubble: capture IMEM output into EX.
                ex_insn  <= insn;
                ex_pc    <= fetch_pc;
                ex_page  <= code_page;
                ex_valid <= 1'b1;
                fetch_pc <= fetch_pc + 1'b1;
            end else if (brk_hit) begin
                // Pause before executing the breakpointed instruction.
                fetch_pc <= ex_pc;
                ex_valid <= 1'b0;
                paused <= 1;
                stepping <= 0;
                load_pending <= 0;
            end else if (halt) begin
                fetch_pc <= ex_pc;
                ex_valid <= 1'b0;
                paused <= 0;
                stepping <= 0;
                gpio_oe <= 0;
                cause <= asic_pkg::FAULT_NONE;
                fault_pc <= ex_pc;
            end else if (retire) begin
                // Count completed instructions, never bubbles or stall cycles.
                brk_skip <= 1'b0;
                if (stepping) begin
                    paused <= 1;
                    stepping <= 0;
                    ex_valid <= 1'b0;
                    fetch_pc <= branch_taken ? branch_target[ADDR_W-1:0] : (ex_pc + 1'b1);
                end else if (branch_taken) begin
                    // Flush prefetched wrong-path instruction (1-cycle bubble).
                    ex_valid <= 1'b0;
                    fetch_pc <= branch_target[ADDR_W-1:0];
                end else begin
                    // Advance seamlessly with already-prefetched IMEM word.
                    ex_insn  <= insn;
                    ex_pc    <= fetch_pc;
                    ex_page  <= code_page;
                    ex_valid <= 1'b1;
                    fetch_pc <= fetch_pc + 1'b1;
                end
                case (op)
                    asic_pkg::OP_SYS: begin
                        if (ex_insn[11:8] == 2) age <= 1;
                        if (ex_insn[11:8] == 4) message <= ex_insn[7:0];
                        if (ex_insn[11:8] == 5) begin
                            ret_stack[sp[STACK_IDX_W-1:0]] <= {ex_page, ex_pc + 1'b1};
                            sp <= sp + 1'b1;
                            code_page <= next_page;
                        end
                        if (ex_insn[11:8] == 6) begin
                            sp <= sp - 1'b1;
                            code_page <= pop_entry[ADDR_W +: PAGE_W];
                            next_page <= pop_entry[ADDR_W +: PAGE_W];
                        end
                    end
                    asic_pkg::OP_BR: if (conditions[ex_insn[11:8]]) code_page <= next_page;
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
                    asic_pkg::OP_CSR: if (ex_insn[11] && set_next_page) next_page <= cfg_next_page;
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

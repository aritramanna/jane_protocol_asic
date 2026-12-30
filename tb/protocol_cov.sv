// =============================================================================
// File        : protocol_cov.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Description : Functional coverage collector included directly inside tb_top
//               (zero RTL changes, zero impact on src/ or GDS). Samples:
//               1. ISA coverage: opcodes, sub-ops, BR conditions x taken,
//                  register file R0-R15, return stack depth, and fault causes.
//               2. Paging & memory: code/next/data pages, cross-page jumps,
//                  and DMEM address regions including words 256+ and 1023.
//               3. Extension features: breakpoints x page/stream_busy,
//                  trig_irq, and trace modes x wrap x full.
//               4. Serial/stream/bit engines: FSM states, codings, bit order,
//                  >256-word transfers, outcomes, and bit-engine events.
//               5. Host/SWD/reset: SPI vs SWD mode, SWD FSM states & ACKs,
//                  CSR access classes, per-block resets, and system_reset.
// =============================================================================
import asic_pkg::*;

// -----------------------------------------------------------------------------
// 1. Sequencer ISA, branches, register destinations, stack depth, faults
// -----------------------------------------------------------------------------
covergroup cg_isa;
    option.per_instance = 1;
    cp_op: coverpoint dut.core.op {
        bins all_ops[] = {[0:15]};
    }
    cp_sys: coverpoint dut.core.ex_insn[11:8] iff (dut.core.op == OP_SYS) {
        bins halt   = {0};
        bins nop    = {1};
        bins mark   = {2};
        bins clr    = {3};
        bins sig    = {4};
        bins call   = {5};
        bins ret    = {6};
    }
    cp_alu: coverpoint dut.core.fn iff (dut.core.op == OP_ALU) {
        bins all_fn[] = {[0:7]};
    }
    cp_gpio: coverpoint dut.core.fn iff (dut.core.op == OP_GPIO) {
        bins all_fn[] = {[0:7]};
    }
    cp_shift: coverpoint dut.core.fn iff (dut.core.op == OP_SHIFT) {
        bins all_fn[] = {[0:7]};
    }
    cp_bit: coverpoint dut.core.fn iff (dut.core.op == OP_BIT) {
        bins all_fn[] = {[0:7]};
    }
    cp_br_cond: coverpoint dut.core.ex_insn[11:8] iff (dut.core.op == OP_BR) {
        bins all_cond[] = {[0:15]};
    }
    cp_br_taken: coverpoint dut.core.conditions[dut.core.ex_insn[11:8]]
        iff (dut.core.op == OP_BR) {
        bins not_taken = {0};
        bins taken     = {1};
    }
    cx_br: cross cp_br_cond, cp_br_taken {
        ignore_bins always_not_taken = binsof(cp_br_cond) intersect {0} &&
                                       binsof(cp_br_taken) intersect {0};
    }
    cp_reg_imm: coverpoint dut.core.imm_reg
        iff (dut.core.op inside {OP_LDI, OP_ADDI, OP_LHI, OP_DJNZ}) {
        bins r[] = {[0:15]};
    }
    cp_reg_dst: coverpoint dut.core.dst
        iff (dut.core.op inside {OP_ALU, OP_SHIFT}) {
        bins r[] = {[0:15]};
    }
    cp_sp: coverpoint dut.core.sp {
        bins empty = {0};
        bins mid   = {[1:15]};
        bins full  = {16};
    }
endgroup

covergroup cg_faults;
    option.per_instance = 1;
    cp_fault: coverpoint dut.core.fault {
        bins illegal  = {FAULT_ILLEGAL};
        bins conflict = {FAULT_CONFLICT};
        bins mem      = {FAULT_MEM};
        bins cell_err = {FAULT_CELL};
        bins watchdog = {FAULT_WATCHDOG};
        bins stack    = {FAULT_STACK};
    }
endgroup

// -----------------------------------------------------------------------------
// 2. IMEM/DMEM paging, cross-page transfers, and DMEM address regions
// -----------------------------------------------------------------------------
covergroup cg_paging_mem;
    option.per_instance = 1;
    cp_code_page: coverpoint dut.code_page {
        bins p[] = {[0:3]};
    }
    cp_next_page: coverpoint dut.next_page {
        bins p[] = {[0:3]};
    }
    cp_data_page: coverpoint dut.data_page {
        bins p[] = {[0:3]};
    }
    cx_page_xfer: cross cp_code_page, cp_next_page
        iff (dut.core.retire &&
             ((dut.core.op == OP_SYS && dut.core.ex_insn[11:8] == 5) ||
              (dut.core.op == OP_BR && dut.core.conditions[dut.core.ex_insn[11:8]]))) {
        bins p0_to_p1 = binsof(cp_code_page) intersect {0} && binsof(cp_next_page) intersect {1};
        bins p0_to_p2 = binsof(cp_code_page) intersect {0} && binsof(cp_next_page) intersect {2};
        bins p1_to_p2 = binsof(cp_code_page) intersect {1} && binsof(cp_next_page) intersect {2};
        bins p2_to_p3 = binsof(cp_code_page) intersect {2} && binsof(cp_next_page) intersect {3};
    }
    cp_dmem_region: coverpoint dut.ram_addr
        iff (dut.core.op == OP_MEM && dut.core.retire) {
        bins base_zero = {0};
        bins low_page  = {[1:255]};
        bins page1     = {[256:511]};
        bins page2     = {[512:767]};
        bins page3     = {[768:1022]};
        bins top_word  = {1023};
    }
endgroup

// -----------------------------------------------------------------------------
// 3. Hardware breakpoint, pin-change trigger IRQ, and trace buffer
// -----------------------------------------------------------------------------
covergroup cg_ext_features;
    option.per_instance = 1;
    cp_brk_page: coverpoint dut.brk_page iff (dut.running && dut.brk_hit_out) {
        bins p0 = {0};
        bins p1 = {1};
    }
    cp_brk_stream: coverpoint dut.stream_busy iff (dut.running && dut.brk_hit_out) {
        bins idle = {0};
        bins busy = {1};
    }
    cp_trig_irq: coverpoint dut.trig_irq iff (dut.running) {
        bins low  = {0};
        bins high = {1};
    }
    cp_trace_mode: coverpoint dut.trace_mode iff (dut.trace_write) {
        bins edges        = {0};
        bins stalls       = {1};
        bins every_cycle  = {2};
        bins edges_stalls = {3};
    }
    cp_trace_wrap_full: coverpoint {dut.trace_wrap, dut.trace_full}
        iff (dut.running && dut.trace_en) {
        bins stop_open = {2'b00};
        bins stop_full = {2'b01};
        bins wrap_open = {2'b10};
        bins wrap_full = {2'b11};
    }
    cp_side_en: coverpoint dut.core.side_en
        iff (dut.core.retire && dut.core.op == OP_GPIO) {
        bins disabled = {0};
        bins enabled  = {1};
    }
    cp_side_val: coverpoint dut.core.side_val
        iff (dut.core.retire && dut.core.op == OP_GPIO && dut.core.side_en) {
        bins low  = {0};
        bins high = {1};
    }
    cp_side_alias: coverpoint (dut.side_pin == dut.core.pin)
        iff (dut.core.retire && dut.core.op == OP_GPIO && dut.core.side_en) {
        bins distinct = {0};
        bins aliased  = {1};
    }
    cp_side_conflict: coverpoint (dut.core.side_en && |(dut.owned & dut.core.side_sel))
        iff (dut.running && dut.core.op == OP_GPIO) {
        bins hit = {1};
    }
    cp_trace_half: coverpoint dut.trace_read_addr[0]
        iff (!dut.running && dut.host_read != 0 && dut.space == 2 && dut.address == 31) {
        bins lo_pc_samples = {0};
        bins hi_timestamp  = {1};
    }
    cp_trace_ts_div: coverpoint dut.trace_ts_div
        iff (dut.running && dut.trace_en) {
        bins d1    = {0};
        bins d16   = {1};
        bins d256  = {2};
        bins d4096 = {3};
    }
    cp_trace_ts_ovf: coverpoint dut.trace_ts_ovf
        iff (dut.running && dut.trace_en) {
        bins clear = {0};
        bins ovf   = {1};
    }
    cp_trace_ts_sat: coverpoint dut.trace_ts_sat
        iff (dut.running && dut.trace_en) {
        bins wrap = {0};
        bins sat  = {1};
    }
endgroup

// -----------------------------------------------------------------------------
// 4. Stream TX/RX engines and bit engine
// -----------------------------------------------------------------------------
covergroup cg_streams;
    option.per_instance = 1;
    cp_tx_state: coverpoint dut.transmitter.state {
        bins states[] = {TX_IDLE, TX_PRIME, TX_SEND, TX_TAIL_A, TX_TAIL_B};
    }
    cp_rx_state: coverpoint dut.receiver.state {
        bins states[] = {RX_IDLE, RX_ARM_RX, RX_RECEIVE, RX_END_ZERO, RX_END_J};
    }
    cp_tx_coding: coverpoint dut.transmitter.coding iff (dut.tx_busy) {
        bins nrz        = {0};
        bins nrzi       = {1};
        bins manchester = {2};
    }
    cp_rx_coding: coverpoint dut.receiver.coding iff (dut.rx_busy) {
        bins nrz        = {0};
        bins nrzi       = {1};
        bins manchester = {2};
    }
    cp_tx_order: coverpoint dut.transmitter.cfg[PROF_ORDER*16] iff (dut.tx_busy) {
        bins lsb = {0};
        bins msb = {1};
    }
    cp_rx_order: coverpoint dut.receiver.cfg[PROF_ORDER*16] iff (dut.rx_busy) {
        bins lsb = {0};
        bins msb = {1};
    }
    cp_tx_long: coverpoint (dut.transmitter.index >= 16'd4096) iff (dut.tx_busy) {
        bins under_256 = {0};
        bins over_256  = {1};
    }
    cp_rx_long: coverpoint (dut.receiver.index >= 16'd4096) iff (dut.rx_busy) {
        bins under_256 = {0};
        bins over_256  = {1};
    }
    cp_tx_outcome: coverpoint {dut.tx_done, dut.tx_error} iff (dut.tx_done) {
        bins ok  = {2'b10};
        bins err = {2'b11};
    }
    cp_rx_outcome: coverpoint {dut.rx_done, dut.rx_error} iff (dut.rx_done) {
        bins ok  = {2'b10};
        bins err = {2'b11};
    }
    cp_bit_resync: coverpoint dut.cells_unit.resync iff (dut.armed) {
        bins yes = {1};
    }
    cp_bit_mismatch: coverpoint dut.mismatch iff (dut.running) {
        bins yes = {1};
    }
    cp_bit_stuff: coverpoint dut.stuff_due iff (dut.running) {
        bins yes = {1};
    }
endgroup

// -----------------------------------------------------------------------------
// 5. Host SPI/SWD modes, SWD FSM/ACKs, resets
// -----------------------------------------------------------------------------
covergroup cg_host_swd;
    option.per_instance = 1;
    cp_mode: coverpoint dut.debug_mode {
        bins spi = {0};
        bins swd = {1};
    }
    // P7 is visible to GPIO in SPI mode and reserved for SWDIO in SWD mode.
    cp_p7_mux: coverpoint {dut.debug_mode, dut.uio_oe[7]} {
        bins spi_p7_available = {2'b01};
        bins swd_p7_reserved  = {2'b10};
    }
    cp_swd_state: coverpoint dut.target.state {
        bins states[] = {
            SWD_IDLE, SWD_HEADER, SWD_TURN, SWD_ACK,
            SWD_READ_BITS, SWD_READ_PARITY, SWD_RETURN_BUS,
            SWD_WRITE_BITS, SWD_WRITE_PARITY, SWD_LINE_RESET
        };
    }
    cp_swd_ack: coverpoint dut.target.ack iff (dut.target.state == SWD_ACK) {
        bins ok    = {3'd1};
        bins wait_ = {3'd2};
        bins fault = {3'd4};
    }
    cp_sys_reset: coverpoint dut.system_reset {
        bins asserted = {1};
    }
    cp_rst_cpu: coverpoint dut.reset_request[0] { bins hit = {1}; }
    cp_rst_bit: coverpoint dut.reset_request[1] { bins hit = {1}; }
    cp_rst_tx:  coverpoint dut.reset_request[2] { bins hit = {1}; }
    cp_rst_rx:  coverpoint dut.reset_request[3] { bins hit = {1}; }
    cp_rst_pin: coverpoint dut.reset_request[4] { bins hit = {1}; }
endgroup

cg_isa          cov_isa          = new();
cg_faults       cov_faults       = new();
cg_paging_mem   cov_paging_mem   = new();
cg_ext_features cov_ext_features = new();
cg_streams      cov_streams      = new();
cg_host_swd     cov_host_swd     = new();

always @(posedge clk) begin
    if (dut.reset_n) begin
        if (dut.core.retire)            cov_isa.sample();
        if (dut.running && dut.core.fault != FAULT_NONE) cov_faults.sample();
        cov_paging_mem.sample();
        cov_ext_features.sample();
        cov_streams.sample();
        cov_host_swd.sample();
    end
end

final begin
    real c_isa, c_flt, c_pag, c_ext, c_str, c_swd, c_avg;
    c_isa = cov_isa.get_inst_coverage();
    c_flt = cov_faults.get_inst_coverage();
    c_pag = cov_paging_mem.get_inst_coverage();
    c_ext = cov_ext_features.get_inst_coverage();
    c_str = cov_streams.get_inst_coverage();
    c_swd = cov_host_swd.get_inst_coverage();
    c_avg = (c_isa + c_flt + c_pag + c_ext + c_str + c_swd) / 6.0;
    $display("COV_SUMMARY isa=%0.2f%% faults=%0.2f%% paging_mem=%0.2f%% ext=%0.2f%% streams=%0.2f%% host_swd=%0.2f%% avg=%0.2f%%",
             c_isa, c_flt, c_pag, c_ext, c_str, c_swd, c_avg);
end

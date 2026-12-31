// =============================================================================
// File        : protocol_asic.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Module      : protocol_asic
// Description : Top-level Tiny Tapeout wrapper for the programmable protocol
//               emulator ASIC:
//               1. Integrates the Mode-0 SPI loader (UI4=0), SWD debug target
//                  (UI4=1), halfword debug aperture, and reset controller.
//               2. Arbitrates three 1024 x 16 single-port SRAMs: paged IMEM
//                  (code_page/next_page), DMEM (data_page host window), and a
//                  zero-contention trace ring buffer (CSR 28-31).
//               3. Exposes extension CSRs 24-31 (page select, next_page,
//                  hardware breakpoint, pin-change trig_mask, trace control/
//                  pointer/addr/data) plus two 32-word profile banks
//                  (CSR 0x20-0x5F) masked via profile_mask().
//               4. Connects the sequencer, bit engine, TX/RX stream engines,
//                  and shared pin bank to Tiny Tapeout ui_in/uo_out/uio pads.
// Clock/Reset : clk, active-low rst_n gated with ena (via reset_controller).
// Notes       : Only the selected client can write either single-port SRAM.
//               UI4 selects SWD (1) vs. SPI host loader (0).
// =============================================================================
module protocol_asic #(
    parameter int DATA_W        = 16,
    parameter int BYTE_W        = 8,
    parameter int INSN_W        = 16,
    parameter int ADDR_W        = 8,
    parameter int PAGE_W        = 2,
    parameter int DMEM_ADDR_W   = 10,
    parameter int TRACE_ADDR_W  = 9,
    parameter int NUM_REGS      = 16,
    parameter int NUM_PINS      = 8,
    parameter int STACK_DEPTH   = 16,
    parameter int OP_W          = 4,
    parameter int FN_W          = 3,
    parameter int IMM_W         = 8,
    parameter int CSR_ADDR_W    = 7,
    parameter int MEM_OFF_W     = 3,
    parameter int DELAY_W       = 12,
    parameter int WDOG_W        = 24,
    parameter int CAUSE_W       = 8,
    parameter int MSG_W         = 8,
    parameter int AGE_W         = 16,
    parameter int NUM_PROFILES  = 2,
    parameter int PROFILE_WORDS = 32,
    parameter int CRC_W         = 32,
    parameter int SPACE_W       = 2,
    parameter int HOST_PINS_W   = 3,
    parameter int SWD_WORD_W    = 32,
    parameter int NUM_RESETS    = 5,
    parameter int DEBUG_ADDR_W  = 16,
    parameter int REGS_BASE     = 32'h0000_0100,
    parameter int PROFILE_END   = 96
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic                ena,
    input  logic [NUM_PINS-1:0] ui_in,
    input  logic [NUM_PINS-1:0] uio_in,
    output logic [NUM_PINS-1:0] uo_out,
    output logic [NUM_PINS-1:0] uio_out,
    output logic [NUM_PINS-1:0] uio_oe
);
    localparam int REG_IDX_W = $clog2(NUM_REGS);
    logic reset_n, cpu_clear, bit_clear, tx_clear, rx_clear, pin_clear;
    logic system_reset, fault_clear, start_req, pause_req, step_req;
    logic [CAUSE_W-1:0] reset_cause, clear_history, cause;
    logic [ADDR_W-1:0] pc;
    logic [NUM_RESETS-1:0] reset_request;
    logic paused, stepping;
    logic [DATA_W-1:0] debug_data;
    logic swd_drive, swd_out, swd_write, mapped, writable, blocked;
    logic [DEBUG_ADDR_W-1:0] swd_address;
    logic [DATA_W-1:0] swd_wdata, swd_rdata;
    logic spi_write, dap_write;
    logic [ADDR_W-1:0] spi_address, dap_address;
    logic [NUM_PINS-1:0] pin_out, pin_oe;
    logic [SPACE_W-1:0] spi_space, dap_space;
    logic [DATA_W-1:0] spi_data;
    logic mode_meta, debug_mode;
    logic [4:0] ui_meta, ui_sync;
    // UI4 selects the target; synchronize UI[7:3] before CSR 13 readback to
    // prevent metastability on asynchronous pad inputs.
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            mode_meta  <= 0;
            debug_mode <= 0;
            ui_meta    <= 5'b0;
            ui_sync    <= 5'b0;
        end else begin
            mode_meta  <= ui_in[4];
            debug_mode <= mode_meta;
            ui_meta    <= ui_in[7:3];
            ui_sync    <= ui_meta;
        end
    end

    logic running, running_tx, running_rx, running_bit, running_host, running_trace, running_pin;
    logic late, miso, host_write, ram_write, csr_write;
    logic [SPACE_W-1:0] space;
    logic [ADDR_W-1:0] address, entry_pc, fault_pc;
    logic [DMEM_ADDR_W-1:0] ram_addr;
    logic [PAGE_W+ADDR_W-1:0] next_imem_addr;
    logic [PAGE_W-1:0] code_page, next_page, data_page;
    logic [PAGE_W-1:0] cfg_code_page, cfg_next_page;
    logic set_code_page, set_next_page;
    logic brk_en;
    logic [PAGE_W-1:0] brk_page;
    logic [ADDR_W-1:0] brk_pc;
    logic [NUM_PINS-1:0] trig_mask, prev_samples;
    logic stall_out, brk_hit_out, trig_irq;
    logic trace_en, trace_wrap, trace_full, trace_pin_edge, trace_trig, trace_write, trace_filling_last;
    logic trace_ts_ovf, trace_ts_sat, trace_tick;
    logic [1:0] trace_mode, trace_ts_div;
    logic [11:0] trace_pre, trace_pre_lim;
    logic [15:0] trace_ts;
    logic [TRACE_ADDR_W-1:0] trace_ptr;
    logic [TRACE_ADDR_W:0] trace_read_addr;
    logic [31:0] trace_data;
    logic [NUM_PINS-1:0] event_mask, open_drain;
    logic [2:0] side_pin;
    logic [MSG_W-1:0] message;
    logic [DATA_W-1:0] host_data, host_read, ram_data, csr_data, bus_data;
    logic [INSN_W-1:0] insn;
    logic [AGE_W-1:0] age;
    logic [WDOG_W-1:0] watchdog;
    logic msb_first;
    logic [NUM_PINS-1:0] samples, rising, falling, gpio_data, gpio_oe, clear_rise, clear_fall;
    logic launch, arm, disarm, cell_request, crc_init, crc_bit, clear_run, operand_bit;
    logic armed, sample_ready, sample_bit, mismatch, stuff_due, engine_fault;
    logic [BYTE_W-1:0] run_length;
    logic [NUM_PINS-1:0] bit_data, bit_oe;
    logic [DATA_W-1:0] phase;
    logic [CRC_W-1:0] bit_crc, tx_crc, rx_crc;
    logic [NUM_PINS-1:0] tx_data, tx_oe;
    logic [DMEM_ADDR_W-1:0] tx_addr, rx_addr;
    logic [DATA_W-1:0] rx_word, first_word, second_word, length, since_eop;
    logic tx_busy, rx_busy, tx_done, rx_done, tx_error, rx_error, rx_write;
    logic receiving, last_stream;
    logic [CSR_ADDR_W-1:0] exec_csr_addr;
    logic exec_is_rx;
    logic [$clog2(NUM_PROFILES)-1:0] exec_tx_slot, exec_bit_slot;
    (* keep = "true" *) logic [$clog2(NUM_PROFILES)-1:0] tx_slot_q0, tx_slot_q1, tx_slot_q2, tx_slot_q3;
    (* keep = "true" *) logic [$clog2(NUM_PROFILES)-1:0] rx_slot_q0, rx_slot_q1, rx_slot_q2, rx_slot_q3;
    (* keep = "true" *) logic [$clog2(NUM_PROFILES)-1:0] bit_slot_q0, bit_slot_q1, bit_slot_q2, bit_slot_q3;
    logic [NUM_PINS-1:0] owned_bit, owned_tx;
    logic [PROFILE_WORDS*DATA_W-1:0] profiles [0:NUM_PROFILES-1];
    logic [PROFILE_WORDS*DATA_W-1:0] tx_cfg, rx_cfg, bit_cfg;
    assign tx_cfg[127:0]    = profiles[tx_slot_q0][127:0];
    assign tx_cfg[255:128]  = profiles[tx_slot_q1][255:128];
    assign tx_cfg[383:256]  = profiles[tx_slot_q2][383:256];
    assign tx_cfg[511:384]  = profiles[tx_slot_q3][511:384];
    assign rx_cfg[127:0]    = profiles[rx_slot_q0][127:0];
    assign rx_cfg[255:128]  = profiles[rx_slot_q1][255:128];
    assign rx_cfg[383:256]  = profiles[rx_slot_q2][383:256];
    assign rx_cfg[511:384]  = profiles[rx_slot_q3][511:384];
    assign bit_cfg[127:0]   = profiles[bit_slot_q0][127:0];
    assign bit_cfg[255:128] = profiles[bit_slot_q1][255:128];
    assign bit_cfg[383:256] = profiles[bit_slot_q2][383:256];
    assign bit_cfg[511:384] = profiles[bit_slot_q3][511:384];
    logic [NUM_PINS-1:0] owned;
    logic [CRC_W-1:0] active_crc;
    logic stream_done;
    logic stream_error;
    logic stream_busy;
    logic control;
    logic resume_req;
    logic go;
    logic freeze;
    logic fetch;
    logic clear_tx;
    logic clear_rx;
    logic stop;
    logic [ADDR_W-1:0] csr_addr;
    logic [$clog2(NUM_PROFILES)-1:0] config_slot;
    logic [DATA_W-1:0] write_value;
    logic host_config_write;
    logic config_write;
    logic [DATA_W-1:0] status;

    // Registered pin-ownership masks eliminate slot[0] daisy-chain fanout to pads.
    assign owned = armed ? owned_bit : (tx_busy ? owned_tx : '0);
    assign active_crc = !last_stream ? bit_crc : receiving ? rx_crc : tx_crc;
    assign stream_done = last_stream && (receiving ? rx_done : tx_done);
    assign stream_error = last_stream && (receiving ? rx_error : tx_error);
    assign stream_busy = tx_busy || rx_busy;
    assign control = host_write && space == 3;
    assign resume_req = paused && (start_req || step_req) && !cpu_clear;
    assign go = (!running && control && host_data[0]) ||
                (!running && !paused && (start_req || step_req)) ||
                (cpu_clear && start_req);
    // Freeze serial engines immediately on pause_req OR breakpoint hit so
    // streams never advance an extra cycle on the transition into paused.
    assign freeze = paused || (running && (pause_req || brk_hit_out));
    assign fetch = running || go || resume_req;
    assign clear_tx = tx_clear || pin_clear;
    assign clear_rx = rx_clear || pin_clear;
    assign stop = running && control && !host_data[0];
    assign csr_addr = running_host ?
        {{(ADDR_W-CSR_ADDR_W){1'b0}}, exec_csr_addr} :
        address;
    // Profile space starts at 0x20 (slot 0: 32..63, slot 1: 64..95).
    assign config_slot = csr_addr[6] ? 1'b1 : 1'b0;
    assign write_value = running_host ? bus_data : host_data;
    // A suspended stream keeps ownership until completion or explicit abort.
    assign host_config_write = host_write && space == 2 && !stream_busy && !armed;
    assign config_write = running_host ? csr_write : host_config_write;
    assign status = {{(DATA_W-6){1'b0}}, late, |cause, stream_error, stream_done, armed, running_host};
    // Drive code_page strictly from host_config_write (when halted) to avoid
    // a combinational loop through sequencer.retire -> csr_write -> config_write.
    assign cfg_code_page = system_reset ? '0 : write_value[PAGE_W-1:0];
    assign set_code_page = system_reset || (host_config_write && csr_addr == ADDR_W'(asic_pkg::CSR_PAGE) && !running_host);
    // next_page latch updates on CSR_NEXT_PAGE write; takes effect on next BR/CALL.
    assign cfg_next_page = write_value[PAGE_W-1:0];
    assign set_next_page = config_write && csr_addr == ADDR_W'(asic_pkg::CSR_NEXT_PAGE);
    // Programmable pin-change trigger feeds both BR EVENT and outbound IRQ uo_out[1].
    assign trig_irq = |((rising | falling) & trig_mask);
    // Trace buffer capture modes: 0=pin edges, 1=stalls, 2=every cycle, 3=edges|stalls.
    assign trace_pin_edge = (samples != prev_samples);
    assign trace_trig = (trace_mode == 2'd0) ? trace_pin_edge :
                        (trace_mode == 2'd1) ? stall_out :
                        (trace_mode == 2'd2) ? 1'b1 :
                                               (trace_pin_edge || stall_out);
    assign trace_write = running_trace && trace_en && (!trace_full || trace_wrap) && trace_trig;
    assign trace_filling_last = trace_write && !trace_wrap && (trace_ptr == {TRACE_ADDR_W{1'b1}});
    assign trace_pre_lim = (trace_ts_div == 2'd0) ? 12'd0 :
                           (trace_ts_div == 2'd1) ? 12'd15 :
                           (trace_ts_div == 2'd2) ? 12'd255 : 12'd4095;
    assign trace_tick = (trace_pre >= trace_pre_lim);

    assign uo_out = {4'b0, paused, running_host, |message || |cause || trig_irq, miso};
    assign uio_out = {debug_mode ? swd_out : pin_out[7], pin_out[6:0]};
    assign uio_oe = {debug_mode ? swd_drive : pin_oe[7], pin_oe[6:0]};
    assign space = debug_mode ? dap_space : spi_space;
    assign address = debug_mode ? dap_address : spi_address;
    assign host_data = debug_mode ? swd_wdata : spi_data;
    assign host_write = debug_mode ? dap_write : spi_write;

    // -------------------------------------------------------------------------
    // Submodule instantiations: host loader, SWD target, debug aperture, reset
    // -------------------------------------------------------------------------
    host_port #(
        .DATA_W(DATA_W),
        .ADDR_W(ADDR_W),
        .SPACE_W(SPACE_W),
        .HOST_PINS_W(HOST_PINS_W)
    ) loader (
        .clk, .reset_n, .host_pins(debug_mode ? 3'b100 : ui_in[2:0]),
        .read_data(host_read), .miso, .write_strobe(spi_write),
        .space(spi_space), .address(spi_address), .write_data(spi_data)
    );
    swd_target #(
        .DEBUG_ADDR_W(DEBUG_ADDR_W),
        .DATA_W(DATA_W),
        .SWD_WORD_W(SWD_WORD_W)
    ) target (
        .clk, .reset_n, .selected(debug_mode), .swclk(ui_in[3]), .swdio(uio_in[7]),
        .drive(swd_drive), .value(swd_out), .address(swd_address), .write_data(swd_wdata),
        .write_enable(swd_write), .read_data(swd_rdata), .mapped, .writable, .blocked
    );
    debug_control #(
        .DEBUG_ADDR_W(DEBUG_ADDR_W),
        .DATA_W(DATA_W),
        .BYTE_W(BYTE_W),
        .ADDR_W(ADDR_W),
        .SPACE_W(SPACE_W),
        .CAUSE_W(CAUSE_W),
        .NUM_RESETS(NUM_RESETS),
        .NUM_REGS(NUM_REGS),
        .REGS_BASE(REGS_BASE),
        .PROFILE_END(PROFILE_END)
    ) debug_regs (
        .address(swd_address), .write_data(swd_wdata[7:0]), .host_read, .reg_data(debug_data),
        .write_enable(swd_write), .running(running_host), .paused, .stepping, .busy(stream_busy),
        .armed, .stream_error, .pc, .entry_pc, .cause, .fault_pc, .reset_cause,
        .read_data(swd_rdata), .mapped, .writable, .blocked,
        .host_space(dap_space), .host_address(dap_address), .host_write(dap_write),
        .start_req, .pause_req, .step_req, .fault_clear, .reset_request,
        .system_reset, .clear_history
    );
    reset_controller #(
        .NUM_RESETS(NUM_RESETS),
        .CAUSE_W(CAUSE_W)
    ) resets (
        .clk, .rst_n, .ena, .system_reset, .reset_request, .clear_history,
        .reset_n, .cpu_clear, .bit_clear, .tx_clear, .rx_clear, .pin_clear, .reset_cause
    );

    // -------------------------------------------------------------------------
    // Single-port SRAMs: instruction (1024x16), packet (1024x16), trace (512x32)
    // -------------------------------------------------------------------------
    word_ram #(
        .ADDR_W(ADDR_W + PAGE_W),
        .DATA_W(INSN_W)
    ) instruction_memory (
        .clk, .write_enable(!running_host && host_write && space == 0),
        .address(fetch ? next_imem_addr : {code_page, address}),
        .write_data(host_data), .read_data(insn)
    );
    word_ram #(
        .ADDR_W(DMEM_ADDR_W),
        .DATA_W(DATA_W)
    ) packet_memory (
        .clk, .write_enable(running_host ? ((rx_write && !clear_rx && !freeze) || ram_write) :
                                     host_write && space == 1 && !stream_busy),
        .address(tx_busy ? tx_addr : rx_busy ? rx_addr : running_host ? ram_addr : {data_page, address}),
        .write_data(running_host && rx_write ? rx_word : write_value), .read_data(ram_data)
    );
    trace_ram #(
        .ADDR_W(TRACE_ADDR_W),
        .DATA_W(32)
    ) trace_memory (
        .clk, .write_enable(trace_write),
        .address(trace_write ? trace_ptr : trace_read_addr[TRACE_ADDR_W:1]),
        .write_data({trace_ts, pc, samples}),
        .read_data(trace_data)
    );

    // A launch latches its slot. Profile contents cannot change mid-transfer.
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            tx_slot_q0 <= '0;
            tx_slot_q1 <= '0;
            tx_slot_q2 <= '0;
            tx_slot_q3 <= '0;
            rx_slot_q0 <= '0;
            rx_slot_q1 <= '0;
            rx_slot_q2 <= '0;
            rx_slot_q3 <= '0;
            bit_slot_q0 <= '0;
            bit_slot_q1 <= '0;
            bit_slot_q2 <= '0;
            bit_slot_q3 <= '0;
            owned_bit <= '0;
            owned_tx <= '0;
            receiving <= 0;
            last_stream <= 0;
            entry_pc <= 0;
            watchdog <= 0;
            open_drain <= 0;
            event_mask <= 0;
            msb_first <= 0;
            side_pin <= 3'b0;
            data_page <= '0;
            brk_en <= 1'b0;
            brk_page <= '0;
            brk_pc <= '0;
            trig_mask <= '0;
            prev_samples <= '0;
            trace_en <= 1'b0;
            trace_wrap <= 1'b0;
            trace_mode <= 2'b00;
            trace_ts_sat <= 1'b0;
            trace_ts_div <= 2'b00;
            trace_pre <= 12'd0;
            trace_ts <= 16'd0;
            trace_ts_ovf <= 1'b0;
            trace_ptr <= '0;
            trace_full <= 1'b0;
            trace_read_addr <= '0;
        end else if (system_reset) begin
            tx_slot_q0 <= '0;
            tx_slot_q1 <= '0;
            tx_slot_q2 <= '0;
            tx_slot_q3 <= '0;
            rx_slot_q0 <= '0;
            rx_slot_q1 <= '0;
            rx_slot_q2 <= '0;
            rx_slot_q3 <= '0;
            bit_slot_q0 <= '0;
            bit_slot_q1 <= '0;
            bit_slot_q2 <= '0;
            bit_slot_q3 <= '0;
            owned_bit <= '0;
            owned_tx <= '0;
            receiving <= 0;
            last_stream <= 0;
            entry_pc <= 0;
            watchdog <= 0;
            open_drain <= 0;
            event_mask <= 0;
            msb_first <= 0;
            side_pin <= 3'b0;
            data_page <= '0;
            brk_en <= 1'b0;
            brk_page <= '0;
            brk_pc <= '0;
            trig_mask <= '0;
            prev_samples <= '0;
            trace_en <= 1'b0;
            trace_wrap <= 1'b0;
            trace_mode <= 2'b00;
            trace_ts_sat <= 1'b0;
            trace_ts_div <= 2'b00;
            trace_pre <= 12'd0;
            trace_ts <= 16'd0;
            trace_ts_ovf <= 1'b0;
            trace_ptr <= '0;
            trace_full <= 1'b0;
            trace_read_addr <= '0;
        end else begin
            prev_samples <= samples;
            if (trace_write) begin
                if (trace_ptr == {TRACE_ADDR_W{1'b1}}) begin
                    trace_full <= 1'b1;
                    if (trace_wrap) trace_ptr <= '0;
                end else begin
                    trace_ptr <= trace_ptr + 1'b1;
                end
            end
            if (running_trace && trace_en && (!trace_full || trace_wrap) && !trace_filling_last) begin
                if (trace_tick) begin
                    trace_pre <= 12'd0;
                    if (trace_ts == 16'hffff) begin
                        trace_ts_ovf <= 1'b1;
                        if (!trace_ts_sat) trace_ts <= 16'd0;
                    end else begin
                        trace_ts <= trace_ts + 16'd1;
                    end
                end else begin
                    trace_pre <= trace_pre + 12'd1;
                end
            end
            if (launch) begin
                if (exec_is_rx) begin
                    rx_slot_q0 <= exec_tx_slot;
                    rx_slot_q1 <= exec_tx_slot;
                    rx_slot_q2 <= exec_tx_slot;
                    rx_slot_q3 <= exec_tx_slot;
                end else begin
                    tx_slot_q0 <= exec_tx_slot;
                    tx_slot_q1 <= exec_tx_slot;
                    tx_slot_q2 <= exec_tx_slot;
                    tx_slot_q3 <= exec_tx_slot;
                    owned_tx <= profiles[exec_tx_slot][NUM_PINS-1:0];
                end
                receiving <= exec_is_rx;
                last_stream <= 1;
            end else if (arm) begin
                bit_slot_q0 <= exec_bit_slot;
                bit_slot_q1 <= exec_bit_slot;
                bit_slot_q2 <= exec_bit_slot;
                bit_slot_q3 <= exec_bit_slot;
                owned_bit <= profiles[exec_bit_slot][NUM_PINS-1:0];
                last_stream <= 0;
            end else if (go || cpu_clear) begin
                tx_slot_q0 <= '0;
            tx_slot_q1 <= '0;
            tx_slot_q2 <= '0;
            tx_slot_q3 <= '0;
                rx_slot_q0 <= '0;
                rx_slot_q1 <= '0;
                rx_slot_q2 <= '0;
                rx_slot_q3 <= '0;
                bit_slot_q0 <= '0;
                bit_slot_q1 <= '0;
                bit_slot_q2 <= '0;
                bit_slot_q3 <= '0;
                owned_bit <= '0;
                owned_tx <= '0;
                last_stream <= 0;
            end
            if (config_write) begin
                case (csr_addr)
                    0: entry_pc <= write_value[7:0];
                    4: watchdog[15:0] <= write_value;
                    5: watchdog[23:16] <= write_value[7:0];
                    6: open_drain <= write_value[7:0];
                    7: begin
                        msb_first <= write_value[0];
                        side_pin  <= write_value[3:1];
                    end
                    8: event_mask <= write_value[7:0];
                    ADDR_W'(asic_pkg::CSR_PAGE): data_page <= write_value[PAGE_W+1:2];
                    ADDR_W'(asic_pkg::CSR_BRK_CTRL): begin
                        brk_en   <= write_value[ADDR_W+PAGE_W];
                        brk_page <= write_value[ADDR_W +: PAGE_W];
                        brk_pc   <= write_value[ADDR_W-1:0];
                    end
                    ADDR_W'(asic_pkg::CSR_TRIG_MASK): trig_mask <= write_value[NUM_PINS-1:0];
                    ADDR_W'(asic_pkg::CSR_TRACE_CTRL): begin
                        trace_en     <= write_value[0];
                        trace_wrap   <= write_value[1];
                        trace_mode   <= write_value[3:2];
                        trace_ts_div <= write_value[6:5];
                        trace_ts_sat <= write_value[7];
                        if (write_value[4]) begin
                            trace_ptr    <= '0;
                            trace_full   <= 1'b0;
                            trace_pre    <= 12'd0;
                            trace_ts     <= 16'd0;
                            trace_ts_ovf <= 1'b0;
                        end
                    end
                    ADDR_W'(asic_pkg::CSR_TRACE_ADDR): trace_read_addr <= write_value[TRACE_ADDR_W:0];
                    default: ;
                endcase
            end
        end
    end

    // -------------------------------------------------------------------------
    // Protocol configuration profile banks (CSR 0x20-0x5F, 2 x 32 words)
    // -------------------------------------------------------------------------
    for (genvar bank = 0; bank < NUM_PROFILES; bank++) begin : g_profile
        for (genvar word_id = 0; word_id < PROFILE_WORDS; word_id++) begin : g_word
            localparam logic [DATA_W-1:0] MASK = asic_pkg::profile_mask(word_id[4:0]);
            localparam logic [7:0] ADDR = 32 + bank*32 + word_id;
            always_ff @(posedge clk or negedge reset_n) begin
                if (!reset_n) profiles[bank][(word_id*16) +: 16] <= 0;
                else if (system_reset) profiles[bank][(word_id*16) +: 16] <= 0;
                else if (config_write && csr_addr == ADDR)
                    profiles[bank][(word_id*16) +: 16] <= write_value & MASK;
            end
        end
    end

    // -------------------------------------------------------------------------
    // CSR and host readback mux
    // -------------------------------------------------------------------------
    always_comb begin
        case (csr_addr)
            0: csr_data = {8'b0, entry_pc};
            1: csr_data = status;
            2: csr_data = {8'b0, fault_pc};
            3: csr_data = {8'b0, cause};
            4: csr_data = watchdog[15:0];
            5: csr_data = {8'b0, watchdog[23:16]};
            6: csr_data = {8'b0, open_drain};
            7: csr_data = {12'b0, side_pin, msb_first};
            8: csr_data = {8'b0, event_mask};
            9: csr_data = {8'b0, rising};
            10: csr_data = {8'b0, falling};
            11: csr_data = {8'b0, message};
            12: csr_data = age;
            13: csr_data = {11'b0, ui_sync};
            14: csr_data = length;
            15: csr_data = {15'b0, sample_bit};
            16: csr_data = active_crc[15:0];
            17: csr_data = active_crc[31:16];
            18: csr_data = {8'b0, run_length};
            19: csr_data = phase;
            20: csr_data = {14'b0, stream_error, stream_done};
            21: csr_data = first_word;
            22: csr_data = second_word;
            23: csr_data = since_eop;
            ADDR_W'(asic_pkg::CSR_PAGE): csr_data = {{(DATA_W-3*PAGE_W){1'b0}}, next_page, data_page, code_page};
            ADDR_W'(asic_pkg::CSR_NEXT_PAGE): csr_data = {{(DATA_W-PAGE_W){1'b0}}, next_page};
            ADDR_W'(asic_pkg::CSR_BRK_CTRL): csr_data = {{(DATA_W-ADDR_W-PAGE_W-1){1'b0}}, brk_en, brk_page, brk_pc};
            ADDR_W'(asic_pkg::CSR_TRIG_MASK): csr_data = {{(DATA_W-NUM_PINS){1'b0}}, trig_mask};
            ADDR_W'(asic_pkg::CSR_TRACE_CTRL): csr_data = {{(DATA_W-8){1'b0}}, trace_ts_sat, trace_ts_div, 1'b0, trace_mode, trace_wrap, trace_en};
            ADDR_W'(asic_pkg::CSR_TRACE_PTR): csr_data = {trace_full, trace_ts_ovf, {(DATA_W-TRACE_ADDR_W-2){1'b0}}, trace_ptr};
            ADDR_W'(asic_pkg::CSR_TRACE_ADDR): csr_data = {{(DATA_W-TRACE_ADDR_W-1){1'b0}}, trace_read_addr};
            ADDR_W'(asic_pkg::CSR_TRACE_DATA): csr_data = trace_read_addr[0] ? trace_data[31:16] : trace_data[15:0];
            default: csr_data = (csr_addr >= 32 && csr_addr < ADDR_W'(PROFILE_END)) ?
                profiles[config_slot][(csr_addr[4:0]*16) +: 16] : 16'b0;
        endcase
        case (space)
            0: host_read = running_host ? 0 : insn;
            1: host_read = running_host || stream_busy ? 0 : ram_data;
            2: host_read = running_host ? (address == 1 ? status : 0) : csr_data;
            default: host_read = status;
        endcase
    end

    // -------------------------------------------------------------------------
    // Core execution engines: sequencer, bit engine, TX/RX streams, pin bank
    // -------------------------------------------------------------------------
    sequencer #(
        .DATA_W(DATA_W),
        .BYTE_W(BYTE_W),
        .INSN_W(INSN_W),
        .ADDR_W(ADDR_W),
        .PAGE_W(PAGE_W),
        .DMEM_ADDR_W(DMEM_ADDR_W),
        .NUM_REGS(NUM_REGS),
        .NUM_PINS(NUM_PINS),
        .STACK_DEPTH(STACK_DEPTH),
        .OP_W(OP_W),
        .FN_W(FN_W),
        .IMM_W(IMM_W),
        .MEM_OFF_W(MEM_OFF_W),
        .DELAY_W(DELAY_W),
        .WDOG_W(WDOG_W),
        .CAUSE_W(CAUSE_W),
        .MSG_W(MSG_W),
        .AGE_W(AGE_W),
        .CSR_ADDR_W(CSR_ADDR_W),
        .PROF_IDX_W($clog2(NUM_PROFILES))
    ) core (
        .resume_req, .pause_req, .step_req, .cpu_clear, .pin_clear, .fault_clear,
        .debug_index(swd_address[2 +: REG_IDX_W]), .debug_data, .pc, .paused, .stepping,
        .clk, .reset_n, .go, .stop, .entry_pc(system_reset ? 8'b0 : entry_pc),
        .cfg_code_page, .set_code_page, .cfg_next_page, .set_next_page,
        .brk_en, .brk_page, .brk_pc, .trig_mask,
        .event_mask, .side_pin, .watchdog, .msb_first,
        .insn, .ram_data, .csr_data, .samples, .rising, .falling, .owned,
        .stream_busy, .stream_done, .stream_error, .armed, .sample_ready,
        .sample_bit, .mismatch, .stuff_due, .engine_fault, .run_length,
        .running, .running_tx, .running_rx, .running_bit, .running_host, .running_trace, .running_pin,
        .late, .code_page, .next_page, .next_imem_addr, .stall_out, .brk_hit_out,
        .fault_pc, .cause, .message, .age,
        .gpio_data, .gpio_oe, .clear_rise, .clear_fall, .ram_write, .csr_write,
        .ram_addr, .bus_data, .launch, .arm, .disarm, .cell_request,
        .crc_init, .crc_bit, .clear_run, .operand_bit,
        .exec_csr_addr, .exec_is_rx, .exec_tx_slot, .exec_bit_slot
    );
    bit_engine #(
        .DATA_W(DATA_W),
        .BYTE_W(BYTE_W),
        .NUM_PINS(NUM_PINS),
        .CRC_W(CRC_W),
        .PROFILE_WORDS(PROFILE_WORDS)
    ) cells_unit (
        .freeze, .clear(bit_clear || pin_clear),
        .clk, .reset_n, .running(running_bit), .go, .cfg(bit_cfg), .samples,
        .arm, .disarm, .cell_request, .operand_bit, .crc_init, .crc_bit, .clear_run,
        .armed, .ready(sample_ready), .sample_bit, .mismatch, .stuff_due,
        .fault(engine_fault), .data(bit_data), .enables(bit_oe), .run_length, .phase,
        .crc(bit_crc)
    );
    stream_tx #(
        .DATA_W(DATA_W),
        .ADDR_W(DMEM_ADDR_W),
        .NUM_PINS(NUM_PINS),
        .CRC_W(CRC_W),
        .PROFILE_WORDS(PROFILE_WORDS)
    ) transmitter (
        .freeze, .clear(clear_tx),
        .clk, .reset_n, .running(running_tx), .go, .start(launch && !exec_is_rx),
        .cfg(tx_cfg), .ram_data, .since_eop, .ram_address(tx_addr),
        .data(tx_data), .enables(tx_oe), .busy(tx_busy), .done(tx_done),
        .error(tx_error), .crc(tx_crc)
    );
    stream_rx #(
        .DATA_W(DATA_W),
        .ADDR_W(DMEM_ADDR_W),
        .NUM_PINS(NUM_PINS),
        .CRC_W(CRC_W),
        .PROFILE_WORDS(PROFILE_WORDS)
    ) receiver (
        .freeze, .clear(clear_rx),
        .clk, .reset_n, .running(running_rx), .go, .start(launch && exec_is_rx),
        .cfg(rx_cfg), .samples, .busy(rx_busy), .done(rx_done),
        .error(rx_error), .ram_write(rx_write), .ram_address(rx_addr),
        .ram_word(rx_word), .first_word, .second_word, .length, .since_eop, .crc(rx_crc)
    );
    pin_bank #(
        .NUM_PINS(NUM_PINS)
    ) pins (
        .clk, .reset_n, .running(running_pin || paused), .clear(pin_clear), .pad_in(uio_in), .open_drain,
        .clear_rise, .clear_fall, .gpio_data, .gpio_oe, .owned,
        .engine_data(armed ? bit_data : tx_data), .engine_oe(armed ? bit_oe : tx_oe),
        .samples, .rising, .falling, .pad_out(pin_out), .pad_oe(pin_oe)
    );
endmodule

// =============================================================================
// File        : protocol_asic.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Module      : protocol_asic
// Description : Top-level Tiny Tapeout wrapper for the programmable protocol
//               emulator ASIC:
//               1. Integrates the Mode-0 SPI loader (UI4=0), SWD debug target
//                  (UI4=1), halfword debug aperture, and reset controller.
//               2. Arbitrates single-port instruction SRAM and packet SRAM
//                  between host access, sequencer fetch/LD/ST, and TX/RX DMA.
//               3. Stores four 32-word protocol configuration profile banks
//                  (CSR 0x20-0x9F) masked via profile_mask().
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
    parameter int NUM_REGS      = 16,
    parameter int NUM_PINS      = 8,
    parameter int STACK_DEPTH   = 4,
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
    parameter int NUM_PROFILES  = 4,
    parameter int PROFILE_WORDS = 32,
    parameter int CRC_W         = 32,
    parameter int SPACE_W       = 2,
    parameter int HOST_PINS_W   = 3,
    parameter int SWD_WORD_W    = 32,
    parameter int NUM_RESETS    = 5,
    parameter int DEBUG_ADDR_W  = 16,
    parameter int REGS_BASE     = 32'h0000_0100,
    parameter int PROFILE_END   = 160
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
    import asic_pkg::*;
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
    // UI4 selects the target. Keep it stable for the complete transaction.
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            mode_meta <= 0;
            debug_mode <= 0;
        end else begin
            mode_meta <= ui_in[4];
            debug_mode <= mode_meta;
        end
    end

    logic running, late, miso, host_write, ram_write, csr_write;
    logic [SPACE_W-1:0] space;
    logic [ADDR_W-1:0] address, entry_pc, next_pc, fault_pc, ram_addr;
    logic [NUM_PINS-1:0] event_mask, open_drain;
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
    logic [ADDR_W-1:0] tx_addr, rx_addr;
    logic [DATA_W-1:0] rx_word, first_word, second_word, length, since_eop;
    logic tx_busy, rx_busy, tx_done, rx_done, tx_error, rx_error, rx_write;
    logic receiving, last_stream;
    logic [$clog2(NUM_PROFILES)-1:0] slot;
    logic [PROFILE_WORDS*DATA_W-1:0] profiles [0:NUM_PROFILES-1];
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

    assign owned = (armed || tx_busy) ? profiles[slot][0 +: DATA_W][NUM_PINS-1:0] : '0;
    assign active_crc = !last_stream ? bit_crc : receiving ? rx_crc : tx_crc;
    assign stream_done = last_stream && (receiving ? rx_done : tx_done);
    assign stream_error = last_stream && (receiving ? rx_error : tx_error);
    assign stream_busy = tx_busy || rx_busy;
    assign control = host_write && space == 3;
    assign resume_req = paused && (start_req || step_req) && !cpu_clear;
    assign go = (!running && control && host_data[0]) ||
                (!running && !paused && (start_req || step_req)) ||
                (cpu_clear && start_req);
    assign freeze = paused || (running && pause_req);
    assign fetch = running || go || resume_req;
    assign clear_tx = tx_clear || pin_clear;
    assign clear_rx = rx_clear || pin_clear;
    assign stop = running && control && !host_data[0];
    assign csr_addr = running ?
        {{(ADDR_W-CSR_ADDR_W){1'b0}}, insn[CSR_ADDR_W-1:0]} :
        address;
    // Profile space starts at 0x20. Two-bit subtraction wraps slot 3 at 0x80.
    assign config_slot = csr_addr[6:5] - 2'd1;
    assign write_value = running ? bus_data : host_data;
    // A suspended stream keeps ownership until completion or explicit abort.
    assign host_config_write = host_write && space == 2 && !stream_busy && !armed;
    assign config_write = running ? csr_write : host_config_write;
    assign status = {{(DATA_W-6){1'b0}}, late, |cause, stream_error, stream_done, armed, running};

    assign uo_out = {4'b0, paused, running, |message || |cause, miso};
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
        .write_enable(swd_write), .running, .paused, .stepping, .busy(stream_busy),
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
    // Single-port instruction and packet SRAMs
    // -------------------------------------------------------------------------
    word_ram #(
        .ADDR_W(ADDR_W),
        .DATA_W(INSN_W)
    ) instruction_memory (
        .clk, .write_enable(!running && host_write && space == 0),
        .address(fetch ? next_pc : address),
        .write_data(host_data), .read_data(insn)
    );
    word_ram #(
        .ADDR_W(ADDR_W),
        .DATA_W(DATA_W)
    ) packet_memory (
        .clk, .write_enable(running ? ((rx_write && !clear_rx && !freeze) || ram_write) :
                                     host_write && space == 1 && !stream_busy),
        .address(tx_busy ? tx_addr : rx_busy ? rx_addr : running ? ram_addr : address),
        .write_data(running && rx_write ? rx_word : write_value), .read_data(ram_data)
    );

    // A launch latches its slot. Profile contents cannot change mid-transfer.
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            slot <= 0;
            receiving <= 0;
            last_stream <= 0;
            entry_pc <= 0;
            watchdog <= 0;
            open_drain <= 0;
            event_mask <= 0;
            msb_first <= 0;
        end else if (system_reset) begin
            slot <= 0;
            receiving <= 0;
            last_stream <= 0;
            entry_pc <= 0;
            watchdog <= 0;
            open_drain <= 0;
            event_mask <= 0;
            msb_first <= 0;
        end else begin
            if (launch) begin
                slot <= insn[10:9];
                receiving <= insn[11];
                last_stream <= 1;
            end else if (arm || go || cpu_clear) begin
                slot <= (go || cpu_clear) ? 0 : insn[1:0];
                last_stream <= 0;
            end
            if (config_write) begin
                case (csr_addr)
                    0: entry_pc <= write_value[7:0];
                    4: watchdog[15:0] <= write_value;
                    5: watchdog[23:16] <= write_value[7:0];
                    6: open_drain <= write_value[7:0];
                    7: msb_first <= write_value[0];
                    8: event_mask <= write_value[7:0];
                    default: ;
                endcase
            end
        end
    end

    // -------------------------------------------------------------------------
    // Protocol configuration profile banks (CSR 0x20-0x9F, 4 x 32 words)
    // -------------------------------------------------------------------------
    for (genvar bank = 0; bank < NUM_PROFILES; bank++) begin : g_profile
        for (genvar word_id = 0; word_id < PROFILE_WORDS; word_id++) begin : g_word
            localparam logic [DATA_W-1:0] MASK = profile_mask(word_id[4:0]);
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
            7: csr_data = {15'b0, msb_first};
            8: csr_data = {8'b0, event_mask};
            9: csr_data = {8'b0, rising};
            10: csr_data = {8'b0, falling};
            11: csr_data = {8'b0, message};
            12: csr_data = age;
            13: csr_data = {11'b0, ui_in[7:3]};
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
            default: csr_data = (csr_addr >= 32 && csr_addr < 160) ?
                profiles[config_slot][(csr_addr[4:0]*16) +: 16] : 16'b0;
        endcase
        case (space)
            0: host_read = running ? 0 : insn;
            1: host_read = running || stream_busy ? 0 : ram_data;
            2: host_read = running ? (address == 1 ? status : 0) : csr_data;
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
        .AGE_W(AGE_W)
    ) core (
        .resume_req, .pause_req, .step_req, .cpu_clear, .pin_clear, .fault_clear,
        .debug_index(swd_address[2 +: REG_IDX_W]), .debug_data, .pc, .paused, .stepping,
        .clk, .reset_n, .go, .stop, .entry_pc(system_reset ? 8'b0 : entry_pc),
        .event_mask, .watchdog, .msb_first,
        .insn, .ram_data, .csr_data, .samples, .rising, .falling, .owned,
        .stream_busy, .stream_done, .stream_error, .armed, .sample_ready,
        .sample_bit, .mismatch, .stuff_due, .engine_fault, .run_length,
        .running, .late, .next_pc, .fault_pc, .cause, .message, .age,
        .gpio_data, .gpio_oe, .clear_rise, .clear_fall, .ram_write, .csr_write,
        .ram_addr, .bus_data, .launch, .arm, .disarm, .cell_request,
        .crc_init, .crc_bit, .clear_run, .operand_bit
    );
    bit_engine #(
        .DATA_W(DATA_W),
        .BYTE_W(BYTE_W),
        .NUM_PINS(NUM_PINS),
        .CRC_W(CRC_W),
        .PROFILE_WORDS(PROFILE_WORDS)
    ) cells_unit (
        .freeze, .clear(bit_clear || pin_clear),
        .clk, .reset_n, .running, .go, .cfg(profiles[slot]), .samples,
        .arm, .disarm, .cell_request, .operand_bit, .crc_init, .crc_bit, .clear_run,
        .armed, .ready(sample_ready), .sample_bit, .mismatch, .stuff_due,
        .fault(engine_fault), .data(bit_data), .enables(bit_oe), .run_length, .phase,
        .crc(bit_crc)
    );
    stream_tx #(
        .DATA_W(DATA_W),
        .ADDR_W(ADDR_W),
        .NUM_PINS(NUM_PINS),
        .CRC_W(CRC_W),
        .PROFILE_WORDS(PROFILE_WORDS)
    ) transmitter (
        .freeze, .clear(clear_tx),
        .clk, .reset_n, .running, .go, .start(launch && !insn[11]),
        .cfg(profiles[slot]), .ram_data, .since_eop, .ram_address(tx_addr),
        .data(tx_data), .enables(tx_oe), .busy(tx_busy), .done(tx_done),
        .error(tx_error), .crc(tx_crc)
    );
    stream_rx #(
        .DATA_W(DATA_W),
        .ADDR_W(ADDR_W),
        .NUM_PINS(NUM_PINS),
        .CRC_W(CRC_W),
        .PROFILE_WORDS(PROFILE_WORDS)
    ) receiver (
        .freeze, .clear(clear_rx),
        .clk, .reset_n, .running, .go, .start(launch && insn[11]),
        .cfg(profiles[slot]), .samples, .busy(rx_busy), .done(rx_done),
        .error(rx_error), .ram_write(rx_write), .ram_address(rx_addr),
        .ram_word(rx_word), .first_word, .second_word, .length, .since_eop, .crc(rx_crc)
    );
    pin_bank #(
        .NUM_PINS(NUM_PINS)
    ) pins (
        .clk, .reset_n, .running(running || paused), .clear(pin_clear), .pad_in(uio_in), .open_drain,
        .clear_rise, .clear_fall, .gpio_data, .gpio_oe, .owned,
        .engine_data(armed ? bit_data : tx_data), .engine_oe(armed ? bit_oe : tx_oe),
        .samples, .rising, .falling, .pad_out(pin_out), .pad_oe(pin_oe)
    );
endmodule

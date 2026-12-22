// Tiny Tapeout digital interface. Host and program share the same register
// map. Only the selected client can write either single-port SRAM.
module protocol_asic (
    input logic clk, rst_n, ena,
    input logic [7:0] ui_in, uio_in,
    output logic [7:0] uo_out, uio_out, uio_oe
);
    logic reset_n, cpu_clear, bit_clear, tx_clear, rx_clear, pin_clear;
    logic system_reset, fault_clear, start_req, pause_req, step_req;
    logic [7:0] reset_cause, clear_history, pc;
    logic [4:0] reset_request;
    logic paused, stepping;
    logic [15:0] debug_data;
    logic swd_drive, swd_out, swd_write, mapped, writable, blocked;
    logic [15:0] swd_address, swd_wdata, swd_rdata;
    logic spi_write, dap_write;
    logic [7:0] spi_address, dap_address, pin_out, pin_oe;
    logic [1:0] spi_space, dap_space;
    logic [15:0] spi_data;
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
    logic [1:0] space;
    logic [7:0] address, entry_pc, event_mask, open_drain, next_pc;
    logic [7:0] fault_pc, cause, message, ram_addr;
    logic [15:0] host_data, host_read, insn, ram_data, csr_data, bus_data, age;
    logic [23:0] watchdog;
    logic msb_first;
    logic [7:0] samples, rising, falling, gpio_data, gpio_oe, clear_rise, clear_fall;
    logic launch, arm, disarm, cell_request, crc_init, crc_bit, clear_run, operand_bit;
    logic armed, sample_ready, sample_bit, mismatch, stuff_due, engine_fault;
    logic [7:0] run_length, bit_data, bit_oe;
    logic [15:0] phase;
    logic [31:0] bit_crc, tx_crc, rx_crc;
    logic [7:0] tx_data, tx_oe, tx_addr, rx_addr;
    logic [15:0] rx_word, first_word, second_word, length, since_eop;
    logic tx_busy, rx_busy, tx_done, rx_done, tx_error, rx_error, rx_write;
    logic receiving, last_stream;
    logic [1:0] slot;
    asic_pkg::profile_t profiles [0:3];
    wire [7:0] owned = (armed || tx_busy) ? profiles[slot][0 +: 16][7:0] : 0;
    wire [31:0] active_crc = !last_stream ? bit_crc : receiving ? rx_crc : tx_crc;
    wire stream_done = last_stream && (receiving ? rx_done : tx_done);
    wire stream_error = last_stream && (receiving ? rx_error : tx_error);
    wire stream_busy = tx_busy || rx_busy;
    wire control = host_write && space == 3;
    wire resume_req = paused && (start_req || step_req) && !cpu_clear;
    wire go = (!running && control && host_data[0]) ||
              (!running && !paused && (start_req || step_req)) ||
              (cpu_clear && start_req);
    wire freeze = paused || (running && pause_req);
    wire fetch = running || go || resume_req;
    wire clear_tx = tx_clear || pin_clear;
    wire clear_rx = rx_clear || pin_clear;
    wire stop = running && control && !host_data[0];
    wire [7:0] csr_addr = running ? insn[7:0] : address;
    // Profile space starts at 0x20. Two-bit subtraction wraps slot 3 at 0x80.
    wire [1:0] config_slot = csr_addr[6:5] - 2'd1;
    wire [15:0] write_value = running ? bus_data : host_data;
    // A suspended stream keeps ownership until completion or explicit abort.
    wire host_config_write = host_write && space == 2 && !stream_busy && !armed;
    wire config_write = running ? csr_write : host_config_write;
    wire [15:0] status = {10'b0, late, |cause, stream_error, stream_done, armed, running};

    assign uo_out = {4'b0, paused, running, |message || |cause, miso};
    assign uio_out = {debug_mode ? swd_out : pin_out[7], pin_out[6:0]};
    assign uio_oe = {debug_mode ? swd_drive : pin_oe[7], pin_oe[6:0]};
    assign space = debug_mode ? dap_space : spi_space;
    assign address = debug_mode ? dap_address : spi_address;
    assign host_data = debug_mode ? swd_wdata : spi_data;
    assign host_write = debug_mode ? dap_write : spi_write;

    host_port loader (
        .clk, .reset_n, .host_pins(debug_mode ? 3'b100 : ui_in[2:0]),
        .read_data(host_read), .miso, .write_strobe(spi_write),
        .space(spi_space), .address(spi_address), .write_data(spi_data)
    );
    swd_target target (
        .clk, .reset_n, .selected(debug_mode), .swclk(ui_in[3]), .swdio(uio_in[7]),
        .drive(swd_drive), .value(swd_out), .address(swd_address), .write_data(swd_wdata),
        .write_enable(swd_write), .read_data(swd_rdata), .mapped, .writable, .blocked
    );
    debug_control debug_regs (
        .address(swd_address), .write_data(swd_wdata[7:0]), .host_read, .reg_data(debug_data),
        .write_enable(swd_write), .running, .paused, .stepping, .busy(stream_busy),
        .armed, .stream_error, .pc, .entry_pc, .cause, .fault_pc, .reset_cause,
        .read_data(swd_rdata), .mapped, .writable, .blocked,
        .host_space(dap_space), .host_address(dap_address), .host_write(dap_write),
        .start_req, .pause_req, .step_req, .fault_clear, .reset_request,
        .system_reset, .clear_history
    );
    reset_controller resets (
        .clk, .rst_n, .ena, .system_reset, .reset_request, .clear_history,
        .reset_n, .cpu_clear, .bit_clear, .tx_clear, .rx_clear, .pin_clear, .reset_cause
    );

    word_ram instruction_memory (
        .clk, .write_enable(!running && host_write && space == 0),
        .address(fetch ? next_pc : address),
        .write_data(host_data), .read_data(insn)
    );
    word_ram packet_memory (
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

    for (genvar bank = 0; bank < 4; bank++) begin : g_profile
        for (genvar word_id = 0; word_id < 32; word_id++) begin : g_word
            localparam logic [15:0] MASK = asic_pkg::profile_mask(word_id);
            localparam logic [7:0] ADDR = 32 + bank*32 + word_id;
            always_ff @(posedge clk or negedge reset_n) begin
                if (!reset_n) profiles[bank][(word_id*16) +: 16] <= 0;
                else if (system_reset) profiles[bank][(word_id*16) +: 16] <= 0;
                else if (config_write && csr_addr == ADDR)
                    profiles[bank][(word_id*16) +: 16] <= write_value & MASK;
            end
        end
    end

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

    sequencer core (
        .resume_req, .pause_req, .step_req, .cpu_clear, .pin_clear, .fault_clear,
        .debug_index(swd_address[4:2]), .debug_data, .pc, .paused, .stepping,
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
    bit_engine cells_unit (
        .freeze, .clear(bit_clear || pin_clear),
        .clk, .reset_n, .running, .go, .cfg(profiles[slot]), .samples,
        .arm, .disarm, .cell_request, .operand_bit, .crc_init, .crc_bit, .clear_run,
        .armed, .ready(sample_ready), .sample_bit, .mismatch, .stuff_due,
        .fault(engine_fault), .data(bit_data), .enables(bit_oe), .run_length, .phase,
        .crc(bit_crc)
    );
    stream_tx transmitter (
        .freeze, .clear(clear_tx),
        .clk, .reset_n, .running, .go, .start(launch && !insn[11]),
        .cfg(profiles[slot]), .ram_data, .since_eop, .ram_address(tx_addr),
        .data(tx_data), .enables(tx_oe), .busy(tx_busy), .done(tx_done),
        .error(tx_error), .crc(tx_crc)
    );
    stream_rx receiver (
        .freeze, .clear(clear_rx),
        .clk, .reset_n, .running, .go, .start(launch && insn[11]),
        .cfg(profiles[slot]), .samples, .busy(rx_busy), .done(rx_done),
        .error(rx_error), .ram_write(rx_write), .ram_address(rx_addr),
        .ram_word(rx_word), .first_word, .second_word, .length, .since_eop, .crc(rx_crc)
    );
    pin_bank pins (
        .clk, .reset_n, .running(running || paused), .clear(pin_clear), .pad_in(uio_in), .open_drain,
        .clear_rise, .clear_fall, .gpio_data, .gpio_oe, .owned,
        .engine_data(armed ? bit_data : tx_data), .engine_oe(armed ? bit_oe : tx_oe),
        .samples, .rising, .falling, .pad_out(pin_out), .pad_oe(pin_oe)
    );
endmodule

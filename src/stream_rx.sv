// =============================================================================
// File        : stream_rx.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Module      : stream_rx
// Description : Autonomous pin-to-RAM deserializer for packet-oriented links:
//               1. Supports NRZ, NRZI, and Manchester decoding with bounded
//                  one-clock-per-cell phase tracking on incoming transitions.
//               2. Waits for the configured trigger (immediate, falling edge,
//                  or valid pin) and optional delimiter prefix before locking.
//               3. Strips stuffed bits, verifies running CRC via crc_step()
//                  against the expected residue, and flags coding/length errors.
//               4. Packs decoded logical bits into 16-bit words in packet RAM
//                  and optionally checks USB-style SE0/J end-of-packet symbols.
// Clock/Reset : clk, active-low async reset_n; synchronous clear/freeze.
// =============================================================================
module stream_rx #(
    parameter int DATA_W        = 16,
    parameter int ADDR_W        = 10,
    parameter int NUM_PINS      = 8,
    parameter int CRC_W         = 32,
    parameter int PROFILE_WORDS = 32
) (
    input  logic                            clk,
    input  logic                            reset_n,
    input  logic                            running,
    input  logic                            go,
    input  logic                            start,
    input  logic                            freeze,
    input  logic                            clear,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [PROFILE_WORDS*DATA_W-1:0] cfg,
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic [NUM_PINS-1:0]             samples,
    output logic                            busy,
    output logic                            done,
    output logic                            error,
    output logic                            ram_write,
    output logic [ADDR_W-1:0]               ram_address,
    output logic [DATA_W-1:0]               ram_word,
    output logic [DATA_W-1:0]               first_word,
    output logic [DATA_W-1:0]               second_word,
    output logic [DATA_W-1:0]               length,
    output logic [DATA_W-1:0]               since_eop,
    output logic [CRC_W-1:0]                crc
);
    asic_pkg::rx_state_t state;
    logic [15:0] phase, index, shift_word, elapsed_cells, period;
    logic [14:0] history;
    logic [7:0] count;
    logic [4:0] history_count;
    logic previous, prior_level, first_half, last_bit, pending, locked;
    logic [1:0] coding;
    logic line;
    logic partner;
    logic valid_in;
    logic trigger;
    logic [15:0] midpoint;
    logic [15:0] quarter;
    logic sample_now;
    logic decoded;
    logic [7:0] next_count;
    logic [15:0] next_history;
    logic [3:0] position;
    logic [5:0] width;
    logic [31:0] next_crc;
    logic [DATA_W:0] end_address;
    logic invalid;
    logic [15:0] assembled;

    assign coding = cfg[(asic_pkg::PROF_CODE*DATA_W) +: 2];
    assign line = samples[cfg[(asic_pkg::PROF_PINS*DATA_W) + 4 +: 3]];
    assign partner = samples[cfg[(asic_pkg::PROF_PINS*DATA_W) + 4 +: 3] ^ 3'd1];
    assign valid_in = samples[cfg[(asic_pkg::PROF_PINS*DATA_W) + 8 +: 3]];
    assign trigger = cfg[(asic_pkg::PROF_TRIGGER*DATA_W) +: 16] == 0 || (cfg[(asic_pkg::PROF_TRIGGER*DATA_W) +: 16] == 1 && previous && !line) ||
                     (cfg[(asic_pkg::PROF_TRIGGER*DATA_W) +: 16] == 2 && valid_in);
    assign midpoint = cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16] >> 1;
    assign quarter = cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16] >> 2;
    assign sample_now = phase == (coding == 2 ? midpoint + quarter : cfg[(asic_pkg::PROF_SAMPLE*DATA_W) +: 16]);
    assign decoded = coding == 1 ? line == prior_level : line;
    assign next_count = decoded == last_bit ? count + 1'b1 : 8'd1;
    assign next_history = {decoded, history};
    assign position = cfg[asic_pkg::PROF_ORDER*DATA_W] ? ~index[3:0] : index[3:0];
    assign width = cfg[(asic_pkg::PROF_CRC*DATA_W) +: 6];
    assign next_crc = asic_pkg::crc_step(crc, {cfg[(asic_pkg::PROF_POLY_HI*DATA_W) +: 16], cfg[(asic_pkg::PROF_POLY_LO*DATA_W) +: 16]}, width, cfg[(asic_pkg::PROF_CRC*DATA_W) + 6], decoded);
    assign end_address = {{(DATA_W+1-ADDR_W-4){1'b0}}, cfg[(asic_pkg::PROF_BASE*DATA_W) +: ADDR_W], 4'b0} +
                         {1'b0, cfg[(asic_pkg::PROF_SIZE*DATA_W) +: 16]};
    assign invalid = cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16] < 4 || cfg[(asic_pkg::PROF_SIZE*DATA_W) +: 16] == 0 ||
                     end_address > (DATA_W+1)'(1 << (ADDR_W + 4)) ||
                     cfg[(asic_pkg::PROF_SAMPLE*DATA_W) +: 16] >= cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16] ||
                     (coding != 2 && cfg[(asic_pkg::PROF_SAMPLE*DATA_W) +: 16] == 0) ||
                     (coding == 2 && cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16] == 4 && cfg[(asic_pkg::PROF_CORRECT*DATA_W) +: 16] != 0) ||
                     (cfg[asic_pkg::PROF_TAIL*DATA_W] && cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16] >= 16'd32768) ||
                     (cfg[(asic_pkg::PROF_CORRECT*DATA_W) +: 16] != 0 && cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16] == 16'hffff) ||
                     cfg[(asic_pkg::PROF_STUFF*DATA_W) +: 8] == 8'd1 ||
                     coding == 3 || cfg[(asic_pkg::PROF_PREFIX*DATA_W) +: 16] > 16 ||
                     (cfg[asic_pkg::PROF_CHECK*DATA_W] && (width == 0 || width > 32));
    assign busy = state != asic_pkg::RX_IDLE;
    assign length = (index + 7) >> 3;

    always_comb begin
        assembled = shift_word;
        assembled[position] = decoded;
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state <= asic_pkg::RX_IDLE;
            previous <= 1;
            done <= 0;
            error <= 0;
            ram_write <= 0;
            ram_address <= 0;
            ram_word <= 0;
            first_word <= 0;
            second_word <= 0;
            phase <= 0;
            index <= 0;
            shift_word <= 0;
            history <= 0;
            elapsed_cells <= 0;
            period <= 0;
            count <= 0;
            history_count <= 0;
            prior_level <= 1;
            first_half <= 0;
            last_bit <= 0;
            pending <= 0;
            locked <= 0;
            crc <= 0;
            since_eop <= '1;
        end else if (clear) begin
            // Abort a live request with completion so JOIN can make progress.
            state <= asic_pkg::RX_IDLE;
            done <= !go && (busy || start);
            error <= !go && (busy || start);
            crc <= 0;
            ram_write <= 0;
            index <= 0;
            first_word <= 0;
            second_word <= 0;
            since_eop <= '1;
        end else if (freeze && !go) begin
            // Hold phase and shift state through a debug step boundary.
        end else begin
            previous <= line;
            ram_write <= 0;
            if (since_eop != '1) since_eop <= since_eop + 1'b1;
            if (!running || go) begin
                state <= asic_pkg::RX_IDLE;
                if (go) begin
                    done <= 0;
                    error <= 0;
                    since_eop <= '1;
                    index <= 0;
                    first_word <= 0;
                    second_word <= 0;
                end
            end else if (start) begin
                state <= asic_pkg::RX_ARM_RX;
                done <= 0;
                error <= 0;
                prior_level <= 1;
                pending <= 0;
                index <= 0;
                count <= 0;
                history <= 0;
                history_count <= 0;
                shift_word <= 0;
                elapsed_cells <= 0;
                first_word <= 0;
                second_word <= 0;
            end else if (state == asic_pkg::RX_ARM_RX) begin
                locked <= cfg[(asic_pkg::PROF_PREFIX*DATA_W) +: 16] == 0;
                crc <= {cfg[(asic_pkg::PROF_SEED_HI*DATA_W) +: 16], cfg[(asic_pkg::PROF_SEED_LO*DATA_W) +: 16]};
                if (invalid) begin
                    state <= asic_pkg::RX_IDLE;
                    done <= 1;
                    error <= 1;
                end else if (trigger) begin
                    state <= asic_pkg::RX_RECEIVE;
                    phase <= 1;
                    period <= cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16];
                end
            end else if (state == asic_pkg::RX_RECEIVE) begin
                phase <= phase + 1'b1;
                // Bound correction to one clock per cell. Manchester tracks
                // mandatory midpoints, NRZI tracks data transitions.
                if (cfg[(asic_pkg::PROF_CORRECT*DATA_W) +: 16] != 0 && line != previous) begin
                    if (coding == 2) begin
                        if (phase == midpoint - 1'b1) period <= cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16] - 1'b1;
                        if (phase == midpoint + 1'b1) period <= cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16] + 1'b1;
                    end else if (phase == 1) period <= cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16] + 1'b1;
                end
                if (phase + 1'b1 >= period) begin
                    phase <= (coding == 1 && cfg[(asic_pkg::PROF_CORRECT*DATA_W) +: 16] != 0 && line != previous) ? 1 : 0;
                    period <= cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16];
                    elapsed_cells <= elapsed_cells + 1'b1;
                    if (index == cfg[(asic_pkg::PROF_SIZE*DATA_W) +: 16] && !pending) begin
                        if (cfg[asic_pkg::PROF_TAIL*DATA_W]) state <= asic_pkg::RX_END_ZERO;
                        else begin
                            state <= asic_pkg::RX_IDLE;
                            done <= 1;
                            since_eop <= 0;
                        end
                    end else if (cfg[(asic_pkg::PROF_LIMIT*DATA_W) +: 16] != 0 && elapsed_cells + 1'b1 >= cfg[(asic_pkg::PROF_LIMIT*DATA_W) +: 16]) begin
                        error <= 1;
                        done <= 1;
                        state <= asic_pkg::RX_IDLE;
                    end
                end
                if (phase == quarter) first_half <= line;
                if (sample_now && (index < cfg[(asic_pkg::PROF_SIZE*DATA_W) +: 16] || pending)) begin
                    if ((coding == 2 && first_half == line) ||
                        (cfg[(asic_pkg::PROF_CODE*DATA_W) + 2] && line == partner))
                        error <= 1;
                    prior_level <= line;
                    last_bit <= decoded;
                    count <= next_count;
                    pending <= cfg[(asic_pkg::PROF_STUFF*DATA_W) +: 8] != 0 && next_count == cfg[(asic_pkg::PROF_STUFF*DATA_W) +: 8] &&
                               (cfg[(asic_pkg::PROF_STUFF*DATA_W) + 8] || decoded);
                    if (pending) begin
                        if (decoded == last_bit) error <= 1;
                    end else if (!locked) begin
                        // Delimiters are aligned to the top of the history word.
                        history <= next_history[15:1];
                        if (history_count < 16) history_count <= history_count + 1'b1;
                        if ({11'b0, history_count} + 1 >= cfg[(asic_pkg::PROF_PREFIX*DATA_W) +: 16] &&
                            (next_history >> (16 - cfg[(asic_pkg::PROF_PREFIX*DATA_W) +: 16])) == cfg[(asic_pkg::PROF_DELIMITER*DATA_W) +: 16])
                            locked <= 1;
                    end else if (index < cfg[(asic_pkg::PROF_SIZE*DATA_W) +: 16]) begin
                        index <= index + 1'b1;
                        shift_word <= assembled;
                        if (index < 16) first_word <= assembled;
                        else if (index < 32) second_word <= assembled;
                        if (&index[3:0] || index + 1'b1 == cfg[(asic_pkg::PROF_SIZE*DATA_W) +: 16]) begin
                            ram_word <= assembled;
                            ram_address <= cfg[(asic_pkg::PROF_BASE*DATA_W) +: ADDR_W] +
                                           index[ADDR_W+3:4];
                            ram_write <= 1;
                            shift_word <= 0;
                        end
                        if (cfg[asic_pkg::PROF_CHECK*DATA_W] && index >= cfg[(asic_pkg::PROF_SKIP*DATA_W) +: 16]) begin
                            crc <= next_crc;
                            if (index + 1'b1 == cfg[(asic_pkg::PROF_SIZE*DATA_W) +: 16] && next_crc != {cfg[(asic_pkg::PROF_RESIDUE_HI*DATA_W) +: 16], cfg[(asic_pkg::PROF_RESIDUE_LO*DATA_W) +: 16]})
                                error <= 1;
                        end
                    end
                end
            end else if (state == asic_pkg::RX_END_ZERO) begin
                // USB-style SE0 for two cells followed by one idle J cell.
                phase <= phase + 1'b1;
                if (phase == midpoint || phase == cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16] + midpoint)
                    if (line || partner) error <= 1;
                if (phase + 1'b1 == cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16] * 2) begin
                    phase <= 0;
                    since_eop <= 0;
                    state <= asic_pkg::RX_END_J;
                end
            end else if (state == asic_pkg::RX_END_J) begin
                phase <= phase + 1'b1;
                if (phase == midpoint && (!line || partner)) error <= 1;
                if (phase + 1'b1 == cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16]) begin
                    state <= asic_pkg::RX_IDLE;
                    done <= 1;
                end
            end
        end
    end
endmodule

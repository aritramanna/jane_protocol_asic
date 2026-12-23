// Synchronous digital receiver. For Manchester the two half-cell samples
// must disagree. NRZI keeps the last line level across stuffed bits.
// Length and prefix counts are logical bits, excluding an optional delimiter.
module stream_rx (
    input logic clk, reset_n, running, go, start, freeze, clear,
    /* verilator lint_off UNUSEDSIGNAL */
    input asic_pkg::profile_t cfg,
    /* verilator lint_on UNUSEDSIGNAL */
    input logic [7:0] samples,
    output logic busy, done, error, ram_write,
    output logic [7:0] ram_address,
    output logic [15:0] ram_word, first_word, second_word, length, since_eop,
    output logic [31:0] crc
);
    typedef enum logic [2:0] {IDLE, ARM_RX, RECEIVE, END_ZERO, END_J} state_t;
    state_t state;
    logic [15:0] phase, index, shift_word, elapsed_cells, period;
    logic [14:0] history;
    logic [7:0] count;
    logic [4:0] history_count;
    logic previous, prior_level, first_half, last_bit, pending, locked;
    wire [1:0] coding = cfg[(2*16) +: 16][1:0];
    wire line = samples[cfg[(1*16) +: 16][6:4]];
    wire partner = samples[cfg[(1*16) +: 16][6:4] ^ 3'd1];
    wire valid_in = samples[cfg[(1*16) +: 16][10:8]];
    wire trigger = cfg[(24*16) +: 16] == 0 || (cfg[(24*16) +: 16] == 1 && previous && !line) ||
                   (cfg[(24*16) +: 16] == 2 && valid_in);
    wire [15:0] midpoint = cfg[(4*16) +: 16] >> 1;
    wire [15:0] quarter = cfg[(4*16) +: 16] >> 2;
    wire sample_now = phase == (coding == 2 ? midpoint + quarter : cfg[(5*16) +: 16]);
    wire decoded = coding == 1 ? line == prior_level : line;
    wire [7:0] next_count = decoded == last_bit ? count + 1'b1 : 8'd1;
    wire [15:0] next_history = {decoded, history};
    wire [3:0] position = cfg[(3*16) +: 16][0] ? ~index[3:0] : index[3:0];
    wire [5:0] width = cfg[(12*16) +: 16][5:0];
    wire [31:0] next_crc = asic_pkg::crc_step(crc, {cfg[(14*16) +: 16], cfg[(13*16) +: 16]}, width, cfg[(12*16) +: 16][6], decoded);
    wire [16:0] end_address = {5'b0, cfg[(8*16) +: 16][7:0], 4'b0} + {1'b0, cfg[(9*16) +: 16]};
    wire invalid = cfg[(4*16) +: 16] < 4 || cfg[(9*16) +: 16] == 0 || end_address > 4096 ||
                   cfg[(5*16) +: 16] >= cfg[(4*16) +: 16] || coding == 3 || cfg[(23*16) +: 16] > 16 ||
                   (cfg[(19*16) +: 16][0] && (width == 0 || width > 32));
    logic [15:0] assembled;
    always_comb begin
        assembled = shift_word;
        assembled[position] = decoded;
    end

    assign busy = state != IDLE;
    assign length = (index + 7) >> 3;

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state <= IDLE;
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
            state <= IDLE;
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
                state <= IDLE;
                if (go) begin
                    done <= 0;
                    error <= 0;
                    since_eop <= '1;
                    index <= 0;
                end
            end else if (start) begin
                state <= ARM_RX;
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
            end else if (state == ARM_RX) begin
                locked <= cfg[(23*16) +: 16] == 0;
                crc <= {cfg[(16*16) +: 16], cfg[(15*16) +: 16]};
                if (invalid) begin
                    state <= IDLE;
                    done <= 1;
                    error <= 1;
                end else if (trigger) begin
                    state <= RECEIVE;
                    phase <= 1;
                    period <= cfg[(4*16) +: 16];
                end
            end else if (state == RECEIVE) begin
                phase <= phase + 1'b1;
                // Bound correction to one clock per cell. Manchester tracks
                // mandatory midpoints, NRZI tracks data transitions.
                if (cfg[(6*16) +: 16] != 0 && line != previous) begin
                    if (coding == 2) begin
                        if (phase == midpoint - 1'b1) period <= cfg[(4*16) +: 16] - 1'b1;
                        if (phase == midpoint + 1'b1) period <= cfg[(4*16) +: 16] + 1'b1;
                    end else if (phase == 1) period <= cfg[(4*16) +: 16] + 1'b1;
                end
                if (phase + 1'b1 >= period) begin
                    phase <= (coding == 1 && cfg[(6*16) +: 16] != 0 && line != previous) ? 1 : 0;
                    period <= cfg[(4*16) +: 16];
                    elapsed_cells <= elapsed_cells + 1'b1;
                    if (index == cfg[(9*16) +: 16] && !pending) begin
                        if (cfg[(25*16) +: 16][0]) state <= END_ZERO;
                        else begin
                            state <= IDLE;
                            done <= 1;
                            since_eop <= 0;
                        end
                    end else if (cfg[(31*16) +: 16] != 0 && elapsed_cells + 1'b1 >= cfg[(31*16) +: 16]) begin
                        error <= 1;
                        done <= 1;
                        state <= IDLE;
                    end
                end
                if (phase == quarter) first_half <= line;
                if (sample_now) begin
                    if ((coding == 2 && first_half == line) ||
                        (cfg[(2*16) +: 16][2] && line == partner))
                        error <= 1;
                    prior_level <= line;
                    last_bit <= decoded;
                    count <= next_count;
                    pending <= cfg[(11*16) +: 16][7:0] != 0 && next_count == cfg[(11*16) +: 16][7:0] &&
                               (cfg[(11*16) +: 16][8] || decoded);
                    if (pending) begin
                        if (decoded == last_bit) error <= 1;
                    end else if (!locked) begin
                        // Delimiters are aligned to the top of the history word.
                        history <= next_history[15:1];
                        if (history_count < 16) history_count <= history_count + 1'b1;
                        if ({11'b0, history_count} + 1 >= cfg[(23*16) +: 16] &&
                            (next_history >> (16 - cfg[(23*16) +: 16])) == cfg[(22*16) +: 16])
                            locked <= 1;
                    end else if (index < cfg[(9*16) +: 16]) begin
                        index <= index + 1'b1;
                        shift_word <= assembled;
                        if (index < 16) first_word <= assembled;
                        else if (index < 32) second_word <= assembled;
                        if (&index[3:0] || index + 1'b1 == cfg[(9*16) +: 16]) begin
                            ram_word <= assembled;
                            ram_address <= cfg[(8*16) +: 16][7:0] + index[11:4];
                            ram_write <= 1;
                            shift_word <= 0;
                        end
                        if (cfg[(19*16) +: 16][0] && index >= cfg[(10*16) +: 16]) begin
                            crc <= next_crc;
                            if (index + 1'b1 == cfg[(9*16) +: 16] && next_crc != {cfg[(21*16) +: 16], cfg[(20*16) +: 16]})
                                error <= 1;
                        end
                    end
                end
            end else if (state == END_ZERO) begin
                // USB-style SE0 for two cells followed by one idle J cell.
                phase <= phase + 1'b1;
                if (phase == midpoint || phase == cfg[(4*16) +: 16] + midpoint)
                    if (line || partner) error <= 1;
                if (phase + 1'b1 == cfg[(4*16) +: 16] * 2) begin
                    phase <= 0;
                    since_eop <= 0;
                    state <= END_J;
                end
            end else if (state == END_J) begin
                phase <= phase + 1'b1;
                if (phase == midpoint && (!line || partner)) error <= 1;
                if (phase + 1'b1 == cfg[(4*16) +: 16]) begin
                    state <= IDLE;
                    done <= 1;
                end
            end
        end
    end
endmodule

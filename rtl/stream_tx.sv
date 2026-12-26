// =============================================================================
// File        : stream_tx.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Module      : stream_tx
// Description : Autonomous RAM-to-pin serializer for packet-oriented links:
//               1. Supports NRZ, NRZI, and Manchester line codings as well as
//                  LSB-first or MSB-first bit ordering and differential pairs.
//               2. Reads payload words directly from synchronous packet RAM;
//                  advances the RAM pointer only on logical (non-stuffed) bits.
//               3. Optionally inserts stuffed bits after N matching physical
//                  bits and appends a running CRC (via crc_step) plus XOR mask.
//               4. Drives up to two programmable tail symbols (e.g., USB SE0
//                  followed by J) and enforces optional inter-packet launch gap.
// Clock/Reset : clk, active-low async reset_n; synchronous clear/freeze.
// =============================================================================
module stream_tx #(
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
    input  logic [DATA_W-1:0]               ram_data,
    input  logic [DATA_W-1:0]               since_eop,
    output logic [ADDR_W-1:0]               ram_address,
    output logic [NUM_PINS-1:0]             data,
    output logic [NUM_PINS-1:0]             enables,
    output logic                            busy,
    output logic                            done,
    output logic                            error,
    output logic [CRC_W-1:0]                crc
);
    import asic_pkg::*;
    tx_state_t state;
    logic [15:0] index, phase;
    logic [5:0] check_index;
    logic [7:0] count;
    logic valid_bit, last_bit, pending, level, final_cell;
    logic [1:0] coding;
    logic [5:0] width;
    logic reflected;
    logic append_crc;
    logic [31:0] check_word;
    logic [4:0] check_pos;
    logic payload;
    logic [3:0] bit_pos;
    logic logical_bit;
    logic physical_bit;
    logic [7:0] next_count;
    logic insert;
    logic last_logical;
    logic [7:0] primary;
    logic [7:0] partner;
    logic [7:0] pair_mask;
    logic [7:0] sideband;
    logic [7:0] symbol;
    logic [DATA_W:0] end_address;
    logic invalid;

    assign coding = cfg[(PROF_CODE*DATA_W) +: 2];
    assign width = cfg[(PROF_CRC*DATA_W) +: 6];
    assign reflected = cfg[(PROF_CRC*DATA_W) + 6];
    assign append_crc = cfg[PROF_CHECK*DATA_W];
    assign check_word = crc ^ {cfg[(PROF_XOR_HI*DATA_W) +: 16], cfg[(PROF_XOR_LO*DATA_W) +: 16]};
    assign check_pos = reflected ? check_index[4:0] :
                       width[4:0] - 1'b1 - check_index[4:0];
    assign payload = index < cfg[(PROF_SIZE*DATA_W) +: 16];
    assign bit_pos = cfg[PROF_ORDER*DATA_W] ? ~index[3:0] : index[3:0];
    assign logical_bit = payload ? ram_data[bit_pos] : check_word[check_pos];
    assign physical_bit = pending ? !last_bit : logical_bit;
    assign next_count = (physical_bit == last_bit) ? count + 1'b1 : 8'd1;
    assign insert = cfg[(PROF_STUFF*DATA_W) +: 8] != 0 && next_count == cfg[(PROF_STUFF*DATA_W) +: 8] &&
                    (cfg[(PROF_STUFF*DATA_W) + 8] || physical_bit);
    assign last_logical = payload ? (index + 1'b1 == cfg[(PROF_SIZE*DATA_W) +: 16] && !append_crc) :
                          check_index + 1'b1 == width;
    assign primary = 8'd1 << cfg[(PROF_PINS*DATA_W) +: 3];
    assign partner = 8'd1 << (cfg[(PROF_PINS*DATA_W) +: 3] ^ 3'd1);
    assign pair_mask = cfg[(PROF_CODE*DATA_W) + 2] ? primary | partner : primary;
    assign sideband = cfg[(PROF_MASK*DATA_W) +: 8] & ~pair_mask;
    assign symbol = level ? primary : (partner & pair_mask);
    assign end_address = {{(DATA_W+1-ADDR_W-4){1'b0}}, cfg[(PROF_BASE*DATA_W) +: ADDR_W], 4'b0} +
                         {1'b0, cfg[(PROF_SIZE*DATA_W) +: 16]};
    assign invalid = cfg[(PROF_PERIOD*DATA_W) +: 16] < 4 || cfg[(PROF_SIZE*DATA_W) +: 16] == 0 ||
                     end_address > (DATA_W+1)'(1 << (ADDR_W + 4)) ||
                     cfg[(PROF_STUFF*DATA_W) +: 8] == 8'd1 ||
                     (append_crc && (width == 0 || width > 32)) || coding == 3;
    assign busy = state != TX_IDLE;
    assign ram_address = cfg[(PROF_BASE*DATA_W) +: ADDR_W] +
                         index[ADDR_W+3:4];
    always_comb begin
        enables = 0;
        data = 0;
        case (state)
            TX_SEND: begin
                enables = valid_bit ? cfg[(PROF_MASK*DATA_W) +: 8] : 0;
                data = symbol | sideband;
            end
            TX_TAIL_A, TX_TAIL_B: begin
                enables = cfg[(PROF_MASK*DATA_W) +: 8];
                data = state == TX_TAIL_A ? cfg[(PROF_TAIL_A*DATA_W) +: 8] : cfg[(PROF_TAIL_B*DATA_W) +: 8];
            end
            default: ;
        endcase
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state <= TX_IDLE;
            done <= 0;
            error <= 0;
            index <= 0;
            check_index <= 0;
            phase <= 0;
            count <= 0;
            last_bit <= 0;
            pending <= 0;
            level <= 1;
            final_cell <= 0;
            valid_bit <= 0;
            crc <= 0;
        end else if (clear) begin
            // Abort a live request with completion so JOIN can make progress.
            state <= TX_IDLE;
            done <= !go && (busy || start);
            error <= !go && (busy || start);
            crc <= 0;
        end else if (freeze && !go) begin
            // Hold phase and shift state through a debug step boundary.
        end else if (!running || go) begin
            state <= TX_IDLE;
            if (go) begin
                done <= 0;
                error <= 0;
            end
        end else if (start) begin
            state <= TX_PRIME;
            done <= 0;
            error <= 0;
            index <= 0;
            check_index <= 0;
            phase <= 0;
            count <= 0;
            last_bit <= 0;
            pending <= 0;
            level <= 1;
            final_cell <= 0;
            valid_bit <= 0;
        end else if (state == TX_PRIME) begin
            // Profile selection and the first synchronous RAM read settle here.
            crc <= {cfg[(PROF_SEED_HI*DATA_W) +: 16], cfg[(PROF_SEED_LO*DATA_W) +: 16]};
            if (invalid || (cfg[(PROF_LAUNCH*DATA_W) +: 16] != 0 && (since_eop + 16'd1 >= cfg[(PROF_LAUNCH*DATA_W) +: 16] || since_eop == 16'hffff))) begin
                error <= 1;
                done <= 1;
                state <= TX_IDLE;
            end else if (phase == 0) begin
                phase <= 1;
            end else if (cfg[(PROF_LAUNCH*DATA_W) +: 16] == 0 || since_eop + 16'd2 == cfg[(PROF_LAUNCH*DATA_W) +: 16]) begin
                phase <= cfg[(PROF_PERIOD*DATA_W) +: 16] - 1'b1;
                state <= TX_SEND;
                // Suppress output until the first physical bit is loaded.
            end
        end else if (state == TX_SEND) begin
            phase <= phase + 1'b1;
            if (coding == 2 && phase + 1'b1 == (cfg[(PROF_PERIOD*DATA_W) +: 16] >> 1))
                level <= !level;
            if (phase + 1'b1 == cfg[(PROF_PERIOD*DATA_W) +: 16]) begin
                phase <= 0;
                if (final_cell && !pending) begin
                    if (cfg[(PROF_TAIL_A_TIME*DATA_W) +: 16] != 0) state <= TX_TAIL_A;
                    else begin
                        state <= TX_IDLE;
                        done <= 1;
                    end
                end else begin
                    case (coding)
                        1: level <= physical_bit ? level : !level;
                        2: level <= !physical_bit;
                        default: level <= physical_bit;
                    endcase
                    valid_bit <= 1;
                    pending <= insert;
                    last_bit <= physical_bit;
                    count <= next_count;
                    if (!pending) begin
                        final_cell <= last_logical;
                        if (payload) begin
                            index <= index + 1'b1;
                            if (append_crc && index >= cfg[(PROF_SKIP*DATA_W) +: 16])
                                crc <= crc_step(crc, {cfg[(PROF_POLY_HI*DATA_W) +: 16], cfg[(PROF_POLY_LO*DATA_W) +: 16]}, width,
                                                reflected, physical_bit);
                        end else check_index <= check_index + 1'b1;
                    end
                end
            end
        end else if (state == TX_TAIL_A || state == TX_TAIL_B) begin
            phase <= phase + 1'b1;
            if (phase + 1'b1 == (state == TX_TAIL_A ? cfg[(PROF_TAIL_A_TIME*DATA_W) +: 16] : cfg[(PROF_TAIL_B_TIME*DATA_W) +: 16])) begin
                phase <= 0;
                if (state == TX_TAIL_A && cfg[(PROF_TAIL_B_TIME*DATA_W) +: 16] != 0) state <= TX_TAIL_B;
                else begin
                    state <= TX_IDLE;
                    done <= 1;
                end
            end
        end
    end
endmodule

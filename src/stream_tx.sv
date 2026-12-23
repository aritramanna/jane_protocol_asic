// Serializer. A logical bit advances the RAM pointer and, when enabled,
// the CRC. A stuffed physical bit advances only the wire and run history.
module stream_tx (
    input logic clk, reset_n, running, go, start, freeze, clear,
    /* verilator lint_off UNUSEDSIGNAL */
    input asic_pkg::profile_t cfg,
    /* verilator lint_on UNUSEDSIGNAL */
    input logic [15:0] ram_data, since_eop,
    output logic [7:0] ram_address, data, enables,
    output logic busy, done, error,
    output logic [31:0] crc
);
    typedef enum logic [2:0] {IDLE, PRIME, SEND, TAIL_A, TAIL_B} state_t;
    state_t state;
    logic [15:0] index, phase;
    logic [5:0] check_index;
    logic [7:0] count;
    logic valid_bit, last_bit, pending, level, final_cell;
    wire [1:0] coding = cfg[(2*16) +: 16][1:0];
    wire [5:0] width = cfg[(12*16) +: 16][5:0];
    wire reflected = cfg[(12*16) +: 16][6];
    wire append_crc = cfg[(19*16) +: 16][0];
    wire [31:0] check_word = crc ^ {cfg[(18*16) +: 16], cfg[(17*16) +: 16]};
    wire [4:0] check_pos = reflected ? check_index[4:0] :
                           width[4:0] - 1'b1 - check_index[4:0];
    wire payload = index < cfg[(9*16) +: 16];
    wire [3:0] bit_pos = cfg[(3*16) +: 16][0] ? ~index[3:0] : index[3:0];
    wire logical_bit = payload ? ram_data[bit_pos] : check_word[check_pos];
    wire physical_bit = pending ? !last_bit : logical_bit;
    wire [7:0] next_count = (physical_bit == last_bit) ? count + 1'b1 : 8'd1;
    wire insert = cfg[(11*16) +: 16][7:0] != 0 && next_count == cfg[(11*16) +: 16][7:0] &&
                  (cfg[(11*16) +: 16][8] || physical_bit);
    wire last_logical = payload ? (index + 1'b1 == cfg[(9*16) +: 16] && !append_crc) :
                                   check_index + 1'b1 == width;
    wire [7:0] primary = 8'd1 << cfg[(1*16) +: 16][2:0];
    wire [7:0] partner = 8'd1 << (cfg[(1*16) +: 16][2:0] ^ 3'd1);
    wire [7:0] pair_mask = cfg[(2*16) +: 16][2] ? primary | partner : primary;
    wire [7:0] sideband = cfg[(0*16) +: 16][7:0] & ~pair_mask;
    wire [7:0] symbol = level ? primary : (partner & pair_mask);
    wire [16:0] end_address = {5'b0, cfg[(8*16) +: 16][7:0], 4'b0} + {1'b0, cfg[(9*16) +: 16]};
    wire invalid = cfg[(4*16) +: 16] < 4 || cfg[(9*16) +: 16] == 0 || end_address > 4096 ||
                   (append_crc && (width == 0 || width > 32)) || coding == 3;

    assign busy = state != IDLE;
    assign ram_address = cfg[(8*16) +: 16][7:0] + index[11:4];
    always_comb begin
        enables = 0;
        data = 0;
        case (state)
            SEND: begin
                enables = valid_bit ? cfg[(0*16) +: 16][7:0] : 0;
                data = symbol | sideband;
            end
            TAIL_A, TAIL_B: begin
                enables = cfg[(0*16) +: 16][7:0];
                data = state == TAIL_A ? cfg[(26*16) +: 16][7:0] : cfg[(28*16) +: 16][7:0];
            end
            default: ;
        endcase
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state <= IDLE;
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
            state <= IDLE;
            done <= !go && (busy || start);
            error <= !go && (busy || start);
            crc <= 0;
        end else if (freeze && !go) begin
            // Hold phase and shift state through a debug step boundary.
        end else if (!running || go) begin
            state <= IDLE;
            if (go) begin
                done <= 0;
                error <= 0;
            end
        end else if (start) begin
            state <= PRIME;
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
        end else if (state == PRIME) begin
            // Profile selection and the first synchronous RAM read settle here.
            crc <= {cfg[(16*16) +: 16], cfg[(15*16) +: 16]};
            if (invalid || (cfg[(30*16) +: 16] != 0 && (since_eop + 16'd1 >= cfg[(30*16) +: 16] || since_eop == 16'hffff))) begin
                error <= 1;
                done <= 1;
                state <= IDLE;
            end else if (phase == 0) begin
                phase <= 1;
            end else if (cfg[(30*16) +: 16] == 0 || since_eop + 16'd2 == cfg[(30*16) +: 16]) begin
                phase <= cfg[(4*16) +: 16] - 1'b1;
                state <= SEND;
                // Suppress output until the first physical bit is loaded.
            end
        end else if (state == SEND) begin
            phase <= phase + 1'b1;
            if (coding == 2 && phase + 1'b1 == (cfg[(4*16) +: 16] >> 1))
                level <= !level;
            if (phase + 1'b1 == cfg[(4*16) +: 16]) begin
                phase <= 0;
                if (final_cell && !pending) begin
                    if (cfg[(27*16) +: 16] != 0) state <= TAIL_A;
                    else begin
                        state <= IDLE;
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
                            if (append_crc && index >= cfg[(10*16) +: 16])
                                crc <= asic_pkg::crc_step(crc, {cfg[(14*16) +: 16], cfg[(13*16) +: 16]}, width,
                                                reflected, physical_bit);
                        end else check_index <= check_index + 1'b1;
                    end
                end
            end
        end else if (state == TAIL_A || state == TAIL_B) begin
            phase <= phase + 1'b1;
            if (phase + 1'b1 == (state == TAIL_A ? cfg[(27*16) +: 16] : cfg[(29*16) +: 16])) begin
                phase <= 0;
                if (state == TAIL_A && cfg[(29*16) +: 16] != 0) state <= TAIL_B;
                else begin
                    state <= IDLE;
                    done <= 1;
                end
            end
        end
    end
endmodule

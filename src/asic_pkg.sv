// =============================================================================
// File        : asic_pkg.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Package     : asic_pkg
// Description : Shared RTL definitions package providing:
//               1. ISA opcodes (opcode_t) for the 16-bit sequencer instruction
//                  set, covering control, ALU, GPIO, timing, CSR, and memory.
//               2. Fault cause codes (fault_t) reported in CSR_CAUSE and the
//                  SWD fault register (illegal, conflict, mem, cell, wdog, stack).
//               3. Extension CSR addresses (CSR 24-31: paging, breakpoint,
//                  trigger mask, trace buffer) and profile offsets (PROF_*).
//               4. FSM state enums for stream_tx, stream_rx, and swd_target.
//               5. Pure combinational helpers: profile_mask, crc_step, dp_read.
// Notes       : Keep architectural sizing parameters out of this package so
//               module headers remain standalone and avoid VARHIDDEN clashes.
// =============================================================================
package asic_pkg;
    // ISA opcodes (4-bit msb field of every 16-bit instruction).
    typedef enum logic [3:0] {
        OP_SYS   = 4'd0,
        OP_LDI   = 4'd1,
        OP_ALU   = 4'd2,
        OP_ADDI  = 4'd3,
        OP_GPIO  = 4'd4,
        OP_WAIT  = 4'd5,
        OP_DELAY = 4'd6,
        OP_AT    = 4'd7,
        OP_BR    = 4'd8,
        OP_DJNZ  = 4'd9,
        OP_SHIFT = 4'd10,
        OP_CSR   = 4'd11,
        OP_MEM   = 4'd12,
        OP_START = 4'd13,
        OP_BIT   = 4'd14,
        OP_LHI   = 4'd15
    } opcode_t;

    // Sequencer fault cause codes reported in CSR_CAUSE and SWD FAULT.
    typedef enum logic [7:0] {
        FAULT_NONE     = 8'd0,
        FAULT_ILLEGAL  = 8'd1,
        FAULT_CONFLICT = 8'd2,
        FAULT_MEM      = 8'd3,
        FAULT_CELL     = 8'd4,
        FAULT_WATCHDOG = 8'd5,
        FAULT_STACK    = 8'd6
    } fault_t;

    // System/debug extension CSR addresses (0x18-0x1F, free gap before profiles).
    /* verilator lint_off UNUSEDPARAM */
    localparam int CSR_PAGE       = 24;
    localparam int CSR_NEXT_PAGE  = 25;
    localparam int CSR_BRK_CTRL   = 26;
    localparam int CSR_TRIG_MASK  = 27;
    localparam int CSR_TRACE_CTRL = 28;
    localparam int CSR_TRACE_PTR  = 29;
    localparam int CSR_TRACE_ADDR = 30;
    localparam int CSR_TRACE_DATA = 31;
    /* verilator lint_on UNUSEDPARAM */

    // Profile CSR word offsets (matches firmware/vectors.py:profile()).
    /* verilator lint_off UNUSEDPARAM */
    localparam int PROF_MASK        = 0;
    localparam int PROF_PINS        = 1;
    localparam int PROF_CODE        = 2;
    localparam int PROF_ORDER       = 3;
    localparam int PROF_PERIOD      = 4;
    localparam int PROF_SAMPLE      = 5;
    localparam int PROF_CORRECT     = 6;
    localparam int PROF_BASE        = 8;
    localparam int PROF_SIZE        = 9;
    localparam int PROF_SKIP        = 10;
    localparam int PROF_STUFF       = 11;
    localparam int PROF_CRC         = 12;
    localparam int PROF_POLY_LO     = 13;
    localparam int PROF_POLY_HI     = 14;
    localparam int PROF_SEED_LO     = 15;
    localparam int PROF_SEED_HI     = 16;
    localparam int PROF_XOR_LO      = 17;
    localparam int PROF_XOR_HI      = 18;
    localparam int PROF_CHECK       = 19;
    localparam int PROF_RESIDUE_LO  = 20;
    localparam int PROF_RESIDUE_HI  = 21;
    localparam int PROF_DELIMITER   = 22;
    localparam int PROF_PREFIX      = 23;
    localparam int PROF_TRIGGER     = 24;
    localparam int PROF_TAIL        = 25;
    localparam int PROF_TAIL_A      = 26;
    localparam int PROF_TAIL_A_TIME = 27;
    localparam int PROF_TAIL_B      = 28;
    localparam int PROF_TAIL_B_TIME = 29;
    localparam int PROF_LAUNCH      = 30;
    localparam int PROF_LIMIT       = 31;
    /* verilator lint_on UNUSEDPARAM */

    typedef enum logic [2:0] {
        TX_IDLE,
        TX_PRIME,
        TX_SEND,
        TX_TAIL_A,
        TX_TAIL_B
    } tx_state_t;

    typedef enum logic [2:0] {
        RX_IDLE,
        RX_ARM_RX,
        RX_RECEIVE,
        RX_END_ZERO,
        RX_END_J
    } rx_state_t;

    typedef enum logic [3:0] {
        SWD_IDLE,
        SWD_HEADER,
        SWD_TURN,
        SWD_ACK,
        SWD_READ_BITS,
        SWD_READ_PARITY,
        SWD_RETURN_BUS,
        SWD_WRITE_BITS,
        SWD_WRITE_PARITY,
        SWD_LINE_RESET
    } swd_state_t;

    // Profiles use the same offsets as the software CSR image. Keep the
    // current slot stable while either engine owns the serial datapath.
    typedef logic [511:0] profile_t;

    // Hardwire unused bits to zero in both banks. The register map
    // stays word-addressable without paying for unimplemented fields.
    function automatic logic [15:0] profile_mask(input logic [4:0] offset);
        case (offset)
            0, 26, 28: profile_mask = 16'h00ff;
            8: profile_mask = 16'h03ff; // 10-bit DMEM base (0..1023)
            1: profile_mask = 16'h0777;
            2: profile_mask = 16'h0007;
            3, 19, 25: profile_mask = 16'h0001;
            7: profile_mask = 16'h0000;
            11: profile_mask = 16'h01ff;
            12: profile_mask = 16'h007f;
            24: profile_mask = 16'h0003;
            default: profile_mask = 16'hffff;
        endcase
    endfunction

    // One logical bit per call. Right-shift profiles supply a reflected
    // polynomial. Left-shift profiles supply a normal polynomial.
    function automatic logic [31:0] crc_step(
        input logic [31:0] state_in, polynomial,
        input logic [5:0] width,
        input logic right_shift, data_bit
    );
        logic feedback;
        logic [31:0] shifted, width_mask;
        if (width == 6'd0 || width > 6'd32) begin
            crc_step = state_in;
        end else begin
            width_mask = (32'hffff_ffff >> (32 - width));
            if (right_shift) begin
                feedback = state_in[0] ^ data_bit;
                shifted = state_in >> 1;
            end else begin
                feedback = state_in[width[4:0]-1'b1] ^ data_bit;
                shifted = state_in << 1;
            end
            crc_step = (shifted ^ (feedback ? polynomial : 0)) & width_mask;
        end
    endfunction
    // SWD DP register read mux (pure helper used by swd_target).
    function automatic logic [31:0] dp_read(
        input logic [1:0] index,
        input logic [31:0] ident,
        input logic sticky,
        input logic [15:0] posted
    );
        case (index)
            2'd0: dp_read = ident;
            2'd1: dp_read = {26'b0, sticky, 5'b0};
            2'd2: dp_read = 32'b0;
            default: dp_read = {16'b0, posted};
        endcase
    endfunction
endpackage

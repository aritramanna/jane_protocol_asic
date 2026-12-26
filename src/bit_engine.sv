// =============================================================================
// File        : bit_engine.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Module      : bit_engine
// Description : Deterministic per-bit timing engine for software-driven
//               protocols (e.g., Classical CAN, 1-Wire):
//               1. Holds each physical bit driven by CELL until the configured
//                  period boundary, giving software the window after SAMPLE to
//                  prepare the next bit or cleanly DISARM.
//               2. Performs bounded SJW resynchronization on recessive-to-
//                  dominant edges (at most once per bit period).
//               3. Tracks consecutive identical sampled bits (run_length) and
//                  flags stuff_due when the configured stuff limit is reached.
//               4. Updates running CRC via shared crc_step() helper function.
// Clock/Reset : clk, active-low async reset_n; synchronous clear/freeze.
// =============================================================================
module bit_engine #(
    parameter int DATA_W        = 16,
    parameter int BYTE_W        = 8,
    parameter int NUM_PINS      = 8,
    parameter int CRC_W         = 32,
    parameter int PROFILE_WORDS = 32
) (
    input  logic                            clk,
    input  logic                            reset_n,
    input  logic                            running,
    input  logic                            go,
    input  logic                            freeze,
    input  logic                            clear,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [PROFILE_WORDS*DATA_W-1:0] cfg,
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic [NUM_PINS-1:0]             samples,
    input  logic                            arm,
    input  logic                            disarm,
    input  logic                            cell_request,
    input  logic                            operand_bit,
    input  logic                            crc_init,
    input  logic                            crc_bit,
    input  logic                            clear_run,
    output logic                            armed,
    output logic                            ready,
    output logic                            sample_bit,
    output logic                            mismatch,
    output logic                            stuff_due,
    output logic                            fault,
    output logic [NUM_PINS-1:0]             data,
    output logic [NUM_PINS-1:0]             enables,
    output logic [BYTE_W-1:0]               run_length,
    output logic [DATA_W-1:0]               phase,
    output logic [CRC_W-1:0]                crc
);
    logic started, previous, driven, corrected;
    logic [DATA_W-1:0] period, sample_at;
    logic rx_bit;
    logic edge_down;
    logic first_start;
    logic boundary;
    logic [15:0] late_adjust;
    logic [15:0] early_adjust;
    logic resync;

    assign rx_bit = samples[cfg[(asic_pkg::PROF_PINS*DATA_W) + 4 +: 3]];
    assign edge_down = previous && !rx_bit;
    assign first_start = cell_request && (!cfg[asic_pkg::PROF_TRIGGER*DATA_W] || edge_down);
    assign boundary = started && phase >= period - 1'b1;
    assign late_adjust = phase + 1'b1 < cfg[(asic_pkg::PROF_CORRECT*DATA_W) +: 16] ? phase + 1'b1 : cfg[(asic_pkg::PROF_CORRECT*DATA_W) +: 16];
    assign early_adjust = period - phase - 1'b1 < cfg[(asic_pkg::PROF_CORRECT*DATA_W) +: 16] ?
                          period - phase - 1'b1 : cfg[(asic_pkg::PROF_CORRECT*DATA_W) +: 16];
    assign resync = started && edge_down && driven && !corrected && cfg[(asic_pkg::PROF_CORRECT*DATA_W) +: 16] != 0;

    assign ready = started && phase + 1'b1 == sample_at;
    assign stuff_due = cfg[(asic_pkg::PROF_STUFF*DATA_W) +: 8] != 0 && run_length == cfg[(asic_pkg::PROF_STUFF*DATA_W) +: 8];
    assign enables = started ? cfg[(asic_pkg::PROF_MASK*DATA_W) +: 8] : 0;
    assign data = driven ? enables : 0;
    assign fault = armed && ((boundary && !cell_request) ||
                   cfg[(asic_pkg::PROF_SAMPLE*DATA_W) +: 16] == 0 || cfg[(asic_pkg::PROF_SAMPLE*DATA_W) +: 16] >= cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16] || cfg[(asic_pkg::PROF_CORRECT*DATA_W) +: 16] >= cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16] - cfg[(asic_pkg::PROF_SAMPLE*DATA_W) +: 16] ||
                   (cfg[(asic_pkg::PROF_CORRECT*DATA_W) +: 16] != 0 && cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16] > 16'hffff - cfg[(asic_pkg::PROF_CORRECT*DATA_W) +: 16]));

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            armed <= 0;
            started <= 0;
            driven <= 1;
            previous <= 1;
            phase <= 0;
            period <= 0;
            sample_at <= 0;
            corrected <= 0;
            sample_bit <= 0;
            mismatch <= 0;
            run_length <= 0;
            crc <= 0;
        end else if (clear || go) begin
            armed <= 0;
            started <= 0;
            phase <= 0;
            sample_bit <= 0;
            mismatch <= 0;
            run_length <= 0;
            crc <= 0;
        end else if (!freeze) begin
            previous <= rx_bit;
            if (arm) begin
                run_length <= 0;
                mismatch <= 0;
                sample_bit <= 0;
            end
            if (crc_init) crc <= {cfg[(asic_pkg::PROF_SEED_HI*DATA_W) +: 16], cfg[(asic_pkg::PROF_SEED_LO*DATA_W) +: 16]};
            else if (crc_bit)
                crc <= asic_pkg::crc_step(crc, {cfg[(asic_pkg::PROF_POLY_HI*DATA_W) +: 16], cfg[(asic_pkg::PROF_POLY_LO*DATA_W) +: 16]}, cfg[(asic_pkg::PROF_CRC*DATA_W) +: 6],
                                cfg[(asic_pkg::PROF_CRC*DATA_W) + 6], operand_bit);
            if (clear_run) run_length <= 0;
            if (!running || disarm || arm) begin
                armed <= arm;
                started <= 0;
                phase <= 0;
            end else if (armed) begin
                if ((!started && first_start) || boundary) begin
                    phase <= 0;
                    started <= 1;
                    driven <= operand_bit;
                    period <= cfg[(asic_pkg::PROF_PERIOD*DATA_W) +: 16];
                    sample_at <= cfg[(asic_pkg::PROF_SAMPLE*DATA_W) +: 16];
                    corrected <= 0;
                end else if (started) begin
                    phase <= phase + 1'b1;
                    // A recessive-to-dominant edge can shift one sample
                    // and/or the next boundary by up to the configured SJW.
                    if (resync && phase + 1'b1 < sample_at) begin
                        period <= period + late_adjust;
                        sample_at <= sample_at + late_adjust;
                        corrected <= 1;
                    end else if (resync && phase + 1'b1 > sample_at) begin
                        period <= period - early_adjust;
                        corrected <= 1;
                    end
                    if (ready) begin
                        mismatch <= driven != rx_bit;
                        sample_bit <= rx_bit;
                        if (rx_bit != sample_bit) run_length <= 1;
                        else if (run_length != 255) run_length <= run_length + 1'b1;
                    end
                end
            end
        end
    end
endmodule

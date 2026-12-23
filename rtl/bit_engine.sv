// CELL holds a physical bit until the next boundary. The sequencer gets
// the remaining clocks after SAMPLE to prepare the next bit (or DISARM).
module bit_engine (
    input logic clk, reset_n, running, go, freeze, clear,
    /* verilator lint_off UNUSEDSIGNAL */
    input asic_pkg::profile_t cfg,
    /* verilator lint_on UNUSEDSIGNAL */
    input logic [7:0] samples,
    input logic arm, disarm, cell_request, operand_bit, crc_init, crc_bit, clear_run,
    output logic armed, ready, sample_bit, mismatch, stuff_due, fault,
    output logic [7:0] data, enables, run_length,
    output logic [15:0] phase,
    output logic [31:0] crc
);
    logic started, previous, driven, corrected;
    logic [15:0] period, sample_at;
    wire rx_bit = samples[cfg[(1*16) +: 16][6:4]];
    wire edge_down = previous && !rx_bit;
    wire first_start = cell_request && (!cfg[(24*16) +: 16][0] || edge_down);
    wire boundary = started && phase >= period - 1'b1;
    wire [15:0] late_adjust = phase + 1'b1 < cfg[(6*16) +: 16] ? phase + 1'b1 : cfg[(6*16) +: 16];
    wire [15:0] early_adjust = period - phase - 1'b1 < cfg[(6*16) +: 16] ?
                              period - phase - 1'b1 : cfg[(6*16) +: 16];
    wire resync = started && edge_down && driven && !corrected && cfg[(6*16) +: 16] != 0;

    assign ready = started && phase + 1'b1 == sample_at;
    assign stuff_due = cfg[(11*16) +: 16][7:0] != 0 && run_length == cfg[(11*16) +: 16][7:0];
    assign enables = started ? cfg[(0*16) +: 16][7:0] : 0;
    assign data = driven ? enables : 0;
    assign fault = armed && ((boundary && !cell_request) ||
                   cfg[(5*16) +: 16] == 0 || cfg[(5*16) +: 16] >= cfg[(4*16) +: 16] || cfg[(6*16) +: 16] >= cfg[(4*16) +: 16] - cfg[(5*16) +: 16]);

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
            if (crc_init) crc <= {cfg[(16*16) +: 16], cfg[(15*16) +: 16]};
            else if (crc_bit)
                crc <= asic_pkg::crc_step(crc, {cfg[(14*16) +: 16], cfg[(13*16) +: 16]}, cfg[(12*16) +: 16][5:0],
                                cfg[(12*16) +: 16][6], operand_bit);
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
                    period <= cfg[(4*16) +: 16];
                    sample_at <= cfg[(5*16) +: 16];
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

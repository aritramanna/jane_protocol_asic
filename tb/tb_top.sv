// =============================================================================
// File        : tb_top.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Module      : tb_top
// Description : Top-level UVM testbench module for protocol_asic:
//               1. Generates the core simulation clock (60 MHz nominal).
//               2. Instantiates protocol_asic with explicit architectural
//                  parameter overrides (3x1024x16 SRAMs: paged IMEM, DMEM,
//                  trace buffer; 16 regs; 16-deep cross-page CALL/RET stack).
//               3. Runs passive protocol assertions on every negedge clk.
//               4. Publishes the virtual bus_if via uvm_config_db and launches
//                  the UVM test (protocol_test).
// =============================================================================
module tb_top;
    timeunit 1ns;
    timeprecision 1ps;
    import uvm_pkg::*;
    import protocol_test_pkg::*;

    bit clk;
    always #8.333ns clk = ~clk;
    bus_if bus(clk);

    protocol_asic #(
        .DATA_W(16),
        .BYTE_W(8),
        .INSN_W(16),
        .ADDR_W(8),
        .PAGE_W(2),
        .DMEM_ADDR_W(10),
        .TRACE_ADDR_W(10),
        .NUM_REGS(16),
        .NUM_PINS(8),
        .STACK_DEPTH(16),
        .OP_W(4),
        .FN_W(3),
        .IMM_W(8),
        .CSR_ADDR_W(7),
        .MEM_OFF_W(3),
        .DELAY_W(12),
        .WDOG_W(24),
        .CAUSE_W(8),
        .MSG_W(8),
        .AGE_W(16),
        .NUM_PROFILES(2),
        .PROFILE_WORDS(32),
        .CRC_W(32),
        .SPACE_W(2),
        .HOST_PINS_W(3),
        .SWD_WORD_W(32),
        .NUM_RESETS(5),
        .DEBUG_ADDR_W(16),
        .REGS_BASE(32'h0000_0100),
        .PROFILE_END(96)
    ) dut (
        .clk, .rst_n(bus.rst_n), .ena(1'b1),
        .ui_in(bus.host), .uo_out(bus.reply),
        .uio_in(bus.pads), .uio_out(bus.data), .uio_oe(bus.oe)
    );

    // Passive assertions run during host transfers as well as vector checks.
    // They catch transients that could escape a final CSR comparison.
    always @(negedge clk) begin
        if (!bus.rst_n || (!bus.reply[2] && !bus.reply[3]))
            assert (dut.pin_oe == 0) else $fatal(1, "Pin driven during reset or halt");
        assert ((dut.pin_out & dut.pin_oe & dut.open_drain) == 0)
            else $fatal(1, "Active-high drive on open drain pin");
        assert ($onehot0({dut.armed, dut.rx_busy, dut.tx_busy}))
            else $fatal(1, "Conflicting serial clients");
        assert (!(dut.ram_write && dut.rx_write))
            else $fatal(1, "Two packet RAM writers");
    end

    initial begin
        uvm_config_db#(virtual bus_if)::set(null, "*", "bus", bus);
        run_test("protocol_test");
    end
`ifdef WAVE_TRACE
    // Single-bit external pad and host-interface probes for waveform viewing.
    logic p0, p1, p2, p3, p4, p5, p6, p7;
    logic oe0, oe1, oe2, oe3, oe7;
    logic spi_sclk, spi_mosi, spi_cs_n, spi_miso;
    logic swclk, swd_mode, swdio, irq, run_out, pause_out;
    assign {p7, p6, p5, p4, p3, p2, p1, p0}     = bus.pads;
    assign {oe7, oe3, oe2, oe1, oe0}            = {bus.oe[7], bus.oe[3:0]};
    assign {swd_mode, swclk, spi_cs_n, spi_mosi, spi_sclk} = bus.host[4:0];
    assign {pause_out, run_out, irq, spi_miso}  = bus.reply[3:0];
    assign swdio                                = bus.pads[7];

    initial begin
        string wave_path;
        if ($value$plusargs("WAVE=%s", wave_path)) begin
            $dumpfile(wave_path);
            $dumpvars(0, tb_top);
        end
    end
`endif
    initial #500ms $fatal(1, "Simulation timeout");

    `include "protocol_cov.sv"
endmodule

module tb_top;
    timeunit 1ns;
    timeprecision 1ps;
    import uvm_pkg::*;
    import protocol_test_pkg::*;

    bit clk;
    always #8.333ns clk = ~clk;
    bus_if bus(clk);

    protocol_asic dut (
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
    initial #500ms $fatal(1, "Simulation timeout");
endmodule

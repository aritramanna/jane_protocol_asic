// =============================================================================
// File        : protocol_driver.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Class       : protocol_driver
// Description : UVM driver translating bus_item transactions into BFM calls:
//               1. Handles reset/case boundaries and SWD line reset.
//               2. Executes SPI host transfers (full and partial) and SWD
//                  read/write frames, forwarding results to the scoreboard.
//               3. Drives external pin levels for exact cycle counts while
//                  comparing bus.observation on every negedge clk.
// =============================================================================
class protocol_driver extends uvm_driver #(bus_item);
    `uvm_component_utils(protocol_driver)
    virtual bus_if bus;
    protocol_scoreboard sb;

    // Construct the driver component
    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    // Drive stimulus strictly on falling edges via bus_if so DUT updates
    // on rising edges settle before the next scoreboard sample.
    task run_phase(uvm_phase phase);
        bus_item item;
        logic [15:0] result;
        logic [2:0] ack;
        logic [31:0] word;
        forever begin
            seq_item_port.get_next_item(item);
            case (item.op)
                // Start a new test case: reset DUT and verify all outputs idle
                "case": begin
                    sb.begin_case(item.label);
                    bus.reset_bus();
                    sb.compare_value("reset", bus.observation, 0, 'h3ffff);
                end
                "line": bus.line_reset();
                    "mode": begin
                        bus.host[4] = item.arg[0];
                        repeat (5) @(negedge bus.clk);
                    end
                // Execute one SWD request/response frame and advance cycle count
                // (writes take 132 clks; reads take 576 on OK or 180 on WAIT/FAULT)
                "swd": begin
                    bus.swd_transfer(item.arg[8:0], item.drive, ack, word);
                    sb.cycle_number += item.arg[8] ? 132 : (ack == 1 ? 576 : 180);
                    sb.compare_value("SWD ACK", ack, item.arg[6:4], 7);
                    if (item.mask != 0)
                        sb.compare_value(item.label, word, item.expected, item.mask);
                end
                "partial": bus.transfer(item.arg, result, 1);
                "host": begin
                    bus.transfer(item.arg, result);
                    if (item.mask != 0)
                        sb.compare_value($sformatf("host %h", item.arg), result,
                                         item.expected, item.mask);
                end
                // Hold external pad levels for arg clock cycles and check every cycle
                "pins": begin
                    bus.external_levels = item.drive[7:0];
                    repeat (item.arg) begin
                        @(negedge bus.clk);
                        sb.compare_value("pins", bus.observation, item.expected, item.mask);
                        sb.cycle_number++;
                    end
                end
                "reset": begin
                    bus.reset_bus();
                    sb.compare_value("abort", bus.observation, 0, 'h3ffff);
                end
                default: `uvm_fatal("INPUT", item.op)
            endcase
            seq_item_port.item_done();
        end
    endtask
endclass

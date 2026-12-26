// =============================================================================
// File        : protocol_test_pkg.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Package     : protocol_test_pkg
// Description : UVM verification package for protocol_asic:
//               1. Imports uvm_pkg and asic_pkg so all UVM components share
//                  RTL opcodes, fault codes, and FSM state enums.
//               2. Provides shared TB formatting helpers (fault_name,
//                  opcode_name) for human-readable diagnostic messages.
//               3. Includes all UVM objects, components, sequences, and tests.
// =============================================================================
package protocol_test_pkg;
    import uvm_pkg::*;
    import asic_pkg::*;
    `include "uvm_macros.svh"

    // Convert a numeric fault cause code to its readable enum name
    function automatic string fault_name(input logic [7:0] code);
        fault_t f = fault_t'(code);
        return f.name();
    endfunction

    // Convert a numeric 4-bit opcode to its readable enum name
    function automatic string opcode_name(input logic [3:0] code);
        opcode_t o = opcode_t'(code);
        return o.name();
    endfunction

    // Keep every class in this package while giving each class its own file.
    `include "uvm/objects/bus_item.sv"
    `include "uvm/components/protocol_scoreboard.sv"
    `include "uvm/components/protocol_driver.sv"
    `include "uvm/sequences/vector_sequence.sv"
    `include "uvm/components/protocol_env.sv"
    `include "uvm/tests/protocol_test.sv"
endpackage

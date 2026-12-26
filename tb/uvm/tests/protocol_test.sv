// =============================================================================
// File        : protocol_test.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Class       : protocol_test
// Description : Top-level UVM test building protocol_env, raising the run
//               objection, and executing vector_sequence against the DUT.
// =============================================================================
class protocol_test extends uvm_test;
    `uvm_component_utils(protocol_test)
    protocol_env env;

    // Construct the top-level test component
    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    // Instantiate the UVM environment
    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        env = protocol_env::type_id::create("env", this);
    endfunction

    // Hold UVM objection while vector_sequence executes all generated cases
    task run_phase(uvm_phase phase);
        vector_sequence seq = new();
        phase.raise_objection(this);
        seq.start(env.sequencer);
        phase.drop_objection(this);
    endtask
endclass

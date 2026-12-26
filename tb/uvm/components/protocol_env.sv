// =============================================================================
// File        : protocol_env.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Class       : protocol_env
// Description : UVM environment instantiating protocol_driver,
//               protocol_scoreboard, and uvm_sequencer#(bus_item), and
//               retrieving virtual bus_if from uvm_config_db.
// =============================================================================
class protocol_env extends uvm_env;
    `uvm_component_utils(protocol_env)
    protocol_driver driver;
    protocol_scoreboard sb;
    uvm_sequencer #(bus_item) sequencer;

    // Construct the environment component
    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    // Build driver, scoreboard, and sequencer; bind virtual interface handle
    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        driver = protocol_driver::type_id::create("driver", this);
        sb = protocol_scoreboard::type_id::create("sb", this);
        sequencer = new("sequencer", this);
        if (!uvm_config_db#(virtual bus_if)::get(this, "", "bus", driver.bus))
            `uvm_fatal("CONFIG", "Missing bus interface")
    endfunction

    // Connect driver TLM port to sequencer and pass scoreboard handle
    function void connect_phase(uvm_phase phase);
        driver.seq_item_port.connect(sequencer.seq_item_export);
        driver.sb = sb;
    endfunction
endclass

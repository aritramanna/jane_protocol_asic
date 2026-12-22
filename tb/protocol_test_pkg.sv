package protocol_test_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    // A transaction describes a host transfer or a run of identical pin cycles.
    // Expected waveforms come from independent Python protocol models.
    class bus_item extends uvm_sequence_item;
        `uvm_object_utils(bus_item)
        string op, label;
        int unsigned arg, drive, expected, mask;
        function new(string name = "bus_item");
            super.new(name);
        endfunction
    endclass

    class protocol_scoreboard extends uvm_scoreboard;
        `uvm_component_utils(protocol_scoreboard)
        int unsigned checks, failures, cases_run, cycle_number, case_errors;
        string current_case;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void finish_case();
            if (current_case != "") begin
                $display("CASE %s %s (%0d cycles)", current_case,
                         case_errors == 0 ? "PASS" : "FAIL", cycle_number);
                $fflush();
            end
        endfunction

        function void begin_case(string label);
            finish_case();
            current_case = label;
            cases_run++;
            cycle_number = 0;
            case_errors = 0;
        endfunction

        function void compare_value(string kind, int unsigned actual,
                                    int unsigned expected, int unsigned mask);
            checks++;
            if ((actual & mask) !== (expected & mask)) begin
                failures++;
                case_errors++;
                if (case_errors <= 4)
                    `uvm_error("MISMATCH", $sformatf("%s %s cycle=%0d actual=%h expected=%h mask=%h",
                        current_case, kind, cycle_number, actual, expected, mask))
            end
        endfunction

        function void report_phase(uvm_phase phase);
            finish_case();
            $display("SUMMARY cases=%0d checks=%0d mismatches=%0d", cases_run, checks, failures);
            if (checks == 0 || failures != 0)
                `uvm_error("RESULT", "Missing checks or DUT mismatches")
        endfunction
    endclass

    class protocol_driver extends uvm_driver #(bus_item);
        `uvm_component_utils(protocol_driver)
        virtual bus_if bus;
        protocol_scoreboard sb;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        task run_phase(uvm_phase phase);
            bus_item item;
            logic [15:0] result;
            logic [2:0] ack;
            logic [31:0] word;
            forever begin
                seq_item_port.get_next_item(item);
                case (item.op)
                    "case": begin
                        sb.begin_case(item.label);
                        bus.reset_bus();
                        sb.compare_value("reset", bus.observation, 0, 'h3ffff);
                    end
                    "line": bus.line_reset();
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

    class vector_sequence extends uvm_sequence #(bus_item);
        `uvm_object_utils(vector_sequence)
        function new(string name = "vector_sequence");
            super.new(name);
        endfunction
        task body();
            int fd;
            string line, path;
            bus_item item;
            if (!$value$plusargs("VECTORS=%s", path)) path = "build/vectors.txt";
            fd = $fopen(path, "r");
            if (!fd) `uvm_fatal("INPUT", path)
            while ($fgets(line, fd)) begin
                item = bus_item::type_id::create("item");
                if ($sscanf(line, "%s %s %h %h %h %h", item.op, item.label,
                        item.arg, item.drive, item.expected, item.mask) != 6)
                    `uvm_fatal("INPUT", line)
                start_item(item);
                finish_item(item);
            end
            $fclose(fd);
        endtask
    endclass

    class protocol_env extends uvm_env;
        `uvm_component_utils(protocol_env)
        protocol_driver driver;
        protocol_scoreboard sb;
        uvm_sequencer #(bus_item) sequencer;
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            driver = protocol_driver::type_id::create("driver", this);
            sb = protocol_scoreboard::type_id::create("sb", this);
            sequencer = new("sequencer", this);
            if (!uvm_config_db#(virtual bus_if)::get(this, "", "bus", driver.bus))
                `uvm_fatal("CONFIG", "Missing bus interface")
        endfunction
        function void connect_phase(uvm_phase phase);
            driver.seq_item_port.connect(sequencer.seq_item_export);
            driver.sb = sb;
        endfunction
    endclass

    class protocol_test extends uvm_test;
        `uvm_component_utils(protocol_test)
        protocol_env env;
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = protocol_env::type_id::create("env", this);
        endfunction
        task run_phase(uvm_phase phase);
            vector_sequence seq = new();
            phase.raise_objection(this);
            seq.start(env.sequencer);
            phase.drop_objection(this);
        endtask
    endclass
endpackage

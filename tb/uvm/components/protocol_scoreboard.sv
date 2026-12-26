// =============================================================================
// File        : protocol_scoreboard.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Class       : protocol_scoreboard
// Description : Cycle-accurate UVM scoreboard:
//               1. Tracks per-case check counts, cycle numbers, and errors.
//               2. Compares actual vs. expected values under a bitmask and
//                  logs up to 4 detailed MISMATCH errors per test case.
//               3. Prints per-case PASS/FAIL lines and the final SUMMARY line
//                  consumed by tb/check_results.py.
// =============================================================================
class protocol_scoreboard extends uvm_scoreboard;
    `uvm_component_utils(protocol_scoreboard)
    int unsigned checks, failures, cases_run, cycle_number, case_errors;
    string current_case;

    // Construct the scoreboard component
    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    // Emit PASS/FAIL for the active test case before starting the next one
    function void finish_case();
        if (current_case != "") begin
            $display("CASE %s %s (%0d cycles)", current_case,
                     case_errors == 0 ? "PASS" : "FAIL", cycle_number);
            $fflush();
        end
    endfunction

    // Close the previous case (if any) and reset per-case counters
    function void begin_case(string label);
        finish_case();
        current_case = label;
        cases_run++;
        cycle_number = 0;
        case_errors = 0;
    endfunction

    // Compare actual vs. expected under mask; cap logged errors at 4 per case
    // to keep regression logs readable when a timing shift cascades.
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

    // Finalize the last case and report total checks/mismatches
    function void report_phase(uvm_phase phase);
        finish_case();
        $display("SUMMARY cases=%0d checks=%0d mismatches=%0d", cases_run, checks, failures);
        if (checks == 0 || failures != 0)
            `uvm_error("RESULT", "Missing checks or DUT mismatches")
    endfunction
endclass

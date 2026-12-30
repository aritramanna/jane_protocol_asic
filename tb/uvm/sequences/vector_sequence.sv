// =============================================================================
// File        : vector_sequence.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Class       : vector_sequence
// Description : UVM sequence streaming test vectors from +VECTORS=<path>
//               (default build/vectors.txt):
//               1. Parses each 6-field hex line into a bus_item object.
//               2. Sends items sequentially to protocol_driver via start_item
//                  / finish_item and aborts fatally on malformed rows.
// =============================================================================
class vector_sequence extends uvm_sequence #(bus_item);
    `uvm_object_utils(vector_sequence)

    // Construct the vector sequence object
    function new(string name = "vector_sequence");
        super.new(name);
    endfunction

    // Stream every vector row from disk as a bus_item transaction
    task body();
        int fd;
        string line, path, only_case;
        bit filtering, active, seen_case;
        bus_item item;
        // Read vector file path from +VECTORS=<file>; default to build/vectors.txt
        if (!$value$plusargs("VECTORS=%s", path)) path = "build/vectors.txt";
        filtering = ($value$plusargs("CASE=%s", only_case) != 0);
        active = !filtering;
        seen_case = 0;
        fd = $fopen(path, "r");
        if (!fd) `uvm_fatal("INPUT", path)
        // Format: <op> <label> <arg_hex> <drive_hex> <expected_hex> <mask_hex>
        while ($fgets(line, fd)) begin
            item = bus_item::type_id::create("item");
            if ($sscanf(line, "%s %s %h %h %h %h", item.op, item.label,
                    item.arg, item.drive, item.expected, item.mask) != 6)
                `uvm_fatal("INPUT", line)
            if (filtering) begin
                if (item.op == "case") begin
                    if (active) break;
                    active = (item.label == only_case);
                    if (active) seen_case = 1;
                end
                if (!active) continue;
            end
            start_item(item);
            finish_item(item);
        end
        $fclose(fd);
        if (filtering && !seen_case)
            `uvm_fatal("INPUT", {"Case not found in vectors: ", only_case})
    endtask
endclass

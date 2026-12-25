// =============================================================================
// File        : bus_if.sv
// Author      : Aritra Manna
// Date        : 2026-12-26
// Interface   : bus_if
// Description : Bus functional model (BFM) interface for protocol_asic:
//               1. Drives all stimulus on falling clock edges; monitor samples
//                  after rising-edge DUT updates for simulator independence.
//               2. Provides reset_bus() and Mode-0 SPI transfer() tasks.
//               3. Provides SWD line_reset(), swd_clock(), and swd_transfer()
//                  tasks with explicit SWDIO turnaround ownership checking.
//               4. Exposes observation = {reply[2:1], oe, data & oe} for
//                  cycle-accurate scoreboard comparisons.
// =============================================================================
interface bus_if(input logic clk);
    logic        rst_n = 0;
    logic [7:0]  host = 8'h04;
    logic [7:0]  reply;
    logic [7:0]  external_levels = '1;
    logic [7:0]  data;
    logic [7:0]  oe;
    logic [7:0]  pads;
    logic [17:0] observation;

    assign pads        = (external_levels & ~oe) | (data & oe);
    assign observation = {reply[2:1], oe, data & oe};

    // Assert active-low reset for 5 cycles, release, and settle 5 cycles
    task automatic reset_bus();
        rst_n = 0;
        host = 4;
        external_levels = '1;
        repeat (5) @(negedge clk);
        rst_n = 1;
        repeat (5) @(negedge clk);
    endtask

    // Mode 0 host bus. A full word commits on synchronized CS release.
    task automatic transfer(input logic [31:0] frame, output logic [15:0] value,
                            input int last_bit = 0);
        value = 0;
        host[2] = 0;
        for (int i = 31; i >= last_bit; i--) begin
            host[1] = frame[i];
            repeat (5) @(negedge clk);
            if (i < 16) value[i] = reply[0];
            host[0] = 1;
            repeat (5) @(negedge clk);
            host[0] = 0;
        end
        host[2] = 1;
        repeat (3) @(negedge clk);
    endtask
    // Host holds data across the rising edge. Sample the target's OE
    // independently so that a missing turnaround cannot masquerade as data.
    task automatic swd_clock(input bit tx, input bit target_owns, output bit rx);
        external_levels[7] = tx;
        repeat (6) @(negedge clk);
        if (oe[7] !== target_owns)
            $fatal(1, "SWD ownership violation at %t, target OE=%b", $time, oe[7]);
        rx = pads[7];
        host[3] = 1;
        repeat (6) @(negedge clk);
        host[3] = 0;
    endtask

    // Execute a 50-bit high + 3-bit low SWD line reset sequence
    task automatic line_reset();
        bit unused;
        host[4] = 1;
        repeat (56) swd_clock(1, 0, unused);
        repeat (3) swd_clock(0, 0, unused);
    endtask

    // Execute one full SWD request/response frame (header, turnaround, ACK, data, parity)
    task automatic swd_transfer(input logic [8:0] command, input logic [31:0] payload,
                                output logic [2:0] ack, output logic [31:0] word);
        bit sample;
        logic [7:0] header;
        header = {2'b10, (^command[3:0]) ^ command[8], command[3:0], 1'b1};
        word = 0;
        ack = 0;
        for (int i=0; i<8; i++) swd_clock(header[i], 0, sample);
        swd_clock(0, 0, sample);
        if (!command[8]) begin
            for (int i=0; i<3; i++) begin
                swd_clock(0, 1, sample);
                ack[i] = sample;
            end
            if (ack == 1 && command[1]) begin
                for (int i=0; i<32; i++) begin
                    swd_clock(0, 1, sample);
                    word[i] = sample;
                end
                swd_clock(0, 1, sample);
                if (sample !== ^word) $fatal(1, "Bad SWD read parity");
            end
            swd_clock(0, 0, sample);
            if (ack == 1 && !command[1]) begin
                for (int i=0; i<32; i++) swd_clock(payload[i], 0, sample);
                swd_clock((^payload) ^ command[7], 0, sample);
            end
        end
        repeat (2) swd_clock(0, 0, sample);
    endtask
endinterface

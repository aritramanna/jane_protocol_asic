# Gate-Level Simulation (GLS) Finding: Double-Registered SRAM Read Latency

**Date:** 25 December 2026  
**Affected artifact:** GitHub Actions run `51670975902` (commit `6729e7b`, `tt_submission/tt_um_jane_protocol_asic.v`)  
**Affected file:** `src/word_ram.sv` (both `core.instruction_memory` and `core.packet_memory`)  
**Severity:** Critical — would have broken instruction fetch, branches, `LD`, and stream reads on fabricated silicon.

---

## 1. Summary

While RTL simulation (`rtl/word_ram.sv`) passed **253 / 253** UVM tests (`2,323,705` checks, `0` mismatches), running the **same 253-case UVM suite against the post-PnR gate-level netlist** (`tt_um_jane_protocol_asic.v` from run `51670975902`) failed **244 / 253** tests.

The root cause was an **extra output register** inside the `` `ifdef SYNTHESIS `` branch of `src/word_ram.sv`, which added a second clock cycle of read latency on top of the IHP SRAM macro's already-registered `A_DOUT` output.

---

## 2. How It Was Found

1. Downloaded `tt_submission/tt_um_jane_protocol_asic.v` from passing GDS+Precheck run `51670975902`.
2. Compiled the post-PnR gate-level netlist in Verilator 5.054 with:
   - IHP `sg13cmos5l_stdcell.v` (with `specify` `delayed_*` wires bypassed for Verilator 2-state functional GLS)
   - Verilator-friendly functional replacements for `sg13cmos5l_udp.v`
   - Official IHP SRAM behavioral models (`RM_IHPSG13_1P_256x16_c2_bm_bist.v` and `RM_IHPSG13_1P_core_behavioral_bm_bist.v`)
   - The full UVM testbench (`gls_tb_top.sv` + `bus_if.sv` + `protocol_test_pkg.sv` + `build/vectors.txt`)
3. Initial GLS results showed **9 PASS / 233 FAIL** (before stopping at the SWD halt assertion in `gls_tb_top.sv`), with timing shifted by **1 clock cycle** across instruction-driven protocols. Example:
   ```text
   UVM_ERROR ... [MISMATCH] uart_tx_6250_00 pins cycle=3     actual=00020000 expected=00020100
   UVM_ERROR ... [MISMATCH] uart_tx_6250_00 pins cycle=56253 actual=00020100 expected=00020101
   ```

---

## 3. Root Cause

The official IHP behavioral model (`RM_IHPSG13_1P_core_behavioral_bm_bist.v`) shows that `RM_IHPSG13_1P_256x16_c2_bm_bist` is **already a synchronous registered SRAM**:

```verilog
always @(posedge CLK_MUX) begin
    if (MEN_MUX==1'b1 && WEN_MUX==1'b1) begin
        memory[ADDR_MUX] <= (memory[ADDR_MUX] & ~BM_MUX) | (DIN_MUX & BM_MUX);
        if (REN_MUX==1'b1) begin
            dr_r <= (memory[ADDR_MUX] & ~BM_MUX) | (DIN_MUX & BM_MUX);
        end
    end
    else if (MEN_MUX==1'b1 && REN_MUX==1'b1) begin
        dr_r <= memory[ADDR_MUX];
    end
end
assign A_DOUT = dr_r;
```

In `src/word_ram.sv`, the synthesis branch previously added a second register stage on `macro_data`:

```systemverilog
`ifdef SYNTHESIS
    wire [15:0] macro_data;
    RM_IHPSG13_1P_256x16_c2_bm_bist sram (
        .A_CLK(clk), .A_MEN(1'b1), .A_WEN(write_enable), .A_REN(~write_enable),
        .A_ADDR(address), .A_DIN(write_data), .A_DLY(1'b1), .A_DOUT(macro_data),
        ...
    );
    always_ff @(posedge clk) if (!write_enable) read_data <= macro_data; // BUG: extra 1-cycle latency
`endif
```

- **RTL model (`rtl/word_ram.sv`):** 1-cycle synchronous read latency.
- **Synthesized netlist (`src/word_ram.sv` + macro):** **2-cycle** read latency on both `instruction_memory` and `packet_memory`.
- During writes (`A_WEN=1, A_REN=0`), the macro's internal `dr_r` already holds its previous value without needing an external register.

---

## 4. Fix

Removed the redundant `macro_data` wire and `always_ff` stage in `src/word_ram.sv` and wired `.A_DOUT(read_data)` directly:

```systemverilog
`ifdef SYNTHESIS
    // RM_IHPSG13_1P_256x16_c2_bm_bist already registers A_DOUT on posedge A_CLK
    // and holds its previous value when A_WEN=1, A_REN=0. Do not add a second
    // output register here or reads become 2-cycle latency vs rtl/word_ram.sv.
    RM_IHPSG13_1P_256x16_c2_bm_bist sram (
        .A_CLK(clk), .A_MEN(1'b1), .A_WEN(write_enable), .A_REN(~write_enable),
        .A_ADDR(address), .A_DIN(write_data), .A_DLY(1'b1), .A_DOUT(read_data),
        .A_BM(16'hffff), .A_BIST_CLK(1'b0), .A_BIST_EN(1'b0), .A_BIST_MEN(1'b0),
        .A_BIST_WEN(1'b0), .A_BIST_REN(1'b0), .A_BIST_ADDR(8'b0),
        .A_BIST_DIN(16'b0), .A_BIST_BM(16'b0)
    );
`else
```

---

## 5. Verification Status

| Check | Result |
|---|---|
| Original RTL (`rtl/*.sv`) + Verilator UVM | **253 / 253 PASS** (`2,323,705` checks, `0` mismatches) |
| Old post-PnR netlist (`51670975902`, `6729e7b`) | **FAIL** (9 PASS / 233 FAIL before SWD halt assert; 1-cycle SRAM shift) |
| Fixed `src/*.sv` + `-DSYNTHESIS` + real IHP SRAM macro model | **253 / 253 PASS** (`2,323,705` checks, `0` mismatches, `UVM_ERROR=0`, `UVM_FATAL=0`) |
| New post-PnR netlist (after rebuilding GDS) | **Pending** — do **not** submit run `51670975902` |

---

## 6. Next Steps

1. Commit and push the `src/word_ram.sv` fix to `main` (and keep `rtl/word_ram.sv` matching its 1-cycle contract).
2. Run the GitHub Actions `gds` + `precheck` workflow to generate the corrected `tt_submission`.
3. Re-run the full 253-case GLS UVM suite directly against the **new** `tt_um_jane_protocol_asic.v` gate-level netlist before final tapeout signoff.
4. *(Note on testbench assertion)*: In SWD mode (`ui_in[4] == 1`), `uio_oe[7]` (`SWDIO`) is legally driven while the CPU is halted; only `uio_oe[6:0]` must remain `0`.

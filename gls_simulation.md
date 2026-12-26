# Post-PnR Gate-Level Simulation & Signoff Summary

**Author:** Aritra Manna  
**Date:** 2026-12-26  
**Commit:** `a1582f7` (`a1582f735a388d0c0dd41f5f57b00216b2d42f65`)  
**GitHub Actions Run:** [`51888566198`](https://github.com/aritramanna/jane_protocol_asic/actions/runs/51888566198) (`gds` job `160433092346`: **1h 15m 18s** · `precheck` job `160458378486`: **8m 22s**)  
**Process / Tile:** IHP `ihp-sg13cmos5l` · Tiny Tapeout `8×4` tile (`3 × RM_IHPSG13_1P_1024x16_c2_bm_bist`, 6 KB total SRAM)

---

## 1. Post-PnR GLS Configuration

Ran directly against the real tapeout-ready post-PnR gate-level netlist (`tt_um_jane_protocol_asic.v`, 4.9 MB) extracted from the passing `tt_submission` artifact of GitHub Actions run **`51888566198`** (`a1582f7`).

| Component | File / Version |
|---|---|
| **DUT Netlist** | `tt_um_jane_protocol_asic.v` (post-PnR, run `51888566198`) |
| **SRAM Macro Model** | `RM_IHPSG13_1P_1024x16_c2_bm_bist.v` + `RM_IHPSG13_1P_core_behavioral_bm_bist.v` |
| **Standard-Cell Models** | `sg13cmos5l_stdcell_verilator.v` + `ihp_udp_behavioral.sv` |
| **Testbench / Harness** | `gls_tb_top.sv` (`28 ns` clock, passive pin-safety assertion), `tb/bus_if.sv`, `tb/protocol_test_pkg.sv`, `rtl/asic_pkg.sv` |
| **Simulator / Methodology** | Verilator `5.054` (`--binary --timing --assert -DUVM_NO_DPI -DFUNCTIONAL`) · UVM `1800.2-2020.3.2` |
| **Vector Set** | `build/vectors.txt` (`2.0 MB`, `301` directed + randomized protocol cases) |
| **Compile / Run Time** | Compile: **34 s** (`20 MB` binary) · Regression runtime: **54 s** |

### Simulation Result

```text
SUMMARY cases=301 checks=2364115 mismatches=0
UVM_WARNING :    2   (standard UVM_NO_DPI notices)
UVM_ERROR   :    0
UVM_FATAL   :    0
```

---

## 2. Final Signoff Snapshot (`51888566198` · `a1582f7`)

| Stage | Result |
|---|---|
| **RTL & Coverage** | `301/301` cases · `2,364,115` checks · `0` mismatches · `262/262` (`100.00%`) coverage bins |
| **Formal LEC (`sequencer.sv`)** | Guarded SAT proof **`SUCCESS!`** (`41ff0ed` vs `a1582f7`, Yosys `0.72+113`, `-seq 4`, opcode-guarded `ram_addr`/`bus_data`/`operand_bit`, 28 other outputs unconditional) |
| **Post-PnR GLS** | **`301/301` cases · `2,364,115` checks · `0` mismatches · `0` `UVM_ERROR` · `0` `UVM_FATAL`** |
| **DRC / LVS / Precheck** | `0` Routing DRC · `0` KLayout DRC · `0` XOR · `0` Antenna (`0` nets, `0` pins) · `Circuits match uniquely.` · Precheck **PASS** |
| **Utilization / Wirelength** | **`50.05%`** total (`37.17%` stdcell, `44.7%` pre-CTS / `20,885` instances / `521,360.0 µm²`) · **`1.937 m`** (`1,937,166 µm`) wirelength |
| **GRT Congestion** | `Metal2`: `47.82%` · `Metal3`: **`58.09%`** · `Metal4`: `8.44%` · Total: **`40.29%` (`0 / 0 / 0` overflow)** |
| **Detailed Routing (DRT)** | Converged `28,814 → 19,478 → 18,078 → 1,158 → 83 → 8 → 8 →` **`0`** (post-repair reroutes also converged to `0`) |

### Multi-Corner Static Timing Analysis (Signoff Period: `40 ns` / `25 MHz`)

| Corner | Setup Slack | Implied Max Fmax | Hold Slack |
|---|---:|---:|---:|
| **Slow** (`1.08V`, `125°C`) | **`+2.98 ns`** (`2.9818 ns`) | **`~27.0 MHz`** | **`+0.596 ns`** (`0.5964 ns`) |
| **Typical** (`1.20V`, `25°C`) | **`+14.01 ns`** (`14.0136 ns`) | **`~38.5 MHz`** | **`+0.280 ns`** (`0.2796 ns`) |
| **Fast** (`1.32V`, `-40°C`) | **`+20.45 ns`** (`20.4468 ns`) | **`~51.1 MHz`** | **`+0.080 ns`** (`0.0805 ns`) |

- **Setup violations:** None (`No setup violations found`)
- **Hold violations:** None (`No hold violations found`)

---

## 3. Reproducing Locally

```bash
verilator --binary --timing --assert --top-module gls_tb_top --Mdir "$OBJDIR" -j 8 \
  -DUVM_NO_DPI -DFUNCTIONAL -I../1800.2-2020.3.2/src -Itb \
  -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-IMPLICIT -Wno-UNOPTFLAT \
  -Wno-PINMISSING -Wno-fatal -MAKEFLAGS "OPT_FAST=-O1 OPT_SLOW=-O0" \
  ../1800.2-2020.3.2/src/uvm_pkg.sv \
  rtl/asic_pkg.sv \
  "$GLS_DIR/ihp_udp_behavioral.sv" \
  "$GLS_DIR/sg13cmos5l_stdcell_verilator.v" \
  "$GLS_DIR/RM_IHPSG13_1P_core_behavioral_bm_bist.v" \
  "$GLS_DIR/RM_IHPSG13_1P_1024x16_c2_bm_bist.v" \
  "$NETLIST" \
  tb/bus_if.sv tb/protocol_test_pkg.sv "$GLS_DIR/gls_tb_top.sv"

"$OBJDIR/Vgls_tb_top" +VECTORS=build/vectors.txt > gls_results.log 2>&1
```

## 4. Run `51888566198` Artifacts

- `tt_submission` (`14.9 MB`) — GDS (`27.3 MB`), OAS, LEF, post-PnR netlist (`tt_um_jane_protocol_asic.v`, `4.9 MB`), nominal SPEF (`31.9 MB`), `stats/metrics.csv`
- `gds_render` (`18.7 MB`) — `gds_render.png` (`18.8 MB`)
- `precheck_reports` (`7 KB`)
- `GDS_logs` (`288.5 MB`)

# Post-PnR Gate-Level Simulation & Signoff Summary

**Author:** Aritra Manna  
**Date:** 2026-12-31  
**Commit:** `345629a`  
**Local Hardening Run:** `local_50mhz_v4` (LibreLane `3.1.0` · **25m 46s** · **exit code `0`**) · **GitHub Actions CI:** [`52878642150`](https://github.com/aritramanna/jane_protocol_asic/actions/runs/52878642150) (**PASS** · `1h 37m 07s`)  
**Process / Tile:** IHP `ihp-sg13cmos5l` · Tiny Tapeout `8×4` tile (`2 × RM_IHPSG13_1P_1024x16_c2_bm_bist` + `1 × RM_IHPSG13_1P_512x32_c2_bm_bist`, `6 KB` total SRAM)

---

## 1. Post-PnR GLS Configuration

Ran directly against the final tapeout-ready post-PnR gate-level netlist (`src/runs/local_50mhz_v4/final/nl/tt_um_jane_protocol_asic.nl.v`) produced by LibreLane `3.1.0` run **`local_50mhz_v4`** (`20 ns` / `50 MHz`, `0` DRC, `0` KLayout DRC, `0` LVS, `0` XOR, `0` Antenna, `0` setup, `0` hold).

| Component | File / Version |
|---|---|
| **DUT Netlist** | `src/runs/local_50mhz_v4/final/nl/tt_um_jane_protocol_asic.nl.v` |
| **SRAM Macro Models** | `RM_IHPSG13_1P_1024x16_c2_bm_bist.v` + `RM_IHPSG13_1P_512x32_c2_bm_bist.v` + `RM_IHPSG13_1P_core_behavioral_bm_bist.v` |
| **Standard-Cell Models** | `sg13cmos5l_stdcell_verilator.v` + `ihp_udp_behavioral.sv` |
| **Testbench / Harness** | `gls_tb_top.sv` (zero-delay functional GLS), `tb/bus_if.sv`, `tb/protocol_test_pkg.sv`, `rtl/asic_pkg.sv` |
| **Simulator / Methodology** | Verilator `5.054` (`--binary --timing -DUVM_NO_DPI -DFUNCTIONAL -DSIM`) · UVM `1800.2-2020.3.2` |
| **Vector Set** | `build/vectors.txt` (`313` directed + randomized protocol cases, `2,570,499` checks) |
| **Compile + Run Time** | **1m 32s** combined (Verilator compile + full 313-case regression) |

### Simulation Result

```text
SUMMARY cases=313 checks=2570499 mismatches=0
UVM_ERROR :    0
UVM_FATAL :    0
```

> **Note on SDF / Timing Checks:** Zero-delay functional GLS proves gate-level equivalence across all synthesized logic, buffers, antenna diodes, and SRAM macros. Real picosecond timing closure is verified across all three PVT corners by OpenSTA (`59-openroad-stapostpnr`) using `RCX`-extracted `SPEF` parasitics (`0` unannotated filtered nets). Corner SDF files are generated in `src/runs/local_50mhz_v4/final/sdf/<corner>/`.

---

## 2. Final Signoff Snapshot (`local_50mhz_v4` · `345629a`)

| Stage | Result |
|---|---|
| **RTL & Coverage** | `313/313` cases · `2,570,499` checks · `0` mismatches · **`264/264` (`100.00%`)** coverage bins |
| **IHP SRAM Macro Sim** | `313/313` cases · `2,570,499` checks · `0` mismatches (`src/*.sv -DSYNTHESIS -DFUNCTIONAL`) |
| **Post-PnR GLS** | **`313/313` cases · `2,570,499` checks · `0` mismatches · `0` `UVM_ERROR` · `0` `UVM_FATAL`** |
| **DRC / LVS / XOR / Antenna** | **`0` DRT DRC · `0` KLayout DRC · `0` LVS · `0` XOR · `0` Antenna (`0` nets, `0` pins) · `0` disconnected pins** |
| **Utilization / Wirelength** | **`50.30%`** total (`37.47%` stdcell, `81,903` instances) · **`1.652 m`** (`1,651,825 µm`) · **`11.76 mW`** typ |

### Multi-Corner Static Timing Analysis (Signoff Period: `20 ns` / `50 MHz`)

| Corner | Setup Slack | Implied Max Fmax | Hold Slack |
|---|---:|---:|---:|
| **Slow** (`1.08V`, `125°C`) | **`+2.47 ns`** (`2.4726 ns`) | **`57.05 MHz`** | **`+0.600 ns`** (`0.5996 ns`) |
| **Typical** (`1.20V`, `25°C`) | **`+8.81 ns`** (`8.8116 ns`) | **`91.20 MHz`** | **`+0.283 ns`** (`0.2825 ns`) |
| **Fast** (`1.32V`, `-40°C`) | **`+11.22 ns`** (`11.2210 ns`) | **`138.89 MHz`** | **`+0.103 ns`** (`0.1033 ns`) |

- **Setup violations:** **`0`** across all corners
- **Hold violations:** **`0`** across all corners

---

## 3. Previous Passing Baseline Reference

- **GitHub Actions `51958369197` (`124cf2a`, `40 ns` / `25 MHz`):** 1-stage unpipelined baseline (`3 × 1024×16`), `310/310` GLS PASS (`2,364,320` checks), `50.18%` util, `1.909 m` wirelength, `34.18 MHz` slow / `55.16 MHz` typ / `86.44 MHz` fast.
- **GitHub Actions `51888566198` (`a1582f7`):** `301/301` GLS PASS (`2,364,115` checks), `50.05%` util, `1.937 m` wirelength, `+2.98 ns` slow-corner setup slack (`~27.0 MHz`).

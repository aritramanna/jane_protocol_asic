# Post-PnR Gate-Level Simulation & Signoff Summary

**Author:** Aritra Manna  
**Date:** 2026-12-26  
**Commit:** `124cf2a` (`124cf2afbbc4aa9538e8366ddf9d7ec62bded06b`)  
**GitHub Actions Run:** [`51958369197`](https://github.com/aritramanna/jane_protocol_asic/actions/runs/51958369197) (`gds` job `160645755090`: **1h 51m 21s** · `precheck` job `160686800550`: **8m 51s**)  
**Process / Tile:** IHP `ihp-sg13cmos5l` · Tiny Tapeout `8×4` tile (`3 × RM_IHPSG13_1P_1024x16_c2_bm_bist`, 6 KB total SRAM — *historical baseline; current RTL updates `trace_memory` to `RM_IHPSG13_1P_512x32_c2_bm_bist` + 2-stage `IF|EX` pipeline + `trace_ts_sat` pending new CI netlist*)

---

## 1. Post-PnR GLS Configuration

Ran directly against the final tapeout-ready post-PnR gate-level netlist (`tt_um_jane_protocol_asic.v`) extracted from the passing `tt_submission` artifact of GitHub Actions run **`51958369197`** (`124cf2a`, includes `BUG-28`–`BUG-34` fixes).

| Component | File / Version |
|---|---|
| **DUT Netlist** | `tt_um_jane_protocol_asic.v` (post-PnR, run `51958369197`) |
| **SRAM Macro Model** | `RM_IHPSG13_1P_1024x16_c2_bm_bist.v` + `RM_IHPSG13_1P_core_behavioral_bm_bist.v` |
| **Standard-Cell Models** | `sg13cmos5l_stdcell_verilator.v` + `ihp_udp_behavioral.sv` |
| **Testbench / Harness** | `gls_tb_top.sv` (`28 ns` clock, passive pin-safety assertion), `tb/bus_if.sv`, `tb/protocol_test_pkg.sv`, `rtl/asic_pkg.sv` |
| **Simulator / Methodology** | Verilator `5.054` (`--binary --timing --assert -DUVM_NO_DPI -DFUNCTIONAL`) · UVM `1800.2-2020.3.2` |
| **Vector Set** | `build/vectors.txt` (`310` directed + randomized protocol cases, `2,364,320` checks) |
| **Compile + Run Time** | **1 m 30 s** combined (Verilator compile + full 310-case regression) |

### Simulation Result

```text
SUMMARY cases=310 checks=2364320 mismatches=0
UVM_WARNING :    2   (standard UVM_NO_DPI notices)
UVM_ERROR   :    0
UVM_FATAL   :    0
```

---

## 2. Final Signoff Snapshot (`51958369197` · `124cf2a`)

| Stage | Result |
|---|---|
| **RTL & Coverage** | `310/310` cases · `2,364,320` checks · `0` mismatches · **`262/262` (`100.00%`)** coverage bins |
| **IHP SRAM Macro Sim** | `310/310` cases · `2,364,320` checks · `0` mismatches (`src/*.sv -DSYNTHESIS -DFUNCTIONAL`) |
| **Post-PnR GLS** | **`310/310` cases · `2,364,320` checks · `0` mismatches · `0` `UVM_ERROR` · `0` `UVM_FATAL`** |
| **DRC / LVS / Precheck** | `0` Routing DRC · `0` KLayout DRC · `0` XOR · `0` Antenna (`0` nets, `0` pins) · `Circuits match uniquely.` · Precheck **PASS** |
| **Utilization / Wirelength** | **`50.18%`** total (`37.33%` stdcell, `44.9%` pre-CTS / `20,675` instances / `522,758.9 µm²`) · **`1.909 m`** (`1,908,751 µm`, max net `1,685 µm`) |
| **GRT Congestion** | `Metal3`: **`57.23%`** (`0/0/0` overflow) · `global_route__wirelength`: `2,346,969 µm` |

### Multi-Corner Static Timing Analysis (Signoff Period: `40 ns` / `25 MHz`)

| Corner | Setup Slack | Implied Max Fmax | Hold Slack |
|---|---:|---:|---:|
| **Slow** (`1.08V`, `125°C`) | **`+5.79 ns`** (`5.7888 ns`) | **`~29.2 MHz`** | **`+0.591 ns`** (`0.5909 ns`) |
| **Typical** (`1.20V`, `25°C`) | **`+15.64 ns`** (`15.6378 ns`) | **`~41.0 MHz`** | **`+0.277 ns`** (`0.2770 ns`) |
| **Fast** (`1.32V`, `-40°C`) | **`+21.34 ns`** (`21.3405 ns`) | **`~53.6 MHz`** | **`+0.084 ns`** (`0.0836 ns`) |

- **Setup violations:** None (`No setup violations found`)
- **Hold violations:** None (`No hold violations found`)

---

## 3. Previous Passing Baseline Reference

- **Run `51888566198` (`a1582f7`):** `301/301` GLS PASS (`2,364,115` checks), `50.05%` util, `1.937 m` wirelength, `+2.98 ns` slow-corner setup slack (`~27.0 MHz`). Superseded by **`51958369197` (`124cf2a`)** with `BUG-28`–`BUG-34` fixes and improved timing (`+5.79 ns` slow / `+15.64 ns` typ / `+21.34 ns` fast).

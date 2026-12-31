# Bug Log — `jane_protocol_asic`

Chronological and categorized record of all major silicon, gate-level simulation (GLS), timing/PnR/PDN, RTL/functional, CDC, and verification/tooling bugs discovered and resolved over the course of the project.

---

## 1. Silicon / Gate-Level Simulation (GLS) Bugs

### BUG-01 — 2-Cycle SRAM Read Latency in `src/word_ram.sv`
- **Where:** `src/word_ram.sv` (synthesis wrapper around `RM_IHPSG13_1P_256x16_c2_bm_bist`)
- **Found in:** GitHub Actions GLS run `51670975902` (failed **244 / 253** tests)
- **Fixed in:** Commit `0898a59` (and carried forward to `RM_IHPSG13_1P_1024x16_c2_bm_bist`)
- **Root Cause:** The behavioral `RM_IHPSG13_1P_*_c2_bm_bist` macro already registers `A_DOUT` on `posedge A_CLK` (1-cycle synchronous read latency) and holds its previous value during writes (`A_WEN=1, A_REN=0`). Adding an extra `always_ff` output register inside `src/word_ram.sv` doubled the latency to **2 cycles**, causing instruction fetch, data reads, and `stream_tx` reads to miss by one clock on the gate-level netlist.
- **Fix:** Wired `.A_DOUT(read_data)` directly out of the SRAM macro with no extra pipeline register. Verified against the official IHP behavioral macro model (`-DSYNTHESIS -DFUNCTIONAL`).
- **Status:** Fixed and verified. (Do not submit GDS artifacts from run `51670975902`.)

---

## 2. Timing, Place-and-Route (PnR), and Power Delivery (PDN) Bugs

### BUG-02 — 1-Cycle SRAM Slow-Corner Timing Regression
- **Where:** `src/config.json` (`CLOCK_PERIOD`)
- **Found in:** GitHub Actions GDS runs `51814848931`, `51820341875`, `51820862907`
- **Fixed in:** Commit `1235038` (and updated to `40` ns for `3 × 1024×16`)
- **Root Cause:** Removing the erroneous extra SRAM output register in BUG-01 exposed the real single-cycle `clk → A_DOUT → decode/exec` critical path inside the original `28 ns` clock period. `nom_slow` Fmax dropped from ~36.74 MHz to ~29.08–30.87 MHz.
- **Fix:** Raised `CLOCK_PERIOD` from `28 ns` → `36 ns` (for `2 × 256×16` on `r8_safe_branch`) and to `40 ns` (`25 MHz`) for the `3 × 1024×16` upgrade (`info.yaml` updated to `clock_hz: 25000000`).
- **Status:** Fixed.

### BUG-03 — Detailed Routing (DRT) Congestion Stall
- **Where:** `src/config.json` (`PL_TARGET_DENSITY_PCT`, `DRT_OPT_ITERS`)
- **Found in:** GitHub Actions GDS run `51400160132`
- **Fixed in:** Commits `04ee232`, `c308e5e`
- **Root Cause:** `PL_TARGET_DENSITY_PCT: 60` with `GRT_ALLOW_CONGESTION: 1` caused OpenROAD DRT to stall for **5h 36m** chasing 3 persistent `Metal2` violations.
- **Fix:** Lowered `PL_TARGET_DENSITY_PCT` to `50` and added explicit `DRT_OPT_ITERS` cap.
- **Status:** Fixed.

### BUG-04 — Global Routing (GRT) Fast-Fail with `GRT_ALLOW_CONGESTION: 0`
- **Where:** `src/config.json` (`GRT_ALLOW_CONGESTION`)
- **Found in:** GitHub Actions GDS run `51467224411`
- **Fixed in:** Commit `c308e5e`
- **Root Cause:** Setting `GRT_ALLOW_CONGESTION: 0` caused OpenROAD global routing to abort after 9 minutes with `[GRT-0116]` on `Metal3` around the SRAM channels.
- **Fix:** Restored `GRT_ALLOW_CONGESTION: 1` paired with `PL_TARGET_DENSITY_PCT: 50` and a bounded `DRT_OPT_ITERS`.
- **Status:** Fixed.

### BUG-05 — Post-DRT Antenna Re-Route Timeout
- **Where:** `.github/workflows/gds.yaml` (`timeout-minutes`)
- **Found in:** GitHub Actions GDS run `51469291101`
- **Fixed in:** Commit `29ede3a`
- **Root Cause:** Post-DRT antenna repair triggered a re-route that exceeded the 90-minute workflow timeout with 173 violations remaining.
- **Fix:** Increased GDS workflow timeout to `360` minutes (`timeout-minutes: 360`).
- **Status:** Fixed.

### BUG-06 — Precheck Power-Port Distance-to-Edge Violations
- **Where:** `src/odb_stripes.py` / `VPWR` & `VGND` LEF pins
- **Found in:** GitHub Actions Precheck run `51513695010`
- **Fixed in:** Commit `e8cc7f8` (superseded by `004c504`)
- **Root Cause:** Tiny Tapeout precheck reported **162 LEF errors** (`VGND`: 82, `VDPWR`: 80) because power stripes terminated more than `10 µm` from the die boundary.
- **Fix:** Added custom `odb_stripes.py` hook to extend `Metal4` power stripes toward the die edge (then pulled back `5.0 µm` in BUG-07 to satisfy both edge rules and IO clearance).
- **Status:** Fixed.

### BUG-07 — `Metal4` Stripe Extension Shorting `uo_out` IO Pins
- **Where:** `src/odb_stripes.py`
- **Found in:** GitHub Actions GDS run `51539499979`
- **Fixed in:** Commit `004c504`
- **Root Cause:** Extending `Metal4` power stripes all the way (`0 µm`) to the die edge shorted `uo_out[2]` and `uo_out[4]` to power, causing **20 DRT, 4 KLayout DRC, and 24 LVS errors**.
- **Fix:** Stopped `Metal4` power stripes `5.0 µm` inside the die edges.
- **Status:** Fixed.

### BUG-08 — `odb_stripes.py` `UnboundLocalError` on `dbu`
- **Where:** `src/odb_stripes.py`
- **Found in:** GitHub Actions GDS run `51573468520`
- **Fixed in:** Commit `9da0b63`
- **Root Cause:** Variable `dbu` was referenced before assignment during PDN hook execution.
- **Fix:** Reordered `dbu` initialization ahead of its first use.
- **Status:** Fixed.

### BUG-09 — False IR-Drop Report Failures (`PSM-0043` / `PSM-0069`)
- **Where:** `src/config.json` (`RUN_IRDROP_REPORT`)
- **Found in:** GitHub Actions GDS run `51649812143`
- **Fixed in:** Commit `6729e7b`
- **Root Cause:** Enabling `RUN_IRDROP_REPORT: true` triggered false `PSM-0043`/`PSM-0069` errors on intentional `Metal4` SRAM power-stripe overlaps.
- **Fix:** Reverted `RUN_IRDROP_REPORT: false`.
- **Status:** Fixed.

### BUG-10 — Early Termination at `DRT_OPT_ITERS: 20`
- **Where:** `src/config.json` (`DRT_OPT_ITERS`)
- **Found in:** GitHub Actions GDS run `51831730511` (`1235038`)
- **Fixed in:** Current uncommitted `3 × 1024×16` update (`src/config.json`)
- **Root Cause:** Setup timing, Hold timing, KLayout DRC, and Netgen LVS all passed, but detailed routing stopped early at iteration 20 leaving **6 routing DRC errors**.
- **Fix:** Increased `DRT_OPT_ITERS` from `20` → `40`.
- **Status:** Updated locally; pending next GDS run.

### BUG-11 — High Sequencer Destination Decode Fanout
- **Where:** `rtl/sequencer.sv` / `src/sequencer.sv`
- **Fixed in:** Commit `fbd2cfb`
- **Root Cause:** Wide destination register decode mux created excessive fanout/timing pressure during synthesis and PnR.
- **Fix:** Refactored destination decode logic to reduce fanout.
- **Status:** Fixed.

---

## 3. Functional, RTL, and CDC Bugs

### BUG-12 — Stream DMA Address Truncation at 256 Words (`index[11:4]`)
- **Where:** `rtl/stream_tx.sv:99`, `rtl/stream_rx.sv:232` (and matching `src/` copies)
- **Found in:** Deep RTL audit after upgrading `DMEM` from `256×16` → `1024×16`
- **Root Cause:** While `end_address` bounds checking was widened for `ADDR_W=10` (up to `16,384` bits / `1,024` words), the word-offset calculation remained hardcoded as `{{(ADDR_W-8){1'b0}}, index[11:4]}`. Any TX or RX transfer longer than **4,096 bits (256 words)** silently wrapped back to `PROF_BASE + 0` instead of accessing words `256..1023`.
- **Fix:** Replaced `{{(ADDR_W-8){1'b0}}, index[11:4]}` with `index[ADDR_W+3:4]` in both `rtl/` and `src/` copies. Added targeted regression tests `stream_tx_over_256_words` and `stream_rx_over_256_words` (4,112 bits / 257 words).
- **Status:** Fixed and verified.

### BUG-13 — Combinational Loop on `config_write` → `set_code_page`
- **Where:** `rtl/protocol_asic.sv` (and `src/protocol_asic.sv`)
- **Found in:** Verilator `-Wall` (`UNOPTFLAT`) during `3 × 1024×16` paging implementation
- **Root Cause:** Driving `sequencer.set_code_page` from combined `config_write` (which includes firmware `CSRW` writes via `sequencer.retire`) formed a zero-cycle combinational loop: `config_write → set_code_page → sequencer.next_imem_addr → retire → csr_write → config_write`.
- **Fix:** Restricted `set_code_page` strictly to `host_config_write` (host/SWD writes when halted).
- **Status:** Fixed.

### BUG-14 — Unsynchronized `ui_in[7:3]` Readback in `CSR 13` (`CDC-1`)
- **Where:** `rtl/protocol_asic.sv` (and `src/protocol_asic.sv`)
- **Found in:** Dedicated CDC/RDC audit
- **Root Cause:** `CSR 13` sampled raw asynchronous external input pads `ui_in[7:3]` directly in the `clk` domain with no synchronizer, creating metastability risk on host/firmware reads.
- **Fix:** Added a 5-bit 2-FF synchronizer (`ui_meta → ui_sync`) clocked by `clk` with async reset `reset_n`, and routed `ui_sync` to `CSR 13`. Added `debug_cdc_ui_sync` test.
- **Status:** Fixed.

### BUG-15 — 1-Cycle Breakpoint Stream-Freeze Lag (`FUNC-1`)
- **Where:** `rtl/sequencer.sv`, `rtl/protocol_asic.sv` (and `src/` copies)
- **Found in:** Dedicated functional/CDC audit
- **Root Cause:** `freeze` only asserted when `paused || (running && pause_req)`. When a hardware breakpoint fired (`brk_hit`), `stream_tx` / `stream_rx` advanced for **one extra cycle** during the `running → paused` transition.
- **Fix:** Exposed `brk_hit_out` from `sequencer` and updated `freeze = paused || (running && (pause_req || brk_hit_out))`. Added `debug_breakpoint_stream_freeze` test.
- **Status:** Fixed.

### BUG-16 — `csr_addr` Masking for 16-Register ISA
- **Where:** `rtl/protocol_asic.sv` (and `src/protocol_asic.sv`)
- **Found in:** 16-reg (`R0–R15`) ISA refactor (`78ad3e7`)
- **Root Cause:** Widening register fields from 3 bits to 4 bits shifted instruction field boundaries, requiring `csr_addr` to mask cleanly to the 7-bit `insn[CSR_ADDR_W-1:0]` immediate field so firmware CSR accesses do not alias into upper bits.
- **Fix:** Explicit `CSR_ADDR_W`-width slicing for `csr_addr` and `OP_MEM` offset checks (`3`-bit offset; updated `usb_token_*` firmware words accordingly).
- **Status:** Fixed.

### BUG-17 — Negative Replication Width in `stream_tx` / `stream_rx` `end_address`
- **Where:** `rtl/stream_tx.sv`, `rtl/stream_rx.sv`
- **Found in:** `ADDR_W=10` parameterization upgrade
- **Root Cause:** Zero-extension formula `{ADDR_W+5-DATA_W{1'b0}}` became negative when `ADDR_W + 4` reached `DATA_W`.
- **Fix:** Widened `end_address` to `logic [DATA_W:0]` (17 bits) and compared against `(DATA_W+1)'(1 << (ADDR_W + 4))`.
- **Status:** Fixed.

### BUG-18 — `logic x = expr;` Time-0 Initialization Trap After `wire → logic` Refactor
- **Where:** Multiple `rtl/*.sv` files
- **Found in:** Lint/simulation check during `78ad3e7` refactor
- **Root Cause:** Replacing `wire x = expr;` with `logic x = expr;` turned continuous assignments into **one-time time-0 variable initializers**, freezing signals at their initial value.
- **Fix:** Converted all 105 affected declarations to explicit `logic x;` followed by `assign x = expr;`.
- **Status:** Fixed.

---

## 4. Synthesis Compatibility, Lint, and Verification / Tooling Bugs

### BUG-19 — Yosys Package/Indexing Incompatibilities
- **Where:** `rtl/asic_pkg.sv`, `rtl/protocol_asic.sv`, `rtl/swd_target.sv`, `rtl/stream_*.sv`
- **Fixed in:** Commits `db80583`, `79e0da7`, `7b3af09`, `2a8126b`, `3dd84eb`, `89dc3e3`
- **Root Cause:** Yosys rejected unpacked array profile indexing, certain implicit function return forms (`profile_mask`, `crc_step`, `dp_read`), and unqualified package references during synthesis.
- **Fix:** Packed profile words into flat vectors with explicit `+:` slices, used explicit function return variables, and ensured clean package scoping compatible with both Verilator and Yosys.
- **Status:** Fixed.

### BUG-20 — Verilator `-Wall` Lint Warnings (`UNUSEDSIGNAL`, `IMPORTSTAR`, `VARHIDDEN`, `WIDTHEXPAND`, `PINCONNECTEMPTY`)
- **Where:** `rtl/*.sv`, `rtl/asic_pkg.sv`
- **Fixed in:** Commit `04ee232` (`UNUSEDSIGNAL` on `cfg`) and commit `78ad3e7` + `3 × 1024×16` update
- **Root Cause:** Top-level `import asic_pkg::*;` polluted `$unit` and triggered `IMPORTSTAR`/`VARHIDDEN`; unused `next_pc` port caused `PINCONNECTEMPTY`; untyped integer literals (`CRC_W - width`, `REGS_BASE`) triggered `WIDTHEXPAND`; unused bits of `cfg` triggered `UNUSEDSIGNAL`.
- **Fix:** Moved `import asic_pkg::*;` inside module bodies, removed unused `next_pc` port, added explicit casts (`32'(width)`, `COUNT_W'(...)`, `32'h0000_0100`), and scoped `verilator lint_off UNUSEDSIGNAL` strictly to `cfg`.
- **Status:** Fixed (`make lint -Wall`: 0 warnings, 0 errors).

### BUG-21 — Earlier Doc/TB/Python Tooling Issues
- **`docs/sequencer_readable.sv`:** Missing `logic [7:0] dst_sel;` declaration in readability copy.
- **`gls_tb_top.sv`:** Incorrect `oe[7]` assertion during SWD halt test.
- **Python 3.9 compatibility:** System `/usr/bin/python3` (3.9.6) lacked `int.bit_count()`; standardized on `/opt/homebrew/bin/python3.12` for regression generation.
- **Firmware test alignment fixes (`78ad3e7` / `3 × 1024×16`):**
  - `spi_xfer_subroutine`: 1-cycle shift (`OUT P1 + DELAY 4 = 5` clocks, not 4).
  - `usb_token_*`: `LD R1,R7,9/10` overflowed 3-bit offset in 16-reg ISA; relocated payload words `8,9,10 → 4,5,6`.
  - `debug_live_clear`: updated opcode expectation `0x140b → 0x120b`.
  - `trace_buffer_edges`: added 3 `NOP` settle cycles after reset so initial `0xFF → 0x00` pad drop was not logged.
  - `stream_tx_high_dmem_base`: wrote `DMEM[600]` inside program prior to `START TX,0` (host writes while running are ignored).
  - `debug_cdc_ui_sync`: accounted for `SWCLK` (`ui_in[3] = 1`) during `CSRR R0,13` (`0x03`, not `0x02`).

### BUG-22 — `CSR 29` (`CSR_TRACE_PTR`) Marked Writable in `debug_control.sv`
- **Where:** `rtl/debug_control.sv:133`, `src/debug_control.sv:133`
- **Found in:** Final pre-tapeout line-by-line audit
- **Root Cause:** `CSR_TRACE_PTR` (`29`) is read-only in `protocol_asic.sv`, but `debug_control.sv` permitted writes across `24..30`, allowing SWD writes to `0x303A` to return `OK` and silently discard instead of returning `FAULT`.
- **Fix:** Restricted write access to `(host_address >= 24 && host_address <= 28) || host_address == 30`. Added `debug_csr_rw_access` SWD test verifying R/W masks, read-only `FAULT` responses across the CSR map (including `CSR 29` and `CSR 31`), and unmapped `CSR 160` rejection.
- **Status:** Fixed and verified.

### BUG-23 — 42 Chained Range-Select Errors Rejected by `slang` (LibreLane SV Frontend)
- **Where:** `rtl/bit_engine.sv`, `rtl/protocol_asic.sv`, `rtl/stream_tx.sv`, `rtl/stream_rx.sv` (and matching `src/` copies)
- **Found in:** Local `oss-cad-suite` `slang 12.1.0` elaboration check (`-DSYNTHESIS --top tt_um_jane_protocol_asic`)
- **Root Cause:** IEEE 1800 SystemVerilog forbids chaining a bit/part select directly after a range select (`cfg[(PROF_X*DATA_W) +: 16][hi:lo]` and `profiles[slot][0 +: DATA_W][NUM_PINS-1:0]`). Verilator accepted it leniently, but `slang` (used by LibreLane/`ttihp27a`) fails with **42 errors** (`cannot chain select expressions after a range select`).
- **Fix:** Replaced all 42 chained selects with single indexed part-selects/bit-selects (`cfg[(PROF_X*DATA_W) + lo +: width]`, `cfg[(PROF_X*DATA_W) + b]`, and `profiles[slot][NUM_PINS-1:0]`) across both `rtl/` and `src/`.
- **Status:** Fixed and verified (`slang 12.1.0`: **0 errors, 0 warnings**; Verilator `-Wall`: **0 errors, 0 warnings**).

### BUG-24 — LibreLane Classic Yosys Rejected `import asic_pkg::*;` in `src/*.sv`
- **Where:** `src/bit_engine.sv`, `src/protocol_asic.sv`, `src/sequencer.sv`, `src/stream_rx.sv`, `src/stream_tx.sv`, `src/swd_target.sv`
- **Found in:** GitHub Actions GDS run `51856401861` (`e428c25`) — failed at synthesis in ~2 min (`src/bit_engine.sv:54: ERROR: syntax error, unexpected TOK_IMPORT`)
- **Root Cause:** Tiny Tapeout `tt-gds-action@ttihp27a` (LibreLane) parses `src/*.sv` with classic Yosys (`read_verilog -sv`), not `yosys-slang`. Classic Yosys rejects `import asic_pkg::*;` inside module bodies.
- **Fix:** Removed `import asic_pkg::*;` from the 6 `src/*.sv` synthesis copies and qualified package references with `asic_pkg::` (matching earlier commit `7b3af09`), leaving `rtl/*.sv` clean.
- **Status:** Fixed and verified (`yosys 0.72+113` `read_verilog -sv -DSYNTHESIS; hierarchy -check; proc; check -assert`: **RC=0**; `slang 12.1.0`: **0 errors, 0 warnings**).

### BUG-25 — `Metal3` Congestion & `DRT-0218` Disconnected Guide on `3 × 1024×16` Floorplan
- **Where:** `src/config.json` (SRAM macro `location`)
- **Found in:** GitHub Actions GDS run `51856968363` (`0edd029`) — failed in 16.5 min at Detailed Routing (`[ERROR DRT-0218] Guide is not connected to design for net _23340_`)
- **Root Cause:** Synthesis, Floorplan (`652,279.8 µm²` / **`56.0%`** core utilization, `30,011` instances), PDN (`ExtendPowerStripes` powered all 3 macros: 2/2/2 pairs each), Placement (`GPL` auto-adjusted `0.50 → 0.51`), and CTS all succeeded, but bunching the three `236.8 × 336.46 µm` SRAMs on the left half (`x = 20.0, 340.0, 660.0`, `83.2 µm` gaps, `y = 3.78` below `Core BBox` `yMin = 15.12`) choked `Metal3` at **`103.55%`** usage (**`30,504` overflow**, `4.66 m` wirelength) and produced a disconnected guide.
- **Fix:** Spread the 3 macros evenly across the `1724.16 µm` die on exact routing/site/row grids inside `Core BBox` (`y = 18.9` = `5 × 3.78` = `45 × 0.42`; `x = 120.0, 696.0, 1320.0`, all exact multiples of `0.48`), opening **`339.2 µm`** and **`387.2 µm`** stdcell channels.
- **Status:** Superseded by BUG-26 (spreading increased horizontal `Metal3` demand).

### BUG-26 — Spreading Macros Worsened `Metal3` Overflow; Default `34%` `GRT_ADJUSTMENT` Starved `GRT`
- **Where:** `src/config.json` (`GRT_ADJUSTMENT` and SRAM `location`)
- **Found in:** GitHub Actions GDS run `51872016598` (`dc01e4b`) — failed at Detailed Routing (`[ERROR DRT-0218] Guide is not connected to design`)
- **Root Cause:** `Metal3` is the **only horizontal routing layer** on `ihp-sg13cmos5l`. Spreading the 3 SRAMs apart raised `Metal3` overflow from `30,504` (`103.55%`) to `46,368` (`107.55%`). Meanwhile, LibreLane's default `GRT_ADJUSTMENT` threw away **`34.09%`** (`107,778` of `316,166` original tracks), even though actual `Metal3` demand (`215k–224k`) is only **~68–71%** of real `Metal3` capacity.
- **Fix:** Clustered the 3 SRAMs cleanly on the left inside `Core BBox` (`x = 24.0, 288.0, 552.0`, `y = 18.9`, exact `0.48`/`3.78`/`0.42` grids, keeping a contiguous `929.6 µm` right stdcell block) and set `"GRT_ADJUSTMENT": 0.15` to unlock ~47k `Metal3` tracks.
- **Status:** Cleared `GRT` and `DRT-0218`, then stalled in DRT (see BUG-27).

### BUG-27 — `Metal3` DRT Saturation (~50k Violations, ~35–40 min/iter) from Sequencer Mux Bloat & 4 Profile Banks
- **Where:** `rtl/sequencer.sv` (6 parallel 16:1 regfile read muxes + 4 writeback trees) and `rtl/protocol_asic.sv` (`NUM_PROFILES = 4`, 2,048 profile FFs + 512-bit 4:1 mux)
- **Found in:** GitHub Actions GDS run `51874180557` (`658b422`, cancelled after 2h 02m) — Iter 0: `103,558` violations (`51,550` `Metal3`, `1.59 m` horizontal wire, `41m 22s`); Iter 1: `75,539` violations (`50,006` `Metal3`, `35m 21s`)
- **Root Cause:** Yosys `stat` showed `sequencer` alone accounted for `1,990 / 4,329` cells (**46%**), `1,362 / 2,225` `$mux` (**61%**), and `123 / 140` `$pmux` (**88%**), while `protocol_asic` held `2,048` profile FFs driving a 512-bit 4:1 mux into 3 engines — saturating the single horizontal routing layer (`Metal3`).
- **Fix (commit `a1582f7`):**
  1. Refactored `sequencer.sv` to **2 shared read ports** (`rd_idx_a`/`rd_idx_b`, keeping `debug_data` for live reads) and **1 shared writeback port** (`wr_en`/`wr_idx`/`wr_data`).
  2. Reduced **`NUM_PROFILES` from `4` → `2`** (`PROFILE_END = 96`, saving `1,024` FFs and shrinking the 512-bit mux from `4:1 → 2:1`).
  - **Measured Yosys impact:** total cells `4,329 → 3,277` (**`-24.3%`**), `sequencer` `1,990 → 1,328` (**`-33.3%`**), `protocol_asic` `1,102 → 712` (**`-35.4%`**), `$mux` `2,225 → 1,535` (**`-31.0%`**), `$pmux` `140 → 47` (**`-66.4%`**), wire bits `33,180 → 25,240` (**`-23.9%`**).
- **Status:** **FIXED & SIGNED OFF** in GitHub Actions run **`51888566198`** (`a1582f7`): `gds` PASS (`1h 15m 18s`), `precheck` PASS (`8m 22s`), `20,885` instances, `50.05%` total util (`37.17%` stdcell, `44.7%` pre-CTS), GRT `Metal3` `58.09%` (`0/0/0` overflow), DRT converged `28,814 → 0`, `1.937 m` wirelength, `0` DRC/LVS/XOR/Antenna errors, STA clean at `40 ns` (`+2.98 ns` slow / `+14.01 ns` typ / `+20.45 ns` fast / `+80 ps` hold), guarded Yosys formal LEC `SUCCESS!` on `sequencer.sv`, and `301/301` post-PnR GLS PASS (`2,364,115` checks, `0` mismatches).

---

## 5. Final Deep Functional Audit Fixes (`BUG-28`–`BUG-34`)

Identified during the line-by-line Extra-High RTL review and regression-verified on **both `rtl/*.sv` and `src/*.sv` (with IHP `RM_IHPSG13_1P_1024x16_c2_bm_bist` macro model)** across **`310/310` cases / `2,364,320` checks / `0` mismatches / `262/262` (`100.00%`) coverage bins**, plus `verilator --lint-only -Wall`, `slang 12.1.0`, and classic `Yosys 0.72+113` (`RC=0`, `$mux` `1,535 → 1,544`, `$pmux` `47 → 47`).

### BUG-28 — Manchester RX Drops a Bit at `PROF_PERIOD == 4` with Resync Enabled
- **Severity:** Medium
- **Where:** `rtl/stream_rx.sv` / `src/stream_rx.sv` (`invalid`)
- **Root Cause:** For `coding == 2` (Manchester) and `PROF_PERIOD == 4`, `midpoint = 2`, `quarter = 1`, `sample_now = (phase == 3)`. With `PROF_CORRECT != 0`, an early midpoint transition at `phase == 1` shrank `period` to `3`, ending the cell at `phase == 2` **before `phase == 3` ever fired**.
- **Fix:** Added `(coding == 2 && cfg[(PROF_PERIOD*DATA_W) +: 16] == 4 && cfg[(PROF_CORRECT*DATA_W) +: 16] != 0)` to `invalid` (keeps `period == 4` with `correct == 0` valid).
- **Tests:** `stream_rx_manch_p4_correct_err`, `stream_rx_manch_p4_fixed_ok`.
- **Status:** Fixed and verified.

### BUG-29 — `RX_END_ZERO` Hangs if `PROF_PERIOD >= 32768` with `PROF_TAIL = 1`
- **Severity:** Medium
- **Where:** `rtl/stream_rx.sv` / `src/stream_rx.sv` (`invalid`, `RX_END_ZERO`)
- **Root Cause:** `invalid` checked only `PROF_PERIOD < 4`. In `RX_END_ZERO`, `phase + 1'b1 == PROF_PERIOD * 2` widened the RHS to 32 bits while `phase` is 16 bits (max `65536`), hanging for `PROF_PERIOD >= 32769`; `PROF_PERIOD + midpoint` also wrapped for `>= 43691`.
- **Fix:** Added `(cfg[PROF_TAIL*DATA_W] && cfg[(PROF_PERIOD*DATA_W) +: 16] >= 16'd32768)` to `invalid`.
- **Test:** `stream_rx_tail_period_ovf_err`.
- **Status:** Fixed and verified.

### BUG-30 — 16-bit `period` / `sample_at` Wrap Near `16'hFFFF` During Resync
- **Severity:** Low-Medium
- **Where:** `rtl/stream_rx.sv`, `rtl/bit_engine.sv` (and `src/` copies)
- **Root Cause:** `PROF_PERIOD + 1'b1` (`stream_rx`) and `period + late_adjust` / `sample_at + late_adjust` (`bit_engine`) wrapped modulo `65536` when `PROF_PERIOD` approached `16'hFFFF` with `PROF_CORRECT != 0`.
- **Fix:** Added `(cfg[(PROF_CORRECT*DATA_W) +: 16] != 0 && cfg[(PROF_PERIOD*DATA_W) +: 16] == 16'hffff)` to `stream_rx.invalid`, and `(cfg[(PROF_CORRECT*DATA_W) +: 16] != 0 && cfg[(PROF_PERIOD*DATA_W) +: 16] > 16'hffff - cfg[(PROF_CORRECT*DATA_W) +: 16])` to `bit_engine.fault`.
- **Tests:** `stream_rx_resync_period_max_err`, `bit_engine_resync_period_ovf_fault`.
- **Status:** Fixed and verified.

### BUG-31 — `bit_engine` Missing `PROF_CRC` Width Guard (`width == 0 || width > 32`)
- **Severity:** Low
- **Where:** `rtl/asic_pkg.sv` / `src/asic_pkg.sv` (`crc_step()`)
- **Root Cause:** `bit_engine` passed `PROF_CRC[5:0]` (`0..63`) directly to `crc_step()`. For `width > 32`, `32 - width` shifted right by a huge unsigned value, forcing `width_mask = 0` and silently zeroing `crc`.
- **Fix:** Guarded `crc_step()` to return `state_in` unchanged when `width == 0 || width > 32` (zero combinational-loop risk for both armed and unarmed `bit_engine`).
- **Test:** `bit_engine_crc_bad_width_safe`.
- **Status:** Fixed and verified.

### BUG-32 — Infinite Stuff-Bit Loop When `PROF_STUFF[7:0] == 1`
- **Severity:** Medium
- **Where:** `rtl/stream_tx.sv`, `rtl/stream_rx.sv` (and `src/` copies)
- **Root Cause:** A stuffing run limit of `1` caused every physical bit in `stream_tx` to set `insert = 1` (never advancing `index`) and every bit in `stream_rx` to set `pending <= 1`.
- **Fix:** Added `cfg[(PROF_STUFF*DATA_W) +: 8] == 8'd1` to `invalid` in both `stream_tx` and `stream_rx`.
- **Tests:** `stream_tx_stuff_one_err`, `stream_rx_stuff_one_err`.
- **Status:** Fixed and verified.

### BUG-33 — Non-Manchester `stream_rx` Silently Dropped Bit 0 When `PROF_SAMPLE == 0`
- **Severity:** Medium
- **Where:** `rtl/stream_rx.sv` / `src/stream_rx.sv` (`invalid`)
- **Root Cause:** `RX_ARM_RX → RX_RECEIVE` initializes `phase <= 1`, so `sample_now` (`phase == 0`) never fired on the first bit cell for non-Manchester profiles (`coding != 2`).
- **Fix:** Added `(coding != 2 && cfg[(PROF_SAMPLE*DATA_W) +: 16] == 0)` to `stream_rx.invalid` (Manchester profiles still allow `PROF_SAMPLE == 0` since they sample at `midpoint + quarter`).
- **Test:** `stream_rx_sample_zero_err`.
- **Status:** Fixed and verified.

### BUG-34 — `stream_rx` Post-Packet Drain Cell Flagged False Errors / Updated `pending` on Idle Bus
- **Severity:** Medium-High (caught by `stream_rx_manch_p4_fixed_ok`)
- **Where:** `rtl/stream_rx.sv:214` / `src/stream_rx.sv:213`
- **Root Cause:** After receiving the last bit (`index == PROF_SIZE`), `stream_rx` stays in `RX_RECEIVE` for one extra drain cell so `ram_write` commits cleanly. During that idle cell, `sample_now` still executed—flagging bogus Manchester/differential `error <= 1` on idle bus levels (and allowing idle bits to set `pending <= 1` when `PROF_STUFF != 0`).
- **Fix:** Guarded the sampling block with `if (sample_now && (index < cfg[(PROF_SIZE*DATA_W) +: 16] || pending))`.
- **Test:** `stream_rx_manch_p4_fixed_ok` (`first_word == 0x0005`, `stream_error == 0`, `stream_done == 1`).
- **Status:** Fixed and verified.

### BUG-35 — `stream_rx` Updates Destuffing State During Preamble Hunt (`!locked`)
- **Severity:** Low (custom-protocol combination only — deferred, RTL frozen on `124cf2a`)
- **Where:** `rtl/stream_rx.sv:214-226` / `src/stream_rx.sv:213-225`
- **Root Cause:** `pending`, `count`, and `last_bit` update on every `sample_now` even while `locked == 0` (hunting for `PROF_DELIMITER`). Zero impact on USB (`PROF_STUFF = 6` ones-only never fires on `0x80` = 7 zeros + 1 one), Ethernet (`PROF_STUFF = 0`), or CAN (`PROF_PREFIX = 0`). Affects only a hypothetical custom protocol combining `PROF_PREFIX > 0` with `PROF_STUFF[8] == 1` (both-polarity stuffing) whose preamble contains `>= PROF_STUFF[7:0]` consecutive identical bits.
- **Workaround / Future Fix:** Avoid combining `PROF_PREFIX > 0` with both-polarity stuffing across an unstuffed delimiter; gate destuffing updates on `locked` in a future v2 revision.
- **Status:** Open (deferred — RTL frozen on `124cf2a` / run `51958369197`).

### Final Structural Verification Summary (`124cf2a` / Run `51958369197`)
- `rtl/` vs `src/` normalized parity: **`0` drift files** (excl. `word_ram.sv` macro wrapper)
- `verilator --lint-only -Wall`: **`0` errors, `0` warnings**
- Yosys `scc` (combinational loops): **`Found 0 SCCs`** across all 12 modules
- Post-PnR netlist sequential cells: **`2,071 / 2,071` `sg13cmos5l_dfrbpq_1`** (100% async-reset DFFs; **`0` latches**, **`0` tristates**)
- `debug_control` exhaustive decode (`65,536` addresses): **PASS (`0` errors)**
- `asic_pkg::crc_step()` width sweep (`0,1,5,8,15,16,31,32,33,63`): **PASS**
- RTL, IHP `1024×16` macro model, & post-PnR GLS: **`310/310` cases · `2,364,320` checks · `0` mismatches · `262/262` (`100.00%`) coverage**

### Minor Non-Bug Audit Notes (No Functional Impact)
- `rtl/protocol_asic.sv:358-359`: `trace_ts_ovf` latches only when a `trace_write` stores a saturated `8'hFF` delta (not mid-idle if no subsequent trigger occurs before halt).
- `rtl/bit_engine.sv:99`: `go || clear` does not reset `driven` or `previous` (`driven` is masked until `started = 1`; `previous` refreshes after 1 active cycle).
- `rtl/sequencer.sv:449`: `go` resets `next_page <= code_page` (discards any pre-`go` host write to `CSR 25`).
- `rtl/protocol_asic.sv:210`: While `ui_in[4] = 1` (SWD mode), `SWDIO` traffic on `uio_in[7]` still feeds `samples[7]`/`rising[7]`/`falling[7]`; software should keep `event_mask[7]`/`trig_mask[7]` cleared during SWD debug.
- `slang -Weverything` / comment nits: signed/unsigned compare warnings on `ADDR_W'(CSR_*)` (safe for `0..127`), unused typedef `asic_pkg::profile_t`. (Stale `"four 32-word profile banks"` comments in `protocol_asic.sv` and `asic_pkg.sv` were cleaned up alongside `BUG-28`–`BUG-34`.)

---

## 9. Timing Closure & High-Fanout Buffer-Chain Optimization (`local_5add331` → `50 MHz` Target)

### Timing Closure Progression (`ihp-sg13cmos5l`, Tiny Tapeout `8×4`)

| Run | What Changed | `nom_slow` (`1.08V, 125°C`) | `nom_typ` (`1.20V, 25°C`) | `nom_fast` (`1.32V, -40°C`) |
|---|---|---|---|---|
| `51958369197` | 1-stage unpipelined baseline (`3 × 1024×16`) | `34.18 MHz` | `55.16 MHz` | `86.44 MHz` |
| `local_5add331` | 2-stage `IF \| EX` pipeline + `512×32` trace (`25 ns` target) | `45.26 MHz` *(r2r; 8 reg2out vios)* | `72.02 MHz` | `111.38 MHz` |
| `local_50mhz` | `running` / `tx_slot` replication + `DESIGN_REPAIR_REMOVE_BUFFERS: true` | `42.87 MHz` | `68.72 MHz` | `105.87 MHz` |
| `local_50mhz_v2` | `rx_slot` / `bit_slot` replication + `read_msb_q` + `GRT_ANTENNA_REPAIR_ITERS: 5` | `40.92 MHz` | `65.18 MHz` | `99.77 MHz` |
| `local_50mhz_v3` | Post-GRT repair + resizer margins (`6.5` / `8.0` ns) | `57.05 MHz` (`+2.47 ns` WS) | `91.20 MHz` | `138.89 MHz` |
| **`local_50mhz_v4`** | **`GRT`/`DRT` antenna margin `20` (`8` / `6` iters) + GLS `313/313`** | **`57.05 MHz` (`+2.47 ns` WS)** | **`91.20 MHz`** | **`138.89 MHz`** |

Overall worst-case slow-corner Fmax improved **`+66.9%`** (`34.18 → 57.05 MHz`) with `0` setup and `0` hold violations across all three corners.

### TIMING-1 — `buf_1` Daisy-Chains on `core.tx_slot[0]` and `core.cells_unit.running`
- **Severity:** Timing Closure (`reg2out` setup `-1.72 ns` @ `25 ns` / `40 MHz` slow corner; blocking `50 MHz` / `20 ns`)
- **Where:** `rtl/protocol_asic.sv` / `src/protocol_asic.sv` (`tx_slot`), `rtl/sequencer.sv` / `src/sequencer.sv` (`running`), `src/config.json`
- **Measured Baseline (`local_5add331`, `25 ns` / `40 MHz` target, local LibreLane `3.1.0`):**
  - Internal `reg-to-reg` Fmax: **`45.26 MHz` slow** (`+2.91 ns` slack) · **`72.02 MHz` typ** · **`111.38 MHz` fast** (`0` hold viols, `0` DRC, `0` KLayout DRC, `0` LVS, `0` XOR, `0` Antenna, `51.73%` util, `2,123` FFs, `1.959 m` wire)
  - Deferred setup error: **`8` slow-corner `reg2out` paths** missing the default `20%` SDC output delay (`req = 19.75 ns`):
    - `#1` `_41081_` (`core.tx_slot[0]`) → `uio_oe[1]` (`arr = 21.47 ns`, **`slack = -1.72 ns`**)
    - `#2` `_39838_` (`core.cells_unit.running`) → `uo_out[0]` (`arr = 21.46 ns`, **`slack = -1.71 ns`**)
    - `#3–#5` `_41081_` → `uio_oe[2, 3, 6]` (`arr = 20.43 – 21.34 ns`)
  - Worst internal `reg-to-reg`: `_39838_` (`core.cells_unit.running`) → `_40019_` (`core.target.posted[11]`, `arr = 22.99 ns`, `slack = +2.91 ns`).
- **Root Cause:**
  1. **`tx_slot[0]` fanout:** a single `1`-bit FF selected all `512` bits of `profiles[tx_slot]` inside `stream_tx`, triggering an **18-stage serial `sg13cmos5l_buf_1` chain** (`1.81 → 15.49 ns`, **`13.68 ns`** of buffer delay alone before reaching 6 logic gates to `uio_oe[1]`).
  2. **`running` fanout:** a single `sg13cmos5l_dfrbpq_1` (`0.84 ns` clk-to-Q, `0.78 ns` slew) drove `sequencer`, `stream_tx`, `stream_rx`, `bit_engine`, `pin_bank`, `trace`, and `host_read`/`miso`, triggering a **12+ stage serial `sg13cmos5l_buf_1` chain** (`2.30 → 14.33 ns`, **`12.0 ns`** of buffer delay alone).
  3. **Compound buffer bloat (`38-openroad-resizertimingpostcts`):** `DESIGN_REPAIR_REMOVE_BUFFERS` defaulted to `false`, so OpenROAD `repair_design` left Yosys's `buf_1` chains in place and layered `4,139` additional `fanout*` buffers on top (**`7,826` buffers / `29.3%` of all `26,715` cells**).
- **Zero-Cycle-Change Fix:**
  1. Replicated `running` inside `sequencer.sv` into **7 `(* keep = "true" *)` identical flops** all driven by a single shared `running_next` (`running_core_q`, `running_tx_q`, `running_rx_q`, `running_bit_q`, `running_host_q`, `running_trace_q`, `running_pin_q`) — 100% formally identical on every clock edge.
  2. Split `tx_slot` inside `protocol_asic.sv` into **4 `(* keep = "true" *)` identical flops** (`tx_slot_q0..q3`), each selecting one `128`-bit quarter of `profiles` into `tx_cfg[511:0]` (`4×` lower fanout).
  3. Enabled `"DESIGN_REPAIR_REMOVE_BUFFERS": true` and tightened `"CLOCK_PERIOD": 20` (`50 MHz`) in `src/config.json` and `clock_hz: 50000000` in `info.yaml`.
- **Status:** Implemented & verified (`313/313` cases, `264/264` coverage). **Measured in `local_50mhz` (`17m 07s`, `20 ns` / `50 MHz`):**
  - Wirelength dropped **`1.959 m → 1.581 m` (`-19.3%`)**, utilization **`51.73% → 50.11%`**, instances **`83,712 → 81,954`**, DRT Iter 0 **`26,689 → 18,418` (`-31%`)**, `0` DRT DRC, `0` KLayout DRC, `0` LVS, `0` XOR, `0` hold viols (`+0.106 ns`), `1` antenna net (`2` pins).
  - Both `running` and `tx_slot` **completely disappeared** from all failing paths.
  - Remaining `612/612` negative-slack paths (`42.87 MHz` slow, `68.72 MHz` typ, `105.87 MHz` fast) came from just 2 flops: `core.bit_slot[0]` (`611` reg-to-reg, `-3.33 ns`) and `core.core.debug_index[1]` (`1` reg-to-out to `uo_out[0]`, `-4.51 ns`).

### TIMING-2 — `core.bit_slot[0]` Fanout, `debug_index[1]` `reg-to-out`, and 1 Antenna Net (`local_50mhz` → `local_50mhz_v2`)
- **Severity:** Timing Closure (`612` slow-corner setup violations @ `20 ns` / `50 MHz`) + `1` antenna violation
- **Where:** `rtl/protocol_asic.sv` / `src/protocol_asic.sv` (`rx_slot`, `bit_slot`), `rtl/host_port.sv` / `src/host_port.sv` (`read_msb_q`), `src/config.json`
- **Root Cause:** After `running` and `tx_slot` were replicated in `TIMING-1`, **all `612/612` negative-slack paths** in `local_50mhz` (`42.87 MHz` slow) collapsed to 2 flops:
  1. `core.bit_slot[0]`: **`611` reg-to-reg paths** (`-3.33 ns` worst) — same single-flop `512`-bit profile-mux fanout problem as `tx_slot` (`rx_slot` was replicated proactively to match).
  2. `core.core.debug_index[1]`: **`1` reg-to-out path** to `uo_out[0]` (`-4.51 ns`) — combinational `swd_address` / `debug_index` / `host_read[15]` → `miso` path.
  3. **`1` antenna net (`2` pins)** left after post-DRT repair with `GRT_ANTENNA_REPAIR_ITERS: 3`.
- **Fix:**
  1. Split `rx_slot` and `bit_slot` into 4-way `(* keep = "true" *)` replicas (`*_slot_q0..q3`), each selecting a `128`-bit quarter of `profiles` (matching `tx_slot`).
  2. Registered `read_msb_q <= read_data[DATA_W-1];` in `host_port.sv` and drove `miso` from `read_msb_q`, breaking the combinational output path.
  3. Increased `GRT_ANTENNA_REPAIR_ITERS` from `3` → `5`.
- **Verification (`rtl/` and `src/` + IHP behavioral SRAM macros):** `313/313` cases, `2,570,499` checks, `0` mismatches, `264/264` (`100.00%`) coverage, `0` Verilator `-Wall` errors.
- **Measured `local_50mhz_v2` (`22m 29s`, `20 ns` / `50 MHz`):**
  - **All physical, antenna, hold, and output-path checks clean:** `0` DRT DRC, `0` KLayout DRC, `0` LVS, `0` XOR, **`0` Antenna** (fixed from `1`), `0` Hold (`+0.106 ns` worst), **`0` `reg-to-out` setup violations** (fixed from `1` / `-4.51 ns`!), `50.15%` util (`37.28%` stdcell), `81,900` instances, `1.651 m` wirelength.
  - `99.77 MHz` fast (`+9.98 ns`) · `65.18 MHz` typ (`+4.66 ns`) · `40.92 MHz` slow (`-4.44 ns`, `1,599` r2r violations — tracked in `TIMING-3`).
- **Status:** Fixed and verified in `local_50mhz_v2`.

### TIMING-3 — Blind Pre-RCX `repair_timing` Leaving `_1` Gates & `buf_1` Chains (`local_50mhz_v2` → `local_50mhz_v3`)
- **Severity:** Timing Closure (blocking `50 MHz` / `20 ns` worst-case slow corner `nom_slow_1p08V_125C`)
- **Where:** `src/config.json` (OpenROAD resizer / post-GRT repair configuration; zero RTL changes)
- **Plain-English Summary:** Before drawing the real wires, OpenROAD guessed too optimistically (`~17.3 ns` instead of real `~24.4 ns`), printed *"No setup violations found"*, and skipped optimization — leaving `99.45%` of gates at the weakest `_1` size. Turning on post-route repair and adding an `8.0 ns` margin cushion forces it to actually upsize gates and buffer properly.
- **Measured `local_50mhz_v2` Violators (`1,599` total, all internal reg-to-reg):**
  - `core.transmitter.state[0]` (`_40093_`): **`1,554` paths**, worst `-4.44 ns` (`_40093_` → `core.receiver.ram_word[5]`, `arrival = 25.21 ns`)
  - `core.receiver.state[1]` (`_40333_`): **`44` paths**, worst `-1.75 ns`
  - `core.core.debug_index[3]` (`_40223_`): **`1` path**, worst `-0.54 ns`
- **Root Cause:**
  1. **Critical path delay breakdown (`_40093_` → `_40341_`, `25.21 ns`):** `13.37 ns` logic (`20` gates in series: `tx.state[0] → tx_busy → stream_busy → fault → retire → launch → rx.start → ram_word[5]`, slews up to `2.60 ns`), `9.03 ns` buffers (`17` serial `sg13cmos5l_buf_1` `fanout*` cells), `0.67 ns` hold buffer (`hold5612` inserted right on `_40093_/Q`), `0.41 ns` wire.
  2. **`ResizerTimingPostCTS` (`repair_timing -setup`) never ran (`[INFO RSZ-0098] No setup violations found`, `setup_buffer = 0`):** OpenROAD's pre-routing parasitic estimates are severely optimistic compared to real `56-openroad-rcx` extraction:
     - Stage 38 (`estimate_parasitics -placement`, `nom_slow`): **`+2.75 ns`** (vs **`-4.44 ns`** post-RCX — **`7.19 ns` gap**)
     - Stage 40 (`estimate_parasitics -global_routing`, `nom_slow`): **`+2.11 ns`** (vs **`-4.44 ns`** post-RCX — **`6.55 ns` gap**)
     - Result: **`14,203 / 14,282` (`99.45%`)** of combinational gates stayed at minimum `_1` drive strength, **`2,881 / 3,308` (`87.1%`)** of buffers stayed at `sg13cmos5l_buf_1` (`MAX_FANOUT_CONSTRAINT: 10` in IHP PDK `config.tcl`, noted `# FIXME: A bit random ... from sky130`), and `repair_timing -hold` added `2,500` `dlygate4sd3_1` hold delay cells without setup protection.
  3. **`RUN_POST_GRT_DESIGN_REPAIR` and `RUN_POST_GRT_RESIZER_TIMING` defaulted to `false`**, so no setup/slew optimization ran after global routing either.
  4. *(Note: `core.cells_unit.reset_n` / `_39978_` appeared first in `max.rpt` only because OpenSTA lists the `asynchronous` path group separately; its recovery slack was actually **MET by `+13.46 ns`**.)*
- **Fix (`src/config.json`, verified via OpenROAD probe on `local_50mhz_v2`'s GRT DB):**
  - Enabled `"RUN_POST_GRT_DESIGN_REPAIR": true` and `"RUN_POST_GRT_RESIZER_TIMING": true`.
  - Set `"PL_RESIZER_SETUP_SLACK_MARGIN": 6.5` and `"GRT_RESIZER_SETUP_SLACK_MARGIN": 8.0` to compensate for the measured `6.55–7.19 ns` pre-RCX → post-RCX gap.
  - **OpenROAD probe on `local_50mhz_v2` Stage 40 DB (`30.08s`):** `repair_timing -setup -setup_margin 8.0` improved GRT `nom_slow` slack from **`+2.11 ns` → `+7.95 ns` (`+5.84 ns` gain)** via `453` gate upsizes, `177` buffers, and `89` pin swaps at only **`+0.5%` area**.
- **Measured `local_50mhz_v3` (`23m 36s`, exit code `0`, `20 ns` / `50 MHz`):**
  - **All 3 corners PASS `50 MHz` with `0` setup and `0` hold violations:**
    - `nom_fast_1p32V_m40C`: **`138.89 MHz`** (`+11.22 ns` setup WS, `+0.103 ns` hold WS)
    - `nom_typ_1p20V_25C`: **`91.20 MHz`** (`+8.81 ns` setup WS, `+0.282 ns` hold WS)
    - `nom_slow_1p08V_125C`: **`57.05 MHz`** (`+2.47 ns` setup WS, `+0.600 ns` hold WS)
  - Physical signoff: **`0` DRT DRC** (`18,309 → 11,695 → 10,350 → 279 → 5 → 0`), **`0` KLayout DRC**, **`0` LVS**, **`0` XOR**, **`0` disconnected pins**, `50.30%` util (`37.47%` stdcell), `81,902` instances, `1.652 m` wirelength, `74` setup buffers (was `0`), `11.76 mW` typ.
  - Non-blocking note: **`1` antenna net (`2` pins)** on `Metal3` (`221.84` vs `200.00` cumulative area ratio, `+10.9%` over), because `DRT_ANTENNA_REPAIR_ITERS` / `DRT_ANTENNA_REPAIR_MARGIN` remained at defaults (`3` / `10`).
- **Measured `local_50mhz_v4` (`25m 46s`, exit code `0`, `20 ns` / `50 MHz`):**
  - **All 3 corners PASS `50 MHz` with `0` setup and `0` hold violations:** `nom_fast` **`138.89 MHz`** (`+11.22 ns` WS, `+0.103 ns` hold) · `nom_typ` **`91.20 MHz`** (`+8.81 ns` WS) · `nom_slow` **`57.05 MHz`** (`+2.47 ns` WS).
  - **All physical & signoff checks clean:** **`0` DRT DRC**, **`0` KLayout DRC**, **`0` LVS**, **`0` XOR**, **`0` Antenna (`0` nets / `0` pins)** *(fixed from `1` / `2` in `v3`)*, **`0` disconnected pins**, `50.30%` util (`37.47%` stdcell), `81,903` instances, `1.652 m` wirelength, `11.76 mW` typ.
  - **Post-PnR GLS (`local_50mhz_v4/final/nl/tt_um_jane_protocol_asic.nl.v`, `1m 32s`):** **`SUMMARY cases=313 checks=2570499 mismatches=0`**, `UVM_ERROR=0`, `UVM_FATAL=0`.
- **Status:** Closed and tapeout-clean (`exit code 0`, `0` violations across all checks, `313/313` post-PnR GLS pass). **GitHub Actions CI [`52878642150`](https://github.com/aritramanna/jane_protocol_asic/actions/runs/52878642150): PASS (`1h 37m 07s`).**

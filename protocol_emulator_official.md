# Programmable Protocol Emulator ASIC (`tt_um_jane_protocol_asic`)

## Product Guide & Technical Reference Specification

| Document Property | Value |
|---|---|
| **Document ID** | `PG-PPE-001` |
| **Revision** | `v1.1` (Final Tapeout Signoff Release) |
| **Date** | `2026-12-26` |
| **Author** | Aritra Manna |
| **Target Submission** | Jane Street Protocol Emulator ASIC Competition (Deadline: `2027-01-18 23:59 AoE`) |
| **Target Foundry / PDK** | IHP 130 nm CMOS5L (`ihp-sg13cmos5l`) via Tiny Tapeout |
| **Macro Allocation** | `8×4` tiles (`1724.16 × 710.64 µm`, `1.225 mm²` die / `1.165 mm²` core) |
| **Signed-Off Commit** | `124cf2afbbc4aa9538e8366ddf9d7ec62bded06b` (`124cf2a`) |
| **CI Signoff Run** | GitHub Actions [`51958369197`](https://github.com/aritramanna/jane_protocol_asic/actions/runs/51958369197) (`gds`: **PASS** `1h 51m 21s` · `precheck`: **PASS** `8m 51s`) |
| **Signed-Off Clock** | `25.0 MHz` (`40.0 ns` period; slow-corner Fmax `~29.2 MHz`, typical `~41.0 MHz`) |
| **License** | Open Source (public repository) |

> **Scope & Truthfulness Notice:** All RTL, ISA, CSR, verification, coverage, formal equivalence, gate-level simulation (GLS), and physical signoff numbers in this document reflect **verified outputs** from commit `124cf2a` and GitHub Actions run `51958369197` (plus baseline run `51888566198` where noted for the DEF block map). Physical silicon bench measurements are **not** yet available (pre-fabrication). Earlier architectural study targets (e.g., `60 MHz` study budget) are explicitly distinguished from signed-off results.

---

## Table of Contents

- [1. Overview & IP Facts](#1-overview--ip-facts)
  - [1.1 Executive Architecture Thesis](#11-executive-architecture-thesis)
  - [1.2 IP Facts Summary Table](#12-ip-facts-summary-table)
  - [1.3 Competition Alignment Matrix](#13-competition-alignment-matrix)
- [2. System Architecture](#2-system-architecture)
  - [2.1 Top-Level Block Diagram](#21-top-level-block-diagram)
  - [2.2 RTL Module Hierarchy](#22-rtl-module-hierarchy)
  - [2.3 Memory Subsystem (`2 × 1024×16` + `1 × 512×32` Single-Port SRAM)](#23-memory-subsystem-2--102416--1--51232-single-port-sram)
  - [2.4 Clocking, Reset, and CDC/RDC Architecture](#24-clocking-reset-and-cdcrdc-architecture)
  - [2.5 Pin Ownership & Side-Set Arbitration](#25-pin-ownership--side-set-arbitration)
  - [2.6 Hardware Trace Buffer & Timestamped Delta Mode](#26-hardware-trace-buffer--timestamped-delta-mode)
- [3. External Interface & Pinout Specification](#3-external-interface--pinout-specification)
  - [3.1 Tiny Tapeout Pin Map](#31-tiny-tapeout-pin-map)
  - [3.2 External Board & Pmod Considerations](#32-external-board--pmod-considerations)
- [4. Instruction Set Architecture (ISA) Reference](#4-instruction-set-architecture-isa-reference)
  - [4.1 Programmer's Model](#41-programmers-model)
  - [4.2 Primary Opcode Encoding Table (`insn[15:12]`)](#42-primary-opcode-encoding-table-insn1512)
  - [4.3 Sub-Operation Encodings](#43-sub-operation-encodings)
  - [4.4 Branch Condition Codes (`OP_BR`, `insn[11:8]`)](#44-branch-condition-codes-op_br-insn118)
  - [4.5 Side-Set GPIO Encoding (`OP_GPIO`, `insn[1:0]`)](#45-side-set-gpio-encoding-op_gpio-insn10)
  - [4.6 Fault Cause Codes (`FAULT_*`)](#46-fault-cause-codes-fault_)
  - [4.7 Execution, Stall, and Timing Semantics](#47-execution-stall-and-timing-semantics)
- [5. Control & Status Register (CSR) Map](#5-control--status-register-csr-map)
  - [5.1 Core Scalar & Status CSRs (`0–23`)](#51-core-scalar--status-csrs-023)
  - [5.2 Paging, Debug & Trace Extension CSRs (`24–31`)](#52-paging-debug--trace-extension-csrs-2431)
  - [5.3 Hardware Protocol Profile Banks (`32–95`, `NUM_PROFILES = 2`)](#53-hardware-protocol-profile-banks-3295-num_profiles--2)
  - [5.4 Profile Word Offset Map (`PROF_*`, Stride 32)](#54-profile-word-offset-map-prof_-stride-32)
- [6. Host Programming & Debug Interfaces](#6-host-programming--debug-interfaces)
  - [6.1 Mode-0 SPI Host Loader (`ui_in[4] = 0`)](#61-mode-0-spi-host-loader-ui_in4--0)
  - [6.2 SWD Debug Target & Halfword Access Port (`ui_in[4] = 1`)](#62-swd-debug-target--halfword-access-port-ui_in4--1)
  - [6.3 Breakpoints, Single-Step, and Selective Reset](#63-breakpoints-single-step-and-selective-reset)
- [7. Programmable Serial Datapath](#7-programmable-serial-datapath)
  - [7.1 Stream Engines (`stream_tx`, `stream_rx`)](#71-stream-engines-stream_tx-stream_rx)
  - [7.2 Bit-Cell Engine (`bit_engine`)](#72-bit-cell-engine-bit_engine)
  - [7.3 Shared CRC-1..32 Helper & Line Coding](#73-shared-crc-132-helper--line-coding)
- [8. Architectural Trade-Offs & Optimization History](#8-architectural-trade-offs--optimization-history)
  - [8.1 Key Design Decisions](#81-key-design-decisions)
  - [8.2 Routing-Congestion Refactor (`41ff0ed` → `a1582f7`)](#82-routing-congestion-refactor-41ff0ed--a1582f7)
  - [8.3 `rtl/` vs. `src/` Synthesis Compatibility](#83-rtl-vs-src-synthesis-compatibility)
- [9. Toolchain & Firmware Development](#9-toolchain--firmware-development)
  - [9.1 Two-Pass Assembler & Golden Reference Model](#91-two-pass-assembler--golden-reference-model)
  - [9.2 Adding a Custom Protocol (Zero RTL Changes)](#92-adding-a-custom-protocol-zero-rtl-changes)
  - [9.3 Verified Protocol Firmware Suite (301 Cases)](#93-verified-protocol-firmware-suite-301-cases)
  - [9.4 Software Logic-Analyzer Capability](#94-software-logic-analyzer-capability)
- [10. Verification Methodology & Coverage](#10-verification-methodology--coverage)
  - [10.1 UVM Verification Architecture](#101-uvm-verification-architecture)
  - [10.2 Functional Coverage Report (`262/262` = `100.00%`)](#102-functional-coverage-report-262262--10000)
  - [10.3 Formal Equivalence & Static Checks](#103-formal-equivalence--static-checks)
  - [10.4 Representative Bugs Caught & Resolved](#104-representative-bugs-caught--resolved)
- [11. Post-PnR Gate-Level Simulation (GLS)](#11-post-pnr-gate-level-simulation-gls)
  - [11.1 Simulation Environment](#111-simulation-environment)
  - [11.2 GLS Regression Result](#112-gls-regression-result)
- [12. Physical Implementation & Signoff Results](#12-physical-implementation--signoff-results)
  - [12.1 Floorplan & LibreLane Configuration](#121-floorplan--librelane-configuration)
  - [12.2 Synthesis, Area, Utilization & Routing Signoff](#122-synthesis-area-utilization--routing-signoff)
  - [12.3 Multi-Corner Static Timing Analysis (`40 ns` / `25 MHz`)](#123-multi-corner-static-timing-analysis-40-ns--25-mhz)
  - [12.4 Silicon Layout & DEF-Extracted Block Placement](#124-silicon-layout--def-extracted-block-placement)
- [13. Reproducibility & Artifact Index](#13-reproducibility--artifact-index)
  - [13.1 Repository Layout](#131-repository-layout)
  - [13.2 Reproduction Commands](#132-reproduction-commands)
  - [13.3 Run `51888566198` Submission Artifacts](#133-run-51888566198-submission-artifacts)
- [14. Known Limitations, Validation Status & AI Disclosure](#14-known-limitations-validation-status--ai-disclosure)
  - [14.1 Validation Status Distinction](#141-validation-status-distinction)
  - [14.2 Known Limitations](#142-known-limitations)
  - [14.3 AI-Assistance Disclosure](#143-ai-assistance-disclosure)
- [Appendix A. Revision History](#appendix-a-revision-history)
- [Appendix B. References](#appendix-b-references)

---

## 1. Overview & IP Facts

### 1.1 Executive Architecture Thesis

`tt_um_jane_protocol_asic` is a **programmable 16-bit protocol execution ASIC with deterministic GPIO control, hardware-assisted serial datapath acceleration, and integrated debug/trace infrastructure**. Rather than instantiating fixed UART, SPI, I²C, and CAN controllers, all protocol behavior is defined by firmware loaded into paged SRAM at runtime. Timing-critical physical-layer operations—bit timing, phase resynchronization, NRZ/NRZI/Manchester line coding, bit stuffing/destuffing, and 1–32-bit CRC generation/checking—are offloaded to a configurable serial datapath governed by CSR profile banks.

### 1.2 IP Facts Summary Table

| Feature | Specification |
|---|---|
| **Top Module** | `tt_um_jane_protocol_asic` (wraps parameterized `protocol_asic`) |
| **Execution Core** | Single-issue, in-order 16-bit sequencer, `16 × 16`-bit GPRs (`R0–R15`), shared 2R/1W regfile |
| **Instruction Set** | 16 primary opcodes (`16`-bit fixed width), `16`-deep hardware `CALL`/`RET` stack (`10`-bit entries) |
| **Deterministic Timing** | `DELAY` (1–4095 cycles), `AT` (16-bit saturating age counter), `WAIT`, `MARK`, `24`-bit watchdog |
| **Side-Set GPIO** | Single configurable auxiliary pin (`CSR 7[3:1]`) driven concurrently on `OP_GPIO` via `insn[1:0]` |
| **Memory Subsystem** | `2 × RM_IHPSG13_1P_1024x16_c2_bm_bist` (`IMEM`, `DMEM`) + `1 × RM_IHPSG13_1P_512x32_c2_bm_bist` (`TRACE`) (**6 KB total**) |
| **Serial Acceleration** | `stream_tx`, `stream_rx`, `bit_engine`; NRZ/NRZI/Manchester; bit stuffing; CRC-1..32; EOP tails; SJW phase tracking |
| **Profile Banks** | `NUM_PROFILES = 2` (`2 × 32 × 16`-bit = `1,024` FFs, CSRs `32–95`, zero SRAM contention) |
| **Host & Debug Interfaces** | Oversampled Mode-0 SPI loader (`ui_in[4]=0`); SWD target + halfword AP (`ui_in[4]=1`); HW breakpoint; single-step |
| **Observability** | Dedicated `512×32` trace SRAM (single-cycle `{ts[15:0], pc[7:0], samples[7:0]}`, `÷1/÷16/÷256/÷4096` prescaler, wrap/saturate select & sticky overflow flag) |
| **Stdcell / Macro Count** | `20,675` total instances (`20,672` stdcells + `3` SRAM macros), `2,071` sequential FFs |
| **Total Area / Utilization** | `283,706 µm²` stdcell + `~239,025 µm²` SRAM = `522,759 µm²` pre-CTS (`50.18%` post-PnR total util, `37.33%` stdcell) |
| **Wirelength / Congestion** | `1.909 m` final (`1,908,751 µm`, max net `1,685 µm`); GRT `Metal3` `57.23%` (`0/0/0` overflow) |
| **Signoff Timing (`40 ns`)** | Slow `+5.79 ns` (`~29.2 MHz`) · Typical `+15.64 ns` (`~41.0 MHz`) · Fast `+21.34 ns` (`~53.6 MHz`) · Hold `+84 ps` |
| **Verification Signoff** | RTL `310/310` (`2,364,320` checks), Coverage `262/262` (`100.00%`), Formal LEC `SUCCESS`, Post-PnR GLS `310/310` |
| **Physical Signoff** | `0` Routing DRC · `0` KLayout DRC · `0` XOR · `0` Antenna · LVS `Circuits match uniquely.` · Precheck **PASS** |

### 1.3 Competition Alignment Matrix

| Jane Street Criterion | Implementation Evidence |
|---|---|
| **Post-fab flexibility** | General-purpose 16-bit ISA + `1024×16` paged IMEM + programmable serial datapath (`stream_tx`/`stream_rx`/`bit_engine`) + reloadable profile CSRs |
| **Starter protocols** | Verified in RTL & post-PnR GLS: UART (`TX`/`RX`), SPI (Modes `0–3`), I²C (`150`/`600`-cycle timing) |
| **Additional / stretch protocols** | Verified in RTL & post-PnR GLS: JTAG (`IR`/`DR`), SWD, PS/2, CAN (`TX`/`RX`/resync/stuffing), USB (`token`/`data`), Ethernet-style Manchester (`TX`/`RX`) |
| **Unique architectural features** | Same-edge side-set GPIO, single-word prescaled timestamped trace SRAM, SWD halfword AP with live reg read/breakpoint/step, software logic-analyzer mode |
| **Verification rigor** | UVM 1800.2 + Verilator `5.054` + independent Python ISA model + `262/262` functional coverage + Yosys formal LEC + post-PnR GLS (`301/301`) |
| **Physical signoff & area use** | Full `8×4` `ihp-sg13cmos5l` tile with `3 × 1024×16` SRAM macros (`6 KB`), `50.05%` util, zero DRC/LVS/Antenna/Precheck errors |
| **Open-source toolchain** | Pure Python two-pass assembler (`firmware/assembler.py`), golden simulator, Verilator/Yosys/LibreLane reproducible scripts |

---

## 2. System Architecture

### 2.1 Top-Level Block Diagram

![Programmable Serial Controller Architecture Block Diagram](docs/images/architecture_block_diagram.jpg)

### 2.2 RTL Module Hierarchy

| Module | File (`rtl/` & `src/`) | Primary Responsibility |
|---|---|---|
| `tt_um_jane_protocol_asic` | `src/tt_um_jane_protocol_asic.v` | Tiny Tapeout top-level port wrapper (`clk`, `rst_n`, `ena`, `ui_in`, `uo_out`, `uio_*`) |
| `protocol_asic` | `protocol_asic.sv` | Top integration, `ui_in[7:3]` 2-FF sync, SRAM arbitration, CSR & profile banks, trace controller |
| `sequencer` | `sequencer.sv` | 16-bit CPU, shared 2R/1W `16×16` GPR file, ALU, flags, shift regs, `16`-deep stack, breakpoint, watchdog, side-set |
| `bit_engine` | `bit_engine.sv` | Software-paced `ARM`/`CELL`/`DISARM` serial engine, run-length/stuffing monitor, CRC-1..32, phase counter |
| `stream_tx` | `stream_tx.sv` | Autonomous Packet-SRAM TX engine: bit ordering, stuffing, CRC append, NRZ/NRZI/Manchester, EOP tails |
| `stream_rx` | `stream_rx.sv` | Autonomous Packet-SRAM RX engine: trigger detect, SJW phase resync, destuffing, CRC check, EOP capture |
| `pin_bank` | `pin_bank.sv` | Registered `uio_out`/`uio_oe`, open-drain emulation, 2-FF input synchronizers, sticky rising/falling flags |
| `host_port` | `host_port.sv` | Oversampled Mode-0 SPI slave loader (`32`-bit frame, coherent snapshot on read, saturating bit counter) |
| `swd_target` | `swd_target.sv` | Serial Wire Debug target FSM (10 states), DP read mux, posted 16-bit read buffer |
| `debug_control` | `debug_control.sv` | Combinational halfword debug aperture (`0x0000–0x0030`, GPRs `0x0100`, IMEM/DMEM/CSRs `0x1000–0x30BE`) |
| `reset_controller` | `reset_controller.sv` | Active-low async reset sync (`ena`-gated), selective subsystem resets (`cpu`/`bit`/`tx`/`rx`/`pin`), sticky history |
| `trace_ram` | `trace_ram.sv` | Behavioral model (`rtl/`) or `RM_IHPSG13_1P_512x32_c2_bm_bist` macro wrapper (`src/`, `-DSYNTHESIS`) |
| `word_ram` | `word_ram.sv` | Behavioral model (`rtl/`) or `RM_IHPSG13_1P_1024x16_c2_bm_bist` macro wrapper (`src/`, `-DSYNTHESIS`) |
| `asic_pkg` | `asic_pkg.sv` | Shared `opcode_t`, `fault_t`, `CSR_*`, `PROF_*`, FSM enums, `profile_mask()`, `crc_step()`, `dp_read()` |

### 2.3 Memory Subsystem (`2 × 1024×16` + `1 × 512×32` Single-Port SRAM)

`instruction_memory` and `packet_memory` instantiate `RM_IHPSG13_1P_1024x16_c2_bm_bist` (`236.8 × 336.46 µm`, `79,675 µm²` each); `trace_memory` instantiates `RM_IHPSG13_1P_512x32_c2_bm_bist` (`416.64 × 191.34 µm`, `79,723 µm²`; **`239,073 µm²` total**, identical Metal4 `11.240 µm` power-stripe grid), providing **6 KB** of synchronous single-cycle-read storage with `.A_DOUT(read_data)` connected directly (no extra output register):

| Memory Instance | Size | Logical Organization | Arbitration / Ownership |
|---|---|---|---|
| `instruction_memory` | `1024 × 16` (`2 KB`) | `4 × 256`-word code pages (`code_page` / `next_page`) | Sequencer fetches when running; host writes/reads when halted (`space = 0`) |
| `packet_memory` | `1024 × 16` (`2 KB`) | Linear `10`-bit `DMEM[0..1023]` (`4` host data pages via `CSR 24[3:2]`) | Exclusive priority: `tx_busy` → `rx_busy` → CPU `ram_addr` → host halted (`space = 1`) |
| `trace_memory` | `512 × 32` (`2 KB`) | `512` single-cycle `{ts[15:0], pc[7:0], samples[7:0]}` records (ring wrap or stop-on-full) | Written autonomously on `trace_write`; read synchronously via `CSR 30`/`CSR 31` (`[0]` selects lo/hi half) |

### 2.4 Clocking, Reset, and CDC/RDC Architecture

- **Single core clock domain (`clk`):** Signed off at `40.0 ns` (`25.0 MHz`). No divided internal clocks are generated; serial bit rates use integer cycle counters and prescalers.
- **External asynchronous inputs synchronized with 2-FF stages:**
  - `host_port.sv`: 2-FF synchronizer on `{CS_n, MOSI, SCLK}` (`meta → synced`, reset to `HOST_IDLE = 3'b100`).
  - `pin_bank.sv`: 2-FF synchronizer on `uio_in[7:0]` before sampling and sticky edge detection.
  - `protocol_asic.sv`: 2-FF synchronizer on `ui_in[7:3]` (`ui_meta → ui_sync`) for `debug_mode` (`ui_in[4]`) and `CSR 13` readback (`CDC-1` fix).
- **Reset discipline:** `rst_n` and `ena` pass through `reset_controller.sv` to generate `reset_n`. Subsystem soft resets (`cpu_clear`, `bit_clear`, `tx_clear`, `rx_clear`, `pin_clear`) and `system_reset` clear state synchronously and record sticky cause bits in the SWD reset-history register (`0x002C`). Because Tiny Tapeout powers down unselected designs, firmware and CSRs must be reloaded after deselection/power-up.
- **Breakpoint stream freeze:** `freeze = paused || (running && (pause_req || brk_hit_out))` halts `stream_tx`, `stream_rx`, `bit_engine`, and DMEM writes immediately on the breakpoint transition cycle (`FUNC-1` fix).

### 2.5 Pin Ownership & Side-Set Arbitration

- `owned = (armed || tx_busy) ? profiles[slot][7:0] : 8'b0`.
- When a serial engine owns a pin mask, `pin_bank` routes `engine_data` / `engine_oe` to those pins; any CPU `OP_GPIO` write or side-set targeting an owned pin triggers `FAULT_CONFLICT` (`cause = 2`).
- Open-drain mask (`CSR 6`) converts driven logic `1` into `oe = 0` (Hi-Z) while driving logic `0` actively low, applying uniformly to CPU GPIO, side-set GPIO, and serial engines.
- On `OP_GPIO` with `SIDE_EN = 1`, side-set updates are applied **before** primary pin updates inside the same clocked block so the **primary pin wins on aliasing**.

### 2.6 Hardware Trace Buffer & Free-Running 16-Bit Timestamp

Controlled via `CSR 28–31`, `trace_memory` (`512 × 32`) captures one full `32`-bit record per qualified cycle with zero contention against `IMEM` or `DMEM` and zero drops on back-to-back single-cycle transitions:

- **Capture trigger (`CSR 28[3:2]`):** `00` = pin edges (`samples != prev_samples`), `01` = CPU stalls (`stall_out`), `10` = every cycle, `11` = edges OR stalls.
- **Fixed single-cycle record format:** `{trace_ts[15:0], pc[7:0], samples[7:0]}`.
- **Timestamp prescaler (`CSR 28[6:5]`):** `00` = `÷1`, `01` = `÷16`, `10` = `÷256`, `11` = `÷4096`, using `trace_pre >= trace_pre_lim` so lowering the divider live fires immediately.
- **Rollover vs saturate (`CSR 28[7]`):** `0` (default) wraps `16'hFFFF → 16'h0000`; `1` clamps `trace_ts` at `16'hFFFF`.
- **Sticky overflow (`CSR 29[14]`):** `trace_ts_ovf` latches `1` when the counter ticks past `16'hFFFF` (suppressed on the final entry `511` in stop-on-full mode). Cleared by writing `CSR 28[4] = 1`, `system_reset`, or `!reset_n`.
- **Halfword readback (`CSR 30`/`CSR 31`):** `CSR 30[9:1]` addresses word `0..511` and `CSR 30[0]` selects `{pc, samples}` (`0`) or `trace_ts[15:0]` (`1`).

---

## 3. External Interface & Pinout Specification

### 3.1 Tiny Tapeout Pin Map

Authoritative mapping from `info.yaml` (`yaml_version: 6`):

| Port | Direction | Signal | Notes |
|---|---|---|---|
| `clk` | Input | System clock | `25.0 MHz` signed-off (`40 ns` period); RP2350 demo board capable |
| `rst_n` | Input | Active-low reset | Gated with `ena` in `reset_controller` |
| `ena` | Input | Tile enable | High when design is selected on shuttle |
| `ui_in[0]` | Input | `SPI SCLK` | Mode-0 host clock (`ui_in[4]=0`); half-period `>= 5` core clocks |
| `ui_in[1]` | Input | `SPI MOSI` | Host serial data in (`ui_in[4]=0`) |
| `ui_in[2]` | Input | `SPI CS_n` | Active-low chip select; commits writes on rising edge |
| `ui_in[3]` | Input | `SWCLK` | SWD clock (`ui_in[4]=1`) |
| `ui_in[4]` | Input | Mode select | `0` = SPI host loader · `1` = SWD debug target (2-FF synced) |
| `ui_in[7:5]` | Input | Auxiliary inputs | Synchronized into `CSR 13` (`ui_sync[4:2]`; `ui_in[4:3]` in `[1:0]`) |
| `uo_out[0]` | Output | `SPI MISO` | Host serial readback (active during `ui_in[4]=0` read payload) |
| `uo_out[1]` | Output | Combined IRQ | `|message || |cause || |((rising | falling) & trig_mask)` |
| `uo_out[2]` | Output | `running` | High while sequencer executes instructions |
| `uo_out[3]` | Output | `paused` | High while halted at breakpoint, `pause_req`, or single-step |
| `uo_out[7:4]` | Output | Reserved | Tied `4'b0000` |
| `uio[6:0]` | Bidir | `P0–P6` | General-purpose protocol I/O (per-pin `oe`, open-drain capable) |
| `uio[7]` | Bidir | `P7` / `SWDIO` | Protocol `P7` when `ui_in[4]=0`; `SWDIO` when `ui_in[4]=1` |

### 3.2 External Board & Pmod Considerations

Tiny Tapeout exposes digital-only 1.2 V core I/O (muxed to 3.3 V on the demo board). External protocols requiring non-digital physical layers need passive or active Pmod circuitry:

- **I²C:** External pull-up resistors (`open_drain` mask set in `CSR 6`).
- **CAN / RS-485 / 10BASE-T:** External differential transceiver / line driver & transformer; crystal oscillator if strict `±100 ppm` tolerance is required (demo board RP2350 measured `+92 ppm`).
- **Low-speed USB:** External `1.5 kΩ` pull-up / series resistors and 3.3 V signaling compliance on external board hardware.

---

## 4. Instruction Set Architecture (ISA) Reference

### 4.1 Programmer's Model

- **General-purpose registers:** `16 × 16`-bit (`R0–R15`), reset to `0`.
- **Program counter:** `8`-bit `pc` combined with `2`-bit `code_page` (`10`-bit IMEM address). Cross-page `BR`/`CALL` transfer `next_page` (`CSR 25`) atomically on take; `DJNZ` is intra-page.
- **Return stack:** `16 × 10`-bit hardware stack storing `{code_page, pc + 1}`; overflow/underflow asserts `FAULT_STACK` (`6`).
- **Shift registers:** Separate `16`-bit `tx` and `rx` shift registers, bit order controlled by `CSR 7[0]` (`msb_first`).
- **Flags:** `zero`, `carry`, `parity`, `late` (sticky when `AT` sees `age > target_age`).
- **Timers:** `16`-bit saturating `age` counter (reset to `1` by `MARK`) and `24`-bit stall `watchdog` (`CSR 4–5`, `0` disables).

### 4.2 Primary Opcode Encoding Table (`insn[15:12]`)

All instructions are **16 bits wide** (`insn[15:12]` = primary opcode):

| Op | Mnemonic | Bit Layout (`15 → 0`) | Description |
|---:|---|---|---|
| `0` | `OP_SYS` | `0000 \| sub[3:0] \| imm[7:0]` | System: `HALT`, `NOP`, `MARK`, `CLR`, `SIGNAL`, `CALL`, `RET` |
| `1` | `OP_LDI` | `0001 \| reg[3:0] \| imm[7:0]` | Zero-extend load immediate: `R[reg] ← {8'h00, imm}` |
| `2` | `OP_ALU` | `0010 \| fn[2:0] \| dst[3:0] \| src[3:0] \| 0` | Register-register ALU (`MOV`/`ADD`/`SUB`/`AND`/`OR`/`XOR`/`CMP`/`NOT`) |
| `3` | `OP_ADDI` | `0011 \| reg[3:0] \| simm[7:0]` | Sign-extended add immediate: `R[reg] ← R[reg] + sext(simm)` |
| `4` | `OP_GPIO` | `0100 \| fn[2:0] \| pin[2:0] \| src[3:0] \| side[1:0]` | Pin control/shift + concurrent side-set (`SIDE_EN`, `SIDE_VAL`) |
| `5` | `OP_WAIT` | `0101 \| mode[1:0] \| pin[2:0] \| 0000000` | Stall until `LO` (`0`), `HI` (`1`), `RISE` (`2`), or `FALL` (`3`) on `pin` |
| `6` | `OP_DELAY` | `0110 \| ticks[11:0]` | Stall exact `ticks` cycles (`1..4095`; `0` raises `FAULT_ILLEGAL`) |
| `7` | `OP_AT` | `0111 \| target[11:0]` | Stall until `age >= target`; sets sticky `late` if `age > target` |
| `8` | `OP_BR` | `1000 \| cond[3:0] \| target[7:0]` | Conditional branch to `{next_page, target}` |
| `9` | `OP_DJNZ` | `1001 \| reg[3:0] \| target[7:0]` | Decrement `R[reg]`; branch intra-page if old value `!= 1` |
| `10` | `OP_SHIFT` | `1010 \| fn[2:0] \| dst[3:0] \| 00000` | Shift regs, parity, `SHL`/`SHR`, `CRCBIT` |
| `11` | `OP_CSR` | `1011 \| wr[0] \| reg[3:0] \| addr[6:0]` | `CSRR` (`wr=0`) / `CSRW` (`wr=1`); `7`-bit CSR address (`0–127`) |
| `12` | `OP_MEM` | `1100 \| st[0] \| reg[3:0] \| base[3:0] \| off[2:0]` | `LD` (`st=0`) / `ST` (`st=1`) Packet SRAM at `R[base] + off` |
| `13` | `OP_START` | `1101 \| rx[0] \| 0 \| slot[0] \| 000000000` | Launch autonomous `TX` (`rx=0`) or `RX` (`rx=1`) stream on `slot` |
| `14` | `OP_BIT` | `1110 \| fn[2:0] \| dst[3:0] \| 00000` | `ARM`/`CELL`/`DISARM`/`JOIN`/`CRCINIT`/`RUNCLR`/`SAMPLE`/`TAG` |
| `15` | `OP_LHI` | `1111 \| reg[3:0] \| imm[7:0]` | Load high byte: `R[reg][15:8] ← imm` (low byte preserved) |

> **Assembler Note:** For `OP_START`, `firmware/assembler.py` encodes a 2-bit field `slot[1:0]` in `insn[10:9]`, while `protocol_asic.sv` slices `insn[9 +: $clog2(NUM_PROFILES)]` (`insn[9]`) with `NUM_PROFILES = 2`. Software should pass `slot = 0` or `1` (`insn[10] = 0`).

### 4.3 Sub-Operation Encodings

| Opcode | `sub`/`fn` | Mnemonic | Operation / Side Effects |
|---|---:|---|---|
| `OP_SYS` | `0` | `HALT` | Stop execution cleanly (`cause = 0`, `gpio_oe = 0`, latches `fault_pc = pc`) |
| `OP_SYS` | `1` | `NOP` | Advance `pc + 1`, no state change |
| `OP_SYS` | `2` | `MARK` | Reset `age ← 1` |
| `OP_SYS` | `3` | `CLR mask` | Clear sticky rising & falling flags masked by `imm[7:0]` |
| `OP_SYS` | `4` | `SIGNAL imm` | Latch `message ← imm[7:0]` (asserts IRQ `uo_out[1]` if nonzero) |
| `OP_SYS` | `5` | `CALL target` | Push `{code_page, pc+1}`, jump to `{next_page, target}` (`FAULT_STACK` if full) |
| `OP_SYS` | `6` | `RET` | Pop `{page, pc}` into `code_page`, `next_page`, `pc` (`FAULT_ILLEGAL` if `imm != 0`, `FAULT_STACK` if empty) |
| `OP_ALU` | `0–7` | `MOV ADD SUB AND OR XOR CMP NOT` | Standard 16-bit op; `CMP` updates flags only (no writeback); `ADD`/`SUB`/`CMP` update `carry` |
| `OP_GPIO` | `0–3` | `LOW HIGH RELEASE TOGGLE` | Clear/set/Hi-Z/toggle `gpio_data`/`gpio_oe` on `pin` |
| `OP_GPIO` | `4` | `PUT pin, src` | Drive `pin` to `R[src][0]` |
| `OP_GPIO` | `5` | `GET pin, dst` | Sample `pin` into `R[dst] = {15'b0, s}`, update `zero ← !s` |
| `OP_GPIO` | `6` | `OUT pin` | Drive `tx_bit` onto `pin`, shift `tx`, update `parity` |
| `OP_GPIO` | `7` | `IN pin` | Shift `samples[pin]` into `rx`, update `parity` |
| `OP_SHIFT` | `0–3` | `TXLOAD RXREAD RXCLR PARCLR` | Load `tx` / read `rx` / clear `rx` / clear `parity` |
| `OP_SHIFT` | `4–5` | `SHL SHR` | Logical shift `R[dst]` by 1; updates `carry` & `zero` |
| `OP_SHIFT` | `6–7` | `CRCBIT PARRD` | Advance `bit_engine` CRC by `R[dst][0]` / read `{15'b0, parity}` |
| `OP_BIT` | `0–3` | `ARM CELL DISARM JOIN` | Arm slot (`arg=0/1`) / queue TX & stall to sample / disarm / wait `stream_done` |
| `OP_BIT` | `4–7` | `CRCINIT RUNCLR SAMPLE TAG` | Init CRC seed / clear run length / read `sample_bit` / read `run_length[7:0]` |

### 4.4 Branch Condition Codes (`OP_BR`, `insn[11:8]`)

| Code | Mnemonic | Condition | Code | Mnemonic | Condition |
|---:|---|---|---:|---|---|
| `0` | `ALWAYS` | `1'b1` | `8` | `MISMATCH` | `bit_engine.mismatch` |
| `1` | `Z` | `zero == 1` | `9` | `STUFF` | `bit_engine.stuff_due` |
| `2` | `NZ` | `zero == 0` | `10` | `DONE` | `stream_done` |
| `3` | `C` | `carry == 1` | `11` | `ERROR` | `stream_error` |
| `4` | `NC` | `carry == 0` | `12` | `LATE` | `late` |
| `5` | `SAMPLE` | `sample_bit == 1` | `13` | `PARITY` | `parity == 1` |
| `6` | `!SAMPLE` | `sample_bit == 0` | `14` | `!PARITY` | `parity == 0` |
| `7` | `EVENT` | `|((rise|fall) & (event_mask|trig_mask))` | `15` | `!EVENT` | `!EVENT` |

### 4.5 Side-Set GPIO Encoding (`OP_GPIO`, `insn[1:0]`)

| `insn[1]` (`SIDE_EN`) | `insn[0]` (`SIDE_VAL`) | Action |
|---:|---:|---|
| `0` | `x` | Side-set disabled |
| `1` | `0` | Drive auxiliary pin `CSR 7[3:1]` low (`oe=1, data=0`, open-drain respected) |
| `1` | `1` | Drive auxiliary pin `CSR 7[3:1]` high (`oe=1, data=1`, open-drain respected) |

Assembler syntax: append `SIDE=0` or `SIDE=1` to any GPIO instruction (e.g., `OUT P1, SIDE=0`, `IN P2, SIDE=1`). If `side_pin` is owned by an active stream/bit engine, `FAULT_CONFLICT` fires.

### 4.6 Fault Cause Codes (`FAULT_*`)

| Code | Name | Trigger Condition |
|---:|---|---|
| `0` | `FAULT_NONE` | Clean `HALT` or no fault |
| `1` | `FAULT_ILLEGAL` | `DELAY 0`, `OP_SYS` sub-op `> 6`, or `RET` with nonzero operand |
| `2` | `FAULT_CONFLICT` | `OP_GPIO`/side-set targeting owned pin, `CSRW` while `busy`, `START`/`ARM` while `busy` or nonzero `insn[8:0]` |
| `3` | `FAULT_MEM` | `LD`/`ST` while `stream_busy` or `R[base] + off >= 1024` |
| `4` | `FAULT_CELL` | `CELL` executed while unarmed, or `bit_engine` boundary underrun |
| `5` | `FAULT_WATCHDOG` | Blocking instruction stall reaches `watchdog` (`CSR 4–5`, when nonzero) |
| `6` | `FAULT_STACK` | `CALL` at `sp == 16` or `RET` at `sp == 0` |

### 4.7 Execution, Stall, and Timing Semantics

- **Single-cycle retire:** Non-blocking instructions execute in **1 clock cycle** (synchronous IMEM fetch presents `next_imem_addr` directly to `instruction_memory`).
- **Two-cycle `LD`:** `OP_MEM` with `st = 0` stalls 1 cycle (`load_pending`) to absorb the synchronous Packet SRAM read. On `pause_req` or `brk_hit`, `load_pending` clears so paused debug reads never corrupt an in-flight `LD`.
- **Blocking stalls:** `OP_WAIT`, `OP_DELAY`, `OP_AT`, `OP_BIT.CELL`, and `OP_BIT.JOIN` hold `pc` and reissue `next_imem_addr` without repeating side effects until their exit condition is met or `watchdog` expires.

---

## 5. Control & Status Register (CSR) Map

All **96 CSRs (`0–95`)** lie inside firmware `CSRR`/`CSRW`'s `7`-bit address space (`0–127`). When halted, host SPI (`space = 2`) and SWD (`0x3000 + 2*csr`) access the same register bank.

### 5.1 Core Scalar & Status CSRs (`0–23`)

| CSR | Hex | Access | Reset | Fields / Description |
|---:|---|---|---|---|
| `0` | `0x00` | RW | `0` | `entry_pc[7:0]` — start address on `go` |
| `1` | `0x01` | RO | `0` | `status`: `[5]` `late`, `[4]` `|cause`, `[3]` `stream_error`, `[2]` `stream_done`, `[1]` `armed`, `[0]` `running` |
| `2` | `0x02` | RO | `0` | `fault_pc[7:0]` — PC of last `HALT` or fault |
| `3` | `0x03` | RO | `0` | `cause[7:0]` — `FAULT_*` code |
| `4` | `0x04` | RW | `0` | `watchdog[15:0]` — stall timeout low word |
| `5` | `0x05` | RW | `0` | `watchdog[23:16]` — stall timeout high byte (`0` disables) |
| `6` | `0x06` | RW | `0` | `open_drain[7:0]` — per-pin open-drain mask for `P0–P7` |
| `7` | `0x07` | RW | `0` | `[3:1]` `side_pin[2:0]` · `[0]` `msb_first` |
| `8` | `0x08` | RW | `0` | `event_mask[7:0]` — sticky edge mask feeding `BR EVENT` |
| `9` | `0x09` | RO | `0` | `rising[7:0]` — sticky rising edge flags |
| `10` | `0x0A` | RO | `0` | `falling[7:0]` — sticky falling edge flags |
| `11` | `0x0B` | RO | `0` | `message[7:0]` — last `SIGNAL` byte |
| `12` | `0x0C` | RO | `0` | `age[15:0]` — saturating cycle counter since `MARK` |
| `13` | `0x0D` | RO | `0` | `ui_sync[4:0]` — 2-FF synchronized `ui_in[7:3]` |
| `14` | `0x0E` | RO | `0` | `length[15:0]` — received bit count from `stream_rx` |
| `15` | `0x0F` | RO | `0` | `[0]` `sample_bit` — last `bit_engine` sampled RX bit |
| `16` | `0x10` | RO | `0` | `active_crc[15:0]` — CRC low word (muxed across active engine) |
| `17` | `0x11` | RO | `0` | `active_crc[31:16]` — CRC high word |
| `18` | `0x12` | RO | `0` | `run_length[7:0]` — consecutive identical bits observed |
| `19` | `0x13` | RO | `0` | `phase[15:0]` — `bit_engine` bit-timer phase |
| `20` | `0x14` | RO | `0` | `[1]` `stream_error`, `[0]` `stream_done` |
| `21` | `0x15` | RO | `0` | `first_word[15:0]` — first captured RX word |
| `22` | `0x16` | RO | `0` | `second_word[15:0]` — second captured RX word |
| `23` | `0x17` | RO | `0` | `since_eop[15:0]` — cycles elapsed since end-of-packet |

### 5.2 Paging, Debug & Trace Extension CSRs (`24–31`)

| CSR | Name | Access | Reset | Fields / Description |
|---:|---|---|---|---|
| `24` | `CSR_PAGE` | RW* | `0` | `[5:4]` `next_page`, `[3:2]` `data_page`, `[1:0]` `code_page` (`*code_page` written only when halted) |
| `25` | `CSR_NEXT_PAGE` | RW | `0` | `[1:0]` `next_page` — target page latched into `code_page` on next taken `BR`/`CALL` |
| `26` | `CSR_BRK_CTRL` | RW | `0` | `[10]` `brk_en`, `[9:8]` `brk_page`, `[7:0]` `brk_pc` |
| `27` | `CSR_TRIG_MASK` | RW | `0` | `[7:0]` `trig_mask` — pin-change trigger feeding `BR EVENT` and `uo_out[1]` |
| `28` | `CSR_TRACE_CTRL` | RW | `0` | `[7]` `ts_sat` (`0`:wrap,`1`:clamp `0xFFFF`), `[6:5]` `ts_div` (`÷1/÷16/÷256/÷4096`), `[4]` clear (self-clearing strobe), `[3:2]` `mode`, `[1]` `wrap`, `[0]` `en` |
| `29` | `CSR_TRACE_PTR` | RO | `0` | `[15]` `trace_full`, `[14]` `trace_ts_ovf` (sticky), `[8:0]` `trace_ptr` (`0..511`) |
| `30` | `CSR_TRACE_ADDR` | RW | `0` | `[9:1]` SRAM word (`0..511`), `[0]` halfword select (`0`:lo, `1`:hi) |
| `31` | `CSR_TRACE_DATA` | RO | `0` | `[15:0]` `{pc[7:0], samples[7:0]}` (`addr[0]=0`) or `trace_ts[15:0]` (`addr[0]=1`) |

### 5.3 Hardware Protocol Profile Banks (`32–95`, `NUM_PROFILES = 2`)

| Slot | Decimal CSRs | Hex CSRs | Storage |
|---:|---|---|---|
| **Slot `0`** | `32–63` | `0x20–0x3F` | `32 × 16`-bit flip-flop bank (masked by `profile_mask()`) |
| **Slot `1`** | `64–95` | `0x40–0x5F` | `32 × 16`-bit flip-flop bank (masked by `profile_mask()`) |

Profile writes are blocked while `stream_busy || armed` so an active transfer's configuration cannot mutate mid-frame.

### 5.4 Profile Word Offset Map (`PROF_*`, Stride 32)

| Offset | Symbol | Mask | Function |
|---:|---|---|---|
| `0` | `PROF_MASK` | `0x00FF` | Active pin bitmask (`P0–P7`) |
| `1` | `PROF_PINS` | `0x0777` | Primary TX/RX/qualifier pin selection |
| `2` | `PROF_CODE` | `0x0007` | Line coding (NRZ / NRZI / Manchester) + differential pair enable |
| `3` | `PROF_ORDER` | `0x0001` | Bit order (`0` = LSB-first, `1` = MSB-first) |
| `4` | `PROF_PERIOD` | `0xFFFF` | Bit cell period in core clock cycles (minimum `4`) |
| `5` | `PROF_SAMPLE` | `0xFFFF` | RX sample offset within bit cell |
| `6` | `PROF_CORRECT` | `0xFFFF` | RX phase-correction limit (SJW step) |
| `7` | *(reserved)* | `0x0000` | Hardwired zero (unimplemented) |
| `8` | `PROF_BASE` | `0x03FF` | `10`-bit Packet SRAM base word address (`0..1023`) |
| `9` | `PROF_SIZE` | `0xFFFF` | TX payload bit count or RX bit capacity |
| `10` | `PROF_SKIP` | `0xFFFF` | Leading unstuffed/un-CRC'd prefix bits |
| `11` | `PROF_STUFF` | `0x01FF` | `[7:0]` run threshold (`0` disables) · `[8]` stuff rule polarity |
| `12` | `PROF_CRC` | `0x007F` | CRC enable, width (`1..32`), and shift direction |
| `13–14` | `PROF_POLY_LO/HI` | `0xFFFF` | `32`-bit CRC polynomial (low word first) |
| `15–16` | `PROF_SEED_LO/HI` | `0xFFFF` | `32`-bit CRC initial seed |
| `17–18` | `PROF_XOR_LO/HI` | `0xFFFF` | `32`-bit CRC final XOR mask |
| `19` | `PROF_CHECK` | `0x0001` | RX CRC check enable |
| `20–21` | `PROF_RESIDUE_LO/HI` | `0xFFFF` | Expected raw `32`-bit CRC residue |
| `22` | `PROF_DELIMITER` | `0xFFFF` | Start/sync delimiter pattern |
| `23` | `PROF_PREFIX` | `0xFFFF` | Preamble/prefix bit length |
| `24` | `PROF_TRIGGER` | `0x0003` | RX start trigger configuration |
| `25` | `PROF_TAIL` | `0x0001` | EOP tail enable |
| `26–27` | `PROF_TAIL_A` / `_TIME` | `0x00FF` / `0xFFFF` | First tail symbol (e.g., USB SE0) and duration |
| `28–29` | `PROF_TAIL_B` / `_TIME` | `0x00FF` / `0xFFFF` | Second tail symbol (e.g., USB J) and duration |
| `30` | `PROF_LAUNCH` | `0xFFFF` | Minimum launch delay relative to `since_eop` |
| `31` | `PROF_LIMIT` | `0xFFFF` | Maximum stream duration |

---

## 6. Host Programming & Debug Interfaces

### 6.1 Mode-0 SPI Host Loader (`ui_in[4] = 0`)

Each transaction is **32 bits** (two 16-bit halves, MSB first) while `CS_n` (`ui_in[2]`) is low:

- **Header (`16` bits):** `[15]` = `read` (`1`=read, `0`=write) · `[14:10]` = `0` · `[9:8]` = `space` · `[7:0]` = `address`.
  - `space = 0`: `IMEM` (halted, active `code_page`)
  - `space = 1`: `DMEM` (halted & `!stream_busy`, active `data_page`)
  - `space = 2`: `CSR` (halted; `address=1` `status` readable while running)
  - `space = 3`: Run control (`bit 0`: `1`=start, `0`=stop)
- **Payload (`16` bits):** Write data commits **atomically on `CS_n` rising edge** only if `count == 32` and `header[14:10] == 0`. On reads, `read_data` is snapshotted on bit 16 for coherent shift-out of volatile CSRs.
- **Timing requirement:** Keep each `SCLK` half-period `>= 5` core clock cycles (`<= 2.5 MHz` SPI at `25 MHz` core clock).

### 6.2 SWD Debug Target & Halfword Access Port (`ui_in[4] = 1`)

Setting `ui_in[4] = 1` switches the host loader to `swd_target` (`SWCLK = ui_in[3]`, `SWDIO = uio[7]`) bridged through `debug_control`:

| Byte Address | Access | Description |
|---|---|---|
| `0x0000` | RW | `CTRL`: read `{15'b0, waiting}`; write `[0]` `1`=pause / `0`=resume, `[1]` soft CPU reset |
| `0x0004` | RO | `STATUS`: `{stream_error, stepping, paused, busy|armed, |cause, waiting, !running, running}` |
| `0x0008` | RO | `PC`: current `{8'b0, pc}` |
| `0x000C` | RW | `ENTRY`: `entry_pc` (blocked while running) |
| `0x0010` | RW | `FAULT`: read `{fault_pc, cause}`; write `[0]=1` to clear |
| `0x0014` | WO | `STEP`: write `[0]=1` to single-step one instruction (blocked while running) |
| `0x0020` | WO | `RESET`: bitmask `[4:0]` targeting `{pin, rx, tx, bit, cpu}` |
| `0x0028` | RO | `STATE`: `{13'b0, busy, armed, running}` |
| `0x002C` | RW | `HISTORY`: sticky reset-cause bits (write mask to clear) |
| `0x0030` | WO | `SYS_RESET`: write `[0]=1` for full synchronous reset |
| `0x0100–0x013C` | RO | Live GPR readback (`R0–R15`, `4`-byte stride) |
| `0x1000–0x11FE` | RW | `IMEM` window (active `code_page`, `2`-byte stride; blocked while running) |
| `0x2000–0x21FE` | RW | `DMEM` window (active `data_page`, `2`-byte stride; blocked while running/`busy`) |
| `0x3000–0x30BE` | RW/RO | `CSR 0–95` window (`2`-byte stride; enforces exact RO/RW mask; blocked while running/`busy`/`armed`) |

Unmapped addresses return SWD `FAULT`; blocked accesses (e.g., DMEM while streaming) return SWD `WAIT`.

### 6.3 Breakpoints, Single-Step, and Selective Reset

- **Breakpoint (`CSR 26`):** Fires when `{code_page, pc} == {brk_page, brk_pc}` and `brk_en = 1`, pausing **before** instruction retire and freezing serial engines on the exact same cycle (`brk_hit_out → freeze`). `resume_req` sets `brk_skip = 1` for one retire so `STEP` or `RUN` advances past the breakpointed instruction without re-triggering.
- **Single-step (`0x0014`):** Retires exactly one instruction (waiting out stalls if blocking), then returns to `paused = 1`.

---

## 7. Programmable Serial Datapath

### 7.1 Stream Engines (`stream_tx`, `stream_rx`)

- **`stream_tx` FSM (`TX_IDLE → TX_PRIME → TX_SEND → TX_TAIL_A → TX_TAIL_B`):** Prefetches `16`-bit words from Packet SRAM using full `10`-bit word addressing (`index[ADDR_W+3:4]`), computes optional CRC-1..32, applies bit stuffing, drives NRZ / NRZI / Manchester (single-ended or differential partner `pin ^ 1`), appends programmable two-stage EOP tails (e.g., USB SE0 + J), and honors `PROF_LAUNCH` delay against `since_eop`.
- **`stream_rx` FSM (`RX_IDLE → RX_ARM_RX → RX_RECEIVE → RX_END_ZERO → RX_END_J`):** Waits for start trigger, tracks incoming transitions with SJW phase correction (`PROF_CORRECT`), destuffs, verifies CRC against `PROF_RESIDUE`, packs received words into Packet SRAM (up to 1,024 words), exposes `first_word` (`CSR 21`) / `second_word` (`CSR 22`), and records `since_eop` (`CSR 23`). `first_word`/`second_word` clear cleanly on `go`, `clear`, and `START RX`.
- **DMA & buffer fix:** Both engines use parameterized `index[ADDR_W+3:4]` (`DMEM_ADDR_W = 10`), supporting streams exceeding 256 words (`over_256` coverage bins hit in both TX and RX).

### 7.2 Bit-Cell Engine (`bit_engine`)

For protocols that require per-bit firmware decisions (such as CAN arbitration, ACK slots, and stuff-error handling), `OP_BIT` provides `ARM`/`CELL`/`DISARM`/`JOIN`/`CRCINIT`/`RUNCLR`/`SAMPLE`/`TAG`. Each `CELL` drives one bit on the boundary, waits until the sample point, captures `sample_bit`, computes `mismatch` (`TX XOR RX`), tracks `run_length`, asserts `stuff_due`, and lets firmware branch immediately on `MISMATCH` or `STUFF`. Stream mode and bit mode are mutually exclusive.

### 7.3 Shared CRC-1..32 Helper & Line Coding

`asic_pkg::crc_step()` advances arbitrary 1–32-bit polynomials (normal left-shift or reflected right-shift) one logical bit per cycle, reused identically across `bit_engine`, `stream_tx`, and `stream_rx`.

---

## 8. Architectural Trade-Offs & Optimization History

### 8.1 Key Design Decisions

| Decision | Trade-Off & Rationale |
|---|---|
| **`3 × 1024×16` single-port SRAM** | Uses `~239k µm²` of macro area to deliver **6 KB** of memory (far smaller than FFs) while keeping IMEM, DMEM, and Trace completely contention-free |
| **Direct `.A_DOUT` SRAM read** | Eliminated a redundant output register that caused 2-cycle read latency in early GLS (`BUG-01`); trades ~`6–8 MHz` slow-corner margin for true single-cycle instruction fetch |
| **`profiles` in FFs (`2 × 32`)** | Trades `1,024` FFs (`~50k µm²`) for single-cycle, zero-contention `512`-bit profile reads by live serial engines |
| **Single-word timestamped trace** | Uses `{ts_delta[7:0], samples[7:0]}` + 2-bit prescaler + sticky overflow instead of a 4th SRAM macro (would add `+33.3%` macro area) |
| **Minimal side-set (`OP_GPIO` only)** | Reuses existing reserved `insn[1:0]` bits + `CSR 7[3:1]` without adding a new opcode family or widening the ISA |

### 8.2 Routing-Congestion Refactor (`41ff0ed` → `a1582f7`)

Initial `3 × 1024×16` PnR runs (`0edd029`, `dc01e4b`) failed `DRT-0218` with `103.55–107.55%` `Metal3` overflow. Clustering the three SRAM macros on the left with `GRT_ADJUSTMENT: 0.15` (`658b422`) cleared `GRT` but stalled DRT at **`103,558` Iter 0 violations (`41m 22s`)**. Commit **`a1582f7`** performed two surgical RTL optimizations:

1. **Shared 2R/1W `sequencer.sv` register file:** Collapsed 6 parallel `16:1` read muxes and 4 writeback trees into `rd_idx_a`/`rd_idx_b` + single `wr_en`/`wr_idx`/`wr_data` port (keeping `debug_data = regs[debug_index]` for live SWD reads).
2. **`NUM_PROFILES: 4 → 2`:** Reduced profile storage from `2,048` → `1,024` FFs and shrunk the engine read mux from `4:1` to `2:1` (`CSRs 32–95`, all reachable via 7-bit `CSRR`/`CSRW`).

| Metric | Before (`0edd029` / `658b422`) | After (`a1582f7` · `51888566198`) | Delta |
|---|---:|---:|---:|
| **Yosys post-`opt` cells** | `4,329` | **`3,277`** | **`-24.3%`** |
| **Total instances (OpenROAD)** | `30,011` | **`20,885`** | **`-30.4%`** |
| **Pre-CTS utilization** | `56.0%` | **`44.7%`** | **`-11.3 pts`** |
| **GRT `Metal3` usage** | `103.55–107.55%` (ovf) | **`58.09%` (`0` ovf)** | **Cleared** |
| **GRT total wirelength** | `4.66–4.73 m` | **`2.39 m`** | **`-48.7%`** |
| **DRT Iter 0 violations** | `103,558` | **`28,814`** | **`-72.2%`** |
| **DRT Iter 0 runtime** | `41m 22s` | **`10m 49s`** | **`3.8×` faster** |
| **Final DRT / Signoff** | Stalled (~50k `Metal3`) | **`0` viols (`1h 15m 18s` total)** | **Clean PASS** |

### 8.3 `rtl/` vs. `src/` Synthesis Compatibility

`rtl/*.sv` uses clean `import asic_pkg::*;` for readability and simulation. Because LibreLane's classic Yosys frontend (`read_verilog -sv`) rejects `import asic_pkg::*;` (`BUG-24`), `src/*.sv` carries functionally identical copies with explicit `asic_pkg::` qualifiers and `src/word_ram.sv` wrapping `RM_IHPSG13_1P_1024x16_c2_bm_bist` under `` `ifdef SYNTHESIS ``.

---

## 9. Toolchain & Firmware Development

### 9.1 Two-Pass Assembler & Golden Reference Model

- **`firmware/assembler.py`:** Pure-Python two-pass assembler supporting labels, `far_call()` / `far_branch()` cross-page macros, `constant()` (`LDI`+`LHI`), `delay()` chaining (`>4095` cycles), `SIDE=0/1` side-set annotations, and bounds checking on registers, pin IDs, immediates, and 256-word pages.
- **`firmware/vectors.py` & `firmware/regression.py`:** Independent Python ISA/protocol reference model that generates `build/vectors.txt` (`301` cases, `2.0 MB`) with cycle-exact expected bus transactions (`PROTOCOL_SEED` configurable).

### 9.2 Adding a Custom Protocol (Zero RTL Changes)

1. Write assembly lines in Python using `assembler.assemble()` (optionally configure `CSR 32–63` / `64–95` via `profile()` if using `stream_tx`/`stream_rx`/`bit_engine`).
2. Load `IMEM` via SPI (`space = 0`) or SWD (`0x1000+`), optionally load payload words into `DMEM` (`space = 1`), and set `entry_pc` (`CSR 0`).
3. Write `1` to run control (`space = 3`) or clear `pause` via SWD (`0x0000`).
4. Read `uo_out[1]` IRQ / `CSR 11` (`message`), `CSR 14/21/22` (RX length/words), or `trace_memory` (`CSR 30–31`).

### 9.3 Verified Protocol Firmware Suite (301 Cases)

All cases below executed and passed with **0 mismatches** in **both** RTL simulation and post-PnR gate-level simulation (`build/vectors.txt`, `a1582f7`):

| Category | Cases | Coverage Scope |
|---|---:|---|
| **UART** | `53` | `49` TX (`6250`/`3125` baud divisors, randomized payloads) + `4` RX |
| **SPI** | `41` | `10` each across Modes `0, 1, 2, 3` + `spi_xfer` |
| **I²C** | `18` | `8` × `600`-cycle, `8` × `150`-cycle, `i2c_subroutine`, `i2c_stuck` |
| **JTAG** | `7` | `3` IR scans, `3` DR scans, `jtag_subroutine` |
| **SWD (emulated)** | `5` | `swd_read0`, `4` × `swd_read1` |
| **PS/2** | `11` | `1800–3000`-cycle randomized clock periods + `ps2_missing` |
| **CAN** | `56` | `27` TX, `26` RX (incl. stuff-error injection), `3` resync |
| **USB** | `25` | `18` data frames, `6` token frames, `usb_missing` |
| **Ethernet-style** | `17` | `7` TX, `10` RX (Manchester-encoded frames) |
| **Streams & Core** | `27` | `9` stream tests, `call`/`ret`, `gpio`, `ram`, `packet`, `missed`, `unarmed`, `double`, `isa_full`, `reset`, `host` |
| **Debug, Side-Set & Trace** | `41` | `debug_*` (step/brk/live/csr/cdc/p7/cross-page/reset/fault), `side_set_*` (`2`), `trace_*` (`10` incl. `5` `trace_ts`), `trig_mask` |
| **Total** | **`301`** | **`2,364,115` bus/pin checks · `0` mismatches** |

### 9.4 Software Logic-Analyzer Capability

Separate from the dedicated `512×32` hardware trace buffer (`CSR 28–31`), firmware can execute a loadable polling/edge-triggered capture routine that samples `P0–P7` (`GET`/`IN`/`SAMPLE`), pairs samples with `age` timestamps, and writes up to `1,024` words to Packet SRAM for post-halt SPI/SWD readout.

---

## 10. Verification Methodology & Coverage

### 10.1 UVM Verification Architecture

- **Framework:** UVM `1800.2-2020.3.2` (`tb/uvm/` — `bus_item`, `vector_sequence`, `protocol_driver`, `protocol_scoreboard`, `protocol_env`, `protocol_test`) running under **Verilator `5.054`** (`--binary --timing --assert`).
- **Golden checking:** Every cycle-level pin/output/oe transition and host readback is checked by `protocol_scoreboard` against the independent Python reference model.
- **Seed robustness:** Prior to the final `8`-test feature addition (`293`-case suite), **20/20 randomized seeds** (`101..2020`) passed (`47,261,818` checks, `0` mismatches, `100.00%` coverage per seed).

### 10.2 Functional Coverage Report (`262/262` = `100.00%`)

Generated natively via Verilator `5.054` `covergroup`s (`tb/protocol_cov.sv`) and formatted by `tb/coverage_report.py` (`build/coverage_report.txt`):

| Covergroup | Coverpoints | Hit / Total | Coverage |
|---|---|---:|---:|
| **`cg_isa`** | `cp_op` (16), `cp_alu` (8), `cp_bit` (8), `cp_gpio` (8), `cp_shift` (8), `cp_sys` (7), `cp_reg_dst` (16), `cp_reg_imm` (16), `cp_br_cond` (16), `cp_br_taken` (2), `cp_sp` (3), `cx_br` (31) | **`139 / 139`** | **`100.00%`** |
| **`cg_paging_mem`** | `cp_code_page` (4), `cp_data_page` (4), `cp_next_page` (4), `cp_dmem_region` (6), `cx_page_xfer` (16) | **`34 / 34`** | **`100.00%`** |
| **`cg_ext_features`** | `cp_brk_page` (2), `cp_brk_stream` (2), `cp_side_en` (2), `cp_side_val` (2), `cp_side_alias` (2), `cp_side_conflict` (1), `cp_trace_mode` (4), `cp_trace_wrap_full` (4), `cp_trace_half` (2), `cp_trace_ts_div` (4), `cp_trace_ts_ovf` (2), `cp_trace_ts_sat` (2), `cp_trig_irq` (2) | **`31 / 31`** | **`100.00%`** |
| **`cg_streams`** | `cp_tx_state` (5), `cp_rx_state` (5), `cp_tx_coding` (3), `cp_rx_coding` (3), `cp_tx_order` (2), `cp_rx_order` (2), `cp_tx_long` (2), `cp_rx_long` (2), `cp_tx_outcome` (2), `cp_rx_outcome` (2), `cp_bit_stuff` (1), `cp_bit_mismatch` (1), `cp_bit_resync` (1) | **`31 / 31`** | **`100.00%`** |
| **`cg_host_swd`** | `cp_mode` (2), `cp_p7_mux` (2), `cp_swd_ack` (3), `cp_swd_state` (10), `cp_rst_*` (5), `cp_sys_reset` (1) | **`23 / 23`** | **`100.00%`** |
| **`cg_faults`** | `cp_fault` (6: `illegal`, `conflict`, `mem`, `cell_err`, `watchdog`, `stack`) | **`6 / 6`** | **`100.00%`** |
| **Total** | | **`262 / 262`** | **`100.00%`** |

### 10.3 Formal Equivalence & Static Checks

- **Formal LEC (`sequencer.sv`, `41ff0ed` vs. `a1582f7`):** Using Yosys `0.72+113`, an opcode-guarded bounded sequential SAT miter (`-seq 4`, reset on cycle 1) asserted equality on all `31` output ports (guarding only don't-care shared-mux outputs `ram_addr` on `OP_MEM`, `bus_data` on `OP_MEM|OP_CSR`, and `operand_bit` on `OP_BIT|OP_SHIFT`; all other 28 outputs unconditional):
  - Result: **`SAT proof finished - no model found: SUCCESS!`**
- **Static frontends & structural proofs:** `verilator --lint-only -Wall` (**0 errors, 0 warnings**), `slang 12.1.0` on both `rtl/` and `src/ -DSYNTHESIS` (**0 errors, 0 warnings**), classic `Yosys 0.72+113` (`RC=0`, **`Found 0 SCCs`** across all 12 modules), post-PnR netlist check (**`2,071/2,071` `sg13cmos5l_dfrbpq_1`** async-reset DFFs, **`0` latches**, **`0` tristates**), exhaustive `debug_control` `65,536`-address decode check (**PASS**), and `crc_step()` width sweep (`0..63`, **PASS**).

### 10.4 Representative Bugs Caught & Resolved

Full 27-entry ledger maintained in [`bug_document.md`](bug_document.md). Notable highlights:

- **`BUG-01` (GLS):** Extra output register in `src/word_ram.sv` caused 2-cycle SRAM read latency; fixed by connecting `.A_DOUT(read_data)` directly.
- **`BUG-12` (Functional):** Stream DMA truncated at 256 words (`index[11:4]`); fixed to `index[ADDR_W+3:4]` + `>256`-word regression cases.
- **`BUG-14` / `BUG-15` (CDC / Functional):** Added 2-FF `ui_sync` for `ui_in[7:3]` (`CSR 13`) and immediate `freeze` on `brk_hit_out`.
- **`BUG-22` (Debug):** `CSR 29` (`CSR_TRACE_PTR`) erroneously marked writable in `debug_control.sv`; fixed to read-only.
- **`BUG-23` / `BUG-24` (Frontend):** Resolved `42` chained range-selects rejected by `slang 12.1.0` and qualified `asic_pkg::` in `src/*.sv` for classic Yosys.
- **`BUG-25`–`BUG-27` (PnR):** Resolved `Metal3` `103–107%` overflow / DRT saturation via left-clustered SRAMs, `GRT_ADJUSTMENT: 0.15`, shared 2R/1W regfile, and `NUM_PROFILES: 4→2`.

---

## 11. Post-PnR Gate-Level Simulation (GLS)

Full log and reproduction details are archived in [`gls_simulation.md`](gls_simulation.md).

### 11.1 Simulation Environment

| Component | Artifact / Version |
|---|---|
| **DUT Netlist** | `tt_um_jane_protocol_asic.v` (extracted from run `51958369197` `tt_submission`) |
| **SRAM Macro Model** | `RM_IHPSG13_1P_1024x16_c2_bm_bist.v` + `RM_IHPSG13_1P_core_behavioral_bm_bist.v` |
| **Stdcell Models** | `sg13cmos5l_stdcell_verilator.v` + `ihp_udp_behavioral.sv` |
| **Testbench** | `gls_tb_top.sv` (passive pin-safety assertion during reset/halt), `tb/bus_if.sv`, `tb/protocol_test_pkg.sv`, `rtl/asic_pkg.sv` |
| **Simulator** | Verilator `5.054` (`--binary --timing --assert -DUVM_NO_DPI -DFUNCTIONAL`), UVM `1800.2-2020.3.2` |
| **Build / Run Time** | **`1 m 30 s`** combined (compile + full 310-case regression) |

### 11.2 GLS Regression Result

```text
SUMMARY cases=310 checks=2364320 mismatches=0
UVM_WARNING :    2
UVM_ERROR   :    0
UVM_FATAL   :    0
```

> **Note on `UVM_WARNING : 2`:** Both warnings originate inside Accellera's UVM `1800.2-2020.3.2` library due to `-DUVM_NO_DPI`: `[NO_DPI_USED]` (`uvm_root.svh:549`) and `[NO_VISIT_CHECK]` (`uvm_traversal.svh:314`). Neither reflects any RTL, netlist, macro, or testbench defect.

---

## 12. Physical Implementation & Signoff Results

### 12.1 Floorplan & LibreLane Configuration

From `src/config.json` (Tiny Tapeout `ttihp27a` Classic flow + `Project.ExtendPowerStripes`):

- **Clock (current target):** `CLOCK_PERIOD: 25` ns (`40.0 MHz`), `CLOCK_PORT: "clk"` *(last completed signoff run `51958369197` ran at `40 ns` / `25.0 MHz`)*.
- **SRAM Placement (`RM_IHPSG13_1P_1024x16_c2_bm_bist`, orientation `FS`):**
  - `core.instruction_memory.sram`: `[24.0, 18.9] µm`
  - `core.packet_memory.sram`: `[288.0, 18.9] µm`
  - `core.trace_memory.sram`: `[552.0, 18.9] µm`
- **Power / Routing:** `PDN_CFG: pdn_cfg.tcl`, `FP_PDN_VPITCH: 44.96`, `FP_PDN_VWIDTH: 2.1`, `FP_PDN_VSPACING: 3.52`, `FP_PDN_VOFFSET: 6.15`, `PL_TARGET_DENSITY_PCT: 50`, `GRT_ADJUSTMENT: 0.15`, `DRT_OPT_ITERS: 40`, `RUN_CTS: 1`, `RUN_LVS: true`.
- **PDN Note:** `RUN_IRDROP_REPORT: false` was set to avoid known false `PSM-0043`/`PSM-0069` macro-stripe flags (`BUG-09`); power pin continuity is verified by `ExtendPowerStripes` + LVS (`Circuits match uniquely.`).

### 12.2 Synthesis, Area, Utilization & Routing Signoff

| Metric | Value | Status |
|---|---|---|
| **Die Area / Core Area** | `1,225,260 µm²` / `1,165,280 µm²` | `8×4` tile |
| **Total Instances (post-synth)** | `20,675` (`20,672` stdcells + `3` SRAM macros) | — |
| **Stdcell Area / Sequential Area** | `283,705.6 µm²` / `101,455.8 µm²` (`2,071` FFs, `35.76%`) | — |
| **Post-PnR Utilization** | **`50.18%`** total · **`37.33%`** stdcell (`44.9%` pre-CTS) | Optimal |
| **GRT `Metal3` Usage** | **`57.23%`** (`global_route__wirelength`: `2,346,969 µm`) | **`0/0/0` ovf** |
| **Final Wirelength** | **`1,908,751 µm`** (`1.909 m`; longest net `1,684.6 µm`) | Clean |
| **Routing DRC / Disconnected Pins** | `0` errors / `0` critical disconnected pins | **CLEAR** |
| **XOR / Antenna** | `0` XOR diffs · `0` violating nets · `0` violating pins | **CLEAR** |
| **KLayout DRC (`ihp-sg13cmos5l`)** | `0` errors (`RUN_MAGIC_DRC: 0` per Tiny Tapeout SRAM rule) | **CLEAR** |
| **LVS** | `Circuits match uniquely.` | **CLEAR** |
| **Tiny Tapeout Precheck** | Job `160686800550` (`8m 51s`) | **PASS** |

### 12.3 Multi-Corner Static Timing Analysis (`40 ns` / `25 MHz`)

| Corner | Setup Slack (`WNS`) | Critical Period | Implied Max Fmax | Hold Slack (`WNS`) |
|---|---:|---:|---:|---:|
| **Slow** (`1.08V`, `125°C` — *signoff bound*) | **`+5.789 ns`** | `34.211 ns` | **`~29.2 MHz`** | **`+0.591 ns`** |
| **Typical** (`1.20V`, `25°C` — *nominal bench*) | **`+15.638 ns`** | `24.362 ns` | **`~41.0 MHz`** | **`+0.277 ns`** |
| **Fast** (`1.32V`, `-40°C`) | **`+21.340 ns`** | `18.660 ns` | **`~53.6 MHz`** | **`+0.084 ns`** |

### 12.4 Silicon Layout & DEF-Extracted Block Placement

**Full-chip GDS render** (`tt_um_jane_protocol_asic.gds`, `17,242 × 7,106` px source = `10 px/µm`):

![Real GDS layout render of tt_um_jane_protocol_asic](docs/images/gds_render.jpg)

**Post-PnR physical block placement** (overlay of `1,995` driver instances extracted from `runs/wokwi/final/def/tt_um_jane_protocol_asic.def`, `P12–P88` cluster bounds):

![Post-PnR physical block placement of tt_um_jane_protocol_asic](docs/images/gds_blocks_real.png)

| Block | Color | Mapped Drivers | Mean `(x, y)` µm | Core Cluster (`P10–P90` X / Y µm) |
|---|---|---:|---|---|
| **Profile Bank (`2×32`)** | Purple | `742` | `(1285.4, 444.0)` | `[1026, 1489]` / `[268, 639]` |
| **Sequencer (16-bit CPU)** | Green | `603` | `(516.0, 420.9)` | `[37, 944]` / `[64, 650]` |
| **Stream RX + CRC** | Cyan | `192` | `(1147.3, 237.7)` | `[819, 1635]` / `[49, 586]` |
| **Debug & Trace Ctrl** | Rose | `125` | `(751.2, 491.6)` | `[549, 924]` / `[405, 631]` |
| **Bit Engine / CRC** | Red | `102` | `(1399.5, 362.5)` | `[549, 1704]` / `[136, 571]` |
| **Stream TX + CRC** | Blue | `87` | `(1299.3, 297.4)` | `[980, 1579]` / `[113, 578]` |
| **SWD Target** | Yellow | `66` | `(432.8, 663.9)` | `[300, 569]` / `[635, 688]` |
| **SPI Host Port** | Orange | `62` | `(500.4, 617.7)` | `[393, 603]` / `[571, 665]` |
| **GPIO Pin Bank** | Teal | `16` | `(415.4, 644.5)` | `[149, 625]` / `[597, 688]` |

---

## 13. Reproducibility & Artifact Index

### 13.1 Repository Layout

- `rtl/` — Clean simulation RTL (`import asic_pkg::*;`, behavioral `word_ram.sv`)
- `src/` — Synthesis/PnR sources (`asic_pkg::`-qualified for classic Yosys, `RM_IHPSG13_1P_1024x16_c2_bm_bist.v`, `config.json`, `pdn_cfg.tcl`)
- `firmware/` — `assembler.py`, `vectors.py`, `regression.py`, `slow_protocols.py`, `can.py`, `streams.py`, `control.py`, `debug.py`
- `tb/` — `bus_if.sv`, `protocol_test_pkg.sv`, `tb_top.sv`, `protocol_cov.sv`, `coverage_report.py`, `check_results.py`, `uvm/`
- `docs/` — `images/` (`architecture_block_diagram.jpg`, `gds_render.jpg`, `gds_blocks_real.png`), `gls_sram_latency_bug.md`
- Root docs — `protocol_emulator_official.md`/`.pdf`, `gls_simulation.md`, `bug_document.md`, `info.yaml`, `Makefile`

### 13.2 Reproduction Commands

```bash
# 1. Verilator lint + 301-case UVM RTL regression + functional coverage report
make test

# 2. Classic Yosys hierarchy/elab check on synthesis copies
yosys -p "read_verilog -sv -DSYNTHESIS src/RM_IHPSG13_1P_1024x16_c2_bm_bist.v \
  src/asic_pkg.sv src/bit_engine.sv src/debug_control.sv src/host_port.sv \
  src/pin_bank.sv src/protocol_asic.sv src/reset_controller.sv src/sequencer.sv \
  src/stream_rx.sv src/stream_tx.sv src/swd_target.sv src/tt_um_jane_protocol_asic.v \
  src/word_ram.sv; synth -flatten -top tt_um_jane_protocol_asic; check -assert"

# 3. Post-PnR GLS (requires tt_um_jane_protocol_asic.v + IHP stdcell/SRAM models)
verilator --binary --timing --assert --top-module gls_tb_top --Mdir "$OBJDIR" -j 8 \
  -DUVM_NO_DPI -DFUNCTIONAL -I../1800.2-2020.3.2/src -Itb \
  -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-IMPLICIT -Wno-UNOPTFLAT \
  -Wno-PINMISSING -Wno-fatal -MAKEFLAGS "OPT_FAST=-O1 OPT_SLOW=-O0" \
  ../1800.2-2020.3.2/src/uvm_pkg.sv rtl/asic_pkg.sv \
  "$GLS_DIR/ihp_udp_behavioral.sv" "$GLS_DIR/sg13cmos5l_stdcell_verilator.v" \
  "$GLS_DIR/RM_IHPSG13_1P_core_behavioral_bm_bist.v" "$GLS_DIR/RM_IHPSG13_1P_1024x16_c2_bm_bist.v" \
  "$NETLIST" tb/bus_if.sv tb/protocol_test_pkg.sv "$GLS_DIR/gls_tb_top.sv"
"$OBJDIR/Vgls_tb_top" +VECTORS=build/vectors.txt > gls_results.log 2>&1
```

### 13.3 Run `51888566198` Submission Artifacts

| Artifact | Size | Contents |
|---|---:|---|
| `tt_submission` | `14.9 MB` | `tt_um_jane_protocol_asic.gds` (`27.3 MB`), `.oas`, `.lef`, `.v` (`4.9 MB`), `.nom.spef` (`31.9 MB`), `stats/metrics.csv` |
| `gds_render` | `18.7 MB` | `gds_render.png` (`17,242 × 7,106` px) |
| `precheck_reports` | `7 KB` | Tiny Tapeout precheck signoff report |
| `GDS_logs` | `288.5 MB` | Full OpenROAD/KLayout/LVS logs, intermediate & final `.def` |

---

## 14. Known Limitations, Validation Status & AI Disclosure

### 14.1 Validation Status Distinction

| Validation Layer | Status | Scope |
|---|---|---|
| **RTL Simulation (UVM + Verilator)** | **PASS** | `301/301` cases · `2,364,115` checks · `262/262` (`100.00%`) coverage |
| **Formal Equivalence (Yosys SAT)** | **PASS** | `sequencer.sv` (`41ff0ed` vs `a1582f7`, guarded `-seq 4`) |
| **Physical Signoff (LibreLane / KLayout / LVS)** | **PASS** | Run `51888566198` · `0` DRC/LVS/Antenna/XOR · Precheck **PASS** |
| **Post-PnR Gate-Level Simulation** | **PASS** | `301/301` cases · `2,364,115` checks · `0` errors (zero-delay behavioral cells + IHP SRAM macro) |
| **FPGA / Hardware Silicon** | **Not yet executed** | Pre-fabrication; demo board testing planned upon shuttle return |

### 14.2 Known Limitations

- **Single-port Packet SRAM:** `stream_tx`/`stream_rx` cannot run concurrently with each other or with CPU `LD`/`ST` (enforced via `FAULT_MEM`).
- **2 simultaneous profile banks:** Up to 2 serial framing profiles stay hot in flip-flops; additional protocols overwrite slot `0` or `1` via CSR writes.
- **25 MHz signoff ceiling:** Single-cycle SRAM-to-execute architecture closes cleanly at `25.0 MHz` slow corner (`~38.5 MHz` typical); reaching `50–60 MHz` slow corner would require multi-stage pipelining in a future revision.
- **No on-chip analog front-end:** Differential/3.3 V/pull-up physical layers (I²C, CAN, USB, 10BASE-T) require external Pmod components.
- **Power-down state loss:** Deselected Tiny Tapeout tiles lose SRAM and register state and must be reloaded via SPI/SWD after selection/reset.
- **Zero-delay GLS:** Post-PnR GLS used zero-delay functional models alongside multi-corner STA; SDF-annotated timing simulation is not part of the Verilator flow.
- **Preamble destuffing corner (`BUG-35`, low):** In `stream_rx.sv`, destuffing state (`pending`/`count`/`last_bit`) runs while `!locked`. Zero impact on USB, Ethernet, or CAN; avoid combining `PROF_PREFIX > 0` with both-polarity stuffing (`PROF_STUFF[8] = 1`) across an unstuffed delimiter.
- **Minor stale comment:** `src/protocol_asic.sv` header comments still mention "four 32-word profile banks" while the RTL parameter `NUM_PROFILES = 2` governs actual hardware (`CSRs 32–95`).

### 14.3 AI-Assistance Disclosure

In accordance with the Jane Street competition FAQ, AI coding assistants were used during this project for RTL/testbench refactoring, verification script authoring, static/CDC/RDC review assistance, log triage during PnR debugging, documentation drafting, and diagram/overlay script generation. All architecture decisions, signoff runs (`51888566198`), formal equivalence checks, RTL regressions, coverage reports, and post-PnR GLS results were executed and verified directly via deterministic EDA tools (Verilator `5.054`, Yosys `0.72+113`, `slang 12.1.0`, OpenROAD, KLayout, Netgen, and Tiny Tapeout Precheck).

---

## Appendix A. Revision History

| Revision | Date | Commit / Run | Summary |
|---|---|---|---|
| `0.1` | `2026-12-23` | `1235038` | Initial `2×256×16`, 8-register prototype |
| `0.5` | `2026-12-25` | `78ad3e7` | 16-register (`R0–R15`) ISA refactor, top-down parameterization |
| `0.8` | `2026-12-26` | `e428c25` | `3×1024×16` (6 KB) SRAM upgrade, paging, breakpoints, trace SRAM, `245` coverage bins |
| `0.9` | `2026-12-26` | `41ff0ed` | Side-set GPIO (`OP_GPIO insn[1:0]`), single-word timestamped trace (`CSR 28–29`), `301` cases / `262` bins |
| `1.2` | `2026-12-31` | `2b10ebd`+ | 2-stage `IF\|EX` pipeline, `slot`/`owned` fanout split, `40 MHz` (`25 ns`) target, `512×32` trace SRAM (`{ts[15:0], pc, samples}`), `CSR 28[7]` `trace_ts_sat`, `>=` prescaler, stop-on-full boundary guard |
| `1.0` | `2026-12-26` | `a1582f7` / `51888566198` | Shared 2R/1W regfile, `NUM_PROFILES = 2`, clean GDS/DRC/LVS/STA/Precheck/GLS (`301/301`) |
| **`1.1`** | **`2026-12-26`** | **`124cf2a` / `51958369197`** | **Fixed `BUG-28`–`BUG-34`, `310/310` RTL & post-PnR GLS PASS, `+5.79 ns` slow / `1.909 m` wire** |

## Appendix B. References

1. Jane Street, *Can you design a chip? Announcing the protocol emulator ASIC competition*, 2026 — [blog.janestreet.com/protocol-emulator-asic-competition](https://blog.janestreet.com/protocol-emulator-asic-competition/)
2. Tiny Tapeout IHP CMOS5L (`ihp-sg13cmos5l`) Template & SRAM Example — [github.com/TinyTapeout/ttihp-cmos5l-sram-example](https://github.com/TinyTapeout/ttihp-cmos5l-sram-example)
3. Repository Supplemental Logs: [`gls_simulation.md`](gls_simulation.md) · [`bug_document.md`](bug_document.md) · [`docs/gls_sram_latency_bug.md`](docs/gls_sram_latency_bug.md)

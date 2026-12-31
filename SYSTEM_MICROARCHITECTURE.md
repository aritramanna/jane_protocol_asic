# Programmable Protocol Generator ASIC — System & Micro-Architecture Reference

**Top-Level Design:** `tt_um_jane_protocol_asic` (`protocol_asic`)  
**Target Process / Platform:** IHP 130 nm CMOS5L (`ihp-sg13cmos5l`) · Tiny Tapeout `8×4` macro (`1724.16 × 710.64 µm`)  
**Latest Tapeout-Clean Signoff Run:** GitHub Actions [`52878642150`](https://github.com/aritramanna/jane_protocol_asic/actions/runs/52878642150) (**PASS** · `1h 37m 07s`) & Local LibreLane `3.1.0` `local_50mhz_v4` (`345629a`, **`50 MHz` / `20 ns`**, **exit code `0`**, **`57.05 MHz` slow / `91.20 MHz` typ / `138.89 MHz` fast**, `0` DRC/KLayout/LVS/XOR/Antenna, `313/313` GLS PASS) · **SRAM:** `2 × 1024×16` + `1 × 512×32` (`6 KB`) · **Pipeline:** 2-stage `IF | EX`

---

## Table of Contents

- [1. Architectural Philosophy & System Overview](#1-architectural-philosophy--system-overview)
- [2. System-Level Block Architecture & Module Hierarchy](#2-system-level-block-architecture--module-hierarchy)
  - [2.1 Top-Level System Architecture Diagram](#21-top-level-system-architecture-diagram)
  - [2.2 RTL Module Inventory](#22-rtl-module-inventory)
  - [2.3 External Pad & Mode Multiplexing](#23-external-pad--mode-multiplexing)
- [3. Memory Subsystem & Arbitration Micro-Architecture](#3-memory-subsystem--arbitration-micro-architecture)
  - [3.1 Single-Port IHP SRAM Wrapper (`word_ram`)](#31-single-port-ihp-sram-wrapper-word_ram)
  - [3.2 IMEM, DMEM, and Trace RAM Arbitration](#32-imem-dmem-and-trace-ram-arbitration)
- [4. Functional Block Micro-Architecture](#4-functional-block-micro-architecture)
  - [4.1 Reset Controller & Selective Clear Domains (`reset_controller.sv`)](#41-reset-controller--selective-clear-domains-reset_controllersv)
  - [4.2 Oversampled Mode-0 SPI Host Loader (`host_port.sv`)](#42-oversampled-mode-0-spi-host-loader-host_portsv)
  - [4.3 SWD Debug Target (`swd_target.sv`) & Halfword Debug Aperture (`debug_control.sv`)](#43-swd-debug-target-swd_targetsv--halfword-debug-aperture-debug_controlsv)
  - [4.4 16-Bit Programmable Sequencer (`sequencer.sv`)](#44-16-bit-programmable-sequencer-sequencersv)
  - [4.5 Deterministic Bit-Cell Engine (`bit_engine.sv`)](#45-deterministic-bit-cell-engine-bit_enginesv)
  - [4.6 Autonomous Serial Transmitter (`stream_tx.sv`)](#46-autonomous-serial-transmitter-stream_txsv)
  - [4.7 Autonomous Serial Receiver (`stream_rx.sv`)](#47-autonomous-serial-receiver-stream_rxsv)
  - [4.8 CRC Engine, Profile Banks & CSR Matrix (`asic_pkg.sv`, `protocol_asic.sv`)](#48-crc-engine-profile-banks--csr-matrix-asic_pkgsv-protocol_asicsv)
  - [4.9 Pin Bank Arbiter (`pin_bank.sv`) & Hardware Trace Controller (`protocol_asic.sv`)](#49-pin-bank-arbiter-pin_banksv--hardware-trace-controller-protocol_asicsv)
- [5. Complete Programmer's Model (ISA & Register Reference)](#5-complete-programmers-model-isa--register-reference)
  - [5.1 16-Bit Instruction Encoding](#51-16-bit-instruction-encoding)
  - [5.2 CSR Map (`0–95`)](#52-csr-map-095)
- [6. Detailed Programming Examples & Live Waveforms](#6-detailed-programming-examples--live-waveforms)
  - [6.1 Example 1: UART TX & RX (Software Sequencer Bit-Banging)](#61-example-1-uart-tx--rx-software-sequencer-bit-banging)
  - [6.2 Example 2: Full-Duplex SPI Controller (Mode 0..3)](#62-example-2-full-duplex-spi-controller-mode-03)
  - [6.3 Example 3: I²C Controller with Open-Drain & Clock Stretching (`MARK` / `AT`)](#63-example-3-ic-controller-with-open-drain--clock-stretching-mark--at)
  - [6.4 Example 4: JTAG TAP Reset & Bidirectional DR/IR Scan](#64-example-4-jtag-tap-reset--bidirectional-drir-scan)
  - [6.5 Example 5: PS/2 Device-Clocked Receive with Odd Parity Check](#65-example-5-ps2-device-clocked-receive-with-odd-parity-check)
  - [6.6 Example 6: Software Bit-Banged SWD Host](#66-example-6-software-bit-banged-swd-host)
  - [6.7 Example 7: Classical CAN TX (`bit_engine`) & RX Monitor (`stream_rx`)](#67-example-7-classical-can-tx-bit_engine--rx-monitor-stream_rx)
  - [6.8 Example 8: Low-Speed USB IN-Token & Scheduled NAK Reply (Two Profiles)](#68-example-8-low-speed-usb-in-token--scheduled-nak-reply-two-profiles)
  - [6.9 Example 9: 10BASE-T Manchester Ethernet TX & RX (`stream_tx` / `stream_rx`)](#69-example-9-10base-t-manchester-ethernet-tx--rx-stream_tx--stream_rx)
  - [6.10 Example 10: Cross-Page Calling, Hardware SWD Target & Trace Capture](#610-example-10-cross-page-calling-hardware-swd-target--trace-capture)
- [7. Waveform Generation & Interactive Surfer Inspection](#7-waveform-generation--interactive-surfer-inspection)

---

## 1. Architectural Philosophy & System Overview

Designing a general-purpose **programmable protocol generator** on a small 130 nm ASIC involves resolving a classic hardware/software trade-off:

- **Pure fixed-function peripherals** (separate UART, SPI, I²C, USB, Ethernet IP blocks) waste silicon area and cannot support novel or custom wire protocols after fabrication.
- **Pure software bit-banging on a small CPU** is infinitely flexible, but hits a cycle-budget wall on tight serial protocols that simultaneously require sub-bit edge resynchronization, NRZI/Manchester line coding, bit stuffing/destuffing, and 15/16/32-bit CRC computation every bit cell.

`tt_um_jane_protocol_asic` solves this with a **two-tier heterogeneous architecture**:

1. **Tier 1 — Deterministic 16-Bit Control Sequencer (`sequencer.sv`):**  
   A single-issue, 2-stage (`IF | EX`) pipelined core optimized for protocol state machines. It executes most instructions at **1 instruction/cycle throughput** (`50 MHz` → `20 ns` resolution), includes hardware `DELAY` / `AT` / `WAIT` stalls, single-cycle simultaneous **side-set** GPIO updates, a `16`-deep cross-page `CALL`/`RET` stack, and direct access to packet RAM and CSRs. Low-to-medium rate protocols (UART, SPI, I²C, JTAG, PS/2, SWD host) run cleanly directly in Tier 1.

2. **Tier 2 — Programmable Hardware Serial Datapath (`bit_engine.sv`, `stream_tx.sv`, `stream_rx.sv`):**  
   A suite of runtime-configurable datapath engines governed by two `32×16`-bit flip-flop **Profile Banks** (`CSR 32–95`).
   - When software wants **bit-by-bit decision control** (such as Classical CAN arbitration and dynamic ACK slots), it hands a pin mask to `bit_engine` using `ARM` / `CELL` / `CRCBIT` / `DISARM`.
   - When software wants **autonomous wire-speed packet bursts** (such as Low-Speed USB NRZI + bit stuffing + CRC16 + SE0/J EOP, or 10BASE-T Manchester + 32-bit FCS), it executes `START TX/RX` followed by `JOIN`, allowing hardware engines to stream packets autonomously between SRAM and pins while enforcing CRC, stuffing, phase tracking, and inter-frame gaps.

Backing both tiers are **three dedicated single-port `1024×16` IHP SRAM macros** (`6 KB` total: Instruction, Packet Data, Trace), a dual **SPI / SWD host & debug subsystem**, and a strict **pin ownership arbiter** (`pin_bank.sv`).

---

## 2. System-Level Block Architecture & Module Hierarchy

### 2.1 Top-Level System Architecture Diagram

![Programmable Protocol Generator ASIC — Top-Level Architecture Block Diagram](docs/images/architecture_block_diagram.jpg)

*Color-coded system architecture showing Host Control & Debug (`SPI` / `SWD` / `HAP` / `reset_controller`), Memory Subsystem (`2 × 1024×16` `IMEM`/`DMEM` + `1 × 512×32` `TRACE` SRAM), 16-bit 2-stage Programmable Sequencer (`R0–R15`, ALU, `CALL`/`RET` stack, timers, side-set GPIO), Programmable Serial Datapath (`bit_engine`, `stream_tx`, `stream_rx`, CRC-1..32, line coding, stuffing, SJW phase tracking), Pin Interface (`P0–P7`, open-drain, 2-FF sync), and Trace Capture.*

---

### 2.2 RTL Module Inventory

Every source file under [rtl/](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/) maps cleanly to an architectural responsibility (mirrored verbatim in [src/](file:///Users/aritramanna/Downloads/jane_protocol_asic/src/) with explicit `asic_pkg::` scoping for Yosys and the hardened IHP SRAM macro inside [src/word_ram.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/src/word_ram.sv)):

| Module | File Link | Purpose | Primary State / Size | Clock / Reset |
|---|---|---|---|---|
| `tt_um_jane_protocol_asic` | [tt_um_jane_protocol_asic.v](file:///Users/aritramanna/Downloads/jane_protocol_asic/src/tt_um_jane_protocol_asic.v) | Tiny Tapeout standard 8x4 pin wrapper instantiating `protocol_asic`. | Combinational wrapper | `clk`, `rst_n` |
| `asic_pkg` | [asic_pkg.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/asic_pkg.sv) | Shared ISA enums (`opcode_t`), `fault_t`, FSM enums, CSR/profile offsets, `profile_mask()`, `crc_step()`, `dp_read()`. | Pure package | Combinational helpers |
| `protocol_asic` | [protocol_asic.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/protocol_asic.sv) | System fabric, `UI4` mode sync, CSR `0–31` & `2×32` FF profile banks (`742` mapped FFs), SRAM arbiters, trace capture controller, debug freeze logic. | Trace/CSR/Profile FFs (`~867` FFs) | `clk`, async `reset_n` |
| `reset_controller` | [reset_controller.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/reset_controller.sv) | Combines `rst_n && ena` through a 2-FF synchronizer; generates 5 domain clears and sticky `reset_cause`. | `10` state bits (`meta`, `reset_n`, `cause[7:0]`) | Async `async_n` → sync `reset_n` |
| `host_port` | [host_port.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/host_port.sv) | Mode-0 oversampled SPI target (`32`-bit frames: `16`-bit cmd + `16`-bit data) active when `UI4=0`. | `62` FFs | `clk`, `reset_n` |
| `swd_target` | [swd_target.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/swd_target.sv) | 10-state single-drop SWD debug target (`IDCODE = 0x50524F31`) active when `UI4=1`. | `66` FFs | `clk`, `reset_n` |
| `debug_control` | [debug_control.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/debug_control.sv) | Purely combinational 16-bit halfword debug aperture bridging SWD AP transfers to run/step/reset, GPRs, IMEM, DMEM, and CSRs. | `0` FFs | Combinational |
| `sequencer` | [sequencer.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/sequencer.sv) | 16-bit protocol CPU: shared 2R/1W `16×16` GPR file, ALU, TX/RX shifts, `16×10` return stack, age/watchdog/breakpoint timers. | `603` FFs | `clk`, `reset_n` |
| `bit_engine` | [bit_engine.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/bit_engine.sv) | Deterministic single-bit timing unit with bounded SJW resync, run-length stuffing detector, and `crc_step()`. | `102` placed FFs (`~119` RTL bits incl. 32b CRC) | `clk`, `reset_n`, `freeze`, `clear` |
| `stream_tx` | [stream_tx.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/stream_tx.sv) | Autonomous DMEM-to-pin packet serializer: NRZ/NRZI/Manchester, differential + sideband, bit stuffing, CRC-1..32, 2-phase EOP tails. | `87` FFs | `clk`, `reset_n`, `freeze`, `clear` |
| `stream_rx` | [stream_rx.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/stream_rx.sv) | Autonomous pin-to-DMEM packet receiver: edge triggers, ±1-cycle phase tracker, 16-bit delimiter lock, destuffing, CRC check, EOP verify. | `192` FFs | `clk`, `reset_n`, `freeze`, `clear` |
| `pin_bank` | [pin_bank.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/pin_bank.sv) | 2-FF pad input synchronizers, W1C-overridden rising/falling edge flags, ownership mux, and open-drain enforcement. | `40` RTL bits (`16` placed drivers post-synth) | `clk`, `reset_n`, `pin_clear` |
| `word_ram` | [word_ram.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/word_ram.sv) | Portable `1024×16` synchronous RAM in RTL; binds `RM_IHPSG13_1P_1024x16_c2_bm_bist` macro under `` `ifdef SYNTHESIS ``. | 3 × `2 KB` hard SRAM macros | `clk` (no reset) |

---

### 2.3 External Pad & Mode Multiplexing

Because Tiny Tapeout provides 8 dedicated inputs (`ui_in`), 8 dedicated outputs (`uo_out`), and 8 bidirectional pins (`uio`), the ASIC partitions host control from protocol I/O cleanly via `ui_in[4]` (`UI4`):

| Tiny Tapeout Pin Group | Bit(s) | Function when `UI4 = 0` (SPI Host Mode) | Function when `UI4 = 1` (SWD Debug Mode) | Hardware Notes |
|---|---|---|---|---|
| `ui_in` | `[0]` | `SPI_SCLK` (host_pins[0]) | Unused (`host_pins = 3'b100`) | Oversampled in `host_port` (`2-FF` sync) |
| `ui_in` | `[1]` | `SPI_MOSI` (host_pins[1]) | Unused | Oversampled in `host_port` |
| `ui_in` | `[2]` | `SPI_CS_n` (host_pins[2]) | Unused (forced idle high inside core) | Writes commit on synchronized `CS_n` rising edge |
| `ui_in` | `[3]` | `GPIO/CSR13[0]` input | `SWCLK` (also mirrored to `CSR13`) | 2-FF synchronized for both `swd_target` and `CSR 13` |
| `ui_in` | `[4]` | Mode select = `0` (SPI active) | Mode select = `1` (SWD active) | 2-FF synchronized (`debug_mode`) |
| `ui_in` | `[7:5]` | `CSR 13[4:2]` auxiliary inputs | `CSR 13[4:2]` auxiliary inputs | Readable by firmware via `CSRR Rd, 13` |
| `uo_out` | `[0]` | `SPI_MISO` | Driven `0` (`host_pins[2]=1`) | Driven during payload bits `[31:16]` of SPI read frames |
| `uo_out` | `[1]` | `IRQ` (`\|message \|\| \|cause \|\| trig_irq`) | `IRQ` (`\|message \|\| \|cause \|\| trig_irq`) | Outbound CPU signal, fault, or `CSR 27` pin-edge alert |
| `uo_out` | `[2]` | `running` | `running` | High while sequencer is executing |
| `uo_out` | `[3]` | `paused` | `paused` | High while suspended by SWD `pause`, breakpoint, or `step` |
| `uo_out` | `[7:4]` | Tied `4'b0` | Tied `4'b0` | Reserved |
| `uio` | `[6:0]` | Protocol GPIO / Stream `P0..P6` | Protocol GPIO / Stream `P0..P6` | Bidirectional protocol bus |
| `uio` | `[7]` | Protocol GPIO / Stream `P7` | **`SWDIO`** (`swd_drive`, `swd_out`) | `debug_mode` muxes `uio_out[7]` / `uio_oe[7]` cleanly |

---

## 3. Memory Subsystem & Arbitration Micro-Architecture

### 3.1 Single-Port IHP SRAM Wrappers (`word_ram`, `trace_ram`)

All `6 KB` of on-chip RAM uses IHP SG13CMOS5L foundry SRAM macros: `IMEM` and `DMEM` use `RM_IHPSG13_1P_1024x16_c2_bm_bist` (`2 × 1024 × 16`, wrapped in [src/word_ram.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/src/word_ram.sv)), and `TRACE` uses `RM_IHPSG13_1P_512x32_c2_bm_bist` (`1 × 512 × 32`, wrapped in [src/trace_ram.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/src/trace_ram.sv)).

- **Critical Read Latency Rule:** Inside the physical IHP SRAM macro, `A_DOUT` is **already registered on `posedge A_CLK`** when `A_REN=1, A_WEN=0`, and retains its last read value on writes (`A_WEN=1, A_REN=0`). Adding a second flip-flop stage in RTL would create a **2-cycle read latency** (an actual pre-signoff GLS bug fixed before freeze) and break single-cycle instruction fetch and 1-cycle `LD` stall resolution.
- **No Hardware Reset on Array Storage:** SRAM bitcells power up unknown (`X` in GLS until written). Software or the host loader must initialize every instruction word and packet buffer entry before reading it.

### 3.2 IMEM, DMEM, and Trace RAM Arbitration

```mermaid
flowchart TB
    subgraph IMEM_ARB["Instruction SRAM Arbiter (1024 x 16 = 4 x 256-word code pages)"]
        I_WE["WE = !running && host_write && space==0"]
        I_ADDR["Addr Mux:\nfetch ? next_imem_addr : {code_page, address}"]
        I_MEM[("IMEM SRAM")]
        I_WE --> I_MEM
        I_ADDR --> I_MEM
    end

    subgraph DMEM_ARB["Packet SRAM Arbiter (1024 x 16 = 4 x 256-word data pages)"]
        D_WE["WE = running ? ((rx_write && !clear_rx && !freeze) || ram_write)\n               : (host_write && space==1 && !stream_busy)"]
        D_ADDR["Addr Priority Mux:\n1. tx_busy ? tx_addr\n2. rx_busy ? rx_addr\n3. running ? ram_addr\n4. {data_page, address}"]
        D_DATA["WData Mux:\n(running && rx_write) ? rx_word : write_value"]
        D_MEM[("DMEM SRAM")]
        D_WE --> D_MEM
        D_ADDR --> D_MEM
        D_DATA --> D_MEM
    end

    subgraph TRACE_ARB["Trace SRAM Arbiter (512 x 32, Zero CPU Contention)"]
        T_WE["WE = running && trace_en && (!trace_full || trace_wrap) && trace_trig"]
        T_ADDR["Addr Mux:\ntrace_write ? trace_ptr[8:0] : trace_read_addr[9:1]"]
        T_DATA["WData:\n{trace_ts[15:0], pc[7:0], samples[7:0]}"]
        T_MEM[("TRACE SRAM")]
        T_WE --> T_MEM
        T_ADDR --> T_MEM
        T_DATA --> T_MEM
    end
    classDef blue fill:#dbeafe,stroke:#2563eb,color:#172554,stroke-width:1.5px
    classDef green fill:#dcfce7,stroke:#16a34a,color:#14532d,stroke-width:1.5px
    classDef yellow fill:#fef3c7,stroke:#d97706,color:#78350f,stroke-width:1.5px
    classDef purple fill:#f3e8ff,stroke:#9333ea,color:#581c87,stroke-width:1.5px
    classDef rose fill:#ffe4e6,stroke:#e11d48,color:#881337,stroke-width:1.5px
    classDef amber fill:#ffedd5,stroke:#ea580c,color:#7c2d12,stroke-width:1.5px
    class I_MEM,D_MEM,T_MEM yellow
    class I_WE,I_ADDR,D_WE,D_ADDR,D_DATA blue
    class T_WE,T_ADDR,T_DATA rose
```

Notice how each SRAM achieves deterministic zero-contention behavior:
1. **2-Stage `IF | EX` Pipeline (`ex_insn` + `next_imem_addr`):** `IMEM.A_DOUT` feeds a dedicated pipeline register (`ex_insn`) rather than driving decode/ALU/CSR/stream launch combinationally. Straight-line instructions retire at **1 instruction/cycle throughput**; entering `RUN` (`go`/`resume_req`) takes **1 fill cycle**, and **taken** `BR`, `CALL`, `RET`, and `DJNZ` branches take **2 cycles** (1-cycle fetch flush bubble). Not-taken branches remain **1 cycle**.
2. **DMEM Priority Ownership:** When `stream_tx` or `stream_rx` is active (`tx_busy || rx_busy`), it owns the single DMEM port exclusively. If the CPU attempts `LD` or `ST` while a stream is running, `sequencer` traps cleanly with `FAULT_MEM`. A CPU `LD` instruction stalls for **exactly 1 clock cycle** using `load_pending` (`ram_addr` drives DMEM on cycle 1; `ram_data` is captured into `regs[mem_reg]` on cycle 2).
3. **Trace Buffer Isolation:** `trace_memory` shares no ports with CPU or serial engines during execution; trace recording runs autonomously at full core rate with zero impact on instruction timing.

#### Sequencer Fetch & 1-Cycle `LD` Stall Timing

```mermaid
sequenceDiagram
    participant CPU as sequencer (PC / Stall)
    participant IMEM as IMEM (1-clk sync SRAM)
    participant DMEM as DMEM (1-clk sync SRAM)

    Note over CPU,DMEM: Cycle T0 (Normal 1-cycle insn e.g. LDI in EX)
    CPU->>IMEM: IF fetches {code_page, fetch_pc + 1} into ex_insn
    Note over IMEM: posedge T1 - ex_insn(T0) retired, next insn latched into ex_insn (1 insn/clk throughput)

    Note over CPU,DMEM: Cycle T1 (LD Rd, Rbase, off in EX)
    CPU->>CPU: stall = !load_pending (= 1), IF holds fetch_pc
    CPU->>DMEM: Drive ram_addr = regs[base] + off (WE = 0)
    Note over DMEM: posedge T2 - DMEM registers ram_data, load_pending = 1, ex_insn holds LD

    Note over CPU,DMEM: Cycle T2 (LD second half completes)
    CPU->>CPU: LD completes, clear stall, retire instruction, write ram_data to regs[Rd]
    CPU->>IMEM: IF resumes {code_page, fetch_pc + 1} (taken BR/CALL/RET/DJNZ flush ex_valid, 2 clk)
```

---

## 4. Functional Block Micro-Architecture

### 4.1 Reset Controller & Selective Clear Domains (`reset_controller.sv`)

#### Purpose
Provides glitch-free chip initialization from asynchronous external control signals and allows the SWD debugger or host to cleanly recover individual execution engines without wiping SRAM contents or debug state.

#### Implementation Mechanics ([reset_controller.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/reset_controller.sv))
- **Async-Assert, Sync-Release Reset Tree:** `async_n = rst_n && ena` asynchronously clears a 2-flip-flop chain (`reset_meta`, `reset_n`) on falling edge, and synchronously releases `reset_n` two `clk` edges after both `rst_n` and `ena` return high.
- **Hierarchical Clear Matrix:**
  - `system_reset` (`SWD addr 0x30`) asserts all 5 domain clears (`cpu_clear`, `bit_clear`, `tx_clear`, `rx_clear`, `pin_clear`) for 1 clock cycle AND clears CSR/profile flip-flops in `protocol_asic` (`entry_pc`, `watchdog`, `open_drain`, profiles, etc.) — while **never** touching `swd_target` or SRAM storage.
  - `reset_request[4:0]` (`SWD addr 0x20`) selectively clears sub-domains (`[0]` CPU → cascades to all 5 clears; `[1]` bit_engine; `[2]` stream_tx; `[3]` stream_rx; `[4]` pin_bank).
  - **Sticky Reset History (`reset_cause[7:0]`):** Resets to `8'h80` (cold external reset bit 7). Subsequent clears set bit 6 (`system_reset`) and bits `[4:0]`. A new reset request always beats a simultaneous W1C `clear_history` write (`(reset_cause & ~clear_history) | new_bits`).

---

### 4.2 Oversampled Mode-0 SPI Host Loader (`host_port.sv`)

#### Purpose
Lets an external microcontroller (such as the RP2350 on the Tiny Tapeout demo board) load firmware into IMEM, populate packets in DMEM, program CSRs/profiles, and start/stop/monitor the ASIC when `UI4 = 0`.

#### Implementation Mechanics ([host_port.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/host_port.sv))
- **Double-Synchronized Oversampling:** Passes `{SPI_CS_n, SPI_MOSI, SPI_SCLK}` through a 2-stage FF synchronizer (`meta`, `synced`), resetting to `HOST_IDLE = 3'b100` (`CS_n=1`). Edge detect signals `rise = synced[0] && !old_clock` sample MOSI strictly inside the `clk` domain (requiring each SCLK half-period to be `>= 5` core `clk` cycles so 2-FF sync + 1-cycle SRAM read settle cleanly).
- **32-Bit Frame Protocol:** Every transaction shifts 32 bits MSB-first:
  - Bits `[31:16]` (`header`): bit `15` = `R/W#` (`1`=Read, `0`=Write); bits `[14:10]` = must be `5'b0` for writes; bits `[9:8]` = `space` (`0`=IMEM, `1`=DMEM, `2`=CSR, `3`=Run Control); bits `[7:0]` = `address`.
  - Bits `[15:0]` (`payload`): 16-bit write data (ignored on reads) or 16-bit `MISO` reply (MSB-first during clocks `16..31`).
- **Coherent Snapshot & Saturating Guard:** On clock 16 (`count == 16`), `snapshot <= read_data` latches volatile status/age/CRC registers so changing values never tear mid-byte on MISO. If a buggy host clocks >32 cycles while holding `CS_n=0`, `count` saturates at `33` (`COUNT_SAT`), preventing wrap-around corruption, and `write_strobe` only fires on `CS_n` rising edge if `count == 32 && header[15:10] == 0`.

```mermaid
sequenceDiagram
    participant MCU as Host MCU (UI0..2 / UO0)
    participant SYNC as 2-FF Sync + Counter
    participant CORE as protocol_asic / SRAM / CSR

    Note over MCU,CORE: 32-bit SPI Mode-0 Read Transaction (RW_n=1)
    MCU->>SYNC: Assert CS_n=0, clock Header bits [31:16] on SCLK
    SYNC->>CORE: Decode space = header[9:8], address = header[7:0]
    CORE-->>SYNC: Synchronous SRAM / CSR read settles on read_data[15:0]
    Note over SYNC: On SCLK bit 16 (count==16) - MISO outputs read_data[15] and snapshot <= read_data
    loop SCLK bits 17..31
        SYNC-->>MCU: Shift out snapshot[14..0] on MISO
    end
    MCU->>SYNC: Deassert CS_n=1 (count resets to 0, write_strobe stays 0)

    Note over MCU,CORE: 32-bit SPI Mode-0 Write Transaction (RW_n=0)
    MCU->>SYNC: Assert CS_n=0, clock Header[31:16] + Payload[15:0]
    MCU->>SYNC: Deassert CS_n=1 (select_n && !old_select_n)
    alt count == 32 and header[15:10] == 0
        SYNC->>CORE: Assert 1-cycle write_strobe to IMEM / DMEM / CSR / Control
    else Overlong / malformed header
        SYNC--xCORE: Suppress write_strobe (safe drop)
    end
```

#### Simulated SPI Host Loader Waveform (`host_readback`)

![Host Mode-0 SPI Loader Waveform](docs/images/wave_host_spi.png)

* **37.5–43.1 µs (Read Frame `R/W#=1`):** `bit_count` shifts the 16-bit header (`space=1`, `addr=0xff` DMEM word 255). At clock 16 (`40.7 µs`), `MISO` captures `read_data[15]` directly while latching `snapshot` so **`0x1234`** shifts out cleanly bit-for-bit onto `MISO` (`40.8–42.7 µs`), unaffected by volatile changes. `write_strobe` remains `0`.
* **43.1–48.5 µs (Write Frame `R/W#=0`):** Header targets `space=2`, `addr=0x3f` (`CSR 63`) with `wdata=0x8000`. Exactly on the rising edge of `CS_n` at `48.47 µs` (`count == 32` and `header[15:10] == 0`), `write_strobe` pulses high for **1 clock cycle** to commit `0x8000` cleanly. (`make view CASE=host_readback`)

---

### 4.3 SWD Debug Target (`swd_target.sv`) & Halfword Debug Aperture (`debug_control.sv`)

#### Purpose
Provides an ARM-compatible two-wire Single-Wire Debug (SWD) interface (`SWCLK` on `UI3`, `SWDIO` on `P7/UIO7` when `UI4 = 1`) capable of non-intrusive memory/CSR inspection, GPR reads, execution control (`halt`, `pause`, `resume`, `single-step`), and selective domain resets.

#### 10-State SWD Protocol State Machine ([swd_target.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/swd_target.sv))

```mermaid
stateDiagram-v2
    [*] --> SWD_IDLE : reset / deselect
    SWD_IDLE --> SWD_HEADER : start bit == 1
    SWD_HEADER --> SWD_IDLE : invalid header
    SWD_HEADER --> SWD_TURN : valid header
    SWD_TURN --> SWD_ACK : capture DP/AP data
    SWD_ACK --> SWD_READ_BITS : OK & read
    SWD_ACK --> SWD_RETURN_BUS : write or WAIT/FAULT
    SWD_READ_BITS --> SWD_READ_PARITY : 32 bits
    SWD_READ_PARITY --> SWD_RETURN_BUS : parity sent
    SWD_RETURN_BUS --> SWD_WRITE_BITS : OK & write
    SWD_RETURN_BUS --> SWD_IDLE : read or error
    SWD_WRITE_BITS --> SWD_WRITE_PARITY : 32 bits
    SWD_WRITE_PARITY --> SWD_IDLE : commit if valid
    SWD_LINE_RESET --> SWD_IDLE : SWDIO == 0

    note right of SWD_LINE_RESET : 50+ high bits from any state clears sticky, posted, and TAR
    classDef blue fill:#dbeafe,stroke:#2563eb,color:#172554
    classDef green fill:#dcfce7,stroke:#16a34a,color:#14532d
    classDef purple fill:#f3e8ff,stroke:#9333ea,color:#581c87
    class SWD_IDLE purple
    class SWD_HEADER,SWD_TURN,SWD_ACK blue
```

#### Key Micro-Architectural Implementation Details
- **Domain-Synchronized Edges:** Both `swclk` and `swdio` enter via a 2-FF synchronizer (`meta`, `sampled`). `drive` and `value` onto `uio_out[7]` only update on synchronized **falling** edges of `swclk` (`SWD_ACK`, `SWD_READ_BITS`, `SWD_READ_PARITY`), while input sampling and state transitions happen on synchronized **rising** edges.
- **Line Reset Behavior:** Holding `SWDIO=1` for `>= 50` clocks (`ones >= 49`) from any state jumps cleanly to `SWD_LINE_RESET` and clears `sticky`, `posted`, and `TAR` (`address`), while leaving CPU state and SRAM intact.
- **Debug Port (DP) vs. Access Port (AP) Registers:**
  - `DP 0` (R/W): Reads `IDENT = 32'h5052_4F31` (`"PRO1"`); writing bit 2 (DP ABORT `STKERRCLR`) clears `sticky`.
  - `DP 1` (R): Status register exposing `sticky` on bit 5 (`32`).
  - `DP 3` (`RDBUFF`, R): Returns `{16'b0, posted}` without triggering a new AP transaction.
  - `AP 1` (`TAR`, R/W): Sets 16-bit halfword `address` (`[31:16]` must be 0 or sets `sticky`). Writing `TAR` immediately drives `debug_control` so synchronous SRAM has full cycles to settle before the subsequent `DRW` read turnaround!
  - `AP 3` (`DRW`, R/W): Reads return `posted` and queue the new `read_data` into `posted` (standard SWD posted-read pipeline); writes commit to `debug_control` on `SWD_WRITE_PARITY` if parity matches, `[31:16] == 0`, `mapped`, `writable`, and `!blocked`.

#### Combinational Halfword Debug Aperture ([debug_control.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/debug_control.sv))
`debug_control` decodes `swd_address[15:0]` purely combinationally and provides `mapped`, `writable`, and `blocked` during `SWD_HEADER` so SWD can immediately issue `OK (1)`, `WAIT (2)`, or `FAULT (4)`:

| SWD Address Range | Access | Blocked Condition (`WAIT` ACK) | Function |
|---|---|---|---|
| `0x0000` (`CTRL`) | R/W | Never | Read `{15'b0, waiting}`. Write: `0`=Start/Resume (`start_req=1`), `1`=Pause (`pause_req=1`), `2`=CPU Clear + Restart (`cpu_clear=1, start_req=1`), `3`=Reset CPU Halted at `entry_pc` (`cpu_clear=1, pause_req=1`). |
| `0x0004` (`STATUS`) | R | Never | `{8'b0, stream_error, stepping, paused, busy\|armed, \|cause, waiting, !running, running}`. |
| `0x0008` (`PC`) | R | Never | Current `{8'b0, pc}` (plus `reg_data` via `0x0100+4*r`). |
| `0x000C` (`ENTRY`) | R/W | `running` | Aliases to `CSR 0` (`entry_pc`) via `host_space=2, host_addr=0`. |
| `0x0010` (`FAULT`) | R/W | Never | Read `{fault_pc, cause}` (or `0`); Write bit `0` = `fault_clear`. |
| `0x0014` (`STEP`) | W | `running` | Write bit `0` = `step_req` (single-instruction step from `IDLE` or `PAUSED`). |
| `0x0020` (`RESET`) | W | Never | Write bits `[4:0]` = `reset_request` (`cpu, bit, tx, rx, pin`). |
| `0x0028` (`STATE`) | R | Never | `{13'b0, stream_busy, armed, running}`. |
| `0x002C` (`HISTORY`) | R/W | Never | Read `reset_cause[7:0]`; Write = W1C `clear_history`. |
| `0x0030` (`SYSTEM`) | W | Never | Write bit `0` = `system_reset`. |
| `0x0100..0x013C` (`4B` stride) | R | Never | Live readback of GPR `R0..R15` (`address[5:2]`). |
| `0x1000..0x17FE` (`2B` stride) | R/W | `running` | `1024`-word paged IMEM window (`code_page`). |
| `0x2000..0x27FE` (`2B` stride) | R/W | `running \|\| stream_busy` | `1024`-word paged DMEM window (`data_page`). |
| `0x3000..0x30BE` (`2B` stride) | R/W* | `running \|\| stream_busy \|\| armed` | CSRs `0..95` (*writable limited to `0, 4..8, 24..28, 30, 32..95`). |

---

### 4.4 16-Bit Programmable Sequencer (`sequencer.sv`)

#### Purpose
Executes protocol control flow, ALU math, bit/register manipulation, cycle-accurate delays, pin waits, and commands the autonomous serial engines with strictly deterministic single-cycle retirement when unstalled.

#### 2-Stage `IF | EX` Pipeline Microarchitecture (`sequencer.sv`)

![16-Bit 2-Stage Pipelined Sequencer Microarchitecture (`sequencer.sv`)](docs/images/diagram_sequencer_pipeline.png)

#### Control & Execution Flow (`sequencer.sv`)

```mermaid
flowchart TD
    START(["posedge clk"]) --> RST{"!reset_n ?"}
    RST -- Yes --> RESET_ALL["IDLE: running=0, paused=0\nZero all GPRs, ret_stack, timers, flags"]
    RST -- No --> GO_CLR{"go || cpu_clear ?"}
    GO_CLR -- Yes --> INIT_RUN["running = go, paused = 0, pc = entry_pc\nClear GPRs, ret_stack, age=0, timers"]
    GO_CLR -- No --> RESUME{"resume_req ?"}
    RESUME -- Yes --> DO_RES["running = 1, paused = 0\nstepping = step_req, brk_skip = 1\n(Re-fetch IMEM[code_page, pc])"]
    RESUME -- No --> PAUSE{"running && pause_req ?"}
    PAUSE -- Yes --> DO_PAUSE["running = 0, paused = 1\nload_pending = 0 (replay LD later)"]
    PAUSE -- No --> IS_RUN{"running ?"}

    IS_RUN -- No --> IDLE_MNT["IDLE / PAUSED:\nAllow pin_clear, fault_clear,\nhalted code_page / next_page update"]
    IS_RUN -- Yes --> RUN_CHK{"stop || fault != NONE ?"}
    RUN_CHK -- Yes --> TRAP["IDLE: running=0, gpio_oe=0\ncause = fault, fault_pc = pc"]
    RUN_CHK -- No --> BRK_CHK{"brk_hit ?\n(brk_en & match & !brk_skip)"}
    BRK_CHK -- Yes --> BRK_P["PAUSED: running=0, paused=1\nload_pending = 0 (Pause BEFORE insn)"]
    BRK_CHK -- No --> HALT_CHK{"halt ?\n(OP_SYS 0)"}
    HALT_CHK -- Yes --> DO_HALT["IDLE: running=0, gpio_oe=0\ncause = NONE, fault_pc = pc"]
    HALT_CHK -- No --> RET_CHK{"stall ?"}
    RET_CHK -- Yes --> DO_STALL["Re-fetch SAME pc\nelapsed++ (watchdog), delay_left--\nload_pending = (op==OP_MEM)\n(Never writes GPRs or advances pc)"]
    RET_CHK -- No --> DO_RETIRE["retire = 1:\npc <= next_pc, elapsed = 0\nCommit GPR / Stack / Flags / GPIO / CSR / Launch\nIf stepping: pause on next state!"]
    classDef blue fill:#dbeafe,stroke:#2563eb,color:#172554,stroke-width:1.5px
    classDef green fill:#dcfce7,stroke:#16a34a,color:#14532d,stroke-width:1.5px
    classDef yellow fill:#fef3c7,stroke:#d97706,color:#78350f,stroke-width:1.5px
    classDef purple fill:#f3e8ff,stroke:#9333ea,color:#581c87,stroke-width:1.5px
    classDef rose fill:#ffe4e6,stroke:#e11d48,color:#881337,stroke-width:1.5px
    classDef amber fill:#ffedd5,stroke:#ea580c,color:#7c2d12,stroke-width:1.5px
    class START,INIT_RUN blue
    class RST,GO_CLR,RESUME,PAUSE,IS_RUN yellow
    class RESET_ALL rose
    class DO_RES,DO_RETIRE green
    class DO_PAUSE,IDLE_MNT purple
    class DO_STALL amber
```

#### Key Micro-Architectural Implementation Details
1. **3-State Machine via `{running, paused}`:**  
   - `IDLE (0, 0)` → `RUNNING (1, 0)` on `go`.  
   - `RUNNING (1, 0)` → `PAUSED (0, 1)` on `pause_req`, hardware breakpoint `brk_hit`, or `stepping && retire`.  
   - `PAUSED (0, 1)` → `RUNNING (1, 0)` on `resume_req` (`brk_skip <= 1` lets `RUN`/`STEP` step cleanly off an active breakpoint without re-triggering on the exact same PC).  
   - Note that **all `fault` conditions, `stop`, and `HALT` force `gpio_oe <= 0`** so pins float safely instead of locking up an external bus.
2. **Shared 2-Read / 1-Write (2R/1W) Register File:**  
   Instead of giving ALU, MEM, CSR, SHIFT, DJNZ, and GPIO separate `16:1` mux trees (6 parallel read ports), [sequencer.sv:216-231](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/sequencer.sv#L216-L231) collapses every GPR read onto just two shared ports:
   - `rd_idx_a`: `mem_reg` (`OP_MEM`, `OP_CSR`), `imm_reg` (`OP_ADDI`, `OP_DJNZ`, `OP_LHI`), else `dst`.
   - `rd_idx_b`: `mem_base` (`OP_MEM`), else `src`.
   - Single writeback port (`wr_en`, `wr_idx`, `wr_data`) gated strictly by `retire`. This cut horizontal Metal3 routing congestion dramatically while remaining 100% opcode-equivalent to the unfactored CPU (formally proven by Yosys SAT equivalence checking).
3. **Interlock Guarantee (Stalled Instructions Never Retire Twice):**  
   `retire = running && !stall && fault == FAULT_NONE && !stop && !cpu_clear && !pause_req && !brk_hit`. All side effects (`wr_en`, `ram_write`, `csr_write`, `launch`, `arm`, `disarm`, `crc_init`, `crc_bit`, `clear_run`, `clear_rise/fall`, `ret_stack` push/pop, `age <= 1` on `MARK`) are strictly gated by `retire`. While stalled (`OP_WAIT`, `OP_DELAY`, `OP_AT`, `OP_MEM` LD, `OP_BIT` `CELL`/`JOIN`), `next_pc == pc` keeps re-fetching the exact same instruction word until the stall releases cleanly.
4. **Hardware Return Stack (`ret_stack[0:15]`):**  
   Stores `10`-bit `{code_page, ex_pc + 1'b1}` entries (`PAGE_W + ADDR_W = 10` bits) indexed by 5-bit `sp[4:0]` (`0..16`). Both `CALL` and `RET` operate across any of the 4 code pages and take **2 clock cycles** (1-cycle pipeline flush bubble in the 2-stage `IF | EX` pipeline); push/pop bounds are checked BEFORE `retire` to raise `FAULT_STACK` on depth-16 overflow or depth-0 underflow.
5. **Dual-Action Side-Set GPIO (`OP_GPIO`):**  
   Every GPIO instruction encodes an auxiliary side-set field in `insn[1:0]` (`side_en = insn[1]`, `side_val = insn[0]`) targeting the pin stored in `CSR 7[3:1]` (`side_pin`). Hardware applies the side-set update **first**, then applies the primary GPIO pin update (`pin_sel`), ensuring the primary pin cleanly wins if both target the same pin. This enables zero-overhead synchronous protocols (e.g., shifting data on `P1` while simultaneously toggling clock `P0` in a single cycle).

---

### 4.5 Deterministic Bit-Cell Engine (`bit_engine.sv`)

#### Purpose
Bridges software control and cycle-accurate wire protocols (e.g., **Classical CAN** arbitration + dynamic ACK checking, **1-Wire**). It holds physical bit timing, resynchronizes to incoming edges, monitors bus collisions (`mismatch`), counts identical runs for bit-stuffing (`stuff_due`), and steps CRC without blocking the CPU between bit boundaries.

#### Implementation Mechanics ([bit_engine.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/bit_engine.sv))
1. **Configuration Validation (`fault`):** Immediately raises `engine_fault` (`FAULT_CELL`) if `PROF_SAMPLE == 0`, `PROF_SAMPLE >= PROF_PERIOD`, `PROF_CORRECT >= PROF_PERIOD - PROF_SAMPLE`, `PROF_CORRECT != 0 && PROF_PERIOD > 65535 - PROF_CORRECT`, or **bit underrun** (`boundary && !cell_request`, unless the CPU issues `DISARM` right on the boundary to end the frame cleanly).
2. **Start & Trigger:** Software executes `ARM slot` (`arm=1`, clearing `run_length`, `mismatch`, `sample_bit`) followed by `CELL Rs` (`cell_request=1`, `operand_bit=regs[dst][0]`).
   - If `PROF_TRIGGER[0] == 0`, `started` engages immediately on the first `CELL`.
   - If `PROF_TRIGGER[0] == 1` (e.g., CAN SOF sync), `first_start` waits until `edge_down` (`previous && !rx_bit`).
3. **Bounded SJW Edge Resynchronization:** While driving `driven = operand_bit` (`data = driven ? enables : 0`), if an external recessive-to-dominant edge (`edge_down`) arrives while `driven == 1`, `PROF_CORRECT != 0` (Synchronization Jump Width = `SJW`), and `!corrected`:
   - **Before Sample Point (`phase + 1 < sample_at`):** Lengthens both `period` and `sample_at` by `min(phase + 1, SJW)` so sampling stays late relative to the shifted edge.
   - **After Sample Point (`phase + 1 > sample_at`):** Shortens `period` by `min(period - phase - 1, SJW)` so the next bit cell aligns earlier.
   - `corrected <= 1` enforces at most one correction per bit cell.
4. **Sample & Handshake Window:** On `ready = (started && phase + 1 == sample_at)`, `CELL` un-stalls the sequencer (`stall = !sample_ready`) and captures:
   - `sample_bit <= rx_bit`
   - `mismatch <= (driven != rx_bit)` (wire collision / lost CAN arbitration / NO-ACK check!)
   - `run_length <= (rx_bit != sample_bit) ? 1 : run_length + 1` (saturates at `255`), feeding `stuff_due = (run_length == PROF_STUFF[7:0])`.
   - Notice software now gets **`period - sample_at` free CPU cycles** between `CELL` returning and the next `boundary` to branch on `MISMATCH`, step `CRCBIT`, check `BR STUFF`, and reach the next `CELL R_next`!

```mermaid
sequenceDiagram
    participant CPU as sequencer
    participant BIT as bit_engine
    participant PIN as pin_bank (rx_bit / enables)

    CPU->>BIT: ARM 0 (arm=1) + CRCINIT
    CPU->>BIT: CELL R0 (stall=1 while !ready, drives R0[0])
    BIT->>PIN: started=1, phase=0..sample_at-1, drives operand_bit
    opt Recessive->Dominant edge when driven==1 & !corrected
        BIT->>BIT: Adjust sample_at / period by <= SJW, corrected=1
    end
    Note over BIT: phase + 1 == sample_at -> ready=1
    BIT-->>PIN: Capture sample_bit, mismatch = (driven != rx_bit), run_length++
    BIT-->>CPU: Un-stall CELL! CPU reads flags MISMATCH / STUFF
    Note over CPU,BIT: Software window: (period - sample_at) clocks to execute CRCBIT, BR STUFF, prepare next bit
    CPU->>BIT: Next CELL R_next before phase reaches period - 1
    Note over CPU,BIT: Or execute DISARM at/after last bit boundary to close frame cleanly
```

---

### 4.6 Autonomous Serial Transmitter (`stream_tx.sv`)

#### Purpose
Streams multi-byte frames directly from DMEM to pins at full wire speed without per-bit CPU instructions, supporting **NRZ, NRZI, and Manchester** line codes, LSB/MSB bit order, differential pairs, hardware bit stuffing, running CRC-1..32 + XOR inversion, programmable 2-phase EOP symbols, and minimum inter-packet launch spacing.

#### 5-State FSM (`stream_tx.sv`)

```mermaid
stateDiagram-v2
    [*] --> TX_IDLE : reset / clear / go
    TX_IDLE --> TX_PRIME : START TX, slot
    TX_PRIME --> TX_IDLE : invalid / gap err
    TX_PRIME --> TX_SEND : gap met & RAM ready
    TX_SEND --> TX_TAIL_A : last bit & tail_a > 0
    TX_SEND --> TX_IDLE : last bit & no tail
    TX_TAIL_A --> TX_TAIL_B : tail_b > 0
    TX_TAIL_A --> TX_IDLE : tail_b == 0
    TX_TAIL_B --> TX_IDLE : done = 1
    classDef blue fill:#dbeafe,stroke:#2563eb,color:#172554
    classDef green fill:#dcfce7,stroke:#16a34a,color:#14532d
    classDef purple fill:#f3e8ff,stroke:#9333ea,color:#581c87
    classDef amber fill:#ffedd5,stroke:#ea580c,color:#7c2d12
    class TX_IDLE purple
    class TX_PRIME blue
    class TX_SEND green
    class TX_TAIL_A,TX_TAIL_B amber
```

#### Key Micro-Architectural Implementation Details
- **`TX_PRIME` Interlock:** Waits cleanly so `profiles[slot]` and the first synchronous DMEM `ram_address` read (`PROF_BASE + index[13:4]`) settle before driving pins (`valid_bit` suppresses output glitches until the first physical bit is loaded). Also verifies legal parameters (`period >= 4`, `size > 0`, no DMEM address wrap past 16,384 bits, `stuff != 1`, valid CRC width `1..32` if `append_crc`, `coding != 3`) and enforces USB-style inter-frame quiet period (`PROF_LAUNCH` vs. `stream_rx`'s `since_eop`).
- **Bit Ordering & Stuffing (`TX_SEND`):**
  - While `index < PROF_SIZE`, `logical_bit = ram_data[msb_first ? ~index[3:0] : index[3:0]]`.
  - When `index >= PROF_SKIP` and `append_crc`, `crc_step()` incorporates each non-stuffed logical bit into the 32-bit `crc`.
  - Once payload ends, `payload=0` switches the mux seamlessly to `check_word = crc ^ {PROF_XOR_HI, PROF_XOR_LO}` for `width` CRC bits!
  - If `PROF_STUFF[7:0]` consecutive physical bits match (`PROF_STUFF[8] ? any_bit : ones_only`), `insert` raises `pending <= 1` for the next bit cell, transmitting `!last_bit` while freezing `index` / `check_index` and `crc`.
- **Line Coding & Differential Driving:**
  - `coding == 0` (**NRZ**): `level <= physical_bit`.
  - `coding == 1` (**NRZI**): `level <= physical_bit ? level : !level` (e.g., USB: `0` flips line, `1` holds level).
  - `coding == 2` (**Manchester**): Starts at `!physical_bit` and flips mid-cell at `phase + 1 == period >> 1` (rising edge = `1`, falling edge = `0`).
  - Differential (`PROF_CODE[2] = 1`): `symbol` drives `primary` high for `level=1` and `partner = primary ^ 1` (adjacent bit pair `P0/P1`, `P2/P3`, etc.) high for `level=0`. Non-pair bits inside `PROF_MASK` drive static `sideband` enables (e.g., USB transceiver `TX_OE` on `P2`).
- **2-Phase Programmable Tail (`TX_TAIL_A` → `TX_TAIL_B`):** Drives exact bit patterns `PROF_TAIL_A[7:0]` for `PROF_TAIL_A_TIME` cycles, then `PROF_TAIL_B[7:0]` for `PROF_TAIL_B_TIME` cycles (e.g., USB Full/Low Speed EOP = `2` bit cells of `SE0` followed by `1` bit cell of idle `J`).

---

### 4.7 Autonomous Serial Receiver (`stream_rx.sv`)

#### Purpose
Recovers arbitrary NRZ, NRZI, or Manchester packets directly from input pins into DMEM, handling edge synchronization, bounded phase tracking, delimiter framing, bit destuffing, length timeout limits, CRC residue verification, and EOP symbol validation.

#### 5-State FSM (`stream_rx.sv`)

```mermaid
stateDiagram-v2
    [*] --> RX_IDLE : reset / clear / go
    RX_IDLE --> RX_ARM_RX : START RX, slot
    RX_ARM_RX --> RX_IDLE : invalid config
    RX_ARM_RX --> RX_RECEIVE : trigger met
    RX_RECEIVE --> RX_END_ZERO : size met & tail == 1
    RX_RECEIVE --> RX_IDLE : size met & no tail
    RX_RECEIVE --> RX_IDLE : timeout (limit)
    RX_END_ZERO --> RX_END_J : 2 cells SE0 ok
    RX_END_J --> RX_IDLE : 1 cell J ok (done)
    classDef blue fill:#dbeafe,stroke:#2563eb,color:#172554
    classDef green fill:#dcfce7,stroke:#16a34a,color:#14532d
    classDef purple fill:#f3e8ff,stroke:#9333ea,color:#581c87
    classDef amber fill:#ffedd5,stroke:#ea580c,color:#7c2d12
    class RX_IDLE purple
    class RX_ARM_RX blue
    class RX_RECEIVE green
    class RX_END_ZERO,RX_END_J amber
```

#### Key Micro-Architectural Implementation Details
- **Trigger Modes (`PROF_TRIGGER`):** `0` = Start immediately; `1` = Falling edge on primary RX pin (`previous && !line`); `2` = High level on external carrier/valid pin (`PROF_PINS[10:8]`, e.g., Ethernet `RX_DV`).
- **Bounded 1-Clock/Cell Phase Tracking:**
  - **Manchester (`coding == 2`):** Samples first half at `quarter = period >> 2` (`first_half`), samples second half at `sample_now` (`midpoint + quarter`), flagging `error <= 1` if `first_half == line` (missing mid-bit transition) or if differential pair equals (`line == partner`). Adjusts next boundary `period` by `-1` if edge arrives at `midpoint - 1`, or `+1` if at `midpoint + 1`.
  - **NRZI (`coding == 1`):** Tracks `decoded = (line == prior_level)`. If an edge lands right after cell boundary (`phase == 1`), stretches `period <= period + 1`; if right at boundary, restarts at `phase = 1`.
- **Delimiter Matching (`!locked`):** When `PROF_PREFIX != 0`, shifts decoded bits into a 16-bit shift register (`next_history`) until at least `PROF_PREFIX` bits have arrived and `(next_history >> (16 - prefix)) == PROF_DELIMITER` (e.g., matching USB `0x80` SYNC byte or Ethernet `0xD5` SFD!). Only **after** `locked` goes high do decoded payload bits increment `index`, write `DMEM`, and step `crc`. *(Deferred Erratum `BUG-35`: destuffing `pending`/`count` updates even while `!locked`; standard USB `0x80` and Ethernet `0xD5` preambles have no 6-bit runs so they never falsely stuff during lock acquisition.)*
- **Word Packing & Quick Preview Registers:** Packs bits into `assembled`, automatically flushing to DMEM (`ram_write = 1`, `ram_address = PROF_BASE + index[13:4]`) on every 16th bit (`&index[3:0]`) or on the very last bit (`index + 1 == size`). Simultaneously latches `first_word` (`CSR 21`) and `second_word` (`CSR 22`) in flip-flops so the CPU can inspect header bytes immediately without issuing extra DMEM `LD`s!
- **Timeout Guard (`PROF_LIMIT`) & End-of-Packet (`RX_END_ZERO` → `RX_END_J`):** Prevents infinite hangs if the peer stops toggling mid-packet (`elapsed_cells + 1 >= PROF_LIMIT`). When `PROF_TAIL == 1`, checks two full cell midpoints for SE0 (`line == 0 && partner == 0`) followed by one full cell midpoint for J (`line == 1 && partner == 0`), resetting `since_eop <= 0` cleanly upon completion.

---

### 4.8 CRC Engine, Profile Banks & CSR Matrix (`asic_pkg.sv`, `protocol_asic.sv`)

#### Purpose
Provides zero-area-overhead parameterization for every protocol polynomial from CRC-1 to CRC-32 and stores two independent active protocol contexts (`slot 0` and `slot 1`) in single-cycle flip-flop banks.

#### Shared Combinational CRC Helper (`crc_step()` in [asic_pkg.sv:149-170](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/asic_pkg.sv#L149-L170))
- Accepts `(state_in[31:0], polynomial[31:0], width[5:0], right_shift, data_bit)`.
- If `width == 0 || width > 32`, returns `state_in` unchanged (zero-loop guard, `BUG-31`).
- Otherwise masks to `width_mask = 32'hffff_ffff >> (32 - width)`:
  - **Reflected (`right_shift = 1`, e.g., USB CRC-5 `0x14`, USB CRC-16 `0xA001`, Ethernet CRC-32 `0xEDB88320`):** `feedback = state_in[0] ^ data_bit`, shifts right, XORs `polynomial` if `feedback=1`.
  - **Normal (`right_shift = 0`, e.g., CAN CRC-15 `0x4599`):** `feedback = state_in[width-1] ^ data_bit`, shifts left, XORs `polynomial` if `feedback=1`.

#### Why Profile Banks Live in Flip-Flops (`profiles[0:1]`, `CSR 32–95`)
Both `NUM_PROFILES = 2` profile banks total `2 × 32 × 16` = `1,024` bit positions, trimmed down to **`742` physical FFs** via `profile_mask()` (which hardwires unused bits of sparse registers to `0`, e.g., `PROF_MASK` is 8-bit, `PROF_BASE` is 10-bit, unused offset `7` is `0`). Unlike SRAM—which only allows 1 access per clock—storing profiles in FFs lets `bit_engine`, `stream_tx`, and `stream_rx` read `period`, `sample`, `mask`, `poly`, `seed`, `xor`, `residue`, `stuff`, and `tail` **simultaneously every single clock cycle** with zero SRAM contention. Meanwhile, having `2` slots (`slot 0` = `CSR 32..63`, `slot 1` = `CSR 64..95`) lets firmware **pre-configure both RX and TX roles** and flip between them in 1 instruction (e.g., `START RX,0` → parse token → `START TX,1`), as demonstrated in USB!

---

### 4.9 Pin Bank Arbiter (`pin_bank.sv`) & Hardware Trace Controller (`protocol_asic.sv`)

#### Pin Bank Implementation ([pin_bank.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/pin_bank.sv))
- **2-FF Synchronizer & Precedence-Safe Edge Flags:** `pad_in` flows through `meta` → `samples` → `previous`. Notice [protocol_asic.sv:564-571](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/protocol_asic.sv#L564-L571) wires `.running(running || paused)` into `pin_bank`: outputs remain cleanly driven and input edges stay active while single-stepping or paused under SWD, clearing only on `pin_clear` or return to `IDLE`. Inside `pin_bank`, `rising` and `falling` update as `(rising & ~clear_rise) | (samples & ~previous)`—guaranteeing a **new physical edge always wins** over a simultaneous `CLR` or `WAIT RISE/FALL` W1C acknowledge.
- **Ownership Mux & Open-Drain Driver:**
  - `owned = (armed || tx_busy) ? profiles[slot][7:0] : 8'h00`.
  - When `owned[i] == 1`, hardware `engine_data[i]`/`engine_oe[i]` drives pad `i`; if CPU `OP_GPIO` tries to write or side-set an `owned` pin, `sequencer` cleanly catches `FAULT_CONFLICT`.
  - Open-drain (`open_drain = CSR 6[7:0]`): `pad_out = value & ~open_drain` and `pad_oe = running ? enables & ~(value & open_drain) : 0`. Writing `1` to an open-drain pin releases `pad_oe` to High-Z (`0`) instead of driving VDD, allowing external pull-ups and multi-device wired-AND (critical for I²C and CAN!).

#### Hardware Trace Controller ([protocol_asic.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/rtl/protocol_asic.sv))
Records up to `512` full `32`-bit snapshots (`{trace_ts[15:0], pc[7:0], samples[7:0]}`) in **1 cycle** with zero back-to-back drops and without stalling the core:
- **Trigger Modes (`CSR 28[3:2]`):** `0` = Pin transitions (`samples != prev_samples`), `1` = CPU Stall cycles (`stall_out`), `2` = Every running cycle, `3` = Pin edge OR Stall.
- **Wrap Mode (`CSR 28[1]`):** Stops cleanly when `trace_full` (`trace_ptr == 511`) if `0` (freezing `trace_ts` on the final write without a spurious overflow pulse), or rolls over (`ring buffer`) if `1`.
- **Free-Running 16-bit Timestamp (`trace_ts[15:0]`):** Clocked by prescaler `CSR 28[6:5]` (`00`: `÷1`, `01`: `÷16`, `10`: `÷256`, `11`: `÷4096`) using `trace_pre >= trace_pre_lim` so lowering `trace_ts_div` live fires immediately. `CSR 28[7]` (`trace_ts_sat`) selects rollover (`0`, default: `16'hFFFF → 16'h0000`) vs clamp (`1`: stays at `16'hFFFF`). Both latch sticky `trace_ts_ovf` (`CSR 29[14]`), cleared by `CSR 28[4]`, `system_reset`, or `!reset_n`.
- **Halfword Readback (`CSR 30`/`CSR 31`):** `CSR 30[9:1]` addresses the `512` SRAM words and `CSR 30[0]` selects `{pc, samples}` (`0`) or `trace_ts[15:0]` (`1`).

---

## 5. Complete Programmer's Model (ISA & Register Reference)

### 5.1 16-Bit Instruction Encoding

Every instruction is fixed 16 bits wide (`op = insn[15:12]`). All labels resolve inside the current `256`-word page; cross-page jumps write `CSR_NEXT_PAGE` (`CSR 25`) prior to `BR` or `CALL`.

| `op` | Mnemonic | Bit Layout `[15:0]` | Operation & Cycle / Stall / Fault Notes |
|---|---|---|---|
| `0` (`OP_SYS`) | `HALT`, `NOP`, `MARK`, `CLR`, `SIGNAL`, `CALL`, `RET` | `0000 \| sub[3:0] \| imm8[7:0]` | `0`=HALT, `1`=NOP, `2`=MARK (`age<=1`), `3`=CLR (`imm8` W1C edges), `4`=SIGNAL (`message<=imm8`), `5`=CALL (`push {page,pc+1}; pc=imm8`), `6`=RET (`pop {page,pc}`). `5/6` raise `FAULT_STACK` on overflow/underflow. |
| `1` (`OP_LDI`) | `LDI Rd, imm8` | `0001 \| dst[3:0] \| imm8[7:0]` | Zero-extend `imm8` into `regs[dst]` (1 cycle). |
| `2` (`OP_ALU`) | `MOV, ADD, SUB, AND, OR, XOR, CMP, NOT` | `0010 \| fn[2:0] \| dst[3:0] \| src[3:0] \| 0` | `fn=0..7`. `ADD/SUB/CMP` update `zero, carry`; `CMP` suppresses GPR write (`fn != 6`). `NOT` sets `~src`. (1 cycle). |
| `3` (`OP_ADDI`) | `ADDI Rd, simm8` | `0011 \| dst[3:0] \| simm8[7:0]` | Add signed `imm8` (`-128..+127`) to `regs[dst]`, updating `zero, carry` (1 cycle). |
| `4` (`OP_GPIO`) | `LOW, HIGH, RELEASE, TOGGLE, PUT, GET, OUT, IN` | `0100 \| fn[2:0] \| pin[2:0] \| src[3:0] \| side[1:0]` | `0`=LOW, `1`=HIGH, `2`=RELEASE (`oe=0`), `3`=TOGGLE, `4`=PUT (`src[0]`), `5`=GET (`dst=pin`, `zero=!pin`), `6`=OUT (`tx_bit`, shift `tx`, `parity^=bit`), `7`=IN (`shift rx`, `parity^=sample`). `side[1:0]` = `{side_en, side_val}` on `CSR 7[3:1]`. Faults `FAULT_CONFLICT` if `pin` or `side_pin` is `owned`. |
| `5` (`OP_WAIT`) | `WAIT LO/HI/RISE/FALL, Ppin` | `0101 \| 00 \| mode[1:0] \| pin[2:0] \| 0000000` | Stalls until `samples[pin]` or `rising/falling[pin]` matches `mode` (`0=LO, 1=HI, 2=RISE, 3=FALL`). On retire, `RISE`/`FALL` auto-clears that edge bit. Subject to `watchdog`. |
| `6` (`OP_DELAY`) | `DELAY ticks` | `0110 \| ticks[11:0]` | Stalls until exact total instruction duration equals `ticks` clocks (`1..4095`). `ticks == 0` → `FAULT_ILLEGAL`. |
| `7` (`OP_AT`) | `AT target_age` | `0111 \| target_age[11:0]` | Stalls until `age >= target_age` (since `GO` or last `MARK`). Sets sticky `late=1` if `age > target_age` upon retire! |
| `8` (`OP_BR`) | `BR cond, label` | `1000 \| cond[3:0] \| addr8[7:0]` | Branches to `{next_page, addr8}` (`1` cycle not-taken, `2` cycles taken in 2-stage pipeline) if `cond` true: `0`=ALWAYS, `1`=Z, `2`=NZ, `3`=C, `4`=NC, `5`=SAMPLE, `6`=!SAMPLE, `7`=MISMATCH, `8`=STUFF, `9`=DONE, `10`=ERROR, `11`=LATE, `12`=PARITY, `13`=!PARITY, `14`=EVENT, `15`=!EVENT. |
| `9` (`OP_DJNZ`) | `DJNZ Rd, label` | `1001 \| dst[3:0] \| addr8[7:0]` | Decrements `regs[dst]` by 1 and branches on current `code_page` to `addr8` if pre-decrement value `!= 1` (`1` cycle not-taken, `2` cycles taken in 2-stage pipeline). |
| `10` (`OP_SHIFT`) | `TXLOAD, RXREAD, RXCLR, PARCLR, SHL, SHR, CRCBIT, PARRD` | `1010 \| fn[2:0] \| dst[3:0] \| 00000` | `0`=TXLOAD (`tx=Rd`), `1`=RXREAD (`Rd=rx`), `2`=RXCLR (`rx=0`), `3`=PARCLR (`parity=0`), `4`=SHL (`Rd<<1`), `5`=SHR (`Rd>>1`), `6`=CRCBIT (`crc_step(Rd[0])`), `7`=PARRD (`Rd={15'b0,parity}`). |
| `11` (`OP_CSR`) | `CSRR/CSRW Rd, csr` | `1011 \| wr \| reg[3:0] \| csr_addr[6:0]` | `wr=0`: `regs[reg] = CSR[csr_addr]`. `wr=1`: `CSR[csr_addr] = regs[reg]` (faults `FAULT_CONFLICT` if `stream_busy \|\| armed`). Note `CSRW` to `CSR_PAGE` (`24`) sets `data_page` while preserving `code_page`. |
| `12` (`OP_MEM`) | `LD/ST Rd, Rbase, off3` | `1100 \| wr \| reg[3:0] \| base[3:0] \| off[2:0]` | Effective DMEM word address = `(regs[base] + off)[9:0]`. Bounds overflow or `stream_busy` → `FAULT_MEM`. `LD` stalls `1` clock (`load_pending`); `ST` retires in `1` cycle. |
| `13` (`OP_START`) | `START TX/RX, slot` | `1101 \| dir \| slot[1:0] \| 000000000` | Launches `stream_tx` (`dir=0`) or `stream_rx` (`dir=1`) on profile `slot`. Faults `FAULT_CONFLICT` if `busy \|\| armed \|\| insn[8:0]!=0`. |
| `14` (`OP_BIT`) | `ARM, CELL, DISARM, JOIN, CRCINIT, RUNCLR, SAMPLE, TAG` | `1110 \| fn[2:0] \| operand[3:0] \| 00000` | `0`=ARM(`slot=insn[1:0]`), `1`=CELL(`Rs[0]`, stalls until `sample_ready`), `2`=DISARM, `3`=JOIN (stalls until `stream_done`), `4`=CRCINIT, `5`=RUNCLR (`run_length=0`), `6`=SAMPLE (`Rd=sample_bit`), `7`=TAG (`Rd=run_length`). |
| `15` (`OP_LHI`) | `LHI Rd, imm8` | `1111 \| dst[3:0] \| imm8[7:0]` | Loads upper byte: `regs[dst][15:8] <= imm8` (preserving lower 8 bits, 1 cycle). |

---

### 5.2 CSR Map (`0–95`)

#### Scalar & Extension CSRs (`0–31`)

| CSR | Name | Access | Bits / Function |
|---|---|---|---|
| `0` | `ENTRY_PC` | R/W | Reset/launch entry address `[7:0]` within `code_page`. |
| `1` | `STATUS` | R | `[0]` `running`, `[1]` `armed`, `[2]` `stream_done`, `[3]` `stream_error`, `[4]` `\|cause`, `[5]` `late`. |
| `2` | `FAULT_PC` | R | `pc` captured at halt or first fault trap. |
| `3` | `CAUSE` | R | `0`=NONE, `1`=ILLEGAL, `2`=CONFLICT, `3`=MEM, `4`=CELL, `5`=WATCHDOG, `6`=STACK. |
| `4..5` | `WATCHDOG` | R/W | 24-bit stall watchdog threshold (`0` = disabled; triggers `FAULT_WATCHDOG` at `elapsed >= watchdog - 1`). |
| `6` | `OPEN_DRAIN` | R/W | Bitmask `[7:0]` converting `P0..P7` high outputs to High-Z (`oe=0`). |
| `7` | `SERIAL_CTRL` | R/W | `[0]` `msb_first` (`1`=MSB-first, `0`=LSB-first for `tx`/`rx`), `[3:1]` `side_pin` (`P0..P7`). |
| `8` | `EVENT_MASK` | R/W | Pin edge bits `[7:0]` OR'd with `trig_mask` (`CSR 27`) into `BR EVENT` / `BR !EVENT`. |
| `9 / 10` | `RISING / FALLING` | R | Live sticky pin rising / falling flags (`W1C` via `OP_SYS 3 CLR`). |
| `11` | `MESSAGE` | R | Last byte emitted by `SIGNAL imm8` (`OR`'d into `uo_out[1]`). |
| `12` | `AGE` | R | 16-bit saturating cycle timer reset on `GO` and reset to `1` on `MARK`. |
| `13` | `UI_INPUTS` | R | 2-FF synchronized `ui_in[7:3]` (`[0]=UI3 ... [4]=UI7`). |
| `14` | `RX_LENGTH` | R | `stream_rx` decoded byte count (`(index + 7) >> 3`). |
| `15` | `SAMPLE_BIT` | R | Last bit sampled by `bit_engine`. |
| `16..17` | `ACTIVE_CRC` | R | Live 32-bit CRC from `bit_engine` (if `!last_stream`), else `stream_rx`/`stream_tx`. |
| `18 / 19` | `RUN_LEN / PHASE` | R | `bit_engine` consecutive-bit `run_length[7:0]` and `phase[15:0]`. |
| `20` | `STREAM_STAT` | R | `[0]` `stream_done`, `[1]` `stream_error`. |
| `21..22` | `RX_WORDS_1_2` | R | `stream_rx` first two captured `16`-bit payload words (`first_word`, `second_word`). |
| `23` | `SINCE_EOP` | R | Clocks elapsed since `stream_rx` observed end-of-packet (`since_eop`). |
| `24` | `CSR_PAGE` | R/W* | `[1:0]` `code_page` (host-writable **only** when `!running`), `[3:2]` `data_page`, `[5:4]` `next_page` (R). |
| `25` | `CSR_NEXT_PAGE` | R/W | Target code page `[1:0]` latched for the next `BR` or `CALL`. |
| `26` | `CSR_BRK_CTRL` | R/W | `[10]` `brk_en`, `[9:8]` `brk_page`, `[7:0]` `brk_pc`. |
| `27` | `CSR_TRIG_MASK` | R/W | `[7:0]` pin-change mask driving both `uo_out[1]` IRQ and `BR EVENT`. |
| `28` | `CSR_TRACE_CTRL` | R/W | `[0]` `en`, `[1]` `wrap`, `[3:2]` `mode` (`0`:edges,`1`:stalls,`2`:all,`3`:edges\|stalls), `[4]` clear (`W1S`), `[6:5]` `ts_div`, `[7]` `ts_sat` (`0`:wrap,`1`:clamp `0xFFFF`). |
| `29` | `CSR_TRACE_PTR` | R | `[15]` `trace_full`, `[14]` `trace_ts_ovf`, `[8:0]` `trace_ptr` (`0..511`). |
| `30 / 31` | `TRACE_ADDR/DATA` | R/W / R | `[9:1]` selects Trace SRAM word (`0..511`), `[0]` selects halfword (`0`:`{pc, samples}`, `1`:`trace_ts[15:0]`) read via `CSR 31`. |

#### Hardware Profile Banks (`32–63` = Slot 0, `64–95` = Slot 1; Offset = `CSR - 32*slot - 32`)

| Offset | Name | Mask | Purpose |
|---|---|---|---|
| `0` | `PROF_MASK` | `0x00FF` | Output pin enable bitmask driven/owned during stream or `bit_engine` operation. |
| `1` | `PROF_PINS` | `0x0777` | `[2:0]` TX primary pin, `[6:4]` RX primary pin, `[10:8]` RX external valid-enable pin. |
| `2` | `PROF_CODE` | `0x0007` | `[1:0]` Line coding (`0`=NRZ, `1`=NRZI, `2`=Manchester), `[2]` Differential pair (`pin ^ 1`). |
| `3` | `PROF_ORDER` | `0x0001` | `0` = LSB-first per word, `1` = MSB-first per word. |
| `4` | `PROF_PERIOD` | `0xFFFF` | Nominal bit cell duration in core `clk` cycles (`>= 4`). |
| `5` | `PROF_SAMPLE` | `0xFFFF` | Sample strobe offset inside bit cell (`bit_engine` / NRZ / NRZI RX; Manchester uses `3/4 * period`). |
| `6` | `PROF_CORRECT` | `0xFFFF` | Max resync correction: SJW ticks in `bit_engine`, or non-zero to enable ±1-clk tracking in `stream_rx`. |
| `8` | `PROF_BASE` | `0x03FF` | Starting `16`-bit word address (`0..1023`) in DMEM. |
| `9` | `PROF_SIZE` | `0xFFFF` | Total logical bits to transmit (`stream_tx`, excl. auto CRC) or expect (`stream_rx`, incl. CRC). |
| `10` | `PROF_SKIP` | `0xFFFF` | Leading logical bit count skipped before starting `crc_step` (e.g., skip SYNC/preamble). |
| `11` | `PROF_STUFF` | `0x01FF` | `[7:0]` Run length triggering bit stuffing/destuffing (`0`=off, `1`=illegal), `[8]` (`0`=ones only e.g. USB, `1`=both polarities e.g. CAN). |
| `12` | `PROF_CRC` | `0x007F` | `[5:0]` CRC bit width (`1..32`), `[6]` Reflected (`right_shift = 1`). |
| `13..18` | `POLY / SEED / XOR` | `0xFFFF` | `32`-bit generator polynomial (`LO=13, HI=14`), initial seed (`15,16`), final XOR (`17,18`). |
| `19` | `PROF_CHECK` | `0x0001` | `1` = TX appends CRC after `PROF_SIZE`; RX verifies CRC == `PROF_RESIDUE`. |
| `20..21` | `PROF_RESIDUE` | `0xFFFF` | Expected 32-bit CRC residue checked at final RX bit (`20=LO, 21=HI`). |
| `22..23` | `DELIMITER / PREFIX` | `0xFFFF` | Sync word `PROF_DELIMITER` and length `PROF_PREFIX` (`0..16` bits) matched before RX locks. |
| `24` | `PROF_TRIGGER` | `0x0003` | `0`=Immediate, `1`=Falling edge (`RX_ARM_RX` / `bit_engine` SOF), `2`=Valid pin high (`PROF_PINS[10:8]`). |
| `25..29` | `TAIL / A / B` | Masked | `25[0]` RX checks USB `SE0+J` EOP; TX drives `PROF_TAIL_A` (`26`) for `A_TIME` (`27`) then `B` (`28`) for `B_TIME` (`29`). |
| `30 / 31` | `LAUNCH / LIMIT` | `0xFFFF` | TX inter-packet gap check (`since_eop + 2 == LAUNCH`); RX hard timeout in physical bit cells (`LIMIT`). |

---

## 6. Detailed Programming Examples & Live Waveforms

The following examples come directly from the verified regression test suite in [firmware/slow_protocols.py](file:///Users/aritramanna/Downloads/jane_protocol_asic/firmware/slow_protocols.py), [firmware/can.py](file:///Users/aritramanna/Downloads/jane_protocol_asic/firmware/can.py), [firmware/streams.py](file:///Users/aritramanna/Downloads/jane_protocol_asic/firmware/streams.py), and [firmware/debug.py](file:///Users/aritramanna/Downloads/jane_protocol_asic/firmware/debug.py), assembled with [firmware/assembler.py](file:///Users/aritramanna/Downloads/jane_protocol_asic/firmware/assembler.py). Every waveform image below is a direct Verilator + UVM simulation capture viewed in **Surfer** (`60 MHz` testbench clock = `16.67 ns` cycle; note how cycle-based timing scales cleanly to the `50 MHz` signed-off silicon clock, `57.05 MHz` slow / `91.20 MHz` typ).

---

### 6.1 Example 1: UART TX & RX (Software Sequencer Bit-Banging)

Pure Tier-1 sequencer code implements arbitrary UART baud rates (`period = clk_hz / baud`) with zero hardware UART block. Note how `DELAY` counts **exact cycle budgets**, compensating for loop overhead (`OUT`, `DJNZ`, `IN`) down to a single core clock cycle:

#### UART TX (`0xA6`, `period = 521` clocks, `LSB-first`, TX pin `P0`)
```text
        LDI R0, 0xA6       ; Byte to transmit -> R0[7:0]
        TXLOAD R0          ; Copy R0 into 16-bit hardware tx shift register
        LDI R2, 8          ; 8 data bits
        LOW P0             ; Drive Start Bit (0) -- cycle 1 of Start Bit
        DELAY 520          ; Wait remaining 520 cycles (1 + 520 = 521 exact)
loop:
        OUT P0             ; Drive tx[0] onto P0 & right-shift tx >>= 1 (cycle 1)
        DELAY 518          ; Pad 518 cycles (+ OUT 1 + taken DJNZ 2 = 521 exact!)
        DJNZ R2, loop      ; Taken=2 cycles; fall-through=1 cycle + NOP pads to 521!
        NOP                ; Balance final fall-through iteration in 2-stage IF|EX pipeline
        HIGH P0            ; Drive Stop Bit (1)
        DELAY 520          ; Hold Stop Bit 521 clocks
        HALT
```

![UART TX Waveform (`uart_tx_521_a6`)](docs/images/wave_uart_tx.png)

* Look at **`tx [hex]`** halving cleanly (`00a6 -> 0053 -> 0029 -> 0014 -> 000a -> 0005 -> 0002 -> 0001 -> 0000`) once per `OUT P0`, while **`UART_TX (P0)`** emits Start(`0`), LSB-first `0xA6` (`0,1,1,0,0,1,0,1`), and Stop(`1`), and **`stall`** pulses high during `DELAY 518`/`520` while `pc` holds steady on `0x06`. (`make view CASE=uart_tx_521_a6`)

#### UART RX (`0x96`, `521` clocks/bit, watchdog `CSR 4 = 3000`, RX pin `P1`)
```text
        LDI R2, 8          ; Bit counter
        WAIT FALL, P1      ; Stall on falling Start edge (watchdog prevents hang)
        DELAY 780          ; Wait 1.5 bit times (521 * 1.5 ≈ 781) to land mid-bit 0!
again:
        IN P1              ; Shift P1 sample into rx[15], shifting right each bit
        DELAY 518          ; + IN (1) + taken DJNZ (2) = 521 clocks per sample
        DJNZ R2, again
        GET P1, R3         ; Sample Stop Bit directly; also sets Z=!P1
        BR Z, bad          ; Framing error if Stop Bit is low!
        RXREAD R0          ; Read 16-bit rx register (byte sits in R0[15:8])
        ST R0, R7, 0       ; Store received byte to DMEM[R7 + 0] (R7=0)
        HALT
bad:
        SIGNAL 1           ; Assert IRQ pin uo_out[1] with message=1 (framing error)
        HALT
```

![UART RX Waveform (`uart_rx_521_stop1`)](docs/images/wave_uart_rx.png)

* `WAIT FALL, P1` stalls until the falling start edge at `~86.3 µs`; after the 1.5-bit offset (`DELAY 780`), each `IN P1` shifts `UART_RX (P1)` into `rx [hex]` (`8000 -> c000 -> 6000 -> b000 -> 5800 -> 2c00 -> 9600` = `0x96` right-aligned in upper byte!), then **`DMEM wr`** commits `0x9600` (`bus_data`) right before `HALT`. (`make view CASE=uart_rx_521_stop1`)

---

### 6.2 Example 2: Full-Duplex SPI Controller (Mode 0..3)

The sequencer runs full-duplex Mode 0..3 SPI using `CSR 7 = 0x0001` (`msb_first = 1`) so `OUT P1` drives `tx[15]` onto `MOSI` while shifting left and `IN P2` shifts `MISO` into `rx[0]`! Notice how `TX=0xA5` and `RX=0x3C` exchange simultaneously on every clock cycle:

```text
; Mode 0 (CPOL=0, CPHA=0): P0=SCLK, P1=MOSI, P2=MISO, P3=CS_n (CSR 7 = 1)
        LDI R0, 0x00       ; TX byte shifted to upper byte: tx = 0xA500
        LHI R0, 0xA5
        TXLOAD R0
        LOW P0             ; CPOL=0 idle clock
        LOW P3             ; Assert CS_n low
        OUT P1             ; Setup Bit 7 on MOSI before first rising edge
        DELAY 5
        ; Per-bit Mode-0 loop (unrolled x8 in firmware for minimum period = 12 clks/bit):
        HIGH P0            ; Leading edge (capture MISO right after 2-FF sync settles)
        NOP
        IN P2
        DELAY 3
        LOW P0             ; Trailing edge (shift next MOSI bit on falling SCLK)
        OUT P1             ; (NOP on final 8th bit)
        DELAY 4
        ; ... x8 bits ...
        HIGH P3            ; Deassert CS_n
        RXREAD R0          ; Received byte = 0x003C
        ST R0, R7, 0       ; Commit to DMEM[0]
        HALT
```

![SPI Mode 0 Full-Duplex Waveform (`spi_mode0_a5`)](docs/images/wave_spi_mode0.png)

* **Look at the live shift registers:** `tx [hex]` shifts MSB out (`a500 -> 4a00 -> 9400 -> 2800 -> 5000 -> a000 -> 4000 -> 8000 -> 0000`) matching `MOSI (P1)` bit-for-bit, while `rx [hex]` shifts `MISO (P2)` in cleanly on rising `SCLK (P0)` (`0000 -> 0001 -> 0003 -> 0007 -> 000f -> 001e -> 003c`), culminating in **`DMEM wr`** right as `CS_n (P3)` returns high (`378.8 µs`)! (`make view CASE=spi_mode0_a5`)

---

### 6.3 Example 3: I²C Controller with Open-Drain & Clock Stretching (`MARK` / `AT`)

I²C requires **bidirectional open-drain pins**, **bus-idle checks**, and **target clock stretching** (the slave may hold `SCL = P0` low arbitrarily long). Standard `DELAY` loops drift if stretched; instead, firmware uses **`MARK` + `AT target_age` + `CSR 6 = 0x03` (`open_drain` on `P0, P1`)**. Because `RELEASE P0` floats `SCL`, a `WAIT HI, P0` pauses cleanly until the target releases `SCL` without inflating subsequent nominal low intervals!

**CSR Pre-Setup:** `CSR 6 = 0x0003` (P0=SCL & P1=SDA open-drain) · `CSR 7 = 0x0001` (`msb_first=1`) · `CSR 4 = 3000` (watchdog).

```text
; Wait for idle bus, then issue I2C START condition (SDA falls while SCL high)
        WAIT HI, P0        ; Wait SCL high
        WAIT HI, P1        ; Wait SDA high
        LOW P1             ; Pull SDA low (START!)
        DELAY 83           ; T_HD;STA hold time (84 clocks total)

; Transmit 1 bit (repeated per bit: e.g., sending '1' on SDA followed by stretch-safe SCL high)
        MARK               ; Reset age counter = 1 (one clock before pulling SCL low!)
        LOW P0             ; Pull SCL low (clk=0 relative to bit boundary)
        DELAY 8            ; Wait 9 clocks before changing SDA (hold time T_HD;DAT)
        RELEASE P1         ; Release SDA=1 (or LOW P1 to send 0) while SCL is safely low
        AT 84              ; Stall until age >= 84 (guarantees exact T_LOW regardless of above instructions)
        RELEASE P0         ; Float SCL (rising edge!)
        WAIT HI, P0        ; Handle I2C Clock Stretching! Stall here until slave actually lets SCL go high
        DELAY 19           ; Half of guard window
        NOP                ; (or `IN P1` on read byte / `GET P1, R1` on ACK slot!)
        DELAY 19           ; Remainder of T_HIGH guard
        AT 149             ; Enforce minimum 150-clock nominal period if no stretch occurred
```

```mermaid
sequenceDiagram
    participant CPU as Sequencer (MARK / AT)
    participant PIN as pin_bank (P0=SCL Open-Drain)
    participant SLAVE as External I2C Target

    CPU->>PIN: MARK (age <= 1), LOW P0 (SCL OE=1, SCL=0)
    CPU->>PIN: DELAY 8 -> update SDA (T_HD_DAT)
    CPU->>CPU: AT 84 (stalls until age == 84 -> exact T_LOW)
    CPU->>PIN: RELEASE P0 (SCL OE <= 0)
    SLAVE->>PIN: Holds SCL LOW for +90 clocks (Clock Stretch!)
    CPU->>CPU: WAIT HI, P0 (stalls cleanly while SCL == 0!)
    SLAVE-->>PIN: Releases SCL -> Pull-up brings SCL = 1
    Note over CPU,PIN: Sequencer un-stalls, runs guard delay & AT 149, then shifts Data Byte
```

![I2C Clock Stretching Waveform (`i2c_150_read1_stretch90_nack0`)](docs/images/wave_i2c_stretch.png)

* **Stretch visible directly in silicon:** After shifting the 8-bit address `0xA1` (see `SDA` / `SDA OE` toggling across the first 8 `SCL` pulses), at **`1201.9 µs`** master `SCL OE` drops low (`RELEASE P0`), **but the slave keeps `SCL (P0 OD)` pinned at `0` for `90` extra clocks until `1203.4 µs`** while `stall` holds `WAIT HI, P0`! As soon as the slave releases `SCL`, read clocking resumes and `rx [hex]` shifts in `0001 -> 0002 -> 0004` (`P1`). (`make view CASE=i2c_150_read1_stretch90_nack0`)

---

### 6.4 Example 4: JTAG TAP Reset & Bidirectional DR/IR Scan

The sequencer drives IEEE 1149.1 **JTAG** (`P0=TCK`, `P1=TDI`, `P2=TDO`, `P3=TMS`, `CSR 7 = 0` LSB-first) through **Test-Logic-Reset** (`5× TMS=1`) → **Run-Test/Idle** → **Shift-DR/IR** (`IN P2` during scan) → **Exit1/Update-DR**:

```text
; Per-TCK bit helper emitted by Python firmware macro:
        LOW P0             ; TCK = 0
        HIGH P1            ; (or LOW P1) set TDI while TCK low
        LOW P3             ; (or HIGH P3) set TMS state transition
        DELAY 9            ; Half-period setup time
        HIGH P0            ; TCK rising edge (target samples TDI & TMS, shifts TDO)
        NOP
        IN P2              ; Capture TDO into rx[15] during Shift-DR/IR states (else NOP)
        DELAY 9            ; Half-period hold time -> repeat for TMS/TDI vector
```

![JTAG DR Scan Waveform (`jtag_dr_8`)](docs/images/wave_jtag_dr8.png)

* **TAP traversal on wire:** Look at **`TMS (P3)`** holding `1` for 5 `TCK (P0)` clocks (TAP Reset), stepping `0, 1, 0, 0` into `Shift-DR`, staying `0` for all 8 data bits (capture into **`rx [hex]`**: `8000 -> 4000 -> 2000 -> 9000 -> 4800`), then stepping `1, 1, 0` through `Exit1 -> Update -> Idle` followed by **`DMEM wr`**! (`make view CASE=jtag_dr_8`)

---

### 6.5 Example 5: PS/2 Device-Clocked Receive with Odd Parity Check

PS/2 clocks are driven **by the external device** (`P0=CLK`, `P1=DATA`) at `~10–16 kHz` (`half = 1800` clks). The ASIC acts as a slave receiver, synchronizing to every falling edge of `PS/2 CLK`, accumulating **`IN P1`** hardware `parity` automatically, and checking `BR !PARITY, bad` on bit 10 before accepting the stop bit:

```text
        LDI R2, 8          ; 8 data bits
        WAIT FALL, P0      ; Wait for Start Bit falling clock edge
        GET P1, R1         ; Verify Start Bit == 0
        BR NZ, bad
again:
        WAIT FALL, P0      ; Synchronize to external device clock on EVERY bit!
        IN P1              ; Capture DATA into rx AND toggle hardware `parity` flag!
        DJNZ R2, again
        RXREAD R0
        WAIT FALL, P0      ; Bit 9: Parity clock
        IN P1              ; Fold odd parity bit -> total odd_parity MUST equal 1!
        BR !PARITY, bad
        WAIT FALL, P0      ; Bit 10: Stop bit clock
        GET P1, R1
        BR Z, bad          ; Reject missing Stop Bit
        ST R0, R7, 0       ; Valid PS/2 scancode -> DMEM[0]
        HALT
```

![PS/2 Receive Waveform (`ps2_1800_badparity0_stop1`)](docs/images/wave_ps2.png)

* Notice `stall` dropping cleanly for **1–2 clocks** on every falling edge of **`PS/2 CLK P0`**, while **`rx [hex]`** shifts in the 8 data bits (`0000 -> 8000 -> ... -> 5c80`), **`odd_parity`** flips dynamically on every `1` sampled, confirms `1` on the 9th bit, and **`DMEM wr`** stores the validated scan code at `748 µs`. (`make view CASE=ps2_1800_badparity0_stop1`)

---

### 6.6 Example 6: Software Bit-Banged SWD Host

Notice the chip supports **SWD in both directions**: dedicated hardware `swd_target` for debugging itself (`UI4=1`), AND software-sequenced **SWD Host** (`P0=SWCLK`, `P1=SWDIO`) to interrogate external ARM targets! Here `OUT P1` drives the 8-bit SWD request, `RELEASE P1` yields SWDIO during turnaround, `IN P1` reads `3`-bit ACK + `32`-bit word + parity into `rx` and checks `PARRD`:

![Bit-Banged SWD Host Waveform (`swd_read1_ack1_corrupt0`)](docs/images/wave_swd_host.png)

* **Full host-side SWD transaction:** `Host OE1` holds `SWDIO` high while **`tx [hex]`** shifts out the 8-bit `Read` request (`883..891 µs`), **`Host OE1` drops to `0`** at `891.1 µs` for 1 turnaround + 3-bit **`OK` ACK (`001`)**, **`DMEM wr`** stores ACK (`0x2000`), **`rx [hex]`** shifts both 16-bit halves of the 32-bit target word (`893..926 µs`) storing words `1` & `2` + hardware `PARRD` parity check into DMEM! (`make view CASE=swd_read1_ack1_corrupt0`)

---

### 6.7 Example 7: Classical CAN TX (`bit_engine`) & RX Monitor (`stream_rx`)

CAN requires **non-destructive bitwise arbitration**, **NRZ stuffing after 5 identical bits of either polarity**, **SJW resynchronization**, and **15-bit normal CRC (`0x4599`)**. Notice how **two different Tier-2 hardware mechanisms** handle the two roles cleanly:

```mermaid
flowchart LR
    subgraph TX_ROLE["CAN TX (Software-Driven Tier 2: bit_engine)"]
        T1["ARM 0 + CRCINIT\nConfigure SJW, Stuff=5 both polarities"] --> T2["CELL R0\nWait for Sample Point\nCheck MISMATCH (Arbitration!)"]
        T2 -->|"MISMATCH=1"| LOST["DISARM + SIGNAL 1\nLost Arbitration / No ACK"]
        T2 -->|"MISMATCH=0"| T3["CRCBIT R0\nUpdate 15-bit CAN CRC"]
        T3 --> T4{"BR STUFF ?"}
        T4 -- No --> T5["SHR R0 -> next CELL"]
        T4 -- Yes --> T6["Invert R0[0] -> CELL R3\nSend Stuff Bit (Skip CRCBIT!)"]
        T6 --> T5
    end

    subgraph RX_ROLE["CAN RX Monitor (Autonomous Tier 2: stream_rx)"]
        R1["START RX, 0"] --> R2["Trigger on Falling SOF\nDestuff 5-run opposite bits\nVerify CRC-15 Residue == 0\nPack packet words to DMEM"]
        R2 --> R3["JOIN\nHalt cleanly when packet finishes"]
    end
    classDef blue fill:#dbeafe,stroke:#2563eb,color:#172554,stroke-width:1.5px
    classDef green fill:#dcfce7,stroke:#16a34a,color:#14532d,stroke-width:1.5px
    classDef yellow fill:#fef3c7,stroke:#d97706,color:#78350f,stroke-width:1.5px
    classDef purple fill:#f3e8ff,stroke:#9333ea,color:#581c87,stroke-width:1.5px
    classDef rose fill:#ffe4e6,stroke:#e11d48,color:#881337,stroke-width:1.5px
    classDef amber fill:#ffedd5,stroke:#ea580c,color:#7c2d12,stroke-width:1.5px
    class T1,T2,T3,T5,R1,R2,R3 blue
    class T4 yellow
    class T6 amber
    class LOST rose
```

#### Profile Bank 0 Settings (CAN `period = 120`, sample at `80%` = `96`)
- `PROF_MASK` (`CSR 32`) = `0x0001` (`P0` TX; enable `CSR 6 = 0x0001` open-drain for real dominant=0 / recessive=High-Z bus arbitration)
- `PROF_PINS` (`CSR 33`) = `0x0010` (`TX=P0`, `RX=P1`)
- `PROF_PERIOD` (`CSR 36`) = `120` · `PROF_SAMPLE` (`CSR 37`) = `96` · `PROF_CORRECT` (`CSR 38`) = SJW (`4`)
- `PROF_STUFF` (`CSR 43`) = `0x0105` (stuff after `5` identical bits, bit `8 = 1` = **both** `0` and `1` runs)
- `PROF_CRC` (`CSR 44`) = `15` (15-bit normal left-shift) · `PROF_POLY_LO` (`CSR 45`) = `0x4599`

#### Firmware Snippet ([firmware/can.py](file:///Users/aritramanna/Downloads/jane_protocol_asic/firmware/can.py))
```text
; --- CAN TX Loop (transmit 16-bit chunk loaded in R0, R4 holds 1) ---
        LDI R4, 1
        ARM 0              ; Arm bit_engine on Profile 0
        CRCINIT            ; Load CRC seed
        LDI R0, 0xAA       ; Load first 16 bits of frame (low/high via LHI)
        LHI R0, 0x2A
        LDI R2, 16         ; 16 bits in chunk
send0:
        CELL R0            ; Drive R0[0], stall until sample_at=96, check rx_bit
        BR MISMATCH, lost  ; Lost CAN arbitration! Exit cleanly without corrupting bus
        CRCBIT R0          ; Fold R0[0] into hardware 15-bit CAN CRC
        BR STUFF, stuff0   ; Does run_length == 5?
next0:
        SHR R0             ; Next bit into R0[0]
        DJNZ R2, send0
        BR ALWAYS, crc_out ; Repeat for all chunks, then shift out CSR 16 (CRC-15) MSB-first
stuff0:
        MOV R3, R0
        XOR R3, R4         ; Complement bit for stuff bit
        CELL R3            ; Drive stuff bit (does NOT call CRCBIT!)
        BR MISMATCH, lost  ; Arbitration/bus error on stuff bit!
        BR ALWAYS, next0

; --- After sending 15 CRC bits, check ACK slot (recessive R4=1 driven, peer pulls 0) ---
        CELL R4            ; CRC delimiter (recessive 1)
        CELL R4            ; ACK slot (drive recessive 1)
        SAMPLE R1          ; R1 = 0 means an active peer acknowledged!
        ST R1, R7, 0       ; Save ACK result to DMEM[0]

; --- Passive CAN RX Monitor is just 3 instructions ---
        START RX, 0        ; Hardware destuffs, computes CRC-15, stores frame to DMEM
        JOIN               ; Waits until entire frame + CRC finishes
        HALT
```

![Classical CAN TX Waveform (`can_tx_2_none`)](docs/images/wave_can_tx.png)

* **CAN TX (`bit_engine`) in action:** Every time `run_length` hits **`5`**, **`stuff_due`** pulses red (`491 µs`, `506 µs`, `525 µs`), software injects an inverted stuff bit via `CELL R3` without calling `CRCBIT`, **`CRC-15 [hex]`** settles on **`0x10b1`** (`537 µs`), and during the ACK slot (`~568 µs`, **`CAN_TX=1`**, peer pulls **`CAN_RX=0`**) **`mismatch`** pulses cleanly so `SAMPLE R1` records valid ACK! (`make view CASE=can_tx_2_none`)

![Classical CAN RX Monitor Waveform (`can_rx_2_none`)](docs/images/wave_can_rx.png)

* **CAN RX (`stream_rx`) in action:** `rx_state` locks on falling SOF (`2 = RX_RECEIVE`), `bit_index` increments cleanly until **`destuff`** pulses (`119 µs`, `135 µs`, `155 µs`) freeze `bit_index` while stripping stuff bits, **`DMEM wr`** flushes every 16 decoded bits (`0aaa -> f802 -> 3427`), and `rx_done` confirms CRC-15 residue == `0`! (`make view CASE=can_rx_2_none`)

---

### 6.8 Example 8: Low-Speed USB IN-Token & Scheduled NAK Reply (Two Profiles)

Low-Speed USB uses NRZI (`coding=1`), differential `D+/D-` on `P0/P1`, transceiver `OE` on `P2` (`mask=0x07`), **6 consecutive 1s zero-insertion stuffing**, delimiter lock (`0x80` SYNC), `CRC-5` check, `SE0+J` EOP validation, AND strict inter-packet response turn-around timing (`PROF_LAUNCH = 160` cycles since peer EOP). Having `NUM_PROFILES = 2` (`CSR 32..63` + `CSR 64..95`) lets firmware **pre-stage both RX and TX profiles simultaneously**!

#### Profile Allocation (`firmware/streams.py`)
- **Profile 0 (`CSR 32..63` = `RX` Token Receiver):**
  - `code = 5` (`coding=1` NRZI + differential `bit2=1`), `period = 40`, `sample = 20`, `correct = 1`, `stuff = 6` (`bit8=0`: ones only!)
  - `trigger = 1` (falling edge on `D+`), `delimiter = 0x80`, `prefix = 8` (lock on 8-bit SYNC byte), `size = 24` (`PID + ADDR[6:0] + ENDP[3:0] + CRC5`), `skip = 8` (skip PID for CRC5)
  - `crc = 69` (`width=5`, `reflected=bit6=1`), `poly = 0x0014`, `seed = 31`, `xor = 31`, `residue = 0x0006`, `check = 1`, `tail = 1` (`SE0+J` verify)
- **Profile 1 (`CSR 64..95` = `TX` NAK Responder):**
  - Identical `code=5, period=40, stuff=6`; `mask = 0x07` (`P0,P1,P2`); `tail_a = 0x04` (`SE0` w/ `P2` OE high) for `a_time = 80`; `tail_b = 0x05` (`J` w/ `P2` OE high) for `b_time = 40`
  - `base = 4` (`DMEM[4]` contains `[0x80 SYNC, 0x5A NAK PID]`), `size = 16`, `launch = 160` (`160` cycles after `since_eop`!).

#### Firmware ([firmware/streams.py:89-99](file:///Users/aritramanna/Downloads/jane_protocol_asic/firmware/streams.py#L89-L99))
```text
        START RX, 0        ; Hardware waits for USB SYNC (0x80), destuffs, checks CRC-5 & EOP!
        JOIN               ; Stall CPU cleanly until EOP finishes (since_eop starts counting at 0)
        BR ERROR, stop     ; Abort immediately on bad CRC-5, stuff violation, or malformed EOP!
        LD R0, R7, 0       ; Load received PID+ADDR word from DMEM[0]
        LD R1, R7, 5       ; Load expected Device=127 / ENDP=3 / IN-PID template word 0 from DMEM[5]
        CMP R0, R1
        BR NZ, stop        ; Not our device/endpoint or wrong PID -> stay silent
        LD R0, R7, 1       ; Load remaining token bits from DMEM[1]
        LD R1, R7, 6       ; Compare against expected template word 1 in DMEM[6]
        CMP R0, R1
        BR NZ, stop
        START TX, 1        ; Valid IN token! Launch Profile 1 NAK reply precisely at launch=160 cycles
        JOIN               ; Wait for TX NAK + SE0 + J EOP completion
stop:
        HALT
```

![USB IN Token + Scheduled NAK Waveform (`usb_token_none`)](docs/images/wave_usb_in_nak.png)

* **Complete autonomous USB turnaround:** **`RX role = 1` (`Profile 0`)** receives differential `USB D+`/`D-` NRZI bits, asserts **`SYNC Lock (0x80)`** at `274.5 µs`, validates CRC-5, transitions `rx_state` through **`3` (`RX_END_ZERO SE0`) → `4` (`RX_END_J`) → `0`**, and resets **`since_eop` = `0`** (`292.8 µs`) while pulsing `stream_done`. CPU validates `DEV=127 / ENDP=3` in ~15 cycles and fires `START TX, 1` (**`RX role` drops `0`, `tx_state = 1 TX_PRIME`**), holding output disabled until `since_eop + 2 == 160`, then driving **`TX_OE (P2)` high**, shifting out `[0x80, 0x5A NAK]` + **`3` (`TX_TAIL_A SE0`) → `4` (`TX_TAIL_B J`)**! (`make view CASE=usb_token_none`)

---

### 6.9 Example 9: 10BASE-T Manchester Ethernet TX & RX (`stream_tx` / `stream_rx`)

10BASE-T Ethernet transmits a 7-byte `0x55` preamble + `0xD5` SFD + Ethernet II header + payload + 32-bit CRC FCS (`0xEDB88320`, `residue = 0xDEBB20E3`) using **Manchester encoding (`coding = 2`, `period = 6` core clocks/bit = `3` clocks/half-cell)** at `10 Mbps` on a `60 MHz` demo clock (`~8.33 Mbps` scaled at `50 MHz`, keeping exact `period = 6` timing!).

#### Profile Setup (`firmware/streams.py:114-126`)
- **TX (`ethereum_tx_60`):** `code=2`, `period=6`, `mask=1`, `skip=64` (start CRC-32 right after the 64-bit `0x55*7 + 0xD5` SFD), `crc = 96` (`width=32, reflected=1`), `poly=0xEDB88320`, `seed=0xFFFFFFFF`, `xor=0xFFFFFFFF`, `check=1`.
- **RX (`ethernet_rx_60_none`):** Same `code/period/CRC`, plus `pins = 0x200` (`RX=P0`, external `RX_DV = P2`), `correct = 1` (±1 clock Manchester midpoint resync), `trigger = 2` (high on `P2 RX_DV`), `delimiter = 0xD5`, `prefix = 8`, `residue = 0xDEBB20E3`.

![10BASE-T Ethernet Manchester TX Waveform (`ethernet_tx_60`)](docs/images/wave_eth_tx.png)

* **Ethernet TX SFD Boundary Zoom (`bit_index 46..79`):** Watch **`bit_phase`** cycle `0..5` per bit while **`ETH_TX (P0)`** toggles at Manchester mid-bit transitions (`0x55` alternating bits up to `index 55`, then `0xD5` ending with two consecutive `1`s at `index 62–63`), and right at **`bit_index == 64`**, **`CRC-32 [hex]`** leaves `0xffffffff` and begins folding the Ethernet MAC header! (`make view CASE=ethernet_tx_60`)

![10BASE-T Ethernet Manchester RX Waveform (`ethernet_rx_60_none`)](docs/images/wave_eth_rx.png)

* **Ethernet RX (`stream_rx`):** `RX_DV (P2)` transitions high triggering `rx_state: 0 -> 1 -> 2` (`RX_RECEIVE`); once **`0xD5`** is matched (`~146.7 µs`), **`SFD Lock (0xD5)`** goes high, `bit_index` and **`CRC-32 [hex]`** start advancing, and **`DMEM wr`** flushes every 16 decoded payload bits (`ram_word = 0xffff ...`) into Packet SRAM! (`make view CASE=ethernet_rx_60_none`)

---

### 6.10 Example 10: Cross-Page Calling, Hardware SWD Target & Trace Capture

#### Cross-Page Subroutine Call (`CSR 25 = CSR_NEXT_PAGE`)
Because `PC` is `8`-bit (`256` instructions per page) across `4` IMEM code pages (`1,024` words total), same-page branches/`DJNZ` stay inside the current `code_page`, while cross-page calls prime `CSR_NEXT_PAGE` (`25`):

```text
; Page 0 @ 0x05: Call helper living on Page 2 @ 0x20 using hardware return stack
        LDI R6, 2          ; Target code page = 2
        CSRW R6, 25        ; Latch next_page = 2
        CALL 0x20          ; Pushes {code_page=0, pc=0x08} to 16-entry ret_stack; sets code_page=2, pc=0x20
        HALT               ; Execution resumes here on Page 0 @ 0x08 after RET!

; Page 2 @ 0x20: Subroutine
        ADDI R1, 42
        RET                ; Pops {0, 0x08} from ret_stack -> restores code_page=0 AND next_page=0 in 1 cycle!
```

#### Hardware SWD Target Single-Step Across `CALL` / `RET` & Trace Capture
1. Host debugger selects SWD mode (**`UI4 = 1`**), sends 56+ ones (`SWD_LINE_RESET`), and verifies `DPIDR = 0x5052_4F31`.
2. Writes `ENTRY = 10` (`AP TAR = 0x000C`), resets CPU halted at `entry_pc` (`CTRL = 3`), and optionally enables **Trace Recording** (`CSR 28` = `0x0013` for clear + wrap + enable, capturing full `{ts, pc, samples}` automatically).
3. Writes `STEP = 1` (`0x0014`) repeatedly over `SWCLK (UI3)` / `SWDIO (P7)` to single-step instruction by instruction — even across `CALL` (`sp: 0 -> 1`) and `RET` (`sp: 1 -> 0`), then reads captured waveform events via `CSR 30/31`.

![SWD Target Single-Step Waveform (`debug_step_call_ret`)](docs/images/wave_debug_swd.png)

* **Live Single-Step & Stack Check:** With `UI4 SWD = 1`, each `SWDIO (P7)` command packet hands the bus to `Target OE` for its `ACK` + posted `RDBUFF` phases (`520 µs..675 µs`), triggering a **1-cycle `running` needle** that retires `pc = 0x0b` (`CALL add_two` → pushes return address, **`stack sp: 0 -> 1`**, `pc <= 0x0f`), steps `pc = 0x0f -> 0x10`, and retires `RET` (`stack sp: 1 -> 0`, `pc <= 0x0c`), pausing cleanly after every instruction (`paused = 1`). (`make view CASE=debug_step_call_ret`)

#### Hardware Trace Buffer (`512×32`) Timestamp Saturation & `CSR 28–31` Readback (`trace_ts_sat_mode`)
Each trace entry packs **`{trace_ts[15:0], pc[7:0], samples[7:0]}`** into the dedicated `RM_IHPSG13_1P_512x32_c2_bm_bist` SRAM (`CSR 28[7]` `trace_ts_sat = 1` clamps at `0xFFFF` instead of wrapping).

![Trace Buffer Timestamp Saturation and Readback Waveform (`trace_ts_sat_mode`)](docs/images/wave_trace_ts.png)

* **Timestamp Clamp & Single-Cycle Halfword Readback:** With `CSR28[7] sat = 1`, **`trace_ts`** clamps at **`ffff`** (`1178.59 µs`) and **`trace_ts_ovf`** latches `1`; a **`trace_write`** pulse commits the record (`trace_ptr: 1 → 2`); after **`trace_en`** drops, setting **`CSR30 addr = 2`** fetches **`trace_data = ffff0c03`** (`TS=0xFFFF, PC=0x0C, samples=0x03`) and reads the low halfword **`0c03`** on **`host_read`**, then **`CSR30 addr = 3`** reads the saturated 16-bit timestamp **`ffff`**. (`make view CASE=trace_ts_sat_mode`)

---

## 7. Waveform Generation & Interactive Surfer Inspection

The [Makefile](file:///Users/aritramanna/Downloads/jane_protocol_asic/Makefile) and UVM testbench ([tb/tb_top.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/tb/tb_top.sv), [tb/uvm/sequences/vector_sequence.sv](file:///Users/aritramanna/Downloads/jane_protocol_asic/tb/uvm/sequences/vector_sequence.sv)) include dedicated non-intrusive waveform targets compiled in an isolated object directory (`build/obj_wave/`) so standard `make test` regression and coverage runs remain unmodified.

| Command | Purpose | Output |
|---|---|---|
| `make wave-compile` | Compiles Verilator + UVM with `--trace --trace-structs -DWAVE_TRACE` (single-bit pad/host probes enabled) | `build/obj_wave/Vtb_top` |
| `make wave CASE=<name>` | Runs a **single** UVM test case (`+CASE=<name> +WAVE=...`) and dumps its VCD cleanly in `< 0.5 s` | `build/waves/<name>.vcd` |
| `make waves` | Generates all 14 showcase protocol & debug VCDs (`WAVE_CASES`) | `build/waves/*.vcd` |
| `make view CASE=<name>` | Opens **Surfer** (`surfer -s tb/surfer/<name>.surf.ron ...`) pre-zoomed with labeled signals, colors, and radices | Interactive Surfer GUI |

All 14 curated Surfer configurations live in [tb/surfer/](file:///Users/aritramanna/Downloads/jane_protocol_asic/tb/surfer/):
- `host_readback.surf.ron`, `uart_tx_521_a6.surf.ron`, `uart_rx_521_stop1.surf.ron`, `spi_mode0_a5.surf.ron`
- `i2c_150_read1_stretch90_nack0.surf.ron`, `jtag_dr_8.surf.ron`, `ps2_1800_badparity0_stop1.surf.ron`, `swd_read1_ack1_corrupt0.surf.ron`
- `can_tx_2_none.surf.ron`, `can_rx_2_none.surf.ron`, `usb_token_none.surf.ron`
- `ethernet_tx_60.surf.ron`, `ethernet_rx_60_none.surf.ron`, `debug_step_call_ret.surf.ron`

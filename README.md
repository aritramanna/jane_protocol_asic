# Programmable protocol ASIC

SystemVerilog implementation of the [microarchitecture proposal](Jane_Street_Protocol_ASIC.md). The same RTL executes every protocol image. The testbench writes instructions, packet data and profile registers through the serial loader. Tests compare output levels, output enables, status and captured data against independently constructed protocol vectors.

## Run the UVM regression

From this directory, with Verilator, GNU Make, a C++20 compiler and Python 3.9+ on PATH, run

```sh
make test
```

The default UVM source path points to the adjacent Accellera installation. To use another installation, set `UVM_SRC` to the directory containing `uvm_pkg.sv`. Run `make lint` for strict standalone RTL lint. Use `PROTOCOL_SEED=42 make test` for the second reproducible stimulus set. A new seed changes data, clock stretches and packet sizes. The number of cases varies because a CAN stuffing-error test needs a frame with a stuff bit.

| Recorded run | Passing cases | Scoreboard comparisons | Mismatches | UVM errors / fatals |
|---|---:|---:|---:|---:|
| [Seed 2027](build/results.log) | 253 | 2,323,705 | 0 | 0 / 0 |
| [Seed 42](build/seed42.log) | 254 | 2,301,602 | 0 | 0 / 0 |

Verilator 5.052 and Accellera UVM 2020.3.2 ran these tests at an approximately 60 MHz simulated clock. The two UVM warnings per run relate to the no-DPI configuration and disabled regex-based component naming checks. The simulator also reports a host stack-size warning. The regression requires all cases in order, zero mismatches and zero UVM errors and fatals. The comparison count includes checked pin cycles, host reads, SWD acknowledgement checks and expected read words. Counts include repeated directed cases across seeds.

## Hardware map

| Source | Purpose |
|---|---|
| [protocol_asic.sv](rtl/protocol_asic.sv) | Tiny Tapeout ports, reset, profiles, CSRs and memory ownership |
| [host_port.sv](rtl/host_port.sv) | Mode 0 host interface with full-frame commit and read snapshots |
| [swd_target.sv](rtl/swd_target.sv) | Oversampled SWD target, turnaround, parity, posted reads and error handling |
| [debug_control.sv](rtl/debug_control.sv) | Memory-mapped halfword access, CPU control and observation |
| [reset_controller.sv](rtl/reset_controller.sv) | External reset synchronization, software clear pulses and reset history |
| [word_ram.sv](rtl/word_ram.sv) | One synchronous memory definition, instantiated for instructions and packet data |
| [sequencer.sv](rtl/sequencer.sv) | 16-bit instructions, ALU, GPIO, shifts, parity, deadlines and watchdog |
| [pin_bank.sv](rtl/pin_bank.sv) | Synchronizers, edge flags, ownership and open-drain logic |
| [bit_engine.sv](rtl/bit_engine.sv) | Timed cells, readback comparison, phase adjustment and run tracking |
| [stream_tx.sv](rtl/stream_tx.sv) | RAM serialization, CRC generation, stuffing, coding and tail symbols |
| [stream_rx.sv](rtl/stream_rx.sv) | Sampling, phase tracking, delimiter search, destuffing, CRC check and RAM packing |
| [asic_pkg.sv](rtl/asic_pkg.sv) | Shared profile type and bit-serial CRC function |

Each RTL module has its own file. The package is compiled first. Both memories have 256 words of 16 bits. Use [the assembler](firmware/assembler.py) and the listings in [build/firmware.txt](build/firmware.txt) for exact encodings. Each assembly source string contains one instruction or label. CSRW uses register then address. LD and ST use register, base register and unsigned word offset. ST R0,R7,0 stores R0 at word zero when R7 is zero. Initialize all used memory before running. The host can reset state and start a different program without changing the RTL.

### SPI programming interface

Hold UI4 low. Use pins UI0, UI1 and UI2 for SCLK, MOSI and active-low CS. UO0 returns MISO, UO1 indicates a message or fault and UO2 indicates execution. Drive MSB first, with at least five core clocks per SCLK half-period and a corresponding idle interval between frames. Transfer 32 bits per CS assertion. Bits 31, 25:24, 23:16 and 15:0 hold read enable, space, address and data. Set reserved bits to zero. Spaces 0, 1, 2 and 3 select instruction RAM, packet RAM, CSRs and run control. Write control bit 0 to run or clear it to stop. While running, read status or stop first. Program memory and profiles while halted.

CSR addresses below are decimal. Status bits 0–5 represent running, bit mode armed, stream done, stream error, CPU fault and late AT. Fault codes 1–5 represent invalid instruction, resource conflict, packet RAM access, cell timing and watchdog. The watchdog counts consecutive stalled clocks on one instruction. A zero setting disables it.

| CSR | Contents |
|---|---|
| 0–3 | Entry PC, status, fault or halt PC, cause |
| 4–8 | Watchdog low and high, open-drain mask, MSB-first flag, event mask |
| 9–15 | Rising and falling flags, message, age, spare UI inputs, receive byte count, last sampled bit |
| 16–23 | CRC low and high, run length, phase, stream flags, two RX words, elapsed clocks since EOP |
| 32–159 | Four 32-word profiles. See [the profile builder](firmware/vectors.py) for field offsets. |

Profile word 0 is the output mask. Word 1 selects TX in bits 2:0, RX in 6:4 and receive-valid in 10:8. Word 2 selects NRZ, NRZI or Manchester as 0, 1 or 2. Set bit 2 for a complementary pair with the adjacent pin (pin XOR 1). Additional enabled TX pins drive high during the data phase. Word 3 bit 0 selects MSB-first packing. Words 4–6 select period, sample clock and correction. Word 11 sets the stuffing threshold in bits 7:0 and selects equal-bit runs with bit 8. Word 12 holds CRC width and bit 6 selects reflected feedback. Word 19 bit 0 enables append/check. Word 24 selects immediate, falling edge or valid-high start. Word 25 bit 0 requests SE0/J checking. TX tail words contain literal pin levels and durations. Word 30 schedules a response relative to the detected end of SE0. Word 31 limits RX cells.

## SWD programming and debug

The target shares the SPI loader's memory paths. Select SWD with UI4 high, use UI3 as SWCLK and connect a bidirectional probe to UIO7. Keep the unused SPI CS high. Make the selection with both clocks idle and the probe released. Allow at least five core clocks for the mode switch. P7 is reserved for SWDIO while SWD is selected; P0–P6 remain available to protocol firmware. UI4 low gives firmware all eight pins. The `debug_p7_swd_mux` regression verifies P7 ownership in both modes and confirms P0 remains available.

**Transport scope.** This is a custom single-drop SWD target with a lightweight debug access port. Use a host that can issue raw SWD transfers. It implements a fixed halfword window and a custom ID. Standard CoreSight discovery, banked AP selection, auto-increment, power-up negotiation and debugger plug-and-play support are outside this implementation. The packet shape follows [Arm's SWD interface description, figure 6](https://developer.arm.com/-/media/Arm%20Developer%20Community/PDF/Low_Pin-Count_Debug_Interfaces_for_Multi-device_Systems.pdf).

- Begin with at least 50 high SWDIO clocks and two low idle clocks. The testbench uses 56 high and three low. A line reset clears transport state and preserves the CPU and SRAM. Start with SWCLK at 1 MHz. The regression uses six core clocks per half-period.
- Send start, APnDP, RnW, A2, A3, even parity over the four fields, stop and park. Use one turnaround clock and sample the three ACK bits LSB first. OK=1, WAIT=2 and FAULT=4. A malformed request gets no ACK. WAIT and FAULT have no data phase. Retry WAIT after the conflicting access ends.
- Transfer 32 bits LSB first and even parity. Writes commit only after valid parity. Set the upper 16 bits to zero on AP writes. A parity error or nonzero upper half sets sticky error and prevents the write. Read DP CTRL/STAT bit 5 and clear it by writing 4 to DP ABORT.
- DP offsets 0, 4, 8 and 12 provide ID/ABORT, status, fixed SELECT=0 and RDBUFF. ID reads as `0x50524F31`. AP offsets 0, 4 and 12 provide a fixed size indicator of 1, target address (TAR) and data (DRW). For each write, issue AP TAR then AP DRW. For a read, issue AP TAR, AP DRW read, then DP RDBUFF read. AP reads return the previous posted value. The [executable debug sequences](firmware/debug.py) and [wire-level driver](tb/bus_if.sv) implement this order.

### DAP byte addresses

| Address | Register or window | Access and semantics |
|---|---|---|
| `0x0000` | CPU_CTRL | Bit 0 CPUWAIT, bit 1 self-clearing CPUCLR. Readback shows the effective wait state. |
| `0x0004` | CPU_STATUS | Bits 0–7 are running, halted, waiting, fault, engine busy, suspended, stepping and stream error. |
| `0x0008` | CPU_PC | Current word index. At a step stop it is the next instruction. At HALT or fault it is the stopped PC. |
| `0x000C` | CPU_ENTRY | Read/write while halted. Eight-bit instruction word index. |
| `0x0010` | CPU_FAULT | Low byte cause, high byte fault PC. Write 1 to clear. Fresh execution and CPUCLR also clear faults. |
| `0x0014` | CPU_STEP | Write 1 while halted to execute one instruction. |
| `0x0020` | SW_RESET_REQ | Write a bit mask to pulse one or more clear signals for one core clock. |
| `0x0028` | ENGINE_STATE | Bits 0–2 show running, bit engine armed and stream busy. |
| `0x002C` | RESET_CAUSE | Sticky source bits. Write ones to clear selected bits. |
| `0x0030` | SYSTEM_RESET | Write 1 to clear functional state, entry and profiles. Keeps SWD and both memories available. |
| `0x0100 + 4*n` | R0–R7 | Read-only live snapshot of register n. Suspend first for a coherent multi-register dump. |
| `0x1000 + 2*n` | Instruction SRAM | 256 halfwords, halted access only. |
| `0x2000 + 2*n` | Packet SRAM | 256 halfwords, halted access with no stream owner. |
| `0x3000 + 2*n` | Existing CSRs | Word indices 0–159, including four profile banks. Access while halted with both engines idle. |

**Boot and step.** Reset starts with CPUWAIT asserted. Write 3 to CPU_CTRL to clear and hold. Load the assembled halfwords, read them back, program the profiles and set CPU_ENTRY. Assemble with `assemble(lines, base=entry)` so absolute branches relocate correctly. Write 0 to run, 1 to pause or 2 to clear and restart. HALT and fault return to wait. A release from a paused context resumes the saved PC and register state. A release after HALT starts a fresh invocation. The SPI run command also starts a fresh invocation.

For one instruction write 1 to CPU_STEP, poll until CPU_STATUS.running and stepping are both clear, then inspect PC and R0–R7. The engine counts retirement, including any stalls. A step into WAIT or JOIN needs the corresponding event, completion or watchdog timeout. To recover, request pause or CPUCLR. Pause preserves output levels and freezes phase, while input synchronization remains live. Pausing on a live bus can violate its timing.

**Reset scope.** SW_RESET_REQ and RESET_CAUSE use bits 0–4 for CPU, bit engine, TX, RX and GPIO. RESET_CAUSE also uses bit 6 for functional system reset and bit 7 for external reset or deselection. CPU reset clears the sequencer and dependent engines, releases protocol pins and preserves configuration and memories. GPIO reset also aborts active clients to release their pins. Clearing an active stream records done plus error so JOIN exits. Clearing an armed bit engine during CELL raises fault 4. A partial RX packet may already have written words. Discard its data after an abort. External reset or deselection resets the debug link too. Reload both SRAMs after power loss.

## Area comparison

The four 32-word profiles retain their addresses. Reserved fields read zero, with unused storage removed by constant masks in [asic_pkg.sv](rtl/asic_pkg.sv). SWD reuses the SRAM ports, reads the existing registers and shares one shift register between reads and writes. The design uses synchronous enables for pausing and reset pulses for recovery.

| Metric | Original | With debug and reset |
|---|---:|---:|
| Generic cell count including two memory objects | 24,288 | 28,633 |
| Mapped cell count including two memory objects | 19,715 | 18,845 |
| Mapped flip-flops | 2,873 | 2,465 |
| Standard-cell area | 308,979 µm² | 288,700 µm² |

Mapped logic area fell **6.56%**. Generic gate counts increase because they weight simple gates equally with storage. This comparison uses the public SG13G2 typical Liberty file as a proxy for CMOS5L. Both memories remain unpriced memory objects. Macro area, halos, pads, clock tree, timing buffers and routing are excluded. The comparison does not establish tile fit or 60 MHz timing closure. [Synthesis results, hashes and cell breakdown](build/area.txt) · [IHP Liberty source](https://raw.githubusercontent.com/IHP-GmbH/IHP-Open-PDK/main/ihp-sg13g2/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_typ_1p20V_25C.lib)

To reproduce the mapped comparison, run the following from the project directory with Yosys 0.72 including Slang and the linked library saved as `std.lib`. For the generic count, replace the final three commands with `abc -g simple` and `stat`.

```sh
yosys -p 'read_slang -j 1 --top protocol_asic rtl/*.sv; hierarchy -top protocol_asic; proc; opt; memory -nomap; opt; techmap; opt; dfflibmap -liberty std.lib; abc -liberty std.lib; stat -liberty std.lib'
```

## Verification scope

[The UVM environment](tb/protocol_test_pkg.sv) contains a sequence, sequencer, driver, scoreboard, environment and test. The driver uses [the host and pin BFM](tb/bus_if.sv). [The top](tb/tb_top.sv) independently asserts pin release, open-drain safety and exclusive resource ownership. [The generator](firmware/regression.py) emits firmware listings, a case manifest and run-length encoded stimulus. Each pins row carries a duration, external levels, expected output and comparison mask. The packed observation is running, event, eight output enables and eight driven data bits. Some receive and error tests check only pin ownership during variable-latency portions and use readback to verify the result.

| Interface | Exercised in simulation |
|---|---|
| UART | 8N1 TX at six bit periods, RX baud offset and stop-bit error |
| SPI | Controller, modes 0–3 at 5 MHz, simultaneous MOSI and MISO, CS timing |
| I²C | Controller read and write at 100 and 400 kHz nominal, ACK, NACK, open-drain release, stretch and stuck SCL |
| JTAG | TAP reset, IR and DR paths, 1–16 bit scan examples, final-bit TMS and TDO readback |
| SWD firmware host | 32-bit reads and writes, request parity, WAIT and FAULT, turnaround and corrupted data parity |
| PS/2 | Device-to-host frames, variable device clock, bad parity, bad stop and missing clock |
| Classical CAN | Standard data frames, payloads 0–8 bytes, bit stuffing, CRC-15, arbitration loss, ACK sampling, early and late edge adjustment |
| Low-speed USB | 1.5 Mbit/s digital pair, payloads 0–8 bytes, NRZI, stuffing, CRC-5/16, EOP, scheduled NAK and rejection of invalid tokens |
| 10BASE-T | 10 Mbit/s digital Manchester TX/RX, preamble and SFD, CRC-32, short frames through the TX RAM limit, phase step, coding and FCS errors |
| SWD target and DAP | Line reset, posted reads, malformed headers, parity failure and recovery, WAIT/FAULT, SWD firmware upload through UART output, all eight registers, PC, CPUWAIT, CPUCLR, step, branch relocation, engine aborts and reset history |
| Shared controls | Partial serial writes, restart, reset during shift or packet, watchdog, invalid lengths, RAM conflicts and missed cell boundaries |

The firmware generators are in [slow_protocols.py](firmware/slow_protocols.py), [can.py](firmware/can.py), [streams.py](firmware/streams.py) and [control.py](firmware/control.py).

## Remaining engineering work

- This is a digital RTL prototype. The SRAMs use inferred behavioral arrays. Physical macro wrappers, constraints, synthesis, CDC review, placement, timing, power, GDS and precheck remain open.
- The current profile format implements a subset of the proposal. RX uses a programmed length, optional delimiter and bounded one-clock tracking. The stream path fetches directly from synchronous RAM with a receive packing register. The host loads one demonstration at a time.
- USB testing stops at packet and transaction examples. Enumeration, endpoint management and electrical signaling need further work. Ethernet assumes a qualified start, pre-sized receive buffer and an external analog interface. Link pulses, autonomous link management and continuous full-size frames are outside the tested implementation.
- CAN demonstrates arbitration release, timing, stuffing and checksum examples. Full error confinement, bus-off recovery, automatic retries and full arbitration-to-receive handoff remain open. The other buses exercise the roles in the table. The regression uses digital peer stimuli and selected faults. It does not establish protocol conformance, exhaustive functional coverage or hardware interoperability.


# A programmable I/O ASIC for the Jane Street competition

**Design proposal with implemented debug interface · 23 December 2026 · IHP CMOS5L · Tiny Tapeout 8×4**

Build one deterministic 16-bit processor with direct pin control and a programmable serial datapath. Demonstrate flexibility by loading different programs into **the same physical design**. Start with UART, all four SPI modes and I²C. Use JTAG, SWD and PS/2 to exercise clocking and bus ownership. Use Classical CAN, low-speed USB and 10BASE-T to test the limits of the timing and coding hardware.

The most important design decision is where to spend the six clocks available per Ethernet bit. Let hardware place the two Manchester half-bits and update the CRC. Let software decide the frame contents, response, timing policy and error handling. Expose the same shift, timing and checksum operations to slower protocols.

The rates below are design targets derived from cycle counts. The [RTL regression and area comparison](README.md) cover the implemented subset. Routed timing, full clock recovery margins and electrical interoperability still require measurement.

## 1. What the competition rewards

The supplied Jane Street announcement and FAQ give flexibility the highest priority. They name UART, SPI and I²C as starting points, low-speed USB and 10 Mbit/s Ethernet as stretch goals, and JTAG, SWD, PS/2 and CAN as additional ideas. Concurrent protocols and multiple roles earn extra credit. There is no required operating frequency or minimum number of protocols.

| Constraint from the supplied FAQ | Design consequence |
|---|---|
| IHP 130 nm CMOS5L, 8×4 tiles, approximately 1 mm² nominal | Use the specified flow early. The organizer's rough 32K-cell estimate is not a placement budget. |
| Eight inputs, eight outputs, eight bidirectional pins, clock and reset | Reserve dedicated host pins and put protocol signals on the bidirectional bank. |
| Demo board can supply 60 MHz | Target a single 16.667 ns clock. Use clock enables for slower time bases. |
| Digital pads only, estimated 10 ns round trip through pads and mux | Include external front ends in the test plan. Budget external delay separately from core timing. |
| Power lost on deselection | Reload volatile programs and profiles after selection. Reset with all bus drivers disabled. |
| Submission due January 18, 2027, 11:59 pm AoE | Prioritize a passing physical implementation and reproducible tests. The planned March shuttle depends on the foundry schedule. |

Use the [Tiny Tapeout IHP Verilog template](https://github.com/TinyTapeout/ttihp-verilog-template) with the main branch and 8×4 setting specified in the supplied brief. Keep the exact template and tool revisions with the submission.

## 2. Architecture choices

| Candidate | How timing works | Main benefit | Main cost |
|---|---|---|---|
| A. Two PIO-style engines | Each executes a small pin instruction every cycle from local storage | Independent UART TX/RX or two simultaneous buses | Duplicated state and instruction storage. A three-cycle Ethernet half-bit leaves very little room for decoding. |
| **B. One sequencer plus a serial datapath** | One instruction per clock for pin operations. A parallel bit timer and shifter sustain a stream while the sequencer handles events. | Reuses the expensive coding logic and makes long packets independent of branch latency | One high-speed stream at a time. Needs precise ownership and error rules. |
| C. Programmable transition table | Current state, pin events and timer flags index a table of actions and next states | Predictable reactions to simultaneous events | Table storage grows with the number of conditions. Packet handling still needs counters, shifting and CRC. |

**Choose B.** The principal alternative is A if simultaneous low-speed buses become the priority. Raspberry Pi's PIO provides a useful reference for deterministic pin access, shift registers and hardware loops. Here the distinctive feature is a programmable stream with explicit bit boundaries, plus an assembler that can report the timing of individual pin edges. [RP2040 datasheet, chapter 3](https://datasheets.raspberrypi.com/rp2040/rp2040-datasheet.pdf)

### Timing budget at 60 MHz

| Protocol and proposed role | Initial target | Clocks per bit | What sets the limit |
|---|---:|---:|---|
| UART TX or RX | 115,200 baud | 520.83 | Start detection and drift to stop bit |
| SPI controller, full duplex | 5 MHz | 12 | Six clocks per half-period, including return-path delay |
| I²C controller | 100 / 400 kHz | 600 / 150 nominal | Actual SCL rise, stretch and minimum high/low times |
| JTAG controller | 2.5 MHz | 24 | TDO return time and final TMS transition |
| SWD host | 1 MHz | 60 | Bidirectional turnaround and target data delay |
| PS/2 host receiver | 10–16.7 kHz external | ≈6,000–3,593 | Device-generated edges and host inhibit |
| Classical CAN, 11-bit IDs | 500 kbit/s | 120 | Propagation, resynchronization and arbitration |
| USB low-speed device | 1.5 Mbit/s | 40 | Bit stuffing, phase tracking and packet response deadline |
| 10BASE-T digital TX/RX | 10 Mbit/s | 6 | Three clocks per Manchester half-bit, phase ambiguity and analog interface |

These are separate loadable demonstrations. The first implementation schedules one protocol at a time. SPI can send and receive simultaneously within that protocol.

## 3. Microarchitecture and debug integration

```mermaid
flowchart TB
    %% =========================
    %% HOST AND DEBUG INTERFACES
    %% =========================
    subgraph HOST["HOST INTERFACES"]
        MCU["Host MCU"]
        DEBUG["SWD Debug Host"]
    end

    subgraph CTRL["HOST CONTROL AND DEBUG"]
        SPI["SPI Slave Interface<br/>Command · Address · 16-bit Data"]
        LOADER["Shared Loader<br/>IMEM / DMEM / CSR Access"]
        RUN["Run Control<br/>Start · Stop · Status"]
        CSR["CSR Bank<br/>Config · Status · 2×32 Profiles · Ext 24–31"]
        SWD["SWD Target<br/>Posted Read Buffer"]
        DAP["Halfword Access Port"]
        RESET["Synchronous Reset Controller"]
    end

    MCU <-->|SPI UI0–2| SPI
    SPI <--> LOADER
    LOADER <--> RUN
    LOADER <--> CSR

    DEBUG <-->|SWCLK UI3 / SWDIO P7| SWD
    SWD <--> DAP
    DAP <-->|UI4 selects SWD| LOADER
    DAP <-->|Pause · Step · PC · Registers| CPU
    DAP --> RESET

    %% =========================
    %% MEMORY SUBSYSTEM
    %% =========================
    subgraph MEM["MEMORY SUBSYSTEM (6 KB)"]
        IMEM[("Instruction SRAM<br/>1024 × 16<br/>4 code pages")]
        ARB["Packet RAM Arbiter<br/>CPU / Stream / Host"]
        DMEM[("Packet SRAM<br/>1024 × 16<br/>4 host data pages")]
        TRACE[("Trace SRAM<br/>512 × 32<br/>512 records")]
    end

    LOADER <-->|Halted paged access| IMEM
    LOADER <-->|Halted paged access| ARB
    ARB <--> DMEM
    LOADER -.->|Trace readback CSR 28–31| TRACE

    %% =========================
    %% SEQUENCER
    %% =========================
    subgraph CPU["16-BIT PROGRAMMABLE SEQUENCER (2-STAGE IF | EX)"]
        PC["Program Counter<br/>2-bit code_page + 8-bit PC"]
        FETCH["Instruction Fetch<br/>2-Stage IF | EX Pipeline<br/>ex_insn · ex_pc · ex_page"]
        DEC["Instruction Decoder<br/>16 primary opcodes"]
        REG["Register File<br/>16 × 16-bit GPRs (2R/1W)"]
        ALU["ALU<br/>ADD · SUB · Logic · Compare"]
        FLAGS["Condition Flags<br/>Zero · Carry · Parity · Late"]
        SHIFT["TX / RX Shift Registers<br/>16-bit each"]
        STACK["CALL / RET Stack<br/>16 × 10-bit entries"]
        TIMERS["Timing Unit<br/>Age Counter · Watchdog"]
        EVENT["Event Unit<br/>Sticky Edges · Trigger Mask"]
        GPIO_CTRL["GPIO Instruction Control<br/>+ Side-Set CSR 7[3:1]"]
    end

    PC --> FETCH
    FETCH --> DEC
    DEC <--> REG
    REG <--> ALU
    ALU --> FLAGS
    REG <--> SHIFT
    PC <--> STACK
    PC <--> TIMERS
    TIMERS <--> EVENT
    DEC --> GPIO_CTRL

    IMEM <-->|Instruction address / data| FETCH
    ARB <-->|CPU load / store| REG

    %% =========================
    %% SERIAL DATAPATH
    %% =========================
    subgraph STREAM["PROGRAMMABLE SERIAL DATAPATH"]
        PROFILE["Profile Configuration (2×32)<br/>Pin Mask · Period · CRC · Coding"]
        START["Stream / Bit Controller<br/>tx_slot / rx_slot / bit_slot<br/>START · JOIN · ARM / CELL"]
        PREFETCH["TX / RX Word Buffers<br/>16-bit shift assembly"]
        BITCOUNT["Bit Counter / Length Control"]
        STUFF["Bit Stuffing / Destuffing"]
        CRC["CRC Engine<br/>1–32 bit Poly · Seed · XOR"]
        ENCODER["Line Coding<br/>NRZ · NRZI · Manchester"]
        TIMER["Bit Timer<br/>Boundary · Sample Strobe"]
        PHASE["Phase Tracking<br/>RX Edge Timing / SJW Resync"]
        STREAM_STATUS["Stream / Bit Status<br/>Done · Error · Mismatch · Stuff Due"]
    end

    CSR -.-> PROFILE
    CPU <--> START
    START <--> PREFETCH
    PROFILE --> START
    PROFILE --> TIMER
    PREFETCH <--> BITCOUNT
    PREFETCH <--> STUFF
    STUFF <--> CRC
    CRC <--> ENCODER
    TIMER --> ENCODER
    PHASE --> TIMER
    ENCODER --> STREAM_STATUS
    BITCOUNT --> STREAM_STATUS
    STREAM_STATUS --> CPU

    ARB <-->|Exclusive stream RAM ownership| PREFETCH

    %% =========================
    %% GPIO AND PIN INTERFACE
    %% =========================
    subgraph GPIO["PIN INTERFACE"]
        OWN["Pin Ownership Arbiter<br/>GPIO / Side-Set / Stream<br/>owned_bit · owned_tx"]
        ODR["Open-Drain Control"]
        OUTREG["Registered Output Data"]
        OEREG["Registered Output Enable"]
        PINS["Eight Bidirectional Pins<br/>P0–P7 (P7 shared w/ SWDIO)"]
        SYNC["Two-Stage Input Synchronizers"]
        EDGE["Edge Detection<br/>Rising / Falling Flags"]
        SAMPLE["Continuous Input Samples"]
    end

    GPIO_CTRL --> OWN
    ENCODER --> OWN
    OWN --> ODR
    ODR --> OUTREG
    ODR --> OEREG
    OUTREG --> PINS
    OEREG --> PINS

    PINS --> SYNC
    SYNC --> EDGE
    SYNC --> SAMPLE

    EDGE --> EVENT
    SAMPLE --> CPU
    SAMPLE --> PHASE

    %% =========================
    %% TRACE
    %% =========================
    subgraph TRACE_CTRL["TRACE CAPTURE"]
        TRACE_CTRL_BLOCK["Trace Controller<br/>Mode · En · Wrap · Div · Sat · Ptr · Ovf"]
        TRACE_FORMAT["Record Formatter (32-bit)<br/>TS[15:0] + PC[7:0] + Samples[7:0]"]
    end

    CPU -->|PC · stall_out| TRACE_CTRL_BLOCK
    SAMPLE -->|samples != prev_samples| TRACE_CTRL_BLOCK
    TRACE_CTRL_BLOCK --> TRACE_FORMAT
    TRACE_FORMAT --> TRACE

    %% =========================
    %% RESET AND ABORT
    %% =========================
    RESET -->|Clear / halt| CPU
    RESET -->|Abort TX / RX / Bit| STREAM
    RESET -->|Release outputs| GPIO

    %% =========================
    %% STYLING
    %% =========================
    classDef control fill:#dbeafe,stroke:#2563eb,color:#172554
    classDef compute fill:#dcfce7,stroke:#16a34a,color:#14532d
    classDef stream fill:#cffafe,stroke:#0891b2,color:#164e63
    classDef memory fill:#fef3c7,stroke:#d97706,color:#78350f
    classDef io fill:#f3e8ff,stroke:#9333ea,color:#581c87
    classDef trace fill:#ffe4e6,stroke:#e11d48,color:#881337

    class SPI,LOADER,RUN,CSR,SWD,DAP,RESET control
    class PC,FETCH,DEC,REG,ALU,FLAGS,SHIFT,STACK,TIMERS,EVENT,GPIO_CTRL compute
    class IMEM,ARB,DMEM memory
    class PROFILE,START,PREFETCH,BITCOUNT,STUFF,CRC,ENCODER,TIMER,PHASE,STREAM_STATUS stream
    class OWN,ODR,OUTREG,OEREG,PINS,SYNC,EDGE,SAMPLE io
    class TRACE_CTRL_BLOCK,TRACE_FORMAT,TRACE trace
```

The sequencer drives individual pin transitions for timed loops. During a stream, the serial datapath takes ownership of its assigned pins and the packet SRAM until completion. Both paths observe the same synchronized inputs.

### Sequencer and memories

- **Instruction fetch.** A 2-bit `code_page` combined with an 8-bit `PC` addresses one synchronous `1024×16` SRAM (`RM_IHPSG13_1P_1024x16_c2_bm_bist`, organized as 4 × 256-word pages). Cross-page `BR`/`CALL` use a 2-bit `next_page` latch (`CSR 25`) so the active page never shifts mid-instruction; `RET` restores both `{code_page, return_pc}` from the 16-entry hardware return stack. A stalled instruction reissues its current address without repeating side effects.
- **Execution.** Sixteen 16-bit general-purpose registers (`R0–R15`), a small ALU, separate 16-bit TX and RX shift registers, carry/zero/parity flags, and a hardware breakpoint (`CSR 26`: `{brk_en, brk_page, brk_pc}`) with single-step/run release (`brk_skip`). Single-issue, in order, no cache or internal interrupts during timed loops. Outbound IRQ (`uo_out[1]`) reports `|message || |cause || |((rising|falling) & trig_mask)`.
- **Data.** A second `1024×16` single-port SRAM provides 2,048 bytes (`DMEM[0..1023]`). Firmware accesses all 1,024 words directly via 10-bit `ram_addr`; host SPI/SWD access uses `data_page` (`CSR 24[3:2]`). Stream TX/RX profiles accept a 10-bit `PROF_BASE` (`16'h03ff`). A stream exclusively owns packet RAM until completion.
- **Trace buffer.** A dedicated third `512×32` single-port SRAM (`trace_memory`, `RM_IHPSG13_1P_512x32_c2_bm_bist`) records full `{trace_ts[15:0], pc[7:0], samples[7:0]}` in a single cycle with zero port contention against IMEM or DMEM, configurable via `CSR 28–31` (enable, ring wrap vs. stop-on-full, trigger mode, prescaler `÷1/÷16/÷256/÷4096`, and rollover vs `0xFFFF` saturate).
- **Control.** A saturating 16-bit age counter, a separate programmable 24-bit watchdog, a programmable pin-change `trig_mask` (`CSR 27`), and a free-running bit-phase counter. The watchdog covers waits, missing edges, and streams; expiration aborts the operation, latches `fault_pc` and `cause`, disables drivers, and halts execution.
- **Fast observations.** Two synchronizer stages per asynchronous input. Edge detection follows the second stage. A sticky rising and falling flag per pin preserves a single event of each polarity. Repeated events can coalesce. The stream decoder uses the continuous synchronized sample sequence, independent of sticky flags.

The single-cycle branch path is a **timing hypothesis**. If it misses timing, insert a defined branch bubble, update the assembler cost model and regenerate every timed loop. Never quietly insert a variable-latency instruction fetch. The proposed macro geometry follows the [Tiny Tapeout CMOS5L SRAM example](https://github.com/TinyTapeout/ttihp-cmos5l-sram-example). Two-macro placement still needs a trial floorplan.

### Pins, loading and reset

| Tiny Tapeout port | Assignment |
|---|---|
| `ui_in[2:0]` in ascending pin order | Host SCLK, MOSI, active-low CS. Sample with the system clock. Start with 1 MHz mode 0. |
| `ui_in[3]`, `ui_in[4]` | SWCLK and active-high SWD select. Hold select low for SPI. |
| `ui_in[7:5]` | External qualifiers. Tie unused inputs to defined levels on the board. |
| `uo_out[0]`, `[1]`, `[2]`, `[3]` | Host MISO, event, running and debug pause. |
| `uio[7:0]` | Programmable pins P0–P7 in SPI mode. SWD mode assigns P7 to SWDIO and leaves P0–P6 for protocols. |

SPI host transactions consist of one command byte, one word address and one 16-bit value, most significant byte first. Use bit 7 of the command for read, bits 1:0 for IMEM, packet RAM, CSRs or run control. Return read data during the value clocks. Commit writes only after a full transaction. Abort partial words on CS deassertion. With a 1 MHz host clock there are 30 core cycles per half-period for synchronization and readback. Verify the actual path to MISO.

1. Assert `rst_n=0`. Deassert synchronously. Reset PC, flags, valid bits, output enables, timers and ownership. SRAM contents are unknown.
2. While halted, write the entire zero-padded program, data and profiles. Read back and compare. Zero is a safe halt instruction. Set entry PC, pin modes, timeout and run.
3. While running, the SPI loader permits status reads and stop only. The SWD path also permits register inspection and control. On stop, fault or reset, release all pins and invalidate partial stream results. Read completed buffers while halted. After power loss repeat the load.

A pin belongs to either GPIO or the stream. The launch instruction atomically transfers its configured mask to the stream. A conflicting GPIO write faults. At completion, release the stream mask and clear the corresponding GPIO enables before returning ownership. In open-drain mode a logical one releases the pin and a logical zero pulls it low. Enforce this at the final driver. Use pull-ups or a defined transceiver idle bias for released signals.

### Implemented debug target

The SWD target is dedicated RTL and can load an empty chip before the first instruction. The SWD host example later in this document runs as firmware and exercises the opposite role. The [debug interface and reset reference](README.md#swd-programming-and-debug) describes the implemented transport, byte addresses, CPUWAIT, CPUCLR, register inspection, step handshake and engine resets. Its register map takes precedence over the original design proposal. The implementation uses the existing RAM interfaces and reads the CPU register file directly.

The external reset asynchronously asserts and synchronously releases reset. Debug software can reset the functional blocks while keeping the SWD link alive. Single stepping holds the selected stream, bit phase and current GPIO levels between instructions. A timed WAIT, DELAY, CELL or JOIN can require multiple clocks. Check the stepping and running flags before issuing the next step. Use CPUCLR with CPUWAIT to release the pins and return to the entry address.

## 4. Implemented ISA (authoritative)

This section specifies the decoder in `rtl/sequencer.sv` and shared constants in `rtl/asic_pkg.sv`. All instructions are 16 bits; `insn[15:12]` is the opcode. Registers are 16 bits wide and addressed by four-bit indices (`R0`–`R15`). Fields below are shown from bit 15 down to bit 0. Encodings not assigned below are reserved; reserved bits must be zero. Illegal system sub-opcodes and invalid operands fault with `FAULT_ILLEGAL` (1).

| Hex | Low 12 bits | Mnemonic and effect |
|---|---|---|
| 0 | `fn4 arg8` | `HALT`, `NOP`, `MARK`, `CLR`, `SIGNAL`, `CALL`, `RET`. `MARK` clears age; `CLR` clears selected edge flags; `CALL` pushes `{code_page,pc+1}` and jumps through `next_page`; `RET` restores it. |
| 1 | `r4 imm8` | `LDI r,k`, zero-extends k. |
| 2 | `fn3 dst4 src4 1'b0` | `MOV, ADD, SUB, AND, OR, XOR, CMP, NOT`; destination is retained for CMP. |
| 3 | `r4 imm8` | `ADDI r,k`, signed 8-bit immediate. |
| 4 | `fn3 pin3 reg4 2'b00` | `LOW, HIGH, RELEASE, TOGGLE, PUT, GET, OUT, IN`. `PUT` uses register bit 0; `GET` samples pin into register bit 0; `OUT/IN` shift TX/RX. |
| 5 | `mode2 pin3 7'b0` | `WAIT LO,HI,RISE,FALL`; edge waits consume the selected pending event. |
| 6 | `n12` | `DELAY n`, legal range 1–4095. |
| 7 | `n12` | `AT n`, waits for age ≥ n and sets late when age > n. |
| 8 | `cond4 target8` | `BR cond,target`, target page is `next_page` when taken. |
| 9 | `r4 4'b0 target8` | `DJNZ r,target`, decrement and branch unless result is zero. |
| A | `fn3 r4 arg5` | `TXLOAD, RXREAD, RXCLR, PARCLR, SHL, SHR, CRCBIT, PARRD`. |
| B | `write1 reg4 addr7` | `CSRR r,addr` / `CSRW addr,r`; CSR address is **7 bits** (0–127). |
| C | `write1 reg4 base4 off3` | `LD/ST r,[base+off]`; 10-bit packet word address is `Rbase[9:0]+off`. |
| D | `dir1 slot2 9'b0` | `START TX/RX,slot`; launches a configured stream. |
| E | `fn3 r4 arg5` | `ARM, CELL, DISARM, JOIN, CRCINIT, RUNCLR, SAMPLE, TAG`. |
| F | `r4 imm8` | `LHI r,k`, writes bits 15:8 and preserves bits 7:0. |

Function numbers follow list order starting at zero. For GPIO, the four-bit register field is used only by PUT/GET; it is reserved zero for other functions. The five-bit argument field for SHIFT/BIT operations is reserved zero unless defined by that operation. `START` direction 0 is TX and 1 is RX. `CLR` uses the low eight bits as an edge-clear mask. A new edge wins over a simultaneous clear. `SIGNAL` latches its byte. `HALT` releases GPIO outputs and retains completed data.

**Cost model (2-stage `IF | EX` pipeline).** One clock per instruction throughput except `LD`, `DELAY`, `AT`, `WAIT`, `CELL`, `JOIN`, **taken** branches (`BR`, `CALL`, `RET`, `DJNZ` = **2 clocks** due to 1-cycle fetch flush bubble), and entering `RUN` (1 fill cycle). If `DELAY` begins at edge t, the next instruction starts at t+n. Age at edge t after `MARK` at edge m is min(t−m, 65535). A satisfied `WAIT` or `AT` retires on the qualifying edge and the next instruction starts one clock later. For example, a pin write at t=0, `DELAY 5` at t=1 and a second write at t=6 produce six clocks of separation. No hidden delay slots.

**Shifting.** TXLOAD copies r to TX. OUT consumes bit 0 then shifts right in LSB-first mode, or bit 15 then shifts left in MSB-first mode. IN shifts RX right and inserts at bit 15 for LSB-first, or left and inserts at bit 0 for MSB-first. RXREAD copies RX to r. Use the upper byte for eight LSB-first samples. Pad MSB-first TX values on the right. IN and OUT XOR each transferred bit into parity. PARRD returns parity in bit 0. SHL/SHR shift r one place with zero fill and set carry to the displaced bit.

**Branches.** Encode conditions 0–15 as `always, Z, NZ, C, NC, sample, !sample, mismatch, stuff_due, done, error, late, parity, !parity, event, !event`. ALU, ADDI, GET and shifts update Z. Addition sets carry on overflow, subtraction and CMP set carry for no borrow. Logical operations preserve carry. DJNZ does not change flags. Branch conditions for stream status are sticky until the next launch. The event condition is the OR of enabled pending pin events.

**Examples of machine words** include `LDI R2,8 = 0x1408`, `HIGH P0 = 0x4200`, `DELAY 520 = 0x6208` and `DJNZ R2,0x12 = 0x9412`. A full assembler should reject reserved fields, unresolved labels, programs over 256 words and out-of-range operands.

### Bit operations and configuration

ARM selects the bit timing and CRC profile in arg[1:0], resets phase and arms either a local start or a falling-edge start. CELL queues r[0] for the next boundary, drives the selected TX pin if enabled and retires at the sample point. It latches the external RX value, TX XOR RX and the length of the run of identical sampled bits. The stuff_due condition is true when the run reaches the configured threshold. SAMPLE copies that value to r. RUNCLR resets run history. DISARM releases the driver. JOIN waits for stream done or error. CRCINIT loads the selected seed. For local start the first CELL establishes phase zero. External start holds the first CELL pending until the qualifying edge. The timer continues while subsequent instructions execute. TAG copies the current run length to r. Bit mode and stream mode are mutually exclusive.

| CSR word range | Proposed contents |
|---|---|
| 00–0F | Entry, status, fault PC, fault cause, watchdog low/high, GPIO open-drain mask, shift direction, edge mask, pending rise/fall, signal byte, age, external qualifiers, RX byte count, last sample |
| 10–1F | Active CRC low/high, run count, bit timer phase, completed stream flags, first two RX words (15 and 16 hex), completion timestamp and diagnostic counters |
| 20–3F, 40–5F | Two hardware profile banks of 32 words each (`NUM_PROFILES = 2`, decimal CSRs `32–95`, `1,024` FFs total). Select at launch without copying 32 words through the ALU. All 96 CSRs (`0–95`) fit directly inside firmware `CSRR`/`CSRW`'s 7-bit address range (`0–127`). |
| 60–FF | Reserved / unimplemented |

Each profile has a 32-word stride. Proposed offsets are decimal below. See the [implemented profile fields](README.md#spi-programming-interface) for bit packing and the selected subset.

| Offset | Contents |
|---|---|
| 0–3 | Pin mask, TX/RX and qualifier selection, line-code flags, bit order and polarity |
| 4–7 | Bit period, sample offset, phase correction limit, transition acceptance window |
| 8–11 | RAM base word, TX logical bit count or RX capacity, unstuffed prefix length excluded from CRC, run threshold and stuff rule |
| 12–19 | CRC width and direction, polynomial, initial state, final XOR, append/check flags. Store 32-bit values low word first. |
| 20–21 | Expected raw CRC residue |
| 22–25 | Start delimiter pattern and length, start condition, end condition |
| 26–29 | Tail symbol A and duration, tail symbol B and duration |
| 30–31 | Minimum launch delay from last receive end, maximum stream duration in bit cells |

## 5. Serial datapath

A stream is a finite sequence of bits with configurable coding, timing and termination. The datapath has no concept of endpoint numbers, packet IDs, arbitration fields or Ethernet addresses. Software supplies those fields and decides which received packets deserve a response.

```text
TX   RAM -> order bits -> CRC update / append -> stuff -> encode -> timed pins
RX   RAM <- pack bits  <- CRC update / check  <- strip <- decode <- sample phase
```

1. **Timing.** Generate integer bit boundaries and a configurable sample strobe. For an even period, Manchester uses the midpoint as a second output event. For RX, time-stamp edges and use a phase detector appropriate to the selected code. Account for synchronizer delay when relating RX timestamps to output deadlines.
2. **Line code.** Offer raw NRZ, NRZI with transition on zero, and Manchester with selectable polarity. Map a binary level onto one pin or a complementary pair. Pair mode must also represent 00 and 11 independently for special states. Tail symbols override the encoder for a specified number of clocks.
3. **Stuffing.** Select disabled, insert zero after N ones, or insert the complement after N equal bits. Count physical decoded bits, including the inserted bit when starting the next run. In RX, reject an unexpected stuff value. Stuff bits never advance the logical length, memory pointer or CRC. Flush any pending stuff bit before the tail.
4. **Framing.** Start immediately, on a filtered edge or on external valid. RX may search for a configurable delimiter before storage. Preserve coding history across the delimiter. End on length, external valid falling or a qualified special symbol. RX capacity is a hard bound. Record actual length, coding errors, CRC result and a timestamp. Expose the first two words for prompt classification.
5. **CRC.** On TX skip the configured prefix, accumulate over logical data, then shift out the finalized value in the configured direction. On RX include the received check bits and compare the raw register with its residue. A final partial word is zero-filled outside the valid bit count. An overrun, missed boundary or missing mandatory transition invalidates the packet.
6. **Handoff.** Preload the first TX word and prime the encoder before its scheduled edge. If a timestamp-relative launch deadline has passed, reject the launch and set LATE. When no relative delay is requested, begin at the first ready boundary. Store the receive timestamp even after JOIN so a later START can schedule a response.

### Checksum parameters and reproducible vectors

The following constants are the actual feedback masks for the indicated shift direction. For right shifts, XOR the incoming bit with bit 0, shift right, then XOR the mask if feedback is one. For left shifts, use the top bit and truncate to width after shifting. Feed bytes in the matching bit order. All values below are hexadecimal.

| Use | Width / shift | Feedback mask | Seed | Final XOR | Check on ASCII `123456789` | Raw residue |
|---|---|---|---|---|---|---|
| USB token | 5 right | 14 | 1F | 1F | 19 | 06 |
| USB data | 16 right | A001 | FFFF | FFFF | B4C8 | B001 |
| Classical CAN | 15 left | 4599 | 0000 | 0000 | 059E | 0000 |
| Ethernet FCS | 32 right | EDB88320 | FFFFFFFF | FFFFFFFF | CBF43926 | DEBB20E3 |

I recomputed these values with a bit-at-a-time software calculation, including feeding each transmitted checksum back into its running register. The ASCII test checks the arithmetic. Add protocol-specific vectors for non-byte-aligned USB tokens and CAN fields. [CRC RevEng catalogue](https://reveng.sourceforge.io/crc-catalogue/all.htm)

## 6. Firmware examples and timing

The listings are proposed assembly kernels. All annotated times are relative to the marked reference edge, so the UART setup instructions and SPI preload precede clock zero. Labels stand for absolute word addresses. Unless shown, initialization, host data moves and error exits are outside the timed region. Registers and pins are local to each example.

A small software timing model stepped through the three listings below using the instruction costs in section 4. The check covers scheduling only. It assumes ideal instruction retirement and treats the observed SCL rise as an input.

| Kernel checked | Result |
|---|---|
| UART TX | 521 clocks between bit writes, 5,210 clocks from start to next legal start |
| SPI mode 0 | 16 SCK transitions spaced six clocks apart, eight MISO captures |
| I²C Fast-mode write bit | For every observed high edge H from 86 to 1,086 inclusive, the next falling edge was max(151, H+42). The bit period was at least 150 clocks and observed high lasted at least 42 clocks. |

### UART · 8N1, 115,200 baud

P0 is TX, P1 is RX. Set LSB-first. Drive idle high before entry. R0 holds the byte. At 60 MHz, 521 clocks give 115,163.1 baud, an error of −0.032%. Periods of 6,250, 3,125, 1,563 and 1,042 clocks also cover 9,600, 19,200, 38,400 and 57,600 baud within 0.04%. Split long delays into multiple instructions.

```asm
        TXLOAD R0
        LDI    R2,8
        LOW    P0          ; start bit at 0
        DELAY  520
data:   OUT    P0          ; first data bit at 521
        DELAY  518
        DJNZ   R2,data     ; 1 + 518 + 2 (taken) clocks per bit
        NOP                ; balance fall-through DJNZ (1) + NOP (1) = 2
        HIGH   P0          ; stop at 4689
        DELAY  520         ; next start may occur at 5210
```

For the 38,400 baud half-clock tie, either adjacent integer meets the stated tolerance. For RX, clear stale edges, wait for a falling edge and recheck the start level at roughly 260 clocks. Sample data bit 0 at 782 clocks after detection, then every 521 clocks. Sample stop at 4,950 clocks. Reject a false start or low stop. Read RX[15:8]. Rearm during the remaining half stop bit. Sweep the incoming start phase and baud error. [Microchip software UART timing](https://www.microchip.com/content/dam/mchp/documents/OTH/ApplicationNotes/ApplicationNotes/AVR274.pdf)

### SPI · all four modes

P0 is SCK, P1 MOSI, P2 MISO and P3 active-low CS. Set the idle clock before asserting CS. Allow the target's required CS setup and hold time. Set R2 to 8, load TX and clear RX. For mode 0, begin with SCK low.

MOSI changes one clock after each trailing edge.

```asm
        OUT    P1          ; preload first bit
        DELAY  5
lead:   HIGH   P0          ; t=0
        NOP
        IN     P2          ; t=2
        DELAY  3
        LOW    P0          ; t=6
        OUT    P1          ; t=7, harmless extra shift after last sample
        DELAY  3
        DJNZ   R2,lead     ; t=11
```

| Mode | SCK idle | Leading edge | Trailing edge |
|---|---|---|---|
| 0 | Low | Sample rising | Launch falling |
| 1 | Low | Launch rising | Sample falling |
| 2 | High | Sample falling | Launch rising |
| 3 | High | Launch falling | Sample rising |

For modes 2 and 3 invert the SCK writes. For CPHA=1 issue leading edge at 0, OUT at 1, trailing edge at 6, IN at 8, DJNZ at 11. Skip the preload. The extra final OUT is safe only for an isolated byte with CS released after the hold interval. For continuous words, reload TX ahead of the next OUT or pause SCK low in mode 0. A synchronized IN at +2 approximates the external sample edge. Verify using a target delay model, including pad and mux delays, synchronizer uncertainty and the earliest next data change. Reduce SCK if the window closes. [Microchip SPI modes](https://onlinedocs.microchip.com/oxy/GUID-EC8D3BAB-0B5E-454F-AB6E-6A7C91C6F103-en-US-3/GUID-FDAF1782-196A-4813-A4AD-4AB3294FCF9E.html)

### I²C · controller with clock stretching

P0 is SCL and P1 SDA, both open-drain. Fit external pull-ups. Wait for bus free, issue START by pulling SDA down while SCL is high and observe the START hold time. Load the byte into TX[15:8] in MSB-first mode. Here is one Fast-mode write bit with an absolute period and a separate high-time guard.

```asm
        MARK               ; t=0
        LOW     P0         ; t=1
        DELAY   8
        OUT     P1         ; t=10, release for 1 or pull low for 0
        AT      84
        RELEASE P0         ; t=85, low interval 84 clocks
        WAIT    hi,P0      ; H = observed high after RC rise and any stretch
        DELAY   18
        GET     P1,R3      ; H+19, read actual bus
        DELAY   20
        AT      149        ; late is allowed here if the bus stretched
        MARK               ; t=150 or later, start next bit
        LOW     P0
```

Use one MARK per boundary. Unroll the eight cells or move loop control into the low interval. Nominal low time is 1.4 µs and the observed high guard exceeds 0.6 µs. For Standard-mode use a 600-clock period, 312 clocks low and at least 246 clocks after observed high. Reduce the actual rate as needed for rise time and stretching. A delayed SCL rise must never compress the high phase below its minimum.

On bit nine release SDA and sample ACK. For reads, leave SDA released and use IN. Drive ACK for more data or release for the final NACK. For STOP raise SCL, wait for observed high, satisfy the setup time, then release SDA. Repeated START requires its own setup and hold intervals. For a bounded normal rise, budget at least 100 ns of data setup in Fast-mode and 250 ns in Standard-mode. Test a held-low SCL with the watchdog. The first controller assumes a single controller on the bus. Multi-controller support would also require checking every released data bit and releasing both lines on arbitration loss. [NXP UM10204, sections 3 and 6](https://www.nxp.com/docs/en/user-guide/UM10204.pdf)

### JTAG · TAP controller

Assign P0=TCK, P1=TDI, P2=TDO and P3=TMS. Send at least five rising TCK edges with TMS high to reach Test-Logic-Reset. From Run-Test/Idle, TMS bits 1,0,0 enter Shift-DR and 1,1,0,0 enter Shift-IR. A host-generated list of scan segments supplies lengths, TDI data and state transitions.

- At clock 0 lower TCK. At 1 issue OUT P1. At 2 set TMS for the upcoming rising edge.
- At 12 raise TCK. At 14 issue IN P2. Use the remaining clocks to count or reload. Repeat every 24 clocks.
- Assert TMS **on the final shifted bit** to enter Exit1, then clock TMS=1 for Update and 0 for Idle. Test a one-bit BYPASS scan to expose an off-by-one error immediately.

The same code handles scans longer than the shifter by segmenting at 16 bits. Pause TCK low between segments when necessary. [TI JTAG scan timing](https://www.ti.com/lit/ds/symlink/tms470r1b768.pdf)

### SWD · host with explicit direction changes

P0 is SWCLK and P1 SWDIO. Start at 1 MHz with a configured one-clock turnaround. Use a compatible target or a behavioral SW-DP model.

1. Form the eight request bits in wire order, Start, APnDP, RnW, A2, A3, even parity of the four request fields, Stop and Park. Shift LSB first.
2. RELEASE P1 before target ownership. Clock the turnaround, then IN three ACK bits. Decode the assembled value as OK=1, WAIT=2 or FAULT=4. Bound retries and handle other patterns as protocol errors.
3. For an OK read, receive 32 bits in two 16-bit chunks, keeping parity across both. Sample parity, clock turnaround and reclaim the pin. For an OK write, insert turnaround immediately after ACK and then send data and parity.
4. Use the target's selected turnaround and error data-phase configuration. Exercise line reset, WAIT and FAULT against a model. Assert that host and target output enables never overlap.

[Arm low-pin-count debug interfaces, Figure 6](https://developer.arm.com/-/media/Arm%20Developer%20Community/PDF/Low_Pin-Count_Debug_Interfaces_for_Multi-device_Systems.pdf)

### PS/2 · host receiver

Use open-drain P0 for clock and P1 for data, with suitable level translation for a 5 V peripheral. The device supplies the clock. Clear stale falling edges and use the following sequence after confirming an idle bus.

```asm
        WAIT   fall,P0
        GET    P1,R1
        BR     NZ,bad      ; start must be low
        RXCLR
        PARCLR
        LDI    R2,8
again:  WAIT   fall,P0
        IN     P1
        DJNZ   R2,again
        RXREAD R0          ; save data before shifting parity
        WAIT   fall,P0
        IN     P1
        BR     !parity,bad ; data and parity must XOR to one
        WAIT   fall,P0
        GET    P1,R1
        BR     Z,bad       ; stop must be high
```

For a host write, inhibit clock low for at least 100 µs, pull data low, then release clock. Let the device generate clocks, change data on falling edges and check the device ACK. Test a missing clock and a parity error. [PS/2 mouse and keyboard protocol](https://www-ug.eecg.toronto.edu/msl/nios_devices/datasheets/PS2%20Protocol.htm)

## 7. Three demanding cases

### Classical CAN · standard 11-bit data frame

Use a CAN transceiver with P0=TXD, P1=RXD, dominant 0 and recessive 1. Ensure a released TXD defaults recessive. Begin with a passive decoder, then exercise two competing transmitters on a terminated test bus. The target is Classical CAN at 500 kbit/s with up to eight data bytes. CAN FD and full error confinement are beyond this first demo.

**Timing.** Divide 120 clocks into 15 time quanta of eight clocks. Start with Sync=1, Prop=5, Phase1=6 and Phase2=3 quanta. Sample at clock 96 (80%). Hard-sync to the start-of-frame falling edge. Permit one eligible recessive-to-dominant resynchronization per bit, limited initially to one quantum. A late edge can lengthen Phase1 and an early edge can shorten Phase2. Implement the eligibility rules in the bit timer, including suppression of inappropriate corrections while driving dominant. Validate the settings with transceiver delay, bus delay and oscillator tolerance before using a real bus. [Bosch CAN 2.0, parts A and B](https://www.tekeye.uk/downloads/can2spec.pdf)

**Firmware schedule.** Prepare the first CELL before starting a local transmission. For an externally triggered receiver, queue the recessive value before the trigger and sample the start bit on the trigger's time base. Each CELL returns at sample time. The shortest remaining interval to the next boundary is 24−8=16 clocks. Set a software limit of 14 clocks from sample to the next queued CELL, leaving two clocks of setup margin. Fault if the queue is empty at a required boundary and immediately release TXD.

```asm
        ; R0 holds remaining arbitration bits, next bit in bit 0
arb:    CELL    R0
        BR      mismatch,lost_or_error
        SAMPLE  R1
        CRCBIT  R1
        BR      stuff_due,stuff
        SHR     R0
        DJNZ    R2,arb
```

The ordinary path queues the next CELL six clocks after sampling. For the stuffing path, XOR the sampled bit with a register containing 1, issue a separate CELL and check the returned value. Skip CRCBIT and the logical-bit decrement for the inserted bit. Return to the next logical bit. Maintain run history across field boundaries. Stage words before the frame, then use the post-sample window for each reload. CELL blocks the processor until the sample arrives. Check worst-case field changes, including simultaneous stuff and register reload, with an assembler timing report.

| Frame interval | Firmware behavior |
|---|---|
| SOF through data | Update CRC-15 with each sampled logical bit, MSB first. Insert or verify a complement after five equal physical bits. |
| Arbitration | Recessive sent and dominant observed on an arbitration bit means loss. Queue a recessive CELL for the next bit, incorporate the observed bit and keep receiving. Distinguish an invalid dominant-to-recessive mismatch. |
| CRC sequence | Send 15 CRC bits with stuffing still active. On RX feed the check bits for zero residue. Finish a pending stuff bit before the delimiter. |
| CRC delimiter, ACK, ACK delimiter | Disable stuffing. Transmitter releases the ACK slot and samples the bus. An active receiver acknowledges a valid frame with dominant. A passive monitor always stays recessive. |
| EOF and intermission | Check seven recessive EOF bits and three intermission bits. Record malformed frames and missing ACK. |

A production controller additionally needs error flags, error counters, error-passive and bus-off transitions, recovery, overload handling and comprehensive arbitration and retransmission tests. The sample kernel covers arbitration timing only.

### Low-speed USB · a token-to-response demonstration

Use a low-speed-capable USB front end exposing differential line states, single-ended sensing, drive enable and the correct device pull-up on D−. The chip needs to distinguish J, K, SE0 and SE1. For low speed, J has D− high and D+ low. Map P0/P1 to line-state inputs, P2/P3 to outputs and P4 to drive enable. Test a device receiving an IN token and returning a preloaded NAK or short DATA0 packet. This tests on-chip response timing with no host intervention.

| Slot | Configuration | Buffer contents |
|---|---|---|
| 0, RX token | 40 clocks/bit, NRZI zero-transition, strip after six ones, recognize SYNC, skip PID for CRC, check CRC-5 | Store PID, 11 token bits and five check bits, three bytes total after SYNC |
| 1, TX NAK | SYNC and PID, stuffing enabled, CRC disabled | `80 5A` in wire-byte order, LSB first |
| 2, TX DATA0 | Skip 16 prefix bits for CRC, append CRC-16, stuff through final CRC bit | `80 C3` then up to eight payload bytes for the demo |
| 3, RX handshake | Check SYNC, length, PID and EOP, CRC disabled | One PID byte after SYNC |

Allocate separate word ranges for each slot. Start each transmission from J, encode SYNC as the eight logical bits of 0x80 LSB first, then continue without resetting NRZI or the run count. The last SYNC one counts toward stuffing. RX tracks phase on transitions, samples near the center and rejects illegal SE1 or malformed stuffing. End TX with SE0 for 80 clocks, J for 40 clocks, then release. RX must recognize the SE0 interval and the following J, distinguish longer reset signaling and tolerate permissible end-of-packet dribble. [USB 2.0, §§7.1.7–7.1.10 and chapter 8](https://www.alsa-project.org/files/pub/datasheets/usb/usb_20.pdf)

**Response budget.** Use the received SE0-to-J edge as the timing reference and verify the waveform at the connector. The low/full-speed minimum interpacket delay is two bit times. The detachable-cable device maximum is 6.5 bit times. At 60 MHz that gives 80–260 clocks. Target 160 clocks, including calibrated front-end latency. The receiver may spend the first 40 clocks qualifying J. Reserve 60 more for length, CRC, PID complement, address and endpoint checks and 20 for launch setup. That leaves 40 clocks of internal margin to the target. Suppress any response to corrupted or unmatched tokens. [USB 2.0, §7.1.18.1 and table 7-14](https://www.alsa-project.org/files/pub/datasheets/usb/usb_20.pdf#page=196)

```asm
        ; R4 = expected token word 0, R5 = expected low 3 bits of word 1
        ; R6 = 7, R7 = 3. CRC and EOP failures set error.
listen: START   rx,0
        JOIN
        BR      error,listen
        CSRR    R0,0x0E       ; received byte count
        CMP     R0,R7
        BR      NZ,listen
        CSRR    R0,0x15       ; PID and first eight token bits
        CMP     R0,R4
        BR      NZ,listen
        CSRR    R1,0x16       ; last three token bits plus CRC-5
        AND     R1,R6
        CMP     R1,R5
        BR      NZ,listen
        START   tx,1          ; scheduled NAK, relative delay 160
        JOIN
        BR      always,listen
```

Configure the expected PID as the complete IN byte 0x69 so the equality check covers its complement. Reject non-byte-aligned packets in the profile. For DATA0 also process the subsequent ACK and preserve the data toggle on retry. Enumeration additionally requires reset handling, endpoint zero, descriptors, control transfers and address changes. Demonstrate those separately before claiming a functioning USB peripheral.

### 10BASE-T · 10 Mbit/s digital baseband

Begin with a known short frame and a digital Manchester loopback. Then connect an **external analog front end** that provides appropriately shaped differential drive, receive slicing, signal detect and isolation through suitable magnetics. A conventional MII PHY is a viable separate MAC demonstration, but that boundary moves Manchester coding and clock recovery into the PHY. The proposed raw interface keeps them on chip. Direct GPIO-to-cable operation is outside this design.

**Transmit.** Stage seven 0x55 bytes, SFD 0xD5, destination, source, type/length, payload and pad. Send LSB first within each byte. Skip the first 64 bits for CRC and append four FCS bytes. Use a six-clock bit period with opposite levels in the two three-clock halves. A one transitions low to high at midpoint and a zero high to low, with polarity programmable at the interface. For a minimum untagged frame, 8 prefix bytes + 60 protected bytes + 4 FCS bytes occupy 3,456 clocks or 57.6 µs. Leave at least 576 clocks (9.6 µs) between frames. [IEEE frame layout](https://grouper.ieee.org/groups/802/3/dm/public/0724/matheus_dm_02b_latency_07152024.pdf) · [Microchip interpacket gap](https://onlinedocs.microchip.com/oxy/GUID-8097951C-0C80-4479-99E9-950F1961177F-en-US-5/GUID-9270C8AF-276E-4866-8A3B-4D555036AC43.html)

**Receive clock recovery is the highest-risk block.** A starting algorithm for simulation follows.

1. While receive-valid is asserted, search for repeated preamble midpoint transitions about six clocks apart. Estimate phase from several edges and consider both polarities until SFD matches.
2. Predict the next midpoint six clocks later. Accept a transition within ±1 clock and decode by direction. Ignore optional boundary transitions about three clocks from the midpoint. Avoid shifting phase twice on one bit.
3. Advance or retard the next prediction by at most one clock. Drop lock for a missing mandatory transition. Test a filtered phase update if one-sample jitter causes false corrections.
4. When the decoded delimiter matches, start packing at the destination address and accumulate CRC through the FCS. Terminate on qualified end of carrier with proper handling of the end-of-transmission waveform. Reject partial bytes, short frames, overflow and bad residue.

A synchronizer adds latency and can shift an observed transition by a sample. Six samples per bit is a narrow budget. Sweep phase, clock offset, edge jitter, dropped edges and long equal-bit runs against an independent transmitter. Use a dedicated accurate oscillator for the board experiment. The competition FAQ gives ±100 ppm as the 10BASE-T example and reports +92 ppm for one demo board.

**Link scope.** A real link also requires compliant end-of-transmission behavior, pulse shaping, receive squelch, link integrity and a controlled link partner. For a forced 10BASE-T test, generate nominal 100 ns normal link pulses about 16 ms apart while idle, coordinated with the front end. Six clocks and 960,000 clocks respectively fit the output path and a 24-bit counter. A separate periodic compare is needed if pulses must continue while the sequencer waits for RX. [TI TLK10xL timing, §4.10.18](https://www.ti.com/lit/ds/symlink/tlk106l.pdf) · [TI DP83843 Manchester and end-of-packet behavior](https://www.ti.com/lit/ds/symlink/dp83843.pdf)

**Concrete TX profile.** Set slot 0 to Manchester, LSB first, period 6, stuffing off, RAM base 0, length 544 bits, CRC skip 64, CRC-32 append enabled. Load 68 bytes, then execute START tx,0 and JOIN. The FCS brings the encoded length to 576 bits. For receive, use slot 1 with a decoded 0xD5 delimiter after preamble lock, CRC skip zero, raw residue check enabled and a 4,096-bit capacity. The two profiles reuse the RAM in separate runs.

The 512-byte packet store limits TX to 504 protected bytes with an eight-byte prefix and generated FCS. RX can retain 512 bytes including FCS if it strips the prefix. This covers short test frames. Full-size frames need a larger buffer or a sustained streaming interface. The 1 MHz loader cannot keep up. Simultaneous TX/RX, collision handling and auto-negotiation are separate extensions.

## 8. What to build and verify first

With the competition deadline close, I would freeze the base ISA and measure a two-SRAM floorplan before investing in the stretch protocols. A clean design with a demonstrated fourth protocol is a stronger submission than a larger design with unmeasured timing.

| Milestone | Build | Exit criterion |
|---|---|---|
| 1. Physical feasibility | Reset, loader, two SRAM wrappers, PC path and registered GPIO | Readback works, both macros powered, early placement and SRAM-to-PC timing report available |
| 2. Base processor | Assembler, instruction simulator, RTL and UART | Compare retired PC, registers, pins and OE clock by clock. Exercise reset during every operation. |
| 3. Starter set | SPI modes 0–3 and I²C controller | Independent targets decode randomized transfers, stretching and NACK. Measure setup and hold at pins. |
| 4. Flexibility | Freeze RTL, then add JTAG, SWD and PS/2 firmware | Same netlist and loader for each. Include a trace of SWD ownership changes and a one-bit JTAG scan. |
| 5. Shared serial logic | Bit timer, CRC, stuffing and autonomous serializer | Verify CAN arbitration, USB token response and digital Manchester loopback independently. Record exactly which tests pass. |
| 6. Tapeout | Final place and route, gate-level smoke tests, documentation | Passing Tiny Tapeout GDS and precheck, timing reports, reproducible commands and public repository |

### Area and timing checks

- **Known storage** is 8,192 SRAM bits across two macros. The original four 32-word profiles used 2,048 writable bits. The implemented profile masks hardwire unused bits to zero. The [before and after synthesis report](build/area.txt) covers the entire logic design with both memory arrays kept separate. If area is tight, share timing and CRC constants between profiles with identical settings or keep two active slots and reload only between transactions.
- **Likely critical paths** are instruction SRAM to next address, pin selection to sampled input, and received-bit classification through stuffing and CRC feedback. Register the sampled bit before CRC evaluation if needed and account for the final pipelined bit before reporting done.
- **Physical checks** include macro halos, routing channels, clock tree, setup and hold at all available corners, and pad-facing constraints. With the specified CMOS5L example, retain ExtendPowerStripes, inspect macro supplies, confirm LVS and verify connectivity in the IR-drop report. Run the required KLayout checks and Tiny Tapeout precheck.
- **De-scope order** if timing or area fails is raw Ethernet RX first, then optional stream profiles and concurrent features. Keep deterministic GPIO, clock stretching, reset and the test infrastructure. Publish the actual supported configurations and measured rates.

### Verification that would make the entry stand out

Build a small assembler that emits a listing with PC, binary word, source, earliest/latest cycle, driven pins and the next deadline. Distinguish external waits from fixed paths. Reject a CAN path whose worst case misses the next boundary. For I²C, report the minimum high period even under arbitrary stretch. For USB, calculate response latency relative to the received EOP timestamp.

| Verification layer | Specific checks |
|---|---|
| Formal properties | Open-drain pins never drive high. Reset and abort disable OE. No dual ownership. A stalled instruction commits at most once. Stuffing never advances CRC or payload. RAM access stays in bounds. |
| Differential simulation | Compare a Python ISA model with RTL retirement events. Use independent protocol models to check pins so a shared assembler error cannot validate itself. |
| Fault injection | Glitched UART starts, all SPI modes, slow SCL, PS/2 parity errors, SWD turnaround contention, CAN arbitration loss at each ID bit, bad USB PID/CRC and missing Manchester midpoints |
| Physical validation | Check gate-level reset and SRAM readback. Measure actual output timing and input margins on an FPGA or board. Publish clock source, external parts and test conditions. |

For a particularly clear flexibility demo, freeze the design and give a teammate only the ISA manual and assembler. Ask them to implement a new pulse-width-coded sensor interface. Publish the program, the predicted edge times and a captured trace alongside the frozen RTL revision. This directly tests whether someone can extend the chip after fabrication.

### Implemented Architecture Upgrades (6 KB `2 × 1024×16` + `1 × 512×32` Revision)

The implemented RTL in `rtl/` and `src/` extends the original `2 × 256×16` / 8-register prototype while keeping full Tiny Tapeout `8×4` tile compatibility:

- **16-register ISA (`R0–R15`):** Widened register fields to 4 bits across all instructions (`ALU`: `op(4)|fn(3)|dst(4)|src(4)|rsvd(1)`, `GPIO`: `op(4)|fn(3)|pin(3)|src(4)|rsvd(2)`, `LDI`/`ADDI`/`LHI`/`DJNZ`: 4-bit reg + 8-bit imm/target, `CSR`: 7-bit address, `LD`/`ST`: 4-bit reg + 4-bit base + 3-bit offset). `constant()` emits a clean 8+8 `LDI`/`LHI` pair.
- **Three IHP SRAM macros (6 KB total, `~239k µm²`):** `IMEM` and `DMEM` use `RM_IHPSG13_1P_1024x16_c2_bm_bist` (`236.8 × 336.46 µm`, `79,675 µm²` each) at **`[24.0, 18.9]`** and **`[288.0, 18.9]` µm**; `TRACE` uses `RM_IHPSG13_1P_512x32_c2_bm_bist` (`416.64 × 191.34 µm`, `79,723 µm²`) at **`[552.0, 18.9]` µm** (all orientation `FS`, identical Metal4 `11.240 µm` power-stripe pitch). All three macros connect `.A_DOUT(read_data)` directly without an extra output register — fixing the 2-cycle SRAM read-latency bug previously caught by post-PnR GLS (`docs/gls_sram_latency_bug.md`).
- **Routing-congestion RTL refactor (`a1582f7`):**
  - Collapsed `sequencer.sv` register file from 6 parallel 16:1 read muxes + 4 writeback trees to **2 shared read ports** (`rd_idx_a`/`rd_idx_b`, keeping `debug_data = regs[debug_index]`) and **1 shared writeback port** (`wr_en`/`wr_idx`/`wr_data`).
  - Reduced **`NUM_PROFILES` from `4 → 2`** (`PROFILE_END = 96`, CSRs `32–95`, `1,024` FFs instead of `2,048`, `2:1` read mux instead of `4:1`). All `96` CSRs (`0–95`) fit directly inside firmware `CSRR`/`CSRW`'s 7-bit address range (`0–127`).
  - **Measured PnR impact:** instances `30,011 → 20,885` (**`-30.4%`**), pre-CTS utilization `56.0% → 44.7%`, GRT `Metal3` `103.6–107.6% → 58.09%` (**`0 / 0 / 0` overflow**), GRT wirelength `4.66–4.73 m → 2.39 m` (**`-48.7%`**), DRT Iter 0 `103,558 → 28,814` viols (**`-72.2%`**) in `10m 49s` (**`3.8×` faster**).
- **16-deep cross-page `CALL`/`RET` stack:** `OP_SYS` sub-ops `5` (`CALL target`) and `6` (`RET`) push/pop 10-bit `{code_page, pc + 1}` entries with `FAULT_STACK` (`cause = 6`) on overflow/underflow and `FAULT_ILLEGAL` (`cause = 1`) on nonzero `RET` operand.
- **Extension CSR map (`CSR 24–31`, accessible via both firmware `CSRR`/`CSRW` and host SPI/SWD):**

| CSR | Name | Fields | Function |
|---:|---|---|---|
| `24` | `CSR_PAGE` | `[5:4]` `next_page`, `[3:2]` `data_page`, `[1:0]` `code_page` | Active IMEM/DMEM host pages (halted write sets `code_page` & `next_page`) |
| `25` | `CSR_NEXT_PAGE` | `[1:0]` `next_page` | Latched target page transferred on next taken `BR` or `CALL` |
| `26` | `CSR_BRK_CTRL` | `[10]` `brk_en`, `[9:8]` `brk_page`, `[7:0]` `brk_pc` | Hardware breakpoint; pauses before retire, `brk_skip` lets `STEP`/`RUN` advance |
| `27` | `CSR_TRIG_MASK` | `[7:0]` `trig_mask` | Programmable pin-change trigger feeding `BR EVENT` and IRQ `uo_out[1]` |
| `28` | `CSR_TRACE_CTRL` | `[7]` `ts_sat`, `[6:5]` `ts_div`, `[4]` clear, `[3:2]` mode, `[1]` wrap, `[0]` enable | Always records `{ts[15:0], pc, samples}` in 1 cycle; `ts_sat=0` wraps `0xFFFF→0x0000`, `ts_sat=1` clamps at `0xFFFF` |
| `29` | `CSR_TRACE_PTR` | `[15]` `trace_full`, `[14]` `trace_ts_ovf`, `[8:0]` `trace_ptr` | Sample write pointer (`0..511`), full flag, and sticky timestamp overflow flag (read-only) |
| `30` | `CSR_TRACE_ADDR` | `[9:1]` word addr (`0..511`), `[0]` halfword select | Host read pointer into `trace_memory` (`0` = low `{pc, samples}`, `1` = high `ts[15:0]`) |
| `31` | `CSR_TRACE_DATA` | `[15:0]` `{pc[7:0], samples[7:0]}` or `trace_ts[15:0]` | Synchronous halfword trace readback selected by `CSR 30[0]` (read-only) |

- **Incremental Hardware Enhancements (Zero Extra SRAM):**
  - **Side-set GPIO (`OP_GPIO` `insn[1:0]` + `CSR 7[3:1]`):** Reuses reserved bits `insn[1]` (`SIDE_EN`) and `insn[0]` (`SIDE_VAL`) to drive an auxiliary pin (`side_pin` in `CSR 7[3:1]`) on the exact same clock edge as any GPIO/shift instruction, with ownership conflict detection (`FAULT_CONFLICT`), primary-pin priority on aliasing, and open-drain inheritance.
  - **512×32 Single-Cycle Timestamped Trace (`CSR 28–31`):** Dedicated `RM_IHPSG13_1P_512x32_c2_bm_bist` macro always captures `{trace_ts[15:0], pc[7:0], samples[7:0]}` in 1 clock with zero back-to-back drops. Includes a 2-bit prescaler in `CSR 28[6:5]` (`÷1 / ÷16 / ÷256 / ÷4096`, `>=` comparator for live lowering), selectable rollover vs `0xFFFF` clamp in `CSR 28[7]` (`trace_ts_sat`), and sticky overflow flag `trace_ts_ovf` in `CSR 29[14]` (suppressed on stop-on-full entry `511`, cleared via `CSR 28[4]`, `system_reset`, or `!reset_n`).
  - **2-Stage `IF | EX` Pipeline & Fanout Split:** Registered `ex_insn` isolates `IMEM.A_DOUT` from decode/ALU/CSR/stream launch paths; `running` is replicated 7-way and `tx_slot`/`rx_slot`/`bit_slot` are replicated 4-way with `(* keep = "true" *)`; `host_port.read_msb_q` registers `miso` MSB; post-GRT resizer margins (`6.5` / `8.0` ns) and antenna margins (`20%`, `8`/`6` iters) close **`50 MHz` (`20 ns`)** cleanly at **`57.05 MHz` slow**.
  - CDC/RDC hardening: 2-FF synchronizer on `ui_in[7:3]` before `CSR 13` readback (`ui_meta → ui_sync`) and immediate stream `freeze` on `brk_hit_out`.
  - Full top-down parameterization (`tb_top` → `protocol_asic` → child modules), `logic` + `assign` (zero `wire`), centralized `asic_pkg` enums/`PROF_*` offsets/pure helpers, and matching UVM `protocol_test_pkg`.

### Final Signoff Snapshot (`local_50mhz_v4` · Commit `345629a`)

Local LibreLane `3.1.0` hardening run **`local_50mhz_v4`** (`20 ns` / `50 MHz`) completed cleanly with **exit code `0` in `25m 46s`**, and GitHub Actions CI run [`52878642150`](https://github.com/aritramanna/jane_protocol_asic/actions/runs/52878642150) **PASSED in `1h 37m 07s`**. Full gate-level details are archived in [gls_simulation.md](gls_simulation.md), and the full `34.18 → 57.05 MHz` timing-closure journey is documented in [bug_document.md](bug_document.md).

| Stage | Result |
|---|---|
| **RTL & Coverage** | `313/313` cases · `2,570,499` checks · `0` mismatches · **`264/264` (`100.00%`)** coverage bins |
| **IHP SRAM Macro Sim** | `313/313` cases · `2,570,499` checks · `0` mismatches (`src/*.sv -DSYNTHESIS -DFUNCTIONAL` with `2×1024×16` + `1×512×32`) |
| **Post-PnR GLS** | **`313/313` cases · `2,570,499` checks · `0` mismatches · `0` `UVM_ERROR` · `0` `UVM_FATAL`** (`1m 32s`, zero-delay functional GLS on `local_50mhz_v4/final/nl/tt_um_jane_protocol_asic.nl.v`) |
| **DRC / LVS / XOR / Antenna** | **`0` DRT DRC · `0` KLayout DRC · `0` XOR · `0` Antenna (`0` nets, `0` pins) · `0` LVS · `0` disconnected pins** |
| **Utilization / Wirelength** | **`50.30%`** total (`37.47%` stdcell, `81,903` instances) · **`1.652 m`** (`1,651,825 µm`) wirelength · **`11.76 mW`** typ |
| **Detailed Routing (DRT)** | Converged `18,309 → 11,695 → 10,350 → 279 → 5 →` **`0`** (`5` iterations) |

**Multi-Corner Static Timing Analysis (Signoff Period: `20 ns` / `50 MHz`):**

| Corner | Setup Slack | Implied Max Fmax | Hold Slack |
|---|---:|---:|---:|
| **Slow** (`1.08V`, `125°C`) | **`+2.47 ns`** (`2.4726 ns`) | **`57.05 MHz`** | **`+0.600 ns`** (`0.5996 ns`) |
| **Typical** (`1.20V`, `25°C`) | **`+8.81 ns`** (`8.8116 ns`) | **`91.20 MHz`** | **`+0.283 ns`** (`0.2825 ns`) |
| **Fast** (`1.32V`, `-40°C`) | **`+11.22 ns`** (`11.2210 ns`) | **`138.89 MHz`** | **`+0.103 ns`** (`0.1033 ns`) |

### Physical Layout & Real DEF-Extracted Block Map

Latest KLayout GDS render from **`local_50mhz_v4`** (`1724.16 × 710.64 µm` `8×4` tile, `2 × 1024×16` + `1 × 512×32` SRAM macros):

![Real GDS layout render of tt_um_jane_protocol_asic](docs/images/gds_render.jpg)

Overlay of **1,995 placed flip-flop/driver coordinates** extracted from `runs/wokwi/final/def/tt_um_jane_protocol_asic.def`:

![Real DEF-backed physical block map of tt_um_jane_protocol_asic](docs/images/gds_blocks_real.png)

| Block | Color | Mapped Drivers | Mean Position `(x, y)` µm | Core Cluster (`P10–P90` X / Y µm) |
|---|---|---:|---|---|
| **Profile Bank (`2×32`)** | Purple | `742` | `(1374.6, 437.9)` | `[1112, 1602]` / `[280, 601]` |
| **Sequencer (16-bit CPU)** | Green | `603` | `(529.8, 441.7)` | `[87, 936]` / `[129, 654]` |
| **Stream RX + CRC** | Cyan | `192` | `(1141.4, 318.9)` | `[855, 1323]` / `[129, 635]` |
| **Debug & Trace Ctrl** | Rose | `125` | `(776.9, 476.3)` | `[557, 922]` / `[363, 620]` |
| **Bit Engine / CRC** | Red | `102` | `(1141.1, 362.5)` | `[635, 1618]` / `[87, 662]` |
| **Stream TX + CRC** | Blue | `87` | `(1125.5, 389.5)` | `[1007, 1295]` / `[174, 688]` |
| **SWD Target** | Yellow | `66` | `(566.7, 655.9)` | `[471, 666]` / `[605, 688]` |
| **SPI Host Port** | Orange | `62` | `(437.4, 603.8)` | `[405, 469]` / `[537, 673]` |
| **GPIO Pin Bank** | Teal | `16` | `(451.5, 606.5)` | `[145, 709]` / `[476, 688]` |

OpenROAD naturally placed **SPI Host Port** and **SWD Target** along the top Tiny Tapeout I/O pin rail, wrapped the **Sequencer** directly above `IMEM`/`DMEM`, parked **Debug & Trace Ctrl** directly over `TRACE`, and formed a clean **Stream RX/TX + Bit Engine/CRC** corridor between CPU/memory and the **Profile Bank** on the far right.

### Firmware enhancement: internal response capture

In addition to the dedicated `512×32` hardware trace buffer (`CSR 28–31`, zero port contention), firmware can also run a loadable **software logic-analyzer program** using the `1024×16` (2 KB) packet SRAM:

- Wait on `P0–P7` edges or poll at fixed `DELAY`/`AT` intervals, record sampled pin states (`GET`/`IN`/`SAMPLE`) paired with `age` timestamps using `ST`, and stop before the 1,024-word bound.
- Read the captured buffer back over SPI or SWD after halting (`data_page` `0–3`).
- Doubles as a post-fabrication flexibility demo alongside the hardware trace buffer.

### Submission contents

The supplied FAQ asks for a public open-source repository containing RTL, tests, passing GDS/precheck, architecture and ISA documentation, a toolchain with example programs and a verification write-up. Describe any AI assistance, including this design study if used. Include the board wiring and components for each physical demo. Label simulations, FPGA results and measured silicon results separately. A video is optional.


"""Corner cases that exercise resource ownership and error containment."""
from vectors import profile


def control(s):
    s.start("host_readback", ["HALT"], {6: 0x45}, {255: 0x1234})
    s.pins(1)
    s.idle()
    s.read(2, 6, 0x45)
    s.row("partial", 0x01FFBEEF)  # CS raised after the first 31 clocks
    s.read(1, 255, 0x1234)
    for slot in range(2):
        addr = (slot+1)*32 + 31
        s.write(2, addr, 0x8000 | slot)
        s.read(2, addr, 0x8000 | slot)

    s.start("host_halt_and_restart", ["HIGH P2", "BR ALWAYS,spin", "spin:",
            "BR ALWAYS,spin", "HALT"])
    s.pins(1)
    s.pins(3, 4, 4)
    s.write(0, 0, 0)  # running writes are ignored
    s.write(3, 0, 0)
    s.idle()
    s.read(0, 0, 0x4280)
    s.write(2, 0, 3)
    s.write(3, 0, 1)
    s.pins(1)
    s.idle()
    s.status()

    s.start("reset_mid_shift", ["LOW P0", "DELAY 4095", "HALT"])
    s.pins(1)
    s.pins(15, 1)
    s.row("reset")
    s.idle()
    s.status()

    tx = profile(mask=1, period=6, size=16, code=2)
    s.start("reset_mid_packet", ["START TX,0", "JOIN", "HALT"], tx, {0: 0})
    s.pins(4)
    s.pins(3, 1, 1)
    s.row("reset")
    s.idle()
    s.status()

    for name, code, config, cause in [
        ("packet_overflow", ["LDI R0,255", "LHI R0,3", "ST R1,R0,1"], {}, 3),
        ("ram_busy", ["START TX,0", "LD R1,R0,0"], tx, 3),
        ("gpio_busy", ["START TX,0", "LOW P0"], tx, 2),
        ("double_start", ["START TX,0", "START RX,0"], tx, 2),
        ("unarmed_cell", ["CELL R0"], {}, 4),
        ("missed_cell", ["ARM 0", "CELL R0", "DELAY 24"], profile(period=8, sample=5), 4),
        ("i2c_stuck_clock", ["DELAY 3", "WAIT HI,P0", "HALT"], {4: 10, 6: 3}, 5),
        ("ps2_missing_edge", ["WAIT FALL,P0"], {4: 100}, 5),
        ("usb_missing_sync", ["START RX,0", "JOIN"], profile(period=40, trigger=1,
                                                            size=8, sample=20) | {4: 60}, 5)
    ]:
        s.start(name, code, config)
        s.pins(120, drive=0 if name == "i2c_stuck_clock" else 255, mask=0xffff)
        s.idle(event=True)
        s.status(cause=cause)

    for name, config in [("overflow", profile(period=6, size=17, base=1023)),
                         ("period", profile(period=2, size=8)),
                         ("empty", profile(period=6))]:
        s.start("stream_bad_" + name, ["START TX,0", "JOIN", "HALT"], config)
        s.pins(4)
        s.idle()
        s.status(stream=True, error=1)

    # Check both early and late falling-edge resynchronization by observing
    # when the engine switches from the first recessive bit to dominant.
    cfg = profile(mask=1, pins=0x10, period=120, sample=96, correct=8)
    for offset in (-1, 0, 4):
        code = ["LDI R0,1", "ARM 0", "CELL R0", "CELL R1", "DISARM", "HALT"]
        s.start(f"can_resync_{offset}", code, cfg)
        s.pins(3, drive=2)
        if offset == -1:
            # Two synchronizer clocks place this edge just before the
            # nominal boundary. The new bit begins one clock early.
            s.pins(116, 1, 1, 2)
            s.pins(3, 1, 1, 0)
        elif offset == 4:
            s.pins(2, 1, 1, 2)
            s.pins(122, 1, 1, 0)
        else:
            s.pins(120, 1, 1, 2)
        s.pins(97, 1, 0, 0)
        s.pins(1)
        s.idle()
        s.status()

    # Hardware 4-entry CALL/RET return stack verification.
    # Remember: cycle 0..2 are the go/IMEM launch cycles, then each retired
    # instruction's GPIO effect appears 1 clock later.
    s.start("call_ret_basic", [
        "CALL pulse",       # 0 -> 4
        "CALL pulse",       # 1 -> 4
        "SIGNAL 0x2a",      # 2
        "HALT",             # 3
        "pulse:",
        "HIGH P0",          # 4
        "LOW P0",           # 5
        "RET",              # 6 -> 1, then 2
    ])
    s.pins(3)               # fill + CALL pulse (2 clks)
    s.pins(1, 1, 1)         # HIGH P0
    s.pins(1, 1, 0)         # LOW P0
    s.pins(2, 1, 0)         # RET (2 clks)
    s.pins(2, 1, 0)         # CALL pulse (2 clks)
    s.pins(1, 1, 1)         # HIGH P0
    s.pins(1, 1, 0)         # LOW P0
    s.pins(2, 1, 0)         # RET (2 clks)
    s.pins(1, 1, 0, event=True)  # SIGNAL 0x2a
    s.idle(event=True)
    s.status()
    s.read(2, 11, 0x2a)

    # 4-level nested CALL/RET chain verifying LIFO ordering across all 4 slots.
    s.start("call_ret_nested_4", [
        "CALL f1",          # 0 -> 4
        "HIGH P3",          # 1
        "SIGNAL 0x55",      # 2
        "HALT",             # 3
        "f1:",
        "HIGH P0",          # 4
        "CALL f2",          # 5 -> 8
        "LOW P0",           # 6
        "RET",              # 7 -> 1
        "f2:",
        "HIGH P1",          # 8
        "CALL f3",          # 9 -> 12
        "LOW P1",           # 10
        "RET",              # 11 -> 6
        "f3:",
        "HIGH P2",          # 12
        "CALL f4",          # 13 -> 16
        "LOW P2",           # 14
        "RET",              # 15 -> 10
        "f4:",
        "TOGGLE P0",        # 16 (P0: 1 -> 0)
        "RET",              # 17 -> 14
    ])
    s.pins(3)                        # fill + CALL f1 (2)
    s.pins(1, 0x01, 0x01)            # f1: HIGH P0
    s.pins(2, 0x01, 0x01)            # f1: CALL f2 (2)
    s.pins(1, 0x03, 0x03)            # f2: HIGH P1
    s.pins(2, 0x03, 0x03)            # f2: CALL f3 (2)
    s.pins(1, 0x07, 0x07)            # f3: HIGH P2
    s.pins(2, 0x07, 0x07)            # f3: CALL f4 (2)
    s.pins(1, 0x07, 0x06)            # f4: TOGGLE P0
    s.pins(2, 0x07, 0x06)            # f4: RET -> 14 (2)
    s.pins(1, 0x07, 0x02)            # f3: LOW P2
    s.pins(2, 0x07, 0x02)            # f3: RET -> 10 (2)
    s.pins(1, 0x07, 0x00)            # f2: LOW P1
    s.pins(2, 0x07, 0x00)            # f2: RET -> 6 (2)
    s.pins(1, 0x07, 0x00)            # f1: LOW P0
    s.pins(2, 0x07, 0x00)            # f1: RET -> 1 (2)
    s.pins(1, 0x0F, 0x08)            # main: HIGH P3
    s.pins(1, 0x0F, 0x08, event=True)  # main: SIGNAL 0x55
    s.idle(event=True)
    s.status()
    s.read(2, 11, 0x55)

    # CALL/RET inside a DJNZ loop (3 iterations).
    s.start("call_ret_in_loop", [
        "LDI R2,3",         # 0
        "loop:",
        "CALL blink",       # 1 -> 4
        "DJNZ R2,loop",     # 2 -> 1 (x2), then 3
        "HALT",             # 3
        "blink:",
        "HIGH P0",          # 4
        "LOW P0",           # 5
        "RET",              # 6 -> 2
    ])
    s.pins(4)               # fill + LDI R2,3 + CALL blink (2)
    for i in range(3):
        s.pins(1, 1, 1)     # HIGH P0
        s.pins(1, 1, 0)     # LOW P0
        s.pins(2, 1, 0)     # RET (2)
        if i < 2:
            s.pins(2, 1, 0) # DJNZ taken (2)
            s.pins(2, 1, 0) # CALL blink (2)
        else:
            s.pins(1, 1, 0) # DJNZ fall-through (1)
    s.idle()
    s.status()

    # Stack fault cases: overflow (depth 17 on 16-deep stack), underflow (RET on empty stack),
    # and reset clearing the return stack pointer.
    overflow_prog = []
    for k in range(17):
        overflow_prog += [f"CALL f{k+1}", f"f{k+1}:"]
    overflow_prog.append("HALT")
    for name, code, cause in [
        ("call_overflow", overflow_prog, 6),
        ("ret_underflow", ["RET", "HALT"], 6),
    ]:
        s.start(name, code)
        s.pins(40, mask=0)
        s.idle(event=True)
        s.status(cause=cause)

    s.start("call_ret_reset_clears_stack", [
        "CALL sub",         # 0 -> 2 (sp=1)
        "HALT",             # 1
        "sub:",
        "HIGH P0",          # 2
        "DELAY 100",        # 3
        "RET",              # 4
    ])
    s.pins(5, mask=0)
    s.row("reset")
    s.idle()
    s.write(2, 0, 4)        # entry_pc = RET instruction (pc=4)
    s.write(3, 0, 1)        # go -> must fault with underflow (cause=6)
    s.pins(5, mask=0)
    s.idle(event=True)
    s.status(cause=6)

    # 1) RET with non-zero low byte (0x0601) must fault with FAULT_ILLEGAL (1).
    s.start("ret_bad_operand", ["HALT"])
    s.write(0, 0, 0x0601)
    s.write(3, 0, 1)
    s.pins(5, mask=0)
    s.idle(event=True)
    s.status(cause=1)

    # 2) UART multi-byte message using one reusable tx_byte subroutine.
    #    Sends 0x4F ('O'), 0x4B ('K'), 0x0A ('\n') at 60 clocks/bit, 8N1.
    #    Uses exact cycle check on all 3 frames (start=0, 8 data bits, stop=1).
    s.start("uart_tx_subroutine", [
        "HIGH P0",          # 0
        "LDI R0,0x4f",      # 1 ('O')
        "CALL tx_byte",     # 2
        "LDI R0,0x4b",      # 3 ('K')
        "CALL tx_byte",     # 4
        "LDI R0,0x0a",      # 5 ('\n')
        "CALL tx_byte",     # 6
        "HALT",             # 7
        "tx_byte:",
        "TXLOAD R0",        # 8
        "LDI R2,8",         # 9
        "LOW P0",           # 10 (start)
        "DELAY 59",         # 11
        "bit:",
        "OUT P0",           # 12
        "DELAY 57",         # 13
        "DJNZ R2,bit",      # 14 (1+57+2 = 60 clks/bit)
        "NOP",              # 15 (pad last fall-through DJNZ to 60 clks)
        "HIGH P0",          # 16 (stop)
        "DELAY 57",         # 17
        "RET",              # 18
    ])
    s.pins(1)               # fill cycle
    s.pins(1, 1, 1)         # HIGH P0 + LDI 'O'
    for idx, byte in enumerate((0x4F, 0x4B, 0x0A)):
        # CALL(2) + TXLOAD(1) + LDI(1) + LOW(1)
        s.pins(5, 1, 1)
        # Start bit: 60 clks
        s.pins(60, 1, 0)
        # 8 data bits LSB-first: 60 clks each
        for b in range(8):
            s.pins(60, 1, (byte >> b) & 1)
        # Stop bit: 60 clks (DELAY 57 + RET(2) + next LDI/HALT(1))
        s.pins(60, 1, 1)
    s.idle()
    s.status()

    # 3) SPI Mode 0 multi-byte transfer calling one reusable spi_byte helper twice.
    #    Keeps the tight 12-clk/bit inner loop flat inside spi_byte.
    #    P0=SCK, P1=MOSI, P2=MISO, P3=CS_n.
    s.start("spi_xfer_subroutine", [
        "LOW P0",           # 0
        "LOW P3",           # 1 (assert CS_n)
        "LDI R0,0xa5",      # 2
        "CALL spi_byte",    # 3
        "LDI R0,0x3c",      # 4
        "CALL spi_byte",    # 5
        "HIGH P3",          # 6 (deassert CS_n)
        "HALT",             # 7
        "spi_byte:",
        "TXLOAD R0",        # 8
        "LDI R2,8",         # 9
        "OUT P1",           # 10 (preload MSB/LSB; LSB-first default)
        "DELAY 4",          # 11
        "sclk:",
        "HIGH P0",          # 12 (sample rising)
        "NOP",              # 13
        "IN P2",            # 14
        "DELAY 3",          # 15
        "LOW P0",           # 16 (launch falling)
        "OUT P1",           # 17
        "DELAY 2",          # 18
        "DJNZ R2,sclk",     # 19 (1+1+2+2 = 6 clks low; last iter is 1+1+2+1 = 5 clks)
        "RET",              # 20
    ])
    # First verify setup + clean completion and CS assertion/deassertion.
    s.pins(1)               # fill cycle
    s.pins(1, 0x01, 0x00)   # LOW P0 + LOW P3
    s.pins(1, 0x09, 0x00)   # LDI 0xa5
    for idx, byte in enumerate((0xA5, 0x3C)):
        # idx 0: LDI(1)+CALL(2)+TXLOAD(1)+LDI(1) = 5 clks
        # idx 1: RET(2)+LDI(1)+CALL(2)+TXLOAD(1)+LDI(1) = 7 clks
        if idx == 0:
            s.pins(5, 0x09, 0x00)
        else:
            s.pins(7, 0x0B, 0x00)
        # OUT(1)+DELAY4(4) = 5 clks before first rising edge
        s.pins(5, 0x0B, (byte & 1) << 1)
        for b in range(8):
            cur = ((byte >> b) & 1) << 1
            nxt = ((byte >> (b + 1)) & 1) << 1 if b < 7 else 0
            s.pins(6, 0x0B, 0x01 | cur)  # SCK=1
            s.pins(1, 0x0B, cur)         # SCK=0, before OUT
            s.pins(5 if b < 7 else 4, 0x0B, nxt)  # SCK=0, after OUT
    # RET(2) + HIGH P3(1)
    s.pins(2, 0x0B, 0x00)
    s.pins(1, 0x0B, 0x08)
    s.idle()
    s.status()

    # 4) I2C multi-phase transaction calling i2c_start, i2c_bit, and i2c_stop.
    #    P0=SCL, P1=SDA (open-drain: 1 releases, 0 pulls low).
    s.start("i2c_subroutine", [
        "CALL i2c_start",   # 0
        "LDI R0,0x5a",      # 1
        "TXLOAD R0",        # 2
        "LDI R2,2",         # 3 (2 bits to keep sim compact)
        "next_b:",
        "CALL i2c_bit",     # 4
        "DJNZ R2,next_b",   # 5
        "CALL i2c_stop",    # 6
        "SIGNAL 0x12",      # 7
        "HALT",             # 8
        "i2c_start:",
        "RELEASE P0",       # 9
        "RELEASE P1",       # 10
        "DELAY 4",          # 11
        "LOW P1",           # 12 (START: SDA falls while SCL high)
        "DELAY 4",          # 13
        "LOW P0",           # 14
        "RET",              # 15
        "i2c_bit:",
        "OUT P1",           # 16
        "DELAY 4",          # 17
        "RELEASE P0",       # 18
        "WAIT HI,P0",       # 19 (respects clock stretching)
        "DELAY 4",          # 20
        "LOW P0",           # 21
        "RET",              # 22
        "i2c_stop:",
        "LOW P1",           # 23
        "DELAY 4",          # 24
        "RELEASE P0",       # 25
        "DELAY 4",          # 26
        "RELEASE P1",       # 27 (STOP: SDA rises while SCL high)
        "RET",              # 28
    ], {6: 3})              # open-drain mask: P0 | P1
    s.pins(80, drive=3, mask=0)
    s.idle(event=True)
    s.status()
    s.read(2, 11, 0x12)

    # 5) JTAG reusable TAP helpers calling tap_reset and shift_dr.
    #    P0=TCK, P1=TDI, P2=TDO, P3=TMS.
    s.start("jtag_subroutine", [
        "CALL tap_reset",   # 0
        "CALL shift_dr",    # 1
        "SIGNAL 0x34",      # 2
        "HALT",             # 3
        "tap_reset:",
        "HIGH P3",          # 4 (TMS=1)
        "LDI R2,5",         # 5
        "rst_clk:",
        "LOW P0",           # 6
        "HIGH P0",          # 7
        "DJNZ R2,rst_clk",  # 8
        "LOW P0",           # 9
        "RET",              # 10
        "shift_dr:",
        "LOW P3",           # 11 (TMS=0)
        "HIGH P0",          # 12
        "LOW P0",           # 13
        "HIGH P1",          # 14 (TDI=1)
        "HIGH P0",          # 15
        "LOW P0",           # 16
        "RET",              # 17
    ])
    s.pins(45, drive=0, mask=0)
    s.idle(event=True)
    s.status()
    s.read(2, 11, 0x34)

    # 6) Full 16-deep nested CALL/RET filling every entry of STACK_DEPTH=16.
    nested_16 = []
    for k in range(1, 17):
        nested_16 += [f"CALL n{k}", "SIGNAL 0xAA", "HALT" if k == 1 else "RET", f"n{k}:"]
    nested_16 += ["HIGH P0", "RET"]
    # Wait: clean flat chain with exact return counter via R0
    nested_16 = ["LDI R0,0", "CALL n1", "SIGNAL 0x55", "HALT"]
    for k in range(1, 17):
        nested_16 += [f"n{k}:", "ADDI R0,1"]
        if k < 16:
            nested_16.append(f"CALL n{k+1}")
        else:
            nested_16.append("HIGH P0")
        nested_16.append("RET")
    s.start("call_ret_nested_16", nested_16)
    s.pins(100, drive=0, mask=0)
    s.idle(event=True)
    s.status()
    s.read(2, 11, 0x55)

    # 7) Programmable pin-change trigger mask (CSR 27): P2 rising edge wakes BR EVENT
    #    and asserts IRQ (uo_out[1]).
    s.start("trig_mask_irq", [
        "LDI R0,4",         # bit 2 = P2
        "CSRW R0,27",       # CSR_TRIG_MASK = 0x04
        "CLR 0xff",         # clear stale edges
        "wait_ev:",
        "BR EVENT,got_ev",
        "BR ALWAYS,wait_ev",
        "got_ev:",
        "SIGNAL 0x99",
        "HALT",
    ])
    s.pins(6, drive=0, mask=0)
    s.pins(2, drive=4, mask=0)  # rising edge on P2
    s.pins(12, drive=4, mask=0)
    s.idle(event=True)
    s.status()
    s.read(2, 11, 0x99)

    # 8) Dedicated 512x32 trace buffer (CSR 28..31): record {ts[15:0], pc, samples}
    #    in 1 cycle (even = {pc, samples}, odd = ts[15:0]).
    s.start("trace_buffer_edges", [
        "NOP",              # let initial pad levels settle through 2-FF sync
        "NOP",
        "NOP",
        "LDI R0,0x11",      # bit4=clear, bit0=enable, mode=00 (pin edges)
        "CSRW R0,28",       # CSR_TRACE_CTRL
        "HIGH P0",          # edge 1: samples=0x01
        "NOP",
        "NOP",
        "NOP",
        "HIGH P1",          # edge 2: samples=0x03
        "NOP",
        "NOP",
        "NOP",
        "LOW P0",           # edge 3: samples=0x02
        "NOP",
        "NOP",
        "NOP",
        "HALT",
    ])
    s.pins(25, drive=0, mask=0)
    s.idle()
    s.status()
    s.write(2, 28, 0x00)    # disable trace for clean readback
    s.read(2, 29, 3)        # 3 pin-edge samples captured (trace_ptr == 3)
    s.write(2, 30, 0)       # entry 0 low word ({pc, samples})
    s.read(2, 31, 0x01, 0x00ff)  # low byte = samples (P0=1)
    s.write(2, 30, 1)       # entry 0 high word (ts[15:0])
    s.read(2, 31, 0x0003)   # ts0 = 3 (CSRW->edge0=3 cycles after enable)
    s.write(2, 30, 2)       # entry 1 low word
    s.read(2, 31, 0x03, 0x00ff)  # low byte = samples (P1|P0=3)
    s.write(2, 30, 3)       # entry 1 high word
    s.read(2, 31, 0x0007)   # ts1 = 7 (ts1 - ts0 = 4 exact clocks)
    s.write(2, 30, 4)       # entry 2 low word
    s.read(2, 31, 0x02, 0x00ff)  # low byte = samples (P1=2)
    s.write(2, 30, 5)       # entry 2 high word
    s.read(2, 31, 0x000b)   # ts2 = 11 (ts2 - ts1 = 4 exact clocks)

    # 9) Trace buffer stop-on-full (wrap=0) and ring wrap (wrap=1) across 512 entries.
    s.start("trace_full_and_wrap", [
        "LDI R0,0x19",      # bit4=clear, mode=10 (every cycle), wrap=0, en=1
        "CSRW R0,28",       # CSR_TRACE_CTRL
        "DELAY 520",        # >512 cycles -> fills buffer and freezes at 511
        "HALT",
    ])
    s.pins(530, drive=0, mask=0)
    s.idle()
    s.status()
    s.write(2, 28, 0x00)
    s.read(2, 29, 0x81ff)        # trace_full=1, trace_ptr=511
    s.write(2, 30, 0)
    s.read(2, 31, 0x0200, 0xff00)  # entry 0 preserved (pc=2, DELAY 520)

    # Same program with wrap=1 (0x1B): wraps past 511 cleanly.
    s.start("trace_wrap_mode", [
        "LDI R0,0x1b",      # bit4=clear, mode=10 (every cycle), wrap=1, en=1
        "CSRW R0,28",
        "DELAY 520",        # 520 writes -> wraps once (520 - 512 = 8)
        "HALT",
    ])
    s.pins(530, drive=0, mask=0)
    s.idle()
    s.status()
    s.write(2, 28, 0x00)
    s.read(2, 29, 0x8008, 0x8000)  # trace_full=1 after wrapping

    # 10) Trace buffer stall-only mode (mode=01): records only stalled cycles.
    s.start("trace_stall_mode", [
        "LDI R0,0x15",      # bit4=clear, mode=01 (stalls), wrap=0, en=1
        "CSRW R0,28",
        "NOP",              # pc=2 (no stall)
        "DELAY 5",          # pc=3 (4 stalled cycles + 1 retire)
        "NOP",              # pc=4 (no stall)
        "HALT",             # pc=5
    ])
    s.pins(15, drive=0, mask=0)
    s.idle()
    s.status()
    s.write(2, 28, 0x00)
    s.read(2, 29, 4)               # exactly 4 stalled cycles logged
    s.write(2, 30, 0)
    s.read(2, 31, 0x0300, 0xff00)  # pc=3 (DELAY 5)

    # 11) stream_tx DMA from high DMEM address (PROF_BASE=600, above old 255 limit).
    tx_hi = profile(mask=1, pins=0, code=0, period=6, size=8, base=600)
    s.start("stream_tx_high_dmem_base", [
        "LDI R0,88",        # 600 = 0x0258 = (2 << 8) + 88
        "LHI R0,2",
        "LDI R1,0xA5",
        "ST R1,R0,0",       # DMEM[600] = 0x00A5
        "START TX,0",
        "JOIN",
        "HALT",
    ], tx_hi)
    s.pins(8, drive=0, mask=0)  # fill + 4 setup + 3 PRIME cycles
    # 8 LSB-first bits of 0xA5 (1,0,1,0,0,1,0,1), 6 clks each
    for b in range(8):
        s.pins(6, 1, (0xA5 >> b) & 1, drive=0)
    s.pins(2, drive=0, mask=0)  # trailing JOIN/HALT cycles
    s.idle()
    s.status(stream=True)

    # 12) stream_tx > 256 words (4,112 bits = 257 words) verifying index[ADDR_W+3:4]
    #     reads DMEM[256] instead of wrapping back to DMEM[0].
    tx_long = profile(mask=1, pins=0, code=0, period=4, size=4112, base=0)
    s.start("stream_tx_over_256_words", [
        "LDI R0,0",
        "LDI R1,0x34",
        "LHI R1,0x12",
        "ST R1,R0,0",       # DMEM[0]   = 0x1234 (wrap sentinel)
        "LDI R0,0",
        "LHI R0,1",         # R0 = 256
        "LDI R1,0x5A",
        "LHI R1,0xA5",
        "ST R1,R0,0",       # DMEM[256] = 0xA55A (checked at bits 4096..4111)
        "START TX,0",
        "JOIN",
        "HALT",
    ], tx_long)
    s.pins(13, drive=0, mask=0)         # fill + 9 setup + START + 2 PRIME cycles
    s.pins(4096 * 4, drive=0, mask=0)   # skip words 0..255
    for b in range(16):
        s.pins(4, 1, (0xA55A >> b) & 1, drive=0)
    s.pins(2, drive=0, mask=0)          # trailing JOIN/HALT cycles
    s.idle()
    s.status(stream=True)

    # 13) stream_rx > 256 words (4,112 bits = 257 words) verifying index[ADDR_W+3:4]
    #     writes word 256 into DMEM[256] without overwriting DMEM[0].
    rx_long = profile(mask=0, pins=0, code=0, period=4, sample=2, trigger=0,
                      size=4112, base=0)
    s.start("stream_rx_over_256_words", [
        "LDI R0,0",
        "LDI R1,0x34",
        "LHI R1,0x12",
        "ST R1,R0,0",       # DMEM[0]   = 0x1234 (must survive intact)
        "LDI R0,0",
        "LHI R0,1",         # R0 = 256
        "LDI R1,0xFF",
        "LHI R1,0xFF",
        "ST R1,R0,0",       # DMEM[256] = 0xFFFF (must become 0xA55A)
        "START RX,0",
        "JOIN",
        "HALT",
    ], rx_long)
    # 9 setup + START + RX_ARM_RX (11 clks), then bit 0 starts at phase=1 (3 clks),
    # bits 1..4095 take 4 clks each; pin_bank adds 2 sync clks so shift drive 2 clks early.
    s.pins(9 + 3 + 4095 * 4, drive=0, mask=0)
    for b in range(16):
        s.pins(4, drive=(0xA55A >> b) & 1, mask=0)
    s.pins(8, drive=0, mask=0)
    s.idle()
    s.status(stream=True)
    s.write(2, 24, 0)       # data_page = 0
    s.read(1, 0, 0x0000)    # DMEM[0] received zeros (no wrap overwrite of 0xA55A)
    s.write(2, 24, 4)       # data_page = 1 (DMEM[256..511])
    s.read(1, 0, 0xA55A)    # DMEM[256] captured exact tail word 0xA55A
    s.write(2, 24, 0)       # restore data_page = 0

    # 14) Trace buffer combined mode=11 (edges | stalls): captures both a pure
    #     pin edge cycle (during NOPs) and pure stalled DELAY cycles.
    s.start("trace_edges_or_stalls_mode", [
        "NOP",
        "NOP",
        "NOP",
        "LDI R0,0x1d",      # bit4=clear, mode=11 (edges|stalls), wrap=0, en=1
        "CSRW R0,28",
        "HIGH P0",          # 1 pin edge logged while 2-FF sync settles
        "NOP",
        "NOP",
        "NOP",
        "DELAY 4",          # 3 stalled cycles logged (retire cycle not stalled)
        "HALT",
    ])
    s.pins(20, drive=0, mask=0)
    s.idle()
    s.status()
    s.write(2, 28, 0x00)
    s.read(2, 29, 4)        # 1 edge + 3 stalled cycles = 4 entries
    s.write(2, 30, 0)
    s.read(2, 31, 0x01, 0x00ff)  # entry 0 captured P0=1 edge
    s.write(2, 30, 2)
    s.read(2, 31, 0x0901)        # entry 1 low word: DELAY 4 stall (pc=9, P0=1)

    # 15) Exact top-of-DMEM boundary (base=1023, size=16 -> end_address == 16384).
    tx_top = profile(mask=1, pins=0, code=0, period=4, size=16, base=1023)
    s.start("stream_tx_top_dmem_word", [
        "LDI R0,0xFF",      # 1023 = 0x03FF
        "LHI R0,0x03",
        "LDI R1,0x5A",
        "LHI R1,0xA5",
        "ST R1,R0,0",       # DMEM[1023] = 0xA55A
        "START TX,0",
        "JOIN",
        "HALT",
    ], tx_top)
    s.pins(9, drive=0, mask=0)  # fill + 5 setup + START + 2 PRIME cycles
    for b in range(16):
        s.pins(4, 1, (0xA55A >> b) & 1, drive=0)
    s.pins(2, drive=0, mask=0)
    s.idle()
    s.status(stream=True)

    # 16) Directed coverage closure: SUB/AND/OR/NOT across R4-R9/R11-R14,
    #     BIT RUNCLR/TAG, BR C/SAMPLE/!SAMPLE/DONE/LATE/PARITY/EVENT/!EVENT
    #     (both taken and not-taken), and DMEM page 3 interior (word 900).
    cov_cfg = profile(mask=1, pins=0x10, code=0, period=20, sample=10, stuff=3) | {8: 2}
    s.start("isa_full_alu_br_bit_coverage", [
        # ALU SUB, AND, OR, NOT + hit all remaining ALU/SHIFT dst regs (R4..R9, R11..R14)
        "LDI R4,0x0F",
        "LDI R5,0x03",
        "SUB R4,R5",        # R4 = 0x0C, C=1
        "BR C,ok_c",        # C taken
        "HALT",
        "ok_c:",
        "LDI R6,0xAA",
        "LDI R7,0x0F",
        "AND R6,R7",        # R6 = 0x0A
        "LDI R8,0xF0",
        "LDI R9,0x05",
        "OR R8,R9",         # R8 = 0xF5
        "LDI R11,0x00",
        "LDI R12,0x55",
        "NOT R11,R12",      # R11 = 0xFFAA
        "LDI R13,0x01",
        "LDI R14,0x01",
        "ADD R13,R14",      # R13 = 2, C=0
        "BR C,bad_c",       # C not taken
        "MOV R5,R4",        # dst = R5
        "MOV R7,R6",        # dst = R7
        "MOV R9,R8",        # dst = R9
        "MOV R12,R11",      # dst = R12
        "MOV R14,R13",      # dst = R14
        # BR !EVENT (taken) and BR EVENT (not taken) with no edges
        "CLR 0xFF",
        "BR EVENT,bad_c",
        "BR !EVENT,ok_ev",
        "bad_c:",
        "HALT",
        "ok_ev:",
        # BR !EVENT (not taken) when an edge is pending (WAIT/drive on P1)
        "WAIT HI,P1",
        "BR !EVENT,bad_ev2",
        # BR PARITY (not taken, then taken)
        "PARCLR",
        "BR PARITY,bad_ev2",
        "LDI R0,1",
        "TXLOAD R0",
        "OUT P0",           # parity -> 1
        "BR PARITY,ok_par",
        "bad_ev2:",
        "HALT",
        "ok_par:",
        # BR LATE (not taken, then forced taken via AT 1)
        "BR LATE,bad_late",
        "AT 1",             # age >> 1 -> sets late=1
        "BR LATE,ok_late",
        "bad_late:",
        "HALT",
        "ok_late:",
        # BR DONE (not taken when stream_done=0)
        "BR DONE,bad_done",
        # BIT RUNCLR & TAG + BR SAMPLE / !SAMPLE (not taken & taken on 0, then 1)
        "ARM 0",
        "LDI R0,0",
        "CELL R0",          # samples P1=0
        "TAG R14",          # R14 = run_length
        "RUNCLR",           # clear run_length
        "BR SAMPLE,bad_done",    # SAMPLE=0 -> not taken
        "BR !SAMPLE,ok_ns",      # !SAMPLE -> taken
        "bad_done:",
        "DISARM",
        "HALT",
        "ok_ns:",
        "LDI R0,1",
        "CELL R0",          # samples P1=1 (external drive=2)
        "BR !SAMPLE,bad_s2",     # !SAMPLE -> not taken
        "BR SAMPLE,ok_s2",       # SAMPLE=1 -> taken
        "bad_s2:",
        "DISARM",
        "HALT",
        "ok_s2:",
        "DISARM",
        # DMEM page 3 interior (word 900 = 0x0384)
        "LDI R0,0x84",
        "LHI R0,0x03",
        "LDI R1,0x5A",
        "LHI R1,0xC3",
        "ST R1,R0,0",
        "LD R12,R0,0",      # R12 = 0xC35A
        "SIGNAL 0x6D",
        "HALT",
    ], cov_cfg)
    s.pins(28, drive=0, mask=0)   # ALU + CLR + BR EVENT/!EVENT
    s.pins(4, drive=2, mask=0)    # P1 rising edge -> WAIT HI,P1 passes & EVENT pending
    s.pins(30, drive=0, mask=0)   # BR !EVENT(nt) + PARITY + LATE + DONE(nt) + first CELL(0)
    s.pins(45, drive=2, mask=0)   # second CELL(1) + BR SAMPLE(t)/!SAMPLE(nt) + DMEM + HALT
    s.idle(event=True)
    s.status()
    s.read(2, 11, 0x6D)
    s.write(2, 24, 12)      # data_page = 3 (DMEM[768..1023])
    s.read(1, 132, 0xC35A)  # 768 + 132 = 900
    s.write(2, 24, 0)

    # 17) Directed coverage closure: MSB-first stream_tx (PROF_ORDER=1)
    #     and MSB-first stream_rx (PROF_ORDER=1), plus BR DONE taken.
    tx_msb = profile(mask=1, pins=0, code=0, order=1, period=4, size=16, base=0)
    s.start("stream_tx_msb_first", [
        "START TX,0",
        "JOIN",
        "BR DONE,ok_done",
        "HALT",
        "ok_done:",
        "SIGNAL 0x44",
        "HALT",
    ], tx_msb, {0: 0xA53C})
    s.pins(4, drive=0, mask=0)          # fill + START + 2 PRIME cycles
    for b in range(15, -1, -1):         # MSB-first: bit 15 down to bit 0
        s.pins(4, 1, (0xA53C >> b) & 1, drive=0)
    s.pins(5, drive=0, mask=0)          # JOIN + BR DONE(2) + SIGNAL + HALT
    s.idle(event=True)
    s.status(stream=True)
    s.read(2, 11, 0x44)

    rx_msb = profile(mask=0, pins=0, code=0, order=1, period=4, sample=2,
                     trigger=0, size=16, base=0)
    s.start("stream_rx_msb_first", [
        "START RX,0",
        "JOIN",
        "HALT",
    ], rx_msb)
    for b in range(15, -1, -1):         # MSB-first: bit 15 down to bit 0
        s.pins(4, drive=(0xA53C >> b) & 1, mask=0)
    s.pins(12, drive=0, mask=0)
    s.idle()
    s.status(stream=True)
    s.read(1, 0, 0xA53C)

    # 18) Side-set GPIO execution (OP_GPIO insn[1:0] + CSR 7[3:1]):
    #     simultaneous dual-pin updates, GET+side-set, open-drain side-set,
    #     and primary-pin priority when side_pin == pin.
    s.start("side_set_gpio_simultaneous", [
        "HIGH P0,SIDE=1",       # 0: P0=1 and P2=1 on the exact same edge
        "LOW P0,SIDE=0",        # 1: P0=0 and P2=0 on the exact same edge
        "GET P1,R3,SIDE=1",     # 2: sample P1 while driving P2=1
        "RELEASE P0,SIDE=0",    # 3: release P0 while driving P2=0
        "LDI R0,0",             # 4: switch side_pin = P0 (alias test)
        "CSRW R0,7",            # 5
        "LOW P0,SIDE=1",        # 6: primary P0=0 beats SIDE=1 on P0
        "LDI R0,4",             # 7: open-drain on P2
        "CSRW R0,6",            # 8
        "LDI R0,4",             # 9: side_pin = P2 (2 << 1)
        "CSRW R0,7",            # 10
        "HIGH P0,SIDE=1",       # 11: P0=1 driven, P2 Hi-Z (open-drain)
        "LOW P0,SIDE=0",        # 12: P0=0 driven, P2=0 driven low
        "HALT",                 # 13
    ], {7: 2 << 1})             # side_pin = P2
    s.pins(1, drive=0)               # fill cycle
    s.pins(1, 0x05, 0x05, drive=0)   # 0: P0=1, P2=1 simultaneously
    s.pins(1, 0x05, 0x00, drive=0)   # 1: P0=0, P2=0 simultaneously
    s.pins(1, 0x05, 0x04, drive=2)   # 2: GET P1 while P2=1
    s.pins(1, 0x04, 0x00, drive=0)   # 3: P0 released, P2=0
    s.pins(2, 0x04, 0x00, drive=0)   # 4..5: LDI + CSRW
    s.pins(1, 0x05, 0x00, drive=0)   # 6: alias -> P0=0 wins over SIDE=1
    s.pins(4, 0x05, 0x00, drive=0)   # 7..10: set open_drain + side_pin
    s.pins(1, 0x01, 0x01, drive=0)   # 11: P0=1, P2 Hi-Z (open-drain!)
    s.pins(1, 0x05, 0x00, drive=0)   # 12: P0=0, P2=0 pulled low
    s.idle()
    s.status()

    # 19) Side-set pin-ownership conflict fault: GET on free P1 with SIDE=0
    #     targeting stream-owned P0 must raise FAULT_CONFLICT (cause=2).
    tx_ss = profile(mask=1, period=6, size=16, code=0)
    s.start("side_set_conflict_fault", [
        "START TX,0",
        "GET P1,R3,SIDE=0",
        "HALT",
    ], tx_ss | {7: 0}, {0: 0})
    s.pins(10, drive=0, mask=0)
    s.idle(event=True)
    s.status(cause=2)

    # 20) Unified 512x32 trace record {ts[15:0], pc[7:0], samples[7:0]} with
    #     free-running 16-bit timestamp (div=00 /1) and back-to-back single-cycle
    #     edge capture (zero drops, exact +1 clock delta).
    s.start("trace_ts_delta_div1", [
        "NOP",
        "NOP",
        "NOP",
        "LDI R0,0x11",      # clear=1, div=00(/1), mode=00(edges), en=1
        "CSRW R0,28",
        "HIGH P0",          # edge 0: P0=1 (t0)
        "HIGH P1",          # edge 1: P1|P0=3 (t0+1, back-to-back!)
        "LOW P0",           # edge 2: P1=2 (t0+2, back-to-back!)
        "NOP",              # 4 NOPs -> 5 cycles from edge 2 to edge 3
        "NOP",
        "NOP",
        "NOP",
        "HIGH P2",          # edge 3: P2|P1=6 (t0+7)
        "NOP",
        "NOP",
        "NOP",
        "HALT",
    ])
    s.pins(24, drive=0, mask=0)
    s.idle()
    s.status()
    s.write(2, 28, 0x00)        # disable trace for clean readback
    s.read(2, 29, 0x0004)       # trace_ptr=4, trace_ts_ovf=0, trace_full=0
    for idx, exp_samp, exp_ts in [(0, 0x01, 3), (1, 0x03, 4), (2, 0x02, 5), (3, 0x06, 10)]:
        s.write(2, 30, 2 * idx)
        s.read(2, 31, exp_samp, 0x00ff)
        s.write(2, 30, 2 * idx + 1)
        s.read(2, 31, exp_ts)

    # 21) Free-running 16-bit timestamp rollover (0xFFFF -> 0x0000) sets sticky
    #     CSR 29[14] (trace_ts_ovf), cleared by CSR 28[4], plus prescalers
    #     div=01 (/16), div=10 (/256), and div=11 (/4096) in CSR 28[6:5].
    s.start("trace_ts_ovf_and_prescalers", [
        "NOP",
        "NOP",
        "NOP",
        "LDI R0,0x11",      # clear=1, div=00(/1), edges, en=1
        "CSRW R0,28",
        "HIGH P0",          # edge 0 (before >65536-cycle loop)
        "LDI R1,17",        # 17 iterations
        "loop:",
        "DELAY 3900",       # 17 * 3900 + loop overhead > 65536 cycles
        "DJNZ R1,loop",
        "HIGH P1",          # edge 1 -> after 16-bit wrap, sets trace_ts_ovf=1
        "NOP",
        "NOP",
        "NOP",
        "HALT",
    ])
    s.pins(66400, drive=0, mask=0)
    s.idle()
    s.status()
    s.write(2, 28, 0x00)
    s.read(2, 29, 0x4002)       # trace_ts_ovf=1 (bit 14), trace_ptr=2
    s.write(2, 30, 2)
    s.read(2, 31, 0x03, 0x00ff) # edge 1 low byte = samples=0x03
    s.write(2, 30, 3)
    s.read(2, 31, 802)          # (3 + 1 + 16*3902 + 3901 + 1) mod 65536 = 802
    s.write(2, 28, 0x10)        # clear strobe clears ptr, full, ts, AND ts_ovf
    s.read(2, 29, 0x0000)

    # Same 66,338-cycle run with CSR 28[7]=1 (trace_ts_sat): clamps at 0xFFFF
    # and still latches sticky trace_ts_ovf (CSR 29[14]).
    s.start("trace_ts_sat_mode", [
        "NOP",
        "NOP",
        "NOP",
        "LDI R0,0x91",      # sat=1, clear=1, div=00(/1), edges, en=1
        "CSRW R0,28",
        "HIGH P0",
        "LDI R1,17",
        "loop:",
        "DELAY 3900",
        "DJNZ R1,loop",
        "HIGH P1",
        "NOP",
        "NOP",
        "NOP",
        "HALT",
    ])
    s.pins(66400, drive=0, mask=0)
    s.idle()
    s.status()
    s.write(2, 28, 0x80)
    s.read(2, 29, 0x4002)       # trace_ts_ovf=1 (bit 14), trace_ptr=2
    s.write(2, 30, 2)
    s.read(2, 31, 0x03, 0x00ff) # edge 1 low byte = samples=0x03
    s.write(2, 30, 3)
    s.read(2, 31, 0xffff)       # clamped at 0xFFFF (did not wrap)
    s.write(2, 28, 0x10)
    s.read(2, 29, 0x0000)

    # Exercise prescalers div=01 (/16), div=10 (/256), div=11 (/4096) with real
    # tick increments (not just no-early-tick checks).
    for div_bits, gap_code, wait_cyc, exp_ts in [
        (1, ["DELAY 48"], 68, 3),
        (2, ["DELAY 520"], 540, 2),
        (3, ["LDI R1,2", "loop:", "DELAY 4095", "DJNZ R1,loop"], 8220, 2),
    ]:
        ctrl_val = 0x11 | (div_bits << 5)
        s.start(f"trace_ts_div_{div_bits}", [
            "NOP",
            "NOP",
            "NOP",
            f"LDI R0,{ctrl_val}",
            "CSRW R0,28",
            "HIGH P0",
            *gap_code,
            "HIGH P1",
            "NOP",
            "NOP",
            "NOP",
            "HALT",
        ])
        s.pins(wait_cyc, drive=0, mask=0)
        s.idle()
        s.status()
        s.write(2, 28, div_bits << 5)
        s.read(2, 29, 0x0002)   # 2 edges, trace_ts_ovf=0
        s.write(2, 30, 2)
        s.read(2, 31, 0x03, 0x00ff)
        s.write(2, 30, 3)
        s.read(2, 31, exp_ts)

    # Lowering trace_ts_div live (without clear=1) while trace_pre > new limit
    # must fire immediately via >= instead of wrapping through 4095.
    s.start("trace_ts_div_live_lower", [
        "NOP",
        "NOP",
        "NOP",
        "LDI R0,0x71",      # clear=1, div=3(/4096), edges, en=1
        "CSRW R0,28",
        "HIGH P0",          # edge 0 at ts=0
        "DELAY 40",         # trace_pre advances past 15 (<4095, ts stays 0)
        "LDI R0,0x21",      # clear=0, div=1(/16), edges, en=1
        "CSRW R0,28",       # trace_pre >= 15 -> ticks immediately on next clk
        "HIGH P1",          # edge 1 must observe ts=1 (not 0)
        "NOP",
        "NOP",
        "NOP",
        "HALT",
    ])
    s.pins(65, drive=0, mask=0)
    s.idle()
    s.status()
    s.write(2, 28, 0x20)
    s.read(2, 29, 0x0002)
    s.write(2, 30, 1)
    s.read(2, 31, 0)        # edge 0 ts = 0
    s.write(2, 30, 3)
    s.read(2, 31, 1)        # edge 1 ts = 1 (immediate tick after lowering div)

    # Final entry (511) written at exact ts=0xFFFF with wrap=0 must freeze
    # cleanly with trace_full=1 and trace_ts_ovf=0 (no spurious overflow pulse).
    s.start("trace_ts_last_entry_no_ovf", [
        "LDI R0,0x11",      # clear=1, div=0(/1), mode=00(edges), wrap=0, en=1
        "CSRW R0,28",
        "LDI R1,16",
        "loop:",
        "DELAY 4061",
        "DJNZ R1,loop",
        "DELAY 14",
        "LDI R0,0x09",      # clear=0, div=0(/1), mode=10(all), wrap=0, en=1
        "CSRW R0,28",
        "DELAY 520",        # fills entries 0..511; entry 511 lands at ts=0xFFFF
        "HALT",
    ])
    s.pins(65560, drive=0, mask=0)
    s.idle()
    s.status()
    s.write(2, 28, 0x00)
    s.read(2, 29, 0x81ff)   # trace_full=1, trace_ts_ovf=0, trace_ptr=511
    s.write(2, 30, 1023)    # entry 511 high word (ts[15:0])
    s.read(2, 31, 0xffff)   # exact max valid timestamp 0xFFFF

    # 22) Post-signoff RTL audit regression tests (BUG-28 through BUG-33):
    #     - BUG-28: Manchester RX period=4 rejected when correct!=0, accepted when correct=0
    #     - BUG-29: RX_END_ZERO rejects tail=1 with period>=32768 (no 16-bit hang)
    #     - BUG-30: Resync period wrap near 16'hFFFF rejected in stream_rx and bit_engine
    #     - BUG-31: crc_step() preserves crc when width==0 or width>32 (no silent zero)
    #     - BUG-32: stuff==1 rejected in both stream_tx and stream_rx (no infinite stuff loop)
    #     - BUG-33: Non-Manchester RX rejects sample==0 (bit 0 starts at phase=1)
    def rx_invalid_case(name, cfg):
        s.start(name, ["START RX,0", "JOIN", "HALT"], config=profile(**cfg))
        s.pins(12, drive=0, mask=0)
        s.idle()
        s.status(stream=True, error=1)
        s.read(2, 20, 3)        # stream_error=1, stream_done=1

    rx_invalid_case("stream_rx_manch_p4_correct_err",
                    dict(code=2, period=4, correct=1, size=4, base=0, pins=0x10))
    rx_invalid_case("stream_rx_tail_period_ovf_err",
                    dict(code=0, period=32768, sample=16384, tail=1, size=4, base=0, pins=0x10))
    rx_invalid_case("stream_rx_resync_period_max_err",
                    dict(code=0, period=65535, sample=32768, correct=1, size=4, base=0, pins=0x10))
    rx_invalid_case("stream_rx_stuff_one_err",
                    dict(code=0, period=8, sample=4, stuff=1, size=4, base=0, pins=0x10))
    rx_invalid_case("stream_rx_sample_zero_err",
                    dict(code=0, period=8, sample=0, size=4, base=0, pins=0x10))

    # BUG-28 positive boundary: Manchester RX period=4 with correct=0 succeeds cleanly.
    s.start("stream_rx_manch_p4_fixed_ok",
            ["NOP", "NOP", "START RX,0", "JOIN", "HALT"],
            config=profile(code=2, period=4, correct=0, size=4, base=0, pins=0x210, trigger=2))
    s.pins(8, drive=0, mask=0)
    # Drive Manchester bits [1,0,1,0] (LSB first -> first_word = 0x0005) on P1 (bit 1) with P2 valid.
    for val in [0, 0, 1, 1, 1, 1, 0, 0, 0, 0, 1, 1, 1, 1, 0, 0]:
        s.pins(1, drive=(val << 1) | 4, mask=0)
    s.pins(12, drive=0, mask=0)
    s.idle()
    s.status(stream=True, error=0)
    s.read(2, 20, 1)            # stream_done=1, stream_error=0
    s.read(2, 21, 0x0005)       # first_word == 0b0101

    # BUG-32 TX: stuff==1 rejected cleanly by stream_tx.
    s.start("stream_tx_stuff_one_err",
            ["START TX,0", "JOIN", "HALT"],
            config=profile(code=0, period=8, stuff=1, size=8, base=0, mask=1),
            memory={0: 0x00AA})
    s.pins(12, drive=0, mask=0)
    s.idle()
    s.status(stream=True, error=1)
    s.read(2, 20, 3)            # stream_error=1, stream_done=1

    # BUG-30 bit_engine: period=65535, correct=10 triggers FAULT_CELL (cause=4).
    s.start("bit_engine_resync_period_ovf_fault",
            ["ARM 0", "HALT"],
            config=profile(mask=1, pins=0x10, period=65535, sample=32768, correct=10))
    s.pins(12, drive=0, mask=0)
    s.idle(event=True)
    s.status(cause=4)

    # BUG-31 crc_step: width=33 preserves seeded CRC (never silently zeroes it).
    s.start("bit_engine_crc_bad_width_safe",
            ["CRCINIT", "LDI R0,1", "CRCBIT R0", "HALT"],
            config=profile(crc=33, seed=0xABCD1234, poly=0x04C11DB7))
    s.pins(12, drive=0, mask=0)
    s.idle()
    s.status()
    s.read(2, 16, 0x1234)       # active_crc low word preserved
    s.read(2, 17, 0xABCD)       # active_crc high word preserved



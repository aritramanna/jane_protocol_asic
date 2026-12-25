"""Corner cases that exercise resource ownership and error containment."""
from vectors import profile


def control(s):
    s.start("host_readback", ["HALT"], {6: 0x45}, {255: 0x1234})
    s.idle()
    s.read(2, 6, 0x45)
    s.row("partial", 0x01FFBEEF)  # CS raised after the first 31 clocks
    s.read(1, 255, 0x1234)
    for slot in range(4):
        addr = (slot+1)*32 + 31
        s.write(2, addr, 0x8000 | slot)
        s.read(2, addr, 0x8000 | slot)

    s.start("host_halt_and_restart", ["HIGH P2", "BR ALWAYS,spin", "spin:",
            "BR ALWAYS,spin", "HALT"])
    s.pins(3, 4, 4)
    s.write(0, 0, 0)  # running writes are ignored
    s.write(3, 0, 0)
    s.idle()
    s.read(0, 0, 0x4280)
    s.write(2, 0, 3)
    s.write(3, 0, 1)
    s.idle()
    s.status()

    s.start("reset_mid_shift", ["LOW P0", "DELAY 4095", "HALT"])
    s.pins(15, 1)
    s.row("reset")
    s.idle()
    s.status()

    tx = profile(mask=1, period=6, size=16, code=2)
    s.start("reset_mid_packet", ["START TX,0", "JOIN", "HALT"], tx, {0: 0})
    s.pins(3)
    s.pins(3, 1, 1)
    s.row("reset")
    s.idle()
    s.status()

    for name, code, config, cause in [
        ("packet_overflow", ["LDI R0,255", "ST R1,R0,1"], {}, 3),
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

    for name, config in [("overflow", profile(period=6, size=17, base=255)),
                         ("period", profile(period=2, size=8)),
                         ("empty", profile(period=6))]:
        s.start("stream_bad_" + name, ["START TX,0", "JOIN", "HALT"], config)
        s.pins(3)
        s.idle()
        s.status(stream=True, error=1)

    # Check both early and late falling-edge resynchronization by observing
    # when the engine switches from the first recessive bit to dominant.
    cfg = profile(mask=1, pins=0x10, period=120, sample=96, correct=8)
    for offset in (-1, 0, 4):
        code = ["LDI R0,1", "ARM 0", "CELL R0", "CELL R1", "DISARM", "HALT"]
        s.start(f"can_resync_{offset}", code, cfg)
        s.pins(2, drive=2)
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
    s.pins(1)               # CALL pulse
    s.pins(1, 1, 1)         # HIGH P0
    s.pins(1, 1, 0)         # LOW P0
    s.pins(1, 1, 0)         # RET
    s.pins(1, 1, 0)         # CALL pulse
    s.pins(1, 1, 1)         # HIGH P0
    s.pins(1, 1, 0)         # LOW P0
    s.pins(1, 1, 0)         # RET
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
    s.pins(1)                        # CALL f1
    s.pins(1, 0x01, 0x01)            # f1: HIGH P0
    s.pins(1, 0x01, 0x01)            # f1: CALL f2
    s.pins(1, 0x03, 0x03)            # f2: HIGH P1
    s.pins(1, 0x03, 0x03)            # f2: CALL f3
    s.pins(1, 0x07, 0x07)            # f3: HIGH P2
    s.pins(1, 0x07, 0x07)            # f3: CALL f4
    s.pins(1, 0x07, 0x06)            # f4: TOGGLE P0
    s.pins(1, 0x07, 0x06)            # f4: RET -> 14
    s.pins(1, 0x07, 0x02)            # f3: LOW P2
    s.pins(1, 0x07, 0x02)            # f3: RET -> 10
    s.pins(1, 0x07, 0x00)            # f2: LOW P1
    s.pins(1, 0x07, 0x00)            # f2: RET -> 6
    s.pins(1, 0x07, 0x00)            # f1: LOW P0
    s.pins(1, 0x07, 0x00)            # f1: RET -> 1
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
    s.pins(2)               # LDI R2,3 + CALL blink
    for i in range(3):
        s.pins(1, 1, 1)     # HIGH P0
        s.pins(1, 1, 0)     # LOW P0
        s.pins(1, 1, 0)     # RET
        s.pins(1, 1, 0)     # DJNZ
        if i < 2:
            s.pins(1, 1, 0) # CALL blink
    s.idle()
    s.status()

    # Stack fault cases: overflow (depth 5), underflow (RET on empty stack),
    # and reset clearing the return stack pointer.
    for name, code, cause in [
        ("call_overflow", [
            "CALL a", "a:", "CALL b", "b:", "CALL c", "c:",
            "CALL d", "d:", "CALL e", "e:", "HALT",
        ], 6),
        ("ret_underflow", ["RET", "HALT"], 6),
    ]:
        s.start(name, code)
        s.pins(20, mask=0)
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
        "DELAY 58",         # 13
        "DJNZ R2,bit",      # 14 (1+58+1 = 60 clks/bit)
        "HIGH P0",          # 15 (stop)
        "DELAY 58",         # 16
        "RET",              # 17
    ])
    s.pins(1, 1, 1)         # HIGH P0 + LDI 'O'
    for idx, byte in enumerate((0x4F, 0x4B, 0x0A)):
        # CALL(1) + TXLOAD(1) + LDI(1) + LOW(1)
        s.pins(4, 1, 1)
        # Start bit: 60 clks
        s.pins(60, 1, 0)
        # 8 data bits LSB-first: 60 clks each
        for b in range(8):
            s.pins(60, 1, (byte >> b) & 1)
        # Stop bit: 60 clks (DELAY 58 + RET(1) + next LDI/HALT(1))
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
        "DELAY 3",          # 18
        "DJNZ R2,sclk",     # 19
        "RET",              # 20
    ])
    # First verify setup + clean completion and CS assertion/deassertion.
    s.pins(1, 0x01, 0x00)   # LOW P0 + LOW P3
    s.pins(1, 0x09, 0x00)   # LDI 0xa5
    for idx, byte in enumerate((0xA5, 0x3C)):
        # idx 0: LDI(1)+CALL(1)+TXLOAD(1)+LDI(1) = 4 clks
        # idx 1: RET(1)+LDI(1)+CALL(1)+TXLOAD(1)+LDI(1) = 5 clks
        if idx == 0:
            s.pins(4, 0x09, 0x00)
        else:
            s.pins(5, 0x0B, 0x00)
        # OUT(1)+DELAY4(4) = 5 clks before first rising edge
        s.pins(5, 0x0B, (byte & 1) << 1)
        for b in range(8):
            cur = ((byte >> b) & 1) << 1
            nxt = ((byte >> (b + 1)) & 1) << 1 if b < 7 else 0
            s.pins(6, 0x0B, 0x01 | cur)  # SCK=1
            s.pins(1, 0x0B, cur)         # SCK=0, before OUT
            s.pins(5, 0x0B, nxt)         # SCK=0, after OUT
    # RET(1) + HIGH P3(1)
    s.pins(1, 0x0B, 0x00)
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
    s.pins(65, drive=3, mask=0)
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
    s.pins(32, drive=0, mask=0)
    s.idle(event=True)
    s.status()
    s.read(2, 11, 0x34)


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


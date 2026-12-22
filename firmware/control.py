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


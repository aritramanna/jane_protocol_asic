"""Golden line codes and packet tests. These models operate on complete
bit lists, independently from the RTL's clocked states and memory interface.
"""
from binascii import crc32
from vectors import bits, words, profile, pack


def wire_bytes(data):
    return [bit for byte in data for bit in bits(byte)]


def reflect_crc(data, width, polynomial):
    state = (1 << width) - 1
    for bit in data:
        invert = bit ^ (state & 1)
        state >>= 1
        if invert:
            state ^= polynomial
    return state ^ ((1 << width) - 1)


def usb_encode(packet, bad_stuff=False):
    line = 1
    run = 0
    levels = []
    for bit in packet:
        if not bit:
            line ^= 1
        levels.append(1 if line else 2)
        run = run + 1 if bit else 0
        if run == 6:
            if not bad_stuff:
                line ^= 1
            levels.append(1 if line else 2)
            run = 0
    return levels


def manchester(packet):
    return [sample for bit in packet for sample in (1-bit, bit)]


def check_ram(s, data):
    for addr, value in enumerate(words(data)):
        s.read(1, addr, value)
    s.read(2, 14, (len(data) + 7) // 8)


def transmit(s, name, settings, payload, trace):
    program = ["START TX,0", "JOIN", "HALT"]
    s.start(name, program, settings, dict(enumerate(words(payload))))
    s.pins(3)
    for ticks, oe, level in trace:
        s.pins(ticks, oe, level)
    s.pins(2)
    s.idle()
    s.status(stream=True)


def usb(s):
    # Pair P0/P1 represents J=01, K=10. P2 is transceiver drive enable.
    common = dict(code=5, period=40, sample=20, correct=1, stuff=6)
    tail = dict(mask=7, a=4, a_time=80, b=5, b_time=40)
    data_crc = dict(crc=80, poly=0xA001, seed=65535, xor=65535,
                    residue=0xB001, check=1)
    directed = [b"", b"\xff", b"\x00\x80\x7f", b"\xff"*8]
    for data in directed + [s.rng.randbytes(n) for n in (2, 4, 5, 6, 7)]:
        body = wire_bytes(data)
        payload = wire_bytes([0x80, 0xC3]) + body
        packet = payload + bits(reflect_crc(body, 16, 0xA001), 16)
        tx = profile(**common, **tail, **data_crc, skip=16, size=len(payload))
        trace = [(40, 7, level | 4) for level in usb_encode(packet)]
        transmit(s, f"usb_data_tx_{len(data)}", tx, payload, trace + [(80, 7, 4), (40, 7, 5)])
        rx = profile(**common, **data_crc, skip=8, size=len(packet)-8, trigger=1,
                     delimiter=0x80, prefix=8, tail=1, limit=160)
        s.start(f"usb_data_rx_{len(data)}", ["START RX,0", "JOIN", "HALT"], rx)
        s.pins(10, drive=1)
        for level in usb_encode(packet):
            s.pins(40, drive=level)
        s.pins(80, drive=0)
        s.pins(40, drive=1)
        s.pins(15, drive=1, mask=0xffff)
        s.idle()
        s.status(stream=True)
        check_ram(s, packet[8:])

    # IN token at device 127 endpoint 3 forces bit stuffing. Validate the
    # complete token before switching profiles to transmit a scheduled NAK.
    token = bits(127, 7) + bits(3, 4)
    crc5 = reflect_crc(token, 5, 0x14)
    expected = bits(0x69) + token + bits(crc5, 5)
    rx = profile(**common, trigger=1, delimiter=0x80, prefix=8, size=24, skip=8,
                 crc=69, seed=31, xor=31, poly=20, residue=6, check=1, tail=1, limit=60)
    tx = profile(1, **common, **tail, base=8, size=16, launch=160)
    reply = wire_bytes([0x80, 0x5A])
    code = ["START RX,0", "JOIN", "BR ERROR,stop", "LD R0,R7,0", "LD R1,R7,9",
            "CMP R0,R1", "BR NZ,stop", "LD R0,R7,1", "LD R1,R7,10",
            "CMP R0,R1", "BR NZ,stop", "START TX,1", "JOIN", "stop:", "HALT"]
    for fault in ("none", "pid", "crc", "stuff", "eop", "address"):
        packet = expected.copy()
        if fault == "crc":
            packet[-1] ^= 1
        if fault == "pid":
            packet[4] ^= 1
        if fault == "address":
            packet[8] ^= 1
            packet[-5:] = bits(reflect_crc(packet[8:19], 5, 20), 5)
        memory = {8: pack(reply), 9: words(expected)[0], 10: words(expected)[1]}
        s.start(f"usb_token_{fault}", code, rx | tx, memory)
        s.pins(10, drive=1)
        for level in usb_encode(bits(0x80) + packet, fault == "stuff"):
            s.pins(40, drive=level)
        s.pins(80, drive=1 if fault == "eop" else 0)
        if fault == "none":
            s.pins(161, drive=1)
            for level in usb_encode(reply):
                s.pins(40, 7, level | 4)
            s.pins(80, 7, 4)
            s.pins(40, 7, 5)
            s.pins(2)
        else:
            s.pins(400, drive=1, mask=0xffff)
        s.idle()
        s.status(stream=True, error=int(fault in ("crc", "stuff", "eop")))


def ethernet(s):
    # 7-byte preamble, SFD, Ethernet II header and data. binascii supplies
    # an independent Ethernet FCS reference with the standard final XOR.
    prefix = wire_bytes([0x55]*7 + [0xD5])
    common = dict(code=2, period=6, correct=1, crc=96, poly=0xEDB88320,
                  seed=0xFFFFFFFF, xor=0xFFFFFFFF, residue=0xDEBB20E3, check=1)
    for size in (60, 61, 128, 504, *s.rng.sample(range(129, 504), 3)):
        frame = bytes.fromhex("ffffffffffff 020000000001 88b5")
        frame += s.rng.randbytes(size - len(frame))
        payload = prefix + wire_bytes(frame)
        packet = payload + bits(crc32(frame), 32)
        tx = profile(**common, mask=1, skip=64, size=len(payload))
        transmit(s, f"ethernet_tx_{size}", tx, payload,
                 [(3, 1, level) for level in manchester(packet)])
        rx = profile(**common, pins=0x200, trigger=2, delimiter=0xD5, prefix=8,
                     size=len(packet)-64, limit=len(packet)+4)
        faults = ["none", "crc", "line", "phase"] if size == 60 else ["none"]
        for fault in faults:
            incoming = packet.copy()
            if fault == "crc":
                incoming[-3] ^= 1
            halves = manchester(incoming)
            if fault == "line":
                halves[150] = halves[151]
            s.start(f"ethernet_rx_{size}_{fault}", ["NOP", "NOP", "START RX,0", "JOIN", "HALT"], rx)
            s.pins(8, drive=0)
            for i, level in enumerate(halves):
                # Insert a single-clock phase step in the first half-cell.
                ticks = 4 if i == 152 and fault == "phase" else 3
                s.pins(ticks, drive=level | 4)
            s.pins(12, drive=0, mask=0xffff)
            s.idle()
            s.status(stream=True, error=int(fault in ("crc", "line")))
            check_ram(s, incoming[64:])


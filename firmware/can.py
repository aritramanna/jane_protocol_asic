"""Classical CAN bench using the generic bit timer and serial receiver."""
from assembler import constant
from vectors import bits, pack, words, profile


def field(value, width):
    return bits(value, width)[::-1]


def frame(identifier, payload):
    # Polynomial long division is independent of the RTL feedback recurrence.
    data = [0] + field(identifier, 11) + [0, 0, 0] + field(len(payload), 4)
    for byte in payload:
        data += field(byte, 8)
    work = data + [0]*15
    divisor = field(0xC599, 16)
    for i in range(len(data)):
        if work[i]:
            for j, bit in enumerate(divisor):
                work[i+j] ^= bit
    return data, work[-15:]


def stuff(sequence):
    wire = []
    for bit in sequence:
        wire.append(bit)
        if len(wire) >= 5 and wire[-5:] == [bit]*5:
            wire.append(1-bit)
    return wire


def tx_program(data):
    # R0 shifts a payload chunk. R4 holds constant one. CRC and stuffing
    # span register reloads, including the transition into the CRC field.
    program = ["LDI R4,1", "ARM 0", "CRCINIT"]
    for i in range(0, len(data)+1, 16):
        chunk = data[i:i+16]
        if not chunk:
            break
        program += constant("R0", pack(chunk))
        program += [f"LDI R2,{len(chunk)}", f"send{i}:", "CELL R0", "BR MISMATCH,lost",
                    "CRCBIT R0", f"BR STUFF,stuff{i}", f"next{i}:", "SHR R0",
                    f"DJNZ R2,send{i}", f"BR ALWAYS,done{i}", f"stuff{i}:",
                    "MOV R3,R0", "XOR R3,R4", "CELL R3", "BR MISMATCH,lost",
                    f"BR ALWAYS,next{i}", f"done{i}:"]
    # The remainder is transmitted MSB first. Align to bit 15 and shift
    # each bit through carry. Both branches meet the next CELL deadline.
    program += ["CSRR R0,16", "SHL R0", "LDI R2,15", "check:", "SHL R0",
                "LDI R3,0", "BR NC,sendcrc", "LDI R3,1", "sendcrc:", "CELL R3",
                "BR MISMATCH,lost", "BR STUFF,stuffcrc", "nextcrc:", "DJNZ R2,check",
                "BR ALWAYS,delimiter", "stuffcrc:", "XOR R3,R4", "CELL R3",
                "BR MISMATCH,lost", "BR ALWAYS,nextcrc", "delimiter:", "CELL R4",
                "CELL R4", "SAMPLE R1", "ST R1,R7,0", "LDI R2,11",
                "eof:", "CELL R4", "DJNZ R2,eof", "DELAY 22", "DISARM", "HALT",
                "lost:", "DISARM", "SIGNAL 1", "HALT"]
    return program


def can(s):
    parameters = dict(mask=1, pins=0x10, period=120, sample=96, stuff=0x105,
                      crc=15, poly=0x4599)
    directed = [b"", b"\x00\xff", b"\xff"*8]
    for payload in directed + [s.rng.randbytes(n) for n in (1, 3, 4, 5, 6, 7)]:
        data, check = frame(0x555, payload)
        wire = stuff(data + check)
        code = tx_program(data)
        first = code.index("CELL R0") - 1  # one preceding label
        for fault in ("none", "noack", "arbitration"):
            s.start(f"can_tx_{len(payload)}_{fault}", code, profile(**parameters))
            s.pins(first + 1)
            if fault == "arbitration":
                # SOF dominant, then a higher-priority peer wins ID bit 10.
                s.pins(120, 1, 0, 0)
                s.pins(99, 1, 1, 0)
                s.pins(1)
                s.pins(1, event=True)
                s.idle(event=True)
                s.read(2, 11, 1)
            else:
                for value in wire:
                    s.pins(120, 1, value, value << 1)
                s.pins(120, 1, 1, 2)
                s.pins(120, 1, 1, 2 if fault == "noack" else 0)
                s.pins(11*120, 1, 1, 2)
                s.pins(1)
                s.idle()
                s.read(1, 0, int(fault == "noack"))
                s.read(2, 16, pack(check[::-1]))
            s.status()

        # Passive monitor starts on SOF and verifies the received CRC.
        rx = profile(**parameters, check=1, trigger=1, size=len(data)+15, limit=160)
        faults = ["none", "checksum"]
        if len(wire) > len(data) + len(check):
            faults.append("stuff")
        for fault in faults:
            incoming = wire.copy()
            if fault == "checksum":
                incoming = stuff(data + check[:-1] + [1-check[-1]])
            if fault == "stuff":
                pos = next(i for i in range(5, len(wire)) if len(set(wire[i-5:i])) == 1)
                incoming[pos] ^= 1
            s.start(f"can_rx_{len(payload)}_{fault}", ["START RX,0", "JOIN", "HALT"], rx)
            s.pins(10, drive=2)
            for bit in incoming:
                s.pins(120, drive=bit << 1, mask=0xffff)
            s.pins(300, drive=2, mask=0xffff)
            s.idle()
            s.status(stream=True, error=int(fault != "none"))
            if fault == "none":
                for addr, value in enumerate(words(data + check)):
                    s.read(1, addr, value)


"""GPIO firmware and peer-level expectations for six serial interfaces."""
from assembler import constant, delay
from vectors import bits, pack


def uart(s):
    for period in (6250, 3125, 1563, 1042, 521, 60):
        directed = [0, 0x55, 0xA6, 0xFF]
        random_bytes = s.rng.sample([n for n in range(256) if n not in directed], 4)
        for value in directed + random_bytes:
            code = [f"LDI R0,{value}", "TXLOAD R0", "LDI R2,8", "LOW P0",
                    *delay(period-1), "loop:", "OUT P0", *delay(period-3),
                    "DJNZ R2,loop", "NOP", "HIGH P0", *delay(period-1), "HALT"]
            s.start(f"uart_tx_{period}_{value:02x}", code)
            s.pins(4)
            for level in [0, *bits(value), 1]:
                s.pins(period, 1, level)
            s.idle()
            s.status()

    # Receive with a 521-clock local period against slightly offset peers.
    for peer, stop in [(516, 1), (521, 1), (526, 1), (521, 0)]:
        code = ["LDI R2,8", "WAIT FALL,P1", "DELAY 780", "again:", "IN P1",
                "DELAY 518", "DJNZ R2,again", "GET P1,R3", "BR Z,bad",
                "RXREAD R0", "ST R0,R7,0", "HALT", "bad:", "SIGNAL 1", "HALT"]
        s.start(f"uart_rx_{peer}_stop{stop}", code, {4: 3000})
        s.pins(12)
        for bit in [0, *bits(0x96), stop]:
            # During the stop cell the core halts. Still check that it
            # never drives either bus pin. Verify final state via the host.
            s.pins(peer, drive=bit << 1, mask=0xffff)
        s.idle(event=not stop)
        s.read(2, 11, 1-stop)
        if stop:
            s.read(1, 0, 0x9600)
        s.status()


def spi(s):
    for mode in range(4):
        polarity, phase = divmod(mode, 2)
        leading = "LOW P0" if polarity else "HIGH P0"
        trailing = "HIGH P0" if polarity else "LOW P0"
        directed = [(0xA5, 0x3C), (0x00, 0xFF), (0xFF, 0), (0x81, 0x96)]
        other = [n for n in range(256) if n not in dict(directed)]
        peers = [(tx, s.rng.randrange(256)) for tx in s.rng.sample(other, 6)]
        for tx, rx in directed + peers:
            code = [*constant("R0", tx << 8), "TXLOAD R0", trailing, "LOW P3"]
            setup = len(code) - 2
            if not phase:
                code += ["OUT P1", "DELAY 5"]
            else:
                code += ["DELAY 6"]
            for i in range(8):
                if phase:
                    code += [leading, "OUT P1", "DELAY 4", trailing, "NOP", "IN P2", "DELAY 3"]
                else:
                    code += [leading, "NOP", "IN P2", "DELAY 3", trailing,
                             "OUT P1" if i < 7 else "NOP", "DELAY 4"]
            code += ["HIGH P3", "RXREAD R0", "ST R0,R7,0", "HALT"]
            s.start(f"spi_mode{mode}_{tx:02x}", code, {7: 1})
            s.pins(setup + 1)
            s.pins(1, 1, polarity)
            s.pins(1, 9, polarity)
            mosi = list(reversed(bits(tx)))
            miso = list(reversed(bits(rx)))
            s.pins(6, 9 if phase else 11, polarity | mosi[0] << 1, miso[0] << 2)
            for i in range(8):
                peer = miso[i] << 2
                if phase:
                    s.pins(1, 9 if not i else 11, (1-polarity) | mosi[i-1] << 1, peer)
                    s.pins(5, 11, (1-polarity) | mosi[i] << 1, peer)
                    s.pins(6, 11, polarity | mosi[i] << 1, peer)
                else:
                    s.pins(6, 11, (1-polarity) | mosi[i] << 1, peer)
                    s.pins(1, 11, polarity | mosi[i] << 1, peer)
                    s.pins(5, 11, polarity | mosi[min(i+1, 7)] << 1, peer)
            s.pins(3, 11, 8 | polarity | mosi[-1] << 1)
            s.idle()
            s.read(1, 0, rx)
            s.status()


def i2c(s):
    # The slave can stretch the address ACK. Low and high bounds are
    # specified at the pins, including the two synchronizer clocks.
    for period, low, guard in [(150, 84, 40), (600, 312, 246)]:
        directed = [(0, 0, 0), (1, 0, 0), (1, 90, 0), (0, 0, 1)]
        peers = [(1, ticks, 0) for ticks in s.rng.sample(range(91, 1000), 4)]
        for reading, stretch, nack in directed + peers:
            address = 0xA0 | reading
            data = 0x96 if stretch <= 90 else s.rng.randrange(256)
            code = ["WAIT HI,P0", "WAIT HI,P1", "LOW P1", f"DELAY {low-1}"]
            trace = [(3, 0, 3), (low, 2, 3)]
            old_sda = 0
            for byte in range(1 if nack else 2):
                octet = address if byte == 0 else data
                for i in range(9):
                    ack = i == 8
                    listen = bool(byte and reading)
                    released = ack or listen or (octet >> (7-i)) & 1
                    new_sda = int(bool(released))
                    slave = (1 if listen else nack) if ack else (octet >> (7-i)) & 1
                    if not ack and not listen:
                        slave = 1
                    stretch_here = stretch if byte == 0 and ack else 0
                    # MARK is one clock before SCL goes low. End-of-bit
                    # AT keeps the period fixed until a stretch consumes it.
                    code += ["MARK", "LOW P0", "DELAY 8",
                             "RELEASE P1" if released else "LOW P1",
                             f"AT {low}", "RELEASE P0", "WAIT HI,P0",
                             f"DELAY {guard//2-1}"]
                    if listen and not ack:
                        code += ["IN P1"]
                    elif ack and not listen:
                        code += ["GET P1,R1"]
                    else:
                        code += ["NOP"]
                    code += [f"DELAY {guard//2-1}", f"AT {period-1}"]
                    # First MARK belongs to the START hold interval.
                    if byte == 0 and i == 0:
                        trace.append((1, 2, 3))
                    trace.append((9, 1 | (1-old_sda) << 1, 3))
                    trace.append((low-9, 1 | (1-new_sda) << 1, 1 | slave << 1))
                    trace.append((stretch_here, (1-new_sda) << 1, slave << 1))
                    high = max(period-low-stretch_here, guard+4)
                    trace.append((high, (1-new_sda) << 1, 1 | slave << 1))
                    old_sda = new_sda
            code += ["MARK", "LOW P0", "DELAY 8", "LOW P1", f"AT {low}", "RELEASE P0",
                     f"DELAY {low-1}", "RELEASE P1", "ST R1,R7,0", "RXREAD R0",
                     "ST R0,R7,1", "HALT"]
            s.start(f"i2c_{period}_read{reading}_stretch{stretch}_nack{nack}", code,
                    {6: 3, 7: 1, 4: 3000})
            for ticks, enables, peer in trace:
                s.pins(ticks, enables, 0, peer)
            s.pins(9, 1)
            s.pins(low-9, 3)
            s.pins(low, 2)
            s.pins(4)
            s.idle()
            s.read(1, 0, nack)
            if reading:
                s.read(1, 1, data)
            s.status()


def jtag(s):
    for ir, width in [(0, 1), (0, 8), (1, 4), (1, 10), (0, 16), (1, 16)]:
        outgoing = s.rng.getrandbits(16)
        incoming = s.rng.getrandbits(16)
        tms = [1]*5 + [0, 1] + [1]*ir + [0, 0]
        scan = len(tms)
        tms += [0]*(width-1) + [1, 1, 0]
        code = []
        trace = []
        previous = 0
        for i, select in enumerate(tms):
            index = i - scan
            shifting = 0 <= index < width
            tdi = (outgoing >> index) & 1 if shifting else 0
            tdo = (incoming >> index) & 1 if shifting else 0
            code += ["LOW P0", "HIGH P1" if tdi else "LOW P1",
                     "HIGH P3" if select else "LOW P3", "DELAY 9", "HIGH P0",
                     "NOP", "IN P2" if shifting else "NOP", "DELAY 9"]
            level = select << 3 | tdi << 1
            trace += [(1, 11 if i else 0, previous, tdo << 2)] if i == 0 else []
            trace += [(1, 11 if i else 1, previous, tdo << 2),
                      (1, 11 if i else 3, previous & 8 | tdi << 1, tdo << 2),
                      (10, 11, level, tdo << 2), (12, 11, level | 1, tdo << 2)]
            previous = level
        code += ["RXREAD R0", "ST R0,R7,0", "HALT"]
        s.start(f"jtag_{'ir' if ir else 'dr'}_{width}", code)
        for row in trace:
            s.pins(*row)
        s.pins(2, 11, previous | 1)
        s.idle()
        s.read(1, 0, (incoming & ((1 << width)-1)) << (16-width))
        s.status()


def ps2(s):
    directed = [(1800, 0, 1), (3000, 0, 1), (2200, 1, 1), (2000, 0, 0)]
    peers = [(half, 0, 1) for half in s.rng.sample(range(1801, 3000), 6)]
    for half, corrupt, stop in directed + peers:
        data = s.rng.randrange(256)
        parity = 1 ^ (bin(data).count("1") & 1) ^ corrupt
        code = ["LDI R2,8", "WAIT FALL,P0", "GET P1,R1", "BR NZ,bad",
                "again:", "WAIT FALL,P0", "IN P1", "DJNZ R2,again", "RXREAD R0",
                "WAIT FALL,P0", "IN P1", "BR !PARITY,bad", "WAIT FALL,P0",
                "GET P1,R1", "BR Z,bad", "ST R0,R7,0", "HALT",
                "bad:", "SIGNAL 1", "HALT"]
        s.start(f"ps2_{half}_badparity{corrupt}_stop{stop}", code, {4: 10000, 6: 3})
        for bit in [0, *bits(data), parity, stop]:
            s.pins(half, drive=1 | bit << 1, mask=0xffff)
            s.pins(half, drive=bit << 1, mask=0xffff)
        s.idle(event=bool(corrupt or not stop))
        s.status()
        s.read(2, 11, corrupt or int(not stop))
        if not corrupt and stop:
            s.read(1, 0, data << 8)



def swd(s):
    # SWD request, one turnaround, 3-bit ACK and the selected data phase.
    # A WAIT or FAULT terminates this demo after returning ownership.
    for read, ack, corrupt in [(1, 1, 0), (1, 1, 1), (0, 1, 0), (1, 2, 0), (1, 4, 0)]:
        payload = s.rng.getrandbits(32)
        parity = (bin(payload).count("1") & 1) ^ corrupt
        request = [1, 0, read, 0, 0, read, 0, 1]
        code = [*constant("R1", payload & 65535), *constant("R2", payload >> 16),
                *constant("R4", 1 << 13), f"LDI R0,{pack(request)}", "TXLOAD R0"]
        setup = len(code)
        lanes = []

        def cycle(action="NOP", sample="NOP", tail=()):
            # Every cell lasts 60 clocks. The nominal sample is the rising
            # edge at +30, observed through the synchronizer at +32.
            code.extend(["LOW P0", action, "DELAY 28", "HIGH P0", "NOP", sample,
                         *tail, f"DELAY {27-len(tail)}"])

        for bit in request:
            cycle("OUT P1")
            lanes.append((bit, 1))
        cycle("RELEASE P1", tail=["PARCLR", "RXCLR"])
        lanes.append((None, 1))
        for i, bit in enumerate(bits(ack, 3)):
            tail = ["RXREAD R3", "ST R3,R7,0", "CMP R3,R4"] if i == 2 else []
            cycle(sample="IN P1", tail=tail)
            lanes.append((None, bit))
        # Fit loop setup and the conditional branch into the final ACK clock.
        # Taken BR takes 2 clocks in the 2-stage pipeline; fall-through + NOP matches it.
        code[-1:] = ["LDI R5,15", "PARCLR", "DELAY 20", "BR NZ,reject", "NOP"]
        if not read:
            cycle(tail=["TXLOAD R1"])
        for word in (1, 2):
            action = "NOP" if read else "OUT P1"
            sample = "IN P1" if read else "NOP"
            code.append(f"word{word}:")
            cycle(action, sample)
            code[-1:] = ["DELAY 25", f"DJNZ R5,word{word}", "NOP"]
            if read:
                tail = ["RXREAD R0", f"ST R0,R7,{word}"]
            else:
                tail = ["TXLOAD R2"] if word == 1 else ["PARRD R0"]
            cycle(action, sample, tail + ["LDI R5,15"])
        if read:
            cycle(sample="IN P1", tail=["PARRD R0", "ST R0,R7,3"])
            cycle()
        else:
            cycle("PUT P1,R0")
        code += ["HALT", "reject:"]
        cycle()
        code += ["SIGNAL 2", "HALT"]

        if ack != 1:
            lanes.append((None, 1))
        elif read:
            lanes += [(None, bit) for bit in bits(payload, 32) + [parity]]
            lanes.append((None, 1))
        else:
            lanes.append((None, 1))
            lanes += [(bit, 1) for bit in bits(payload, 32) + [parity]]

        s.start(f"swd_read{read}_ack{ack}_corrupt{corrupt}", code)
        s.pins(setup + 1)
        prev = None
        for host, target in lanes:
            s.pins(1, 1 if prev is None else 3, (prev or 0) << 1, target << 1)
            oe = 1 if host is None else 3
            s.pins(29, oe, (host or 0) << 1, target << 1)
            s.pins(30, oe, (host or 0) << 1 | 1, target << 1)
            prev = host
        if ack != 1:
            s.pins(1, 1, 1, event=True)
        s.idle(event=ack != 1)
        s.status()
        s.read(1, 0, ack << 13)
        if read and ack == 1:
            s.read(1, 1, payload & 65535)
            s.read(1, 2, payload >> 16)
            s.read(1, 3, corrupt)

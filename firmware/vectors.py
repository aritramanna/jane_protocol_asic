"""UVM stimulus writer. Pin expectations are relative to the first
instruction after GO. Each row represents one transaction or run of cycles.
"""
from pathlib import Path
from random import Random
from assembler import assemble


def bits(value, width=8):
    return [(value >> i) & 1 for i in range(width)]


def pack(sequence):
    return sum(value << i for i, value in enumerate(sequence))


def words(sequence):
    return [pack(sequence[i:i + 16]) for i in range(0, len(sequence), 16)]


def profile(slot=0, **kwargs):
    offsets = dict(mask=0, pins=1, code=2, order=3, period=4, sample=5,
                   correct=6, base=8, size=9, skip=10, stuff=11, crc=12,
                   poly=13, seed=15, xor=17, check=19, residue=20,
                   delimiter=22, prefix=23, trigger=24, tail=25, a=26,
                   a_time=27, b=28, b_time=29, launch=30, limit=31)
    result = {}
    for name, value in kwargs.items():
        addr = 32 * (slot + 1) + offsets[name]
        result[addr] = value & 65535
        if value > 65535:
            result[addr + 1] = value >> 16
    return result


class Suite:
    def __init__(self, seed=2027):
        self.rng = Random(seed)
        self.rows = []
        self.names = []
        self.listings = []
        self.cycle = 0

    def row(self, op, arg=0, drive=0, expected=0, mask=0, label="-"):
        self.rows.append(f"{op} {label} {arg:x} {drive:x} {expected:x} {mask:x}")

    def write(self, space, addr, value):
        assert 0 <= addr < 256 and 0 <= value < 65536
        self.row("host", space << 24 | addr << 16 | value)

    def read(self, space, addr, value, mask=65535):
        self.row("host", (128 | space) << 24 | addr << 16, expected=value, mask=mask)

    def start(self, name, code, config=None, memory=None):
        assert name not in self.names
        self.names.append(name)
        self.row("case", label=name)
        self.listings.append(f"\n{name}")
        listing = assemble(code)
        for addr, (word, line) in enumerate(listing):
            self.write(0, addr, word)
            self.listings.append(f"{addr:02x} {word:04x}  {line}")
        self.read(0, len(listing)-1, listing[-1][0])
        for addr, value in (config or {}).items():
            self.write(2, addr, value)
        for addr, value in (memory or {}).items():
            self.write(1, addr, value)
        self.write(3, 0, 1)
        self.cycle = 0

    def pins(self, clocks, oe=0, data=0, drive=255, running=True, event=False,
             mask=0x3ffff):
        assert clocks >= 0
        if clocks:
            expected = int(running) << 17 | int(event) << 16 | oe << 8 | (data & oe)
            self.row("pins", clocks, drive, expected, mask)
            self.cycle += clocks

    def idle(self, clocks=3, **kwargs):
        self.pins(clocks, running=False, **kwargs)

    def mode(self, swd):
        # UI4 is synchronized for two core clocks; leave time for the mux
        # between the SPI loader and SWD target to settle before pin checks.
        self.row("mode", int(bool(swd)))

    def status(self, error=0, cause=0, stream=False):
        self.read(2, 1, (bool(cause) << 4) | error << 3 | stream << 2, 31)
        self.read(2, 3, cause)

    def save(self):
        for name, lines in [("vectors", self.rows), ("cases", self.names),
                            ("firmware", self.listings)]:
            Path(f"build/{name}.txt").write_text("\n".join(lines) + "\n")
        print(f"Generated {len(self.names)} cases and {len(self.rows)} UVM transactions")


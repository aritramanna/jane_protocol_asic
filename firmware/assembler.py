"""Small two-pass assembler for the proposed 16-bit ISA.

Python is the macro language. A program is a list of instruction strings,
with a label on a line by itself. Registers are numbered 0 to 15 and pins 0 to 7.
"""

SYSTEM = "HALT NOP MARK CLR SIGNAL CALL RET".split()
ALU = "MOV ADD SUB AND OR XOR CMP NOT".split()
GPIO = "LOW HIGH RELEASE TOGGLE PUT GET OUT IN".split()
SHIFT = "TXLOAD RXREAD RXCLR PARCLR SHL SHR CRCBIT PARRD".split()
BIT = "ARM CELL DISARM JOIN CRCINIT RUNCLR SAMPLE TAG".split()
CONDITIONS = "ALWAYS Z NZ C NC SAMPLE !SAMPLE MISMATCH STUFF DONE ERROR LATE PARITY !PARITY EVENT !EVENT".split()

# Extension CSR addresses (matches rtl/asic_pkg.sv).
CSR_PAGE       = 24
CSR_NEXT_PAGE  = 25
CSR_BRK_CTRL   = 26
CSR_TRIG_MASK  = 27
CSR_TRACE_CTRL = 28
CSR_TRACE_PTR  = 29
CSR_TRACE_ADDR = 30
CSR_TRACE_DATA = 31


def far_call(page, temp_reg, target_addr):
    """Emit a deterministic cross-page CALL via CSR_NEXT_PAGE."""
    return [f"LDI {temp_reg},{field(page, 2)}",
            f"CSRW {temp_reg},{CSR_NEXT_PAGE}",
            f"CALL {field(target_addr, 8)}"]


def far_branch(page, temp_reg, target_addr, cond="ALWAYS"):
    """Emit a deterministic cross-page BR via CSR_NEXT_PAGE."""
    return [f"LDI {temp_reg},{field(page, 2)}",
            f"CSRW {temp_reg},{CSR_NEXT_PAGE}",
            f"BR {cond},{field(target_addr, 8)}"]


def field(value, width):
    if not 0 <= value < 1 << width:
        raise ValueError(f"{value} does not fit {width} unsigned bits")
    return value


def reg(text):
    if not text.startswith("R"):
        raise ValueError(text)
    return field(int(text[1:]), 4)


def encode(line, labels):
    op, *args = line.replace(",", " ").split()

    def number(i, width):
        return field(int(args[i], 0), width)

    if op in SYSTEM:
        if op == "CALL":
            target = labels[args[0]] if args[0] in labels else number(0, 8)
            return 0x0500 | target
        if op == "RET":
            if args:
                raise ValueError("RET takes no operand")
            return 0x0600
        return SYSTEM.index(op) << 8 | (number(0, 8) if args else 0)
    if op in ("LDI", "LHI", "ADDI"):
        value = int(args[1], 0)
        if op == "ADDI":
            field(value + 128, 8)
            value &= 255
        base = {"LDI": 0x1000, "ADDI": 0x3000, "LHI": 0xF000}[op]
        return base | reg(args[0]) << 8 | field(value, 8)
    if op in ALU:
        return 0x2000 | ALU.index(op) << 9 | reg(args[0]) << 5 | reg(args[1]) << 1
    if op in GPIO or op == "WAIT":
        side = 0
        if op in GPIO and args and args[-1].startswith("SIDE="):
            side_val = int(args.pop().split("=", 1)[1], 0)
            side = (1 << 1) | field(side_val, 1)
        pin = args[-1] if op == "WAIT" else args[0]
        if not pin.startswith("P"):
            raise ValueError(pin)
        pin_id = field(int(pin[1:]), 3)
        if op == "WAIT":
            mode = ["LO", "HI", "RISE", "FALL"].index(args[0])
            return 0x5000 | mode << 10 | pin_id << 7
        source = reg(args[1]) if op in ("PUT", "GET") else 0
        return 0x4000 | GPIO.index(op) << 9 | pin_id << 6 | source << 2 | side
    if op in ("DELAY", "AT"):
        ticks = number(0, 12)
        if not ticks and op == "DELAY":
            raise ValueError("Zero delay")
        return (0x6000 if op == "DELAY" else 0x7000) | ticks
    if op == "BR":
        target = labels[args[1]] if args[1] in labels else number(1, 8)
        return 0x8000 | CONDITIONS.index(args[0]) << 8 | target
    if op == "DJNZ":
        return 0x9000 | reg(args[0]) << 8 | labels[args[1]]
    if op in SHIFT:
        return 0xA000 | SHIFT.index(op) << 9 | (reg(args[0]) << 5 if args else 0)
    if op in ("CSRR", "CSRW"):
        return (0xB800 if op == "CSRW" else 0xB000) | reg(args[0]) << 7 | number(1, 7)
    if op in ("LD", "ST"):
        return ((0xC800 if op == "ST" else 0xC000) | reg(args[0]) << 7
                | reg(args[1]) << 3 | number(2, 3))
    if op == "START":
        return 0xD000 | ["TX", "RX"].index(args[0]) << 11 | number(1, 2) << 9
    if op in BIT:
        operand = number(0, 2) if op == "ARM" else (reg(args[0]) << 5 if args else 0)
        return 0xE000 | BIT.index(op) << 9 | operand
    raise ValueError(line)


def assemble(lines, base=0):
    """Resolve absolute branch targets at the intended load address."""
    field(base, 8)
    labels = {}
    program = []
    for source in lines:
        line = source.partition(";")[0].strip().upper()
        if line.endswith(":"):
            name = line[:-1]
            if name in labels:
                raise ValueError(f"Duplicate label {name}")
            labels[name] = field(base + len(program), 8)
        elif line:
            program.append(line)
    if base + len(program) > 256:
        raise ValueError("Instruction RAM overflow")
    return [(encode(line, labels), line) for line in program]


def constant(register, value):
    field(value, 16)
    if value < 256:
        return [f"LDI {register},{value}"]
    return [f"LDI {register},{value & 255}", f"LHI {register},{value >> 8}"]


def delay(clocks):
    if clocks < 0:
        raise ValueError("Negative delay")
    while clocks:
        yield f"DELAY {min(clocks, 4095)}"
        clocks -= min(clocks, 4095)


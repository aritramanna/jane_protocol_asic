"""Program the actual SWD target pins. The older SWD host tests still run
against firmware on the GPIO engine and exercise the opposite bus role.
"""
from assembler import assemble
from vectors import profile

CTRL, STATUS, PC, ENTRY, FAULT, STEP = 0, 4, 8, 12, 16, 20
RESET, STATE, HISTORY, SYSTEM = 32, 40, 44, 48
REGS, IMEM, DMEM, CSR = 0x100, 0x1000, 0x2000, 0x3000
OK, WAIT, ERROR = 1, 2, 4


class DebugPort:
    def __init__(self, suite, name):
        self.s = suite
        suite.names.append(name)
        suite.row("case", label=name)
        suite.row("line")
        self.transfer(2, expected=0x50524f31, label="DPIDR")

    def transfer(self, op, data=0, expected=None, ack=OK, label="SWD"):
        self.s.row("swd", op | ack << 4, data, expected or 0,
                   0 if expected is None else 0xffffffff, label)

    def write(self, address, value, ack=OK, corrupt=False):
        self.transfer(5, address)  # AP TAR
        self.transfer(13 | (0x80 if corrupt else 0), value, ack=ack)

    def read(self, address, expected, ack=OK):
        self.transfer(5, address)
        self.transfer(15, ack=ack)  # AP DRW is posted
        if ack == OK:
            self.transfer(14, expected=expected, label=f"read_{address:04x}")

    def load(self, code, base=0):
        self.s.listings.append("\n" + self.s.names[-1])
        for i, (word, line) in enumerate(assemble(code, base), base):
            self.write(IMEM + 2*i, word)
            self.read(IMEM + 2*i, word)
            self.s.listings.append(f"{i:02x} {word:04x}  {line}")


def debug(s):
    d = DebugPort(s, "debug_transport")
    d.read(CTRL, 1)
    d.read(STATUS, 6)
    d.read(HISTORY, 128)
    d.write(DMEM + 510, 0x1267)
    d.write(DMEM + 510, 0xABCD, corrupt=True)
    d.transfer(6, expected=32)  # sticky data parity error
    d.transfer(5, DMEM, ack=ERROR)
    d.transfer(0, 4)  # DP ABORT clears the transport error
    d.transfer(6, expected=0)
    d.read(DMEM + 510, 0x1267)
    d.transfer(0x100 | 13, 0xDEAD, ack=0)  # malformed header, no response
    d.read(DMEM + 510, 0x1267)
    d.read(0x1200, 0, ERROR)
    d.write(IMEM + 1, 0, ERROR)
    d.write(REGS, 12, ERROR)
    d.write(CSR + 2*32, 0xffff)
    d.read(CSR + 2*32, 255)
    s.row("line")
    d.read(DMEM + 510, 0x1267)

    d = DebugPort(s, "debug_step")
    d.load(["LDI R1,3", "ADDI R1,-1", "BR NZ,skip", "HALT", "skip:",
            "ST R1,R7,1", "LD R2,R7,1", "DELAY 900", "ADD R2,R1", "HALT"], base=10)
    d.write(ENTRY, 10)
    d.write(CTRL, 3)
    d.read(PC, 10)
    for expected_pc in [11, 12, 14, 15, 16, 17]:
        d.write(STEP, 1)
        if expected_pc == 17:
            # At the first AP snapshot the 900-cycle DELAY is still retiring.
            d.read(STATUS, 0x45)
        d.read(PC, expected_pc)
        d.read(STATUS, 38)  # suspended, waiting and halted
    d.read(REGS + 4, 2)
    d.read(REGS + 8, 2)
    d.read(DMEM + 2, 2)
    d.write(CTRL, 0)
    d.read(REGS + 8, 4)
    d.read(PC, 18)
    d.read(STATUS, 6)
    d.write(CTRL, 3)
    d.read(PC, 10)
    d.read(REGS + 8, 0)
    d.read(DMEM + 2, 2)
    d.write(CTRL, 2)  # clear and restart
    d.read(STATUS, 1)
    d.read(REGS + 8, 4)

    # Single-step via SWD across CALL -> helper -> RET to verify pause/resume
    # preserves the hardware return stack (ret_stack and sp).
    d = DebugPort(s, "debug_step_call_ret")
    d.load([
        "LDI R1,5",         # 10
        "CALL add_two",     # 11 -> 15 (pushes 12)
        "ADDI R1,10",       # 12 (R1: 7 -> 17)
        "SIGNAL 0x77",      # 13
        "HALT",             # 14
        "add_two:",
        "ADDI R1,2",        # 15 (R1: 5 -> 7)
        "RET",              # 16 -> 12
    ], base=10)
    d.write(ENTRY, 10)
    d.write(CTRL, 3)        # start paused at entry_pc=10
    d.read(PC, 10)
    for expected_pc in [11, 15, 16, 12, 13]:
        d.write(STEP, 1)
        d.read(PC, expected_pc)
        d.read(STATUS, 38)  # suspended, waiting, halted
    d.read(REGS + 4, 17)    # R1 = 5 + 2 + 10
    d.write(CTRL, 0)        # run HALT
    d.read(PC, 14)
    d.read(STATUS, 6)
    d.read(CSR + 2*11, 0x77)  # SIGNAL byte (byte-addressed CSR)

    d = DebugPort(s, "debug_pause")
    d.load(["LDI R0,17", "HIGH P0", "WAIT HI,P1", "ADDI R0,1", "HALT"])
    s.pins(4, drive=0, running=False)
    d.write(CTRL, 0)
    d.read(STATUS, 1)
    d.read(IMEM, 0, WAIT)
    d.write(DMEM, 1, WAIT)
    d.read(PC, 2)
    d.write(CTRL, 1)
    d.read(STATUS, 38)
    d.read(REGS, 17)
    d.write(RESET, 16)
    s.idle(drive=2)
    d.read(PC, 2)
    d.write(STEP, 1)
    d.read(PC, 3)
    d.write(CTRL, 0)
    d.read(REGS, 18)
    d.read(HISTORY, 0x90)
    d.write(HISTORY, 0x10)
    d.read(HISTORY, 0x80)

    d = DebugPort(s, "debug_registers")
    d.load([f"LDI R{i},{i*13+5}" for i in range(16)] + ["HALT"])
    d.write(CTRL, 0)
    for i in range(16):
        d.read(REGS + i*4, i*13+5)
    d.write(RESET, 1)
    for i in range(16):
        d.read(REGS + i*4, 0)

    d = DebugPort(s, "debug_fault")
    d.load(["NOP", "CELL R0", "HALT"])
    d.write(CTRL, 0)
    d.read(FAULT, 0x0104)
    d.read(STATUS, 14)
    d.write(FAULT, 1)
    d.read(FAULT, 0)
    d.read(STATUS, 6)

    for direction, flag in [("TX", 4), ("RX", 8)]:
        d = DebugPort(s, "debug_reset_" + direction)
        d.load([f"START {direction},0", "JOIN", "BR ERROR,abort", "HALT",
                "abort:", "LDI R0,55", "HALT"])
        for addr, value in profile(mask=1, period=4096, sample=2000, size=16).items():
            d.write(CSR + 2*addr, value)
        d.write(DMEM, 0xffff)
        d.write(CTRL, 0)
        d.read(STATE, 5)
        d.write(RESET, 12 ^ flag)  # reset only the other, idle stream
        d.read(STATE, 5)
        d.write(RESET, flag)
        d.read(STATE, 0)
        d.read(REGS, 55)
        d.read(STATUS, 134)
        d.read(HISTORY, 0x8c)
        d.read(CSR + 2*36, 4096)
        d.write(SYSTEM, 1)
        d.read(STATUS, 6)
        d.read(CSR + 2*36, 0)
        d.read(REGS, 0)
        d.read(DMEM, 0xffff)
        d.read(IMEM, 0xd000 if direction == "TX" else 0xd800)
        d.read(HISTORY, 0xcc)

    d = DebugPort(s, "debug_reset_bit")
    d.load(["ARM 0", "CELL R0", "HALT"])
    for addr, value in profile(mask=1, period=50000, sample=45000).items():
        d.write(CSR + 2*addr, value)
    d.write(CTRL, 0)
    d.read(STATE, 3)
    d.write(RESET, 2)
    d.read(STATE, 0)
    d.read(FAULT, 0x0104)
    d.read(HISTORY, 130)


    d = DebugPort(s, "debug_step_stream")
    d.load(["START TX,0", "JOIN", "LDI R2,99", "HALT"])
    for addr, value in profile(mask=1, period=10, size=8).items():
        d.write(CSR + 2*addr, value)
    d.write(DMEM, 0x55)
    d.write(STEP, 1)
    d.read(PC, 1)
    d.read(STATUS, 0x36)
    d.read(DMEM, 0, WAIT)
    d.write(STEP, 1)
    d.read(PC, 2)
    d.read(REGS + 8, 0)
    d.read(DMEM, 0x55)
    d.write(CTRL, 0)
    d.read(REGS + 8, 99)

    d = DebugPort(s, "debug_live_clear")
    d.load(["LDI R2,11", "HIGH P0", "WAIT LO,P1", "HALT"], base=8)
    d.write(ENTRY, 8)
    d.write(CTRL, 0)
    d.read(PC, 10)
    d.read(REGS + 8, 11)
    d.write(STEP, 1, WAIT)
    d.write(CTRL, 3)
    s.idle()
    d.read(PC, 8)
    d.read(REGS + 8, 0)
    d.read(HISTORY, 0x81)
    d.write(SYSTEM, 1)
    d.read(ENTRY, 0)
    d.read(PC, 0)
    d.read(HISTORY, 0xc1)
    d.read(IMEM + 16, 0x120b)

    # A target-mode SWD upload launches a GPIO program. Wait for the
    # external trigger so the host can finish its serial transaction.
    d = DebugPort(s, "debug_pin_program")
    d.load(["LDI R0,165", "TXLOAD R0", "WAIT LO,P1", "LDI R1,8", "LOW P0",
            "DELAY 59", "send:", "OUT P0", "DELAY 58", "DJNZ R1,send",
            "HIGH P0", "DELAY 59", "HALT"])
    d.write(CTRL, 0)
    s.pins(4, drive=0)
    for level in [0, 1, 0, 1, 0, 0, 1, 0, 1, 1]:
        s.pins(60, 1, level, drive=0)
    s.idle()
    d.read(STATUS, 6)

    # Exercise high registers (R8-R15) across LDI/LHI, ADDI, ALU, DJNZ, LD/ST.
    d = DebugPort(s, "debug_high_regs_ops")
    d.load([
        "LDI R8,0x34",      # R8 = 0x0034
        "LHI R8,0x12",      # R8 = 0x1234
        "LDI R9,0x00",      # R9 = 0 (base ptr)
        "ST R8,R9,3",       # DMEM[3] = 0x1234
        "LD R10,R9,3",      # R10 = 0x1234
        "LDI R11,0x05",
        "ADD R10,R11",      # R10 = 0x1239
        "LDI R12,0x03",     # loop count = 3
        "LDI R13,0x00",
        "loop:",
        "ADDI R13,10",      # R13 += 10 (x3 -> 30)
        "DJNZ R12,loop",
        "LDI R14,0x01",
        "LDI R15,0xff",
        "XOR R15,R14",      # R15 = 0x00fe
        "HALT",
    ])
    d.write(CTRL, 0)
    d.read(REGS + 8*4, 0x1234)
    d.read(REGS + 10*4, 0x1239)
    d.read(REGS + 13*4, 30)
    d.read(REGS + 15*4, 0x00fe)
    d.read(DMEM + 6, 0x1234)

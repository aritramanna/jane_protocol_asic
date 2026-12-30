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
    # Exercise the UI4/P7 exception directly: program through SPI, then select
    # SWD while the CPU is halted. P7 must be hidden from GPIO in SWD mode and
    # restored when returning to SPI, with P0 remaining available throughout.
    s.start("debug_p7_swd_mux", ["HIGH P0", "HIGH P7", "spin:", "BR ALWAYS,spin"])
    s.pins(1)
    s.pins(1, oe=0x01, data=0x01)
    s.pins(19, oe=0x81, data=0x81)
    s.mode(1)
    s.pins(6, oe=0x01, data=0x01)
    s.mode(0)
    s.pins(6, oe=0x81, data=0x81)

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
            "DELAY 59", "send:", "OUT P0", "DELAY 57", "DJNZ R1,send",
            "NOP", "HIGH P0", "DELAY 59", "HALT"])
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

    # Hardware breakpoint (CSR 26: {brk_en[10], brk_page[9:8], brk_pc[7:0]})
    # auto-pauses before executing pc=2; STEP advances cleanly off it.
    d = DebugPort(s, "debug_breakpoint_and_step")
    d.load([
        "LDI R0,1",         # 0
        "LDI R1,2",         # 1
        "LDI R2,99",        # 2 <- breakpoint here
        "ADDI R2,1",        # 3 (R2 = 100)
        "HALT",             # 4
    ])
    d.write(CSR + 2*26, (1 << 10) | 2)  # brk_en=1, brk_page=0, brk_pc=2
    d.write(CTRL, 0)                    # run until breakpoint
    d.read(PC, 2)                       # paused right AT pc=2
    d.read(STATUS, 38)                  # suspended, waiting, halted
    d.read(REGS + 0, 1)                 # R0 already executed
    d.read(REGS + 4, 2)                 # R1 already executed
    d.read(REGS + 8, 0)                 # R2 NOT executed yet!
    d.write(STEP, 1)                    # step OFF breakpoint
    d.read(PC, 3)
    d.read(REGS + 8, 99)                # R2 executed now!
    d.write(CTRL, 0)                    # run to HALT
    d.read(PC, 4)
    d.read(STATUS, 6)
    d.read(REGS + 8, 100)

    # Cross-page CALL/RET: Page 0 calls helper on Page 1 via CSR_NEXT_PAGE,
    # then RET restores Page 0 seamlessly.
    d = DebugPort(s, "debug_cross_page_call_ret")
    # Load Page 1 helper at word 0x10 (16)
    d.write(CSR + 2*24, 1)              # code_page = 1
    d.load(["ADDI R1,7", "SIGNAL 0xAB", "RET"], base=16)
    # Load Page 0 main program at word 0
    d.write(CSR + 2*24, 0)              # code_page = 0
    d.load([
        "LDI R1,5",         # 0 (R1=5)
        "LDI R0,1",         # 1 (target page = 1)
        "CSRW R0,25",       # 2 (CSR_NEXT_PAGE = 1)
        "CALL 16",          # 3 -> Page 1:16 (pushes Page 0:4)
        "ADDI R1,10",       # 4 (R1: 12 -> 22)
        "HALT",             # 5
    ])
    d.write(CTRL, 0)
    d.read(PC, 5)
    d.read(STATUS, 6)
    d.read(REGS + 4, 22)                # 5 + 7 + 10
    d.read(CSR + 2*11, 0xAB)            # SIGNAL from Page 1 helper!

    # Cross-page BR (FBR): Page 0 jumps to Page 2 via CSR_NEXT_PAGE.
    d = DebugPort(s, "debug_cross_page_branch")
    d.write(CSR + 2*24, 2)              # code_page = 2
    d.load(["LDI R3,0x42", "SIGNAL 0xC3", "HALT"], base=8)
    d.write(CSR + 2*24, 0)              # code_page = 0
    d.load([
        "LDI R0,2",         # 0
        "CSRW R0,25",       # 1 (CSR_NEXT_PAGE = 2)
        "BR ALWAYS,8",      # 2 -> Page 2:8
        "HALT",             # 3 (must not execute)
    ])
    d.write(CTRL, 0)
    d.read(PC, 10)                      # halted at Page 2:10
    d.read(STATUS, 6)
    d.read(REGS + 12, 0x42)
    d.read(CSR + 2*11, 0xC3)

    # 1024-word DMEM test: firmware writes word 700 (above old 255 limit),
    # host reads it back through CSR_PAGE data_page=2 offset 188 (512+188=700).
    d = DebugPort(s, "debug_dmem_1024")
    d.load([
        "LDI R0,0xBC",      # 700 = 0x02BC
        "LHI R0,0x02",      # R0 = 700
        "LDI R1,0x78",
        "LHI R1,0x56",      # R1 = 0x5678
        "ST R1,R0,0",       # DMEM[700] = 0x5678
        "LD R2,R0,0",       # R2 = 0x5678
        "HALT",
    ])
    d.write(CTRL, 0)
    d.read(STATUS, 6)
    d.read(REGS + 8, 0x5678)
    d.write(CSR + 2*24, 2 << 2)         # data_page = 2 (words 512..767)
    d.read(DMEM + 2*188, 0x5678)        # 512 + 188 = 700!

    # Breakpoint page sensitivity: brk_page=1, brk_pc=2 must NOT trigger on
    # Page 0:2, and MUST trigger on Page 1:2.
    d = DebugPort(s, "debug_breakpoint_cross_page")
    d.write(CSR + 2*24, 1)              # code_page = 1
    d.load([
        "LDI R1,11",        # 1:0
        "LDI R1,22",        # 1:1
        "LDI R1,33",        # 1:2 <- breakpoint here
        "HALT",             # 1:3
    ])
    d.write(CSR + 2*24, 0)              # code_page = 0
    d.load([
        "LDI R0,1",         # 0:0
        "CSRW R0,25",       # 0:1 (CSR_NEXT_PAGE = 1)
        "NOP",              # 0:2 (same offset as breakpoint, MUST NOT pause!)
        "BR ALWAYS,0",      # 0:3 -> Page 1:0
        "HALT",             # 0:4
    ])
    d.write(CSR + 2*26, (1 << 10) | (1 << 8) | 2)  # brk_en=1, page=1, pc=2
    d.write(CTRL, 0)
    d.read(PC, 2)                       # halted at Page 1:2
    d.read(STATUS, 38)                  # suspended/paused
    d.read(CSR + 2*24, 0x11)            # next_page=1, data_page=0, code_page=1
    d.read(REGS + 4, 22)                # R1=22 proves Page 1:0 & 1:1 ran, NOT Page 0:2!

    # Breakpoint inside a loop resumed with RUN (not STEP) must clear brk_skip
    # and re-trigger on every subsequent iteration.
    d = DebugPort(s, "debug_breakpoint_loop_rehit")
    d.load([
        "LDI R0,3",         # 0
        "LDI R1,0",         # 1
        "loop:",
        "ADDI R1,10",       # 2 <- breakpoint here
        "DJNZ R0,loop",     # 3
        "HALT",             # 4
    ])
    d.write(CSR + 2*26, (1 << 10) | 2)  # brk_en=1, page=0, pc=2
    for expected_r1 in [0, 10, 20]:
        d.write(CTRL, 0)                # RUN until breakpoint
        d.read(PC, 2)
        d.read(STATUS, 38)              # paused
        d.read(REGS + 4, expected_r1)
    d.write(CTRL, 0)                    # final RUN completes loop and halts
    d.read(PC, 4)
    d.read(STATUS, 6)
    d.read(REGS + 4, 30)

    # CDC-1: CSR 13 reads synchronized ui_in[7:3] (ui_in[4]=1 in SWD mode -> 0x02).
    d = DebugPort(s, "debug_cdc_ui_sync")
    d.load(["CSRR R0,13", "HALT"])
    d.write(CTRL, 0)
    d.read(STATUS, 6)
    d.read(REGS + 0, 0x03)              # ui_sync = {ui_in[7:5]=0, ui_in[4]=1, swclk=1}

    # FUNC-1: Breakpoint hit while stream_tx is active freezes stream immediately
    # on the transition edge; resuming completes the frame cleanly.
    d = DebugPort(s, "debug_breakpoint_stream_freeze")
    tx_cfg = profile(mask=1, pins=0, code=0, period=6, size=8, base=0)
    d.write(DMEM + 0, 0x00A5)
    for addr, value in tx_cfg.items():
        d.write(CSR + 2*addr, value)
    d.load([
        "START TX,0",       # 0
        "JOIN",             # 1 <- breakpoint here while stream_tx is live
        "HALT",             # 2
    ])
    d.write(CSR + 2*26, (1 << 10) | 1)  # brk_en=1, page=0, pc=1
    d.write(CTRL, 0)                    # runs START TX,0 then breaks at pc=1
    d.read(PC, 1)
    d.read(STATUS, 54)                  # paused(32) | busy(16) | waiting(4) | !running(2)
    d.read(STATE, 4)                    # busy=1, armed=0, running=0
    d.write(CTRL, 0)                    # resume -> stream finishes, JOIN exits, HALT
    d.read(PC, 2)
    d.read(STATUS, 6)
    d.read(CSR + 2*20, 1)               # stream_done=1, stream_error=0

    # Reference-based read/write access check across debug regs and CSR map:
    # R/W CSRs accept writes and read back expected masked values; read-only
    # CSRs (including CSR 29 TRACE_PTR and CSR 31 TRACE_DATA) and unmapped
    # CSR 160 must return SWD FAULT (ERROR).
    d = DebugPort(s, "debug_csr_rw_access")
    # Read-only debug registers
    for ro_dbg in [STATUS, PC, STATE]:
        d.write(ro_dbg, 0x1234, ack=ERROR)
    # R/W scalar CSRs and masked readback
    for csr_addr, wr_val, exp_val in [
        (0,  0x005A, 0x005A),           # ENTRY_PC (8-bit)
        (4,  0xBEEF, 0xBEEF),           # WDOG_LO (16-bit)
        (5,  0x00A5, 0x00A5),           # WDOG_HI (8-bit)
        (6,  0x003C, 0x003C),           # OPEN_DRAIN (8-bit)
        (7,  0x000F, 0x000F),           # MODE: side_pin[3:1] + msb_first[0]
        (7,  0x0001, 0x0001),           # MSB_FIRST (1-bit)
        (8,  0x00C3, 0x00C3),           # EVENT_MASK (8-bit)
        (24, 0x000B, 0x003B),           # CSR_PAGE: code=3,data=2 -> next follows code (3)
        (25, 0x0001, 0x0001),           # CSR_NEXT_PAGE: next=1
        (24, 0x0000, 0x0000),           # restore pages to 0
        (26, 0x0755, 0x0755),           # CSR_BRK_CTRL: en=1,page=3,pc=0x55
        (27, 0x00F0, 0x00F0),           # CSR_TRIG_MASK (8-bit)
        (28, 0x00EF, 0x00EF),           # CSR_TRACE_CTRL: sat[7],div[6:5],mode[3:2],wrap,en
        (28, 0x0010, 0x0000),           # clear strobe + disable trace
        (30, 0x03A5, 0x03A5),           # CSR_TRACE_ADDR (9-bit word + halfword bit 0)
    ]:
        d.write(CSR + 2*csr_addr, wr_val)
        d.read(CSR + 2*csr_addr, exp_val)
    # Check CSR 24 reflects separate next_page write
    d.write(CSR + 2*24, 0x000B)
    d.write(CSR + 2*25, 0x0001)
    d.read(CSR + 2*24, 0x001B)
    d.write(CSR + 2*24, 0x0000)
    # Representative profile bank R/W & mask checks (slots 0..1)
    for csr_addr, wr_val, exp_val in [
        (32, 0xFFFF, 0x00FF),           # slot 0 PROF_MASK (8-bit)
        (40, 0xFFFF, 0x03FF),           # slot 0 PROF_BASE (10-bit)
        (39, 0xFFFF, 0x0000),           # slot 0 reserved word 7 (masked to 0)
        (95, 0xA55A, 0xA55A),           # slot 1 PROF_LIMIT (16-bit)
    ]:
        d.write(CSR + 2*csr_addr, wr_val)
        d.read(CSR + 2*csr_addr, exp_val)
    # All read-only CSRs must reject writes with SWD FAULT (ERROR)
    for ro_csr in [1, 2, 3, *range(9, 24), 29, 31]:
        d.write(CSR + 2*ro_csr, 0x55AA, ack=ERROR)
    d.read(CSR + 2*29, 0x0000)          # TRACE_PTR unaffected by rejected write
    # Unmapped CSR past PROFILE_END (96) must reject both write and read
    d.write(CSR + 2*96, 0x1234, ack=ERROR)
    d.read(CSR + 2*96, 0, ack=ERROR)

    # All 4 IMEM pages (0->1->2->3->2->1->0) plus local BR immediately after RET
    # proves Page 3 works and RET restores next_page alongside code_page.
    d = DebugPort(s, "debug_imem_4page_call_ret_br")
    d.write(CSR + 2*24, 3)
    d.load(["ADDI R1,4", "RET"], base=0)
    d.write(CSR + 2*24, 2)
    d.load(["ADDI R1,3", "LDI R0,3", "CSRW R0,25", "CALL 0", "RET"], base=0)
    d.write(CSR + 2*24, 1)
    d.load([
        "ADDI R1,2",        # 0
        "LDI R0,2",         # 1
        "CSRW R0,25",       # 2
        "CALL 0",           # 3 -> Page 2:0 (returns to Page 1:4 with next_page=1)
        "BR ALWAYS,6",      # 4 -> MUST stay on Page 1:6, NOT Page 2:6!
        "HALT",             # 5 (skipped)
        "ADDI R1,20",       # 6
        "RET",              # 7 -> Page 0:4 with next_page=0
    ], base=0)
    d.write(CSR + 2*24, 0)
    d.load([
        "LDI R1,1",         # 0
        "LDI R0,1",         # 1
        "CSRW R0,25",       # 2
        "CALL 0",           # 3 -> Page 1:0
        "BR ALWAYS,6",      # 4 -> MUST stay on Page 0:6, NOT Page 1:6!
        "HALT",             # 5 (skipped)
        "ADDI R1,100",      # 6 -> 1+2+3+4+20+100 = 130
        "HALT",             # 7
    ], base=0)
    d.write(CTRL, 0)
    d.read(PC, 7)
    d.read(STATUS, 6)
    d.read(CSR + 2*24, 0x0000)          # back on code_page=0, data_page=0, next_page=0
    d.read(REGS + 4, 130)

    # Top-of-DMEM word 1023 (data_page=3, offset 255) + system_reset clears CSR 24..30.
    d = DebugPort(s, "debug_dmem_1023_and_sysreset")
    d.load([
        "LDI R0,0xFF",      # 1023 = 0x03FF
        "LHI R0,0x03",
        "LDI R1,0x34",
        "LHI R1,0x12",
        "ST R1,R0,0",       # DMEM[1023] = 0x1234
        "HALT",
    ])
    d.write(CTRL, 0)
    d.read(STATUS, 6)
    d.write(CSR + 2*24, (3 << 2) | 2)   # data_page=3, code_page=2
    d.write(CSR + 2*25, 1)              # next_page=1
    d.write(CSR + 2*26, 0x0755)         # brk_en=1, page=3, pc=0x55
    d.write(CSR + 2*27, 0x00AA)         # trig_mask=0xAA
    d.write(CSR + 2*28, 0x000B)         # trace_mode=2, wrap=1, en=1
    d.write(CSR + 2*30, 0x0123)         # trace_read_addr=0x123
    d.read(DMEM + 2*255, 0x1234)        # 768 + 255 = 1023!
    d.write(SYSTEM, 1)
    for csr_addr in (24, 25, 26, 27, 28, 29, 30):
        d.read(CSR + 2*csr_addr, 0x0000)

    # Breakpoint at entry_pc=0 pauses before instruction 0; also verifies
    # stream_rx first_word/second_word (CSR 21/22) clear cleanly on go.
    d = DebugPort(s, "debug_brk_entry_and_rx_clear")
    rx_cfg = profile(mask=0, pins=0, code=0, period=4, sample=2, trigger=0,
                     size=32, base=0)
    for addr, value in rx_cfg.items():
        d.write(CSR + 2*addr, value)
    d.load(["START RX,0", "JOIN", "HALT"])
    d.write(CTRL, 0)
    s.pins(160, drive=1, mask=0)        # all-1s -> first_word=0xFFFF, second_word=0xFFFF
    s.idle()
    d.read(CSR + 2*21, 0xFFFF)
    d.read(CSR + 2*22, 0xFFFF)
    d.load(["LDI R0,77", "HALT"])       # new program; never runs START RX
    d.write(CSR + 2*26, (1 << 10) | 0)  # brk_en=1, page=0, pc=0
    d.write(CTRL, 0)                    # breaks immediately BEFORE pc=0
    d.read(PC, 0)
    d.read(STATUS, 38)                  # paused
    d.read(REGS + 0, 0)                 # LDI R0,77 has NOT executed yet
    d.read(CSR + 2*21, 0x0000)          # cleared on go!
    d.read(CSR + 2*22, 0x0000)          # cleared on go!
    d.write(CTRL, 0)                    # resume -> executes pc=0 and halts
    d.read(PC, 1)
    d.read(STATUS, 6)
    d.read(REGS + 0, 77)

    # Full 4x4 IMEM cross-page transition matrix closure (hits all 10 remaining
    # cx_page_xfer pairs: 0->3, 3->3, 3->2, 2->2, 2->1, 1->0, 1->3, 3->1, 2->0, 3->0).
    d = DebugPort(s, "debug_all_page_transitions")
    def hop(dst_page, dst_addr):
        return [f"LDI R0,{dst_page}", "CSRW R0,25", f"BR ALWAYS,{dst_addr}"]
    # Page 0: 0->3 (at 0), 0->1 (at 3), 0->2 (at 6), finish (at 9)
    d.write(CSR + 2*24, 0)
    d.load(hop(3, 0) + hop(1, 3) + hop(2, 6) + ["SIGNAL 0xF1", "HALT"], base=0)
    # Page 1: 1->0 (at 0), 1->3 (at 3), 1->2 (at 6)
    d.write(CSR + 2*24, 1)
    d.load(hop(0, 3) + hop(3, 6) + hop(2, 6), base=0)
    # Page 2: 2->2 (at 0), 2->1 (at 3), 2->0 (at 6)
    d.write(CSR + 2*24, 2)
    d.load(hop(2, 3) + hop(1, 0) + hop(0, 9), base=0)
    # Page 3: 3->3 (at 0), 3->2 (at 3), 3->1 (at 6), 3->0 (at 9)
    d.write(CSR + 2*24, 3)
    d.load(hop(3, 3) + hop(2, 0) + hop(1, 6) + hop(0, 9), base=0)
    # Launch from Page 0:0 -> 3:0 -> 3:3 -> 2:0 -> 2:3 -> 1:0 -> 0:3 -> 1:3 -> 3:6 -> 1:6 -> 2:6 -> 0:9
    d.write(CSR + 2*24, 0)
    d.write(CTRL, 0)
    d.read(PC, 10)
    d.read(STATUS, 6)
    d.read(CSR + 2*11, 0xF1)
    # Second mini-run from Page 3:9 -> 0:9 to also cover 3->0 explicitly
    d.write(CSR + 2*24, 3)
    d.write(ENTRY, 9)
    d.write(CTRL, 0)
    d.read(PC, 10)
    d.read(STATUS, 6)
    d.read(CSR + 2*11, 0xF1)

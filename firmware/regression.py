"""Generate all firmware images and expected bus transactions."""
import os
import slow_protocols
from can import can
from streams import usb, ethernet
from control import control
from debug import debug
from vectors import Suite

seed = int(os.environ.get("PROTOCOL_SEED", "2027"))
print(f"Protocol test seed {seed}")
suite = Suite(seed)
for protocol in (slow_protocols.uart, slow_protocols.spi, slow_protocols.i2c,
                 slow_protocols.jtag, slow_protocols.swd, slow_protocols.ps2,
                 can, usb, ethernet, control, debug):
    protocol(suite)
suite.save()

#!/usr/bin/env python3
# KianV AION
# Initiated by Hirosh Dabui <hirosh@dabui.de>
# SPDX-License-Identifier: Apache-2.0

"""bios_console.py - load the bitstream, stop autoboot, run LiteX BIOS commands.
usage: scripts/bios_console.py [--bit FILE] [--no-load] cmd1 cmd2 ...
"""
import argparse, os, subprocess, sys, time
import serial
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
ap = argparse.ArgumentParser()
ap.add_argument("--bit", default=os.path.join(ROOT, "build/arty/gateware/digilent_arty.bit"))
ap.add_argument("--uart", default=os.environ.get("AION_UART", "socket://127.0.0.1:2006"))
ap.add_argument("--no-load", action="store_true")
ap.add_argument("--cmd-timeout", type=float, default=20)
ap.add_argument("cmds", nargs="*")
a = ap.parse_args()
ser = serial.serial_for_url(a.uart, 115200, timeout=0.05)
buf = b""
def pump(until=None, t=10):
    global buf
    end = time.time() + t
    while time.time() < end:
        d = ser.read(4096)
        if d:
            sys.stdout.write(d.decode("utf-8", "replace")); sys.stdout.flush()
            buf += d
            if until and until.encode() in buf:
                return True
    return False
if not a.no_load:
    subprocess.run(["openFPGALoader", "-c", "digilent", "--ftdi-serial", "210319AFED71",
                    "--ftdi-channel", "0", a.bit], capture_output=True)
    pump("Press Q or ESC", 60)
    ser.write(b"\x1b")
    pump("litex>", 10)
else:
    ser.write(b"\n"); pump("litex>", 3)
for c in a.cmds:
    buf = b""
    ser.write(c.encode() + b"\n")
    pump("litex>", a.cmd_timeout)
print()

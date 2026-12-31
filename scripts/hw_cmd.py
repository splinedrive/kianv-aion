#!/usr/bin/env python3
# KianV AION
# Initiated by Hirosh Dabui <hirosh@dabui.de>
# SPDX-License-Identifier: Apache-2.0

"""hw_cmd.py - send shell commands to the board console (ser2net) and print the output.
usage: scripts/hw_cmd.py [--prompt '# '] [--timeout 60] "cmd1" "cmd2" ...
"""
import argparse, sys, time, serial
ap = argparse.ArgumentParser()
ap.add_argument("--uart", default="socket://127.0.0.1:2006")
ap.add_argument("--prompt", default="# ")
ap.add_argument("--timeout", type=float, default=60)
ap.add_argument("cmds", nargs="+")
a = ap.parse_args()
s = serial.serial_for_url(a.uart, 115200, timeout=0.1)
for c in a.cmds:
    s.write(c.encode() + b"\n")
    buf = b""
    end = time.time() + a.timeout
    while time.time() < end:
        d = s.read(4096)
        if d:
            buf += d
            sys.stdout.write(d.decode("utf-8", "replace")); sys.stdout.flush()
            if buf.rstrip().endswith(a.prompt.strip().encode()) and len(buf) > len(c) + 2:
                break
print()

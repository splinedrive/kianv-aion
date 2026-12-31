#!/usr/bin/env python3
# KianV AION
# Initiated by Hirosh Dabui <hirosh@dabui.de>
# SPDX-License-Identifier: Apache-2.0

"""hw_boot.py - load the KianV AION bitstream on the Arty A7 and watch the console.

  scripts/hw_boot.py [--bit build/arty/gateware/digilent_arty.bit] [--no-load]
                     [--uart socket://127.0.0.1:2007 | /dev/ttyUSBx]   (or AION_UART=...)
                     [--timeout 1800] [--expect "login:"] [--login] [--cmd "uname -a"]...

Programs the FPGA over JTAG (volatile, openFPGALoader), then logs the UART to
build/hw/console-<id>.log until the expected string appears or the timeout
expires. With --login it logs in as root and runs the --cmd commands.
Exit code 0 when the expected string was seen.
"""
import argparse, os, subprocess, sys, time, tempfile

import serial

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
UART = "/dev/serial/by-id/usb-Digilent_Digilent_USB_Device_210319AFED71-if01-port0"
JTAG_SERIAL = "210319AFED71"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bit", default=os.path.join(ROOT, "build/arty/gateware/digilent_arty.bit"))
    ap.add_argument("--no-load", action="store_true")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--uart", default=os.environ.get("AION_UART", UART),
                    help="serial device or pyserial URL, e.g. socket://127.0.0.1:2007 (ser2net)")
    ap.add_argument("--timeout", type=float, default=1800)
    ap.add_argument("--expect", default="login:")
    ap.add_argument("--login", action="store_true")
    ap.add_argument("--password", default="aion")
    ap.add_argument("--cmd", action="append", default=[])
    a = ap.parse_args()

    os.makedirs(os.path.join(ROOT, "build/hw"), exist_ok=True)
    log = tempfile.NamedTemporaryFile(dir=os.path.join(ROOT, "build/hw"), prefix="console-", suffix=".log", delete=False)
    log_path = log.name
    print(f"[hw] console log: {log_path}", flush=True)

    ser = serial.serial_for_url(a.uart, a.baud, timeout=0.1)
    ser.reset_input_buffer()

    if not a.no_load:
        r = subprocess.run(["openFPGALoader", "-c", "digilent", "--ftdi-serial", JTAG_SERIAL,
                            "--ftdi-channel", "0", a.bit], capture_output=True, text=True)
        print(r.stdout[-400:] + r.stderr[-400:], flush=True)
        if r.returncode != 0:
            sys.exit("[hw] programming failed")

    buf = b""
    t0 = time.time()

    def pump(until, timeout):
        nonlocal buf
        end = time.time() + timeout
        while time.time() < end:
            d = ser.read(4096)
            if d:
                log.write(d); log.flush()
                sys.stdout.write(d.decode("utf-8", "replace")); sys.stdout.flush()
                buf = (buf + d)[-65536:]
                if until and until.encode() in buf:
                    return True
        return False

    ok = pump(a.expect, a.timeout)
    print(f"\n[hw] expect '{a.expect}': {'seen' if ok else 'TIMEOUT'} after {time.time()-t0:.0f}s",
          flush=True)
    if ok and a.login:
        buf = b""
        ser.write(b"root\n")
        pump("assword:", 60)
        ser.write(a.password.encode() + b"\n")
        ok = pump("# ", 120)
        for c in a.cmd:
            buf = b""
            ser.write(c.encode() + b"\n")
            pump("# ", 600)
    log.close()
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()

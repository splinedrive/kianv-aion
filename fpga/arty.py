#!/usr/bin/env python3
# KianV AION
# Initiated by Hirosh Dabui <hirosh@dabui.de>
# SPDX-License-Identifier: Apache-2.0

# fpga/arty.py - KianV AION SoC on the Digilent Arty A7-100T (wraps the litex-boards target).
# Example:
#   fpga/arty.py --build --load          # build bitstream, load over JTAG (volatile)
#   fpga/arty.py --build --flash         # write bitstream to the QSPI flash
import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "litex"))
from kianv_aion.core import register, KianvAION
register()
# CPU clock domain: default single 50 MHz domain for CPU + SoC (verified on hardware).
_cpu_clk = os.environ.get("AION_CPU_CLK", "0")   # 0: single clock domain (default; async crossings broke SD DMA)
KianvAION.cpu_clk_freq = float(_cpu_clk) if _cpu_clk not in ("", "0") else None   # None: CPU runs in sys

DEFAULTS = [
    "--variant", "a7-100",
    "--cpu-type", "kianv_aion",
    "--no-ident-version",
    "--sys-clk-freq", "50e6",
    "--vivado-max-threads", "32",
    "--with-ethernet",
    "--with-spi-sdcard" if os.environ.get("AION_SD_MODE") == "spi" else "--with-sdcard",
    "--with-spi-flash",
    "--output-dir", os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "build", "arty"),
]
args = sys.argv[1:]
for i in range(0, len(DEFAULTS), 2):
    if not DEFAULTS[i].startswith("--with") and DEFAULTS[i] in args:
        continue
merged = []
it = iter(range(len(DEFAULTS)))
i = 0
while i < len(DEFAULTS):
    opt = DEFAULTS[i]
    has_val = i + 1 < len(DEFAULTS) and not DEFAULTS[i + 1].startswith("--")
    if opt not in args:
        merged += [opt] + ([DEFAULTS[i + 1]] if has_val else [])
    i += 2 if has_val else 1
sys.argv = [sys.argv[0]] + merged + args
os.environ["PATH"] = "/opt/Xilinx/2025.2/Vivado/bin:" + os.environ["PATH"]

# Incremental implementation: reuse the previous routed checkpoint (placement/routing of
# unchanged logic) when it exists. Disable with AION_INCREMENTAL=0.
from litex.build.xilinx import vivado as _vivado
_out = sys.argv[sys.argv.index("--output-dir") + 1]
_ref = os.path.join(_out, "gateware", "digilent_arty_route.dcp")
if os.environ.get("AION_INCREMENTAL", "1") == "1" and os.path.exists(_ref):
    _init = _vivado.XilinxVivadoToolchain.__init__
    def _init_incr(self, *a, **kw):
        _init(self, *a, **kw)
        self.incremental_implementation = True
    _vivado.XilinxVivadoToolchain.__init__ = _init_incr
    print(f"[arty] incremental implementation from {_ref}")

# AMD Report QoR Suggestions: produced by fpga/rqs.tcl from the last routed checkpoint.
_rqs = os.path.join(_out, "aion.rqs")
if os.environ.get("AION_RQS", "1") == "1" and os.path.exists(_rqs):
    _init_r = _vivado.XilinxVivadoToolchain.__init__
    def _init_rqs(self, *a, **kw):
        _init_r(self, *a, **kw)
        self.pre_synthesis_commands.append(f"read_qor_suggestions {_rqs}")
    _vivado.XilinxVivadoToolchain.__init__ = _init_rqs
    print(f"[arty] QoR suggestions from {_rqs}")
# SD card through the PmodMicroSD on JD and the USB-SD-Mux: tame the edges (signal
# integrity on the longer path). AION_SD_SLEW=fast|slow, AION_SD_DRIVE=4|8|12|16.
from litex_boards.extensions import pmod as _pmod
_sd_slew  = os.environ.get("AION_SD_SLEW", "slow")
_sd_drive = os.environ.get("AION_SD_DRIVE", "8")
_pmod_init = _pmod.PmodSDCard.__init__
def _pmod_sd_init(self, *a, **kw):
    kw.setdefault("sdcard_slew_fast", _sd_slew == "fast")
    _pmod_init(self, *a, **kw)
_pmod.PmodSDCard.__init__ = _pmod_sd_init
_init_x = _vivado.XilinxVivadoToolchain.__init__
def _init_sd_drive(self, *a, **kw):
    _init_x(self, *a, **kw)
    self.additional_xdc_commands.append(
        f"set_property DRIVE {_sd_drive} [get_ports {{sdcard_data[*] sdcard_cmd sdcard_clk}}]")
_vivado.XilinxVivadoToolchain.__init__ = _init_sd_drive
print(f"[arty] SD pins: slew={_sd_slew} drive={_sd_drive}mA")

from litex_boards.targets import digilent_arty
digilent_arty.main()

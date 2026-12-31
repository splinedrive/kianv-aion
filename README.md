<p align="center">
  <img src="docs/kianv-aion.png" alt="KianV AION" width="420">
</p>

**Christmas experiment**

Can you build a Debian-capable SoC without knowing what you're doing?

Gave AI a few prompts. Went outside for three hours.

Came home. Debian was running.

Apparently, yes. :D

Had a look at the RTL. Looked fine. Corner cases? No idea.

Two hours of uptime. Good enough for GitHub.

I want nothing more to do with this project. I won’t be working on it or maintaining it.

Back to microarchitecture.

![KianV AION architecture and routed FPGA placement](docs/arty.png)

**v0.1.0** · RV64GC · 4 stages · 50 MHz · LiteX · `marchid=0x34` · `mimpid=0x000100`

## FPGA utilization

Arty A7-100T · 50 MHz · Vivado 2025.2 · Timing met (WNS +0.058 ns)

| Resource | Used | Available | Utilization |
|---|---:|---:|---:|
| Slice LUTs | 35,348 | 63,400 | 55.75% |
| Slice registers | 13,696 | 126,800 | 10.80% |
| Slices | 11,235 | 15,850 | 70.88% |
| Block RAM tiles | 36.5 | 135 | 27.04% |
| DSP48E1 | 25 | 240 | 10.42% |
| Bonded I/O | 85 | 210 | 40.48% |
| BUFGCTRL | 8 | 32 | 25.00% |
| PLL | 1 | 6 | 16.67% |

Well, that's AI for you… still needs some optimization, lol.

## Build

On x86-64 Linux with Nix flakes enabled, run from the repo root

```sh
nix develop -c make bios
nix develop -c env BOOT_ONLY=1 scripts/mk_sdcard.sh images
```

This builds the LiteX BIOS, generates the Arty design and creates
`build/sd/boot.vfat` with Linux 6.12.6 and OpenSBI 1.6. Debian goes on a
separate ext4 partition. [Board and boot details](docs/ARCHITECTURE.md).

For a bitstream, install Vivado 2025.2 in `/opt/Xilinx/2025.2/Vivado` and run

```sh
nix develop -c make arty
```

## License

[Apache 2.0](LICENSE) applies to the rights we hold in KianV AION.
The LiteX Rocket startup and support files in `litex/kianv_aion` retain their
[BSD 2-Clause license](litex/kianv_aion/LICENSE.LiteX).

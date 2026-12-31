# KianV AION — Architecture

KianV AION is an RV64GC SoC built around the **AION** microarchitecture
(device-tree compatible `"kianv,aion", "riscv"`). Initiated by Hirosh Dabui, 2026;
microarchitecture and RTL autonomously developed by AI.

## 1. Digilent Arty A7-100T

| Component | Configuration |
|---|---|
| FPGA | Artix-7 XC7A100T |
| Clock | 50 MHz CPU and SoC, 100 MHz DDR3 |
| Memory | 256 MiB DDR3L via LiteDRAM |
| Flash | 16 MiB QSPI |
| SD | Pmod MicroSD on JD, native 4-bit mode |
| Console | LiteUART at 115200 baud |

## 2. CPU microarchitecture

Single-issue, in-order, **4-stage** pipeline:

```
 F  fetch      : I$ (VIPT) + ITLB, 64-bit fetch blocks into a 4-entry block queue,
                 RVC aligner + expander
 D  decode     : decode, int/fp register read, hazard check, write-through bypass
 X  execute    : ALU, branch resolve/redirect, AGU (D$ index sent here),
                 iterative MUL/DIV, FPU (multi-cycle, stalls X)
 M  memory/WB  : D$ tag compare + DTLB, loads/stores/AMO/LR/SC, CSR access,
                 traps & interrupts (single commit point), register write-back
```

Key rules (chosen for correctness and simplicity):

* **Single commit point in M.** Every architectural side effect (register write,
  store, CSR write, MMIO access, trap) happens in M. An instruction in X never has
  side effects, so a fault in M simply squashes F/D/X.
* **Forwarding:** M→X from M's registered result for "early" results (ALU, MUL,
  FPU). "Late" results (load, CSR, AMO, SC) cost one stall and are bypassed into D.
* **Serialising instructions** (CSR writes, xRET, FENCE.I, SFENCE.VMA, WFI)
  flush the pipeline behind them and refetch. fflags accumulation and FS=Dirty do
  not flush.
* Misaligned loads/stores trap (emulated by OpenSBI).
* Branches predicted not-taken.

### Memory system
* I$ / D$: 16 KiB, 4-way, 64 B lines, VIPT (4 KiB per way → no aliasing).
* D$ write-through, no write-allocate. No dirty state ⇒ FENCE.I = drain + I$
  invalidate; no flush loops.
* ITLB 8 / DTLB 16 entries, fully associative, 4K/2M/1G pages, no ASIDs
  (ASIDLEN=0; Linux supports this). SFENCE.VMA flushes everything.
* Hardware PTW, shared; A/D bits are *not* updated in hardware — a page fault is
  raised instead (allowed by the spec, Linux handles it).
* PMP: 16 entries, G=0, OFF/TOR/NA4/NAPOT.
* PMA: `addr < 0x8000_0000` is uncached I/O, DRAM at `0x8000_0000`.

### Internal bus
Simple in-order request/response bus, one outstanding transaction, 64-bit data,
8-beat line bursts. Every request gets a response (writes get one ack beat), so
ordering is trivially strong. An AXI bridge is used at the DDR controller boundary.

## 3. LiteX SoC

AION connects to LiteDRAM over AXI4 and to LiteX peripherals over 64-bit
Wishbone. DMA writes invalidate matching instruction and data cache lines.
The CPU complex includes the CLINT and PLIC. LiteX provides the BIOS,
UART, Ethernet, SD and SPI flash controllers.

`make bios` generates the peripheral map in `build/arty/csr.json`.
The SD image script uses it to generate the device tree.

## 4. Boot flow

1. The LiteX BIOS reads `boot.json` from the first SD partition (FAT32).
2. It loads Linux at `0x80200000` and starts OpenSBI at `0x80000000`.
3. OpenSBI 1.6 supplies the embedded device tree and jumps to Linux 6.12.6.
4. Linux mounts Debian 13 (trixie) from the second partition (ext4).

The demo image uses a root console with automatic login. Change the default
root password before enabling networking.

#!/usr/bin/env bash
# KianV AION
# Initiated by Hirosh Dabui <hirosh@dabui.de>
# SPDX-License-Identifier: Apache-2.0

# mk_sdcard.sh images|write|all - build the KianV AION boot SD card for the Arty A7.
#
#   images : DTS from the LiteX build (csr.json) -> OpenSBI with embedded FDT -> FAT boot
#            image (boot.json, Image, opensbi.bin) + ext4 Debian rootfs image
#   write  : switch the USB-SD-Mux to the host, partition the card, write both
#            partitions, grow the rootfs to the card size, switch back to the DUT
#
#   write-boot : rewrite only the FAT boot partition (set BOOT_ONLY=1 for 'images' to skip
#                the rootfs)
#
# Card layout: p1 FAT32 128 MiB (LiteX BIOS reads boot.json), p2 ext4 Debian root.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=$ROOT/build/sd
if [[ -z "${SOC:-}" && -f "$ROOT/build/arty/csr.json" && ! -f "$ROOT/build/arty-nocdc/csr.json" ]]; then SOC="$ROOT/build/arty"; fi
SOC=${SOC:-$ROOT/build/arty-nocdc}
MUX=${MUX:-/dev/usb-sd-mux/id-00048.01609}
CARD=${CARD:-/dev/disk/by-id/usb-LinuxAut_sdFST_HS-SD_MMC_00048.01609-0:0}
ROOTFS_TAR=${ROOTFS_TAR:-$ROOT/build/debian/rootfs.tar}
ROOTFS_SIZE=${ROOTFS_SIZE:-3G}
export PATH=$PATH:/usr/sbin

images() {
  mkdir -p "$OUT"
  local image
  image=${IMAGE:-$(nix build --no-link --print-out-paths "$ROOT#linux")/Image}
  # device tree
  python3 -m litex.tools.litex_json2dts_linux --root-device mmcblk0p2 "$SOC/csr.json" > "$OUT/aion.dts"
  sed -i 's/compatible = "riscv";/compatible = "kianv,aion", "riscv";/' "$OUT/aion.dts"
  sed -i 's/ ip=[^"]*//' "$OUT/aion.dts"     # Debian configures eth0 via DHCP
  [ -n "${BOOTARGS_EXTRA:-}" ] && sed -i "s#\(bootargs = \"[^\"]*\)\"#\1 ${BOOTARGS_EXTRA}\"#" "$OUT/aion.dts"
  # cap the SD clock (signal integrity through PmodMicroSD + USB-SD-Mux)
  sed -i "s/compatible = \"litex,mmc\";/compatible = \"litex,mmc\";\n                max-frequency = <${SD_MAX_HZ:-12500000}>;/" "$OUT/aion.dts"
  dtc -q -I dts -O dtb -o "$OUT/aion.dtb" "$OUT/aion.dts"
  # OpenSBI (generic platform, FDT embedded because the BIOS jumps with a1 = 0)
  "$ROOT/scripts/opensbi_fdt.sh" "$OUT" "$OUT/aion.dtb"
  # FAT boot partition
  cat > "$OUT/boot.json" <<'JSON'
{
  "Image":       "0x80200000",
  "opensbi.bin": "0x80000000"
}
JSON
  rm -f "$OUT/boot.vfat"
  mkfs.vfat -F 32 -n AIONBOOT -C "$OUT/boot.vfat" $((128 * 1024)) > /dev/null
  mcopy -i "$OUT/boot.vfat" "$OUT/boot.json" "$image" "$OUT/opensbi.bin" "$OUT/aion.dtb" ::/
  [ "${BOOT_ONLY:-0}" = 1 ] && { echo "boot image ready"; return; }
  # ext4 root from the exported Debian tree (no root privileges needed)
  rm -f "$OUT/rootfs.ext4"
  mke2fs -q -t ext4 -L rootfs -d "$ROOTFS_TAR" "$OUT/rootfs.ext4" "$ROOTFS_SIZE"
  printf 'kianv-aion\n' > "$OUT/hostname"
  printf '127.0.0.1 localhost\n127.0.1.1 kianv-aion\n::1 localhost ip6-localhost ip6-loopback\n' > "$OUT/hosts"
  printf 'nameserver 1.1.1.1\n' > "$OUT/resolv.conf"
  for f in hostname hosts resolv.conf; do
    debugfs -w -R "rm /etc/$f" "$OUT/rootfs.ext4" >/dev/null 2>&1 || true
    debugfs -w -R "write $OUT/$f /etc/$f" "$OUT/rootfs.ext4" >/dev/null
  done
  echo "images ready in $OUT"
}

write() {
  usbsdmux "$MUX" host
  for _ in $(seq 30); do [ -b "$CARD" ] && [ "$(blockdev --getsize64 "$CARD" 2>/dev/null || echo 0)" -gt 0 ] && break; sleep 1; done
  DEV=$(readlink -f "$CARD")
  echo "writing $DEV ($(blockdev --getsize64 "$DEV") bytes)"
  sfdisk -q "$DEV" <<EOF
label: dos
start=2048, size=262144, type=c, bootable
start=264192, type=83
EOF
  # partition device nodes are root-only; write through the whole-card node at offsets
  dd if="$OUT/boot.vfat"   of="$DEV" bs=4M seek=$((2048 * 512))   oflag=seek_bytes conv=fsync,notrunc status=none
  dd if="$OUT/rootfs.ext4" of="$DEV" bs=4M seek=$((264192 * 512)) oflag=seek_bytes conv=fsync,notrunc status=progress
  # the rootfs is grown to the full partition on first boot (aion-growfs.service)
  sync
  usbsdmux "$MUX" dut
  echo "card written, switched to DUT"
}

write_boot() {
  usbsdmux "$MUX" host
  for _ in $(seq 30); do [ -b "$CARD" ] && [ "$(blockdev --getsize64 "$CARD" 2>/dev/null || echo 0)" -gt 0 ] && break; sleep 1; done
  DEV=$(readlink -f "$CARD")
  dd if="$OUT/boot.vfat" of="$DEV" bs=4M seek=$((2048 * 512)) oflag=seek_bytes conv=fsync,notrunc status=none
  sync
  usbsdmux "$MUX" dut
  echo "boot partition written, switched to DUT"
}

case "${1:-all}" in
  write-boot) write_boot ;;
  images) images ;;
  write)  write ;;
  all)    images; write ;;
  *) echo "usage: $0 images|write|all"; exit 1 ;;
esac

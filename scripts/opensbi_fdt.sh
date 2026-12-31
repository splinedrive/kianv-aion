#!/usr/bin/env bash
# KianV AION
# Initiated by Hirosh Dabui <hirosh@dabui.de>
# SPDX-License-Identifier: Apache-2.0

# LiteX BIOS passes a1=0, so its OpenSBI image needs an embedded device tree.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=$(realpath "${1:?expected output directory}")
DTB=$(realpath -e "${2:?expected DTB}")
SRC=$(nix build --no-link --print-out-paths "$ROOT#opensbi-src")
mkdir -p "$OUT"
# Assembly embeds the DTB via .incbin, which make does not track.
OBJ=$(mktemp -d "$OUT/opensbi.XXXXXXXX")
trap 'rm -rf -- "$OBJ"' EXIT
make -s -j"${JOBS:-$(nproc)}" -C "$SRC" CROSS_COMPILE=riscv64-unknown-linux-gnu- \
    PLATFORM=generic PLATFORM_RISCV_ISA=rv64imafdc_zicsr_zifencei \
    FW_TEXT_START=0x80000000 FW_JUMP_ADDR=0x80200000 FW_JUMP_FDT_ADDR=0x87F00000 \
    FW_FDT_PATH="$DTB" O="$OBJ" > "$OUT/opensbi.log" 2>&1 || {
  tail -20 "$OUT/opensbi.log" >&2
  exit 1
}
cp "$OBJ/platform/generic/firmware/fw_jump.bin" "$OUT/opensbi.bin"

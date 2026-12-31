#!/usr/bin/env bash
# KianV AION
# Initiated by Hirosh Dabui <hirosh@dabui.de>
# SPDX-License-Identifier: Apache-2.0

# sd_mode.sh minimal|demo|full - select the boot mode on the SD card (rewrites only the boot partition)
#   demo : init=/sbin/aion-demo (no systemd, shell in < 1 min)
#   minimal : Debian/systemd with only the basic system + console (fast)
#   full : normal systemd boot
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
case "${1:-}" in
  demo) extra="init=/sbin/aion-demo" ;;
  full) extra="systemd.unit=multi-user.target" ;;
  minimal) extra="" ;;   # default.target -> aion-minimal.target in the image
  *) echo "usage: $0 minimal|demo|full"; exit 1 ;;
esac
BOOTARGS_EXTRA="$extra" BOOT_ONLY=1 "$ROOT/scripts/mk_sdcard.sh" images
"$ROOT/scripts/mk_sdcard.sh" write-boot

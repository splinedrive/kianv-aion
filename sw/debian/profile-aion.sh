# KianV AION
# Initiated by Hirosh Dabui <hirosh@dabui.de>
# SPDX-License-Identifier: Apache-2.0

# KianV AION banner on the serial console (aion-demo shows it itself and sets AION_INFO_SHOWN)
if [ -z "$AION_INFO_SHOWN" ]; then
  case "$(tty)" in
    /dev/console|/dev/ttyLXU0) /usr/local/bin/aion-info ;;
  esac
fi

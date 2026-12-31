# KianV AION
# Initiated by Hirosh Dabui <hirosh@dabui.de>
# SPDX-License-Identifier: Apache-2.0

# fpga/boot_from_flash.tcl - restart the FPGA from its QSPI flash (like a power cycle).
open_hw_manager
connect_hw_server -allow_non_jtag
open_hw_target [lindex [get_hw_targets *210319AFED71*] 0]
set dev [lindex [get_hw_devices xc7a100t*] 0]
boot_hw_device $dev
close_hw_target

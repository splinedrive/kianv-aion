# KianV AION
# Initiated by Hirosh Dabui <hirosh@dabui.de>
# SPDX-License-Identifier: Apache-2.0

# fpga/program.tcl - program the Arty over JTAG with Vivado's hardware server (volatile).
# usage: vivado -mode batch -source fpga/program.tcl -tclargs <file.bit>
open_hw_manager
connect_hw_server -allow_non_jtag
open_hw_target [lindex [get_hw_targets *210319AFED71*] 0]
set dev [lindex [get_hw_devices xc7a100t*] 0]
current_hw_device $dev
set_property PROGRAM.FILE [lindex $argv 0] $dev
program_hw_devices $dev
close_hw_target

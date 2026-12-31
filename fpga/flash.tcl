# KianV AION
# Initiated by Hirosh Dabui <hirosh@dabui.de>
# SPDX-License-Identifier: Apache-2.0

# fpga/flash.tcl - write a bitstream into the Arty A7 QSPI flash with Vivado (persistent boot).
# usage: vivado -mode batch -source fpga/flash.tcl -tclargs <file.bit> [flash_part]
set bit  [lindex $argv 0]
set part [expr {[llength $argv] > 1 ? [lindex $argv 1] : "s25fl128sxxxxxx0-spi-x1_x2_x4"}]
set mcs  [file rootname $bit].mcs
write_cfgmem -force -format mcs -size 16 -interface SPIx4 \
    -loadbit "up 0x00000000 $bit" -file $mcs
open_hw_manager
connect_hw_server -allow_non_jtag
open_hw_target [lindex [get_hw_targets *210319AFED71*] 0]
set dev [lindex [get_hw_devices xc7a100t*] 0]
current_hw_device $dev
refresh_hw_device -update_hw_probes false $dev
create_hw_cfgmem -hw_device $dev [lindex [get_cfgmem_parts $part] 0]
set mem [get_property PROGRAM.HW_CFGMEM $dev]
set_property PROGRAM.ADDRESS_RANGE {use_file} $mem
set_property PROGRAM.FILES [list $mcs] $mem
set_property PROGRAM.PRM_FILE {} $mem
set_property PROGRAM.UNUSED_PIN_TERMINATION {pull-none} $mem
set_property PROGRAM.BLANK_CHECK 0 $mem
set_property PROGRAM.ERASE 1 $mem
set_property PROGRAM.CFG_PROGRAM 1 $mem
set_property PROGRAM.VERIFY 1 $mem
set_property PROGRAM.CHECKSUM 0 $mem
create_hw_bitstream -hw_device $dev [get_property PROGRAM.HW_CFGMEM_BITFILE $dev]
program_hw_devices $dev
refresh_hw_device $dev
program_hw_cfgmem -hw_cfgmem $mem
# boot the FPGA from the freshly written flash
boot_hw_device $dev
close_hw_target

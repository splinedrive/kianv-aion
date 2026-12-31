# KianV AION
# Initiated by Hirosh Dabui <hirosh@dabui.de>
# SPDX-License-Identifier: Apache-2.0

# fpga/timing_paths.tcl - list the worst paths of a routed checkpoint, one line each:
#   slack  levels  startpoint -> endpoint
# usage: vivado -mode batch -source fpga/timing_paths.tcl -tclargs <route.dcp> <out.txt> [n]
set dcp [lindex $argv 0]
set out [lindex $argv 1]
set n   [expr {[llength $argv] > 2 ? [lindex $argv 2] : 60}]
open_checkpoint $dcp
set fh [open $out w]
foreach p [get_timing_paths -max_paths $n -nworst 1 -unique_pins -sort_by slack] {
  puts $fh [format "%8.3f %3d  %s -> %s" [get_property SLACK $p] [get_property LOGIC_LEVELS $p] \
      [get_property STARTPOINT_PIN $p] [get_property ENDPOINT_PIN $p]]
}
close $fh

# KianV AION
# Initiated by Hirosh Dabui <hirosh@dabui.de>
# SPDX-License-Identifier: Apache-2.0

# fpga/rqs.tcl - AMD Report QoR Suggestions from a routed checkpoint.
# usage: vivado -mode batch -source fpga/rqs.tcl -tclargs <route.dcp> <out.rqs>
# The next fpga/arty.py build reads <out.rqs> before synthesis (read_qor_suggestions).
set dcp [lindex $argv 0]
set rqs [lindex $argv 1]
open_checkpoint $dcp
report_qor_suggestions -max_paths 100 -file [file rootname $rqs]_report.txt
write_qor_suggestions -force $rqs

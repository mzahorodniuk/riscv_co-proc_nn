# Description: Drive NNCTL (the NN co-processor's AXI front-end) from the host
#              through the JTAG-to-AXI master while the CPU keeps using the
#              co-processor through its APU port: the arbiter test on the board.
#              Only read-only ops are issued (INFO, STAT), since the RM's state
#              (feature registers, last run) belongs to whoever runs inferences.
#              Every INFO answer is checked; STAT must not be an error.
#              Assumes an open connection to the device (open_hw_manager.tcl).
# Args:
#  $1: number of iterations (each: INFO 0, INFO RM_ID, INFO CRC, STAT)
#  $2: NNCTL base address (default 0x00060000)

set n    [lindex $argv 0]
set base [expr { $argc > 1 ? [lindex $argv 1] : 0x00060000 }]
set axi  [get_hw_axis hw_axi_1]
reset_hw_axi $axi

proc nnctl_wr { axi addr data } {
    set t [create_hw_axi_txn wr_txn $axi -type write -force -address [format %08x $addr] -data [format %08x $data] -len 1]
    run_hw_axi -quiet $t
}
proc nnctl_rd { axi addr } {
    set t [create_hw_axi_txn rd_txn $axi -type read -force -address [format %08x $addr] -len 1]
    run_hw_axi -quiet $t
    return [expr 0x[get_property DATA $t]]
}

# Reference answers, read once
nnctl_wr $axi $base 1
set rm_id [nnctl_rd $axi [expr {$base + 0x100}]]
nnctl_wr $axi $base 2
set crc   [nnctl_rd $axi [expr {$base + 0x100}]]
puts [format "\[NNCTL\] status 0x%08x RM_ID 0x%08x CRC 0x%08x" [nnctl_rd $axi [expr {$base + 0xC}]] $rm_id $crc]

set ok 0
set bad 0
set t0 [clock milliseconds]
for { set i 0 } { $i < $n } { incr i } {
    nnctl_wr $axi $base 0
    set shim [nnctl_rd $axi [expr {$base + 0x100}]]
    if { ($shim >> 16) == 0x4E4E } { incr ok } else { incr bad; puts [format "\[NNCTL\] shim info 0x%08x" $shim] }
    nnctl_wr $axi $base 1
    set r [nnctl_rd $axi [expr {$base + 0x100}]]
    if { $r == $rm_id } { incr ok } else { incr bad; puts [format "\[NNCTL\] RM_ID 0x%08x" $r] }
    nnctl_wr $axi $base 2
    set r [nnctl_rd $axi [expr {$base + 0x100}]]
    if { $r == $crc } { incr ok } else { incr bad; puts [format "\[NNCTL\] CRC 0x%08x" $r] }
    set r [nnctl_rd $axi [expr {$base + 0x100 + 4 * 3}]]
    if { ($r & 0x80000000) == 0 } { incr ok } else { incr bad; puts [format "\[NNCTL\] STAT 0x%08x" $r] }
}
set t1 [clock milliseconds]
puts "\[NNCTL\] $n iterations, [expr {4 * $n}] ops in [expr {$t1 - $t0}] ms: ok=$ok bad=$bad"
puts [expr {$bad == 0 ? "\[NNCTL\] RESULT: PASS" : "\[NNCTL\] RESULT: FAIL"}]

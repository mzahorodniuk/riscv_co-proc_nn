# Description: A sequence of partial reconfigurations of the NN co-processor's
#              RP in one Vivado session, for the swap test and its timeline:
#              for each partial, wait DWELL seconds, then decouple, program it,
#              recouple. Prints one line per event with the host's epoch time
#              in ms, so the device's per-second log can be aligned with it:
#                [SWAP] <ms> decouple|programmed|recoupled <partial> ...
#              Assumes an open connection to the device (open_hw_manager.tcl).
# Args:
#  $1: dwell time in s before each swap
#  $2: JTAG TCK in Hz (0: keep open_hw_manager.tcl's)
#  $3...: partial bitstreams, loaded in this order

if { $argc < 3 } {
    puts "Usage: swap_sequence.tcl <dwell_s> <tck_hz> <partial.bit> ..."
    return
}
set dwell    [lindex $argv 0]
set tck      [lindex $argv 1]
set partials [lrange $argv 2 end]
foreach p $partials {
    if { ![file exists $p] } { error "\[ERROR\] $p not found" }
}
if { $tck != 0 } {
    set_property PARAM.FREQUENCY $tck [get_hw_targets $hw_target]
}
set tck [get_property PARAM.FREQUENCY [get_hw_targets $hw_target]]

# The VIO objects must be looked up again after programming (see program_partial.tcl)
proc nn_set_decouple { hw_device value } {
    set hw_vio   [get_hw_vios -of_objects $hw_device -filter {CELL_NAME=~vio_inst}]
    set hw_probe [get_hw_probes nn_decouple -of_objects $hw_vio]
    if { $hw_probe == "" } { error "\[ERROR\] Probe nn_decouple not found" }
    set_property OUTPUT_VALUE $value $hw_probe
    commit_hw_vio $hw_probe
}

puts "\[SWAP\] [clock milliseconds] start TCK $tck Hz, dwell $dwell s"
foreach p $partials {
    after [expr {int($dwell * 1000)}]
    set name "[file tail [file dirname $p]]/[file tail $p]"
    set t0 [clock milliseconds]
    nn_set_decouple $hw_device 1
    set t1 [clock milliseconds]
    set_property PROGRAM.FILE $p $hw_device
    program_hw_devices $hw_device
    set t2 [clock milliseconds]
    refresh_hw_device $hw_device
    nn_set_decouple $hw_device 0
    set t3 [clock milliseconds]
    puts "\[SWAP\] $t1 decouple $name"
    puts "\[SWAP\] $t2 programmed $name [file size $p] bytes program_hw_devices [expr {$t2 - $t1}] ms"
    puts "\[SWAP\] $t3 recoupled $name decoupled for [expr {$t3 - $t1}] ms"
}
after [expr {int($dwell * 1000)}]
puts "\[SWAP\] [clock milliseconds] end"

# Description: Set the NN co-processor's decouple bit (VIO probe nn_decouple).
#              While it is 1 the static shim answers every co-processor
#              instruction with NN_ERR_DECOUPLED and holds the RP in reset.
# Args:
#  $1: 1 = decouple, 0 = recouple

if { $argc != 1 } {
    puts "Usage: coproc_decouple.tcl <0|1>"
    return
}
set value [lindex $argv 0]

set hw_vio [get_hw_vios -of_objects [get_hw_devices $hw_device] -filter {CELL_NAME=~vio_inst}]
if { $hw_vio == "" } {
    error "\[ERROR\] VIO vio_inst not found!"
}
set hw_probe [get_hw_probes nn_decouple -of_objects $hw_vio]
if { $hw_probe == "" } {
    error "\[ERROR\] Probe nn_decouple not found (bitstream without the decouple wiring?)"
}

puts "\[INFO\] nn_decouple <= $value"
set_property OUTPUT_VALUE $value $hw_probe
commit_hw_vio $hw_probe

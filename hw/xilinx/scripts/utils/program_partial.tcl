# Description: Load a partial bitstream into the NN co-processor's
#              Reconfigurable Partition while the rest of the SoC keeps running:
#              decouple (VIO nn_decouple = 1), program the partial bitstream,
#              recouple. RESET_AFTER_RECONFIG resets the new RM. Prints the file
#              size and the time program_hw_devices took. Assumes an open
#              connection to the device (open_hw_manager.tcl).
# Args:
#  $1: partial bitstream (<run>/simplyv_nn_coproc_u_nn_rp_u_partial.bit)
# Env (optional):
#  XILINX_JTAG_FREQ  JTAG TCK in Hz (default: open_hw_manager.tcl's 5 MHz)

if { $argc != 1 } {
    puts "Usage: program_partial.tcl <partial.bit>"
    return
}
set partial [lindex $argv 0]
if { ![file exists $partial] } {
    error "\[ERROR\] $partial not found"
}

if { [info exists ::env(XILINX_JTAG_FREQ)] && $::env(XILINX_JTAG_FREQ) != "" } {
    set_property PARAM.FREQUENCY $::env(XILINX_JTAG_FREQ) [get_hw_targets $hw_target]
}
set tck [get_property PARAM.FREQUENCY [get_hw_targets $hw_target]]

# The VIO objects must be looked up again after programming: program_hw_devices
# invalidates them (using the old handle crashes Vivado)
proc nn_set_decouple { hw_device value } {
    set hw_vio   [get_hw_vios -of_objects $hw_device -filter {CELL_NAME=~vio_inst}]
    set hw_probe [get_hw_probes nn_decouple -of_objects $hw_vio]
    if { $hw_probe == "" } {
        error "\[ERROR\] Probe nn_decouple not found"
    }
    set_property OUTPUT_VALUE $value $hw_probe
    commit_hw_vio $hw_probe
}

nn_set_decouple $hw_device 1
set t0 [clock milliseconds]
set_property PROGRAM.FILE $partial $hw_device
program_hw_devices $hw_device
set t1 [clock milliseconds]
refresh_hw_device $hw_device
nn_set_decouple $hw_device 0

puts "\[PARTIAL\] [file tail [file dirname $partial]]/[file tail $partial]: [file size $partial] bytes, programmed in [expr {$t1 - $t0}] ms at TCK $tck Hz"

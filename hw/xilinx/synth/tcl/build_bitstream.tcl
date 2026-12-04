# Author: Vincenzo Maisto <vincenzo.maisto2@unina.it>
# Author: Manuel Maddaluno <manuel.maddaluno@unina.it>
# Description: Create a Vivado project, import sources and IPs and run: elaboration,
#              synthesis and implementation up to bitstream generation.
# Input args:
#    None
# Note:
#   This script entirely relies on enironment variables
#   DFX=1 builds the NN co-processor as a Reconfigurable Partition with the RMs
#   in NN_RMS (see dfx_setup.tcl); the first one is built into the static design.

# Parallel runs (synthesis of the static design and the RMs, implementation of
# the child configurations): VIVADO_JOBS, default 1
if { [info exists ::env(VIVADO_JOBS)] && $::env(VIVADO_JOBS) ne "" } { set jobs $::env(VIVADO_JOBS) } else { set jobs 1 }
puts "\[INFO\] launch_runs -jobs $jobs"

set dfx [expr { [info exists ::env(DFX)] && $::env(DFX) == 1 }]
if { $dfx } {
    if { ![info exists ::env(NN_RMS)] } { set ::env(NN_RMS) "q f" }
    set ::env(NN_RM) [lindex $::env(NN_RMS) 0]
    puts "\[DFX\] enabled, RMs $::env(NN_RMS)"
}

########################
# Setup Vivado project #
########################
# Create new project (force)
create_project $::env(XILINX_PROJECT_NAME) . -part $::env(XILINX_PART_NUMBER) -force
set_property board_part $::env(XILINX_BOARD_PART) [current_project]

#######################
# Suppress Message(s) #
#######################
source $::env(XILINX_SYNTH_TCL_ROOT)/suppress_messages.tcl

###################
# Verilog defines #
###################
source $::env(XILINX_SYNTH_TCL_ROOT)/verilog_defines.tcl

###############
# Add sources #
###############

# RTL
source $::env(XILINX_SYNTH_TCL_ROOT)/add_xilinx_sources.tcl

# Load constraints
import_files -fileset constrs_1 -norecurse $::env(XILINX_ROOT)/synth/constraints/$::env(XILINX_PROJECT_NAME).xdc
import_files -fileset constrs_1 -norecurse $::env(XILINX_ROOT)/synth/constraints/$::env(BOARD).xdc
# Management pins: the W5500 on Pmod JA, or the on-board PHY (MGMT_LITEETH)
if { [info exists mgmt_liteeth] && $mgmt_liteeth } {
    import_files -fileset constrs_1 -norecurse $::env(XILINX_ROOT)/synth/constraints/$::env(BOARD)-liteeth.xdc
} elseif { [info exists mgmt_eth] && $mgmt_eth } {
    import_files -fileset constrs_1 -norecurse $::env(XILINX_ROOT)/synth/constraints/$::env(BOARD)-w5500.xdc
}
# Optional extra constraints (XDC_EXTRA: space-separated paths), e.g. the Fmax
# probe synth/constraints/fmax_mbus_40mhz.xdc
if { [info exists ::env(XDC_EXTRA)] && $::env(XDC_EXTRA) ne "" } {
    foreach x $::env(XDC_EXTRA) {
        puts "\[INFO\] extra constraints $x"
        import_files -fileset constrs_1 -norecurse $x
    }
}

# Import IPS
puts "\[INFO\] Importing IPs: $::env(IP_LIST_XCI)"
import_ip $::env(IP_LIST_XCI)

######################
# Project properties #
######################
# TODO: Which memory IP was this for?
set_property XPM_LIBRARIES XPM_MEMORY [current_project]

# Set top level module
set_property top $::env(XILINX_PROJECT_NAME) [current_fileset]

# Generate compilation order
update_compile_order -fileset sources_1

# Reports directory
set project_dir [get_property directory [current_project]]
set report_dir $project_dir/reports
exec mkdir -p $report_dir

##########
# Linter #
##########

# Run linter
set lint_filename $report_dir/lint.log
synth_design -lint -file $lint_filename

# Read-back file
set fp [open $lint_filename r]
set file_data [read $fp]
close $fp
# Parse for critical warnings. The summary table gives each critical rule
# ("| ASSIGN-2 | CRITICAL WARNING | ..."); the detail rows give the file of
# each finding. Findings in third-party RTL taken as is (lint_waived_files:
# the management controller's PicoRV32; the generated LiteEth core
# of MGMT_LITEETH) do not stop the build.
set lint_waived_files [list picorv32.v liteeth_core.v]
set lines [split $file_data "\n"]
set substring "CRITICAL WARNING"
set line_cnt 0
set critical_found "false"
foreach line_value $lines {
    set line_cnt [expr $line_cnt + 1]
    if {[string first $substring $line_value] != -1} {
        set rule [string trim [lindex [split $line_value "|"] 1]]
        set own 0
        foreach detail $lines {
            set f [split $detail "|"]
            if {[llength $f] > 7 && [string trim [lindex $f 1]] eq $rule &&
                [lsearch -exact $lint_waived_files [string trim [lindex $f 6]]] < 0} {
                set own 1
            }
        }
        if { $own } {
            puts "\[ERROR\] Found $substring during linting! $lint_filename:$line_cnt"
            set critical_found "true"
        } else {
            puts "\[INFO\] $rule: only in waived third-party files ($lint_waived_files)"
        }
    }
}
# Exit if found
if { $critical_found == "true" } {
    exit 1
}

###################
# RTL elaboration #
###################
synth_design -rtl -name rtl_1

#######
# DFX #
#######
# After lint and elaboration, which see the whole design with the first RM
if { $dfx } {
    close_design
    source $::env(XILINX_SYNTH_TCL_ROOT)/dfx_setup.tcl
}

#############
# Synthesis #
#############
# Set strategy
set_property STRATEGY                                           $::env(SYNTH_STRATEGY)   [get_runs synth_1]
# High-performance build, for deployment
if { $::env(HIGH_PERF_BUILD) == 1 } {
    # Enable retiming in synthesis
    set_property STEPS.SYNTH_DESIGN.ARGS.RETIMING               true                     [get_runs synth_1]
} else {
    # Regular development build
    # Preserve the net names and hierarchy for debug
    set_property STEPS.SYNTH_DESIGN.ARGS.FLATTEN_HIERARCHY          none                     [get_runs synth_1]
    set_property STEPS.SYNTH_DESIGN.ARGS.KEEP_EQUIVALENT_REGISTERS  true                     [get_runs synth_1]
}

# Run
if { $dfx } {
    launch_runs -jobs $jobs synth_1 {*}$::dfx_rm_synth_runs
    foreach r [concat synth_1 $::dfx_rm_synth_runs] { wait_on_run $r }
} else {
    launch_runs -jobs $jobs synth_1
    wait_on_run synth_1
}
# A $readmem file synthesis could not open leaves a memory empty with only a
# critical warning (the management controller's firmware): stop
set synth_log [file join [get_property DIRECTORY [get_runs synth_1]] runme.log]
if { [file exists $synth_log] } {
    set fp [open $synth_log r]; set synth_text [read $fp]; close $fp
    if { [string first "Synth 8-4445" $synth_text] >= 0 } {
        puts "\[ERROR\] synthesis could not open a \$readmem file (Synth 8-4445): $synth_log"
        exit 1
    }
}
# Open synthesized design
open_run synth_1 -name synth_1
# Genate reports
check_timing -verbose                                       -file $report_dir/post_synth.check_timing.rpt
report_utilization -hierarchical -hierarchical_percentage   -file $report_dir/post_synth.utilization.rpt

############
# Add ILAs #
############
# NOTE: if not using FLATTEN_HIERARCHY and KEEP_EQUIVALENT_REGISTERS in synthesis,
#       marking nets for MARK_DEBUG in the post-synthesis netlist might be difficult.
if { $::env(XILINX_ILA) == 1 && !$dfx } {
    source $::env(XILINX_SYNTH_TCL_ROOT)/mark_debug_nets.tcl
    source $::env(XILINX_SYNTH_TCL_ROOT)/add_ila.tcl
}

##################
# Implementation #
##################
# Set strategy
set_property STRATEGY                                       $::env(IMPL_STRATEGY)    [get_runs impl_1]
# High-performance build, for deployment
if { $::env(HIGH_PERF_BUILD) == 1 } {
    # Enable physical optimizations (longer runtime)
    set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED               true                      [get_runs impl_1]
    set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED    true                      [get_runs impl_1]
    # Enable moere aggressive routing (longer runtime)
    set_property STEPS.ROUTE_DESIGN.ARGS.DIRECTIVE              $::env(HIGH_PERF_ROUTING) [get_runs impl_1]
}
# Runtime optimized build
# set_property "steps.place_design.args.directive"            "RuntimeOptimized"       [get_runs impl_1]
# set_property "steps.route_design.args.directive"            "RuntimeOptimized"       [get_runs impl_1]

# Run
if { $dfx } {
    # Child runs reuse impl_1's static placement and routing
    launch_runs -jobs $jobs impl_1 {*}$::dfx_child_runs -to_step write_bitstream
    foreach r [concat impl_1 $::dfx_child_runs] { wait_on_run $r }
    # Every configuration must share the same static design
    set routed_dcps [lmap r $::dfx_child_runs {string cat [get_property DIRECTORY [get_runs $r]] /simplyv_routed.dcp}]
    pr_verify -full_check -initial [get_property DIRECTORY [get_runs impl_1]]/simplyv_routed.dcp \
        -additional $routed_dcps -file $report_dir/pr_verify.rpt
} else {
    launch_runs -jobs $jobs impl_1 -to_step write_bitstream
    wait_on_run impl_1
}
# Open implemented design
open_run impl_1

# Generate reports
check_timing                                                              -file $report_dir/post_impl.check_timing.rpt
report_timing -max_paths 100 -nworst 100 -delay_type max -sort_by slack   -file $report_dir/post_impl.timing_WORST_100.rpt
report_timing -nworst 1 -delay_type max -sort_by group                    -file $report_dir/post_impl.timing.rpt
report_utilization -hierarchical -hierarchical_percentage                 -file $report_dir/post_impl.utilization.rpt
report_timing_summary                                                     -file $report_dir/post_impl.timing_summary.rpt
# Memory map of the management controller's firmware RAM, for updatemem
# (hw/xilinx/mgmt/fw_update.sh: new firmware without a new implementation).
# The .rpt name has keep_build.sh copy it with the reports.
if { [info exists mgmt_eth] && $mgmt_eth && !$mgmt_liteeth } {
    source $::env(XILINX_ROOT)/mgmt/write_mmi.tcl
    mgmt_write_mmi $report_dir/mgmt_ram.mmi.rpt
}

# Print info
puts "    \[REPORT\] prj         [current_project]
    \[REPORT\] strategy    [get_property STRATEGY       [get_runs]]
    \[REPORT\] status      [get_property status         [get_runs]]
    \[REPORT\] elapsed     [get_property stats.elapsed  [get_runs]]
    \[REPORT\] wns         [get_property stats.wns      [get_runs impl_1]]
    \[REPORT\] whs         [get_property stats.whs      [get_runs impl_1]]
    \[PARAMETERS\] SIMPLYV_PROFILE     = $::env(SIMPLYV_PROFILE)
    \[PARAMETERS\] XILINX_BOARD_PART   = $::env(XILINX_BOARD_PART)
    \[PARAMETERS\] VIO_RESETN_DEFAULT  = $::env(VIO_RESETN_DEFAULT)
    \[PARAMETERS\] CORE_SELECTOR       = $::env(CORE_SELECTOR)
    \[PARAMETERS\] MAIN_CLOCK_FREQ_MHZ = $::env(MAIN_CLOCK_FREQ_MHZ)
    \[PARAMETERS\] HIGH_PERF_BUILD     = $::env(HIGH_PERF_BUILD)
    \[PARAMETERS\] HIGH_PERF_ROUTING   = $::env(HIGH_PERF_ROUTING)
    \[PARAMETERS\] XILINX_ILA          = $::env(XILINX_ILA)
    \[PARAMETERS\] XILINX_ILA_CLOCK    = $::env(XILINX_ILA_CLOCK)
"

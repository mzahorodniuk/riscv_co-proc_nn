# Description: Pblock sweep: one implementation of a kept DFX project with
#              another floorplan, reusing its synthesis (static and RMs).
#   vivado -mode batch -source pblock_impl.tcl -tclargs <xpr> <pblock xdc> <probe xdc|-> \
#          <place directive|-> <budget ns> <out dir> [<to_step>, default write_bitstream]
# Writes <out>/result.txt (key=value).

lassign $argv xpr pblock_xdc probe_xdc directive budget out to_step
set pblock_xdc [file normalize $pblock_xdc]
if { $probe_xdc ne "-" } { set probe_xdc [file normalize $probe_xdc] }
set out [file normalize $out]
if { $to_step eq "" } { set to_step write_bitstream }
set jobs [expr {[info exists ::env(VIVADO_JOBS)] ? $::env(VIVADO_JOBS) : 3}]
source [file dirname [info script]]/pblock_metrics.tcl
file mkdir $out
set res [open $out/result.txt w]
proc kv { k v } { global res; puts $res "$k=$v"; flush $res }
kv pblock_xdc $pblock_xdc; kv probe_xdc $probe_xdc; kv directive $directive; kv budget_ns $budget

open_project $xpr
set synth_runs [lsort [get_property NAME [get_runs -filter {IS_SYNTHESIS}]]]
set impl_runs  [lsort [get_property NAME [get_runs -filter {IS_IMPLEMENTATION && NAME =~ "impl_*"}]]]
set children   [lsearch -all -inline -not -exact $impl_runs impl_1]
set synth_dcp  [get_property DIRECTORY [get_runs synth_1]]/simplyv.dcp
set synth_mtime [file mtime $synth_dcp]

# Constraints: drop the old floorplan and probes, add the new ones (implementation only)
foreach f [get_files -quiet -of_objects [get_filesets constrs_1] -filter {NAME =~ *nn_rp_pblock_* || NAME =~ *fmax_mbus*}] {
    puts "\[SWEEP\] remove $f"
    remove_files -fileset constrs_1 $f
}
set add [list $pblock_xdc]
if { $probe_xdc ne "-" } { lappend add $probe_xdc }
foreach f $add {
    add_files -fileset constrs_1 -norecurse $f
    set_property USED_IN_SYNTHESIS false [get_files $f]
    set_property USED_IN_IMPLEMENTATION true [get_files $f]
    puts "\[SWEEP\] add $f"
}
# The mtime check below tells whether synthesis ran again
kv synth_status_before [join [lmap r $synth_runs {string map {" " "_"} [get_property STATUS [get_runs $r]]}] ","]

# Placement directive (tool-variation runs); "-" keeps the strategy's
foreach r $impl_runs {
    if { $directive ne "-" } { set_property STEPS.PLACE_DESIGN.ARGS.DIRECTIVE $directive [get_runs $r] }
    kv place_directive_$r [get_property STEPS.PLACE_DESIGN.ARGS.DIRECTIVE [get_runs $r]]
}

foreach r [lreverse $impl_runs] { reset_run [get_runs $r] }
set t0 [clock seconds]
if { [catch { launch_runs -jobs $jobs {*}$impl_runs -to_step $to_step } err] } {
    kv launch_error [string map {"\n" " "} $err]
}
foreach r $impl_runs { catch { wait_on_run $r } }
kv impl_wall_s [expr {[clock seconds] - $t0}]
kv synth_rerun [expr {[file mtime $synth_dcp] != $synth_mtime}]
foreach r $impl_runs {
    kv status_$r [string map {" " "_"} [get_property STATUS [get_runs $r]]]
    kv progress_$r [get_property PROGRESS [get_runs $r]]
    kv elapsed_$r [get_property STATS.ELAPSED [get_runs $r]]
}

if { $to_step ne "write_bitstream" } { close $res; exit 0 }

# Every configuration must share the same static design
set dcps {}
foreach r $impl_runs {
    set d [get_property DIRECTORY [get_runs $r]]/simplyv_routed.dcp
    if { [file exists $d] } { dict set dcps $r $d }
}
set pv NA
if { [dict exists $dcps impl_1] && [dict size $dcps] == [llength $impl_runs] } {
    set add_dcps [lmap r $children {dict get $dcps $r}]
    if { [catch { pr_verify -full_check -initial [dict get $dcps impl_1] -additional $add_dcps -file $out/pr_verify.rpt } e] } {
        set pv FAIL
    } else {
        set fp [open $out/pr_verify.rpt r]; set t [read $fp]; close $fp
        set pv [expr {[regexp {PR_VERIFY: check points .* are compatible} $t] ? "PASS" : "FAIL"}]
    }
}
kv pr_verify $pv

# Bitstreams, run reports and metrics, per run
foreach r $impl_runs {
    set d [get_property DIRECTORY [get_runs $r]]
    file mkdir $out/$r
    foreach f [glob -nocomplain $d/*.bit $d/*timing_summary_routed.rpt $d/*utilization_placed.rpt $d/simplyv_routed.dcp] {
        file copy -force $f $out/$r/
    }
    if { [file exists $d/runme.log] } { file copy -force $d/runme.log $out/$r/runme.txt }
}
close_project
foreach r $impl_runs {
    if { [dict exists $dcps $r] } {
        if { [catch { pblock_metrics [dict get $dcps $r] $budget $out/$r/metrics.txt $out/$r/m } e] } {
            kv metrics_error_$r [string map {"\n" " "} $e]
        }
    }
}
kv done 1
close $res

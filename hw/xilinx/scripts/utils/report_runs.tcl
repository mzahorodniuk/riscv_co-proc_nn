# Description: Per-run reports of a finished build, for keeping it
#              (scripts/utils/keep_build.sh): for every implementation run with
#              a routed checkpoint, the hierarchical utilization and, in DFX
#              builds, the Pblock's utilization.
# Args:
#  $1: <project>.runs directory
#  $2: output directory

set runs_dir [lindex $argv 0]
set out_dir  [lindex $argv 1]
foreach dcp [lsort [glob -nocomplain $runs_dir/impl_*/simplyv_routed.dcp]] {
    set run [file tail [file dirname $dcp]]
    open_checkpoint $dcp
    report_utilization -hierarchical -hierarchical_percentage -file $out_dir/hier_utilization_${run}.rpt
    report_utilization -file $out_dir/utilization_${run}.rpt
    if { [llength [get_pblocks -quiet pblock_nn_rp]] } {
        report_utilization -pblocks [get_pblocks pblock_nn_rp] -file $out_dir/pblock_utilization_${run}.rpt
    }
    close_design
}

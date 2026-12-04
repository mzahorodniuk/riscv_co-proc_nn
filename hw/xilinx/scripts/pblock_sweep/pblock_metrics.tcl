# Description: Pblock sweep: metrics of one routed checkpoint, written as
#              key=value lines. Overall WNS/TNS/WHS; the worst setup path of
#              the main clock (clk_40) per path class (inside the RP, static to
#              RP, RP to static, static only); the Fmax each class implies for
#              the given budget (setup budget = period - probe uncertainty);
#              the Pblock's and the whole design's utilization.
# Use: source it, then pblock_metrics <routed dcp> <budget ns> <out.txt> <rpt prefix>

proc pm_kv { fh k v } { puts $fh "$k=$v" }

proc pm_path { fh cls p budget } {
    if { [llength $p] == 0 } { pm_kv $fh ${cls}_slack NA; return }
    set s [get_property SLACK $p]
    pm_kv $fh ${cls}_slack $s
    pm_kv $fh ${cls}_fmax_mhz [format %.2f [expr {1000.0 / ($budget - $s)}]]
    pm_kv $fh ${cls}_levels [get_property LOGIC_LEVELS $p]
    set dp [get_property DATAPATH_DELAY $p]
    set nd [get_property DATAPATH_NET_DELAY $p]
    pm_kv $fh ${cls}_datapath_ns $dp
    pm_kv $fh ${cls}_net_share [expr {$dp > 0 ? [format %.3f [expr {$nd / $dp}]] : "NA"}]
    pm_kv $fh ${cls}_from [get_property STARTPOINT_PIN $p]
    pm_kv $fh ${cls}_to [get_property ENDPOINT_PIN $p]
}

# "| Site Type | ... |" rows of report_utilization: used and available
proc pm_util { fh prefix rpt rows used_col avail_col } {
    foreach line [split $rpt "\n"] {
        set f [lmap x [split $line "|"] {string trim $x}]
        if { [llength $f] < 5 } { continue }
        set name [regsub {\*$} [lindex $f 1] ""]
        foreach {key row} $rows {
            if { $name eq $row } {
                pm_kv $fh ${prefix}_${key}_used  [lindex $f $used_col]
                pm_kv $fh ${prefix}_${key}_avail [lindex $f $avail_col]
            }
        }
    }
}

proc pblock_metrics { dcp budget out rpt } {
    open_checkpoint $dcp
    set fh [open $out w]
    pm_kv $fh dcp $dcp
    pm_kv $fh budget_ns $budget
    # Overall, every clock
    set p [get_timing_paths -setup -max_paths 1 -nworst 1]
    pm_kv $fh wns [get_property SLACK $p]
    set h [get_timing_paths -hold -max_paths 1 -nworst 1]
    pm_kv $fh whs [get_property SLACK $h]
    set ts [report_timing_summary -no_detailed_paths -no_check_timing -return_string]
    set lines [split $ts "\n"]
    set i [lsearch -regexp $lines {Design Timing Summary}]
    if { $i >= 0 } {
        foreach l [lrange $lines $i end] {
            if { [regexp {^\s*(-?\d+\.\d+)\s+(-?\d+\.\d+)\s+(\d+)\s+(\d+)} $l -> w t n tot] } {
                pm_kv $fh tns $t
                pm_kv $fh failing_endpoints $n
                break
            }
        }
    }
    # Path classes on the main clock
    set clk [get_clocks clk_40_xlnx_clk_wiz]
    set rp  [get_cells -quiet -hier -filter {IS_PRIMITIVE && NAME =~ nn_coproc_u/nn_rp_u/*}]
    set st  [get_cells -quiet -hier -filter {IS_PRIMITIVE && NAME !~ nn_coproc_u/nn_rp_u/*}]
    pm_kv $fh rp_cells [llength $rp]
    pm_path $fh all [get_timing_paths -setup -max_paths 1 -group $clk] $budget
    pm_path $fh static [get_timing_paths -setup -max_paths 1 -group $clk -from $st -to $st] $budget
    if { [llength $rp] } {
        pm_path $fh intra [get_timing_paths -setup -max_paths 1 -group $clk -from $rp -to $rp] $budget
        pm_path $fh in    [get_timing_paths -setup -max_paths 1 -group $clk -from $st -to $rp] $budget
        pm_path $fh out   [get_timing_paths -setup -max_paths 1 -group $clk -from $rp -to $st] $budget
    } else {
        foreach c {intra in out} { pm_kv $fh ${c}_slack NA }
    }
    # Utilization: the Pblock (Used col 5, Available col 8) and the design (2, 5)
    set rows {lut "Slice LUTs" ff "Slice Registers" slice "Slice" bram "Block RAM Tile" dsp "DSPs"}
    if { [llength [get_pblocks -quiet pblock_nn_rp]] } {
        pm_kv $fh pblock_ranges [join [get_property GRID_RANGES [get_pblocks pblock_nn_rp]] " "]
        set u [report_utilization -pblocks [get_pblocks pblock_nn_rp] -return_string]
        pm_util $fh pb $u $rows 5 8
        set fp [open ${rpt}_pblock_util.rpt w]; puts $fp $u; close $fp
    }
    set u [report_utilization -return_string]
    pm_util $fh dev $u $rows 2 5
    report_design_analysis -congestion -file ${rpt}_congestion.rpt
    report_timing -max_paths 10 -nworst 1 -group $clk -file ${rpt}_timing_clk40.rpt
    close $fh
    close_design
}

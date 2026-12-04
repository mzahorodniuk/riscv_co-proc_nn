# Description: Geometry of the device and of a routed design, for choosing
#              Pblock variants.
#   vivado -mode batch -nojournal -nolog -source device_geometry.tcl -tclargs <routed dcp> <out.txt>

set dcp [lindex $argv 0]
set out [open [lindex $argv 1] w]
open_checkpoint $dcp

proc xy { site } {
    regexp {_X(\d+)Y(\d+)$} $site -> x y
    return [list $x $y]
}
proc range_of { sites } {
    if { [llength $sites] == 0 } { return "-" }
    set xs {}; set ys {}
    foreach s $sites { lassign [xy $s] x y; lappend xs $x; lappend ys $y }
    set xs [lsort -integer $xs]; set ys [lsort -integer $ys]
    return "X[lindex $xs 0]-X[lindex $xs end] Y[lindex $ys 0]-Y[lindex $ys end] ([llength $sites])"
}

puts $out "# part [get_property PART [current_design]]"
puts $out "# clock region: SLICE | DSP48 | RAMB36 | config sites | used IO sites"
foreach cr [lsort [get_clock_regions]] {
    set slices [get_sites -quiet -of_objects $cr -filter {SITE_TYPE =~ SLICE*}]
    set dsps   [get_sites -quiet -of_objects $cr -filter {SITE_TYPE == DSP48E1}]
    set rams   [get_sites -quiet -of_objects $cr -filter {SITE_TYPE == RAMB36E1}]
    set cfg    [get_sites -quiet -of_objects $cr -filter {SITE_TYPE =~ ICAP* || SITE_TYPE =~ BSCAN* || SITE_TYPE =~ STARTUP* || SITE_TYPE =~ XADC* || SITE_TYPE =~ CAPTURE* || SITE_TYPE =~ FRAME_ECC* || SITE_TYPE =~ DNA_PORT* || SITE_TYPE =~ USR_ACCESS* || SITE_TYPE =~ EFUSE*}]
    set ios    [get_sites -quiet -of_objects $cr -filter {IS_USED && (SITE_TYPE =~ IOB* || SITE_TYPE =~ ILOGIC* || SITE_TYPE =~ OLOGIC*)}]
    set mmcm   [get_sites -quiet -of_objects $cr -filter {IS_USED && (SITE_TYPE =~ MMCM* || SITE_TYPE =~ PLL*)}]
    puts $out "$cr: SLICE [range_of $slices] | DSP [range_of $dsps] | RAMB36 [range_of $rams] | cfg [lsort $cfg] | io used [llength $ios] | mmcm/pll used [lsort $mmcm]"
}

puts $out "\n# Pblocks of the design"
foreach pb [get_pblocks] {
    puts $out "$pb: GRID_RANGES [get_property GRID_RANGES $pb]"
}

puts $out "\n# Top-level instances: placed slices, centroid X Y (slice coordinates), clock regions"
foreach c [lsort [get_cells -filter {!IS_PRIMITIVE}]] {
    set leaf [get_cells -quiet -hier -filter "NAME =~ $c/* && IS_PRIMITIVE && PRIMITIVE_GROUP != OTHERS"]
    set sites [lsort -unique [get_sites -quiet -of_objects $leaf -filter {SITE_TYPE =~ SLICE*}]]
    if { [llength $sites] == 0 } { continue }
    set sx 0; set sy 0
    foreach s $sites { lassign [xy $s] x y; incr sx $x; incr sy $y }
    set n [llength $sites]
    set crs [lsort -unique [get_property CLOCK_REGION $sites]]
    puts $out [format "%-40s %6d slices  centroid X%5.1f Y%6.1f  %s" $c $n [expr {double($sx)/$n}] [expr {double($sy)/$n}] $crs]
}
# nn_coproc_u outside the RP (the static shell around it)
set leaf [get_cells -quiet -hier -filter {NAME =~ nn_coproc_u/* && NAME !~ nn_coproc_u/nn_rp_u/* && IS_PRIMITIVE}]
set sites [lsort -unique [get_sites -quiet -of_objects $leaf -filter {SITE_TYPE =~ SLICE*}]]
if { [llength $sites] } {
    set sx 0; set sy 0
    foreach s $sites { lassign [xy $s] x y; incr sx $x; incr sy $y }
    set n [llength $sites]
    puts $out [format "%-40s %6d slices  centroid X%5.1f Y%6.1f" "nn_coproc_u (static part)" $n [expr {double($sx)/$n}] [expr {double($sy)/$n}]]
}
close $out

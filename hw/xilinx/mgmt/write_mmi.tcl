# Description: Write the MMI (memory map for updatemem) of the management
#              controller's firmware RAM, from an open routed design. With it,
#              a new firmware goes into an existing bitstream in seconds
#              (fw_update.sh) instead of a new implementation.
#   source write_mmi.tcl; mgmt_write_mmi <file.mmi>

proc mgmt_write_mmi { path } {
    set cells [get_cells -hier -filter {PRIMITIVE_TYPE =~ BMEM.*.* && RTL_RAM_NAME == mgmt_top/ram_reg}]
    if { [llength $cells] == 0 } { error "no mgmt_top/ram_reg BRAMs in the design" }
    set lanes {}
    foreach c $cells {
        lappend lanes [list [get_property ram_slice_begin $c] [get_property ram_slice_end $c] \
                            [get_property ram_addr_begin $c] [get_property ram_addr_end $c] \
                            [string range [get_property LOC $c] 7 end] [get_property REF_NAME $c]]
    }
    set lanes [lsort -integer -decreasing -index 0 $lanes]
    set words [expr {[lindex $lanes 0 3] + 1}]
    set fp [open $path w]
    puts $fp {<?xml version="1.0" encoding="UTF-8"?>}
    puts $fp {<MemInfo Version="1" Minor="0">}
    puts $fp {  <Processor Endianness="Little" InstPath="mgmt">}
    puts $fp "    <AddressSpace Name=\"mgmt_ram\" Begin=\"0\" End=\"[expr {$words * 4 - 1}]\">"
    puts $fp {      <BusBlock>}
    foreach l $lanes {
        lassign $l lsb msb abeg aend loc ref
        set type [expr {$ref eq "RAMB36E1" ? "RAMB32" : "RAMB16"}]   ;# updatemem names
        puts $fp "        <BitLane MemType=\"$type\" Placement=\"$loc\">"
        puts $fp "          <DataWidth MSB=\"$msb\" LSB=\"$lsb\"/>"
        puts $fp "          <AddressRange Begin=\"$abeg\" End=\"$aend\"/>"
        puts $fp {          <Parity ON="false" NumBits="0"/>}
        puts $fp {        </BitLane>}
    }
    puts $fp {      </BusBlock>}
    puts $fp {    </AddressSpace>}
    puts $fp {  </Processor>}
    puts $fp {  <Config>}
    puts $fp "    <Option Name=\"Part\" Val=\"[get_property PART [current_design]]\"/>"
    puts $fp {  </Config>}
    puts $fp {</MemInfo>}
    close $fp
    puts "\[MGMT\] wrote $path ([llength $cells] BRAMs, $words words)"
}

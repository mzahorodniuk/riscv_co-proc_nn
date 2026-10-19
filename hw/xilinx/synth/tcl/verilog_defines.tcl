# Author: Vincenzo Maisto <vincenzo.maisto2@unina.it>
# Description: Define Verilog macros for build environment, in an opened project
# Input args:
#    None

# Prepare list
set verilog_defines ""

# HPC/EMBEDDED
if { "$::env(SIMPLYV_PROFILE)" == "hpc" } {
    lappend verilog_defines HPC=1
} elseif { "$::env(SIMPLYV_PROFILE)" == "embedded" } {
    lappend verilog_defines EMBEDDED=1
} else {
    puts "Unsupported board $::env(SIMPLYV_PROFILE)"
    exit 1
}

# Management controller over Ethernet (step 16): on the Nexys A7-100T unless
# MGMT_ETH=0 (sources in add_xilinx_sources.tcl)
if { [info exists ::env(MGMT_ETH)] } { set mgmt_eth $::env(MGMT_ETH) } else {
    set mgmt_eth [expr { "$::env(BOARD)" == "Nexys-A7-100T-Master" }]
}
if { $mgmt_eth } { lappend verilog_defines MGMT_ETH=1 }

# The sensor (embedded): the core reads it through the AXI Quad SPI on PBUS
# (step 19), or with SDMA=1 the sensor DMA does (step 17; off by default). The
# sensor on Pmod JB on the Nexys A7-100T unless SENS_JB=0 (SDMA_JB=0, the step
# 17 name, still works); the sensor emulator built in unless SENS_EMU=0.
if { [info exists ::env(SDMA)] && $::env(SDMA) } { lappend verilog_defines SDMA=1 }
if { [info exists ::env(SENS_JB)] } { set sens_jb $::env(SENS_JB) } elseif {
     [info exists ::env(SDMA_JB)] } { set sens_jb $::env(SDMA_JB) } else {
    set sens_jb [expr { "$::env(BOARD)" == "Nexys-A7-100T-Master" }]
}
if { $sens_jb } { lappend verilog_defines SENS_JB=1 }
if { ![info exists ::env(SENS_EMU)] || $::env(SENS_EMU) } { lappend verilog_defines SENS_EMU=1 }

# AXI config
lappend verilog_defines MBUS_DATA_WIDTH=$::env(MBUS_DATA_WIDTH)
lappend verilog_defines MBUS_ADDR_WIDTH=$::env(MBUS_ADDR_WIDTH)
lappend verilog_defines MBUS_ID_WIDTH=$::env(MBUS_ID_WIDTH)
lappend verilog_defines MBUS_NUM_SI=$::env(MBUS_NUM_SI)
lappend verilog_defines MBUS_NUM_MI=$::env(MBUS_NUM_MI)
lappend verilog_defines PBUS_NUM_MI=$::env(PBUS_NUM_MI)
lappend verilog_defines PBUS_NUM_SI=$::env(PBUS_NUM_SI)
lappend verilog_defines PBUS_ID_WIDTH=$::env(MBUS_ID_WIDTH)
lappend verilog_defines HBUS_NUM_MI=$::env(HBUS_NUM_MI)
lappend verilog_defines HBUS_NUM_SI=$::env(HBUS_NUM_SI)
lappend verilog_defines HBUS_ID_WIDTH=$::env(HBUS_ID_WIDTH)
# Core selection
lappend verilog_defines CORE_SELECTOR=$::env(CORE_SELECTOR)
# Clock domains
lappend verilog_defines MAIN_CLOCK_FREQ_MHZ=$::env(MAIN_CLOCK_FREQ_MHZ)
set clock_domain_list [split $::env(RANGE_CLOCK_DOMAINS) " "]
foreach clock_domain $clock_domain_list {
    lappend verilog_defines $clock_domain=$clock_domain
}

# Info
puts "\[INFO\] Verilog defines: $verilog_defines"

# Set property to list
set_property verilog_define $verilog_defines [current_fileset]

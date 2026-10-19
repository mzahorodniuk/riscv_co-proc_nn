## Author: Vincenzo Maisto <vincenzo.maisto2@unina.it>
## Description: Import RTL sources for Vivado

# NN co-processor Reconfigurable Module built into the static design:
# rm_<NN_RM>/nn_rp.sv if the RM has its own RTL (echo); the HLS wrapper
# nn_hls/nn_rp.sv with the generated rm_<NN_RM>/hls/*.v if the RM has an hls/
# directory (h, q, steps 15 and 18); the same wrapper with the FINN design
# rm_<NN_RM>/finn/*.sv and its stream adapter nn_finn/nn_top.sv if the RM has a
# finn/ directory (f, step 18); otherwise the shared network RTL nn_ae/nn_rp.sv.
# Network RMs also get the feature unit and rm_<NN_RM>/nn_weights_pkg.sv. The
# feature unit (module nn_feat) is the Vitis HLS kernel feat_hls/feat_top*.v in
# its wrapper feat_hls/nn_feat_hls.sv (step 15 stage 2), or with FEAT=rtl the
# hand-written nn_ae/nn_feat.sv.
if { [info exists ::env(NN_RM)] } { set nn_rm $::env(NN_RM) } else { set nn_rm echo }
if { [info exists ::env(FEAT)] } { set nn_feat_sel $::env(FEAT) } else { set nn_feat_sel hls }
if { $nn_feat_sel == "hls" } {
    set nn_feat_files [list {*}[lsort [glob $::env(XILINX_ROOT)/rtl/coproc/feat_hls/*.v]] \
                           $::env(XILINX_ROOT)/rtl/coproc/feat_hls/nn_feat_hls.sv]
} elseif { $nn_feat_sel == "rtl" } {
    set nn_feat_files [list $::env(XILINX_ROOT)/rtl/coproc/nn_ae/nn_feat.sv]
} else {
    puts "\[NN_RM\] FEAT must be rtl or hls, not $nn_feat_sel"
    exit 1
}
set nn_rm_dir $::env(XILINX_ROOT)/rtl/coproc/rm_${nn_rm}
if { [file exists ${nn_rm_dir}/nn_rp.sv] } {
    set nn_rm_files [list ${nn_rm_dir}/nn_rp.sv]
} elseif { [file isdirectory ${nn_rm_dir}/hls] } {
    set nn_rm_files [list ${nn_rm_dir}/nn_weights_pkg.sv {*}[lsort [glob ${nn_rm_dir}/hls/*.v]] \
                         {*}$nn_feat_files \
                         $::env(XILINX_ROOT)/rtl/coproc/nn_hls/nn_rp.sv]
} elseif { [file isdirectory ${nn_rm_dir}/finn] } {
    set nn_rm_files [list ${nn_rm_dir}/nn_weights_pkg.sv {*}[lsort [glob ${nn_rm_dir}/finn/*.sv]] \
                         $::env(XILINX_ROOT)/rtl/coproc/nn_finn/nn_top.sv \
                         {*}$nn_feat_files \
                         $::env(XILINX_ROOT)/rtl/coproc/nn_hls/nn_rp.sv]
} else {
    set nn_rm_files [list ${nn_rm_dir}/nn_weights_pkg.sv {*}$nn_feat_files \
                         $::env(XILINX_ROOT)/rtl/coproc/nn_ae/nn_rp.sv]
}
puts "\[NN_RM\] $nn_rm: $nn_rm_files"

# Define a list of all the source files
set src_file_list [ list \
    $::env(XILINX_ROOT)/rtl/simplyv_pkg.sv                                        \
    $::env(XILINX_ROOT)/rtl/coproc/nn_coproc_pkg.sv                               \
    {*}$nn_rm_files                                                               \
    $::env(XILINX_ROOT)/rtl/coproc/nn_coproc_top.sv                               \
    $::env(XILINX_ROOT)/rtl/coproc/nn_mem_tdp.sv                                  \
    $::env(XILINX_ROOT)/rtl/coproc/nn_coproc_axi.sv                               \
    $::env(XILINX_ROOT)/rtl/coproc/nn_coproc_arb.sv                               \
    $::env(XILINX_ROOT)/rtl/headers/simplyv_axi.svh                               \
    $::env(XILINX_ROOT)/rtl/headers/simplyv_pcie.svh                              \
    $::env(XILINX_ROOT)/rtl/headers/simplyv_ddr4.svh                              \
    $::env(XILINX_ROOT)/rtl/generated/interconnects/mbus_interconnect.svinc       \
    $::env(XILINX_ROOT)/rtl/generated/interconnects/pbus_interconnect.svinc       \
    $::env(XILINX_ROOT)/rtl/generated/interconnects/hbus_interconnect.svinc       \
    $::env(XILINX_ROOT)/rtl/generated/clk_assignments/mbus_clk_assignments.svinc  \
    $::env(XILINX_ROOT)/rtl/generated/clk_assignments/hbus_clk_assignments.svinc  \
    $::env(XILINX_ROOT)/rtl/wrappers/axi_clock_converter_wrapper.sv               \
    $::env(XILINX_ROOT)/rtl/wrappers/ddr4_channel_wrapper.sv                      \
    $::env(XILINX_ROOT)/rtl/wrappers/hls_conv2d_wrapper.sv                        \
    $::env(XILINX_ROOT)/rtl/wrappers/plic_wrapper.sv                              \
    $::env(XILINX_ROOT)/rtl/wrappers/clint_wrapper.sv                             \
    $::env(XILINX_ROOT)/rtl/wrappers/uart_wrapper.sv                              \
    $::env(XILINX_ROOT)/rtl/hbus.sv                                               \
    $::env(XILINX_ROOT)/rtl/pbus.sv                                               \
    $::env(XILINX_ROOT)/rtl/rv_socket.sv                                          \
    $::env(XILINX_ROOT)/rtl/sys_master.sv                                         \
    $::env(XILINX_ROOT)/rtl/virtual_uart.sv                                       \
    $::env(XILINX_ROOT)/rtl/simplyv.sv                                            \
]

# Management controller (step 16), with $mgmt_eth from verilog_defines.tcl:
# its RTL, the PicoRV32 fetched by hw/units, and the firmware image that
# mgmt_top's RAM is initialised from (sw/mgmt, built by the top Makefile).
# The image is a .mem file: added to the project as a Memory File, synthesis
# finds it by name ($readmemh("mgmt_fw.mem")) from its run directory.
if { [info exists mgmt_eth] && $mgmt_eth } {
    set mgmt_fw $::env(SIMPLYV_ROOT_DIR)/sw/mgmt/build/mgmt_fw.mem
    if { ![file exists $mgmt_fw] } {
        puts stderr "ERROR: $mgmt_fw missing: make -C sw/mgmt"
        exit 1
    }
    lappend src_file_list \
        $::env(HW_UNITS_ROOT)/custom_picorv32/rtl/picorv32.v \
        $::env(XILINX_ROOT)/rtl/mgmt/mgmt_spi.sv \
        $::env(XILINX_ROOT)/rtl/mgmt/mgmt_uart.sv \
        $::env(XILINX_ROOT)/rtl/mgmt/mgmt_axi.sv \
        $::env(XILINX_ROOT)/rtl/mgmt/mgmt_top.sv \
        $mgmt_fw
    puts "\[MGMT\] management controller with firmware $mgmt_fw"
}

# The sensor (embedded): with SDMA=1 the sensor DMA (step 17), which reuses the
# controller's SPI and AXI masters, added here when the controller is left out;
# else the emulator's own slave for the core's Quad SPI (step 19)
if { "$::env(SIMPLYV_PROFILE)" == "embedded" } {
    if { [info exists ::env(SDMA)] && $::env(SDMA) } {
        if { !([info exists mgmt_eth] && $mgmt_eth) } {
            lappend src_file_list \
                $::env(XILINX_ROOT)/rtl/mgmt/mgmt_spi.sv \
                $::env(XILINX_ROOT)/rtl/mgmt/mgmt_axi.sv
        }
        lappend src_file_list \
            $::env(XILINX_ROOT)/rtl/sdma/sens_emu.sv \
            $::env(XILINX_ROOT)/rtl/sdma/sdma_top.sv
    } else {
        lappend src_file_list \
            $::env(XILINX_ROOT)/rtl/sdma/sens_emu.sv \
            $::env(XILINX_ROOT)/rtl/sdma/sens_emu_regs.sv
    }
}

# Add files to project
add_files -norecurse -fileset [current_fileset] $src_file_list

# Headers from rtl/headers first: the packaged custom IPs (custom_cv32e40p,
# custom_clint, ...) bring their own copies of simplyv_axi.svh from when they
# were built, and Vivado would otherwise take one of those, without macros added
# since (CONCAT_AXILITE_SLAVES_ARRAY6 for the 6-slave PBUS of step 19)
set_property include_dirs [list $::env(XILINX_ROOT)/rtl/headers] [current_fileset]

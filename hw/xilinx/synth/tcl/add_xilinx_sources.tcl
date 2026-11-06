## Author: Vincenzo Maisto <vincenzo.maisto2@unina.it>
## Description: Import RTL sources for Vivado

# NN co-processor Reconfigurable Module built into the static design (NN_RM,
# default q): the wrapper nn_hls/nn_rp.sv with the generated rm_<NN_RM>/hls/*.v
# if the RM has an hls/ directory (hls4ml: q), or with the FINN design
# rm_<NN_RM>/finn/*.sv and its stream adapter nn_finn/nn_top.sv if it has a
# finn/ directory (f). Every RM also gets rm_<NN_RM>/nn_weights_pkg.sv and the
# feature unit (module nn_feat): the Vitis HLS kernel feat_hls/feat_top*.v in
# its wrapper feat_hls/nn_feat_hls.sv.
if { [info exists ::env(NN_RM)] } { set nn_rm $::env(NN_RM) } else { set nn_rm q }
set nn_feat_files [list {*}[lsort [glob $::env(XILINX_ROOT)/rtl/coproc/feat_hls/*.v]] \
                       $::env(XILINX_ROOT)/rtl/coproc/feat_hls/nn_feat_hls.sv]
set nn_rm_dir $::env(XILINX_ROOT)/rtl/coproc/rm_${nn_rm}
if { [file isdirectory ${nn_rm_dir}/hls] } {
    set nn_rm_files [list ${nn_rm_dir}/nn_weights_pkg.sv {*}[lsort [glob ${nn_rm_dir}/hls/*.v]] \
                         {*}$nn_feat_files \
                         $::env(XILINX_ROOT)/rtl/coproc/nn_hls/nn_rp.sv]
} elseif { [file isdirectory ${nn_rm_dir}/finn] } {
    set nn_rm_files [list ${nn_rm_dir}/nn_weights_pkg.sv {*}[lsort [glob ${nn_rm_dir}/finn/*.sv]] \
                         $::env(XILINX_ROOT)/rtl/coproc/nn_finn/nn_top.sv \
                         {*}$nn_feat_files \
                         $::env(XILINX_ROOT)/rtl/coproc/nn_hls/nn_rp.sv]
} else {
    puts "\[NN_RM\] $nn_rm: no rm_${nn_rm}/hls or rm_${nn_rm}/finn"
    exit 1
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
if { [info exists mgmt_liteeth] && $mgmt_liteeth } {
    # LiteEth variant: the generated core (hw/xilinx/liteeth, make gen), no firmware
    lappend src_file_list \
        $::env(XILINX_ROOT)/liteeth/gen/liteeth_core.v \
        $::env(XILINX_ROOT)/rtl/mgmt/mgmt_uart.sv \
        $::env(XILINX_ROOT)/rtl/mgmt/mgmt_axi.sv \
        $::env(XILINX_ROOT)/rtl/mgmt/eth_rmii_clk.sv \
        $::env(XILINX_ROOT)/rtl/mgmt/eth_mgmt_top.sv
    puts "\[MGMT\] management over LiteEth Etherbone (on-board PHY)"
} elseif { [info exists mgmt_eth] && $mgmt_eth } {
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

# Add files to project
add_files -norecurse -fileset [current_fileset] $src_file_list

# Headers from rtl/headers first: the packaged custom IPs (custom_cv32e40p,
# custom_clint, ...) bring their own copies of simplyv_axi.svh from when they
# were built, and Vivado would otherwise take one of those, without macros added
# since (CONCAT_AXILITE_SLAVES_ARRAY6 for the 6-slave PBUS of step 19)
set_property include_dirs [list $::env(XILINX_ROOT)/rtl/headers] [current_fileset]

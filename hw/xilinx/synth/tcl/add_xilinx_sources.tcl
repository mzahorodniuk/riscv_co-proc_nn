## Author: Vincenzo Maisto <vincenzo.maisto2@unina.it>
## Description: Import RTL sources for Vivado

# NN co-processor Reconfigurable Module built into the static design:
# rm_<NN_RM>/nn_rp.sv if the RM has its own RTL (echo); the HLS wrapper
# nn_hls/nn_rp.sv with the generated rm_<NN_RM>/hls/*.v if the RM has an hls/
# directory (h, step 15); otherwise the shared network RTL nn_ae/nn_rp.sv.
# Network RMs also get the feature unit nn_feat.sv and rm_<NN_RM>/nn_weights_pkg.sv.
if { [info exists ::env(NN_RM)] } { set nn_rm $::env(NN_RM) } else { set nn_rm echo }
set nn_rm_dir $::env(XILINX_ROOT)/rtl/coproc/rm_${nn_rm}
if { [file exists ${nn_rm_dir}/nn_rp.sv] } {
    set nn_rm_files [list ${nn_rm_dir}/nn_rp.sv]
} elseif { [file isdirectory ${nn_rm_dir}/hls] } {
    set nn_rm_files [list ${nn_rm_dir}/nn_weights_pkg.sv {*}[lsort [glob ${nn_rm_dir}/hls/*.v]] \
                         $::env(XILINX_ROOT)/rtl/coproc/nn_ae/nn_feat.sv \
                         $::env(XILINX_ROOT)/rtl/coproc/nn_hls/nn_rp.sv]
} else {
    set nn_rm_files [list ${nn_rm_dir}/nn_weights_pkg.sv $::env(XILINX_ROOT)/rtl/coproc/nn_ae/nn_feat.sv \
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

# Add files to project
add_files -norecurse -fileset [current_fileset] $src_file_list

# Description: Pins of the management controller's W5500 on Pmod JA (step 16),
#              imported by build_bitstream.tcl with MGMT_ETH and not MGMT_LITEETH.

# W5500 of the management controller (step 16). Wiring found by the pin
# probe of hw/xilinx/mgmt (the owner's list numbered the header the other way)
set_property -dict { PACKAGE_PIN C17   IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8 } [get_ports { ja_sclk_o }]; #IO_L20N_T3_A19_15 Sch=ja[1]
set_property -dict { PACKAGE_PIN D18   IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8 } [get_ports { ja_cs_n_o }]; #IO_L21N_T3_DQS_A18_15 Sch=ja[2]
set_property -dict { PACKAGE_PIN E18   IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8 } [get_ports { ja_mosi_o }]; #IO_L21P_T3_DQS_15 Sch=ja[3]
set_property -dict { PACKAGE_PIN G17   IOSTANDARD LVCMOS33 } [get_ports { ja_miso_i }]; #IO_L18N_T2_A23_15 Sch=ja[4]
# Their timing against the W5500 is set at run time (SCLK divider, MISO
# sample point); the controller's UART tap crosses into and out of its clock
# through its own synchroniser (into) and an idle-high line the UART Lite
# synchronises (out)
set_false_path -from [get_ports ja_miso_i]
set_false_path -to   [get_ports {ja_mosi_o ja_cs_n_o ja_sclk_o}]
set_false_path -to   [get_cells -hier -filter {NAME =~ *mgmt_u/uart_u/rx_sync_q_reg[0]}]
set_false_path -from [get_cells -hier -filter {NAME =~ *mgmt_u/uart_u/tx_sh_q_reg[0]}]

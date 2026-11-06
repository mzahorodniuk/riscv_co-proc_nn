# Description: Pins and timing of management over the on-board Ethernet port
#              (MGMT_LITEETH: eth_mgmt_top.sv, eth_rmii_clk.sv), imported by
#              build_bitstream.tcl. LAN8720A RMII PHY, REF_CLK driven by the
#              FPGA. Timing as in the bring-up design (hw/xilinx/liteeth).

set_property -dict { PACKAGE_PIN C9  IOSTANDARD LVCMOS33 } [get_ports eth_mdc_o]
set_property -dict { PACKAGE_PIN A9  IOSTANDARD LVCMOS33 } [get_ports eth_mdio_io]
set_property -dict { PACKAGE_PIN B3  IOSTANDARD LVCMOS33 } [get_ports eth_rstn_o]
set_property -dict { PACKAGE_PIN D9  IOSTANDARD LVCMOS33 } [get_ports eth_crsdv_i]
set_property -dict { PACKAGE_PIN C11 IOSTANDARD LVCMOS33 } [get_ports {eth_rxd_i[0]}]
set_property -dict { PACKAGE_PIN D10 IOSTANDARD LVCMOS33 } [get_ports {eth_rxd_i[1]}]
set_property -dict { PACKAGE_PIN B9  IOSTANDARD LVCMOS33 } [get_ports eth_txen_o]
set_property -dict { PACKAGE_PIN A10 IOSTANDARD LVCMOS33 } [get_ports {eth_txd_o[0]}]
set_property -dict { PACKAGE_PIN A8  IOSTANDARD LVCMOS33 } [get_ports {eth_txd_o[1]}]
set_property -dict { PACKAGE_PIN D5  IOSTANDARD LVCMOS33 SLEW FAST } [get_ports eth_refclk_o]

# The core's RMII registers in the IOBs
set_property IOB TRUE [get_ports {eth_crsdv_i eth_rxd_i[*] eth_txen_o eth_txd_o[*]}]

# The RMII clocks (eth_rmii_clk.sv); the forwarded REF_CLK is the reference of
# the RMII I/O timing
set eth_clk_ref [get_clocks -of_objects [get_pins -hier -filter {NAME =~ *eth_clk_u/mmcm_u/CLKOUT0}]]
set eth_clk_eth [get_clocks -of_objects [get_pins -hier -filter {NAME =~ *eth_clk_u/mmcm_u/CLKOUT1}]]
create_generated_clock -name eth_refclk -multiply_by 1 \
    -source [get_pins -hier -filter {NAME =~ *eth_clk_u/oddr_refclk_u/C}] [get_ports eth_refclk_o]

# LAN8720A RMII (REF_CLK in): RXD/CRS_DV valid 3..14 ns after REF_CLK;
# TXD/TX_EN setup 4 ns, hold 1.5 ns
set_input_delay  -clock eth_refclk -max 14.0 [get_ports {eth_crsdv_i eth_rxd_i[*]}]
set_input_delay  -clock eth_refclk -min  3.0 [get_ports {eth_crsdv_i eth_rxd_i[*]}]
set_output_delay -clock eth_refclk -max  4.0 [get_ports {eth_txen_o eth_txd_o[*]}]
set_output_delay -clock eth_refclk -min -1.5 [get_ports {eth_txen_o eth_txd_o[*]}]
# clk_eth runs ETH_PHASE behind REF_CLK: data launched by a REF_CLK edge is
# captured one full cycle later, not by the clk_eth edge just after it. Hold
# stays on that edge just after (no -hold)
set_multicycle_path -setup 2 -from [get_clocks eth_refclk] -to $eth_clk_eth

# The core's sys domain is the SoC's 50 MHz; it meets the RMII domain only in
# the core's CDC FIFOs (as in the core's own .xdc). The RMII MMCM is cascaded
# from that 50 MHz, so Vivado would otherwise time the crossings.
set eth_clk_sys [get_clocks -of_objects [get_pins -hier -filter {NAME =~ *eth_clk_u/mmcm_u/CLKIN1}]]
set_clock_groups -asynchronous -group $eth_clk_sys -group [list $eth_clk_eth $eth_clk_ref eth_refclk]

# The core's synchroniser constraints (from liteeth/gen's liteeth_core.xdc)
set_false_path -quiet -to [get_cells -hierarchical -filter {mr_ff == TRUE}]
set_false_path -quiet -to [get_pins -filter {REF_PIN_NAME == PRE} -of_objects \
    [get_cells -hierarchical -filter {ars_ff1 == TRUE || ars_ff2 == TRUE}]]
set_max_delay 2 -quiet -from [get_pins -filter {REF_PIN_NAME == C} -of_objects \
    [get_cells -hierarchical -filter {ars_ff1 == TRUE}]] -to [get_pins -filter {REF_PIN_NAME == D} \
    -of_objects [get_cells -hierarchical -filter {ars_ff2 == TRUE}]]

# Slow pins: PHY reset, MDC/MDIO (not used)
set_false_path -to   [get_ports {eth_rstn_o eth_mdc_o eth_mdio_io}]
set_false_path -from [get_ports eth_mdio_io]

# The UART tap, as with the W5500 controller: into its clock through its own
# synchroniser, out on an idle-high line the UART Lite synchronises
set_false_path -to   [get_cells -hier -filter {NAME =~ *mgmt_u/uart_u/rx_sync_q_reg[0]}]
set_false_path -from [get_cells -hier -filter {NAME =~ *mgmt_u/uart_u/tx_sh_q_reg[0]}]

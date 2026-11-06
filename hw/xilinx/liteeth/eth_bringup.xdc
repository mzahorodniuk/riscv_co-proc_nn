# Description: Pins and timing of the LiteEth Etherbone bring-up on the
#              Nexys A7-100T (LAN8720A RMII PHY, REF_CLK driven by the FPGA).

set_property -dict { PACKAGE_PIN E3  IOSTANDARD LVCMOS33 } [get_ports clk100_i]
create_clock -add -name sys_clk_pin -period 10.00 -waveform {0 5} [get_ports clk100_i]

set_property -dict { PACKAGE_PIN C12 IOSTANDARD LVCMOS33 } [get_ports cpu_resetn_i]

set_property -dict { PACKAGE_PIN H17 IOSTANDARD LVCMOS33 } [get_ports {led_o[0]}]
set_property -dict { PACKAGE_PIN K15 IOSTANDARD LVCMOS33 } [get_ports {led_o[1]}]
set_property -dict { PACKAGE_PIN J13 IOSTANDARD LVCMOS33 } [get_ports {led_o[2]}]
set_property -dict { PACKAGE_PIN N14 IOSTANDARD LVCMOS33 } [get_ports {led_o[3]}]
set_property -dict { PACKAGE_PIN R18 IOSTANDARD LVCMOS33 } [get_ports {led_o[4]}]
set_property -dict { PACKAGE_PIN V17 IOSTANDARD LVCMOS33 } [get_ports {led_o[5]}]
set_property -dict { PACKAGE_PIN U17 IOSTANDARD LVCMOS33 } [get_ports {led_o[6]}]
set_property -dict { PACKAGE_PIN U16 IOSTANDARD LVCMOS33 } [get_ports {led_o[7]}]
set_property -dict { PACKAGE_PIN V16 IOSTANDARD LVCMOS33 } [get_ports {led_o[8]}]
set_property -dict { PACKAGE_PIN T15 IOSTANDARD LVCMOS33 } [get_ports {led_o[9]}]
set_property -dict { PACKAGE_PIN U14 IOSTANDARD LVCMOS33 } [get_ports {led_o[10]}]
set_property -dict { PACKAGE_PIN T16 IOSTANDARD LVCMOS33 } [get_ports {led_o[11]}]
set_property -dict { PACKAGE_PIN V15 IOSTANDARD LVCMOS33 } [get_ports {led_o[12]}]
set_property -dict { PACKAGE_PIN V14 IOSTANDARD LVCMOS33 } [get_ports {led_o[13]}]
set_property -dict { PACKAGE_PIN V12 IOSTANDARD LVCMOS33 } [get_ports {led_o[14]}]
set_property -dict { PACKAGE_PIN V11 IOSTANDARD LVCMOS33 } [get_ports {led_o[15]}]

# SMSC LAN8720A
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

# The core's RMII registers in the IOBs (CRS_DV by cell: it also feeds the LED tap)
set_property IOB TRUE [get_ports {eth_rxd_i[*] eth_txen_o eth_txd_o[*]}]
set_property IOB TRUE [get_cells core_u/ethphy_liteethphyrmiirx_crs_dv_i_reg]

# Clocks: the MMCM outputs are named by Vivado; the forwarded REF_CLK is the
# reference of the RMII I/O timing
set clk_sys [get_clocks -of_objects [get_pins mmcm_u/CLKOUT0]]
set clk_ref [get_clocks -of_objects [get_pins mmcm_u/CLKOUT1]]
set clk_eth [get_clocks -of_objects [get_pins mmcm_u/CLKOUT2]]
create_generated_clock -name eth_refclk -source [get_pins oddr_refclk_u/C] -multiply_by 1 \
    [get_ports eth_refclk_o]

# LAN8720A RMII (REF_CLK in): RXD/CRS_DV valid 3..14 ns after REF_CLK;
# TXD/TX_EN setup 4 ns, hold 1.5 ns
set_input_delay  -clock eth_refclk -max 14.0 [get_ports {eth_crsdv_i eth_rxd_i[*]}]
set_input_delay  -clock eth_refclk -min  3.0 [get_ports {eth_crsdv_i eth_rxd_i[*]}]
set_output_delay -clock eth_refclk -max  4.0 [get_ports {eth_txen_o eth_txd_o[*]}]
set_output_delay -clock eth_refclk -min -1.5 [get_ports {eth_txen_o eth_txd_o[*]}]
# clk_eth runs ETH_PHASE behind REF_CLK: data launched by a REF_CLK edge is
# captured one full cycle later, not by the clk_eth edge just after it. Hold
# stays on that edge just after (no -hold): the next REF_CLK edge's data must
# not reach it
set_multicycle_path -setup 2 -from [get_clocks eth_refclk] -to $clk_eth

# sys and the RMII domain meet only in the core's CDC FIFOs (as in its own .xdc)
set_clock_groups -asynchronous -group $clk_sys -group [list $clk_eth $clk_ref eth_refclk]

# The core's synchroniser constraints (from gen's liteeth_core.xdc)
set_false_path -quiet -to [get_cells -hierarchical -filter {mr_ff == TRUE}]
set_false_path -quiet -to [get_pins -filter {REF_PIN_NAME == PRE} -of_objects \
    [get_cells -hierarchical -filter {ars_ff1 == TRUE || ars_ff2 == TRUE}]]
set_max_delay 2 -quiet -from [get_pins -filter {REF_PIN_NAME == C} -of_objects \
    [get_cells -hierarchical -filter {ars_ff1 == TRUE}]] -to [get_pins -filter {REF_PIN_NAME == D} \
    -of_objects [get_cells -hierarchical -filter {ars_ff2 == TRUE}]]

# Slow pins: reset button, LEDs, PHY reset and MDIO/MDC; the CRS_DV LED tap
set_false_path -from [get_ports cpu_resetn_i]
set_false_path -to   [get_ports {led_o[*] eth_rstn_o eth_mdc_o eth_mdio_io}]
set_false_path -from [get_ports eth_mdio_io]
set_false_path -from [get_ports eth_crsdv_i] -to [get_cells crsdv_sync_q_reg[0]]

set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]

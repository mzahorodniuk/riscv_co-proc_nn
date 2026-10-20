# Import IP
create_ip -name axi_quad_spi -vendor xilinx.com -library ip -version 3.2 -module_name $::env(IP_NAME)
# Configure IP: the core's SPI master for the sensor (step 19, pbus.sv).
# Standard mode, AXI-Lite, master, one slave select, 16-byte FIFOs, no
# STARTUPE2. ext_spi_clk is the PBUS clock (10 MHz, same as s_axi_aclk), so
# SCLK = 10 MHz / 8 = 1.25 MHz, within the sensor contract's 2.5 MHz; a 7-byte
# sample read takes about 45 us of the 2.4 ms between samples at 416 Hz (the
# core's ~120-cycle PBUS register accesses dominate it, not the wire).
set_property -dict [list                                \
                    CONFIG.C_SPI_MODE {0}               \
                    CONFIG.C_TYPE_OF_AXI4_INTERFACE {0} \
                    CONFIG.C_XIP_MODE {0}               \
                    CONFIG.C_USE_STARTUP {0}            \
                    CONFIG.C_USE_STARTUP_INT {0}        \
                    CONFIG.C_NUM_SS_BITS {1}            \
                    CONFIG.C_NUM_TRANSFER_BITS {8}      \
                    CONFIG.C_FIFO_DEPTH {16}            \
                    CONFIG.C_SCK_RATIO {8}              \
                    CONFIG.Master_mode {1}              \
                      ] [get_ips $::env(IP_NAME)]

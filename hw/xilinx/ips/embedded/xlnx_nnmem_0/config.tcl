# Description: AXI side (port A) of NNMEM, the memory the CPU shares with the
#              NN co-processor. The RAM itself is nn_mem_tdp.sv in the RTL, whose
#              port B belongs to the co-processor.

# Import IP
create_ip -name axi_bram_ctrl -vendor xilinx.com -library ip -version 4.1 -module_name $::env(IP_NAME)

# Set the bram depth
# WARNING: Do not change the following line, it is modified by config-based script
set bram_depth {8192}

# Configure IP
set_property -dict [list CONFIG.PROTOCOL {AXI4} \
                        CONFIG.DATA_WIDTH $::env(MBUS_DATA_WIDTH) \
                        CONFIG.ID_WIDTH $::env(MBUS_ID_WIDTH) \
                        CONFIG.SINGLE_PORT_BRAM {1} \
                        CONFIG.BMG_INSTANCE {EXTERNAL} \
                        CONFIG.MEM_DEPTH $bram_depth \
                        CONFIG.ECC_TYPE {0} \
                        CONFIG.READ_LATENCY {1} \
                        CONFIG.SUPPORTS_NARROW_BURST {1} \
                ] [get_ips $::env(IP_NAME)]

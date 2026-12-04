#!/bin/bash
# Description: Setup script initializing project envvars

#################
# Initial setup #
#################
# Root directory of current project, same path as this script
export SIMPLYV_ROOT_DIR=$( dirname $( realpath $BASH_SOURCE[0]} ) )

# Check if Vivado is in path
if ! command -v vivado &> /dev/null; then
    echo "[Error] Can't find Vivado in PATH!" >&2 ;
fi
export XILINX_VIVADO_VERSION=$(vivado -version | grep -i Vivado | awk '{print $2}' | sed -E 's/v|\.[0-9]//g')

# QuestaSim
# TBD

#################
# Configuration #
#################
export CONFIG_ROOT=${SIMPLYV_ROOT_DIR}/config

############
# Hardware #
############
export HW_ROOT=${SIMPLYV_ROOT_DIR}/hw
export HW_RTL_ROOT=${SIMPLYV_ROOT_DIR}/hw/rtl
export HW_UNITS_ROOT=${SIMPLYV_ROOT_DIR}/hw/units

###################
# Unit Simulation #
###################
# TBD

##########
# Xilinx #
##########
# Xilinx project name
export XILINX_PROJECT_NAME=simplyv

#############################
# SoC & Board Configuration #
#############################
# Select the Device category (hpc or embedded). This instantiate the specific
# System-on-chip layout. In addition you can specify the board configuration
# Which uses the board-defined constraints and IPs (if any).
# Default is "embedded" "Nexys-A7-100T". If "hpc" is selected, "Alveo U250" is
# the default board configuration.

# hpc      -> { au250           , au280 (Vivado 2023.1 only) , au50 (TBD)  }
# embedded -> { nexys_a7_100t   , nexys_a7_50t   , arty_a7_35t               }

# PS: Environmental variable BOARD should match the .xdc constraint file name.

SIMPLYV_PROFILE=$1
BOARD_CONFIG=$2
CONFIG_SYSTEM=${CONFIG_ROOT}/configs/common/config_system.csv

# USB serial of the board's Digilent JTAG/UART bridge (lab bench values), so
# Vivado and OpenOCD reach the right board when several are plugged in.
# Empty means "first Digilent cable found". List them with
# ls /dev/serial/by-id/
export XILINX_JTAG_SERIAL=

if [[ ${SIMPLYV_PROFILE} == "hpc" ]]; then

    export SIMPLYV_PROFILE=hpc

    if [[ ${BOARD_CONFIG} == "au280" ]]; then
        # Alveo U280
        # NOTE: the Alveo U280 is EOL (end of life) the last vivado version to support it is the 2023.1
        export XILINX_HW_SERVER_FPGA_PATH=xilinx_tcf/Xilinx/217* # Full serial 21760207X00DA
        export XILINX_PART_NUMBER=xcu280-fsvh2892-2L-e
        export XILINX_BOARD_PART=xilinx.com:au280:part0:1.2
        export XILINX_HW_DEVICE=xcu280_u55c_0 # xcu280_0
        export BOARD=au280
    elif [[ ${BOARD_CONFIG} == "au50" ]]; then
        # TBD
        echo "[Error] Board Configuration ${BOARD_CONFIG} unsupported!" >&2 ;
    else # Default
        # Alveo U250
        export XILINX_HW_SERVER_FPGA_PATH=xilinx_tcf/Xilinx/213* # Full serials 21320514G01HA 21320514G01CA
        export XILINX_PART_NUMBER=xcu250-figd2104-2L-e
        export XILINX_BOARD_PART=xilinx.com:au250:part0:1.3
        export XILINX_HW_DEVICE=xcu250_0
        export BOARD=au250
    fi

    # Change default MAIN_CLOCK_DOMAIN
    sed -i -E "s/MAIN_CLOCK_DOMAIN.+/MAIN_CLOCK_DOMAIN,MBUS_100/g" ${CONFIG_SYSTEM}

else # Default
    # Set profile
    export SIMPLYV_PROFILE=embedded

    if [[ ${BOARD_CONFIG} == "nexys_a7_50t" ]]; then
        # Nexys A7-50t
        export XILINX_PART_NUMBER=xc7a50ticsg324-1L
        export XILINX_BOARD_PART=digilentinc.com:nexys-a7-50t:part0:1.3
        export XILINX_HW_DEVICE=xc7a50t_0
        export BOARD=Nexys-A7-50T-Master
        
    elif [[ ${BOARD_CONFIG} == "arty_a7_35t" ]]; then
        # Arty A7-35T
        export XILINX_PART_NUMBER=xc7a35ticsg324-1L
        export XILINX_BOARD_PART=digilentinc.com:arty-a7-35:part0:1.1
        export XILINX_HW_DEVICE=xc7a35t_0
        export BOARD=Arty-A7-35T-Master
        export XILINX_JTAG_SERIAL=210319754174

    else # Default
        # Nexsys A7-100T
        export XILINX_PART_NUMBER=xc7a100tcsg324-1
        export XILINX_BOARD_PART=digilentinc.com:nexys-a7-100t:part0:1.0
        export XILINX_HW_DEVICE=xc7a100t_0
        export BOARD=Nexys-A7-100T-Master
        export XILINX_JTAG_SERIAL=210292B065FF
    fi

    # hw_server names Digilent targets <serial><channel letter>
    export XILINX_HW_SERVER_FPGA_PATH=xilinx_tcf/Digilent/${XILINX_JTAG_SERIAL}*
    # Stable UART path; /dev/ttyUSBn numbering depends on plug order
    if [[ -n ${XILINX_JTAG_SERIAL} ]]; then
        export XILINX_UART_DEV=/dev/serial/by-id/usb-Digilent_Digilent_USB_Device_${XILINX_JTAG_SERIAL}-if01-port0
    else
        export XILINX_UART_DEV=
    fi

    # Change default MAIN_CLOCK_DOMAIN: MBUS_40 on the Nexys A7-100T, MBUS_20 on the other
    # boards, unless SIMPLYV_MAIN_CLOCK names another (MBUS_20, MBUS_50, ...);
    # the MBUS ranges on the main clock follow it (MBUS_10 stays: PBUS).
    # Run `make -C config` afterwards.
    if [[ ${BOARD} == "Nexys-A7-100T-Master" ]]; then
        SIMPLYV_MAIN_CLOCK=${SIMPLYV_MAIN_CLOCK:-MBUS_40}
    else
        SIMPLYV_MAIN_CLOCK=${SIMPLYV_MAIN_CLOCK:-MBUS_20}
    fi
    sed -i -E "s/MAIN_CLOCK_DOMAIN.+/MAIN_CLOCK_DOMAIN,${SIMPLYV_MAIN_CLOCK}/g" ${CONFIG_SYSTEM}
    sed -i -E "/^RANGE_CLOCK_DOMAINS,/s/MBUS_(20|40|50|100)\b/${SIMPLYV_MAIN_CLOCK}/g" \
        ${CONFIG_ROOT}/configs/embedded/config_mbus.csv
fi

###############
# SoC Project #
###############

# Root directory
export XILINX_ROOT=${SIMPLYV_ROOT_DIR}/hw/xilinx
export XILINX_IPS_ROOT=${XILINX_ROOT}/ips
export XILINX_SCRIPT_ROOT=${XILINX_ROOT}/scripts
# Synthesis
export XILINX_SYNTH_ROOT=${XILINX_ROOT}/synth
export XILINX_SYNTH_TCL_ROOT=${XILINX_SYNTH_ROOT}/tcl
export XILINX_SYNTH_XDC_ROOT=${XILINX_SYNTH_ROOT}/constraints
# Hardware Server Host
export XILINX_HW_SERVER_HOST=127.0.0.1
export XILINX_HW_SERVER_PORT=3121

# Simulation
# TBD

############
# Software #
############
export SW_ROOT=${SIMPLYV_ROOT_DIR}/sw
export SW_HOST_ROOT=${SIMPLYV_ROOT_DIR}/sw/host
export SW_SOC_ROOT=${SIMPLYV_ROOT_DIR}/sw/SoC

########
# Dump #
########
echo "[INFO] SIMPLYV_ROOT_DIR       = $SIMPLYV_ROOT_DIR"
echo "[INFO] SIMPLYV_PROFILE       = $SIMPLYV_PROFILE"
echo "[INFO] BOARD                 = $BOARD"
echo "[INFO] XILINX_PART_NUMBER    = $XILINX_PART_NUMBER"
echo "[INFO] XILINX_BOARD_PART     = $XILINX_BOARD_PART"
echo "[INFO] XILINX_HW_DEVICE      = $XILINX_HW_DEVICE"
echo "[INFO] XILINX_JTAG_SERIAL    = $XILINX_JTAG_SERIAL"
echo "[INFO] XILINX_UART_DEV       = $XILINX_UART_DEV"
echo "[INFO] XILINX_VIVADO_VERSION = $XILINX_VIVADO_VERSION"



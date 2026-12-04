#!/bin/bash
# 40 MHz build of the LiteEth DFX design; writes <log>.done at the end
cd "$(dirname "$(readlink -f "$0")")/../.."
source /tools/Xilinx/Vivado/2024.2/settings64.sh >/dev/null
SIMPLYV_MAIN_CLOCK=MBUS_40 source settings.sh embedded >/dev/null
MGMT_LITEETH=1 DFX=1 VIVADO_JOBS=3 \
  XILINX_PROJECT_BUILD_DIR=$PWD/hw/xilinx/build_nexys_40mhz make -C hw/xilinx > hw/xilinx/build_nexys_40mhz.log 2>&1
echo "exit=$?" > hw/xilinx/build_nexys_40mhz.log.done

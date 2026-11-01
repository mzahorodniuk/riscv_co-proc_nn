#!/bin/bash
# Author: Stefano Mercogliano <stefano.mercogliano@unina.it>
# Description:
# This script downloads cv32e40p cv32e40p_v1.8.3 sources and flattens them into the rtl directory

RED='\033[1;31m'
GREEN='\033[1;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color
IP_NAME=$( basename $(dirname $( realpath ${BASH_SOURCE[0]} ) ))

# Create rtl dir
mkdir rtl

# clone repo: Simply-V fork of Release v1.8.3 (Jul 15 2024) with the co-processor
# commits on top (COPROC: APU on coproc_* ports, custom-0 decode, jalr stall)
GIT_URL=https://github.com/mzahorodniuk/cv32e40p.git
GIT_TAG=simplyv-v1.8.3-coproc1
CLONE_DIR=cv32e40p
printf "${YELLOW}[FETCH_SOURCES $IP_NAME] Cloning source repository${NC}\n"
# A stale clone (e.g. of upstream) would be used silently, so start fresh
rm -rf ${CLONE_DIR}
git clone ${GIT_URL} -b ${GIT_TAG} --depth 1 ${CLONE_DIR}
cd ${CLONE_DIR};

# Download Bender
BENDER_VERSION=0.29.1
printf "${YELLOW}[FETCH_SOURCES $IP_NAME] Download Bender ${BENDER_VERSION}${NC}\n"
curl --proto '=https' --tlsv1.2 https://pulp-platform.github.io/bender/init -sSf | sh	-s -- ${BENDER_VERSION}

# Download dependencies (specify Target RTL and FPGA)
printf "${YELLOW}[FETCH_SOURCES $IP_NAME] Resolve dependencies with Bender${NC}\n"
# Inject pre-solved conflicts
# - package `riscv` requires `^0.1.1`
# - package `common_cells` requires `^0.2.11`
cp ../assets/cv32e40_Bender.lock Bender.lock
# Checkout
./bender checkout
BENDER_TARGETS="-t xilinx -t fpga"
./bender script flist ${BENDER_TARGETS} > rtl.flist
./bender script flist > rtl.flist
cp cv32e40p_fpu_manifest.flist ../local.flist

# Process remote.flist (just save the .bender files)
printf "${YELLOW}[FETCH_SOURCES $IP_NAME] Create final rtl file list${NC}\n"
grep .bender ../remote.flist > ../rtl.flist

# Process local.flist
cd rtl;
DIR=$(pwd)
cd ../..;
grep -v '^/' local.flist > local_tmp.flist
grep -v '^+' local_tmp.flist > local_tmp_2.flist
sed 's/${DESIGN_RTL_DIR}/DESIGN_RTL_DIR/g' local_tmp_2.flist > local_tmp_3.flist
sed -i "s|DESIGN_RTL_DIR|$DIR|" local_tmp_3.flist
cat local_tmp_3.flist >> rtl.flist

# Copy all RTL files into rtl dir
printf "${YELLOW}[FETCH_SOURCES $IP_NAME] Copy all sources into rtl${NC}\n" s
for rtl_file in $(cat rtl.flist) ; do
    cp $rtl_file rtl
done;

# Swap the sim-only clock gate (forbidden for synthesis by its own header)
# for an FPGA pass-through
printf "${YELLOW}[FETCH_SOURCES $IP_NAME] Swap in the FPGA clock gate${NC}\n"
rm -f rtl/cv32e40p_sim_clock_gate.sv
cp assets/cv32e40p_fpga_clock_gate.sv rtl/

# The Simply-V co-processor (COPROC) must come with the fork
if ! grep -q "parameter COPROC" rtl/cv32e40p_top.sv; then
    printf "${RED}[FETCH_SOURCES $IP_NAME] rtl/cv32e40p_top.sv has no COPROC: not the Simply-V fork${NC}\n"
    exit 1
fi

# Info
printf "${GREEN}[FETCH_SOURCES $IP_NAME] Completed${NC}\n"

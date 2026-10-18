#!/bin/bash
# Run a script of this directory (default build.py) in the FINN v0.10.1 Docker
# container (step 18, RM F). FINN lives in ~/finn (git tag v0.10.1, image built
# with SKIP_XRT=1); Vivado and Vitis HLS 2024.2 come from /tools/Xilinx
# (the 2022.2 install there has no 7-series parts).
#
#   hw/xilinx/finn/run.sh [script.py]      output in hw/xilinx/finn/build/
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../../.." && pwd)
FINN=${FINN_ROOT_DIR:-$HOME/finn}
export FINN_XILINX_PATH=${FINN_XILINX_PATH:-/tools/Xilinx}
export FINN_XILINX_VERSION=${FINN_XILINX_VERSION:-2024.2}
export FINN_SKIP_XRT_DOWNLOAD=1
export FINN_DOCKER_PREBUILT=1
export FINN_DOCKER_TAG=${FINN_DOCKER_TAG:-xilinx/finn:v0.10.1.xrt_202220.2.14.354_22.04-amd64-xrt}
export FINN_HOST_BUILD_DIR=$HERE/build/tmp
export NUM_DEFAULT_WORKERS=${NUM_DEFAULT_WORKERS:-1}
export FINN_DOCKER_GPU=0
# the repository (models, golden) is mounted at the same path; no -i: runs without a terminal
# VITIS_PATH emptied: with Vitis present the entrypoint insists on XRT (Alveo only)
export FINN_DOCKER_EXTRA="-v $ROOT:$ROOT -w $HERE -e VITIS_PATH=/nonexistent -e FINN_CLK_NS=${FINN_CLK_NS:-20} -e FINN_UNTIL=${FINN_UNTIL:-}"
mkdir -p "$FINN_HOST_BUILD_DIR"
cd "$FINN"
exec ./run-docker.sh python "$HERE/${1:-build.py}"

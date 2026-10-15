#!/bin/bash
# Description: Put a new management firmware (sw/mgmt) into a kept build's
#              full bitstream with updatemem, in seconds instead of a new
#              implementation. Only the controller's RAM contents change, so
#              the build's partial bitstreams stay valid.
#              Source Vivado's settings64.sh first.
#
#   hw/xilinx/mgmt/fw_update.sh <kept build> [firmware .hex, default sw/mgmt/build/mgmt_fw.hex]
#
# Writes <kept build>/impl_1/simplyv_fw.bit (then: sw/host/board.sh program it).
# Needs <kept build>/mgmt_ram.mmi.rpt, which the build writes (write_mmi.tcl).
set -e
HERE=$(dirname $(realpath $0))
ROOT=$(realpath $HERE/../../..)
B=$(realpath $1)
HEX=${2:-$ROOT/sw/mgmt/build/mgmt_fw.hex}
[ $# -ge 2 ] || make -C $ROOT/sw/mgmt >/dev/null
MMI=$B/mgmt_ram.mmi.rpt
[ -f $MMI ] || { echo "no $MMI (a build with the management controller writes it)"; exit 1; }
TMP=$(mktemp -d)
trap "rm -rf $TMP" EXIT
# updatemem's MEM format: an address, then one 32-bit word per line. (Its ELF
# input does not lay the words out as the RAM holds them.)
(echo "@00000000"; cat $HEX) > $TMP/fw.mem
cp $MMI $TMP/fw.mmi
updatemem -force -meminfo $TMP/fw.mmi -data $TMP/fw.mem -bit $B/impl_1/simplyv.bit \
    -proc mgmt -out $B/impl_1/simplyv_fw.bit > $TMP/updatemem.log 2>&1 \
    || { cat $TMP/updatemem.log; exit 1; }
echo "$B/impl_1/simplyv_fw.bit: $(wc -l < $HEX) firmware words from $HEX"

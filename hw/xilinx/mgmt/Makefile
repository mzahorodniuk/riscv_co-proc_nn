# Description: Management bring-up design (step 16), a few minutes per build.
#
#   make            firmware (console build) + bitstream in build/
#   then: sw/host/board.sh program hw/xilinx/mgmt/build/mgmt_bringup.bit
#   (source settings.sh embedded nexys_a7_100t and Vivado's settings64.sh first)

ROOT := $(abspath ../../..)
FW   := $(ROOT)/sw/mgmt/build/mgmt_fw_console.hex
OUT  := build

.PHONY: all fw clean
all: fw
	mkdir -p $(OUT)
	cd $(OUT) && vivado -mode batch -nojournal -log build.log \
		-source $(ROOT)/hw/xilinx/mgmt/build.tcl -tclargs $(ROOT) $(FW) $(abspath $(OUT))
	grep -A3 "Design Timing Summary" -m1 $(OUT)/timing.rpt | tail -1 || true

fw:
	$(MAKE) -C $(ROOT)/sw/mgmt console

clean:
	rm -rf $(OUT)

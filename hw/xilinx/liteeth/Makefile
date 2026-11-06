# Description: LiteEth Etherbone bring-up (the Nexys A7's own Ethernet port),
#              a few minutes per build.
#
#   make gen        regenerate gen/liteeth_core.v from liteeth_core.yml (makes
#                   .venv with the pinned LiteX/LiteEth on first use; needs network)
#   make sim        frame-level test of the core and registers (Verilator)
#   make sim_mgmt   the same for the SoC's management block (rtl/mgmt/eth_mgmt_top.sv)
#   make            bitstream in build/ (Vivado only, the generated core is committed)
#   then: sw/host/board.sh program hw/xilinx/liteeth/build/eth_bringup.bit
#   (source settings.sh embedded nexys_a7_100t and Vivado's settings64.sh first)
#   ETH_PHASE=<deg> phase of the core's RMII clock against ETH_REFCLK (default 54:
#                   ~3 ns, the middle of the window the RMII I/O timing allows)

ROOT      := $(abspath ../../..)
HERE      := $(ROOT)/hw/xilinx/liteeth
OUT       := build
VENV      := .venv
ETH_PHASE ?= 54.0

.PHONY: all gen lint sim sim_mgmt clean
all:
	mkdir -p $(OUT)
	cd $(OUT) && vivado -mode batch -nojournal -log build.log \
		-source $(HERE)/build.tcl -tclargs $(ROOT) $(abspath $(OUT)) $(ETH_PHASE)
	grep -A3 "Design Timing Summary" -m1 $(OUT)/timing.rpt | tail -1 || true

$(VENV)/.done: requirements.txt
	python3 -m venv $(VENV)
	$(VENV)/bin/pip install -q -r requirements.txt
	touch $@

gen: $(VENV)/.done
	rm -rf $(OUT)/gen
	$(VENV)/bin/python -m liteeth.gen liteeth_core.yml --name liteeth_core \
		--output-dir $(OUT)/gen > $(OUT)/gen.log 2>&1 || { tail -20 $(OUT)/gen.log; exit 1; }
	mkdir -p gen
	cp $(OUT)/gen/gateware/liteeth_core.v gen/

# Our two files only: the generated core's own warnings are filtered out
LINT_TOP := verilator --lint-only -Wall -Wno-fatal -Wno-PINCONNECTEMPTY -Wno-DECLFILENAME \
	-Wno-TIMESCALEMOD --top-module eth_bringup_top \
	eth_bringup_top.sv eth_bringup_regs.sv gen/liteeth_core.v lint_stubs.sv
lint:
	verilator --lint-only -Wall --top-module eth_bringup_regs eth_bringup_regs.sv
	@$(LINT_TOP) 2>&1 | grep '^%' | grep -v 'gen/liteeth_core.v\|^%Error: Exiting' \
		| { ! grep . ; } && echo "lint clean"

# Frame-level tests (Verilator): the core and the bring-up registers (sim), the
# SoC's management block eth_mgmt_top.sv with MBUS, ICAP and UART (sim_mgmt)
SIM_FLAGS := --binary --timing -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN -Isim
MGMT_RTL  := $(ROOT)/hw/xilinx/rtl/mgmt
sim:
	verilator $(SIM_FLAGS) --top-module tb_eth_bringup -Mdir $(OUT)/sim -o tb \
		sim/tb_eth_bringup.sv sim/sim_prims.sv eth_bringup_regs.sv gen/liteeth_core.v \
		> $(OUT)/sim.log 2>&1 || { grep -m20 '%Error' $(OUT)/sim.log; exit 1; }
	$(OUT)/sim/tb

sim_mgmt:
	verilator $(SIM_FLAGS) --top-module tb_eth_mgmt -Mdir $(OUT)/sim_mgmt -o tb \
		sim/tb_eth_mgmt.sv sim/sim_prims.sv gen/liteeth_core.v $(MGMT_RTL)/eth_mgmt_top.sv \
		$(MGMT_RTL)/mgmt_uart.sv $(MGMT_RTL)/mgmt_axi.sv \
		> $(OUT)/sim_mgmt.log 2>&1 || { grep -m20 '%Error' $(OUT)/sim_mgmt.log; exit 1; }
	$(OUT)/sim_mgmt/tb

clean:
	rm -rf $(OUT)

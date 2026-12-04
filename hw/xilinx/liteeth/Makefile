# Description: The generated LiteEth core of the MGMT_LITEETH management block
#              (rtl/mgmt/eth_mgmt_top.sv) and its frame-level test.
#
#   make gen        regenerate gen/liteeth_core.v from liteeth_core.yml (makes
#                   .venv with the pinned LiteX/LiteEth on first use; needs network)
#   make sim_mgmt   frame-level test of eth_mgmt_top with MBUS, ICAP and UART (Verilator)

ROOT      := $(abspath ../../..)
OUT       := build
VENV      := .venv

.PHONY: sim_mgmt gen clean

# Etherbone frames in over RMII against an MBUS memory model, an ICAP model and
# the UART tap looped back onto itself
SIM_FLAGS := --binary --timing -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN -Isim
MGMT_RTL  := $(ROOT)/hw/xilinx/rtl/mgmt
sim_mgmt:
	mkdir -p $(OUT)
	verilator $(SIM_FLAGS) --top-module tb_eth_mgmt -Mdir $(OUT)/sim_mgmt -o tb \
		sim/tb_eth_mgmt.sv sim/sim_prims.sv gen/liteeth_core.v $(MGMT_RTL)/eth_mgmt_top.sv \
		$(MGMT_RTL)/mgmt_uart.sv $(MGMT_RTL)/mgmt_axi.sv \
		> $(OUT)/sim_mgmt.log 2>&1 || { grep -m20 '%Error' $(OUT)/sim_mgmt.log; exit 1; }
	$(OUT)/sim_mgmt/tb

$(VENV)/.done: requirements.txt
	python3 -m venv $(VENV)
	$(VENV)/bin/pip install -q -r requirements.txt
	touch $@

gen: $(VENV)/.done
	rm -rf $(OUT)/gen
	mkdir -p $(OUT)
	$(VENV)/bin/python -m liteeth.gen liteeth_core.yml --name liteeth_core \
		--output-dir $(OUT)/gen > $(OUT)/gen.log 2>&1 || { tail -20 $(OUT)/gen.log; exit 1; }
	mkdir -p gen
	cp $(OUT)/gen/gateware/liteeth_core.v gen/

clean:
	rm -rf $(OUT)

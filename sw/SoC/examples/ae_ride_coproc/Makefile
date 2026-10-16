# Description:
#   The reference's fault test over whole rides on the NN co-processor (see
#   src/main.c). Besides the ELF:
#
#     make chunks [HOP=1]   rides -> NNMEM chunks + GDB script + references,
#                           into run_hop<HOP>/ (sw/host/ae_ride_coproc.py export)
#     make run [HOP=1] [GDB_PORT=3004]
#                           GDB loads the ELF and feeds the chunks through an
#                           OpenOCD already listening on GDB_PORT
#
#   sw/host/ae_ride_coproc.sh does chunks + run with the UART logged and the
#   board's report compared with the reference's.

################
# Program Name #
################

# Get program name from directory name
PROGRAM_NAME = $(shell basename $$PWD)

#############
# Toolchain #
#############

# -O2, as ae_feat, so the op sequences are what real code issues.
DFLAG = -O2 -g

#####################
# Paths and Folders #
#####################

SRC_DIR     = src
OBJ_DIR     = obj
INC_DIR     = inc
STARTUP_DIR = $(SW_SOC_ROOT)/common
LIB_DIR	    = $(SW_SOC_ROOT)/lib

#############
# Libraries #
#############

LIB_OBJ_TINYIO    = $(LIB_DIR)/tinyio/lib/tinyio.a
LIB_INC_TINYIO    = -I$(LIB_DIR)/tinyio/inc

LIB_OBJ_SIMPLYV  = $(LIB_DIR)/simplyv/lib/libsimplyv.a
LIB_INC_SIMPLYV   = -I$(LIB_DIR)/simplyv/inc

LIB_OBJ_LIST     = $(LIB_OBJ_TINYIO) $(LIB_OBJ_SIMPLYV)
LIB_INC_LIST     = $(LIB_INC_TINYIO) $(LIB_INC_SIMPLYV)


#############
# Toolchain #
#############

include $(SW_ROOT)/SoC/common/config.mk

# 64-bit sums and divisions need libgcc's __udivdi3; the shared LDFLAGS pass
# -nostdlib, which excludes libgcc, so add it back for the correct multilib.
LIBGCC   := $(shell $(CC) -march=$(ARCH) -mabi=$(ABI) -print-libgcc-file-name)
LDFLAGS  += $(LIBGCC)

###########
# Targets #
###########

include $(SW_ROOT)/SoC/common/Makefile

HOP      ?= 1
REF_ROOT ?= $(HOME)/maintenance_prediction
RUN_DIR  ?= run_hop$(HOP)
GDB_PORT ?= 3004

chunks:
	$(REF_ROOT)/.venv/bin/python $(SW_ROOT)/host/ae_ride_coproc.py export --hop $(HOP) \
		--ref $(REF_ROOT) --out $(RUN_DIR)

run: bin/$(PROGRAM_NAME).elf
	$(RV_PREFIX)gdb -q -batch bin/$(PROGRAM_NAME).elf \
		-ex 'set confirm off' \
		-ex 'set architecture riscv:rv$(XLEN)' \
		-ex 'target extended-remote :$(GDB_PORT)' \
		-ex 'load' \
		-x $(RUN_DIR)/feed.gdb

.PHONY: chunks run

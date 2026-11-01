# Description:
#   Cycle counts of the autoencoder window on the 8 golden windows: the
#   co-processor's path chosen by the flags, the core alone as the baseline
#   (same run), and the cost of one op (see src/main.c).
#
#     make [FEAT=hls|cpu] [BACKEND=apu|axi] [CORE=...]  -> bin/ae_bench_<FEAT>_<BACKEND>.elf
#     make run [FEAT=...] [BACKEND=...] [GDB_PORT=3004]
#                           builds it, then GDB loads and runs it to _exit_wfi_*
#                           through an OpenOCD already listening on GDB_PORT
#                           (make -C hw/xilinx openocd_run)
#
#   FEAT=hls: the RP computes the features from the raw window in NNMEM
#             (FCLR; FWIN; FFIN 1; WAIT); cpu: extract_features() on the core,
#             then WRF2 x 11; RUN; WAIT.
#   BACKEND=apu: custom-0 instructions (CV32E40P only); axi: loads and stores
#             to NNCTL, for any core.

#########
# Flags #
#########

FEAT    ?= hls
BACKEND ?= apu
ifeq ($(filter $(FEAT),hls cpu),)
$(error FEAT=$(FEAT): hls or cpu)
endif
ifeq ($(filter $(BACKEND),apu axi),)
$(error BACKEND=$(BACKEND): apu or axi)
endif

################
# Program Name #
################

# Directory name + flags, so that the variants live side by side
PROGRAM_NAME = $(shell basename $$PWD)_$(FEAT)_$(BACKEND)

#############
# Toolchain #
#############

# -O2, so the op sequences are what real code issues
DFLAG = -O2 -g $(if $(filter cpu,$(FEAT)),-DNN_FEAT_CPU) $(if $(filter axi,$(BACKEND)),-DNN_BACKEND_AXI)

#####################
# Paths and Folders #
#####################

SRC_DIR     = src
OBJ_DIR     = obj/$(FEAT)_$(BACKEND)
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

# Integer-only, but 64-bit accumulators need libgcc's __muldi3 / __divdi3.
# Those are ordinary integer helpers, not soft-float. The shared LDFLAGS pass
# -nostdlib, which excludes libgcc, so add it back for the correct multilib.
LIBGCC   := $(shell $(CC) -march=$(ARCH) -mabi=$(ABI) -print-libgcc-file-name)
LDFLAGS  += $(LIBGCC)

###########
# Targets #
###########

include $(SW_ROOT)/SoC/common/Makefile

# The ELF of these flags on the board (see the description)
GDB_HOST ?= localhost
GDB_PORT ?= 3004

run: bin/$(PROGRAM_NAME).elf
	$(XILINX_ROOT)/scripts/load_binary/run_gdb.sh bin/$(PROGRAM_NAME).elf $(GDB_HOST):$(GDB_PORT) $(XLEN)

.PHONY: run

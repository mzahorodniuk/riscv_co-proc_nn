# Description:
#   Live sensor rides: the core reads the sensor on Pmod JB (the STM32 of
#   sw/stm32_sensemu/) through the AXI Quad SPI on its DRDY interrupt, has the
#   NN co-processor score every HOP samples' window, and reports the mean
#   error per ride and whether healthy and faulty rides separate (src/main.c).
#
#     make [HOP=104] [RIDES=20] [HEALTHY_RIDES=10] [GAP_MS=300] [BACKEND=apu|axi]
#
#   Needs an RM with the feature ops (FCLR/FWIN/FFIN), e.g. RM Q.

#########
# Flags #
#########

HOP           ?= 104
RIDES         ?= 20
HEALTHY_RIDES ?= 10
GAP_MS        ?= 300
BACKEND       ?= apu
ifeq ($(filter $(BACKEND),apu axi),)
$(error BACKEND=$(BACKEND): apu or axi)
endif

################
# Program Name #
################

# Get program name from directory name
PROGRAM_NAME = $(shell basename $$PWD)

#############
# Toolchain #
#############

# -O2, so the op sequences are what real code issues
DFLAG = -O2 -g -DHOP=$(HOP) -DRIDES=$(RIDES) -DHEALTHY_RIDES=$(HEALTHY_RIDES) -DGAP_MS=$(GAP_MS) \
        $(if $(filter axi,$(BACKEND)),-DNN_BACKEND_AXI)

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

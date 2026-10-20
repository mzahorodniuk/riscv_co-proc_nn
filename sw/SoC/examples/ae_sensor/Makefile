# Description:
#   Live sensor stream: the core reads the sensor on Pmod JB through the AXI
#   Quad SPI on its DRDY interrupt and has the NN co-processor score every HOP
#   samples' window (see src/main.c). -DHOP=<n> -DDURATION_S=<s> in DFLAG.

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

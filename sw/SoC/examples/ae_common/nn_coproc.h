// Description: Intrinsics for the NN co-processor (custom-0, R-type, funct3 = 000,
//              op = funct7[5:0]). Encoding and codes match
//              hw/xilinx/rtl/coproc/nn_coproc_pkg.sv. rd must not be x0: the
//              macros always give the result a register.

#ifndef NN_COPROC_H
#define NN_COPROC_H

#include <stdint.h>

#define NN_OP_INFO 0x00
#define NN_OP_WRF2 0x01
#define NN_OP_RUN  0x02
#define NN_OP_STAT 0x03
#define NN_OP_WAIT 0x04
#define NN_OP_RDO  0x05

#define NN_INFO_SHIM  0
#define NN_INFO_RM_ID 1
#define NN_INFO_CRC   2
#define NN_INFO_CAPS  3

#define NN_SHIM_MAGIC 0x4E4Eu

#define NN_ERR_TIMEOUT     0x80000001u
#define NN_ERR_DECOUPLED   0x80000002u
#define NN_ERR_NO_RM       0x80000003u
#define NN_ERR_UNSUPPORTED 0x80000004u
#define NN_ERR_ARG         0x80000005u

#define NN_IS_ERR(r) (((uint32_t)(r) & 0x80000000u) != 0)

// Issue op with operands a (rs1) and b (rs2); returns rd
#define NN_OP(op, a, b)                                                    \
  ({                                                                       \
    uint32_t _nn_r;                                                        \
    __asm__ volatile(".insn r 0x0b, 0, %1, %0, %2, %3"                     \
                     : "=r"(_nn_r)                                         \
                     : "i"(op), "r"((uint32_t)(a)), "r"((uint32_t)(b))     \
                     : "memory");                                          \
    _nn_r;                                                                 \
  })

static inline uint32_t nn_info(uint32_t sel) { return NN_OP(NN_OP_INFO, sel, 0); }

#endif

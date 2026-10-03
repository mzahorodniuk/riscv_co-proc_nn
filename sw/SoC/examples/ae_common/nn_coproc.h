// Description: Intrinsics for the NN co-processor. Two ways to reach it, with
//              the same ops, operands and answers (nn_coproc_pkg.sv):
//              - APU: a custom-0 instruction (R-type, funct3 = 000,
//                op = funct7[5:0]) of the patched CV32E40P. rd must not be x0:
//                the macro always gives the result a register.
//              - AXI: loads and stores to NNCTL (nn_coproc_axi.sv), for any
//                core on MBUS. NN_OP_AXI() writes ARG_A and ARG_B and reads
//                the op's window; NN_OPW_AXI() writes ARG_A and issues the op
//                by writing b (the result goes to RESULT, the store completes
//                once the op is answered).
//              NN_OP() is the APU one, or the AXI one with -DNN_BACKEND_AXI.

#ifndef NN_COPROC_H
#define NN_COPROC_H

#include <stdint.h>

#define NN_OP_INFO 0x00
#define NN_OP_WRF2 0x01
#define NN_OP_RUN  0x02
#define NN_OP_STAT 0x03
#define NN_OP_WAIT 0x04
#define NN_OP_RDO  0x05
#define NN_OP_FCLR 0x10   // clear the feature accumulators
#define NN_OP_FWIN 0x11   // a = NNMEM address of int16[n][3], b = n; returns the count
#define NN_OP_FFIN 0x12   // a = 1: then run the network, b = destination (as RUN)

#define NN_RDO_SCORE 63
#define NN_RDO_FEAT  64   // + i: feature i

#define NN_INFO_SHIM  0
#define NN_INFO_RM_ID 1
#define NN_INFO_CRC   2
#define NN_INFO_CAPS  3
#define NN_INFO_SHAPE 4   // {N_LAYERS, LAT_LAYER, N_LAT, MAX_W}
#define NN_INFO_LAYER 16  // + i: layer i {RELU, 15'b0, n_in, n_out}

#define NN_CAPS_INFER 0x01u  // INFO CAPS bits [7:0]
#define NN_CAPS_FEAT  0x02u  // FCLR/FWIN/FFIN (step 11)

#define NN_SHIM_MAGIC 0x4E4Eu

#define NN_ERR_TIMEOUT     0x80000001u
#define NN_ERR_DECOUPLED   0x80000002u
#define NN_ERR_NO_RM       0x80000003u
#define NN_ERR_UNSUPPORTED 0x80000004u
#define NN_ERR_ARG         0x80000005u

#define NN_IS_ERR(r) (((uint32_t)(r) & 0x80000000u) != 0)

// Issue op with operands a (rs1) and b (rs2); returns rd
#define NN_OP_APU(op, a, b)                                                \
  ({                                                                       \
    uint32_t _nn_r;                                                        \
    __asm__ volatile(".insn r 0x0b, 0, %1, %0, %2, %3"                     \
                     : "=r"(_nn_r)                                         \
                     : "i"(op), "r"((uint32_t)(a)), "r"((uint32_t)(b))     \
                     : "memory");                                          \
    _nn_r;                                                                 \
  })

// NNCTL register map (words)
#ifdef _peripheral_NNCTL_0_start
#define NNCTL_BASE ((uintptr_t)_peripheral_NNCTL_0_start)
#else
#define NNCTL_BASE ((uintptr_t)0x00060000u)
#endif
#define NNCTL        ((volatile uint32_t *)NNCTL_BASE)
#define NNCTL_ARG_A  0
#define NNCTL_ARG_B  1
#define NNCTL_RESULT 2
#define NNCTL_STATUS 3
#define NNCTL_ROP    64   // + op: read-issued op
#define NNCTL_WOP    128  // + op: write-issued op
#define NNCTL_MAGIC  0x4E43u

static inline uint32_t nn_op_axi(uint32_t op, uint32_t a, uint32_t b) {
  NNCTL[NNCTL_ARG_A] = a;
  NNCTL[NNCTL_ARG_B] = b;
  return NNCTL[NNCTL_ROP + op];
}
// Result discarded (available in NNCTL[NNCTL_RESULT])
static inline void nn_opw_axi(uint32_t op, uint32_t a, uint32_t b) {
  NNCTL[NNCTL_ARG_A] = a;
  NNCTL[NNCTL_WOP + op] = b;
}
#define NN_OP_AXI(op, a, b)  nn_op_axi((op), (uint32_t)(a), (uint32_t)(b))
#define NN_OPW_AXI(op, a, b) nn_opw_axi((op), (uint32_t)(a), (uint32_t)(b))

#ifdef NN_BACKEND_AXI
#define NN_OP(op, a, b) NN_OP_AXI(op, a, b)
#define NN_BACKEND_NAME "AXI (NNCTL)"
#else
#define NN_OP(op, a, b) NN_OP_APU(op, a, b)
#define NN_BACKEND_NAME "APU (custom-0)"
#endif

static inline uint32_t nn_info(uint32_t sel) { return NN_OP(NN_OP_INFO, sel, 0); }

#endif

// Description: The network RMs this software knows (sw/host/nn_rm_export.py,
//              nn_hls_export.py, nn_finn_export.py), with the expected results of the 8 golden
//              windows for each, so a program can check whichever RM the
//              co-processor reports (INFO RM_ID + CRC).

#ifndef NN_RM_TABLE_H
#define NN_RM_TABLE_H

#include <stdint.h>

#include "golden_rm_a.h"
#include "golden_rm_b.h"
#include "golden_rm_c.h"
#include "golden_rm_h.h"
#include "golden_rm_q.h"
#include "golden_rm_f.h"

typedef struct {
  uint32_t       id, crc;
  char           name;
  const int16_t (*recon)[21];
  const int32_t *score;
} nn_rm_t;

static const nn_rm_t nn_rms[] = {
    {RM_A_ID, RM_A_CRC, 'A', rm_a_golden_recon, rm_a_golden_score},
    {RM_B_ID, RM_B_CRC, 'B', rm_b_golden_recon, rm_b_golden_score},
    {RM_C_ID, RM_C_CRC, 'C', rm_c_golden_recon, rm_c_golden_score},
    {RM_H_ID, RM_H_CRC, 'H', rm_h_golden_recon, rm_h_golden_score},  // hls4ml (step 15)
    {RM_Q_ID, RM_Q_CRC, 'Q', rm_q_golden_recon, rm_q_golden_score},  // Brevitas QONNX, hls4ml (step 18)
    {RM_F_ID, RM_F_CRC, 'F', rm_f_golden_recon, rm_f_golden_score},  // Brevitas QONNX, FINN (step 18)
};

// Integer reference the host's ride exports (sw/host/ae_ride_coproc.py) carry for
// an RM, as their ride_ctl/stream_ctl.check: 1 RM A's int12 network
// (weights_i12.h), 2 the step-18 Brevitas QONNX model (RMs F and Q, --qonnx); 0 none
#define NN_REF_RM_A  1u
#define NN_REF_QONNX 2u
static inline uint32_t nn_rm_reference(const nn_rm_t *rm) {
  if (!rm) return 0;
  if (rm->name == 'A') return NN_REF_RM_A;
  if (rm->name == 'F' || rm->name == 'Q') return NN_REF_QONNX;
  return 0;
}

static inline const nn_rm_t *nn_rm_lookup(uint32_t id, uint32_t crc) {
  for (unsigned i = 0; i < sizeof(nn_rms) / sizeof(nn_rms[0]); i++)
    if (nn_rms[i].id == id && nn_rms[i].crc == crc) return &nn_rms[i];
  return 0;
}

#endif

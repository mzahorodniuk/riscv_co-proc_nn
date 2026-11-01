// Description: The network RMs the testbench firmware knows (golden_rm_<rm>.h,
//              written by sw/host/rm_hls.py and rm_finn.py), with
//              the expected results of the 8 golden windows for each, so it can
//              check whichever RM the co-processor reports (INFO RM_ID + CRC).

#ifndef NN_RM_TABLE_H
#define NN_RM_TABLE_H

#include <stdint.h>

#include "golden_rm_q.h"
#include "golden_rm_f.h"

typedef struct {
  uint32_t       id, crc;
  char           name;
  const int16_t (*recon)[21];
  const int32_t *score;
} nn_rm_t;

static const nn_rm_t nn_rms[] = {
    {RM_Q_ID, RM_Q_CRC, 'Q', rm_q_golden_recon, rm_q_golden_score},  // Brevitas QONNX, hls4ml (step 18)
    {RM_F_ID, RM_F_CRC, 'F', rm_f_golden_recon, rm_f_golden_score},  // Brevitas QONNX, FINN (step 18)
};

static inline const nn_rm_t *nn_rm_lookup(uint32_t id, uint32_t crc) {
  for (unsigned i = 0; i < sizeof(nn_rms) / sizeof(nn_rms[0]); i++)
    if (nn_rms[i].id == id && nn_rms[i].crc == crc) return &nn_rms[i];
  return 0;
}

#endif

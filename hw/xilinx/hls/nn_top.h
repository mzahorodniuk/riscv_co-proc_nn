// Description: Prototype of the HLS top of an hls4ml network RM (nn_top.cpp).

#ifndef NN_TOP_H
#define NN_TOP_H

#include "ap_int.h"

#define NN_TOP_N 21  // features in, reconstruction out

void nn_top(const ap_uint<16> feat[NN_TOP_N], ap_uint<16> recon[NN_TOP_N], ap_uint<32> *score);

#endif

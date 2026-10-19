// Description: Prototype of the HLS feature-extraction kernel (feat_top.cpp, step 15
//              stage 2).

#ifndef FEAT_TOP_H
#define FEAT_TOP_H

#include "ap_int.h"
#include "hls_stream.h"

#define FEAT_N   21    // features
#define FEAT_WIN 208   // samples per window (the features assume it)
#define FEAT_MAX 2048  // samples per WIN call (nn_rp's FWIN_MAX)

// op: CLR, WIN, CLR | WIN (clear, then accumulate) or FIN
#define FEAT_OP_CLR 1  // zero the sums, min/max and the sample count
#define FEAT_OP_WIN 2  // accumulate n samples, (3n+1)/2 words from win
#define FEAT_OP_FIN 4  // compute the 21 features, out on feat as {index[4:0], value[15:0]}

void feat_top(ap_uint<3> op, ap_uint<12> n, hls::stream<ap_uint<32> > &win,
              hls::stream<ap_uint<21> > &feat, ap_uint<16> *count);

#endif

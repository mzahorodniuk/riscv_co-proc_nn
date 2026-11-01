// Shared integer-autoencoder kernel: the CPU's feature extraction and the
// CPU's copy of the step-18 network, used by ae_ride, ae_bench and ae_loop.
//
// extract_features() is the Stage 1 kernel. The machine is memory bound
// (single-port BRAM shared by fetch and data), so it is shaped for fewer
// memory accesses, not less arithmetic:
//   1. one fused pass over the window, reading win[i][0..2] contiguously and
//      computing all nine accumulators at once (624 loads instead of 1,872);
//   2. sqrt(V[a]) computed once, for both the std and the correlations;
//   3. the fused loop unrolled twice, to amortise loop control.
// It is noinline: inlined at -O2, its nine accumulators spill into the
// caller. Integer addition is exact and associative, so the fused order
// cannot change the result.
//
// qn_infer() is the Brevitas QONNX model of RMs F and Q (qonnx_w8a8.h), one
// int32 multiply-accumulate per weight: the CPU-only baseline of ae_bench, and
// the scores ae_bench and ae_loop expect from the RM.

#ifndef AE_KERNEL_H
#define AE_KERNEL_H

#include <stdint.h>

#include "golden.h"
#include "qonnx_w8a8.h"

#define AE_FEAT_SHIFT 14   // features are Q2.14

#define N_SAMP       AE_WINDOW
#define N_FEAT       AE_N_FEAT
#define FEAT_SHIFT   AE_FEAT_SHIFT
#define FEAT_SCALE   (1 << FEAT_SHIFT)
#define RECIP_SHIFT  22
#define RECIP_N      20165

// NO_ZICSR (CORE=picorv32): rdcycle is the only counter, and always counts
static inline uint32_t rd_mcycle(void)
{
    uint32_t v;
#ifdef NO_ZICSR
    __asm__ volatile ("rdcycle %0" : "=r"(v) :: "memory");
#else
    __asm__ volatile ("csrr %0, mcycle" : "=r"(v) :: "memory");
#endif
    return v;
}

static inline void enable_perf_counters(void)
{
#ifndef NO_ZICSR
    __asm__ volatile ("csrw 0x320, zero" ::: "memory");
#endif
}

#define BARRIER() __asm__ volatile ("" ::: "memory")

static uint64_t isqrt64(uint64_t n)
{
    if (n == 0) return 0;
    uint64_t res = 0;
    uint64_t bit = (uint64_t)1 << 62;
    while (bit > n) bit >>= 2;
    while (bit) {
        if (n >= res + bit) { n -= res + bit; res = (res >> 1) + bit; }
        else                  res >>= 1;
        bit >>= 2;
    }
    return res;
}

static int32_t div_n(int64_t v)
{
    const int64_t half = (int64_t)1 << (RECIP_SHIFT - 1);
    if (v >= 0) return (int32_t)(( v * RECIP_N + half) >> RECIP_SHIFT);
    return        (int32_t)(-((-v * RECIP_N + half) >> RECIP_SHIFT));
}

static int16_t feat[N_FEAT];

////////////////////////////////////////
//  fused single-pass feature extract //
////////////////////////////////////////

static __attribute__((noinline)) void extract_features(const int16_t win[][3])
{
    int32_t pk0 = 0, pk1 = 0, pk2 = 0;
    int32_t mn0 = win[0][0], mn1 = win[0][1], mn2 = win[0][2];
    int32_t mx0 = mn0,       mx1 = mn1,       mx2 = mn2;
    int32_t s0 = 0, s1_ = 0, s2_ = 0;
    int64_t q0 = 0, q1 = 0, q2 = 0;      // sum of squares
    int64_t c01 = 0, c02 = 0, c12 = 0;   // cross products

#define STEP(i)                                                    \
    do {                                                           \
        int32_t x = win[i][0], y = win[i][1], z = win[i][2];        \
        int32_t ax = x < 0 ? -x : x;                               \
        int32_t ay = y < 0 ? -y : y;                               \
        int32_t az = z < 0 ? -z : z;                               \
        if (ax > pk0) pk0 = ax;                                    \
        if (ay > pk1) pk1 = ay;                                    \
        if (az > pk2) pk2 = az;                                    \
        if (x < mn0) mn0 = x;  if (x > mx0) mx0 = x;               \
        if (y < mn1) mn1 = y;  if (y > mx1) mx1 = y;               \
        if (z < mn2) mn2 = z;  if (z > mx2) mx2 = z;               \
        s0 += x;  s1_ += y;  s2_ += z;                             \
        q0 += (int64_t)x * x;                                      \
        q1 += (int64_t)y * y;                                      \
        q2 += (int64_t)z * z;                                      \
        c01 += (int64_t)x * y;                                     \
        c02 += (int64_t)x * z;                                     \
        c12 += (int64_t)y * z;                                     \
    } while (0)

    for (int i = 0; i < N_SAMP; i += 2) {   // N_SAMP = 208, even
        STEP(i);
        STEP(i + 1);
    }
#undef STEP

    const int32_t sum1[3] = {s0, s1_, s2_};
    const int64_t sumsq[3] = {q0, q1, q2};

    feat[0] = (int16_t)pk0; feat[1] = (int16_t)pk1; feat[2] = (int16_t)pk2;
    feat[3] = (int16_t)mn0; feat[4] = (int16_t)mn1; feat[5] = (int16_t)mn2;
    feat[6] = (int16_t)mx0; feat[7] = (int16_t)mx1; feat[8] = (int16_t)mx2;

    // sqrt(V[a]) is needed by both std and the correlations -- compute once
    int64_t rootV[3];
    for (int a = 0; a < 3; a++) {
        feat[12 + a] = (int16_t)div_n(sum1[a]);
        feat[9 + a]  = (int16_t)div_n((int64_t)isqrt64((uint64_t)(sumsq[a] * N_SAMP)));

        int64_t v = (int64_t)N_SAMP * sumsq[a] - (int64_t)sum1[a] * sum1[a];
        if (v < 0) v = 0;
        rootV[a] = (int64_t)isqrt64((uint64_t)v);
        feat[15 + a] = (int16_t)div_n(rootV[a]);
    }

    const int64_t sxy[3] = {c01, c02, c12};
    static const int8_t PI[3] = {0, 0, 1};
    static const int8_t PJ[3] = {1, 2, 2};
    for (int k = 0; k < 3; k++) {
        int i = PI[k], j = PJ[k];
        int64_t num = (int64_t)N_SAMP * sxy[k] - (int64_t)sum1[i] * sum1[j];
        int64_t den = rootV[i] * rootV[j];
        int32_t corr;
        if (den == 0) {
            corr = 0;
        } else {
            corr = (num >= 0) ? (int32_t)(( num << FEAT_SHIFT) / den)
                              : (int32_t)(-((-num << FEAT_SHIFT) / den));
            if (corr >  FEAT_SCALE) corr =  FEAT_SCALE;
            if (corr < -FEAT_SCALE) corr = -FEAT_SCALE;
        }
        feat[18 + k] = (int16_t)corr;
    }
}

////////////////////////////////
//  QONNX network (CPU)       //
////////////////////////////////

static int16_t qn_h0[QN_L0_OUT], qn_h1[QN_L1_OUT], qn_h2[QN_L2_OUT], qn_out[QN_L3_OUT];

// y = clip(b + w x >> sh, lo, hi); sh < 0 shifts left
static void qn_layer(const int8_t *w, const int32_t *b, int n_in, int n_out, const int16_t *x,
                     int16_t *y, int sh, int32_t lo, int32_t hi)
{
    for (int o = 0; o < n_out; o++) {
        int32_t acc = b[o];
        const int8_t *wr = w + o * n_in;
        for (int i = 0; i < n_in; i++) acc += (int32_t)x[i] * wr[i];
        int32_t v = sh >= 0 ? acc >> sh : (int32_t)((uint32_t)acc << -sh);
        y[o] = (int16_t)(v < lo ? lo : v > hi ? hi : v);
    }
}

// feat[] -> qn_out[]
static __attribute__((noinline)) void qn_infer(void)
{
    qn_layer(qn_w0, qn_b0, QN_L0_IN, QN_L0_OUT, feat, qn_h0, QN_L0_SH, QN_L0_LO, QN_L0_HI);
    qn_layer(qn_w1, qn_b1, QN_L1_IN, QN_L1_OUT, qn_h0, qn_h1, QN_L1_SH, QN_L1_LO, QN_L1_HI);
    qn_layer(qn_w2, qn_b2, QN_L2_IN, QN_L2_OUT, qn_h1, qn_h2, QN_L2_SH, QN_L2_LO, QN_L2_HI);
    qn_layer(qn_w3, qn_b3, QN_L3_IN, QN_L3_OUT, qn_h2, qn_out, QN_L3_SH, QN_L3_LO, QN_L3_HI);
}

// sum |qn_out - feat| over the 21 features: the score, as the RMs compute it
static inline int32_t cpu_score(void)
{
    int32_t score = 0;
    for (int i = 0; i < N_FEAT; i++) {
        int32_t d = (int32_t)qn_out[i] - (int32_t)feat[i];
        score += d < 0 ? -d : d;
    }
    return score;
}

#endif // AE_KERNEL_H

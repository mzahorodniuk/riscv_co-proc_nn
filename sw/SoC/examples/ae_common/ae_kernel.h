// Shared integer-autoencoder kernel.
//
// Extracted verbatim from ae_opt/src/main.c so that ae_opt (golden-window
// baseline) and the co-processor examples (ae_coproc, ae_feat: the CPU cost
// baseline in the same run) execute the *same* compute and remain comparable
// cycle for cycle. Changing anything here changes the
// Stage 1 baseline -- re-verify ae_opt bit-exactly against golden.h afterwards.
//
// The optimisation notes that justify this shape live in ae_opt/src/main.c.

#ifndef AE_KERNEL_H
#define AE_KERNEL_H

#include <stdint.h>

#include "weights_i12.h"
#include "golden.h"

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

static int32_t rshift_round(int64_t v, int shift)
{
    const int64_t half = (int64_t)1 << (shift - 1);
    if (v >= 0) return (int32_t)(( v + half) >> shift);
    return        (int32_t)(-((-v + half) >> shift));
}

static int16_t feat[N_FEAT];
static int16_t in0[AE_L0_IN];
static int16_t a0[AE_L0_OUT], a1[AE_L1_OUT], a2[AE_L2_OUT];
static int16_t recon[AE_L3_OUT];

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
//  inference                 //
////////////////////////////////

static void layer_i(const int16_t *w, const int32_t *b, const int32_t *m,
                    const int16_t *in, int16_t *out,
                    int n_in, int n_out, int relu, int clamp)
{
    for (int o = 0; o < n_out; o++) {
        const int16_t *wr = w + (unsigned)o * n_in;
        int32_t acc = b[o];
        for (int i = 0; i < n_in; i++)
            acc += (int32_t)in[i] * (int32_t)wr[i];
        if (relu && acc < 0) acc = 0;
        int32_t y = rshift_round((int64_t)acc * m[o], AE_REQUANT_SHIFT);
        if (clamp) {
            if (y >  AE_ACT_QMAX) y =  AE_ACT_QMAX;
            if (y < -AE_ACT_QMAX) y = -AE_ACT_QMAX;
        }
        out[o] = (int16_t)y;
    }
}

static __attribute__((noinline)) void infer(void)
{
    for (int i = 0; i < N_FEAT; i++) {
        int32_t c = rshift_round((int64_t)feat[i] * AE_IN_SCALE_RECIP_Q30, 30);
        if (c >  AE_ACT_QMAX) c =  AE_ACT_QMAX;
        if (c < -AE_ACT_QMAX) c = -AE_ACT_QMAX;
        in0[i] = (int16_t)c;
    }
    layer_i(ae_qw0, ae_qb0, ae_qm0, in0, a0, AE_L0_IN, AE_L0_OUT, AE_L0_RELU, 1);
    layer_i(ae_qw1, ae_qb1, ae_qm1, a0,  a1, AE_L1_IN, AE_L1_OUT, AE_L1_RELU, 1);
    layer_i(ae_qw2, ae_qb2, ae_qm2, a1,  a2, AE_L2_IN, AE_L2_OUT, AE_L2_RELU, 1);
    layer_i(ae_qw3, ae_qb3, ae_qm3, a2, recon, AE_L3_IN, AE_L3_OUT, AE_L3_RELU, 0);
}

// Mean absolute reconstruction error over the 21 features.
// Call after extract_features() + infer().
static inline int32_t ae_score(void)
{
    int32_t score = 0;
    for (int i = 0; i < N_FEAT; i++) {
        int32_t d = (int32_t)recon[i] - (int32_t)feat[i];
        score += d < 0 ? -d : d;
    }
    return score;
}

#endif // AE_KERNEL_H

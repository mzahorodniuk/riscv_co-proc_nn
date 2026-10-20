// Description: HLS feature-extraction kernel of the network RMs (step 15 stage 2),
//              (it replaced the hand-written nn_feat.sv); the thin RTL wrapper
//              hw/xilinx/rtl/coproc/feat_hls/nn_feat_hls.sv gives it nn_feat's ports.
//
//              Bit-exact with extract_features() in
//              sw/SoC/examples/ae_common/ae_kernel.h for a window of N = 208 samples:
//                feat[0+a]  = max |x|           feat[3+a]  = min x
//                feat[6+a]  = max x             feat[12+a] = div_n(S)
//                feat[9+a]  = div_n(isqrt(T))   T = N * Q       (rms)
//                feat[15+a] = div_n(isqrt(V))   V = max(T - S^2, 0)   (std)
//                feat[18+k] = corr(i, j) for (0,1) (0,2) (1,2):
//                             num = N * C_ij - S_i * S_j, den = isqrt(V_i) * isqrt(V_j)
//                             0 if den = 0; else floor(|num| << 14 / den) with the
//                             sign of num, clamped to +-16384
//              with S, Q, C the sums of x, x^2 and x*y, div_n(v) = round_half_away(
//              v * 20165 >> 22), and every result cast to int16 as C does.
//
//              One call does op (FEAT_OP_* bits): CLR, WIN, CLR | WIN or FIN:
//                CLR  zero the sums, min/max and the sample count
//                WIN  read (3n+1)/2 words from win, one per cycle (II = 1); int16[n][3]
//                     packed little-endian, so three words carry two samples
//                     {y0,x0} {x1,z0} {z1,y1}; for odd n the last half-word is padding.
//                     A window may come in several WIN calls, each starting on a word.
//                FIN  compute the 21 features; each goes out on feat as {index, value}
//                     as soon as it is known (21 writes, in no fixed order)
//              The state lives in static variables across calls; count (samples since
//              the last CLR, saturating) is written by every call.
//
// RTL interface (nn_feat_hls.sv): ap_ctrl_hs; op and n ap_none (held until
// ap_ready); win and feat ap_fifo (feat: 21 bits {idx[4:0], value[15:0]}, never
// full); count with count_ap_vld.

#include "feat_top.h"

static const ap_uint<15> RECIP_N = 20165;  // round(2^22 / 208)

// floor(sqrt(v)), two bits of v per step from the top; root < 2^24, remainder <= 2 * root
static ap_uint<24> isqrt48(ap_uint<48> v) {
    ap_uint<25> rem = 0;
    ap_uint<24> root = 0;
SQRT:
    for (int i = 23; i >= 0; i--) {
#pragma HLS PIPELINE II=1
        ap_uint<27> rem4 = (rem, v(2 * i + 1, 2 * i));
        ap_uint<27> trial = (ap_uint<1>(0), root, ap_uint<2>(1));
        if (rem4 >= trial) {
            rem  = rem4 - trial;
            root = (root(22, 0), ap_uint<1>(1));
        } else {
            rem  = rem4;
            root = (root(22, 0), ap_uint<1>(0));
        }
    }
    return root;
}

// div_n(v) = round_half_away(v * 20165 >> 22) for |v| < 2^24, as int16
static ap_uint<16> div_n(ap_uint<24> mag, bool neg) {
    ap_uint<39> p = mag * RECIP_N + (ap_uint<39>(1) << 21);
    ap_uint<16> r = p(37, 22);
    return neg ? ap_uint<16>(-r) : r;
}

static void clear(ap_int<24> s[3], ap_int<40> q[3], ap_int<40> c[3], ap_int<16> mn[3], ap_int<16> mx[3]) {
#pragma HLS INLINE
    for (int a = 0; a < 3; a++) {
#pragma HLS UNROLL
        s[a]  = 0;
        q[a]  = 0;
        c[a]  = 0;
        mn[a] = 0x7FFF;
        mx[a] = -0x8000;
    }
}

// Feature idx = v, as {idx, v}
static void put(hls::stream<ap_uint<21> > &feat, int idx, ap_uint<16> v) {
    feat.write((ap_uint<5>(idx), v));
}

void feat_top(ap_uint<3> op, ap_uint<12> n, hls::stream<ap_uint<32> > &win,
              hls::stream<ap_uint<21> > &feat, ap_uint<16> *count) {
#pragma HLS INTERFACE mode=ap_ctrl_hs port=return
#pragma HLS INTERFACE mode=ap_none port=op
#pragma HLS INTERFACE mode=ap_none port=n
#pragma HLS INTERFACE mode=ap_fifo port=win
#pragma HLS INTERFACE mode=ap_fifo port=feat
#pragma HLS INTERFACE mode=ap_vld port=count

    // |S| <= 208 * 2^15 < 2^23, Q <= 208 * 2^30 < 2^38, |C| <= 2^38 for the 208
    // samples FIN needs (more samples wrap, but FIN is then refused)
    static ap_int<24> s[3];
    static ap_int<40> q[3];   // x^2 y^2 z^2
    static ap_int<40> c[3];   // xy xz yz
    static ap_int<16> mn[3], mx[3];
    static ap_uint<16> cnt;
#pragma HLS ARRAY_PARTITION variable=s complete
#pragma HLS ARRAY_PARTITION variable=q complete
#pragma HLS ARRAY_PARTITION variable=c complete
#pragma HLS ARRAY_PARTITION variable=mn complete
#pragma HLS ARRAY_PARTITION variable=mx complete

    // One branch per call, so the statics have no copies between the ops. A CLR
    // with a WIN is done on the WIN's first word, which holds no whole sample
    // (n >= 1: nn_rp refuses a FWIN of 0 samples).
    if (op & FEAT_OP_WIN) {
        bool        clr = op & FEAT_OP_CLR;
        ap_uint<13> nw  = (ap_uint<14>(3) * n + 1) >> 1;
        ap_uint<2>  ph  = 0;
        ap_int<16>  hx = 0, hy = 0;
    WIN:
        for (ap_uint<13> i = 0; i < nw; i++) {
#pragma HLS PIPELINE II=1
#pragma HLS LOOP_TRIPCOUNT min=2 max=3072
            ap_uint<32> w = win.read();
            ap_int<16> lo = w(15, 0), hi = w(31, 16);
            ap_int<16> v[3];
            bool emit = (ph != 0);
            if (ph == 0) {
                hx = lo; hy = hi; ph = 1;
            } else if (ph == 1) {
                v[0] = hx; v[1] = hy; v[2] = lo; hx = hi; ph = 2;
            } else {
                v[0] = hx; v[1] = lo; v[2] = hi; ph = 0;
            }
            if (i == 0 && clr) {
                clear(s, q, c, mn, mx);
            } else if (emit) {
                for (int a = 0; a < 3; a++) {
#pragma HLS UNROLL
                    s[a] += v[a];
                    q[a] += v[a] * v[a];
                    if (v[a] < mn[a]) mn[a] = v[a];
                    if (v[a] > mx[a]) mx[a] = v[a];
                }
                c[0] += v[0] * v[1];
                c[1] += v[0] * v[2];
                c[2] += v[1] * v[2];
            }
        }
        ap_uint<17> sum = (clr ? ap_uint<17>(0) : ap_uint<17>(cnt)) + n;
        cnt = sum[16] ? ap_uint<16>(0xFFFF) : ap_uint<16>(sum);
    } else if (op & FEAT_OP_CLR) {
        clear(s, q, c, mn, mx);
        cnt = 0;
    } else if (op & FEAT_OP_FIN) {
        ap_uint<24> rootv[3];
#pragma HLS ARRAY_PARTITION variable=rootv complete
    AXIS:
        for (int a = 0; a < 3; a++) {
            // peak = max(max x, -min x), 32768 cast to -32768 as in C
            ap_int<17> nmn = -ap_int<17>(mn[a]);
            put(feat, a, (ap_int<17>(mx[a]) > nmn) ? ap_uint<16>(mx[a]) : ap_uint<16>(nmn(15, 0)));
            put(feat, 3 + a, mn[a]);
            put(feat, 6 + a, mx[a]);

            bool        sneg = s[a] < 0;
            ap_uint<24> smag = sneg ? ap_uint<24>(-s[a]) : ap_uint<24>(s[a]);
            put(feat, 12 + a, div_n(smag, sneg));

            ap_int<48> t  = ap_int<48>(q[a]) * FEAT_WIN;
            ap_int<48> ss = ap_int<48>(s[a]) * s[a];
            ap_int<49> v  = ap_int<49>(t) - ss;
            put(feat, 9 + a, div_n(isqrt48(t), false));
            rootv[a] = isqrt48(v < 0 ? ap_uint<48>(0) : ap_uint<48>(v));
            put(feat, 15 + a, div_n(rootv[a], false));
        }

    CORR:
        for (int k = 0; k < 3; k++) {
            int i = (k == 2) ? 1 : 0;
            int j = (k == 0) ? 1 : 2;
            ap_int<48>  num  = ap_int<48>(c[k]) * FEAT_WIN - ap_int<48>(s[i]) * s[j];
            ap_uint<48> den  = ap_uint<48>(rootv[i]) * rootv[j];
            bool        nneg = num < 0;
            ap_uint<48> anum = nneg ? ap_uint<48>(-num) : ap_uint<48>(num);
            ap_uint<16> mag;
            if (den == 0) {
                mag = 0;
            } else if (anum >= den) {
                mag = 16384;  // |corr| >= 1: clamped
            } else {
                // anum < den: 14 bits of floor(anum << 14 / den), restoring
                ap_uint<48> rem = anum;
                ap_uint<14> quo = 0;
            DIV:
                for (int b = 0; b < 14; b++) {
#pragma HLS PIPELINE II=1
                    ap_uint<49> rem2 = ap_uint<49>(rem) << 1;
                    bool ge = rem2 >= den;
                    rem = ge ? ap_uint<48>(rem2 - den) : ap_uint<48>(rem2);
                    quo = (quo(12, 0), ap_uint<1>(ge));
                }
                mag = quo;
            }
            put(feat, 18 + k, nneg ? ap_uint<16>(-mag) : mag);
        }
    }

    *count = cnt;
}

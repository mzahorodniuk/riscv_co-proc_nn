// Description: C-simulation testbench of feat_top() (feat_top.tcl). Runs every raw
//              window of a feature-vector file through the kernel twice, as one
//              WIN of 208 samples (with the CLR in the same call) and as a CLR then
//              two WINs of 104, and checks the 21 features and the sample count;
//              also the count of odd and saturating sample counts.
//
// Usage: feat_top_tb <fvectors.txt>
//   fvectors.txt  hw/sim/coproc_rm/fvectors_<rm>.txt: "<n>" then n lines of a kind
//                 (D or E), 624 int16 samples (x y z per sample), 21 features and
//                 the score (not used here). Mismatches give exit code 1.

#include <cstdio>

#include "feat_top.h"

static ap_uint<16> feat[FEAT_N], count;
static int n_out;  // feature writes of the last call

// Samples raw[first .. first+n) of a window, packed as the RP reads them from NNMEM
static void call(ap_uint<3> op, int n, const int *raw, int first) {
    hls::stream<ap_uint<32> > win;
    int h0 = 3 * first, nh = 3 * n;
    for (int h = 0; h < nh; h += 2) {
        ap_uint<16> lo = raw[h0 + h] & 0xFFFF;
        ap_uint<16> hi = h + 1 < nh ? raw[h0 + h + 1] & 0xFFFF : 0x5A5A;  // padding
        win.write((hi, lo));
    }
    hls::stream<ap_uint<21> > out;
    feat_top(op, n, win, out, &count);
    if (!win.empty()) printf("feat_top_tb: %d words left in the stream\n", (int)win.size());
    for (int i = 0; i < FEAT_N; i++) feat[i] = 0xDEAD;
    unsigned seen = 0;
    for (n_out = 0; !out.empty(); n_out++) {
        ap_uint<21> e = out.read();
        int idx = e(20, 16);
        if (idx >= FEAT_N || (seen >> idx & 1)) printf("feat_top_tb: feature %d written twice or out of range\n", idx);
        else feat[idx] = e(15, 0);
        seen |= 1u << (idx & 31);
    }
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: %s <fvectors.txt>\n", argv[0]);
        return 2;
    }
    FILE *fin = fopen(argv[1], "r");
    if (!fin) {
        fprintf(stderr, "feat_top_tb: cannot open %s\n", argv[1]);
        return 2;
    }

    int n = 0, bad = 0, n_d = 0, n_e = 0;
    static int raw[3 * FEAT_MAX];
    if (fscanf(fin, "%d", &n) != 1) return 2;
    for (int w = 0; w < n; w++) {
        char kind[4];
        int exp[FEAT_N], score;
        if (fscanf(fin, "%3s", kind) != 1) return 2;
        for (int i = 0; i < 3 * FEAT_WIN; i++)
            if (fscanf(fin, "%d", &raw[i]) != 1) return 2;
        for (int i = 0; i < FEAT_N; i++)
            if (fscanf(fin, "%d", &exp[i]) != 1) return 2;
        if (fscanf(fin, "%d", &score) != 1) return 2;
        (kind[0] == 'D') ? n_d++ : n_e++;

        for (int split = 0; split < 2; split++) {
            if (split) {
                call(FEAT_OP_CLR, 0, raw, 0);
                call(FEAT_OP_WIN, FEAT_WIN / 2, raw, 0);
                call(FEAT_OP_WIN, FEAT_WIN / 2, raw, FEAT_WIN / 2);
            } else {
                call(FEAT_OP_CLR | FEAT_OP_WIN, FEAT_WIN, raw, 0);
            }
            int c = count;
            call(FEAT_OP_FIN, 0, raw, 0);
            int err = (c != FEAT_WIN) || (count != FEAT_WIN) || (n_out != FEAT_N);
            for (int i = 0; i < FEAT_N; i++) {
                int got = (int)(ap_int<16>)feat[i];
                if (got != exp[i]) {
                    if (bad < 10)
                        printf("%s%d (%s): feature %d got %d, expected %d\n", kind, w,
                               split ? "2 x 104" : "208", i, got, exp[i]);
                    err = 1;
                }
            }
            bad += err;
        }
    }
    fclose(fin);

    // Sample counts: odd (the padding half-word is dropped), across calls, saturating
    for (int i = 0; i < 3 * FEAT_MAX; i++) raw[i] = i;
    call(FEAT_OP_CLR | FEAT_OP_WIN, 207, raw, 0);
    if (count != 207) { printf("count 207: %d\n", (int)count); bad++; }
    call(FEAT_OP_WIN, 2, raw, 0);
    if (count != 209) { printf("count 207 + 2: %d\n", (int)count); bad++; }
    call(FEAT_OP_CLR, 0, raw, 0);
    if (count != 0) { printf("count after CLR: %d\n", (int)count); bad++; }
    for (int k = 0; k < 33; k++) call(FEAT_OP_WIN, FEAT_MAX, raw, 0);
    if (count != 0xFFFF) { printf("count saturation: %d\n", (int)count); bad++; }

    printf("feat_top_tb: %d windows (%d dataset + %d edge), x2 (208, 2 x 104), %d failing\n",
           n, n_d, n_e, bad);
    return bad ? 1 : 0;
}

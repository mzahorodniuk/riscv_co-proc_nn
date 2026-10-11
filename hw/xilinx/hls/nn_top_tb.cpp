// Description: C model run of nn_top() over a list of feature vectors. Used two
//              ways:
//                - built with g++ by sw/host/nn_hls_export.py, it produces the
//                  expected recon and score of every vector (the reference the
//                  RTL, the testbench and the board compare against exactly);
//                - as the Vitis HLS C-simulation testbench (nn_top.tcl), with
//                  the g++ results as the expected file, it checks that the
//                  synthesised C gives the same answers.
//
// Usage: nn_top_tb <features.txt> <out.txt> [expected.txt]
//   features.txt  "<n>" then n lines of 21 int16 Q2.14 features
//   out.txt       n lines: 21 x recon (int16), score
//   expected.txt  the same format as out.txt; mismatches give exit code 1

#include <cstdio>
#include <cstdlib>

#include "nn_top.h"

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: %s <features.txt> <out.txt> [expected.txt]\n", argv[0]);
        return 2;
    }
    FILE *fin = fopen(argv[1], "r");
    FILE *fout = fopen(argv[2], "w");
    FILE *fexp = argc > 3 ? fopen(argv[3], "r") : nullptr;
    if (!fin || !fout || (argc > 3 && !fexp)) {
        fprintf(stderr, "nn_top_tb: cannot open the files\n");
        return 2;
    }

    int n = 0, bad = 0;
    if (fscanf(fin, "%d", &n) != 1) return 2;
    for (int k = 0; k < n; k++) {
        ap_uint<16> feat[NN_TOP_N], recon[NN_TOP_N];
        ap_uint<32> score;
        for (int i = 0; i < NN_TOP_N; i++) {
            int v;
            if (fscanf(fin, "%d", &v) != 1) return 2;
            feat[i] = (ap_uint<16>)(v & 0xFFFF);
        }
        nn_top(feat, recon, &score);
        int r[NN_TOP_N + 1];
        for (int i = 0; i < NN_TOP_N; i++) r[i] = (int)(ap_int<16>)recon[i];
        r[NN_TOP_N] = (int)(unsigned)score;
        for (int i = 0; i <= NN_TOP_N; i++) fprintf(fout, i ? " %d" : "%d", r[i]);
        fprintf(fout, "\n");
        if (fexp) {
            for (int i = 0; i <= NN_TOP_N; i++) {
                int e;
                if (fscanf(fexp, "%d", &e) != 1 || e != r[i]) {
                    if (bad < 10) fprintf(stderr, "vector %d, value %d: got %d, expected %d\n", k, i, r[i], e);
                    bad++;
                    break;
                }
            }
        }
    }
    fclose(fin);
    fclose(fout);
    if (fexp) {
        fclose(fexp);
        printf("nn_top_tb: %d vectors, %d mismatching\n", n, bad);
    }
    return bad ? 1 : 0;
}

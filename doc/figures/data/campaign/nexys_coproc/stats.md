
### ae_coproc

Runs: 30; PASS/DONE: 30/30; runs with a mismatching window: 0

| metric | n | mean | std | min | max | median | 95% CI ± |
|---|---|---|---|---|---|---|---|
| feature extraction (CPU) [cycles] | 30 | 103,859 | 0 | 103,859 | 103,859 | 103,859 | 0 |
| inference, co-processor [cycles] | 30 | 550 | 0 | 550 | 550 | 550 | 0 |
| inference, CPU infer() [cycles] | 30 | 64,000 | 0 | 64,000 | 64,000 | 64,000 | 0 |
| total per window, coproc [cycles] | 30 | 104,409 | 0 | 104,409 | 104,409 | 104,409 | 0 |
| inference speed-up [x] | 30 | 116.36 | 0 | 116.36 | 116.36 | 116.36 | 0 |
| window speed-up [x] | 30 | 1.60 | 0 | 1.60 | 1.60 | 1.60 | 0 |
| feature extraction (CPU, window in NNMEM) [cycles] | 30 | 105,013 | 0 | 105,013 | 105,013 | 105,013 | 0 |
| inference (11 stores + RUN + WAIT) [cycles] | 30 | 1,035 | 0 | 1,035 | 1,035 | 1,035 | 0 |
| total per window [cycles] | 30 | 106,048 | 0 | 106,048 | 106,048 | 106,048 | 0 |

### ae_coproc_axi

Runs: 30; PASS/DONE: 30/30; runs with a mismatching window: 0

| metric | n | mean | std | min | max | median | 95% CI ± |
|---|---|---|---|---|---|---|---|
| feature extraction (CPU) [cycles] | 30 | 103,855 | 0 | 103,855 | 103,855 | 103,855 | 0 |
| inference, co-processor [cycles] | 30 | 958 | 0 | 958 | 958 | 958 | 0 |
| inference, CPU infer() [cycles] | 30 | 64,006 | 0 | 64,006 | 64,006 | 64,006 | 0 |
| total per window, coproc [cycles] | 30 | 104,813 | 0 | 104,813 | 104,813 | 104,813 | 0 |
| inference speed-up [x] | 30 | 66.81 | 0 | 66.81 | 66.81 | 66.81 | 0 |
| window speed-up [x] | 30 | 1.60 | 0 | 1.60 | 1.60 | 1.60 | 0 |
| feature extraction (CPU, window in NNMEM) [cycles] | 30 | 105,013 | 0 | 105,013 | 105,013 | 105,013 | 0 |
| inference (11 stores + RUN + WAIT) [cycles] | 30 | 1,107 | 0 | 1,107 | 1,107 | 1,107 | 0 |
| total per window [cycles] | 30 | 106,120 | 0 | 106,120 | 106,120 | 106,120 | 0 |

### ae_feat_a

Runs: 30; PASS/DONE: 30/30; runs with a mismatching window: 0

| metric | n | mean | std | min | max | median | 95% CI ± |
|---|---|---|---|---|---|---|---|
| raw window into NNMEM (CPU copy) [cycles] | 30 | 5,172 | 0 | 5,172 | 5,172 | 5,172 | 0 |
| features, co-processor [cycles] | 30 | 654 | 0 | 654 | 654 | 654 | 0 |
| features, CPU extract_features() [cycles] | 30 | 103,410 | 0 | 103,410 | 103,410 | 103,410 | 0 |
| window, co-processor [cycles] | 30 | 1,086 | 0 | 1,086 | 1,086 | 1,086 | 0 |
| window, CPU (extract + infer) [cycles] | 30 | 167,234 | 0 | 167,234 | 167,234 | 167,234 | 0 |
| feature speed-up [x] | 30 | 158.11 | 0 | 158.11 | 158.11 | 158.11 | 0 |
| window speed-up (same run) [x] | 30 | 153.99 | 0 | 153.99 | 153.99 | 153.99 | 0 |
| window speed-up vs ae_opt 167,232 [x] | 30 | 153.98 | 0 | 153.98 | 153.98 | 153.98 | 0 |
| window speed-up vs step 4 104,409 [x] | 30 | 96.14 | 0 | 96.14 | 96.14 | 96.14 | 0 |
| same, with the NNMEM copy [x] | 30 | 26.72 | 0 | 26.72 | 26.72 | 26.72 | 0 |

### ae_feat_axi_a

Runs: 30; PASS/DONE: 30/30; runs with a mismatching window: 0

| metric | n | mean | std | min | max | median | 95% CI ± |
|---|---|---|---|---|---|---|---|
| raw window into NNMEM (CPU copy) [cycles] | 30 | 5,172 | 0 | 5,172 | 5,172 | 5,172 | 0 |
| features, co-processor [cycles] | 30 | 718 | 0 | 718 | 718 | 718 | 0 |
| features, CPU extract_features() [cycles] | 30 | 103,847 | 0 | 103,847 | 103,847 | 103,847 | 0 |
| window, co-processor [cycles] | 30 | 1,141 | 0 | 1,141 | 1,141 | 1,141 | 0 |
| window, CPU (extract + infer) [cycles] | 30 | 167,875 | 0 | 167,875 | 167,875 | 167,875 | 0 |
| feature speed-up [x] | 30 | 144.63 | 0 | 144.63 | 144.63 | 144.63 | 0 |
| window speed-up (same run) [x] | 30 | 147.12 | 0 | 147.12 | 147.12 | 147.12 | 0 |
| window speed-up vs ae_opt 167,232 [x] | 30 | 146.56 | 0 | 146.56 | 146.56 | 146.56 | 0 |
| window speed-up vs step 4 104,409 [x] | 30 | 91.50 | 0 | 91.50 | 91.50 | 91.50 | 0 |
| same, with the NNMEM copy [x] | 30 | 26.49 | 0 | 26.49 | 26.49 | 26.49 | 0 |

### ae_feat_axi_b

Runs: 30; PASS/DONE: 30/30; runs with a mismatching window: 0

| metric | n | mean | std | min | max | median | 95% CI ± |
|---|---|---|---|---|---|---|---|
| raw window into NNMEM (CPU copy) [cycles] | 30 | 5,172 | 0 | 5,172 | 5,172 | 5,172 | 0 |
| features, co-processor [cycles] | 30 | 718 | 0 | 718 | 718 | 718 | 0 |
| features, CPU extract_features() [cycles] | 30 | 103,847 | 0 | 103,847 | 103,847 | 103,847 | 0 |
| window, co-processor [cycles] | 30 | 1,141 | 0 | 1,141 | 1,141 | 1,141 | 0 |
| window, CPU (extract + infer) [cycles] | 30 | 167,875 | 0 | 167,875 | 167,875 | 167,875 | 0 |
| feature speed-up [x] | 30 | 144.63 | 0 | 144.63 | 144.63 | 144.63 | 0 |
| window speed-up (same run) [x] | 30 | 147.12 | 0 | 147.12 | 147.12 | 147.12 | 0 |
| window speed-up vs ae_opt 167,232 [x] | 30 | 146.56 | 0 | 146.56 | 146.56 | 146.56 | 0 |
| window speed-up vs step 4 104,409 [x] | 30 | 91.50 | 0 | 91.50 | 91.50 | 91.50 | 0 |
| same, with the NNMEM copy [x] | 30 | 26.49 | 0 | 26.49 | 26.49 | 26.49 | 0 |

### ae_feat_axi_c

Runs: 30; PASS/DONE: 30/30; runs with a mismatching window: 0

| metric | n | mean | std | min | max | median | 95% CI ± |
|---|---|---|---|---|---|---|---|
| raw window into NNMEM (CPU copy) [cycles] | 30 | 5,172 | 0 | 5,172 | 5,172 | 5,172 | 0 |
| features, co-processor [cycles] | 30 | 718 | 0 | 718 | 718 | 718 | 0 |
| features, CPU extract_features() [cycles] | 30 | 103,847 | 0 | 103,847 | 103,847 | 103,847 | 0 |
| window, co-processor [cycles] | 30 | 1,177 | 0 | 1,177 | 1,177 | 1,177 | 0 |
| window, CPU (extract + infer) [cycles] | 30 | 167,875 | 0 | 167,875 | 167,875 | 167,875 | 0 |
| feature speed-up [x] | 30 | 144.63 | 0 | 144.63 | 144.63 | 144.63 | 0 |
| window speed-up (same run) [x] | 30 | 142.62 | 0 | 142.62 | 142.62 | 142.62 | 0 |
| window speed-up vs ae_opt 167,232 [x] | 30 | 142.08 | 0 | 142.08 | 142.08 | 142.08 | 0 |
| window speed-up vs step 4 104,409 [x] | 30 | 88.70 | 0 | 88.70 | 88.70 | 88.70 | 0 |
| same, with the NNMEM copy [x] | 30 | 26.33 | 0 | 26.33 | 26.33 | 26.33 | 0 |

### ae_feat_b

Runs: 30; PASS/DONE: 30/30; runs with a mismatching window: 0

| metric | n | mean | std | min | max | median | 95% CI ± |
|---|---|---|---|---|---|---|---|
| raw window into NNMEM (CPU copy) [cycles] | 30 | 5,172 | 0 | 5,172 | 5,172 | 5,172 | 0 |
| features, co-processor [cycles] | 30 | 654 | 0 | 654 | 654 | 654 | 0 |
| features, CPU extract_features() [cycles] | 30 | 103,410 | 0 | 103,410 | 103,410 | 103,410 | 0 |
| window, co-processor [cycles] | 30 | 1,086 | 0 | 1,086 | 1,086 | 1,086 | 0 |
| window, CPU (extract + infer) [cycles] | 30 | 167,234 | 0 | 167,234 | 167,234 | 167,234 | 0 |
| feature speed-up [x] | 30 | 158.11 | 0 | 158.11 | 158.11 | 158.11 | 0 |
| window speed-up (same run) [x] | 30 | 153.99 | 0 | 153.99 | 153.99 | 153.99 | 0 |
| window speed-up vs ae_opt 167,232 [x] | 30 | 153.98 | 0 | 153.98 | 153.98 | 153.98 | 0 |
| window speed-up vs step 4 104,409 [x] | 30 | 96.14 | 0 | 96.14 | 96.14 | 96.14 | 0 |
| same, with the NNMEM copy [x] | 30 | 26.72 | 0 | 26.72 | 26.72 | 26.72 | 0 |

### ae_feat_c

Runs: 30; PASS/DONE: 30/30; runs with a mismatching window: 0

| metric | n | mean | std | min | max | median | 95% CI ± |
|---|---|---|---|---|---|---|---|
| raw window into NNMEM (CPU copy) [cycles] | 30 | 5,172 | 0 | 5,172 | 5,172 | 5,172 | 0 |
| features, co-processor [cycles] | 30 | 654 | 0 | 654 | 654 | 654 | 0 |
| features, CPU extract_features() [cycles] | 30 | 103,410 | 0 | 103,410 | 103,410 | 103,410 | 0 |
| window, co-processor [cycles] | 30 | 1,122 | 0 | 1,122 | 1,122 | 1,122 | 0 |
| window, CPU (extract + infer) [cycles] | 30 | 167,234 | 0 | 167,234 | 167,234 | 167,234 | 0 |
| feature speed-up [x] | 30 | 158.11 | 0 | 158.11 | 158.11 | 158.11 | 0 |
| window speed-up (same run) [x] | 30 | 149.04 | 0 | 149.04 | 149.04 | 149.04 | 0 |
| window speed-up vs ae_opt 167,232 [x] | 30 | 149.04 | 0 | 149.04 | 149.04 | 149.04 | 0 |
| window speed-up vs step 4 104,409 [x] | 30 | 93.05 | 0 | 93.05 | 93.05 | 93.05 | 0 |
| same, with the NNMEM copy [x] | 30 | 26.57 | 0 | 26.57 | 26.57 | 26.57 | 0 |

### ae_opt

Runs: 30; PASS/DONE: 30/30; runs with a mismatching window: 0

| metric | n | mean | std | min | max | median | 95% CI ± |
|---|---|---|---|---|---|---|---|
| feature extraction [cycles] | 30 | 103,419 | 0 | 103,419 | 103,419 | 103,419 | 0 |
| inference [cycles] | 30 | 63,813 | 0 | 63,813 | 63,813 | 63,813 | 0 |
| total per window [cycles] | 30 | 167,232 | 0 | 167,232 | 167,232 | 167,232 | 0 |
| at 20 MHz [us] | 30 | 8,361 | 0 | 8,361 | 8,361 | 8,361 | 0 |

### coproc_bench

Runs: 30; PASS/DONE: 30/30; runs with a mismatching window: 0

| metric | n | mean | std | min | max | median | 95% CI ± |
|---|---|---|---|---|---|---|---|
| empty loop (reference) [cycles/op] | 30 | 1.79 | 0 | 1.79 | 1.79 | 1.79 | 0 |
| BRAM load [cycles/op] | 30 | 13.79 | 0 | 13.79 | 13.79 | 13.79 | 0 |
| BRAM store [cycles/op] | 30 | 7.85 | 0 | 7.85 | 7.85 | 7.85 | 0 |
| NNCTL register load (ARG_A) [cycles/op] | 30 | 13.85 | 0 | 13.85 | 13.85 | 13.85 | 0 |
| NNCTL register store (ARG_A) [cycles/op] | 30 | 7.25 | 0 | 7.25 | 7.25 | 7.25 | 0 |
| APU  INFO 0 (answered by the shim) [cycles/op] | 30 | 10.25 | 0 | 10.25 | 10.25 | 10.25 | 0 |
| APU  INFO 1 (round trip through the RP) [cycles/op] | 30 | 15.23 | 0 | 15.23 | 15.23 | 15.23 | 0 |
| APU  WRF2 [cycles/op] | 30 | 7.43 | 0 | 7.43 | 7.43 | 7.43 | 0 |
| AXI  INFO 0 (2 stores + load) [cycles/op] | 30 | 30.31 | 0 | 30.31 | 30.31 | 30.31 | 0 |
| AXI  INFO 1 (2 stores + load) [cycles/op] | 30 | 33.39 | 0 | 33.39 | 33.39 | 33.39 | 0 |
| AXI  INFO 1, read-issue only (load) [cycles/op] | 30 | 18.92 | 0 | 18.92 | 18.92 | 18.92 | 0 |
| AXI  WRF2 (2 stores + load) [cycles/op] | 30 | 33.31 | 0 | 33.31 | 33.31 | 33.31 | 0 |
| AXI  WRF2, write-issued (2 stores) [cycles/op] | 30 | 18.62 | 0 | 18.62 | 18.62 | 18.62 | 0 |
| APU  inference (11 WRF2 + RUN + WAIT) [cycles/op] | 30 | 920.87 | 0 | 920.87 | 920.87 | 920.87 | 0 |
| AXI  inference, read-issued ops [cycles/op] | 30 | 1,117.9 | 0 | 1,117.9 | 1,117.9 | 1,117.9 | 0 |
| AXI  inference, write-issued WRF2/RUN [cycles/op] | 30 | 1,025.9 | 0 | 1,025.9 | 1,025.9 | 1,025.9 | 0 |
| RM busy per run (STAT) [cycles] | 30 | 391 | 0 | 391 | 391 | 391 | 0 |

### coproc_bench_axi

Runs: 30; PASS/DONE: 30/30; runs with a mismatching window: 0

| metric | n | mean | std | min | max | median | 95% CI ± |
|---|---|---|---|---|---|---|---|
| empty loop (reference) [cycles/op] | 30 | 1.85 | 0 | 1.85 | 1.85 | 1.85 | 0 |
| BRAM load [cycles/op] | 30 | 13.79 | 0 | 13.79 | 13.79 | 13.79 | 0 |
| BRAM store [cycles/op] | 30 | 7.85 | 0 | 7.85 | 7.85 | 7.85 | 0 |
| NNCTL register load (ARG_A) [cycles/op] | 30 | 13.85 | 0 | 13.85 | 13.85 | 13.85 | 0 |
| NNCTL register store (ARG_A) [cycles/op] | 30 | 7.25 | 0 | 7.25 | 7.25 | 7.25 | 0 |
| AXI  INFO 0 (2 stores + load) [cycles/op] | 30 | 30.65 | 0 | 30.65 | 30.65 | 30.65 | 0 |
| AXI  INFO 1 (2 stores + load) [cycles/op] | 30 | 33.65 | 0 | 33.65 | 33.65 | 33.65 | 0 |
| AXI  INFO 1, read-issue only (load) [cycles/op] | 30 | 18.92 | 0 | 18.92 | 18.92 | 18.92 | 0 |
| AXI  WRF2 (2 stores + load) [cycles/op] | 30 | 33.31 | 0 | 33.31 | 33.31 | 33.31 | 0 |
| AXI  WRF2, write-issued (2 stores) [cycles/op] | 30 | 18.62 | 0 | 18.62 | 18.62 | 18.62 | 0 |
| AXI  inference, read-issued ops [cycles/op] | 30 | 1,122.9 | 0 | 1,122.9 | 1,122.9 | 1,122.9 | 0 |
| AXI  inference, write-issued WRF2/RUN [cycles/op] | 30 | 1,033.9 | 0 | 1,033.9 | 1,033.9 | 1,033.9 | 0 |
| RM busy per run (STAT) [cycles] | 30 | 391 | 0 | 391 | 391 | 391 | 0 |

### swap

Monitor: 1,737,599 windows checked, bad = 0, RESULT: PASS

| metric | n | mean | std | min | max | median | 95% CI ± |
|---|---|---|---|---|---|---|---|
| partial load [ms] | 32 | 372.03 | 9.84 | 357 | 396 | 373.50 | 3.41 |
| decoupled [ms] | 32 | 737.81 | 33.63 | 653 | 796 | 738.50 | 11.65 |
| windows checked per second | 300 | 5,792.0 | 2,805.8 | 0 | 7,848 | 7,376 | 317.51 |

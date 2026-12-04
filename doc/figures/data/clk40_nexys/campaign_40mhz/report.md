# Step 18 performance: co-processor vs the core alone

Baseline: the same QONNX network and features on the core alone (`ae_bench`). Means over the passing runs (each run averages the 8 golden windows); 40 MHz.

Runs passing: 80 of 80.

| core | RM | path | inference cycles | speed-up | window cycles (sd) | speed-up | windows/s | smallest real-time hop | core load at hop 1 | RM busy | INFO op |
|---|---|---|---|---|---|---|---|---|---|---|---|
| CV32E40P | CPU alone | – | 57,857 | 1 | 161,492 (281.7) | 1 | 248 | 1 | 84 % | – | – |
| CV32E40P | Q (hls4ml, QONNX) | APU | 292 | **198x** | 671 (0.0) | **241x** | 59,613 | 1 | 0.3 % | 131 | 15.2 |
| CV32E40P | Q (hls4ml, QONNX) | NNCTL | 689 | **84x** | 732 (0.0) | **221x** | 54,645 | 1 | 0.4 % | 131 | 33.3 |
| CV32E40P | F (FINN, QONNX) | APU | 341 | **170x** | 720 (0.0) | **224x** | 55,556 | 1 | 0.4 % | 180 | 15.2 |
| CV32E40P | F (FINN, QONNX) | NNCTL | 738 | **78x** | 781 (0.0) | **207x** | 51,216 | 1 | 0.4 % | 180 | 33.3 |

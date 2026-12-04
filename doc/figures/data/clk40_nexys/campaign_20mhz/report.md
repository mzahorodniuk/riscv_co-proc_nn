# Step 18 performance: co-processor vs the core alone

Baseline: the same QONNX network and features on the core alone (`ae_bench`). Means over the passing runs (each run averages the 8 golden windows); 20 MHz.

Runs passing: 80 of 80.

| core | RM | path | inference cycles | speed-up | window cycles (sd) | speed-up | windows/s | smallest real-time hop | core load at hop 1 | RM busy | INFO op |
|---|---|---|---|---|---|---|---|---|---|---|---|
| CV32E40P | CPU alone | – | 57,857 | 1 | 161,492 (281.7) | 1 | 124 | 2 | 168 % | – | – |
| CV32E40P | Q (hls4ml, QONNX) | APU | 292 | **198x** | 671 (0.0) | **241x** | 29,806 | 1 | 0.7 % | 131 | 15.2 |
| CV32E40P | Q (hls4ml, QONNX) | NNCTL | 689 | **84x** | 732 (0.0) | **221x** | 27,322 | 1 | 0.8 % | 131 | 33.3 |
| CV32E40P | F (FINN, QONNX) | APU | 341 | **170x** | 720 (0.0) | **224x** | 27,778 | 1 | 0.7 % | 180 | 15.2 |
| CV32E40P | F (FINN, QONNX) | NNCTL | 738 | **78x** | 781 (0.0) | **207x** | 25,608 | 1 | 0.8 % | 180 | 33.3 |

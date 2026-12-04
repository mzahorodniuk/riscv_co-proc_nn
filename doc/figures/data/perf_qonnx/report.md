# Step 18 performance: co-processor vs the core alone

Baseline `ae_qonnx`: the same QONNX network and features on the core alone. Means over the passing runs (each run averages the 8 golden windows); 20 MHz.

Runs passing: 460 of 460.

| core | RM | path | inference cycles | speed-up | window cycles (sd) | speed-up | windows/s | smallest real-time hop | core load at hop 1 | RM busy | INFO op |
|---|---|---|---|---|---|---|---|---|---|---|---|
| CV32E40P | CPU alone | – | 57,803 | 1 | 161,225 (0.5) | 1 | 124 | 2 | 168 % | – | – |
| CV32E40P | A (hand-written) | APU | 555 | **104x** | 1,089 (0.0) | **148x** | 18,365 | 1 | 1.1 % | 391 | 15.4 |
| CV32E40P | A (hand-written) | NNCTL | 953 | **61x** | 1,143 (0.0) | **141x** | 17,498 | 1 | 1.2 % | 391 | 33.4 |
| CV32E40P | H (hls4ml, float) | APU | 297 | **195x** | 831 (0.0) | **194x** | 24,067 | 1 | 0.9 % | 133 | 15.4 |
| CV32E40P | H (hls4ml, float) | NNCTL | 695 | **83x** | 885 (0.0) | **182x** | 22,599 | 1 | 0.9 % | 133 | 33.4 |
| CV32E40P | Q (hls4ml, QONNX) | APU | 295 | **196x** | 829 (0.0) | **194x** | 24,125 | 1 | 0.9 % | 131 | 15.4 |
| CV32E40P | Q (hls4ml, QONNX) | NNCTL | 693 | **83x** | 883 (0.0) | **183x** | 22,650 | 1 | 0.9 % | 131 | 33.4 |
| CV32E40P | F (FINN, QONNX) | APU | 344 | **168x** | 878 (0.0) | **184x** | 22,779 | 1 | 0.9 % | 180 | 15.4 |
| CV32E40P | F (FINN, QONNX) | NNCTL | 742 | **78x** | 932 (0.0) | **173x** | 21,459 | 1 | 1.0 % | 180 | 33.4 |
| Ibex | CPU alone | – | 63,728 | 1 | 169,068 (0.8) | 1 | 118 | 2 | 176 % | – | – |
| Ibex | Q (hls4ml, QONNX) | NNCTL | 675 | **94x** | 890 (0.0) | **190x** | 22,472 | 1 | 0.9 % | 131 | 33.9 |
| Ibex | F (FINN, QONNX) | NNCTL | 724 | **88x** | 939 (0.0) | **180x** | 21,299 | 1 | 1.0 % | 180 | 33.9 |
| PicoRV32 | CPU alone | – | 105,486 | 1 | 290,660 (0.5) | 1 | 69 | 4 | 302 % | – | – |
| PicoRV32 | Q (hls4ml, QONNX) | NNCTL | 1,336 | **79x** | 1,035 (0.0) | **281x** | 19,324 | 1 | 1.1 % | 131 | 67.3 |
| PicoRV32 | F (FINN, QONNX) | NNCTL | 1,385 | **76x** | 1,084 (0.0) | **268x** | 18,450 | 1 | 1.1 % | 180 | 67.3 |
| MicroBlaze-V | CPU alone | – | 78,053 | 1 | 219,187 (0.0) | 1 | 91 | 3 | 228 % | – | – |
| MicroBlaze-V | Q (hls4ml, QONNX) | NNCTL | 865 | **90x** | 945 (0.0) | **232x** | 21,164 | 1 | 1.0 % | 131 | 50.8 |
| MicroBlaze-V | F (FINN, QONNX) | NNCTL | 914 | **85x** | 994 (0.0) | **221x** | 20,121 | 1 | 1.0 % | 180 | 50.8 |

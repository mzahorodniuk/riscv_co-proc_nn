
### ae_opt

Runs: 30; PASS/DONE: 30/30; runs with a mismatching window: 0

| metric | n | mean | std | min | max | median | 95% CI ± |
|---|---|---|---|---|---|---|---|
| feature extraction [cycles] | 30 | 103,419 | 0 | 103,419 | 103,419 | 103,419 | 0 |
| inference [cycles] | 30 | 63,813 | 0 | 63,813 | 63,813 | 63,813 | 0 |
| total per window [cycles] | 30 | 167,232 | 0 | 167,232 | 167,232 | 167,232 | 0 |
| at 20 MHz [us] | 30 | 8,361 | 0 | 8,361 | 8,361 | 8,361 | 0 |

### ae_opt_ddr

Runs: 30; PASS/DONE: 30/30; runs with a mismatching window: 0

| metric | n | mean | std | min | max | median | 95% CI ± |
|---|---|---|---|---|---|---|---|
| feature extraction [cycles] | 30 | 105,931 | 0 | 105,931 | 105,931 | 105,931 | 0 |
| inference [cycles] | 30 | 70,552 | 0 | 70,552 | 70,552 | 70,552 | 0 |
| total per window [cycles] | 30 | 176,483 | 0 | 176,483 | 176,483 | 176,483 | 0 |
| at 20 MHz [us] | 30 | 8,824 | 0 | 8,824 | 8,824 | 8,824 | 0 |

### ae_ride

Runs: 30; PASS/DONE: 30/30; runs with a mismatching window: 0

| metric | n | mean | std | min | max | median | 95% CI ± |
|---|---|---|---|---|---|---|---|
| feature extraction [cycles] | 30 | 106,203 | 0 | 106,203 | 106,203 | 106,203 | 0 |
| inference [cycles] | 30 | 70,566 | 0 | 70,566 | 70,566 | 70,566 | 0 |
| total per window [cycles] | 30 | 176,769 | 0 | 176,769 | 176,769 | 176,769 | 0 |
| total per window, min window [cycles] | 30 | 175,390.0 | 1.07 | 175,389 | 175,393 | 175,390 | 0.398 |
| total per window, max window [cycles] | 30 | 178,323.6 | 1.00 | 178,323 | 178,327 | 178,323 | 0.375 |
| scores matching [matching] | 30 | 2,166 | 0 | 2,166 | 2,166 | 2,166 | 0 |
| scores matching [total] | 30 | 2,166 | 0 | 2,166 | 2,166 | 2,166 | 0 |

### d1_ddr3_test

Runs: 30; PASS/DONE: 30/30; runs with a mismatching window: 0


### ddr_memtest

Runs: 30; PASS/DONE: 30/30; runs with a mismatching window: 0

| metric | n | mean | std | min | max | median | 95% CI ± |
|---|---|---|---|---|---|---|---|
| region 1 write [cycles] | 30 | 100,663,398 | 0 | 100,663,398 | 100,663,398 | 100,663,398 | 0 |
| region 1 read+check [cycles] | 30 | 248,303,871.1 | 41.93 | 248,303,802 | 248,303,938 | 248,303,875.5 | 15.66 |
| region 2 write [cycles] | 30 | 100,663,398 | 0 | 100,663,398 | 100,663,398 | 100,663,398 | 0 |
| region 2 read+check [cycles] | 30 | 248,303,855.3 | 34.34 | 248,303,802 | 248,303,882 | 248,303,880 | 12.82 |
| memtest errors | 30 | 0 | 0 | 0 | 0 | 0 | 0 |

### mem_lat

Runs: 30; PASS/DONE: 30/30; runs with a mismatching window: 0

| metric | n | mean | std | min | max | median | 95% CI ± |
|---|---|---|---|---|---|---|---|
| BRAM load [cycles/access] | 30 | 12.90 | 0 | 12.90 | 12.90 | 12.90 | 0 |
| BRAM store [cycles/access] | 30 | 9 | 0 | 9 | 9 | 9 | 0 |
| DDR load, line resident (hit) [cycles/access] | 30 | 18 | 0 | 18 | 18 | 18 | 0 |
| DDR load, line absent, clean victim [cycles/access] | 30 | 24 | 0 | 24 | 24 | 24 | 0 |
| DDR load, line absent, dirty victim [cycles/access] | 30 | 25.50 | 0 | 25.50 | 25.50 | 25.50 | 0 |
| DDR store, line resident (hit) [cycles/access] | 30 | 12 | 0 | 12 | 12 | 12 | 0 |
| DDR store, line absent, clean victim [cycles/access] | 30 | 15.57 | 0.045 | 15.50 | 15.60 | 15.60 | 0.0168 |
| DDR load of lines just store-missed [cycles/access] | 30 | 18 | 0 | 18 | 18 | 18 | 0 |
| DDR sequential load, stride 4 B [cycles/access] | 30 | 18.80 | 0 | 18.80 | 18.80 | 18.80 | 0 |

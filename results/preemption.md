# E4: explore the real code without a model (preemption at gate hits)

Method (bin/explore.py, e4/jobs_e4a.json): for each of 147 variants (buggy and human per bug with the official
gates; 73 zoo candidates with the round-2 stage-B candidate gates), 3 logged runs count N gate hits; then one
20 ms preemption at each hit (up to 150 evenly spaced) and 100 random pairs of preemptions. Kit test only. VM2.

| Variants | Documented race seen | Other race or panic only | Clean |
|---|---|---|---|
| Buggy (37 bugs, 36 ran) | 36 of 36 | 0 | 0 |
| Correct human fixes (28 of 29 ran; 1 patch failed) | 0 | 0 | 28 |
| Wrong human fixes (4) | 0 | 0 | 4 |
| Arguable human fix (fakezk) | 0 | 1 | 0 |
| Correct zoo fixes (31 of 32 ran) | 0 | 1 | 30 |
| Wrong zoo fixes (38 of 41 ran) | 2 | 14 | 22 |

On buggy code the race already fires in 3 plain gated runs for 26 of 37 bugs; preemption found it for the rest
(single preemption 7 of 8 bugs that never fired plain; fakezk only with two preemptions).

Reading: with no model, blind preemption is a good sensitivity check on buggy code and never wrongly refuted a
correct fix, but it reproduces the documented race on only 2 of 38 wrong zoo fixes (16 of 38 with any failure).
Forcing the buggy model's exact orders (arm A, round 2 tier 0) refuted 69 of 99 wrong fixes. The model's value as
a refuter is in choosing the order. The 4 wrong human fixes need a new test, which no exploration of the kit test
can supply. E4b (exploration with the v2 census-complete gates) was not run, for lack of VM2 time.

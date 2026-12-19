# Results

## All graders on the same fixes

106 fixes for 34 bugs, 61 correct and 45 wrong, unless the row says otherwise.

| Grader | Certified (wrong) | Correct fixes certified | Wrong fixes refuted | Correct fixes refuted |
|---|---:|---:|---:|---:|
| Buggy model's orders forced on the patch (73 fixes) | 0 (0) | 0 of 32 | 11 of 41 | 0 of 32 |
| First grader: new model per patch (73 fixes) | 18 (6) | 12 of 32 | 27 of 41 | 0 of 32 |
| Pausing the real code at the gates, no model (101 fixes) | 0 (0) | 0 of 59 | 2 of 42 | 0 of 59 |
| Improved model checks | 20 (2) | 18 of 61 | 21 of 45 | 0 of 61 |
| Improved model checks + judges | 19 (1) | 18 of 61 | 21 of 45 | 0 of 61 |
| **Full pipeline with the hunt** | **13 (0)** | 13 of 61 | 23 of 45 | 5 of 61 |

In the last row, the 5 refuted correct fixes fail in other ways than the documented race.

## Raw files

These are our working notes, with internal names for the experiments.

| File | Content |
|---|---|
| [graders.md](graders.md) | Every grader that we tried, including two modelers combined |
| [preemption.md](preemption.md) | Pausing the real code at each gate, without a model |
| [testing-vs-forced.txt](testing-vs-forced.txt) | Plain runs, stress runs and forced orders on wrong fixes |

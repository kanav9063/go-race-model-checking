| Arm | Fixes | Certified (wrong among them) | Correct fixes certified | Wrong fixes refuted | Correct fixes refuted |
|---|---|---|---|---|---|
| A. Buggy-model orders forced on the patch (round 2) | 73 | 0 (0) | 0 of 32 | 11 of 41 | 0 of 32 |
| v1 per-patch model (round 2) | 73 | 18 (6) | 12 of 32 | 27 of 41 | 0 of 32 |
| v2 machine re-check alone | 106 | 21 (2) | 19 of 61 | 21 of 45 | 0 of 61 |
| E4. Real-code exploration, no model | 101 | 0 (0) | 0 of 59 | 2 of 42 | 0 of 59 |
| v2 per-patch model + machine re-check (this run) | 106 | 20 (2) | 18 of 61 | 21 of 45 | 0 of 61 |
| v2 + two trace judges (certificate needs both VALID) | 106 | 19 (1) | 18 of 61 | 21 of 45 | 0 of 61 |
| v2, second independent modeler | 106 | 20 (1) | 19 of 61 | 21 of 45 | 0 of 61 |
| Two modelers combined (refute if either; certify if both) | 106 | 17 (1) | 16 of 61 | 22 of 45 | 0 of 61 |
| v2 + judges + hunt on each certificate (E7; witness must pass on the human fix) | 106 | 13 (0) | 13 of 61 | 23 of 45 | 5 of 61 |
| Round-3 hunt, same bug or regression (zoo fixes in its blind set) | 28 | 0 (0) | 0 of 14 | 14 of 14 | 4 of 14 |

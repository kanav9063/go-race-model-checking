# The example: one race, three versions

| Version | Patch | What it does |
|---|---|---|
| `buggy` | none | `Close` reads the list of watches without the lock |
| `wrong-fix` | [wrong-fix.patch](patches/wrong-fix.patch) | Adds a flag that the agent checks before it writes |
| `upstream-fix` | [upstream-fix.patch](patches/upstream-fix.patch) | `Close` takes the lock |

## Results (December 19, 2026)

| Version | Plain runs | TLC | TLC's order forced |
|---|---|---|---|
| `buggy` | 0 of 100 | race, 349 states | 20 of 20 |
| `wrong-fix` | 0 of 100 | race, 358 states | 20 of 20 |
| `upstream-fix` | 0 of 20,000 (earlier experiment) | no race, all 2,231 states | 0 of 20 |

The numbers count only the target race. In the plain runs, 1 of 100 failed for another reason, both for `buggy` and
for `wrong-fix`. The test has older problems that are not this race.

## Files

| File | Purpose |
|---|---|
| [check_model.sh](check_model.sh) | Runs TLC on one version and writes the failing order to `out/<version>/order.txt` |
| [run_code.sh](run_code.sh) | Runs the real Go test, plain or with a forced order, and counts the race |
| [model/Model.tla](model/Model.tla) | The TLA+ model of all three versions |
| [trace_to_order.py](trace_to_order.py) | Turns TLC's counterexample into a list of gate names |
| `patches/gates.*.patch` | Put the named gates into each version of the Go code |
| [order.buggy.txt](order.buggy.txt) | A saved failing order for the buggy code |
| [race-report.txt](race-report.txt) | Go's race detector report for this bug |
| [docker/](docker/) | The image with the old vitess code and Go version |

TLC uses one worker here, so the state counts are the same on every run.

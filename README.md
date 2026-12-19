# Finding and fixing concurrency bugs with a model checker

A wrong fix for a data race can pass 100 test runs out of 100. We use a model checker (TLA+ with TLC) to find
the order of steps that still breaks it, and then force that order on the real Go code.

**[Report (PDF)](report/final-report.pdf)** · **[Slides](https://docs.google.com/presentation/d/1xoLP9j32kQ0YHLc9HQ-Zm2_TfNa1A90fTVtHqV34SVI)** ([PDF](report/slides.pdf)) · **[Run the example](#run-it)**

CSEE E6863 Formal Verification, final project by Kanav Arora, Alex Mathai and Hailie Mitchell.

![Three versions of the same code. In 100 ordinary test runs the race does not appear in the buggy code or the wrong fix. The model checker finds it in both, and the forced order triggers it in 20 of 20 runs. The real fix has no race.](docs/results.png)

## How it works

![Four steps: model the code in TLA+, search every order with TLC, take the failing order, force it in Go.](docs/how.png)

The model and the Go code share names. The step `Gate("A.write")` in [Model.tla](example/model/Model.tla) matches
the line `fvgate.At("A.write")` in the [Go code](example/patches/gates.buggy.patch). The failing order is a list of
these names, and a small [Go library](library/) makes the goroutines follow it.

## The example: a real race in vitess

A test goroutine closes a fake server. At the same time, an agent goroutine can still add to the server's list of
watches. `Close` reads that list without the lock, so the two can race.

The wrong fix below was written by an LLM. `Close` sets a flag, and the agent checks the flag before it writes.

![The wrong fix. The agent checks the flag, then writes the list. Close sets the flag, then reads the list. The write and the read still race.](docs/wrong-fix.png)

The agent can check the flag **before** `Close` sets it. Steps 2 and 4 then still race. The
[real fix](example/patches/upstream-fix.patch) makes `Close` take the lock.

The order is what makes this rare race repeatable:

![How often the race appears in the buggy code: 34 of 20,000 runs with no change, 7 of 300 with delays at the racing lines, 98 of 1,000 with random delays, 299 of 300 with delays from TLC's order.](docs/rates.png)

## Run it

**Step 1. Check the model.** You need Java 11 or later and Python 3. The script downloads TLC once.

```bash
cd example
./check_model.sh buggy
./check_model.sh wrong-fix
./check_model.sh upstream-fix
```

```text
$ ./check_model.sh wrong-fix
Error: Invariant NoBugFailure is violated.
564 states generated, 358 distinct states found, 30 states left on queue.
failing order: A.lock,A.closed,A.write, ... ,A.closed,A.write,T.cas,T.ew,T.read

$ ./check_model.sh upstream-fix
Model checking completed. No error has been found.
3174 states generated, 2231 distinct states found, 0 states left on queue.
```

**Step 2. Force the order on the real code.** You need Docker. The first build downloads about 1.5 GB.

```bash
docker build -t vitess-race docker/
./run_code.sh wrong-fix plain 100                    # the ordinary test
./run_code.sh wrong-fix out/wrong-fix/order.txt 20   # TLC's order
./run_code.sh upstream-fix out/buggy/order.txt 20    # the real fix
```

More detail is in [example/](example/).

## Results on 34 bugs

We graded 106 fixes for 34 real Go data races: 61 correct and 45 wrong.

| Grader | Fixes | Certified as correct | Wrong among them |
|---|---:|---:|---:|
| First grader | 73 | 18 | **6** |
| Final grader | 106 | 13 | **0** |

The final grader is strict: 48 of the 61 correct fixes get no certificate. We also improved it on these same bugs,
so the 0 needs a test on new ones. All graders are compared in [results/](results/).

**What a certificate means.** No order of the modeled steps breaks the property we wrote, for the inputs of this
test. It is a statement about the model, not a proof about the whole program.

## What is in this repository

| Folder | Content | Runs as is? |
|---|---|---|
| [example/](example/) | The vitess race: model, three versions of the code, scripts | Yes |
| [library/](library/) | `fvgate`, which forces an order without hiding the race from Go's race detector | Used by the example |
| [models/](models/) | Other models: SPIN, GenMC, a second bug, the scaling test, the template | Needs each tool |
| [grader/](grader/) | The grading pipeline and the guides for the LLM agents | No, for reading |
| [results/](results/) | The result tables behind the report | Data |
| [report/](report/) | The report and the slides | |

The bug collection pipeline and the 34 packaged bugs are not included.

The vitess code in the patches comes from [vitessio/vitess](https://github.com/vitessio/vitess), under its own license.

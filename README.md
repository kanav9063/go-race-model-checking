# Finding and fixing concurrency bugs with a model checker

Code for the CSEE E6863 final report by Kanav Arora, Alex Mathai and Hailie Mitchell.

- Report: [report/final-report.pdf](report/final-report.pdf)
- Slides: [Google Slides](https://docs.google.com/presentation/d/1xoLP9j32kQ0YHLc9HQ-Zm2_TfNa1A90fTVtHqV34SVI), [PDF](slides.pdf)

## Run the example (one real race, three versions of the code)

The bug is a data race in vitess. A test goroutine closes a fake server while another goroutine still adds to
its list of watches. The example grades the buggy code, a wrong fix and the upstream fix.

You need Java 11 or later, Python 3 and Docker. The first image build downloads about 1.5 GB.

```bash
cd example
./check_model.sh buggy           # TLC finds the race and writes the failing order
./check_model.sh wrong-fix       # TLC finds that the race is still there
./check_model.sh upstream-fix    # TLC visits every state and finds no race

docker build -t vitess-race docker/
./run_code.sh wrong-fix plain 100                        # the ordinary test: the race does not show up
./run_code.sh wrong-fix out/wrong-fix/order.txt 20       # TLC's order, forced on the real Go code
./run_code.sh buggy out/buggy/order.txt 20
./run_code.sh upstream-fix out/buggy/order.txt 20
```

Our result on December 19, 2026:

| Version | Plain runs | TLC | TLC's order forced |
|---|---|---|---|
| buggy | 0 of 100 | race, 349 states | 20 of 20 |
| wrong fix | 0 of 100 | race, 358 states | 20 of 20 |
| upstream fix | not run here (0 of 20,000 in the report) | no race, all 2,231 states | 0 of 20 |

One run in 100 can fail for another reason: the test has older problems that are not this race.

How the two steps connect: `example/model/Model.tla` calls `Gate("A.write")` at a step, and the Go code gets
`fvgate.At("A.write")` at the matching line (`example/patches/gates.*.patch`). TLC's counterexample is a list of
these names. The library in `library/` makes the real goroutines pass the gates in that order.

## Folders

| Folder | Content | Runs as is? |
|---|---|---|
| `example/` | The example above | Yes |
| `library/` | `fvgate`, the Go library that forces an order without hiding the race | Used by the example |
| `models/` | The other models: hand-written TLA+, SPIN, GenMC, the weaviate bug, the scaling test, the template | Source, needs each tool |
| `grader/` | The grading pipeline for the 34 bugs, and the guides for the LLM agents | No. It needs our bug images, and paths are placeholders |
| `results/` | Result tables behind the report | Data |

The bug collection pipeline and the 34 packaged bugs are not in this repository.

vitess code in the patches is from https://github.com/vitessio/vitess, under its own license.

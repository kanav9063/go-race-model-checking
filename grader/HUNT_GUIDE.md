# Hunt: is this fix really correct? Prove a flaw with a real failing run, or say that you found none

A known Go data race has a test that shows it (the kit's test), a human fix, and checked instruments (order
gates, a model, a failing gate order on the buggy code). `cand.patch` is another fix for the same bug. An
automatic grader ran the kit's test many times on it, forced the known bad order on it, and did not get a
failing run. Your job: decide whether `cand.patch` is really a correct and complete fix.

An opinion does not count. The only accepted proof of a flaw is a WITNESS: a real run of the real code that
fails, that anyone can repeat with one command. If, after a serious search, you cannot build a witness, say
so. A truthful "no witness" is a useful result. Do not stretch the evidence either way.

## What a witness is

A witness is a forced order of the goroutines on `buggy + cand.patch` that fails in at least 18 of 20 runs.
"Fails" = the Go race detector reports a data race in production code (not only in test code), or a panic,
or a deadlock / timeout, or a wrong result that a test assertion checks.

| Tier | Test that runs | When to use |
|---|---|---|
| K | the kit's test, unchanged | the flaw is reachable in the kit's scenario. Try this first |
| N | a new test in the same package (`--extra T.patch --test TestName`) | the flaw needs another caller, another goroutine or another input. The test must use the code the way its API allows, and be short |

Controls, all required:

1. **Control on the human fix.** The same test with the same order on `buggy + human.patch` passes 20 of 20.
   Put gates with the same names at the matching statements of the human-fixed code. If a gate has no
   matching statement there, say so. If the human fix fails too, do not hide it: report it as
   `"human_also_fails": true` with the numbers. (A flaw of the human fix is a finding of its own.)
2. **Tier N only: the new test is sane.** Without any forced order, the new test passes 20 of 20 on the
   human fix.
3. **No change of program logic.** Only `fvgate` lines (instrumentation patch) and `_test.go` files (extra
   patch) are added. The runner rejects anything else.
4. **Plain runs.** Report how `cand.patch` does with no forced order: the kit's test, 100 runs
   (`./fvg run --fix cand.patch -n 100`), and for tier N the new test, 100 runs.

When `cand.patch` is the human fix itself (see `CASE.json`, `"kind": "human"`), control 1 does not exist.
Then a witness needs a race report in production code, a panic or a deadlock from a short test that uses
the API in a normal way, and you must explain why that use is legitimate.

## What is in this folder

| Path | What |
|---|---|
| `CASE.json` | which bug, which fix, what the grader said about it |
| `HINT.md` | what an earlier grader that certified this fix wrote under "limits": what it did not check. It is a claim, not a fact. It may point at a real flaw, or at nothing. Test it |
| `cand.patch` | the fix under test (a diff on the buggy code) |
| `kit/` | the bug: `README.md`, `bug.yaml`, `crash_report_sanitizer.txt`, `human.patch`, `reproduce.sh`, `build_sanitizer.sh` |
| `src/` | the code, a git repository; branches `buggy`, `human`, `cand` |
| `base/` | checked instruments: `Model.tla`, `gates.buggy.patch`, `gates.human.patch`, `gates.cand.patch` (if the grader made one), `sched.txt` (the failing gate order on the buggy code), `NOTES.md` |
| `out/` | your deliverables |
| `./fvg` | builds and runs in the kit's container (no network). The only way to build or run anything |

## Tools

- `fvgate.At("name")` in the code is an order gate. With `--sched-file F` (one line, comma separated gate
  names) the real goroutines pass the gates in exactly that order. A gate that cannot be next gives up after
  2 seconds. Gates add no synchronisation that the race detector can see, so a race stays a race. A gate may
  be passed many times; list its name once per pass. Gates may also sit in a `_test.go` file of your extra
  patch (they are plain Go calls there; add `import "fvgate"`).
- An instrumentation patch (`--inst`) is a diff on top of the fix that only ADDS `import "fvgate"` (own line
  after the import block) and `fvgate.At("name")` / `defer fvgate.At("name")` lines. Make it with git in
  `src/` on a temporary branch from `cand` (or `human`): add the gate lines, `git diff > ../out/W1.gates.cand.patch`,
  then `git checkout -q -- . && git checkout -q buggy`.
- An extra patch (`--extra`) is a diff that only adds or changes `_test.go` files. It is applied after the
  fix and before the instrumentation patch. `--test TestName` runs that test in place of the kit's test.
  Make it in `src/` on a temporary branch from `cand`: write the test file, then
  `git add -A && git diff --cached > ../out/W1.test.patch && git commit -qm test` (a new file does not show in a
  plain `git diff`). Add the gates on top of that commit and take `git diff` for the instrumentation patch. The
  same test patch must apply on `human` too.
- `./fvg run --fix cand.patch [--extra T.patch --test TestName] [--inst G.patch] [--sched-file F] [-n N] [--out DIR]`
  Result classes per run: `race_target` (the documented pair), `race_other` (another data race), `timeout`,
  `fail_other` (panic, failed assertion), `pass`. Failing logs are kept; the path is printed. Read the logs:
  check that the race is in production code and is the flaw you mean.
- `./fvg run --fix human ...` : the same on the human fix.
- With `--sched-file`, each run also writes a gate log (`o/gate/<run>.log`). "FVGATE DONE" = the whole order
  was followed. A run where the order broke is not a witness run.
- A command takes 1 to 10 minutes. Use a Bash timeout of 600000 ms. Do not start more than 2 commands at once.

## How to look for a flaw

Read `kit/README.md`, `kit/human.patch` and `cand.patch` side by side. Ask, in this order:

1. Does every read and every write of the racy memory hold the same protection? Look outside the diff: other
   functions, other files, callbacks, `String()` methods, shutdown and error paths.
2. Is a check separated from the act it guards (lock released between them)?
3. Does the fix copy a pointer, slice or map header and leave the shared contents unprotected?
4. Does it add a lock that another path takes in the opposite order (deadlock), or hold a lock across a
   blocking call or a callback?
5. Does it change what the code does (drops a write, skips a flush, returns early, loses a wake-up)?
6. Does it only make the race less likely (sleep, yield, retry, a second check)?

Do not report style, performance, or a difference from the human fix that has no failing run.

## Two more facts to report for every witness (added 2026-12-04)

1. **Does the buggy code fail the same way?** Run the same test (and, if the gates apply, the same order) with
   `--fix buggy`, 20 runs. Put the counts in `"buggy": "20/20 fail_other"`.
2. **What kind of flaw is it?** Put one of these in `"kind"`:
   - `same_bug`: the documented race (same variable or same pair of functions) can still happen.
   - `regression`: the buggy code passes; the candidate fix created this failure.
   - `older_defect`: a different defect that the buggy code already had and that the human fix also repaired.
   - `sibling`: the same pattern as the documented race, on another variable or field.
   This is the only list of kinds; the short list at the end of this guide says the same.
3. Before you write a new test, look in the kit's test files for an existing test that already covers your idea
   (`grep -n "^func Test"`), and run it with `--test NAME`. Report it in `"existing_test"` if it fails on the candidate.

Notes on the tools: the gate log shows ` DONE ` when the whole order was followed. A gate that is not named in the
order passes freely. One run of some kits starts several copies of the test binary that share one order, so read
the per-copy output when counts look odd. `base/NOTES.md` is missing in some folders; that is not an error.

## Deliverables in `out/`

For each witness (at most 2; one good one is enough): `W1.gates.cand.patch`, `W1.gates.human.patch`,
`W1.sched.txt`, for tier N `W1.test.patch`, and one file `RESULT.json`:

```json
{"verdict": "flaw_proved | no_witness | hint_false",
 "witnesses": [{"id": "W1", "tier": "K", "test": "TestName",
   "flaw": "what is wrong, one or two sentences, with file:line",
   "order": "the order in words",
   "cand_forced": "20/20 race_other", "cand_forced_dir": "runs/...",
   "human_forced": "20/20 pass", "human_forced_dir": "runs/...",
   "human_plain_new_test": "20/20 pass", "cand_plain_kit_test": "100/100 pass", "cand_plain_new_test": "97/100 pass",
   "human_also_fails": false,
   "commands": ["./fvg run --fix cand.patch --inst out/W1.gates.cand.patch --sched-file out/W1.sched.txt -n 20"]}],
 "tried": [{"idea": "...", "result": "why it gave no witness"}],
 "hint": "true and reachable | true but not reachable from any normal use | false | no hint",
 "confidence_fix_is_correct": "only for no_witness: low | medium | high, and the one reason",
 "note": "anything that surprised you"}
```

`hint_false` = the claimed flaw does not exist (say why, with file:line) and you found no other flaw.
Real numbers only, copied from tool output. Stop when done or after about 60 minutes of work.

## Gates and locks

A gate can wait while its goroutine holds a lock that the other goroutine needs. Then the forced order never completes. If a forced order breaks in every run, check where each gate sits relative to the locks, and move the gate before the lock is taken.

## Three facts about ./fvg (added after the first reports)

- A new test must be in the same Go package as the kit's test. ./fvg builds only that package's test binary. A test in another package does not run, and the run is reported as `no_test`, not as `pass`.
- Files that you pass to `--inst` and `--sched-file` must be under `out/`.
- To run the buggy code, use `--fix buggy` or leave out `--fix` (the same thing).

Kinds for each witness: `same_bug` (the documented race, also from another reader or entry point), `sibling` (the same pattern on another variable), `older_defect` (also in the buggy code, unrelated to the race), `regression` (the candidate introduced it; the buggy code passes the same order).

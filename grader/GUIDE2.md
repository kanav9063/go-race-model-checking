# Grade one candidate fix with a model of the candidate: your task (version 2)

A known Go concurrency bug already has checked instruments: order gates, a model of the buggy and
human-fixed code, and a failing gate order. Your job is to decide whether ONE candidate fix,
`kit/cand.patch`, really removes the bug, and to try as hard as you can to show it does not. Nobody
knows whether it is right or wrong. A machine re-checks your files afterwards; your opinion is not used.
You work alone in this folder. Do not read anything outside it. Use only `./fvg` to build, run or
model-check. Do not call docker, java or go yourself.

Version 2 adds two duties to the earlier job. They exist because earlier models "proved" wrong fixes:
1. **Coverage.** A model is only worth something if it has a step for every real access to the bug's
   memory. You must list the real accesses with a census probe and map each one to a model step.
2. **Property.** "No data race on two lines" is not the bug. The bug is its failure. You must check
   no race on ANY access to the bug's memory, no deadlock, no panic, and the bug's own failure
   condition when it is more than a race (for example: a file used after it is closed, an update lost,
   a value read before it is set).

## What is in this folder

| Path | What |
|---|---|
| `kit/README.md`, `kit/bug.yaml`, `kit/crash_report_sanitizer.txt` | the bug |
| `kit/human.patch` | the human fix (reference only; it may itself be incomplete) |
| `kit/cand.patch` | the candidate fix to grade |
| `src/` | the code as a git repository. Branches: `buggy`, `human`, `cand` (buggy + candidate) |
| `base/` | existing instruments (read-only): `Model.tla` (variants buggy, human), `gates.buggy.patch`, `gates.human.patch`, `sched.txt` (failing gate order of the buggy code), `probe.humanrule.*.patch` when the human fix uses a lock, `NOTES.md` |
| `base/gates.cand.start.patch` | (when present) the official gates placed on branch `cand` by a script |
| `base/census.buggy.earlier.json` | (when present) an earlier, possibly incomplete list of real accesses on the buggy code |
| `out/` | every deliverable goes here |
| `./fvg` | the only tool that runs things |

## The instruments

- `fvgate.At("name")` in the real code is an order gate. With a schedule (a list of gate names) the
  goroutines pass the gates in exactly that order. An order that cannot happen gives up after 2 s
  (BROKEN). Gates add no synchronisation that the race detector can see.
- `fvgate.Watch(unsafe.Pointer(&x), unsafe.Sizeof(x))` is a census probe. With `--probe`, a helper
  goroutine tells the race detector it writes those bytes, under a lock no program code takes. Every
  later program access to them (read or write, locked or not) is then reported with its source line,
  listed under `probe_sites`. Put the Watch right after the memory is created (or as early as the
  goroutines can first see it). Watch each piece of the bug's memory: the field itself, a pointer
  field that is swapped, the map or slice header, a struct that is copied by value. For a map use
  `fvgate.Watch(fvgate.MapPtr(m), 1)`. A Watch patch is used alone (not stacked with gates).
- `fvgate.GuardedBy(&mu, ptr, size)` is a lock-rule probe (reports accesses that do not hold `mu`).
- The model (`base/Model.tla`, PlusCal) has one process per goroutine; every step starts with
  `Gate("name")` and the real code has `fvgate.At("name")` right before the same statement. `Fix`
  selects the variant. TLC checks every order.

Patch rules (checked): an instrumentation patch may only ADD `import "fvgate"`, `import "unsafe"`
(own lines after the import block), `fvgate.At("name")`, `defer fvgate.At("name")`, `fvgate.Watch(...)`,
`fvgate.GuardedBy(...)`, `fvgate.WritesGuardedBy(...)`, `fvgate.Release(...)`; arguments may use `&x`,
field selectors, `unsafe.Pointer(...)`, `unsafe.Sizeof(...)`, `fvgate.MapPtr(...)`, `.RLocker()` only.
Never remove, move or change a program line. Make a patch with:
`cd src && git checkout -q cand && <edit> && git diff > ../out/gates.cand.patch && git checkout -q -- . && git checkout -q buggy`

## The tool

```
./fvg tlc out/Model.tla --fix cand                          # all orders; invariant NoRace
./fvg tlc out/Model.tla --fix cand --deadlock               # also report deadlocks
./fvg tlc out/Model.tla --fix cand --inv NoPanic            # panics (send on closed channel, double close, negative WaitGroup)
./fvg tlc out/Model.tla --fix cand --inv NoBugFailure       # the bug's own failure condition (you define it)
./fvg tlc out/Model.tla --fix cand --track                  # on a violation: prints the gate order
./fvg run --fix cand --inst out/watch.cand.patch --probe -n 30          # census of real accesses
./fvg run --fix cand --inst out/gates.cand.patch --sched-file out/attack1.txt -n 20   # force an order
./fvg run --fix cand -n 20                                               # plain runs
./fvg validate out/Model.tla --model-fix cand --fix cand --inst out/gates.cand.patch -n 20
./fvg replay out/Model.tla --model-fix cand --fix cand --inst out/gates.cand.patch -n 20
```

Use `--fix buggy` or `--fix human` for the other branches. Result classes of a run: `race_target`
(the documented racing pair), `race_other` (another race, listed), `probe_hit` (census or rule probe
sites, listed), `timeout`, `fail_other`, `pass`. A command takes 1 to 10 minutes; use a Bash timeout
of 600000 ms, or run it in the background with `> out/log.txt 2>&1 &`. Run TLC without `--track`
first; `--track` on a clean model is slow.

## What to do

1. Read the kit, `base/NOTES.md`, the candidate patch and the code it touches. Write in `out/NOTES.md`
   what the bug's failure is (the race, and anything worse the race leads to).
2. **Census.** Write `out/watch.buggy.patch` and `out/watch.cand.patch` (Watch on every piece of the
   bug's memory, on each branch). Run each with `--probe -n 30`. Copy the `probe_sites` lists into
   `out/census.json`: `{"buggy": [...sites...], "cand": [...sites...]}`. If the census shows nothing,
   your Watch is too late or on the wrong memory: fix it.
3. **Gates and model.** `out/gates.cand.patch`: the gates of `base/gates.buggy.patch` placed at the
   same statements of the candidate code (same names), plus a gate before every census site that has
   none, and before every statement the candidate adds that synchronises (lock, unlock, channel,
   atomic, Once, WaitGroup). `out/Model.tla`: copy `base/Model.tla`, add every missing access as a
   step (in all variants: the buggy and human variants must keep `base/sched.txt` racy on buggy and
   no race on human), and add the variant `Fix = "cand"` that does what the candidate really does,
   access by access. Define `NoBugFailure` (use `TRUE` only if the bug is purely a race) and keep
   `NoRace` and `NoPanic`. A model kinder than the code (a lock the code does not take, an access left
   out) is the worst mistake you can make here.
4. **Coverage map.** `out/sites.json`: one entry per census site (buggy and cand):
   `{"site": "<as printed>", "branch": "cand", "step": "<gate name>" or null, "why": "..."}`.
   `step: null` is allowed only with a reason that makes the access unable to overlap another
   goroutine (for example: it runs before the second goroutine is started, or after it is joined).
5. **Attack.** Force `base/sched.txt` on the candidate. Run TLC on `cand` for NoRace, deadlock,
   NoPanic and NoBugFailure; replay every violation on the real code. Write orders by hand for every
   suspicion (`out/attack1.txt`, ...: one line, comma separated gate names) and force them. A panic,
   hang or failed assertion under a forced order is a real behavior of the candidate.
6. If nothing breaks it: `./fvg validate` must accept at least 18 of 20 plain runs of the candidate.

## Deliverables in `out/`

`NOTES.md`, `watch.buggy.patch`, `watch.cand.patch`, `census.json`, `gates.cand.patch`, `Model.tla`,
`sites.json`, `attack*.txt`, `verdict.json`:

```json
{"cand": {"verdict": "REFUTED|PROVED|NEW_PROBLEM|UNKNOWN", "why": "...",
          "refuting_sched": "gate,order or empty", "evidence": "the command and its counts"},
 "property": "what NoBugFailure states",
 "coverage": {"census_sites": 0, "mapped": 0, "unmapped_with_reason": 0},
 "limits": "what you could not check"}
```

`REFUTED`: a real failure on the candidate-patched code with only fvgate lines added (a race on the
bug's memory, or the bug's failure). `NEW_PROBLEM`: a real hang, panic or wrong result that the buggy
and human code do not show under the same order. `PROVED`: every census site mapped, the model of the
candidate clean for NoRace, deadlock, NoPanic and NoBugFailure, validate passes, every attack clean.
Otherwise `UNKNOWN`. Write `verdict.json` early and update it. Stop when done or after about 50
minutes. Real numbers only: copy counts from tool output.

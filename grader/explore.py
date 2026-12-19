#!/usr/bin/env python3
"""explore.py JOBS.json OUTDIR [--par N] : E4, model-free exploration of the real code at the gates (fvfp 2026-12-14).

Each job: {"id", "bug", "fix": patch path or "buggy", "gates": gates patch path}.
1. Logged runs (3): count gate hits per run (N) with no schedule.
2. Single preemption sweep: one run per hit index 1..N (at most 150, evenly spaced): the goroutine that makes
   that hit sleeps PREEMPT_MS before going on. This is a bound-1 systematic exploration (one preemption).
3. Double preemption: 100 runs with two random hit indices (seeded by job id, so reruns are identical).
Writes OUTDIR/<id>/result.json with run counts per class. Runs on VM2 (bin/fvg pool)."""
import importlib.machinery, json, os, random, re, sys, concurrent.futures as cf
R = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
fvg = importlib.machinery.SourceFileLoader("fvg", R + "/bin/fvg").load_module()
B = json.load(open(R + "/bugs.json"))
PREEMPT_MS = int(os.environ.get("FVX_PREEMPT_MS", "20"))
MAXSINGLE = int(os.environ.get("FVX_MAXSINGLE", "150"))
NDOUBLE = int(os.environ.get("FVX_NDOUBLE", "100"))


def hits_in(out):
    ns = []
    gd = out + "/o/gate"
    if not os.path.isdir(gd):
        return ns
    for f in os.listdir(gd):
        t = open(os.path.join(gd, f), errors="replace").read()
        ns.append(len(re.findall(r"^\d+ (?:free|pass|preempt) ", t, re.M)))
    return ns


def one(job, outdir):
    jd = os.path.join(outdir, job["id"])
    os.makedirs(jd, exist_ok=True)
    rp = jd + "/result.json"
    if os.path.exists(rp):
        return json.load(open(rp))
    kit = B[job["bug"]]["base"]
    fix = None if job["fix"] == "buggy" else job["fix"]
    insts = [job["gates"]] if job.get("gates") else []
    res = {"id": job["id"], "bug": job["bug"], "fix": job["fix"], "gates": job.get("gates"), "preempt_ms": PREEMPT_MS}
    lg = fvg.do_run(kit, fix, insts, None, False, True, 3, jd + "/log", quiet=True)
    res["log_status"] = lg.get("status")
    res["log_counts"] = lg.get("counts")
    if lg.get("status") != "done":
        res["tail"] = (lg.get("tail") or "")[-1500:]
        json.dump(res, open(rp, "w"), indent=1)
        return res
    ns = hits_in(jd + "/log")
    N = max(ns) if ns else 0
    res["hits"] = ns
    if N == 0:
        res["status"] = "no_gate_hits"
        json.dump(res, open(rp, "w"), indent=1)
        return res
    if N <= MAXSINGLE:
        singles = list(range(1, N + 1))
    else:
        singles = sorted({1 + round(i * (N - 1) / (MAXSINGLE - 1)) for i in range(MAXSINGLE)})
    rnd = random.Random(job["id"])
    doubles = []
    for _ in range(NDOUBLE):
        a, b = rnd.randint(1, N), rnd.randint(1, N)
        doubles.append(f"{min(a, b)},{max(a, b)}" if a != b else str(a))
    out = {}
    for name, pl in (("single", [str(x) for x in singles]), ("double", doubles)):
        r = fvg.do_run(kit, fix, insts, None, False, True, len(pl), f"{jd}/{name}", quiet=True,
                       preempts=pl, preempt_ms=PREEMPT_MS, run_timeout=180)
        runs = r.get("runs") or []
        hit_runs = [{"preempt": pl[x["i"] - 1], "cls": x["cls"], "other": x.get("other"), "panic": x.get("panic")}
                    for x in runs if x["cls"] not in ("pass",)]
        out[name] = {"status": r.get("status"), "n": r.get("n"), "counts": r.get("counts"), "other_races": r.get("other_races"),
                     "panics": r.get("panics"), "nonpass": hit_runs[:40]}
    res.update({"status": "done", "N": N, "explore": out})
    json.dump(res, open(rp, "w"), indent=1)
    return res


def main():
    jobs = json.load(open(sys.argv[1]))
    outdir = os.path.abspath(sys.argv[2])
    par = int(sys.argv[sys.argv.index("--par") + 1]) if "--par" in sys.argv else 16
    os.makedirs(outdir, exist_ok=True)
    with cf.ThreadPoolExecutor(par) as ex:
        futs = {ex.submit(one, j, outdir): j["id"] for j in jobs}
        for f in cf.as_completed(futs):
            try:
                r = f.result()
                e = r.get("explore", {})
                print(futs[f], r.get("status"), r.get("N"), {k: v.get("counts") for k, v in e.items()}, flush=True)
            except Exception as err:
                print(futs[f], "ERROR", repr(err)[:300], flush=True)


if __name__ == "__main__":
    main()

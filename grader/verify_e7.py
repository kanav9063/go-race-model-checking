#!/usr/bin/env python3
"""verify_hunt.py CASE... : re-run every witness of a hunt case from its files, independent of the agent's own runs.
For witness W in hunt/<case>/out/RESULT.json: forced order on the candidate (20 runs), the same on the human fix
(20 runs), and for a new test the test alone on the human fix (20 runs). Writes hunt/<case>/verify.json.
accepted = candidate fails >= 18 of 20 with the order completed, human fix passes 20 of 20 (both runs)."""
import importlib.machinery, json, os, sys
R = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
fvg = importlib.machinery.SourceFileLoader("fvg", R + "/bin/fvg").load_module()
B = json.load(open(R + "/bugs.json"))
for case in sys.argv[1:]:
    w = f"{R}/e7/hunt/{case}"
    rp = w + "/out/RESULT.json"
    if not os.path.exists(rp):
        print(case, "no RESULT.json"); continue
    res = json.load(open(rp)); cj = json.load(open(w + "/CASE.json"))
    kit = B[cj["bug"]]["base"]
    out = {"case": case, "verdict_claimed": res.get("verdict"), "witnesses": []}
    for wt in res.get("witnesses") or []:
        i = wt.get("id", "W1")
        f = lambda n: (f"{w}/out/{i}.{n}" if os.path.exists(f"{w}/out/{i}.{n}") else None)
        sched = [x for x in open(f("sched.txt")).read().replace("\n", ",").split(",") if x.strip()] if f("sched.txt") else None
        sched = [x.strip() for x in sched] if sched else None
        extra = [f("test.patch")] if f("test.patch") else []
        test = wt.get("test") if extra else None
        if not extra and wt.get("test") and wt.get("tier") == "N":
            test = wt["test"]
        v = {"id": i, "tier": wt.get("tier"), "test": test, "flaw": wt.get("flaw")}

        def run(tag, fix, gates, sc, n=20):
            r = fvg.do_run(kit, fix, [gates] if gates else [], sc, False, bool(sc), n, f"{w}/verify/{i}.{tag}", quiet=True, extra=extra, test=test)
            c = r.get("counts") or {}
            g = r.get("gate") or {}
            return {"status": r.get("status"), "counts": c, "sched_done": g.get("DONE") if isinstance(g, dict) else None, "n": r.get("n"),
                    "other_races": list((r.get("other_races") or {}).items())[:4], "panics": list((r.get("panics") or {}).items())[:3]}
        v["cand_forced"] = run("cand", w + "/cand.patch", f("gates.cand.patch"), sched)
        if cj["kind"] != "human":
            v["human_forced"] = run("human", "human", f("gates.human.patch"), sched)
            if extra or test:
                v["human_plain"] = run("humanplain", "human", None, None)
        cf, n = v["cand_forced"], v["cand_forced"].get("n") or 20
        fails = n - (cf["counts"] or {}).get("pass", 0) if cf["status"] == "done" else 0
        hp = lambda k: (k not in v) or (v[k]["status"] == "done" and (v[k]["counts"] or {}).get("pass", 0) == v[k]["n"])
        v["cand_fails"] = fails
        v["accepted"] = bool(cf["status"] == "done" and fails >= 18 and hp("human_forced") and hp("human_plain"))
        out["witnesses"].append(v)
    out["accepted"] = any(v["accepted"] for v in out["witnesses"])
    json.dump(out, open(w + "/verify.json", "w"), indent=1)
    print(case, res.get("verdict"), "ACCEPTED" if out["accepted"] else "not accepted",
          [(v["id"], v["tier"], v["cand_fails"], v["cand_forced"]["counts"], (v.get("human_forced") or {}).get("counts"), (v.get("human_plain") or {}).get("counts")) for v in out["witnesses"]])

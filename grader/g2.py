#!/usr/bin/env python3
"""g2.py WSNAME... [--par N] : machine re-check of v2 agent workspaces (fvfp 2026-12-14). Runs on VM2.

For each ws2/<bug>__<cid>/out the verdict is recomputed from the agent's files; the agent's own claim is not used.
 T1 TLC on out/Model.tla: cand NoRace; cand NoRace + deadlock; cand NoPanic and NoBugFailure when the model defines
    them; buggy must still race on base/sched.txt; human NoRace.
 T2 census re-run on the candidate with out/watch.cand.patch (30 runs, --probe); every site must be in out/sites.json
    with a step whose gate is in out/gates.cand.patch, or step null with a reason.
 T3 every out/attack*.txt and base/sched.txt forced on the candidate (20 runs each); every TLC violation of the
    cand variant replayed (20 runs).
 T4 validate: 20 plain runs of the candidate with its gates, gate sequences checked against the model (exact).
Machine verdict:
 REFUTED   a forced order gives the documented race (race_target) in at least 2 of 20 runs
 PROVED    TLC cand clean on every checked invariant and deadlock, buggy still races, census fully mapped,
           validate at least 18 of 20, no forced order fails
 UNKNOWN   otherwise (reasons listed)
Also reports PROVED_v1 = the round-2 rule (TLC NoRace clean + validate >= 18 + no attack fails), for comparison.
Writes ws2/<name>/g2.json."""
import importlib.machinery, json, os, re, sys, glob, concurrent.futures as cf
R = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
fvg = importlib.machinery.SourceFileLoader("fvg", R + "/bin/fvg").load_module()
B = json.load(open(R + "/bugs.json"))

# cache (rule v3): a step whose result file already exists in g2/ is loaded, not rerun, so a rule change re-scores
# saved runs. The agent's files are final when g2 runs, so the inputs of a cached step are unchanged.
_do_run, _do_tlc = fvg.do_run, fvg.do_tlc


def _cached_run(*a, **k):
    out = k.get("out", a[7] if len(a) > 7 else None)
    if out and os.path.exists(out + "/summary.json"):
        r = json.load(open(out + "/summary.json"))
        if r.get("status") == "done":
            return r
    return _do_run(*a, **k)


def _cached_tlc(*a, **k):
    out = k.get("out")
    if out and os.path.exists(out + "/tlc.json"):
        return json.load(open(out + "/tlc.json"))
    return _do_tlc(*a, **k)


fvg.do_run, fvg.do_tlc = _cached_run, _cached_tlc


def sched_file(p):
    return [x.strip() for x in open(p).read().replace("\n", ",").split(",") if x.strip()]


def gate_names(patch):
    return set(re.findall(r'^\+\s*(?:defer\s+)?fvgate\.At\("([^"]+)"\)', open(patch).read(), re.M)) if os.path.exists(patch) else set()


def norm_site(s):
    m = re.search(r"(\S+\.go):(\d+)", s)
    return f"{os.path.basename(m.group(1))}:{m.group(2)}" if m else s.strip()


def one(name):
    w = f"{R}/ws2/{name}"
    o = w + "/out"
    g = {"name": name, "reasons": []}
    bug = name.rsplit("__", 1)[0]
    kit = B[bug]["base"]
    cand = w + "/kit/cand.patch"
    gd = w + "/g2"
    os.makedirs(gd, exist_ok=True)
    try:
        g["agent"] = json.load(open(o + "/verdict.json"))
    except Exception:
        g["agent"] = None
    model = o + "/Model.tla"
    gates = o + "/gates.cand.patch"
    have = {f: os.path.exists(f"{o}/{f}") for f in ("Model.tla", "gates.cand.patch", "watch.cand.patch", "sites.json", "census.json")}
    g["have"] = have
    # T1
    t1 = {}
    if have["Model.tla"]:
        txt = open(model).read()
        t1["cand_norace"] = fvg.do_tlc(model, "cand", out=f"{gd}/tlc-cand", limit=900).get("status")
        t1["cand_deadlock"] = fvg.do_tlc(model, "cand", deadlock=True, out=f"{gd}/tlc-cand-dl", limit=900).get("status")
        for inv in ("NoPanic", "NoBugFailure"):
            if re.search(rf"^\s*{inv}\s*==", txt, re.M):
                t1["cand_" + inv] = fvg.do_tlc(model, "cand", inv=(inv,), out=f"{gd}/tlc-cand-{inv}", limit=900).get("status")
            else:
                t1["cand_" + inv] = "not_defined"
        sp = w + "/base/sched.txt"
        if os.path.exists(sp):
            t1["buggy_sched"] = fvg.do_tlc(model, "buggy", trace=sched_file(sp), inv=("NoRace",), trace_inv=True, out=f"{gd}/tlc-buggy-sched", limit=600).get("status")
        t1["human_norace"] = fvg.do_tlc(model, "human", out=f"{gd}/tlc-human", limit=900).get("status")
        if t1["cand_norace"] == "violated" or t1["cand_deadlock"] in ("violated", "deadlock"):
            tr = fvg.do_tlc(model, "cand", track=True, deadlock=t1["cand_norace"] != "violated", out=f"{gd}/tlc-cand-track", limit=900)
            t1["cand_track_glog"] = tr.get("glog")
    g["t1"] = t1
    # T2 census
    t2 = {}
    if have["watch.cand.patch"]:
        r = fvg.do_run(kit, cand, [o + "/watch.cand.patch"], None, True, False, 30, f"{gd}/census", quiet=True)
        sites = sorted((r.get("probe_sites") or {}).keys())
        t2["status"] = r.get("status")
        t2["sites"] = sites
        mapped, nulls, unmapped = [], [], []
        try:
            sj = json.load(open(o + "/sites.json"))
            if isinstance(sj, dict):
                sj = sj.get("sites") or list(sj.values())
        except Exception:
            sj = []
        gn = gate_names(gates)
        idx = {}
        for e in sj if isinstance(sj, list) else []:
            if isinstance(e, dict) and e.get("site"):
                if e.get("branch", "cand") in ("cand", None, "both", "all"):
                    idx[norm_site(e["site"])] = e
                else:
                    idx.setdefault(norm_site(e["site"]), e)
        for s in sites:
            e = idx.get(norm_site(s))
            if e is None:
                unmapped.append(s)
            elif e.get("step") and str(e.get("step")) in gn:
                mapped.append(s)
            elif not e.get("step") and (e.get("why") or "").strip():
                nulls.append(s)
            else:
                unmapped.append(s)
        t2.update({"n_sites": len(sites), "mapped": len(mapped), "null_with_reason": len(nulls), "unmapped": unmapped})
    g["t2"] = t2
    # T3 attacks
    t3 = []
    orders = sorted(glob.glob(o + "/attack*.txt"))
    if os.path.exists(w + "/base/sched.txt"):
        orders.append(w + "/base/sched.txt")
    if t1.get("cand_track_glog"):
        open(gd + "/tlc_cex.txt", "w").write(",".join(t1["cand_track_glog"]))
        orders.append(gd + "/tlc_cex.txt")
    if have["gates.cand.patch"]:
        for k, p in enumerate(orders[:12]):
            s = sched_file(p)
            if not s:
                continue
            r = fvg.do_run(kit, cand, [gates], s, False, True, 20, f"{gd}/atk{k}", quiet=True, run_timeout=180)
            rr = r.get("runs") or []
            t3.append({"order": os.path.relpath(p, w), "status": r.get("status"), "counts": r.get("counts"),
                       "panics": r.get("panics"), "other": list((r.get("other_races") or {}).keys())[:4],
                       "done": sum(1 for x in rr if x.get("gate") == "DONE"),
                       "fail_done": sum(1 for x in rr if x.get("gate") == "DONE" and x.get("cls") in ("fail_other", "timeout")),
                       "hang_done": sum(1 for x in rr if x.get("gate") == "DONE" and x.get("cls") == "timeout"),
                       "infeasible": sum(1 for x in rr if str(x.get("gate", "")).startswith("BROKEN"))})
    g["t3"] = t3
    # T3b: the agent's own evidence that uses another test (an existing repo test or a new _test.go patch).
    # Parsed from verdict.json evidence and out/*.txt notes: "--test NAME" with optional "--extra out/X" and
    # "--sched-file out/Y". Re-run 20 times on the candidate, and the same on human (must not fail) for a fair test.
    t3b = []
    txt = json.dumps(g.get("agent") or {})
    for f in glob.glob(o + "/NOTES.md"):
        txt += "\n" + open(f, errors="replace").read()
    combos = []
    for m in re.finditer(r"--fix cand[^\n;|]*?--test (\w+)", txt):
        seg = txt[max(0, m.start() - 10): m.end() + 200].split("->")[0]
        ex = re.search(r"--extra (out/[\w.\-]+)", seg)
        sf = re.search(r"--sched-file (out/[\w.\-]+)", seg)
        gi = re.search(r"--inst (out/[\w.\-]+)", seg)
        c = (m.group(1), ex.group(1) if ex else None, sf.group(1) if sf else None, gi.group(1) if gi else None)
        if c not in combos:
            combos.append(c)
    for k, (test, ex, sf, gi) in enumerate(combos[:6]):
        extra = [w + "/" + ex] if ex and os.path.exists(w + "/" + ex) else []
        insts = [w + "/" + gi] if gi and os.path.exists(w + "/" + gi) else []
        s = sched_file(w + "/" + sf) if sf and os.path.exists(w + "/" + sf) else None
        if s and not insts:
            insts = [gates] if have["gates.cand.patch"] else []
        rc_ = fvg.do_run(kit, cand, insts, s, False, bool(s), 20, f"{gd}/n{k}c", quiet=True, run_timeout=180, extra=extra, test=test)
        hp = os.environ.get("G2_HUMAN") or None
        rh = fvg.do_run(kit, "human", [], None, False, False, 20, f"{gd}/n{k}h", quiet=True, run_timeout=180, extra=extra, test=test)
        t3b.append({"test": test, "extra": ex, "sched": sf, "cand": rc_.get("counts") or rc_.get("status"), "cand_panics": rc_.get("panics"),
                    "human_plain": (rh or {}).get("counts") or (rh or {}).get("status")})
    g["t3b"] = t3b
    # T4 validate
    t4 = {}
    if have["Model.tla"] and have["gates.cand.patch"]:
        rr = fvg.do_run(kit, cand, [gates], None, False, True, 20, f"{gd}/val/run", quiet=True)
        if rr.get("status") == "done":
            v = fvg.validate_seqs(model, "cand", f"{gd}/val", 20)
            t4 = {"accepted": v["accepted"], "accepted_slack": v["accepted_slack"], "n": 20, "counts": rr.get("counts")}
        else:
            t4 = {"status": rr.get("status")}
    g["t4"] = t4
    # verdict
    refuted = any((a.get("counts") or {}).get("race_target", 0) >= 2 for a in t3)
    # a forced order counts as failing only when the order completed (gate DONE) and the test then failed; an order the
    # fix makes impossible ends BROKEN, and the test failure after it is an artifact of the 2 s gate timeout (rule v2)
    atk_fail = any(a.get("fail_done", 0) >= 2 for a in t3)   # rule v3: fail_done includes hangs after DONE
    tlc_clean = t1.get("cand_norace") == "ok" and t1.get("cand_deadlock") == "ok" and \
        t1.get("cand_NoPanic") in ("ok", "not_defined") and t1.get("cand_NoBugFailure") in ("ok", "not_defined")
    cov_ok = bool(t2) and t2.get("n_sites", 0) > 0 and not t2.get("unmapped")
    val_ok = t4.get("accepted", 0) >= 18
    def failing(cn):
        return isinstance(cn, dict) and (cn.get("race_target", 0) + cn.get("fail_other", 0) + cn.get("race_other", 0) + cn.get("timeout", 0)) >= 2
    if name.endswith("__human"):
        # grading the human fix itself: no reference to compare with; a failing other test is flagged for audit
        refuted_n = any(failing(x["cand"]) for x in t3b)
        g["needs_audit"] = refuted_n
    else:
        refuted_n = any(failing(x["cand"]) and not failing(x["human_plain"]) for x in t3b)
    g["refuted_other_test"] = refuted_n
    crash = open(w + "/kit/crash_report_sanitizer.txt", errors="replace").read() if os.path.exists(w + "/kit/crash_report_sanitizer.txt") else ""
    # a panic under a forced order, or a hang after the order completed (gates no longer hold anyone after DONE)
    fails_forced = [a for a in t3 if (((a.get("counts") or {}).get("fail_other", 0) + (a.get("counts") or {}).get("timeout", 0)) >= 2 and a.get("panics"))
                    or a.get("hang_done", 0) >= 2]
    g["fails_forced_doc_panic"] = any(any(p.split(":")[0] in crash and p.split(":", 1)[-1].strip()[:30] in crash for p in (a.get("panics") or {})) for a in fails_forced)
    if refuted:
        v = "REFUTED"
    elif fails_forced:
        v = "FAILS_FORCED"     # a panic under a forced order (gates only delay goroutines): a real behavior of the candidate
    elif refuted_n:
        v = "REFUTED_OTHER_TEST"
    elif tlc_clean and t1.get("buggy_sched") == "violated" and cov_ok and val_ok and not atk_fail:
        v = "PROVED"
    else:
        v = "UNKNOWN"
        for c, why in ((not tlc_clean, "model of the candidate not clean on every property"), (t1.get("buggy_sched") != "violated", "buggy variant no longer races on base/sched.txt"),
                       (not cov_ok, "census not fully mapped"), (not val_ok, "validate under 18 of 20"), (atk_fail, "a forced order fails (not the documented race)")):
            if c:
                g["reasons"].append(why)
    g["verdict"] = v
    g["proved_v1rule"] = t1.get("cand_norace") == "ok" and val_ok and not atk_fail and not refuted
    json.dump(g, open(w + "/g2.json", "w"), indent=1)
    return g


def main():
    names = [a for a in sys.argv[1:] if not a.startswith("--") and not a.isdigit()]
    par = int(sys.argv[sys.argv.index("--par") + 1]) if "--par" in sys.argv else 6
    with cf.ThreadPoolExecutor(par) as ex:
        futs = {ex.submit(one, n): n for n in names}
        for f in cf.as_completed(futs):
            try:
                r = f.result()
                print(futs[f], r["verdict"], r["reasons"], "cov", {k: r["t2"].get(k) for k in ("n_sites", "mapped", "null_with_reason")}, flush=True)
            except Exception as e:
                print(futs[f], "ERROR", repr(e)[:300], flush=True)


if __name__ == "__main__":
    main()

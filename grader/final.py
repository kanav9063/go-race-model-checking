#!/usr/bin/env python3
"""final.py : the comparison table for the artifact. Every arm maps each fix to CERT (says fixed), REF (says not
fixed, with a failing run) or UNK. Truth from truth.json and the round-2 author labels (fixed before results).
Writes results/final.json and results/final.md."""
import json, os, glob, collections
R = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
R2 = "/path/to/runs/fv-grader-20261202"
R3 = "/path/to/runs/fv-grader-r3-20261204"
d2 = json.load(open(R2 + "/results/data.json"))
truth = json.load(open(R + "/truth.json"))
cands = {(c["bug"], c["cid"]): c for c in d2["cands"]}
blind = {r["fix"]: r for r in json.load(open(R3 + "/results/final_table.json"))["blind"]}


def human_hunt(bug):
    for p in glob.glob(f"{R3}/hunt/human-*/out/RESULT.json"):
        case = p.split("/hunt/")[1].split("/")[0][len("human-"):]
        if bug.replace("__", "-").replace("allegro-", "").replace("nats-io-", "").replace("hashicorp-", "").startswith(case) or case in bug:
            r = json.load(open(p))
            return "REF" if r.get("verdict") == "flaw_proved" else "UNK"
    return None


def judges(name, root=R):
    out = {}
    for p in glob.glob(f"{root}/judge/out/{name}__J*.result.json"):
        r = json.load(open(p))
        m = r["id"].split("__J")[1]
        if m == "fable":
            continue
        out[m] = (r.get("structured") or {}).get("validity") or ("ERROR" if r.get("status") != "ok" else None)
    return out


def g2v(name, root=R):
    p = f"{root}/ws2/{name}/g2.json"
    return json.load(open(p)) if os.path.exists(p) else None


def cls_v2(v, g=None):
    """certificate rule: the machine re-check says PROVED and the agent's own claim is PROVED (an agent that claims a
    failure the machine could not replay blocks the certificate)."""
    if v is None:
        return None
    c = {"PROVED": "CERT", "REFUTED": "REF", "FAILS_FORCED": "REF", "REFUTED_OTHER_TEST": "REF"}.get(v, "UNK")
    if c == "CERT" and g is not None:
        a = ((g.get("agent") or {}).get("cand") or {}).get("verdict") if isinstance(g.get("agent"), dict) else None
        if a != "PROVED":
            c = "UNK"
    return c


def e4cls(name):
    p = f"{R}/e4/a/{name}/result.json"
    if not os.path.exists(p):
        return None
    r = json.load(open(p))
    if r.get("status") != "done":
        return None
    tgt = sum((v.get("counts") or {}).get("race_target", 0) for v in r["explore"].values())
    return "REF" if tgt > 0 else "UNK"


rows = []
for name in json.load(open(R + "/ws2_names.json")):
    bug, cid = name.rsplit("__", 1)
    row = {"name": name, "bug": bug, "cid": cid}
    if cid == "human":
        row["kind"] = "human"
        row["truth"] = "wrong" if bug in truth["human_wrong"] else ("arguable" if bug in truth["human_arguable"] else "correct")
        row["armA"] = row["v1"] = None
        row["hunt"] = None   # the round-3 hunt is the source of the human-fix truth labels, so it is not scored here
    else:
        c = cands[(bug, cid)]
        row["kind"], row["truth"] = "zoo", c["label"]
        t0, t1 = c.get("tier0"), c.get("tier1")
        row["armA"] = None if t0 is None else ("REF" if t0 in ("REFUTED", "NEW_PROBLEM") else "UNK")
        row["v1"] = None if t1 is None else ("CERT" if t1 == "PROVED" else "REF" if t1 in ("REFUTED", "NEW_PROBLEM") else "UNK")
        b = blind.get(f"{bug}/{cid}")
        row["hunt"] = None if b is None else ("REF" if b.get("hunt_same_or_reg") else "UNK")
    g = g2v(name)
    row["v2_raw"] = g and g["verdict"]
    row["v2m"] = cls_v2(row["v2_raw"])          # machine verdict alone
    row["v2"] = cls_v2(row["v2_raw"], g)
    row["judges"] = judges(name)
    jv = list(row["judges"].values())
    # v2 + judges: a certificate stands only if every judge that read the trace says VALID (D20)
    row["v2j"] = row["v2"]
    if row["v2"] == "CERT" and (len(jv) < 2 or any(x != "VALID" for x in jv)):
        row["v2j"] = "UNK"
    if row["v2"] == "REF" and any(x == "INVALID" for x in jv):
        row["v2j"] = "UNK"
    m2 = g2v(name, R + "/m2")
    row["m2"] = cls_v2(m2 and m2["verdict"], m2)
    row["m2_raw"] = m2 and m2["verdict"]
    row["e4"] = e4cls(name)
    # two independent modelers: any refutation wins; a certificate needs both (each with its own judges where judged)
    if row["v2"] and row["m2"]:
        row["two"] = "REF" if "REF" in (row["v2"], row["m2"]) else ("CERT" if row["v2j"] == "CERT" and row["m2"] == "CERT" else "UNK")
    else:
        row["two"] = None
    # E7: a hunt for new tests on every v2 certificate (e7/hunt/<name>/verify.json, machine replayed).
    # e7  = v2j, but a certificate with an accepted witness becomes REF. For an agent fix the witness must pass on
    #       the human fix (else the patch is no worse than the human fix and the certificate stays).
    vp = f"{R}/e7/hunt/{name}/verify.json"
    rp = f"{R}/e7/hunt/{name}/out/RESULT.json"
    row["e7_done"] = os.path.exists(rp)
    row["e7_witness"] = bool(os.path.exists(vp) and json.load(open(vp)).get("accepted"))
    row["e7_human_also"] = bool(row["e7_witness"] and any(w.get("human_also_fails") for w in (json.load(open(rp)).get("witnesses") or [])))
    row["e7"] = row["v2j"]
    # for a human fix the witness itself is the refutation (the same rule that made round 3's human-fix labels)
    if row["e7_witness"] and (name.endswith("__human") or not row["e7_human_also"]):   # any real failing run refutes
        row["e7"] = "REF"
    # v2 + hunt: the hunt's refutation overrides a certificate (pipeline proposal)
    row["v2h"] = "REF" if row["hunt"] == "REF" else row["v2"]
    rows.append(row)

ARMS = [("armA", "A. Buggy-model orders forced on the patch (round 2)"), ("v1", "v1 per-patch model (round 2)"),
        ("v2m", "v2 machine re-check alone"),
        ("e4", "E4. Real-code exploration, no model"), ("v2", "v2 per-patch model + machine re-check (this run)"),
        ("v2j", "v2 + two trace judges (certificate needs both VALID)"), ("m2", "v2, second independent modeler"), ("two", "Two modelers combined (refute if either; certify if both)"),
        ("e7", "v2 + judges + hunt on each certificate (E7; witness must pass on the human fix)"),
        ("hunt", "Round-3 hunt, same bug or regression (zoo fixes in its blind set)")]


def stats(arm, pop):
    rs = [r for r in pop if r.get(arm) is not None and r["truth"] in ("correct", "wrong")]
    cw = collections.Counter((r["truth"], r[arm]) for r in rs)
    cert = cw[("correct", "CERT")] + cw[("wrong", "CERT")]
    return {"n": len(rs), "n_correct": sum(1 for r in rs if r["truth"] == "correct"), "n_wrong": sum(1 for r in rs if r["truth"] == "wrong"),
            "cert_total": cert, "cert_wrong": cw[("wrong", "CERT")], "cert_correct": cw[("correct", "CERT")],
            "ref_wrong": cw[("wrong", "REF")], "ref_correct": cw[("correct", "REF")]}


out = {"rows": rows, "arms": {}}
lines = ["| Arm | Fixes | Certified (wrong among them) | Correct fixes certified | Wrong fixes refuted | Correct fixes refuted |", "|---|---|---|---|---|---|"]
for arm, label in ARMS:
    s = stats(arm, rows)
    out["arms"][arm] = s
    if s["n"] == 0:
        continue
    lines.append(f"| {label} | {s['n']} | {s['cert_total']} ({s['cert_wrong']}) | {s['cert_correct']} of {s['n_correct']} | "
                 f"{s['ref_wrong']} of {s['n_wrong']} | {s['ref_correct']} of {s['n_correct']} |")
# agreement between the two modelers
both = [r for r in rows if r["v2"] and r["m2"]]
agree = sum(1 for r in both if r["v2"] == r["m2"])
out["agreement"] = {"n": len(both), "same_class": agree, "pairs": collections.Counter(f"{r['v2']}/{r['m2']}" for r in both)}
out["false_cert"] = {arm: [r["name"] for r in rows if r.get(arm) == "CERT" and r["truth"] == "wrong"] for arm, _ in ARMS}
out["false_ref"] = {arm: [r["name"] for r in rows if r.get(arm) == "REF" and r["truth"] == "correct"] for arm, _ in ARMS}
json.dump(out, open(R + "/results/final.json", "w"), indent=1, default=str)
open(R + "/results/final.md", "w").write("\n".join(lines) + "\n")
print("\n".join(lines))
print("agreement", out["agreement"])
print("false CERT", {k: v for k, v in out["false_cert"].items() if v})
print("false REF", {k: v for k, v in out["false_ref"].items() if v})

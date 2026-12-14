#!/usr/bin/env python3
"""Contract-gate receipts for MSGR-32.14-IOS (the linked iPad imports the phone's history): CONSUMER of one more contract.

Usage: python3 scripts/linked_history_contract_receipts.py --kit <gantry checkout> --instance <MSGR board dir>

contracts/msgr-32-4-ios.yaml (the blackboard record MSGR-32.4-IOS is registered under; MSGR-32.13-IOS authored its first
entry, MSGR-32.14-IOS appends the second)
  exposes   nothing
  dependsOn msgr-linked-initial-state-v1 (MSGR-7.4-IOS; gated by scripts/linked_state_contract_receipts.py)
            msgr-linked-history-transfer-v1 (MSGR-7.6-IOS; gated HERE)

The same shape as scripts/linked_state_contract_receipts.py, whose helpers it reuses. Everything runs the kit's own
contract_gate.py on ISOLATED copies of the instance (never the live store or journal), with this round's candidate
consumer proposal added:
  1. pair resolution through the lane's own reader: the name's one producer asserted, the candidate among its consumers
     (MSGR-12.8-DESKTOP's expectation is gated in the same run);
  2. a no-op run (the candidate gated as a producer: it exposes nothing), recorded and NOT counted as evidence;
  3. the compatible pair: MSGR-7.6-IOS's STORED record gated unchanged against the candidate;
  4. deliberate breaks (MUTATIONS) on the producer and the consumer side — wire-name mismatches, a dropped field,
     nullable / optional / enum boundaries and an unverifiable assertion — each with its expected exit (1 = breaking and
     MSGR-32.4-IOS named; 2 = could not run, never a pass);
  5. contract_gate.py on the candidate with --worktree (it exposes nothing, so exit 0 checks nothing: recorded);
  6. a `--publish` of the candidate on a separate isolated copy, read back, then the producer re-gated against it.
The candidate must carry all three dependsOn names (MSGR-32.4-IOS appended the account-state one), and only this
script's entry must equal the store record verbatim.
Writes docs/evidence/msgr-32-14-ios/contract-receipts.json (host paths scrubbed), pinned by
Tests/MsgrProtocolTests/LinkedHistoryContractReceiptsTests.swift. Exit 0 only when every scenario passed.
"""
import json
import os
import shutil
import sys
import tempfile
from pathlib import Path

import yaml

sys.path.insert(0, str(Path(__file__).resolve().parent))
import linked_state_contract_receipts as base  # noqa: E402 - the helpers this script shares

TICKET = "MSGR-32.4-IOS"
AUTHOR = "MSGR-32.14-IOS"
CANDIDATE = "contracts/msgr-32-4-ios.yaml"
RECEIPTS = "docs/evidence/msgr-32-14-ios/contract-receipts.json"
SCRIPT = "scripts/linked_history_contract_receipts.py"
ENGINE_FILES = base.ENGINE_FILES
STATE = "msgr-linked-history-transfer-v1"
EARLIER = base.STATE  # msgr-linked-initial-state-v1: MSGR-32.13-IOS's entry
ACCOUNT_STATE = "msgr-linked-account-state-v1"  # MSGR-32.4-IOS's entry in the same record
PRODUCER = "MSGR-7.6-IOS"
NAMES = [STATE]

sha256, run, dump, mutate, slug_of, isolate, resolve = (
    base.sha256, base.run, base.dump, base.mutate, base.slug_of, base.isolate, base.resolve)

# side: "producer" mutates the stored MSGR-7.6-IOS record; "candidate-depends" mutates this round's dependsOn.
MUTATIONS = [
    ("wire-name mismatch, consumer side (candidate reads archiveKey as archive_key)", "candidate-depends", 1,
     ("set", STATE, "archiveKey", "name", "archive_key")),
    ("wire-name mismatch, consumer side (candidate reads indexDigest as index_digest)", "candidate-depends", 1,
     ("set", STATE, "indexDigest", "name", "index_digest")),
    ("wire-name mismatch, consumer side (candidate reads deviceId as device_id)", "candidate-depends", 1,
     ("set", STATE, "deviceId", "name", "device_id")),
    ("optional boundary, consumer side (candidate requires archiveId, which Start fresh omits)",
     "candidate-depends", 1, ("set", STATE, "archiveId", "optional", False)),
    ("wire-name mismatch, producer side (linkCode serialized as link_code)", "producer", 1,
     ("set", STATE, "linkCode", "name", "link_code")),
    ("required-field removal, producer side (the decision drops aci)", "producer", 1, ("drop-field", STATE, "aci")),
    ("nullable boundary, producer side (expiresAt may be null)", "producer", 1,
     ("set", STATE, "expiresAt", "nullable", True)),
    ("enum boundary, producer side (decision gains a value the consumer cannot act on)", "producer", 1,
     ("set", STATE, "decision", "enum", ["transfer", "startFresh", "cancel"])),
    ("unverifiable assertion (the producer publishes no wire entry for archiveKey): could not run, exit 2, never a pass",
     "producer", 2, ("del-wire", STATE, "archiveKey")),
]


def main():  # noqa: C901 - one linear receipt run, kept in the 32-13 script's shape
    args = sys.argv[1:]

    def arg(flag):
        return args[args.index(flag) + 1] if flag in args and args.index(flag) + 1 < len(args) else None

    if not arg("--kit") or not arg("--instance"):
        print(__doc__.split("\n\n")[1], file=sys.stderr)
        return 2
    kit, instance = Path(arg("--kit")).resolve(), Path(arg("--instance")).resolve()
    root = Path(__file__).resolve().parent.parent
    engine = kit / ".claude/skills/run-ticket-lane/engine"
    gate = engine / "contract_gate.py"
    cand_text = (root / CANDIDATE).read_text(encoding="utf-8")
    cand = yaml.safe_load(cand_text)
    store = []
    for p in sorted((instance / "contracts").glob("*.yaml")):
        rec = yaml.safe_load(p.read_text(encoding="utf-8")) or {}
        store.append({"file": f"contracts/{p.name}", "key": rec.get("key"), "sha256": sha256(p.read_bytes())})
    if any(r["key"] == TICKET for r in store):
        raise SystemExit(f"{TICKET} already has a published record: label it registered-store, not candidate")
    prod_rel = f"contracts/{slug_of(PRODUCER)}.yaml"
    prod_text = (instance / prod_rel).read_text(encoding="utf-8")
    prod = yaml.safe_load(prod_text)
    depends = sorted(d["name"] for d in cand.get("dependsOn") or [])
    # MSGR-32.4-IOS appended msgr-linked-account-state-v1 (gated by scripts/linked_account_state_contract_receipts.py).
    if depends != sorted([EARLIER, STATE, ACCOUNT_STATE]) or cand.get("exposes"):
        raise SystemExit("the candidate must depend on exactly the initial-state, history and account-state names "
                         "and expose nothing")
    if any(not isinstance(d, dict) or not isinstance(d.get("requires"), dict) for d in cand["dependsOn"]):
        raise SystemExit("every dependsOn item must be a {name, requires} map, never a bare ticket key")
    published = next(e for e in prod["exposes"] if e["name"] == STATE)["spec"]
    taken = next(d for d in cand["dependsOn"] if d["name"] == STATE)["requires"]
    if taken["fields"] != published["fields"] or taken["wire"] != published["wire"]:
        raise SystemExit("the candidate's dependsOn entry is not the STORE record's fields and wire, verbatim")
    rc, head, _ = run(["git", "-C", str(root), "rev-parse", "HEAD"])
    tmp_parent = root / ".build"
    tmp_parent.mkdir(exist_ok=True)
    tmp = Path(tempfile.mkdtemp(prefix="contract-receipts-32-14-", dir=str(tmp_parent))).resolve()

    def scrub(text):
        for path, label in ((str(tmp), "<isolated>"), (str(root), "<worktree>"), (str(kit), "<gantry>"),
                            (str(instance), "<instance>")):
            text = text.replace(path, label)
        return text

    def gate_run(inst, key, worktree=None, extra=()):
        argv = [sys.executable, str(gate), str(inst), key] + (["--worktree", str(worktree)] if worktree else [])
        code, out, err = run(argv + list(extra))
        try:
            verdict = json.loads(scrub(out))
        except ValueError:
            verdict = None
        return {"exit": code, "verdict": verdict, "stderr": scrub(err)[-2000:]}

    def proposal_dir(label, key, text):
        wt = tmp / "proposals" / label
        (wt / "contracts").mkdir(parents=True, exist_ok=True)
        (wt / "contracts" / f"{slug_of(key)}.yaml").write_text(text, encoding="utf-8")
        return wt

    def row(key, ctext):
        if key == TICKET:
            return {"key": key, "coverage": "implemented-candidate-proposal", "record": CANDIDATE,
                    "sha256": sha256(ctext)}
        st = next((r for r in store if r["key"] == key), None)
        return {"key": key, "coverage": "registered-store", "record": st and st["file"], "sha256": st and st["sha256"]}

    def coverage(resolved, ctext):
        return {n: [row(k, ctext) for k in resolved["names"][n]["consumers"]] for n in NAMES}

    def checked_all(v):
        details = (v or {}).get("details") or []
        return all(any(c.get("name") == n for c in (v or {}).get("contracts") or []) for n in NAMES) \
            and not any(d.startswith(f"{n}: no consumers") for n in NAMES for d in details)

    def judged(r, want):
        v = r["verdict"] or {}
        if want == 1:
            ok = r["exit"] == 1 and v.get("breaking") is True and TICKET in (v.get("breaking_consumers") or [])
        elif want == 2:
            ok = (r["exit"] == 2 and v.get("error") is True and v.get("breaking") is False
                  and any("could not run" in d and TICKET in d for d in v.get("details") or []))
        else:
            ok = r["exit"] == 0 and v.get("breaking") is False and v.get("error") is False
        return ok and checked_all(v)

    producer_row = {"key": PRODUCER, "coverage": "registered-store", "record": prod_rel, "sha256": sha256(prod_text)}
    scenarios = []
    try:
        iso = tmp / "instance"
        isolate(instance, iso, {TICKET: cand_text})
        resolved = resolve(engine, iso, NAMES, stories=[TICKET, PRODUCER])
        for n in NAMES:
            got = resolved["names"][n]
            if TICKET not in got["consumers"] or PRODUCER not in got["producers"]:
                raise SystemExit(f"{n}: producers {got['producers']} consumers {got['consumers']}, "
                                 f"expected producer {PRODUCER} consumed by {TICKET}")

        # 1. the candidate gated as a producer: it exposes nothing, so a zero exit proves nothing
        r = gate_run(iso, TICKET, proposal_dir("bare", TICKET, cand_text))
        scenarios.append({"scenario": "no-op: the candidate gated as a producer (it exposes no contract)",
                          "expectedExit": 0, "countsAsEvidence": False,
                          "note": f"{TICKET} exposes no handoff; a zero exit with no contract checked is not "
                                  "evidence of compatibility and is rejected as a no-op", **r,
                          "pass": r["exit"] == 0 and not ((r["verdict"] or {}).get("contracts") or [])})

        # 2. the compatible pair: the stored producer record, unchanged, against the candidate
        r = gate_run(iso, PRODUCER, proposal_dir("stored", PRODUCER, prod_text))
        scenarios.append({"scenario": f"compatible: stored {PRODUCER} record vs the implemented candidate",
                          "expectedExit": 0, "countsAsEvidence": True, "role": "consumer",
                          "producer": producer_row, "consumers": coverage(resolved, cand_text), **r,
                          "pass": judged(r, 0)})

        # 3. deliberate breaks, each against its own isolated store where the consumer record changes
        for i, (title, side, want, op) in enumerate(MUTATIONS):
            if side == "producer":
                mutant = ptext = dump(mutate(prod, side, op))
                inst, ctext, src = iso, cand_text, "mutant-of-stored-record"
            else:
                mutant = dump(mutate(cand, side, op))
                inst = tmp / f"instance-mutant-{i}"
                isolate(instance, inst, {TICKET: mutant})
                ptext, ctext, src = prod_text, mutant, "registered-store"
            r = gate_run(inst, PRODUCER, proposal_dir(f"mutant-{i}", PRODUCER, ptext))
            scenarios.append({"scenario": title, "expectedExit": want, "countsAsEvidence": True,
                              "expectedConsumer": TICKET,
                              "producer": {**producer_row, "coverage": src, "sha256": sha256(ptext)},
                              "mutated": {"side": side, "op": list(op), "sha256": sha256(mutant)},
                              "consumers": coverage(resolved, ctext), **r, "pass": judged(r, want)})

        # 4. the candidate's own gate run with --worktree (exit 0; it exposes nothing, so it checks nothing)
        r = gate_run(iso, TICKET, root)
        scenarios.append({"scenario": f"contract_gate.py {TICKET} --worktree <worktree> (the lane's own call)",
                          "expectedExit": 0, "countsAsEvidence": False,
                          "note": "a consumer-only record is checked when its producer is gated (scenario 2)", **r,
                          "pass": r["exit"] == 0 and (r["verdict"] or {}).get("breaking") is False})

        # 5. publish rehearsal on a second isolated copy, read back, re-gate the producer against the store
        pub = tmp / "instance-publish"
        isolate(instance, pub, {})
        r = gate_run(pub, TICKET, root, ["--publish"])
        stored = pub / CANDIDATE
        stored_text = stored.read_text(encoding="utf-8") if stored.exists() else None
        back = resolve(engine, pub, NAMES, read_back=TICKET)
        untouched = all((pub / s["file"]).exists() and sha256((pub / s["file"]).read_bytes()) == s["sha256"]
                        for s in store)
        scenarios.append({
            "scenario": "contract_gate.py --publish of the candidate on an isolated copy of the store, read back",
            "expectedExit": 0, "countsAsEvidence": True, "producer": row(TICKET, cand_text), **r,
            "readBack": {"record": CANDIDATE, "sha256": sha256(stored_text) if stored_text is not None else None,
                         "recordEqualsCandidate": back.get("record") == cand,
                         "consumerOf": {n: back["names"][n]["consumers"] for n in NAMES},
                         "otherRecordsUnchanged": untouched},
            "pass": r["exit"] == 0 and (r["verdict"] or {}).get("published") is True and stored_text is not None
            and back.get("record") == cand and untouched and all(TICKET in back["names"][n]["consumers"] for n in NAMES)})
        g = gate_run(pub, PRODUCER, proposal_dir("republish", PRODUCER, prod_text))
        scenarios.append({
            "scenario": f"stored {PRODUCER} record vs the PUBLISHED {TICKET} record (read back from the store)",
            "expectedExit": 0, "countsAsEvidence": True, "producer": producer_row,
            "consumers": {n: [{**row(TICKET, stored_text or ""), "coverage": "registered-store (rehearsal publish)"}
                              if k == TICKET else row(k, "") for k in back["names"][n]["consumers"]] for n in NAMES},
            **g, "pass": judged(g, 0)})
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    receipts = {
        "ticket": TICKET,
        "author": AUTHOR,
        "role": "consumer of 2 contracts (this receipt gates msgr-linked-history-transfer-v1); exposes none",
        "baseRevision": head.strip() if rc == 0 else None,
        "generatedBy": SCRIPT,
        "generator": {"record": SCRIPT, "sha256": sha256((root / SCRIPT).read_bytes())},
        "command": "python3 <gantry>/.claude/skills/run-ticket-lane/engine/contract_gate.py <isolated>/instance "
                   "<producer> --worktree <proposal dir>; publish: <isolated>/instance-publish "
                   f"{TICKET} --worktree <worktree> --publish",
        "engine": [{"file": f, "sha256": sha256((engine / f).read_bytes())} for f in ENGINE_FILES],
        "candidate": {"key": TICKET, "coverage": "implemented-candidate-proposal", "record": CANDIDATE,
                      "sha256": sha256(cand_text), "inStories": resolved["inStories"].get(TICKET),
                      "dependsOn": cand["dependsOn"]},
        "assignedContracts": [{"name": n, "producer": PRODUCER, "consumer": TICKET,
                               "consumerCoverage": "implemented-candidate-proposal"} for n in NAMES],
        "producerRecords": [producer_row],
        "checkerNote": "the record is type: mock, so contract_checkers.CHECKERS['mock'] (field / wire facts) is the "
                       "registered checker that gates this consumer; the decision's binding, the digest-before-decrypt "
                       "order and the expiry rule are pinned by HistoryImporter*Tests against "
                       "contracts/schemas/linked-history-transfer-v1.json",
        "isolatedStore": {"publishedRecords": store, "added": [{"record": CANDIDATE, "as": CANDIDATE}]},
        "resolved": resolved["names"],
        "scenarios": scenarios,
        "allPass": all(s["pass"] for s in scenarios),
    }
    out = root / RECEIPTS
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(receipts, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    for s in scenarios:
        print(f"{'ok' if s['pass'] else 'FAIL'} - {s['scenario']}: exit {s['exit']} (want {s['expectedExit']})")
    return 0 if receipts["allPass"] else 1


if __name__ == "__main__":
    os.environ.setdefault("PYTHONDONTWRITEBYTECODE", "1")
    sys.exit(main())

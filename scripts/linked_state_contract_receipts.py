#!/usr/bin/env python3
"""Contract-gate receipts for MSGR-32.13-IOS (the linked iPad imports the phone's initial state): CONSUMER of one contract.

Usage: python3 scripts/linked_state_contract_receipts.py --kit <gantry checkout> --instance <MSGR board dir>

contracts/msgr-32-4-ios.yaml (the blackboard record MSGR-32.4-IOS is registered under; authored by MSGR-32.13-IOS)
  exposes   nothing
  dependsOn msgr-linked-initial-state-v1 (MSGR-7.4-IOS); MSGR-32.14-IOS appended msgr-linked-history-transfer-v1, which
            scripts/linked_history_contract_receipts.py gates (this script checks only its own entry)

Modelled on scripts/device_link_contract_receipts.py. Everything runs the kit's own contract_gate.py on ISOLATED
copies of the instance (config, normalized stories / dependencies and the whole contract store; never the live store,
never the live journal), with this round's candidate consumer proposal added:
  1. pair resolution through the lane's own reader: the name's one producer asserted, the candidate among its
     consumers;
  2. a no-op run (the candidate gated as a producer: it exposes nothing), recorded and NOT counted as evidence;
  3. the compatible pair: MSGR-7.4-IOS's STORED record gated unchanged against the candidate (every other registered
     consumer of the name is gated in the same run);
  4. deliberate breaks (MUTATIONS) on the producer and the consumer side — wire-name mismatches, a dropped field,
     nullable / optional / enum boundaries and an unverifiable assertion — each with its expected exit (1 = breaking
     and MSGR-32.4-IOS named; 2 = could not run, never a pass);
  5. contract_gate.py on the candidate with --worktree (it exposes nothing, so exit 0 checks nothing: recorded);
  6. a `--publish` of the candidate on a separate isolated copy, read back, then the producer re-gated against it.
Every receipt carries SHA-256 hashes of the exact records and the engine files. Writes
docs/evidence/msgr-32-13-ios/contract-receipts.json (host paths scrubbed), pinned by
Tests/MsgrProtocolTests/LinkedStateContractReceiptsTests.swift. Exit 0 only when every scenario passed.
"""
import copy
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import yaml

TICKET = "MSGR-32.4-IOS"
AUTHOR = "MSGR-32.13-IOS"
CANDIDATE = "contracts/msgr-32-4-ios.yaml"
RECEIPTS = "docs/evidence/msgr-32-13-ios/contract-receipts.json"
SCRIPT = "scripts/linked_state_contract_receipts.py"
ENGINE_FILES = ("contract_gate.py", "contract_checkers.py", "lane_contracts.py", "lane_lib.py")
STATE = "msgr-linked-initial-state-v1"
PRODUCER = "MSGR-7.4-IOS"
NAMES = [STATE]
LATER_ENTRY = "msgr-linked-history-transfer-v1"  # MSGR-32.14-IOS's entry in the same record
LATER_ENTRIES = {LATER_ENTRY, "msgr-linked-account-state-v1"}  # + MSGR-32.4-IOS's entry

# side: "producer" mutates the stored MSGR-7.4-IOS record; "candidate-depends" mutates this round's dependsOn.
MUTATIONS = [
    ("wire-name mismatch, consumer side (candidate reads snapshotChunk.snapshotId as snapshot_id)",
     "candidate-depends", 1, ("set", STATE, "snapshotChunk.snapshotId", "name", "snapshot_id")),
    ("wire-name mismatch, consumer side (candidate reads groups.key as groupKey)", "candidate-depends", 1,
     ("set", STATE, "groups.key", "name", "groupKey")),
    ("wire-name mismatch, consumer side (candidate reads conversations.recipientAci as recipient)",
     "candidate-depends", 1, ("set", STATE, "conversations.recipientAci", "name", "recipient")),
    ("optional boundary, consumer side (candidate requires contacts.profileKey, which the phone omits when unknown)",
     "candidate-depends", 1, ("set", STATE, "contacts.profileKey", "optional", False)),
    ("wire-name mismatch, producer side (settings.findByNumber serialized as discoverable)", "producer", 1,
     ("set", STATE, "settings.findByNumber", "name", "discoverable")),
    ("required-field removal, producer side (contacts drops aci)", "producer", 1,
     ("drop-field", STATE, "contacts.aci")),
    ("nullable boundary, producer side (contacts.username may be null)", "producer", 1,
     ("set", STATE, "contacts.username", "nullable", True)),
    ("optional boundary, producer side (conversations.timerSeconds becomes omittable)", "producer", 1,
     ("set", STATE, "conversations.timerSeconds", "optional", True)),
    ("unverifiable assertion (the producer publishes no wire entry for groups.key): could not run, exit 2, never a pass",
     "producer", 2, ("del-wire", STATE, "groups.key")),
]


def sha256(data):
    return hashlib.sha256(data if isinstance(data, bytes) else data.encode("utf-8")).hexdigest()


def run(argv):
    r = subprocess.run(argv, capture_output=True, text=True, timeout=180)
    return r.returncode, r.stdout, r.stderr


def dump(record):
    return yaml.safe_dump(record, sort_keys=False, allow_unicode=True, width=100)


def entry(record, name, side):
    """The expose spec (producer side) or the dependsOn requires block (consumer side) named `name`."""
    key = "exposes" if side == "producer" else "dependsOn"
    block = "spec" if side == "producer" else "requires"
    for e in record.get(key) or []:
        if e.get("name") == name:
            return e.setdefault(block, {})
    raise SystemExit(f"{record.get('key')}: no {side} entry named {name}")


def mutate(record, side, op):
    rec = copy.deepcopy(record)
    kind, name, field = op[0], op[1], op[2]
    block = entry(rec, name, side)
    wire = block.setdefault("wire", {})
    if kind == "del-wire" and field not in wire:
        raise SystemExit(f"{name}.{field}: no wire entry to mutate")
    if kind == "drop-field":
        if field not in block.get("fields", []):
            raise SystemExit(f"{name}: no field {field}")
        block["fields"] = [f for f in block["fields"] if f != field]
        wire.pop(field, None)
    elif kind == "set":
        wire.setdefault(field, {"name": field})[op[3]] = op[4]
    elif kind == "del-wire":
        del wire[field]
    return rec


def slug_of(key):
    return key.lower().replace(".", "-")


def isolate(instance, dest, extra):
    """A private copy of the instance: config, normalized stories/dependencies, the whole contract store."""
    for sub in ("impl", "normalized"):
        (dest / sub).mkdir(parents=True, exist_ok=True)
    for rel in ("config.json", "impl/config.json", "normalized/stories.yaml", "normalized/dependencies.yaml"):
        if (Path(instance) / rel).exists():
            shutil.copyfile(Path(instance) / rel, dest / rel)
    shutil.copytree(Path(instance) / "contracts", dest / "contracts",
                    ignore=shutil.ignore_patterns("contracts.lock*", ".*.tmp"))
    for key, text in extra.items():
        (dest / "contracts" / f"{slug_of(key)}.yaml").write_text(text, encoding="utf-8")


def resolve(engine, instance, names, read_back=None, stories=()):
    code = (
        "import json, sys\nsys.path.insert(0, sys.argv[1])\nfrom lane_lib import Lane\nlane = Lane(sys.argv[2])\n"
        "rb, n = sys.argv[3], int(sys.argv[4])\nnames, keys = sys.argv[5:5 + n], sys.argv[5 + n:]\n"
        "out = {'names': {x: {'consumers': [c['key'] for c in lane.consumers_of(x)],\n"
        "                     'producers': sorted(p['key'] for p in lane.producers_of(x))} for x in names},\n"
        "       'inStories': {k: k in lane.stories for k in keys}}\n"
        "if rb: out['record'] = lane.contract(rb)\nprint(json.dumps(out, sort_keys=True))\n")
    rc, out, err = run([sys.executable, "-c", code, str(engine), str(instance), read_back or "", str(len(names)),
                        *names, *stories])
    if rc != 0:
        raise SystemExit(f"lane resolve failed: {err[-2000:]}")
    return json.loads(out)


def main():  # noqa: C901 - one linear receipt run, kept in the 32-2 script's shape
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
    # MSGR-32.14-IOS appended msgr-linked-history-transfer-v1 and MSGR-32.4-IOS msgr-linked-account-state-v1 to this
    # record (gated by scripts/linked_history_contract_receipts.py and scripts/linked_account_state_contract_receipts.py):
    # this script's own entry must still be there exactly once, and the only other entries allowed are those.
    depends = sorted(d["name"] for d in cand.get("dependsOn") or [])
    if depends.count(STATE) != 1 or set(depends) - set(NAMES) - LATER_ENTRIES or cand.get("exposes"):
        raise SystemExit("the candidate's exposes/dependsOn no longer match this script's assignment")
    if any(not isinstance(d, dict) or not isinstance(d.get("requires"), dict) for d in cand["dependsOn"]):
        raise SystemExit("every dependsOn item must be a {name, requires} map, never a bare ticket key")
    published = next(e for e in prod["exposes"] if e["name"] == STATE)["spec"]
    taken = next(d for d in cand["dependsOn"] if d["name"] == STATE)["requires"]
    if taken["fields"] != published["fields"] or taken["wire"] != published["wire"]:
        raise SystemExit("the candidate's dependsOn entry is not the STORE record's fields and wire, verbatim")
    rc, head, _ = run(["git", "-C", str(root), "rev-parse", "HEAD"])
    tmp_parent = root / ".build"
    tmp_parent.mkdir(exist_ok=True)
    tmp = Path(tempfile.mkdtemp(prefix="contract-receipts-32-13-", dir=str(tmp_parent))).resolve()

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
            # MSGR-2.12-IOS also publishes this name in the store (same bytes); the candidate is gated against the
            # producer this ticket depends on, MSGR-7.4-IOS, whose record is the published origin of the schema.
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
        "role": "consumer of 1 contract; exposes none",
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
                       "registered checker that gates this consumer; the strict decode and its refusals are pinned by "
                       "LinkedInitialStateDecoderTests against contracts/schemas/linked-initial-state-v1.json",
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

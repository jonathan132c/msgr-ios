#!/usr/bin/env python3
"""Contract-gate receipts for MSGR-9.6-IOS (secure-backup restore): CONSUMER of ten contracts.

Usage: python3 scripts/backup_restore_contract_receipts.py --kit <gantry checkout> --instance <MSGR board dir>

contracts/msgr-9-6-ios.yaml
  exposes   nothing (the ticket's assignment: no new handoff)
  dependsOn msgr-server-backups-info-response-v1 and msgr-server-backups-media-download-url-response-v1
            (MSGR-1.12-SERVER), msgr-ios-backup-archive-v1 (MSGR-9.4-IOS), msgr-ios-backup-paid-media-v1
            (MSGR-9.5-IOS), archive-header / -conversation / -message / -reaction / -pin (MSGR-9.2-ANDROID) and
            chunked-aead-v1 (MSGR-5.5-IOS).

Modelled on scripts/backup_lifecycle_contract_receipts.py. Everything runs the kit's own contract_gate.py on ISOLATED
copies of the instance (config, normalized stories / dependencies and the whole contract store; never the live store,
never the live journal), with this round's candidate consumer proposal added:
  1. pair resolution through the lane's own reader (Lane.producers_of / consumers_of): each name's one producer
     asserted, and the candidate asserted to be among its consumers;
  2. a no-op run (the candidate gated as a producer: it exposes nothing), recorded and NOT counted as evidence;
  3. compatible pairs: each selected upstream producer's STORED record replayed unchanged against the candidate;
  4. deliberate breaks (MUTATIONS) on the producer side and on the consumer side — required-field removal, wire-name
     mismatch, nullable / optional / enum boundaries and unverifiable assertions — each with its expected exit
     (1 = breaking and the consumer named; 2 = could not run, never a pass);
  5. a `--publish` of the candidate on a separate isolated copy, the stored record and the referenced schema files
     read back, then every producer re-gated against the published record.
Each consumer is labelled `implemented-candidate-proposal` (this ticket) or `registered-store` (a published record).
Every receipt carries SHA-256 hashes of the exact records, the referenced schema / vector files and the engine files.
Writes docs/evidence/msgr-9-6-ios/contract-receipts.json (host paths scrubbed), pinned by
Tests/MsgrProtocolTests/BackupRestoreContractReceiptsTests.swift. Exit 0 only when every scenario passed.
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

TICKET = "MSGR-9.6-IOS"
CANDIDATE = "contracts/msgr-9-6-ios.yaml"
RECEIPTS = "docs/evidence/msgr-9-6-ios/contract-receipts.json"
SCRIPT = "scripts/backup_restore_contract_receipts.py"
ENGINE_FILES = ("contract_gate.py", "contract_checkers.py", "lane_contracts.py", "lane_lib.py")
INFO, MEDIA = "msgr-server-backups-info-response-v1", "msgr-server-backups-media-download-url-response-v1"
ARCHIVE, PAID = "msgr-ios-backup-archive-v1", "msgr-ios-backup-paid-media-v1"
HEADER, CONV, MSG, REACT, PIN = "archive-header", "archive-conversation", "archive-message", "archive-reaction", \
    "archive-pin"
AEAD = "chunked-aead-v1"
PRODUCERS = {
    "MSGR-1.12-SERVER": [INFO, MEDIA],
    "MSGR-9.4-IOS": [ARCHIVE],
    "MSGR-9.5-IOS": [PAID],
    "MSGR-9.2-ANDROID": [HEADER, CONV, MSG, REACT, PIN],
    "MSGR-5.5-IOS": [AEAD],
}
REFERENCED = ("schemas/backup-paid-media-v1.json", "vectors/backup-paid-media-v1.json", "schemas/chunked-aead-v1.json")

# side: "producer" mutates a stored upstream producer record; "candidate-depends" mutates this round's dependsOn.
# op: (kind, contract, field[, fact, value]) with kind drop-field | set | del-wire | malform | add-enum.
MUTATIONS = [
    ("required-field removal (info response drops mediaCount)", "producer", 1, ("drop-field", INFO, "mediaCount")),
    ("wire-name mismatch (info response archiveDownloadUrl serialized as archiveUrl)", "producer", 1,
     ("set", INFO, "archiveDownloadUrl", "name", "archiveUrl")),
    ("nullable boundary (info response tier may be null)", "producer", 1, ("set", INFO, "tier", "nullable", True)),
    ("optional boundary (info response mediaCount becomes omittable)", "producer", 1,
     ("set", INFO, "mediaCount", "optional", True)),
    ("enum boundary (info response tier gains trial)", "producer", 1, ("add-enum", INFO, "tier", "trial")),
    ("unverifiable assertion (info response publishes no wire entry for archiveDownloadUrl): could not run, exit 2, "
     "never a pass", "producer", 2, ("del-wire", INFO, "archiveDownloadUrl")),
    ("required-field removal (media download-url response drops downloadUrl)", "producer", 1,
     ("drop-field", MEDIA, "downloadUrl")),
    ("wire-name mismatch (media downloadUrl serialized as url)", "producer", 1,
     ("set", MEDIA, "downloadUrl", "name", "url")),
    ("nullable boundary (media downloadUrl may be null)", "producer", 1,
     ("set", MEDIA, "downloadUrl", "nullable", True)),
    ("required-field removal (archive codec drops message.senderAci)", "producer", 1,
     ("drop-field", ARCHIVE, "message.senderAci")),
    ("enum boundary (archive codec message.status gains deleted)", "producer", 1,
     ("add-enum", ARCHIVE, "message.status", "deleted")),
    ("nullable boundary (archive codec message.body may be null)", "producer", 1,
     ("set", ARCHIVE, "message.body", "nullable", True)),
    ("unverifiable assertion (archive codec message.status wire entry is malformed): could not run, exit 2", "producer",
     2, ("malform", ARCHIVE, "message.status")),
    ("required-field removal (paid media drops open)", "producer", 1, ("drop-field", PAID, "open")),
    ("wire-name mismatch (paid media pointer digest named hash)", "producer", 1,
     ("set", PAID, "attachment.digest", "name", "hash")),
    ("optional boundary (paid media pointer nonce becomes omittable)", "producer", 1,
     ("set", PAID, "attachment.nonce", "optional", True)),
    ("enum boundary (Android header tier also emits gold)", "producer", 1,
     ("set", HEADER, "tier", "enum", ["free", "paid", "gold"])),
    ("wire-name mismatch (Android conversation peerAci serialized as peer)", "producer", 1,
     ("set", CONV, "peerAci", "name", "peer")),
    ("nullable boundary (Android conversation groupId may be null)", "producer", 1,
     ("set", CONV, "groupId", "nullable", True)),
    ("required-field removal (Android message drops timestamp)", "producer", 1, ("drop-field", MSG, "timestamp")),
    ("enum boundary (Android message status also emits deleted)", "producer", 1,
     ("set", MSG, "status", "enum", ["sending", "sent", "delivered", "read", "failed", "deleted"])),
    ("required-field removal (Android reaction drops emoji)", "producer", 1, ("drop-field", REACT, "emoji")),
    ("wire-name mismatch (Android pin targetAuthorAci serialized as author)", "producer", 1,
     ("set", PIN, "targetAuthorAci", "name", "author")),
    ("required-field removal (chunked AEAD contract drops its vector)", "producer", 1, ("drop-field", AEAD, "vector")),
    ("optional boundary, consumer side (candidate asserts archiveDownloadUrl is never omitted, which the server omits "
     "before the first archive)", "candidate-depends", 1, ("set", INFO, "archiveDownloadUrl", "optional", False)),
    ("wire-name mismatch, consumer side (candidate decodes downloadUrl as download_url)", "candidate-depends", 1,
     ("set", MEDIA, "downloadUrl", "name", "download_url")),
    ("enum boundary, consumer side (candidate decodes info tier as [free] only)", "candidate-depends", 1,
     ("set", INFO, "tier", "enum", ["free"])),
    ("enum boundary, consumer side (candidate decodes message.status without failed)", "candidate-depends", 1,
     ("set", ARCHIVE, "message.status", "enum", ["sending", "sent", "delivered", "read"])),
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
    if side == "producer":
        for e in record.get("exposes") or []:
            if e.get("name") == name:
                return e.setdefault("spec", {})
    else:
        for d in record.get("dependsOn") or []:
            if d.get("name") == name:
                return d.setdefault("requires", {})
    raise SystemExit(f"{record.get('key')}: no {side} entry named {name}")


def mutate(record, side, op):
    rec = copy.deepcopy(record)
    kind, name, field = op[0], op[1], op[2]
    block = entry(rec, name, side)
    wire = block.setdefault("wire", {})
    if kind in ("add-enum", "del-wire", "malform") and field not in wire:
        raise SystemExit(f"{name}.{field}: no wire entry to mutate")
    if kind == "drop-field":
        if field not in block.get("fields", []):
            raise SystemExit(f"{name}: no field {field}")
        block["fields"] = [f for f in block["fields"] if f != field]
        wire.pop(field, None)
    elif kind == "set":
        wire.setdefault(field, {"name": field})[op[3]] = op[4]
    elif kind == "add-enum":
        wire[field]["enum"] = list(wire[field]["enum"]) + [op[3]]
    elif kind == "del-wire":
        del wire[field]
    elif kind == "malform":
        wire[field] = "string"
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


def main():  # noqa: C901 - one linear receipt run, kept in the 9-7 script's shape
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
    prod_rel = {k: f"contracts/{slug_of(k)}.yaml" for k in PRODUCERS}
    prod_text = {k: (instance / rel).read_text(encoding="utf-8") for k, rel in prod_rel.items()}
    prod = {k: yaml.safe_load(t) for k, t in prod_text.items()}
    dep_names = [n for ns in PRODUCERS.values() for n in ns]
    if sorted(d["name"] for d in cand.get("dependsOn") or []) != sorted(dep_names) or cand.get("exposes"):
        raise SystemExit("the candidate's exposes/dependsOn no longer match this script's assignment")
    if any(not isinstance(d, dict) or not isinstance(d.get("requires"), dict) for d in cand["dependsOn"]):
        raise SystemExit("every dependsOn item must be a {name, requires} map, never a bare ticket key")
    rc, head, _ = run(["git", "-C", str(root), "rev-parse", "HEAD"])
    tmp_parent = root / ".build"
    tmp_parent.mkdir(exist_ok=True)
    tmp = Path(tempfile.mkdtemp(prefix="contract-receipts-9-6-", dir=str(tmp_parent))).resolve()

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

    def coverage(resolved, names, ctext):
        return {n: [row(k, ctext) for k in resolved["names"][n]["consumers"]] for n in names}

    def checked_all(v, names):
        details = (v or {}).get("details") or []
        return all(any(c.get("name") == n for c in (v or {}).get("contracts") or []) for n in names) \
            and not any(d.startswith(f"{n}: no consumers") for n in names for d in details)

    def judged(r, want, consumer, names):
        v = r["verdict"] or {}
        if want == 1:
            ok = r["exit"] == 1 and v.get("breaking") is True and consumer in (v.get("breaking_consumers") or [])
        elif want == 2:
            ok = (r["exit"] == 2 and v.get("error") is True and v.get("breaking") is False
                  and any("could not run" in d and consumer in d for d in v.get("details") or []))
        else:
            ok = r["exit"] == 0 and v.get("breaking") is False and v.get("error") is False
        return ok and checked_all(v, names)

    scenarios = []
    try:
        iso = tmp / "instance"
        isolate(instance, iso, {TICKET: cand_text})
        resolved = resolve(engine, iso, dep_names, stories=[TICKET, *PRODUCERS])
        for key, names in PRODUCERS.items():
            for n in names:
                got = resolved["names"][n]
                if TICKET not in got["consumers"] or got["producers"] != [key]:
                    raise SystemExit(f"{n}: producers {got['producers']} consumers {got['consumers']}, "
                                     f"expected producer {key} consumed by {TICKET}")

        # 1. the candidate gated as a producer: it exposes nothing, so a zero exit proves nothing
        r = gate_run(iso, TICKET, proposal_dir("bare", TICKET, cand_text))
        scenarios.append({"scenario": "no-op: the candidate gated as a producer (it exposes no contract)",
                          "expectedExit": 0, "countsAsEvidence": False,
                          "note": "MSGR-9.6-IOS exposes no handoff; a zero exit with no contract checked is not "
                                  "evidence of compatibility and is rejected as a no-op", **r,
                          "pass": r["exit"] == 0 and not ((r["verdict"] or {}).get("contracts") or [])})

        # 2. compatible pairs: each selected upstream producer record, unchanged, against the candidate
        for key, names in PRODUCERS.items():
            r = gate_run(iso, key, proposal_dir(f"stored-{slug_of(key)}", key, prod_text[key]))
            scenarios.append({"scenario": f"compatible: stored {key} record vs the implemented candidate",
                              "expectedExit": 0, "countsAsEvidence": True, "role": "consumer",
                              "producer": {"key": key, "coverage": "registered-store", "record": prod_rel[key],
                                           "sha256": sha256(prod_text[key])},
                              "consumers": coverage(resolved, names, cand_text), **r,
                              "pass": judged(r, 0, None, names)})

        # 3. deliberate breaks, each against its own isolated store where the consumer record changes
        for i, (title, side, want, op) in enumerate(MUTATIONS):
            name = op[1]
            gated = next(k for k, ns in PRODUCERS.items() if name in ns)
            names = PRODUCERS[gated]
            if side == "producer":
                mutant = ptext = dump(mutate(prod[gated], side, op))
                inst, ctext, src = iso, cand_text, "mutant-of-stored-record"
            else:
                mutant = dump(mutate(cand, side, op))
                inst = tmp / f"instance-mutant-{i}"
                isolate(instance, inst, {TICKET: mutant})
                ptext, ctext, src = prod_text[gated], mutant, "registered-store"
            r = gate_run(inst, gated, proposal_dir(f"mutant-{i}", gated, ptext))
            scenarios.append({"scenario": title, "expectedExit": want, "countsAsEvidence": True,
                              "expectedConsumer": TICKET,
                              "producer": {"key": gated, "coverage": src, "record": prod_rel[gated],
                                           "sha256": sha256(ptext)},
                              "mutated": {"side": side, "op": list(op), "sha256": sha256(mutant)},
                              "consumers": coverage(resolved, names, ctext), **r,
                              "pass": judged(r, want, TICKET, names)})

        # 4. publish rehearsal on a second isolated copy, read back, re-gate every producer against the store
        pub = tmp / "instance-publish"
        isolate(instance, pub, {})
        r = gate_run(pub, TICKET, root, ["--publish"])
        stored = pub / CANDIDATE
        stored_text = stored.read_text(encoding="utf-8") if stored.exists() else None
        back = resolve(engine, pub, dep_names, read_back=TICKET)
        untouched = all((pub / s["file"]).exists() and sha256((pub / s["file"]).read_bytes()) == s["sha256"]
                        for s in store)
        refs_back = {f: sha256((pub / "contracts" / f).read_bytes()) if (pub / "contracts" / f).exists() else None
                     for f in REFERENCED}
        scenarios.append({
            "scenario": "contract_gate.py --publish of the candidate on an isolated copy of the store, read back",
            "expectedExit": 0, "countsAsEvidence": True, "producer": row(TICKET, cand_text), **r,
            "readBack": {"record": CANDIDATE, "sha256": sha256(stored_text) if stored_text is not None else None,
                         "recordEqualsCandidate": back.get("record") == cand,
                         "consumerOf": {n: back["names"][n]["consumers"] for n in dep_names},
                         "referencedFiles": refs_back, "otherRecordsUnchanged": untouched},
            "pass": r["exit"] == 0 and (r["verdict"] or {}).get("published") is True and stored_text is not None
            and back.get("record") == cand and untouched and all(refs_back.values())
            and all(TICKET in back["names"][n]["consumers"] for n in dep_names)})
        for key, names in PRODUCERS.items():
            g = gate_run(pub, key, proposal_dir(f"republish-{slug_of(key)}", key, prod_text[key]))
            scenarios.append({
                "scenario": f"stored {key} record vs the PUBLISHED MSGR-9.6-IOS record (read back from the store)",
                "expectedExit": 0, "countsAsEvidence": True,
                "producer": {"key": key, "coverage": "registered-store", "record": prod_rel[key],
                             "sha256": sha256(prod_text[key])},
                "consumers": {n: [{**row(TICKET, stored_text or ""), "coverage": "registered-store (rehearsal publish)"}
                                  if k == TICKET else row(k, "") for k in back["names"][n]["consumers"]]
                              for n in names},
                **g, "pass": judged(g, 0, None, names) and TICKET in sum(
                    (back["names"][n]["consumers"] for n in names), [])})
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    receipts = {
        "ticket": TICKET,
        "role": "consumer of 10 contracts; exposes none",
        "baseRevision": head.strip() if rc == 0 else None,
        "generatedBy": SCRIPT,
        "generator": {"record": SCRIPT, "sha256": sha256((root / SCRIPT).read_bytes())},
        "command": "python3 <gantry>/.claude/skills/run-ticket-lane/engine/contract_gate.py <isolated>/instance "
                   "<producer> --worktree <proposal dir>; publish: <isolated>/instance-publish "
                   f"{TICKET} --worktree <worktree> --publish",
        "engine": [{"file": f, "sha256": sha256((engine / f).read_bytes())} for f in ENGINE_FILES],
        "candidate": {"key": TICKET, "coverage": "implemented-candidate-proposal", "record": CANDIDATE,
                      "sha256": sha256(cand_text), "inStories": resolved["inStories"].get(TICKET)},
        "supersedes": {"record": "msgr-server test/contracts/msgr-9-6-ios.expectation.yaml (MSGR-1.12-SERVER)",
                       "note": "the server's expectation fixture for this ticket states only the two server names; "
                               "the candidate re-derives every requirement from production code and replaces it"},
        "assignedContracts": [{"name": n, "producer": k, "consumer": TICKET,
                               "consumerCoverage": "implemented-candidate-proposal"}
                              for k, ns in PRODUCERS.items() for n in ns],
        "producerRecords": [{"key": k, "record": prod_rel[k], "sha256": sha256(prod_text[k])} for k in PRODUCERS],
        "referencedFiles": [{"file": f"contracts/{f}", "storeSha256": sha256((instance / "contracts" / f).read_bytes())}
                            for f in REFERENCED],
        "referencedFilesNote": "the candidate references no schema of its own (its producers' are type: mock); the "
                               "mock checker compares field / wire facts only — decryption, signatures, the atomic "
                               "import, cancellation and media restore are pinned by the production-path tests named "
                               "in contracts/msgr-9-6-ios.yaml",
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

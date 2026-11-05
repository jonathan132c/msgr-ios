#!/usr/bin/env python3
"""Contract-gate receipts for MSGR-9.4-IOS (free encrypted backup): PRODUCER of two contracts, CONSUMER of nine.

Usage: python3 scripts/backup_contract_receipts.py --kit <gantry checkout> --instance <MSGR board dir>

contracts/msgr-9-4-ios.yaml
  exposes   msgr-ios-backup-archive-v1, msgr-ios-backup-coordinator-v1 (no consumer is published in the store yet:
            MSGR-9.6-IOS / MSGR-9.7-IOS are unimplemented, so each is covered by an EXPECTATION FIXTURE under
            docs/evidence/msgr-9-4-ios/, labelled `expectation-fixture`, never as live downstream coverage)
  dependsOn the MSGR-1.12-SERVER backup routes, MSGR-9.2-ANDROID's archive lines and MSGR-5.5-IOS's chunked-aead-v1.

Everything runs the kit's own contract_gate.py on ISOLATED copies of the instance (config, normalized stories /
dependencies and the whole contract store; never the live store, never the live journal):
  1. pair resolution through the lane's own reader (Lane.producers_of / consumers_of), producers asserted;
  2. compatible pairs: each producer's STORED record replayed unchanged against this round's candidate
     (`implemented-candidate-proposal`), and the candidate's exposes against the expectation fixtures;
  3. deliberate breaks (MUTATIONS): required-field removal, wire-name mismatch, optional / nullable / enum
     boundaries and unverifiable assertions, on the producer side and on the consumer side, each with its
     expected exit (1 = breaking and the consumer named; 2 = could not run, never a pass; 0 + `dangerous`);
  4. a `--publish` of the candidate on a separate isolated copy, the stored record read back through Lane.contract,
     then every producer and the stored MSGR-9.4-IOS record re-gated against the store.
Every receipt carries SHA-256 hashes of the exact records, fixtures, referenced schema and engine files. Writes
docs/evidence/msgr-9-4-ios/contract-receipts.json (host paths scrubbed), pinned by
Tests/MsgrProtocolTests/BackupContractReceiptsTests.swift. Exit 0 only when every scenario passed.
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

TICKET = "MSGR-9.4-IOS"
CANDIDATE = "contracts/msgr-9-4-ios.yaml"
RECEIPTS = "docs/evidence/msgr-9-4-ios/contract-receipts.json"
SCRIPT = "scripts/backup_contract_receipts.py"
ENGINE_FILES = ("contract_gate.py", "contract_checkers.py", "lane_contracts.py", "lane_lib.py")
EXPOSES = {"msgr-ios-backup-archive-v1": "MSGR-9.6-IOS", "msgr-ios-backup-coordinator-v1": "MSGR-9.7-IOS"}
FIXTURES = {"MSGR-9.6-IOS": "docs/evidence/msgr-9-4-ios/expectation-fixture-msgr-9-6-ios.yaml",
            "MSGR-9.7-IOS": "docs/evidence/msgr-9-4-ios/expectation-fixture-msgr-9-7-ios.yaml"}
PRODUCERS = {
    "MSGR-1.12-SERVER": ["msgr-server-backups-auth-v1", "msgr-server-backups-upload-url-v1",
                         "msgr-server-backups-upload-url-response-v1"],
    "MSGR-9.2-ANDROID": ["archive-header", "archive-conversation", "archive-message", "archive-reaction",
                         "archive-pin"],
    "MSGR-5.5-IOS": ["chunked-aead-v1"],
}
ARCH, COORD = "msgr-ios-backup-archive-v1", "msgr-ios-backup-coordinator-v1"

# side: "candidate-exposes" mutates this round's candidate (as producer) against the fixtures;
#       "fixture" mutates an expectation fixture (a consumer assertion of a downstream ticket);
#       "producer" mutates a stored dependency producer; "candidate-depends" mutates this round's dependsOn.
# op: (kind, contract, field[, fact, value]) with kind drop-field | set | del-wire | malform | add-enum.
MUTATIONS = [
    ("required-field removal (archive drops conversation.title)", "candidate-exposes", 1,
     ("drop-field", ARCH, "conversation.title")),
    ("wire-name mismatch (archive message.senderAci serialized as sender_aci)", "candidate-exposes", 1,
     ("set", ARCH, "message.senderAci", "name", "sender_aci")),
    ("optional boundary (archive conversation.title becomes omittable)", "candidate-exposes", 1,
     ("set", ARCH, "conversation.title", "optional", True)),
    ("optional boundary, consumer side (restore asserts conversation.peerAci is always present, which the "
     "archive omits for groups and Note to Self)", "fixture", 1,
     ("set", ARCH, "conversation.peerAci", "optional", False)),
    ("nullable boundary (archive header.createdAt may be null)", "candidate-exposes", 1,
     ("set", ARCH, "header.createdAt", "nullable", True)),
    ("nullable boundary, consumer side (scheduler asserts lastSuccess is never nil, which it is before the "
     "first upload)", "fixture", 1, ("set", COORD, "lastSuccess", "nullable", False)),
    ("nullable boundary (coordinator run becomes nullable)", "candidate-exposes", 1,
     ("set", COORD, "run", "nullable", True)),
    ("enum boundary (archive header.tier gains trial)", "candidate-exposes", 1,
     ("add-enum", ARCH, "header.tier", "trial")),
    ("enum boundary (archive conversation.kind gains broadcast)", "candidate-exposes", 1,
     ("add-enum", ARCH, "conversation.kind", "broadcast")),
    ("enum boundary (archive message.status gains deleted)", "candidate-exposes", 1,
     ("add-enum", ARCH, "message.status", "deleted")),
    ("enum boundary (BackupRunFailure gains quotaExceeded)", "candidate-exposes", 1,
     ("add-enum", COORD, "failure", "quotaExceeded")),
    ("enum boundary (BackupNowError gains offline)", "candidate-exposes", 1,
     ("add-enum", COORD, "nowError", "offline")),
    ("enum boundary, narrower producer (archive message.status stops emitting failed): non-blocking, "
     "severity dangerous", "candidate-exposes", 0, ("drop-enum", ARCH, "message.status", "failed")),
    ("unverifiable assertion (archive publishes no wire entry for header.createdAt, which restore asserts): "
     "could not run, exit 2, never a pass", "candidate-exposes", 2, ("del-wire", ARCH, "header.createdAt")),
    ("unverifiable assertion (coordinator's lastSuccess wire entry is malformed): could not run, exit 2",
     "candidate-exposes", 2, ("malform", COORD, "lastSuccess")),
    ("required-field removal (upload-url response drops uploadUrl)", "producer", 1,
     ("drop-field", "msgr-server-backups-upload-url-response-v1", "uploadUrl")),
    ("wire-name mismatch (upload-url contentLength serialized as content_length)", "producer", 1,
     ("set", "msgr-server-backups-upload-url-v1", "contentLength", "name", "content_length")),
    ("nullable boundary (backups/auth publicKey may be null)", "producer", 1,
     ("set", "msgr-server-backups-auth-v1", "publicKey", "nullable", True)),
    ("optional boundary (upload-url response uploadHeaders becomes omittable)", "producer", 1,
     ("set", "msgr-server-backups-upload-url-response-v1", "uploadHeaders", "optional", True)),
    ("required-field removal (Android archive-message drops senderAci)", "producer", 1,
     ("drop-field", "archive-message", "senderAci")),
    ("wire-name mismatch (Android archive-reaction emoji serialized as e)", "producer", 1,
     ("set", "archive-reaction", "emoji", "name", "e")),
    ("nullable boundary (Android archive-conversation peerAci may be null; iOS refuses null)", "producer", 1,
     ("set", "archive-conversation", "peerAci", "nullable", True)),
    ("optional boundary (Android archive-header createdAt becomes omittable)", "producer", 1,
     ("set", "archive-header", "createdAt", "optional", True)),
    ("enum boundary (Android publishes archive-header tier as [free, paid, trial])", "producer", 1,
     ("set", "archive-header", "tier", "enum", ["free", "paid", "trial"])),
    ("enum boundary (Android publishes archive-message status with an extra pending)", "producer", 1,
     ("set", "archive-message", "status", "enum", ["sending", "sent", "delivered", "read", "failed", "pending"])),
    ("enum boundary, narrower producer (Android publishes archive-conversation kind as [direct, group]): "
     "non-blocking, severity dangerous", "producer", 0,
     ("set", "archive-conversation", "kind", "enum", ["direct", "group"])),
    ("unverifiable assertion (Android archive-pin publishes no wire entry for targetAuthorAci): could not run, "
     "exit 2, never a pass", "producer", 2, ("del-wire", "archive-pin", "targetAuthorAci")),
    ("unverifiable assertion (Android archive-header v wire entry is malformed): could not run, exit 2",
     "producer", 2, ("malform", "archive-header", "v")),
    ("required-field removal (chunked-aead-v1 drops vector)", "producer", 1,
     ("drop-field", "chunked-aead-v1", "vector")),
    ("optional boundary, consumer side (candidate asserts archive-message body is never omitted)",
     "candidate-depends", 1, ("set", "archive-message", "body", "optional", False)),
    ("wire-name mismatch, consumer side (candidate decodes uploadUrl as upload_url)", "candidate-depends", 1,
     ("set", "msgr-server-backups-upload-url-response-v1", "uploadUrl", "name", "upload_url")),
    ("nullable boundary (upload-url response uploadHeaders may be null; iOS decodes it as non-null)", "producer", 1,
     ("set", "msgr-server-backups-upload-url-response-v1", "uploadHeaders", "nullable", True)),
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
    if side in ("candidate-exposes", "producer"):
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
    if kind in ("add-enum", "drop-enum", "del-wire") and field not in wire:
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
    elif kind == "drop-enum":
        wire[field]["enum"] = [v for v in wire[field]["enum"] if v != op[3]]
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


def main():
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
    fix_text = {k: (root / p).read_text(encoding="utf-8") for k, p in FIXTURES.items()}
    fix = {k: yaml.safe_load(t) for k, t in fix_text.items()}
    store = []
    for p in sorted((instance / "contracts").glob("*.yaml")):
        rec = yaml.safe_load(p.read_text(encoding="utf-8")) or {}
        store.append({"file": f"contracts/{p.name}", "key": rec.get("key"), "sha256": sha256(p.read_bytes())})
    for k in (TICKET, *FIXTURES):
        if any(r["key"] == k for r in store):
            raise SystemExit(f"{k} already has a published record: label it registered-store, not candidate/fixture")
    prod_rel = {k: f"contracts/{slug_of(k)}.yaml" for k in PRODUCERS}
    prod_text = {k: (instance / rel).read_text(encoding="utf-8") for k, rel in prod_rel.items()}
    prod = {k: yaml.safe_load(t) for k, t in prod_text.items()}
    dep_names = [n for ns in PRODUCERS.values() for n in ns]
    if sorted(d["name"] for d in cand.get("dependsOn") or []) != sorted(dep_names) \
            or sorted(e["name"] for e in cand.get("exposes") or []) != sorted(EXPOSES):
        raise SystemExit("the candidate's exposes/dependsOn no longer match this script's assignment")
    rc, head, _ = run(["git", "-C", str(root), "rev-parse", "HEAD"])
    tmp_parent = root / ".build"
    tmp_parent.mkdir(exist_ok=True)
    tmp = Path(tempfile.mkdtemp(prefix="contract-receipts-9-4-", dir=str(tmp_parent))).resolve()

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

    def row(key, ctext, label):
        if key == TICKET:
            return {"key": key, "coverage": "implemented-candidate-proposal", "record": CANDIDATE,
                    "sha256": sha256(ctext)}
        if key in FIXTURES:
            return {"key": key, "coverage": "expectation-fixture", "record": FIXTURES[key], "sha256": sha256(ctext),
                    "note": f"{key} is unimplemented and has no record in the store; expected compatibility only, "
                            "NOT live downstream coverage"}
        st = next((r for r in store if r["key"] == key), None)
        return {"key": key, "coverage": label, "record": st and st["file"], "sha256": st and st["sha256"]}

    def coverage(resolved, names, texts, label="registered-store"):
        return {n: [row(k, texts.get(k, ""), label) for k in resolved["names"][n]["consumers"]] for n in names}

    def checked_all(v, names):
        details = (v or {}).get("details") or []
        return all(any(c.get("name") == n for c in (v or {}).get("contracts") or []) for n in names) \
            and not any(d.startswith(f"{n}: no consumers") for n in names for d in details)

    def judged(r, want, consumer, names, severity=None):
        v = r["verdict"] or {}
        if want == 1:
            ok = r["exit"] == 1 and v.get("breaking") is True and consumer in (v.get("breaking_consumers") or [])
        elif want == 2:
            ok = (r["exit"] == 2 and v.get("error") is True and v.get("breaking") is False
                  and any("could not run" in d and consumer in d for d in v.get("details") or []))
        else:
            ok = r["exit"] == 0 and v.get("breaking") is False and v.get("error") is False \
                and (severity is None or v.get("severity") == severity)
        return ok and checked_all(v, names)

    scenarios = []
    base_extra = {TICKET: cand_text, **fix_text}
    try:
        iso = tmp / "instance"
        isolate(instance, iso, base_extra)
        resolved = resolve(engine, iso, list(EXPOSES) + dep_names, stories=[TICKET, *FIXTURES, *PRODUCERS])
        for key, names in PRODUCERS.items():
            for n in names:
                got = resolved["names"][n]
                if TICKET not in got["consumers"] or got["producers"] != [key]:
                    raise SystemExit(f"{n}: producers {got['producers']} consumers {got['consumers']}, "
                                     f"expected producer {key} consumed by {TICKET}")
        for n, consumer in EXPOSES.items():
            got = resolved["names"][n]
            if got["producers"] != [TICKET] or got["consumers"] != [consumer]:
                raise SystemExit(f"{n}: producers {got['producers']} consumers {got['consumers']}")
        texts = {TICKET: cand_text, **fix_text}

        # 1. the producer role with NO consumer: a zero exit that proves nothing, recorded and rejected
        bare = tmp / "instance-bare"
        isolate(instance, bare, {})
        r = gate_run(bare, TICKET, proposal_dir("bare", TICKET, cand_text))
        scenarios.append({"scenario": "no-consumer run of the candidate's exposes (registered store only)",
                          "expectedExit": 0, "countsAsEvidence": False,
                          "note": "no registered-store consumer exists for either exposed contract; a zero exit "
                                  "with no consumer is not evidence of compatibility", **r,
                          "pass": r["exit"] == 0 and all(any(d.startswith(f"{n}: no consumers") for d in
                                                             (r["verdict"] or {}).get("details") or [])
                                                         for n in EXPOSES)})

        # 2. compatible pairs
        r = gate_run(iso, TICKET, proposal_dir("candidate", TICKET, cand_text))
        scenarios.append({"scenario": "compatible: the implemented candidate's exposes vs the expectation fixtures",
                          "expectedExit": 0, "countsAsEvidence": True, "role": "producer",
                          "producer": row(TICKET, cand_text, ""), "consumers": coverage(resolved, list(EXPOSES), texts),
                          **r, "pass": judged(r, 0, None, list(EXPOSES))})
        for key, names in PRODUCERS.items():
            r = gate_run(iso, key, proposal_dir(f"stored-{slug_of(key)}", key, prod_text[key]))
            scenarios.append({"scenario": f"compatible: stored {key} record vs the implemented candidate",
                              "expectedExit": 0, "countsAsEvidence": True, "role": "consumer",
                              "producer": {"key": key, "coverage": "registered-store", "record": prod_rel[key],
                                           "sha256": sha256(prod_text[key])},
                              "consumers": coverage(resolved, names, texts), **r, "pass": judged(r, 0, None, names)})

        # 3. deliberate breaks, each against its own isolated store where a consumer record changes
        for i, (title, side, want, op) in enumerate(MUTATIONS):
            name = op[1]
            if side in ("candidate-exposes", "fixture"):
                consumer, gated = EXPOSES[name], TICKET
                names = list(EXPOSES)
                if side == "candidate-exposes":
                    mutant = dump(mutate(cand, side, op))
                    inst, ptext, ctexts = iso, mutant, texts
                else:
                    mutant = dump(mutate(fix[consumer], side, op))
                    inst = tmp / f"instance-mutant-{i}"
                    isolate(instance, inst, {**base_extra, consumer: mutant})
                    ptext, ctexts = cand_text, {**texts, consumer: mutant}
                producer = {"key": TICKET, "coverage": "implemented-candidate-proposal" if side == "fixture"
                            else "mutant-of-candidate", "record": CANDIDATE, "sha256": sha256(ptext)}
            else:
                consumer = TICKET
                gated = next(k for k, ns in PRODUCERS.items() if name in ns)
                names = PRODUCERS[gated]
                if side == "producer":
                    mutant = ptext = dump(mutate(prod[gated], side, op))
                    inst, ctexts = iso, texts
                    src = "mutant-of-stored-record"
                else:
                    mutant = dump(mutate(cand, side, op))
                    inst = tmp / f"instance-mutant-{i}"
                    isolate(instance, inst, {**base_extra, TICKET: mutant})
                    ptext, ctexts, src = prod_text[gated], {**texts, TICKET: mutant}, "registered-store"
                producer = {"key": gated, "coverage": src, "record": prod_rel[gated], "sha256": sha256(ptext)}
            r = gate_run(inst, gated, proposal_dir(f"mutant-{i}", gated, ptext))
            sev = "dangerous" if want == 0 else None
            scenarios.append({"scenario": title, "expectedExit": want,
                              **({"expectedSeverity": sev} if sev else {}), "countsAsEvidence": True,
                              "expectedConsumer": consumer, "producer": producer,
                              "mutated": {"side": side, "op": list(op), "sha256": sha256(mutant)},
                              "consumers": coverage(resolved, names, ctexts), **r,
                              "pass": judged(r, want, consumer, names, sev)})

        # 4. publish rehearsal on a second isolated copy, read back, re-gate everything against the store
        pub = tmp / "instance-publish"
        isolate(instance, pub, fix_text)
        r = gate_run(pub, TICKET, root, ["--publish"])
        stored = pub / CANDIDATE
        stored_text = stored.read_text(encoding="utf-8") if stored.exists() else None
        back = resolve(engine, pub, list(EXPOSES) + dep_names, read_back=TICKET)
        untouched = all((pub / s["file"]).exists() and sha256((pub / s["file"]).read_bytes()) == s["sha256"]
                        for s in store)
        scenarios.append({
            "scenario": "contract_gate.py --publish of the candidate on an isolated copy of the store, read back",
            "expectedExit": 0, "countsAsEvidence": True, "producer": row(TICKET, cand_text, ""), **r,
            "readBack": {"record": CANDIDATE, "sha256": sha256(stored_text) if stored_text is not None else None,
                         "recordEqualsCandidate": back.get("record") == cand,
                         "consumerOf": {n: back["names"][n]["consumers"] for n in dep_names},
                         "producerOf": {n: back["names"][n]["producers"] for n in EXPOSES},
                         "otherRecordsUnchanged": untouched},
            "pass": r["exit"] == 0 and (r["verdict"] or {}).get("published") is True and stored_text is not None
            and back.get("record") == cand and untouched
            and all(TICKET in back["names"][n]["consumers"] for n in dep_names)
            and all(back["names"][n]["producers"] == [TICKET] for n in EXPOSES)})
        published = {TICKET: stored_text or ""}
        r = gate_run(pub, TICKET)
        scenarios.append({"scenario": "the PUBLISHED MSGR-9.4-IOS record (store copy, no worktree) vs the "
                                      "expectation fixtures", "expectedExit": 0, "countsAsEvidence": True,
                          "producer": {"key": TICKET, "coverage": "registered-store (rehearsal publish)",
                                       "record": CANDIDATE, "sha256": sha256(stored_text or "")},
                          "consumers": coverage(resolved, list(EXPOSES), texts), **r,
                          "pass": judged(r, 0, None, list(EXPOSES))})
        for key, names in PRODUCERS.items():
            g = gate_run(pub, key, proposal_dir(f"republish-{slug_of(key)}", key, prod_text[key]))
            scenarios.append({
                "scenario": f"stored {key} record vs the PUBLISHED MSGR-9.4-IOS record (read back from the store)",
                "expectedExit": 0, "countsAsEvidence": True,
                "producer": {"key": key, "coverage": "registered-store", "record": prod_rel[key],
                             "sha256": sha256(prod_text[key])},
                "consumers": {n: [{**row(TICKET, published[TICKET], ""),
                                   "coverage": "registered-store (rehearsal publish)"}] for n in names},
                **g, "pass": judged(g, 0, None, names)})
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    schema = "schemas/chunked-aead-v1.json"
    receipts = {
        "ticket": TICKET,
        "role": "producer of 2 contracts (expectation-fixture consumers) and consumer of 9",
        "baseRevision": head.strip() if rc == 0 else None,
        "generatedBy": SCRIPT,
        "generator": {"record": SCRIPT, "sha256": sha256((root / SCRIPT).read_bytes())},
        "command": "python3 <gantry>/.claude/skills/run-ticket-lane/engine/contract_gate.py <isolated>/instance "
                   "<ticket> --worktree <proposal dir>; publish: <isolated>/instance-publish "
                   f"{TICKET} --worktree <worktree> --publish",
        "engine": [{"file": f, "sha256": sha256((engine / f).read_bytes())} for f in ENGINE_FILES],
        "candidate": {"key": TICKET, "coverage": "implemented-candidate-proposal", "record": CANDIDATE,
                      "sha256": sha256(cand_text)},
        "expectationFixtures": [{"key": k, "coverage": "expectation-fixture", "record": p,
                                 "sha256": sha256(fix_text[k]), "inStories": resolved["inStories"].get(k)}
                                for k, p in FIXTURES.items()],
        "assignedContracts": [{"name": n, "producer": TICKET, "consumer": c, "consumerCoverage": "expectation-fixture"}
                              for n, c in EXPOSES.items()]
        + [{"name": n, "producer": k, "consumer": TICKET, "consumerCoverage": "implemented-candidate-proposal"}
           for k, ns in PRODUCERS.items() for n in ns],
        "producerRecords": [{"key": k, "record": prod_rel[k], "sha256": sha256(prod_text[k])} for k in PRODUCERS],
        "referencedFiles": [{"file": f"contracts/{schema}", "referencedBy": "MSGR-5.5-IOS chunked-aead-v1 spec.path",
                             "storeSha256": sha256((instance / "contracts" / schema).read_bytes()),
                             "worktreeSha256": sha256((root / "contracts" / schema).read_bytes())}],
        "referencedFilesNote": "the candidate references no schema or operation file (all its contracts are type: "
                               "mock); chunked-aead-v1's consumer requires no wire facts, so only its field names "
                               "are compared — the AEAD itself is pinned by AttachmentCipherTests",
        "enumNote": "MSGR-9.2-ANDROID's stored archive records publish no enum, so the candidate's dependsOn enum "
                    "assertions (archive-header.tier, archive-conversation.kind, archive-message.status) are SKIPPED "
                    "by the mock checker against today's store; the enum scenarios show what happens once Android "
                    "publishes one",
        "isolatedStore": {"publishedRecords": store,
                          "added": [{"record": CANDIDATE, "as": CANDIDATE}]
                          + [{"record": p, "as": f"contracts/{slug_of(k)}.yaml"} for k, p in FIXTURES.items()]},
        "resolved": resolved["names"],
        "scenarios": scenarios,
        "allPass": all(s["pass"] for s in scenarios),
    }
    out = root / RECEIPTS
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(receipts, indent=2) + "\n", encoding="utf-8")
    for s in scenarios:
        print(f"{'ok' if s['pass'] else 'FAIL'} - {s['scenario']}: exit {s['exit']} (want {s['expectedExit']})")
    return 0 if receipts["allPass"] else 1


if __name__ == "__main__":
    os.environ.setdefault("PYTHONDONTWRITEBYTECODE", "1")
    sys.exit(main())

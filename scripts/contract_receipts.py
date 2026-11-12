#!/usr/bin/env python3
"""Contract-gate receipts for MSGR-6.5-IOS (Add members), the CONSUMER of three published interfaces.

Usage: python3 scripts/contract_receipts.py --kit <gantry checkout> --instance <MSGR board dir>

contracts/msgr-6-5-ios.yaml exposes nothing; it depends on
  - msgr-server-patch-group-request-v1  and  msgr-server-group-record-response-v1  (producer MSGR-1.14-SERVER)
  - content-document-group-key                                                   (producer MSGR-6.2-ANDROID)
A gate run of THIS ticket checks nothing (no exposes), so the evidence is each upstream PRODUCER's
contract_gate.py run against this round's candidate consumer record:

  1. An ISOLATED copy of the instance (config, normalized stories/dependencies, the whole contract store;
     never the live store) gets this worktree's contracts/msgr-6-5-ios.yaml as the
     `implemented-candidate-proposal` consumer. Every other consumer the lane resolves is labelled
     `registered-store`; no expectation fixture is used.
  2. For each producer, its STORED record is replayed unchanged (`--worktree` = a private dir holding exactly
     the stored bytes): exit 0, and the lane's own reader (Lane.consumers_of) must list MSGR-6.5-IOS.
  3. Deliberate edits (MUTATIONS below) of the producer record and of the candidate consumer record — a
     required-field removal, wire-name mismatches, and the enum / optional / nullable boundaries of
     members.role, permissions.*, members, permissions, stateCiphertext, inviteLinkApproval and the groupKey
     key, plus unverifiable groupKey assertions (a missing and a malformed producer wire entry). Each states
     its expected exit, severity and exact breaking consumers. Response role expansion breaks MSGR-6.5-IOS
     (members.role is strict: a dropped unknown-role row marks the caller as left or a member as departed).
     Expansion of each response permission passes for iOS only through its accepted-risk coercesUnknown (the
     whole, possibly stale, stored permissions object is kept), and breaks registered MSGR-6.4-ANDROID.
     Narrowing any response enum is non-blocking with
     severity `dangerous`. PATCH enum assertions remain strict. Exit 2 means could not run, never compatibility.
  4. A `--publish` of MSGR-6.5-IOS on a SECOND isolated copy, read back through Lane.contract and compared
     with the candidate, then both producers re-gated against that stored record. All consumers resolved after
     publication are labelled `registered-store`, with the published iOS bytes hashed from the read-back.

Every receipt carries SHA-256 hashes of the exact producer record, consumer records and engine files that
were checked (mock contracts reference no schema file; `referencedFiles` says so). The real publication is
the workflow's Contracts step; this script never writes the live store. Writes
docs/evidence/msgr-6-5-ios/contract-receipts.json (no host path retained), which
Tests/MsgrProtocolTests/GroupContractReceiptsTests.swift pins to the current contract and script bytes.
Exit 0 only when every scenario passed.
"""
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

TICKET = "MSGR-6.5-IOS"
CANDIDATE = "contracts/msgr-6-5-ios.yaml"
RECEIPTS = "docs/evidence/msgr-6-5-ios/contract-receipts.json"
SCRIPT = "scripts/contract_receipts.py"
ENGINE_FILES = ("contract_gate.py", "contract_checkers.py", "lane_contracts.py", "lane_lib.py")

PRODUCERS = {
    "MSGR-1.14-SERVER": {
        "record": "contracts/msgr-1-14-server.yaml",
        "names": ["msgr-server-patch-group-request-v1", "msgr-server-group-record-response-v1"],
    },
    "MSGR-6.2-ANDROID": {
        "record": "contracts/msgr-6-2-android.yaml",
        "names": ["content-document-group-key"],
    },
}

BOTH_CONSUMERS = ["MSGR-6.4-ANDROID", TICKET]
RESPONSE = "msgr-server-group-record-response-v1"
PERMISSION_FIELDS = ("addMembers", "sendMessages", "editInfo", "pinMessages")

_PENDING_THEN_RECORD_PERMISSIONS = (
    "        - member\n        - pending\n      permissions:\n        name: permissions\n"
    "        nullable: false\n        optional: false\n")
_PENDING_THEN_PATCH_PERMISSIONS = (
    "        - member\n        - pending\n      permissions:\n        name: permissions\n"
    "        nullable: false\n        optional: true\n")
_RECORD_STATE_AND_APPROVAL = (
    "      stateCiphertext:\n        name: stateCiphertext\n        nullable: false\n        optional: false\n"
    "      inviteLinkApproval:\n        name: inviteLinkApproval\n        nullable: false\n        optional: false\n")
_PATCH_PIN_THEN_STATE = (
    "      permissions.pinMessages:\n        name: pinMessages\n        nullable: false\n        optional: false\n"
    "        enum:\n        - admins\n        - members\n      stateCiphertext:\n        name: stateCiphertext\n"
    "        nullable: false\n        optional: true\n")

# content-document-group-key's last two wire entries, scoped to that interface.
_GROUP_KEY_KEY_THEN_REVISION = (
    "      key:\n        name: key\n        nullable: false\n        optional: false\n"
    "      revision:\n        name: revision\n        nullable: false\n        optional: false\n")
_GROUP_KEY_KIND = (
    "      kind:\n        name: kind\n        nullable: false\n        optional: false\n"
    "      groupId:\n        name: groupId\n        nullable: false\n        optional: false\n      key:\n")

# side: "producer" edits the producer's stored record; "consumer" edits this round's candidate.
# Each `from` must occur exactly once in the named interface of the edited text.
MUTATIONS = [
    {"scenario": "required-field removal (group record response drops stateCiphertext)",
     "side": "producer", "producer": "MSGR-1.14-SERVER", "contract": "msgr-server-group-record-response-v1",
     "expectedExit": 1, "expectedSeverity": "breaking", "expectedBreakingConsumers": BOTH_CONSUMERS,
     "from": "    - stateCiphertext\n    - inviteLinkApproval\n    wire:\n      id:\n",
     "to": "    - inviteLinkApproval\n    wire:\n      id:\n"},
    {"scenario": "wire-name mismatch (PATCH inviteLinkApproval serialized as invite_link_approval)",
     "side": "producer", "producer": "MSGR-1.14-SERVER", "contract": "msgr-server-patch-group-request-v1",
     "expectedExit": 1, "expectedSeverity": "breaking", "expectedBreakingConsumers": BOTH_CONSUMERS,
     "from": "      inviteLinkApproval:\n        name: inviteLinkApproval\n        nullable: false\n        optional: true\n",
     "to": "      inviteLinkApproval:\n        name: invite_link_approval\n        nullable: false\n        optional: true\n"},
    {"scenario": "enum boundary (group record members.role gains owner; iOS drops unknown-role rows, so its own "
                 "row reads as left and known members as departed)",
     "side": "producer", "producer": "MSGR-1.14-SERVER", "contract": RESPONSE,
     "field": "members.role", "enumChange": "expansion",
     "expectedExit": 1, "expectedSeverity": "breaking", "expectedBreakingConsumers": [TICKET],
     "from": _PENDING_THEN_RECORD_PERMISSIONS,
     "to": _PENDING_THEN_RECORD_PERMISSIONS.replace("        - pending\n", "        - pending\n        - owner\n")},
    {"scenario": "enum boundary (PATCH permissions.pinMessages gains owners)",
     "side": "producer", "producer": "MSGR-1.14-SERVER", "contract": "msgr-server-patch-group-request-v1",
     "expectedExit": 1, "expectedSeverity": "breaking", "expectedBreakingConsumers": [TICKET],
     "from": _PATCH_PIN_THEN_STATE,
     "to": _PATCH_PIN_THEN_STATE.replace("        - members\n", "        - members\n        - owners\n")},
    {"scenario": "enum boundary, narrower producer (group record members.role stops emitting pending): "
                 "non-blocking, severity dangerous",
     "side": "producer", "producer": "MSGR-1.14-SERVER", "contract": RESPONSE,
     "field": "members.role", "enumChange": "narrowing",
     "expectedExit": 0, "expectedSeverity": "dangerous", "expectedBreakingConsumers": [],
     "from": _PENDING_THEN_RECORD_PERMISSIONS,
     "to": _PENDING_THEN_RECORD_PERMISSIONS.replace("        - pending\n", "")},
    {"scenario": "optional boundary (group record permissions becomes optional; iOS decodes it as required)",
     "side": "producer", "producer": "MSGR-1.14-SERVER", "contract": "msgr-server-group-record-response-v1",
     "expectedExit": 1, "expectedSeverity": "breaking", "expectedBreakingConsumers": BOTH_CONSUMERS,
     "from": _PENDING_THEN_RECORD_PERMISSIONS,
     "to": _PENDING_THEN_RECORD_PERMISSIONS.replace("optional: false\n", "optional: true\n")},
    {"scenario": "optional boundary (group record stateCiphertext and inviteLinkApproval become optional)",
     "side": "producer", "producer": "MSGR-1.14-SERVER", "contract": "msgr-server-group-record-response-v1",
     "expectedExit": 1, "expectedSeverity": "breaking", "expectedBreakingConsumers": BOTH_CONSUMERS,
     "from": _RECORD_STATE_AND_APPROVAL,
     "to": _RECORD_STATE_AND_APPROVAL.replace("optional: false\n", "optional: true\n")},
    {"scenario": "nullable boundary (group record id nullable)",
     "side": "producer", "producer": "MSGR-1.14-SERVER", "contract": "msgr-server-group-record-response-v1",
     "expectedExit": 1, "expectedSeverity": "breaking", "expectedBreakingConsumers": BOTH_CONSUMERS,
     "from": "      id:\n        name: id\n        nullable: false\n",
     "to": "      id:\n        name: id\n        nullable: true\n"},
    {"scenario": "required-field removal (groupKey document drops key)",
     "side": "producer", "producer": "MSGR-6.2-ANDROID", "contract": "content-document-group-key",
     "expectedExit": 1, "expectedSeverity": "breaking", "expectedBreakingConsumers": BOTH_CONSUMERS,
     "from": "    - kind\n    - groupId\n    - key\n    - revision\n",
     "to": "    - kind\n    - groupId\n    - revision\n"},
    {"scenario": "wire-name mismatch (groupKey groupId serialized as group_id)",
     "side": "producer", "producer": "MSGR-6.2-ANDROID", "contract": "content-document-group-key",
     "expectedExit": 1, "expectedSeverity": "breaking", "expectedBreakingConsumers": BOTH_CONSUMERS,
     "from": "      groupId:\n        name: groupId\n        nullable: false\n        optional: false\n      key:\n",
     "to": "      groupId:\n        name: group_id\n        nullable: false\n        optional: false\n      key:\n"},
    {"scenario": "nullable boundary (groupKey key becomes nullable; iOS decodes it as non-null)",
     "side": "producer", "producer": "MSGR-6.2-ANDROID", "contract": "content-document-group-key",
     "expectedExit": 1, "expectedSeverity": "breaking", "expectedBreakingConsumers": BOTH_CONSUMERS,
     "from": _GROUP_KEY_KEY_THEN_REVISION,
     "to": _GROUP_KEY_KEY_THEN_REVISION.replace("nullable: false\n", "nullable: true\n", 1)},
    {"scenario": "optional boundary (groupKey key becomes optional; iOS requires it present)",
     "side": "producer", "producer": "MSGR-6.2-ANDROID", "contract": "content-document-group-key",
     "expectedExit": 1, "expectedSeverity": "breaking", "expectedBreakingConsumers": BOTH_CONSUMERS,
     "from": _GROUP_KEY_KEY_THEN_REVISION,
     "to": _GROUP_KEY_KEY_THEN_REVISION.replace("optional: false\n", "optional: true\n", 1)},
    {"scenario": "unverifiable assertion (groupKey producer publishes no wire entry for revision, which the "
                 "candidate asserts): could not run, exit 2, never a pass",
     "side": "producer", "producer": "MSGR-6.2-ANDROID", "contract": "content-document-group-key",
     "expectedExit": 2, "expectedSeverity": "unknown", "expectedBreakingConsumers": [],
     "from": _GROUP_KEY_KEY_THEN_REVISION,
     "to": _GROUP_KEY_KEY_THEN_REVISION.replace(
         "      revision:\n        name: revision\n        nullable: false\n        optional: false\n", "")},
    {"scenario": "unverifiable assertion (groupKey producer's kind wire entry is malformed): could not run, "
                 "exit 2, never a pass",
     "side": "producer", "producer": "MSGR-6.2-ANDROID", "contract": "content-document-group-key",
     "expectedExit": 2, "expectedSeverity": "unknown", "expectedBreakingConsumers": [],
     "from": _GROUP_KEY_KIND,
     "to": _GROUP_KEY_KIND.replace(
         "      kind:\n        name: kind\n        nullable: false\n        optional: false\n", "      kind: string\n")},
    {"scenario": "consumer enum boundary (candidate PATCH members.role drops pending, which the server accepts "
                 "and iOS sends)",
     "side": "consumer", "producer": "MSGR-1.14-SERVER", "contract": "msgr-server-patch-group-request-v1",
     "expectedExit": 1, "expectedSeverity": "breaking", "expectedBreakingConsumers": [TICKET],
     "from": _PENDING_THEN_PATCH_PERMISSIONS,
     "to": _PENDING_THEN_PATCH_PERMISSIONS.replace("        - pending\n", "")},
    {"scenario": "consumer optional boundary (candidate asserts PATCH stateCiphertext is never omitted)",
     "side": "consumer", "producer": "MSGR-1.14-SERVER", "contract": "msgr-server-patch-group-request-v1",
     "expectedExit": 1, "expectedSeverity": "breaking", "expectedBreakingConsumers": [TICKET],
     "from": "      stateCiphertext:\n        name: stateCiphertext\n        nullable: false\n        optional: true\n",
     "to": "      stateCiphertext:\n        name: stateCiphertext\n        nullable: false\n        optional: false\n"},
    {"scenario": "consumer wire-name mismatch (candidate decodes the record's inviteLinkApproval as "
                 "invite_link_approval)",
     "side": "consumer", "producer": "MSGR-1.14-SERVER", "contract": "msgr-server-group-record-response-v1",
     "expectedExit": 1, "expectedSeverity": "breaking", "expectedBreakingConsumers": [TICKET],
     "from": "      inviteLinkApproval:\n        name: inviteLinkApproval\n        nullable: false\n        optional: false\n",
     "to": "      inviteLinkApproval:\n        name: invite_link_approval\n        nullable: false\n        optional: false\n"},
]

# Each permission is mutated independently; PATCH has the same wire entries and must not change here.
for field in PERMISSION_FIELDS:
    wire = (f"      permissions.{field}:\n        name: {field}\n"
            "        nullable: false\n        optional: false\n        enum:\n        - admins\n        - members\n")
    MUTATIONS.extend([
        {"scenario": f"enum boundary (group record permissions.{field} gains owners; iOS keeps stale stored "
                     "permissions, an accepted risk)",
         "side": "producer", "producer": "MSGR-1.14-SERVER", "contract": RESPONSE,
         "field": f"permissions.{field}", "enumChange": "expansion",
         "expectedExit": 1, "expectedSeverity": "breaking", "expectedBreakingConsumers": ["MSGR-6.4-ANDROID"],
         "from": wire, "to": wire + "        - owners\n"},
        {"scenario": f"enum boundary, narrower producer (group record permissions.{field} stops emitting members): "
                     "non-blocking, severity dangerous",
         "side": "producer", "producer": "MSGR-1.14-SERVER", "contract": RESPONSE,
         "field": f"permissions.{field}", "enumChange": "narrowing",
         "expectedExit": 0, "expectedSeverity": "dangerous", "expectedBreakingConsumers": [],
         "from": wire, "to": wire.replace("        - members\n", "")},
    ])


def sha256(data):
    return hashlib.sha256(data if isinstance(data, bytes) else data.encode("utf-8")).hexdigest()


def mutate(text, old, new):
    at = text.find(old)
    if at < 0 or text.find(old, at + 1) >= 0:
        raise SystemExit(f"mutation target not unique: {old!r}")
    return text[:at] + new + text[at + len(old):]


def mutate_interface(text, name, old, new):
    """Select one interface before enforcing a unique wire-field mutation target."""
    header = f"- name: {name}\n"
    start = text.find(header)
    if start < 0 or text.find(header, start + len(header)) >= 0:
        raise SystemExit(f"interface mutation target not unique: {name}")
    end = text.find("\n- name: ", start + len(header))
    if end < 0:
        end = len(text)
    else:
        end += 1
    return text[:start] + mutate(text[start:end], old, new) + text[end:]


def matches_verdict(result, expected_exit, expected_severity, expected_breaking_consumers=()):
    verdict = result["verdict"] or {}
    return (result["exit"] == expected_exit
            and verdict.get("severity") == expected_severity
            and verdict.get("error") is (expected_exit == 2)
            and verdict.get("breaking") is (expected_exit == 1)
            and sorted(verdict.get("breaking_consumers", [])) == sorted(expected_breaking_consumers))


def run(argv):
    r = subprocess.run(argv, capture_output=True, text=True, timeout=180)
    return r.returncode, r.stdout, r.stderr


def store_records(instance):
    out = []
    for p in sorted((Path(instance) / "contracts").glob("*.yaml")):
        text = p.read_text(encoding="utf-8")
        key = next((ln.split(":", 1)[1].strip() for ln in text.splitlines() if ln.startswith("key: ")), None)
        out.append({"file": f"contracts/{p.name}", "key": key, "sha256": sha256(text)})
    return out


def isolate(instance, dest, candidates):
    """A private copy of the instance: config, normalized stories/dependencies, the whole contract store."""
    for sub in ("impl", "normalized"):
        (dest / sub).mkdir(parents=True, exist_ok=True)
    for rel in ("config.json", "impl/config.json", "normalized/stories.yaml", "normalized/dependencies.yaml"):
        shutil.copyfile(Path(instance) / rel, dest / rel)
    shutil.copytree(Path(instance) / "contracts", dest / "contracts",
                    ignore=shutil.ignore_patterns("contracts.lock*", ".*.tmp"))
    for name, text in candidates:
        (dest / "contracts" / name).write_text(text, encoding="utf-8")


def resolve(engine, instance, names, read_back=None):
    """Lane.consumers_of / producers_of (and optionally Lane.contract(read_back)) over an isolated store,
    in a subprocess so the lane's module state never leaks into this one."""
    code = (
        "import json, sys\n"
        "sys.path.insert(0, sys.argv[1])\n"
        "from lane_lib import Lane\n"
        "lane = Lane(sys.argv[2])\n"
        "rb, names = sys.argv[3], sys.argv[4:]\n"
        "out = {'names': {n: {'consumers': [c['key'] for c in lane.consumers_of(n)],\n"
        "                     'producers': sorted(p['key'] for p in lane.producers_of(n))} for n in names}}\n"
        "if rb: out['record'] = lane.contract(rb)\n"
        "print(json.dumps(out, sort_keys=True))\n")
    rc, out, err = run([sys.executable, "-c", code, str(engine), str(instance), read_back or "", *names])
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
    kit = Path(arg("--kit")).resolve()
    instance = Path(arg("--instance")).resolve()
    root = Path(__file__).resolve().parent.parent
    engine = kit / ".claude/skills/run-ticket-lane/engine"
    gate = engine / "contract_gate.py"
    candidate = (root / CANDIDATE).read_text(encoding="utf-8")
    store = store_records(instance)
    if any(r["key"] == TICKET for r in store):
        raise SystemExit(f"{TICKET} already has a published record: label it registered-store, not a candidate")
    producer_text = {k: (instance / v["record"]).read_text(encoding="utf-8") for k, v in PRODUCERS.items()}
    all_names = [n for v in PRODUCERS.values() for n in v["names"]]
    rc, head, _ = run(["git", "-C", str(root), "rev-parse", "HEAD"])
    base_revision = head.strip() if rc == 0 else None

    tmp = Path(tempfile.mkdtemp(prefix=".contract-receipts-", dir=str(root))).resolve()

    def scrub(text):
        for path, label in ((str(tmp), "<isolated>"), (str(root), "<worktree>"), (str(kit), "<gantry>"),
                            (str(instance), "<instance>")):
            text = text.replace(path, label)
        return text

    def gate_run(inst, key, worktree, extra=()):
        rc, out, err = run([sys.executable, str(gate), str(inst), key, "--worktree", str(worktree), *extra])
        try:
            verdict = json.loads(scrub(out))
        except ValueError:
            verdict = None
        return {"exit": rc, "verdict": verdict, "stderr": scrub(err)[-2000:]}

    def producer_dir(name, key, text):
        wt = tmp / name
        (wt / "contracts").mkdir(parents=True, exist_ok=True)
        (wt / PRODUCERS[key]["record"]).write_text(text, encoding="utf-8")
        return wt

    def coverage(resolved, names, consumer_text, published=False):
        cov = {}
        for n in names:
            rows = []
            for k in resolved["names"][n]["consumers"]:
                if k == TICKET:
                    rows.append({"key": k, "coverage": "registered-store" if published
                                 else "implemented-candidate-proposal", "record": CANDIDATE,
                                 "sha256": sha256(consumer_text)})
                else:
                    st = next((r for r in store if r["key"] == k), None)
                    if st is None:
                        raise SystemExit(f"{n}: resolved consumer {k} has no registered record")
                    rows.append({"key": k, "coverage": "registered-store",
                                 "record": st["file"], "sha256": st["sha256"]})
            cov[n] = rows
        return cov

    def checked_all(verdict, names):
        details = (verdict or {}).get("details") or []
        return all(any(c.get("name") == n for c in (verdict or {}).get("contracts") or []) for n in names) \
            and not any(d.startswith(f"{n}: no consumers") for n in names for d in details)

    scenarios = []
    try:
        iso = tmp / "instance"
        isolate(instance, iso, [(Path(CANDIDATE).name, candidate)])
        resolved = resolve(engine, iso, all_names)
        for key, spec in PRODUCERS.items():
            for n in spec["names"]:
                got = resolved["names"][n]
                if TICKET not in got["consumers"] or got["producers"] != [key]:
                    raise SystemExit(f"{n}: lane resolves producers {got['producers']} consumers "
                                     f"{got['consumers']}, expected producer {key} consumed by {TICKET}")

        # 2. compatible pairs: each producer's stored record vs this round's candidate
        for key, spec in PRODUCERS.items():
            r = gate_run(iso, key, producer_dir(f"stored-{slug_of(key)}", key, producer_text[key]))
            v = r["verdict"] or {}
            scenarios.append({
                "scenario": f"compatible: stored {key} record vs the implemented candidate",
                "expectedExit": 0, "expectedSeverity": "safe", "expectedBreakingConsumers": [],
                "countsAsEvidence": True,
                "producer": {"key": key, "source": "registered-store", "record": spec["record"],
                             "sha256": sha256(producer_text[key])},
                "consumers": coverage(resolved, spec["names"], candidate), **r,
                "pass": matches_verdict(r, 0, "safe") and checked_all(v, spec["names"])})

        # 3. deliberate mutations, each against its own isolated store
        for i, m in enumerate(MUTATIONS):
            key = m["producer"]
            names = PRODUCERS[key]["names"]
            if m["contract"] not in names:
                raise SystemExit(f"{m['scenario']}: {m['contract']} is not produced by {key}")
            if m["side"] == "producer":
                ptext = mutate_interface(producer_text[key], m["contract"], m["from"], m["to"])
                ctext = candidate
                inst = iso
            else:
                ptext = producer_text[key]
                ctext = mutate_interface(candidate, m["contract"], m["from"], m["to"])
                inst = tmp / f"instance-consumer-mutant-{i}"
                isolate(instance, inst, [(Path(CANDIDATE).name, ctext)])
            r = gate_run(inst, key, producer_dir(f"mutant-{i}", key, ptext))
            v = r["verdict"] or {}
            ok = matches_verdict(r, m["expectedExit"], m["expectedSeverity"], m["expectedBreakingConsumers"])
            if m["expectedExit"] == 2:
                ok = ok and any(m["contract"] in d and "could not run" in d and TICKET in d
                                for d in v.get("details") or [])
            scenarios.append({
                "scenario": m["scenario"], "expectedExit": m["expectedExit"],
                "expectedSeverity": m["expectedSeverity"], "expectedBreakingConsumers": m["expectedBreakingConsumers"],
                "countsAsEvidence": True,
                "producer": {"key": key, "source": "mutant-of-stored-record" if m["side"] == "producer"
                             else "registered-store", "record": PRODUCERS[key]["record"], "sha256": sha256(ptext)},
                "mutated": {"side": m["side"], "contract": m["contract"], "from": m["from"], "to": m["to"]},
                **({"enumField": m["field"], "enumChange": m["enumChange"]} if "field" in m else {}),
                "consumers": coverage(resolved, names, ctext), **r,
                "pass": ok and checked_all(v, names)})

        # 4. publish rehearsal on a second isolated copy (no candidate pre-placed), read back, re-gate
        pub = tmp / "instance-publish"
        isolate(instance, pub, [])
        r = gate_run(pub, TICKET, root, ["--publish"])
        stored_path = pub / CANDIDATE
        stored_text = stored_path.read_text(encoding="utf-8") if stored_path.exists() else None
        back = resolve(engine, pub, all_names, read_back=TICKET)
        expected = resolve_yaml(engine, candidate)
        after = store_records(pub)
        untouched = all(any(a["file"] == s["file"] and a["sha256"] == s["sha256"] for a in after) for s in store)
        scenarios.append({
            "scenario": "contract_gate.py --publish of the candidate on an isolated copy of the store, read back",
            "expectedExit": 0, "expectedSeverity": "safe", "expectedBreakingConsumers": [], "countsAsEvidence": True,
            "consumer": {"key": TICKET, "source": "implemented-candidate-proposal", "record": CANDIDATE,
                         "sha256": sha256(candidate)}, **r,
            "readBack": {"record": CANDIDATE, "sha256": sha256(stored_text) if stored_text is not None else None,
                         "recordEqualsCandidate": back.get("record") == expected,
                         "consumerOf": {n: back["names"][n]["consumers"] for n in all_names},
                         "otherRecordsUnchanged": untouched},
            "pass": matches_verdict(r, 0, "safe") and (r["verdict"] or {}).get("published") is True
            and stored_text is not None
            and back.get("record") == expected and untouched
            and all(TICKET in back["names"][n]["consumers"] for n in all_names)})
        for key, spec in PRODUCERS.items():
            g = gate_run(pub, key, producer_dir(f"republish-{slug_of(key)}", key, producer_text[key]))
            v = g["verdict"] or {}
            scenarios.append({
                "scenario": f"stored {key} record vs the PUBLISHED MSGR-6.5-IOS record (read back from the store)",
                "expectedExit": 0, "expectedSeverity": "safe", "expectedBreakingConsumers": [], "countsAsEvidence": True,
                "producer": {"key": key, "source": "registered-store", "record": spec["record"],
                             "sha256": sha256(producer_text[key])},
                "consumers": coverage(back, spec["names"], stored_text or "", published=True),
                **g,
                "pass": matches_verdict(g, 0, "safe") and checked_all(v, spec["names"])})
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    receipts = {
        "ticket": TICKET,
        "role": "consumer (exposes nothing)",
        "baseRevision": base_revision,
        "generatedBy": SCRIPT,
        "generator": {"record": SCRIPT, "sha256": sha256((root / SCRIPT).read_bytes())},
        "command": "python3 <gantry>/.claude/skills/run-ticket-lane/engine/contract_gate.py <isolated>/instance "
                   "<producer key> --worktree <stored|mutant producer record>; publish: <isolated>/instance-publish "
                   f"{TICKET} --worktree <worktree> --publish",
        "engine": [{"file": f, "sha256": sha256((engine / f).read_bytes())} for f in ENGINE_FILES],
        "candidateConsumer": {"key": TICKET, "coverage": "implemented-candidate-proposal", "record": CANDIDATE,
                              "sha256": sha256(candidate)},
        "assignedContracts": [{"name": n, "producer": k} for k, v in PRODUCERS.items() for n in v["names"]],
        "producerRecords": [{"key": k, "record": v["record"], "sha256": sha256(producer_text[k])}
                            for k, v in PRODUCERS.items()],
        "referencedFiles": [],
        "referencedFilesNote": "all three contracts are type: mock; neither the producer records nor the candidate "
                               "reference a schema or operation file, so there is no schema to hash",
        "isolatedStore": {"publishedRecords": store, "candidates": [{"record": CANDIDATE, "as": CANDIDATE}]},
        "resolved": resolved["names"],
        "scenarios": scenarios,
        "allPass": all(s["pass"] for s in scenarios),
    }
    out = root / RECEIPTS
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(receipts, indent=2, sort_keys=False) + "\n", encoding="utf-8")
    for s in scenarios:
        print(f"{'ok' if s['pass'] else 'FAIL'} - {s['scenario']}: exit {s['exit']} (want {s['expectedExit']})")
    return 0 if receipts["allPass"] else 1


def slug_of(key):
    return key.lower().replace(".", "-")


def resolve_yaml(engine, text):
    """The candidate parsed by the lane's own YAML reader, for the read-back comparison."""
    code = ("import json, sys\nsys.path.insert(0, sys.argv[1])\nfrom lane_lib import yaml_load\n"
            "print(json.dumps(yaml_load(sys.stdin.read()), sort_keys=True))\n")
    r = subprocess.run([sys.executable, "-c", code, str(engine)], input=text, capture_output=True, text=True,
                       timeout=60)
    if r.returncode != 0:
        raise SystemExit(f"yaml parse failed: {r.stderr[-2000:]}")
    return json.loads(r.stdout)


if __name__ == "__main__":
    os.environ.setdefault("PYTHONDONTWRITEBYTECODE", "1")
    sys.exit(main())

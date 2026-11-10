#!/usr/bin/env python3
"""MSGR-18.5-IOS AC7 / AC8 evidence: the kit's contract_gate.py, run on ISOLATED copies of the MSGR contract store,
for both of this ticket's blackboard roles. Writes docs/evidence/msgr-18-5-ios/contract-gate/contract-receipts.json,
pinned by Tests/MsgrProtocolTests/NicknameContractReceiptsTests.swift.

Usage (cwd = the worktree root):
    python3 docs/evidence/msgr-18-5-ios/contract-gate/run_contract_gate_receipts.py [--kit <gantry root>]
        [--board <MSGR board dir>]
Defaults: the kit is the checkout this worktree lives in (<kit>/subprojects/repos/.worktrees/<wt>), the board is
<kit>/subprojects/boards/MSGR. The board is only READ; every gate run happens on a fresh copy under a private temp
directory inside the worktree, deleted on exit, and the receipts keep no host path.

1. PRODUCER role — exposes msgr-nickname-sync-v1. Every registered downstream consumer participates. An explicitly
   labelled `expectation-fixture` (FIXTURE_KEY, mirroring every field and wire fact) also pins the deliberate breaks;
   when no downstream consumer is registered, it is the only consumer and proves expected compatibility only.
   THIS round's candidate producer
   (contracts/msgr-18-5-ios.yaml) is gated against it: green (exit 0), a required-field removal and a wire-name
   mismatch (exit 1 naming the fixture consumer), the real nullable / optional / enum boundaries (exit 1), and an
   unverifiable assertion (exit 2, never a pass). An expectation fixture proves expected compatibility only; it is
   never claimed as live consumer coverage.
2. CONSUMER role — dependsOn msgr-linked-account-state-v1 (producer MSGR-7.5-IOS). The upstream producer's STORED
   record (unchanged) is gated against this round's candidate consumer, placed in the isolated store and labelled
   `implemented-candidate-proposal`; every other consumer the lane resolves is `registered-store`. Deliberate breaks:
   the producer drops a field this candidate requires, and the candidate decodes a wire name the producer does not
   write (exit 1 naming MSGR-18.5-IOS).
3. PUBLISH rehearsal — contract_gate.py --publish of the unmutated candidate on a second isolated copy, then a
   read-back of the stored record and of the schema file it references.

Every scenario resolves its producer / name / consumer through the kit's own Lane readers (lane_lib.Lane) and is
rejected as a no-op unless the registered checker received that exact producer spec and those consumer requirements.
An observer records input hashes before calling the unchanged checker, including when it raises CouldNotRun.
Every receipt binds
sha256 hashes of the exact producer, consumer and schema bytes checked. Exit 0 only when every scenario passed.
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

KEY = "MSGR-18.5-IOS"
SLUG = "msgr-18-5-ios"
EXPOSED = "msgr-nickname-sync-v1"
CONSUMED = "msgr-linked-account-state-v1"
UPSTREAM = "MSGR-7.5-IOS"
UPSTREAM_SLUG = "msgr-7-5-ios"
SCHEMA = "schemas/linked-account-state-v1.json"
FIXTURE_KEY = "MSGR-12.11-DESKTOP-NICKNAME-FIXTURE"
FIXTURE_SLUG = "msgr-12-11-desktop-nickname-fixture"
CANDIDATE = f"contracts/{SLUG}.yaml"
RECEIPTS = "docs/evidence/msgr-18-5-ios/contract-gate/contract-receipts.json"
SCRIPT = "docs/evidence/msgr-18-5-ios/contract-gate/run_contract_gate_receipts.py"
COPIED = ("config.json", "impl/config.json", "normalized/stories.yaml", "normalized/dependencies.yaml")
ENGINE_FILES = ("contract_gate.py", "contract_checkers.py", "lane_contracts.py", "lane_lib.py")

# Run inside the gate's process. This only observes the registered checker: its implementation, return value and
# exceptions are unchanged. Hash the complete inputs, including consumer names, keys and exact requirements.
CHECKER_OBSERVER = (
    "import hashlib, json, runpy, sys\n"
    "from pathlib import Path\n"
    "sys.path.insert(0, sys.argv[1])\n"
    "import contract_checkers\n"
    "trace = Path(sys.argv[2])\n"
    "original = contract_checkers.CHECKERS['mock']\n"
    "calls = []\n"
    "def observe(spec, consumers, resolve):\n"
    "    inputs = {'spec': spec, 'consumers': sorted(consumers, key=lambda c: c['key'])}\n"
    "    digest = hashlib.sha256(json.dumps(inputs, sort_keys=True, separators=(',', ':')).encode()).hexdigest()\n"
    "    calls.append({'type': 'mock', 'inputSha256': digest,\n"
    "                  'registeredFunction': original.__module__ + '.' + original.__name__})\n"
    "    trace.write_text(json.dumps(calls), encoding='utf-8')\n"
    "    return original(spec, consumers, resolve)\n"
    "contract_checkers.CHECKERS['mock'] = observe\n"
    "sys.argv = sys.argv[3:]\n"
    "runpy.run_path(sys.argv[0], run_name='__main__')\n"
)


def sha(data):
    if isinstance(data, Path):
        data = data.read_bytes()
    return hashlib.sha256(data if isinstance(data, bytes) else data.encode("utf-8")).hexdigest()


def dump(record):
    return yaml.safe_dump(record, sort_keys=False, width=100)


def isolate(board, dest, extra=()):
    """A fresh private copy of the board: config, normalized stories / dependencies, the whole contract store."""
    shutil.rmtree(dest, ignore_errors=True)
    for rel in COPIED:
        src = board / rel
        if src.is_file():
            (dest / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(src, dest / rel)
    shutil.copytree(board / "contracts", dest / "contracts",
                    ignore=shutil.ignore_patterns("contracts.lock*", ".*.tmp"))
    for rel, text in extra:
        (dest / rel).parent.mkdir(parents=True, exist_ok=True)
        (dest / rel).write_text(text, encoding="utf-8")


def resolve(engine, instance, name, read_back=None):
    """Lane.producers_of / consumers_of (and Lane.contract(read_back)) in a subprocess, so the lane's module state
    never leaks between isolated stores."""
    code = (
        "import hashlib, json, sys\n"
        "sys.path.insert(0, sys.argv[1])\n"
        "from lane_lib import Lane\n"
        "lane = Lane(sys.argv[2])\n"
        "producers = lane.producers_of(sys.argv[3])\n"
        "consumers = sorted(lane.consumers_of(sys.argv[3]), key=lambda c: c['key'])\n"
        "out = {'producers': sorted(p['key'] for p in producers), 'consumers': [c['key'] for c in consumers]}\n"
        "if len(producers) == 1:\n"
        "    # contract_gate.py hands the checker dict(spec) with spec.setdefault('name', name); mirror it exactly.\n"
        "    spec = dict(producers[0].get('spec') or {})\n"
        "    spec.setdefault('name', sys.argv[3])\n"
        "    inputs = {'spec': spec,\n"
        "              'consumers': [c for c in consumers if c['key'] != producers[0]['key']]}\n"
        "    out['checkerInputSha256'] = hashlib.sha256(\n"
        "        json.dumps(inputs, sort_keys=True, separators=(',', ':')).encode()).hexdigest()\n"
        "if sys.argv[4]: out['record'] = lane.contract(sys.argv[4])\n"
        "print(json.dumps(out, sort_keys=True))\n")
    run = subprocess.run([sys.executable, "-c", code, str(engine), str(instance), name, read_back or ""],
                         capture_output=True, text=True, timeout=120, check=False)
    if run.returncode != 0:
        raise SystemExit(f"lane resolve failed: {run.stderr[-2000:]}")
    return json.loads(run.stdout)


def fixture(producer):
    """The expectation fixture: a consumer requiring every field and wire fact this producer publishes."""
    spec = next(e for e in producer["exposes"] if e["name"] == EXPOSED)["spec"]
    return {
        "key": FIXTURE_KEY,
        "note": "EXPECTATION FIXTURE written by MSGR-18.5-IOS for its own gate evidence: the shape a linked-device "
                "consumer of msgr-nickname-sync-v1 needs. Not a stored, registered or implemented record.",
        "exposes": [],
        "dependsOn": [{"name": EXPOSED, "requires": {"fields": list(spec["fields"]),
                                                     "wire": copy.deepcopy(spec["wire"])}}],
    }


def mutated(record, name, fn, role="exposes"):
    out = copy.deepcopy(record)
    if role == "exposes":
        fn(next(e for e in out["exposes"] if e["name"] == name)["spec"])
    else:
        fn(next(d for d in out["dependsOn"] if d["name"] == name)["requires"])
    return out


def producer_scenarios(producer):
    green = fixture(producer)
    out = [("green", "compatible: the candidate producer vs the expectation fixture", producer, green, 0)]

    def drop(spec):
        spec["fields"].remove("nicknameSync.nickname")
        del spec["wire"]["nicknameSync.nickname"]
    out.append(("breaking-required-field-removed", "the PRODUCER drops nicknameSync.nickname, which the consumer "
                "requires", mutated(producer, EXPOSED, drop), green, 1))

    renamed = mutated(green, EXPOSED, lambda r: r["wire"]["nicknameSync.peerAci"].update(name="peerACI"), "dependsOn")
    out.append(("breaking-wire-name-mismatch", "the consumer decodes nicknameSync.peerAci as `peerACI`", producer,
                renamed, 1))

    out.append(("boundary-nullable", "the producer marks nicknameSync.nickname nullable: true (a removal is \"\", "
                "never null); the consumer requires nullable: false",
                mutated(producer, EXPOSED, lambda s: s["wire"]["nicknameSync.nickname"].update(nullable=True)),
                green, 1))
    out.append(("boundary-optional", "the producer marks nicknameSync.timestamp optional: true; the consumer requires "
                "it present", mutated(producer, EXPOSED,
                                      lambda s: s["wire"]["nicknameSync.timestamp"].update(optional=True)),
                green, 1))
    enum = mutated(green, EXPOSED, lambda r: r["wire"]["nicknameSync.kind"].update(enum=["nickname"]), "dependsOn")
    out.append(("boundary-enum", "the consumer accepts only kind `nickname`; the producer writes `nicknameSync`",
                producer, enum, 1))

    def unverifiable(requires):
        requires["wire"]["nicknameSync.displayName"] = {"name": "displayName", "nullable": False, "optional": False}
    out.append(("unverifiable-wire-assertion", "the consumer asserts wire facts for nicknameSync.displayName, for "
                "which the producer publishes none: could not run, exit 2, never a pass", producer,
                mutated(green, EXPOSED, unverifiable, "dependsOn"), 2))
    return out


def consumer_scenarios(upstream, candidate):
    out = [("upstream-green", f"compatible: the stored {UPSTREAM} record vs this round's candidate consumer",
            upstream, candidate, 0)]

    def drop(spec):
        spec["fields"].remove("blockSync.blocked")
        del spec["wire"]["blockSync.blocked"]
    out.append(("upstream-breaking-required-field-removed", f"{UPSTREAM} drops blockSync.blocked, which the "
                "candidate requires", mutated(upstream, CONSUMED, drop), candidate, 1))
    out.append(("upstream-breaking-wire-name-mismatch", "the candidate decodes readSync.targetAuthorAci as "
                "`targetAuthorACI`", upstream,
                mutated(candidate, CONSUMED,
                        lambda r: r["wire"]["readSync.targetAuthorAci"].update(name="targetAuthorACI"), "dependsOn"),
                1))
    return out


def main():
    args = sys.argv[1:]

    def arg(flag):
        return args[args.index(flag) + 1] if flag in args and args.index(flag) + 1 < len(args) else None

    root = Path(__file__).resolve().parents[4]
    kit = Path(arg("--kit") or root.parents[3]).resolve()
    board = Path(arg("--board") or kit / "subprojects/boards/MSGR").resolve()
    engine = kit / ".claude/skills/run-ticket-lane/engine"
    gate = engine / "contract_gate.py"
    candidate_text = (root / CANDIDATE).read_text(encoding="utf-8")
    candidate = yaml.safe_load(candidate_text)
    schema = root / "contracts" / SCHEMA
    schema_bytes = schema.read_bytes()
    tmp = Path(tempfile.mkdtemp(prefix=".contract-receipts-", dir=str(root))).resolve()

    def scrub(text):
        for path, label in ((str(tmp), "<isolated>"), (str(root), "<worktree>"), (str(kit), "<gantry>"),
                            (str(board), "<board>")):
            text = text.replace(path, label)
        return text

    def gate_run(instance, key, worktree, publish=False):
        trace = instance / "checker-inputs.json"
        cmd = [sys.executable, "-c", CHECKER_OBSERVER, str(engine), str(trace), str(gate), str(instance), key,
               "--worktree", str(worktree)]
        if publish:
            cmd.append("--publish")
        run = subprocess.run(cmd, capture_output=True, text=True, timeout=180, check=False)
        try:
            verdict = json.loads(scrub(run.stdout))
        except ValueError:
            verdict = None
        if isinstance(verdict, dict):
            verdict["checkerInputs"] = json.loads(trace.read_text(encoding="utf-8")) if trace.is_file() else []
        return run.returncode, verdict, scrub(run.stderr)[-2000:]

    def scratch(name, files):
        wt = tmp / f"worktree-{name}"
        for rel, data in files:
            (wt / rel).parent.mkdir(parents=True, exist_ok=True)
            (wt / rel).write_bytes(data if isinstance(data, bytes) else data.encode("utf-8"))
        return wt

    def judge(code, verdict, expected, name, producer, consumer, resolved):
        verdict = verdict or {}
        checked = any(c.get("name") == name and c.get("type") == "mock"
                      for c in verdict.get("contracts") or [])
        observed = any(c.get("type") == "mock" and c.get("registeredFunction") == "contract_checkers.check_mock"
                       and c.get("inputSha256") == resolved.get("checkerInputSha256")
                       for c in verdict.get("checkerInputs") or [])
        no_op = (not checked or not observed or resolved["producers"] != [producer]
                 or consumer not in resolved["consumers"]
                 or any("no consumers" in d for d in verdict.get("details") or []))
        named = consumer in (verdict.get("breaking_consumers") or []) or any(
            consumer in d for d in verdict.get("details") or [])
        if expected == 1:
            ok = code == 1 and verdict.get("breaking") is True and named
        elif expected == 2:
            ok = code == 2 and verdict.get("breaking") is not True and named
        else:
            ok = code == 0 and verdict.get("breaking") is False and verdict.get("error") is not True
        return ok and not no_op, no_op, named

    def consumer_receipts(instance, resolved, candidate_source=None):
        records = {}
        for path in (instance / "contracts").glob("*.yaml"):
            record = yaml.safe_load(path.read_text(encoding="utf-8"))
            if isinstance(record, dict) and record.get("key"):
                records[record["key"]] = path
        out = []
        for key in resolved["consumers"]:
            path = records.get(key)
            if path is None:
                raise SystemExit(f"Lane resolved {key}, but its exact consumer record is missing")
            label = "expectation-fixture" if key == FIXTURE_KEY else "registered-store"
            if key == KEY:
                label = "implemented-candidate-proposal"
            receipt = {"key": key, "coverage": label,
                       "record": f"contracts/{path.name}", "sha256": sha(path)}
            if key == KEY:
                receipt["isUnmutatedCandidate"] = candidate_source is candidate
            out.append(receipt)
        return out

    scenarios = []
    try:
        # Freeze the selected published inputs once. Other lanes may publish while these scenarios run; every
        # deliberate mutation and the publish rehearsal must still refer to the same selected records and schemas.
        snapshot = tmp / "selected-store"
        isolate(board, snapshot)
        upstream_text = (snapshot / f"contracts/{UPSTREAM_SLUG}.yaml").read_text(encoding="utf-8")
        upstream = yaml.safe_load(upstream_text)
        upstream_schema = (snapshot / "contracts" / SCHEMA).read_bytes()
        store = sorted((snapshot / "contracts").glob("*.yaml"))
        # 1. producer role
        for run_name, mutation, producer, consumer, expected in producer_scenarios(candidate):
            iso = tmp / f"instance-{run_name}"
            consumer_text = dump(consumer)
            producer_text = candidate_text if producer is candidate else dump(producer)
            # Put the exact candidate in the isolated store as well as the gate worktree. Lane must resolve THIS
            # producer/name/consumer pair; an absent candidate producer is never evidence of compatibility.
            isolate(snapshot, iso, [(CANDIDATE, producer_text), (f"contracts/{FIXTURE_SLUG}.yaml", consumer_text)])
            wt = scratch(run_name, [(CANDIDATE, producer_text), (f"contracts/{SCHEMA}", schema_bytes)])
            resolved = resolve(engine, iso, EXPOSED)
            code, verdict, err = gate_run(iso, KEY, wt)
            ok, no_op, named = judge(code, verdict, expected, EXPOSED, KEY, FIXTURE_KEY, resolved)
            coverage = consumer_receipts(iso, resolved)
            scenarios.append({
                "role": "producer", "contract": EXPOSED, "run": run_name, "mutation": mutation,
                "expectedExit": expected, "exit": code, "verdict": verdict, "stderr": err,
                "producer": {"key": KEY, "source": "implemented-candidate-proposal" + (
                    "" if producer is candidate else " (deliberately mutated)"), "record": CANDIDATE,
                    "sha256": sha(producer_text), "isUnmutatedCandidate": producer is candidate},
                "consumers": coverage,
                "schema": {"record": f"contracts/{SCHEMA}", "sha256": sha(schema_bytes)},
                "resolved": resolved, "consumerNamedInVerdict": named, "rejectedAsNoOp": no_op,
                "countsAsLiveCoverage": expected == 0 and ok and any(
                    c["coverage"] == "registered-store" for c in coverage),
                "compatibilityPass": expected == 0 and ok, "pass": ok})

        # 2. consumer role
        for run_name, mutation, producer, consumer, expected in consumer_scenarios(upstream, candidate):
            iso = tmp / f"instance-{run_name}"
            consumer_text = candidate_text if consumer is candidate else dump(consumer)
            producer_text = upstream_text if producer is upstream else dump(producer)
            isolate(snapshot, iso, [(CANDIDATE, consumer_text), (f"contracts/{UPSTREAM_SLUG}.yaml", producer_text)])
            wt = scratch(run_name, [(f"contracts/{UPSTREAM_SLUG}.yaml", producer_text),
                                    (f"contracts/{SCHEMA}", upstream_schema)])
            resolved = resolve(engine, iso, CONSUMED)
            code, verdict, err = gate_run(iso, UPSTREAM, wt)
            ok, no_op, named = judge(code, verdict, expected, CONSUMED, UPSTREAM, KEY, resolved)
            coverage = consumer_receipts(iso, resolved, candidate_source=consumer)
            scenarios.append({
                "role": "consumer", "contract": CONSUMED, "run": run_name, "mutation": mutation,
                "expectedExit": expected, "exit": code, "verdict": verdict, "stderr": err,
                "producer": {"key": UPSTREAM, "source": "registered-store" + (
                    "" if producer is upstream else " (deliberately mutated)"),
                    "record": f"contracts/{UPSTREAM_SLUG}.yaml", "sha256": sha(producer_text)},
                "consumers": coverage,
                "schema": {"record": f"contracts/{SCHEMA}", "sha256": sha(upstream_schema)},
                "candidateSchema": {"record": f"contracts/{SCHEMA}", "sha256": sha(schema_bytes)},
                "resolved": resolved, "consumerNamedInVerdict": named, "rejectedAsNoOp": no_op,
                "compatibilityPass": expected == 0 and ok, "pass": ok})

        # 3. publish rehearsal
        inputs_unchanged = ((root / CANDIDATE).read_text(encoding="utf-8") == candidate_text
                            and schema.read_bytes() == schema_bytes)
        can_publish = all(s["pass"] for s in scenarios) and inputs_unchanged
        pub = tmp / "instance-publish"
        green_text = dump(fixture(candidate))
        isolate(snapshot, pub, [(f"contracts/{FIXTURE_SLUG}.yaml", green_text)])
        wt = scratch("publish", [(CANDIDATE, candidate_text), (f"contracts/{SCHEMA}", schema_bytes)])
        if can_publish:
            code, verdict, err = gate_run(pub, KEY, wt, publish=True)
        else:
            code, verdict, err = None, None, "publication withheld: validation failed or inputs changed"
        stored = pub / CANDIDATE
        stored_schema = pub / "contracts" / SCHEMA
        back = resolve(engine, pub, EXPOSED, read_back=KEY)
        upstream_back = resolve(engine, pub, CONSUMED)
        readback = {
            "record": CANDIDATE,
            "storedRecordSha256": sha(stored) if stored.is_file() else None,
            "storedRecordEqualsCandidate": stored.is_file() and yaml.safe_load(stored.read_text()) == candidate,
            "laneRecordEqualsCandidate": back.get("record") == candidate,
            "schema": f"contracts/{SCHEMA}",
            "storedSchemaSha256": sha(stored_schema) if stored_schema.is_file() else None,
            "storedSchemaEqualsCandidate": stored_schema.is_file() and sha(stored_schema) == sha(schema_bytes),
            "producersOfExposedAfterPublish": back["producers"],
            "consumersOfConsumedAfterPublish": upstream_back["consumers"],
            "otherRecordsUnchanged": all(sha(pub / "contracts" / p.name) == sha(p)
                                         for p in store if p.name != f"{SLUG}.yaml"),
        }
        scenarios.append({
            "role": "publish", "contract": EXPOSED, "run": "isolated-publish-readback",
            "mutation": "none: the unmutated candidate, published into an ISOLATED copy only (the real store is "
                        "published by the workflow's Contracts phase)",
            "expectedExit": 0, "exit": code, "verdict": verdict, "stderr": err, "readBack": readback,
            "publicationAttempted": can_publish,
            "pass": code == 0 and (verdict or {}).get("published") is True and readback["storedRecordEqualsCandidate"]
            and readback["laneRecordEqualsCandidate"] and readback["storedSchemaEqualsCandidate"]
            and readback["producersOfExposedAfterPublish"] == [KEY]
            and KEY in readback["consumersOfConsumedAfterPublish"] and readback["otherRecordsUnchanged"]})
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    receipts = {
        "ticket": KEY,
        "generatedBy": SCRIPT,
        "generator": {"record": SCRIPT, "sha256": sha(root / SCRIPT)},
        "candidate": {"record": CANDIDATE, "sha256": sha(candidate_text)},
        "schema": {"record": f"contracts/{SCHEMA}", "sha256": sha(schema_bytes)},
        "upstreamRecord": {"key": UPSTREAM, "record": f"contracts/{UPSTREAM_SLUG}.yaml", "sha256": sha(upstream_text)},
        "assignedContracts": [{"name": EXPOSED, "role": "exposes", "producer": KEY},
                              {"name": CONSUMED, "role": "dependsOn", "producer": UPSTREAM}],
        "engine": [{"file": f, "sha256": sha(engine / f)} for f in ENGINE_FILES if (engine / f).is_file()],
        "coverageNote": "Every Lane-resolved registered downstream consumer participates. The additional expectation "
                        "fixture proves expected compatibility only and never counts as live downstream coverage. "
                        "Jira Blocks links remain the merge-order prerequisite.",
        "scenarios": scenarios,
        "allPass": all(s["pass"] for s in scenarios),
    }
    out = root / RECEIPTS
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(receipts, indent=2) + "\n", encoding="utf-8")
    for s in scenarios:
        print(f"{'ok' if s['pass'] else 'FAIL'} - {s['role']} {s['run']}: exit {s['exit']} (want {s['expectedExit']})")
    return 0 if receipts["allPass"] else 1


if __name__ == "__main__":
    os.environ.setdefault("PYTHONDONTWRITEBYTECODE", "1")
    sys.exit(main())

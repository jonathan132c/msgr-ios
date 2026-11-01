#!/usr/bin/env python3
"""MSGR-7.5-IOS AC-5 / task-7 evidence: run the kit's contract_gate.py on an ISOLATED copy of the MSGR contract store
with this round's candidate producer proposal (contracts/msgr-7-5-ios.yaml in the worktree) against a candidate
CONSUMER expectation fixture for MSGR-12.11-DESKTOP (which has no stored or implemented record — the live store has no
consumer of msgr-linked-account-state-v1), and retain one receipt per run, plus an isolated --publish readback.

Usage: run_contract_gate_receipts.py <kit-root> <board-dir> <worktree> <evidence-dir>

The isolated store is built fresh under <worktree>/.build/contract-gate-msgr-7-5/ from <board-dir>'s config.json,
impl/config.json, normalized/{stories,dependencies}.yaml and contracts/ (the unchanged published records + schemas);
the board itself is only READ. Every receipt binds the verdict to sha256 of the exact producer yaml, consumer yaml and
schema json checked, resolves the producer/name/consumer pair through the kit's own Lane contract readers, and labels
the consumer coverage `expectation-fixture` (never registered-store or implemented-candidate-proposal). A zero exit
that did not check this name or did not resolve our consumer is rejected as a no-op. Writes only inside <worktree>.
"""
import copy
import hashlib
import json
import shutil
import subprocess
import sys
from pathlib import Path

import yaml

KEY = "MSGR-7.5-IOS"
SLUG = "msgr-7-5-ios"
CONSUMER = "MSGR-12.11-DESKTOP"
CONSUMER_SLUG = "msgr-12-11-desktop"
NAME = "msgr-linked-account-state-v1"
SCHEMA = "schemas/linked-account-state-v1.json"
LABEL = "expectation-fixture"
COPIED = ("config.json", "impl/config.json", "normalized/stories.yaml", "normalized/dependencies.yaml")


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def build_store(board, iso):
    """A fresh isolated copy of the board's contract store (nothing from a previous run survives)."""
    shutil.rmtree(iso, ignore_errors=True)
    for rel in COPIED:
        src = board / rel
        if src.is_file():
            (iso / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(src, iso / rel)
    shutil.copytree(board / "contracts", iso / "contracts",
                    ignore=shutil.ignore_patterns("contracts.lock", "*.lock"))


def mirror(producer):
    """The consumer's expectation: every producer field required, every wire fact asserted as published."""
    spec = next(e for e in producer["exposes"] if e["name"] == NAME)["spec"]
    return {
        "key": CONSUMER,
        "note": "CANDIDATE EXPECTATION FIXTURE written by MSGR-7.5-IOS for its own gate evidence; not a stored, "
                "registered or implemented MSGR-12.11-DESKTOP record.",
        "dependsOn": [{"name": NAME, "requires": {"fields": list(spec["fields"]),
                                                   "wire": copy.deepcopy(spec["wire"])}}],
    }


def mutate_producer(producer, fn):
    out = copy.deepcopy(producer)
    fn(next(e for e in out["exposes"] if e["name"] == NAME)["spec"])
    return out


def variants(producer):
    green = mirror(producer)
    out = [("green", producer, green, 0, "the consumer mirrors every producer field and wire fact")]

    def drop(spec):
        spec["fields"].remove("blockSync.blocked")
        del spec["wire"]["blockSync.blocked"]
    out.append(("breaking-required-field-removed", mutate_producer(producer, drop), green, 1,
                "the PRODUCER drops blockSync.blocked, which the consumer requires"))

    renamed = copy.deepcopy(green)
    renamed["dependsOn"][0]["requires"]["wire"]["readSync.targetAuthorAci"]["name"] = "targetAuthorACI"
    out.append(("breaking-wire-name-mismatch", producer, renamed, 1,
                "the consumer decodes readSync.targetAuthorAci as `targetAuthorACI`"))

    def nullable(spec):
        spec["wire"]["deleteSync.targetTimestamp"]["nullable"] = True
    out.append(("boundary-nullable", mutate_producer(producer, nullable), green, 1,
                "producer marked deleteSync.targetTimestamp nullable: true; consumer requires nullable: false"))

    def optional(spec):
        spec["wire"]["privacySync.defaultTimerSeconds"]["optional"] = True
    out.append(("boundary-optional", mutate_producer(producer, optional), green, 1,
                "producer marked privacySync.defaultTimerSeconds optional: true; consumer requires it present"))

    enum = copy.deepcopy(green)
    enum["dependsOn"][0]["requires"]["wire"]["readSync.type"]["enum"] = ["read"]
    out.append(("boundary-enum", producer, enum, 1,
                "consumer cannot decode readSync.type `delivery`, which the producer emits"))

    unverifiable = copy.deepcopy(green)
    unverifiable["dependsOn"][0]["requires"]["wire"]["privacySync.appearance"] = {"name": "appearance",
                                                                                 "optional": False}
    out.append(("unverifiable-wire-assertion", producer, unverifiable, 2,
                "consumer asserts wire facts for privacySync.appearance (per-device, never synced), for which the "
                "producer publishes none"))
    return out


def run_gate(engine, iso, scratch, publish=False):
    cmd = [sys.executable, str(engine / "contract_gate.py"), str(iso), KEY, "--worktree", str(scratch)]
    if publish:
        cmd.append("--publish")
    run = subprocess.run(cmd, capture_output=True, text=True, check=False)
    return run, json.loads(run.stdout)


def stage(iso, worktree, name, producer_record, producer, consumer_record, evidence):
    scratch = iso.parent / f"worktree-{name}"
    shutil.rmtree(scratch, ignore_errors=True)
    shutil.copytree(worktree / "contracts", scratch / "contracts")
    producer_path = scratch / f"contracts/{SLUG}.yaml"
    if producer_record is not producer:
        producer_path.write_text(yaml.safe_dump(producer_record, sort_keys=False, width=100))
        shutil.copyfile(producer_path, evidence / f"producer-{name}.yaml")
    consumer_path = iso / f"contracts/{CONSUMER_SLUG}.yaml"
    consumer_path.write_text(yaml.safe_dump(consumer_record, sort_keys=False, width=100))
    shutil.copyfile(consumer_path, evidence / f"consumer-{name}.yaml")
    return scratch, producer_path, consumer_path


def main():
    kit, board, worktree, evidence = (Path(a).resolve() for a in sys.argv[1:5])
    engine = kit / ".claude/skills/run-ticket-lane/engine"
    sys.path.insert(0, str(engine))
    from lane_lib import Lane  # noqa: E402 — the kit's own contract readers

    candidate = worktree / f"contracts/{SLUG}.yaml"
    producer = yaml.safe_load(candidate.read_text())
    root = worktree / ".build/contract-gate-msgr-7-5"
    iso = root / "MSGR"
    evidence.mkdir(parents=True, exist_ok=True)
    build_store(board, iso)
    store_before = {p.name: sha(p) for p in sorted((iso / "contracts").glob("*.yaml"))}
    summary = []
    for name, producer_record, consumer_record, expected, mutation in variants(producer):
        scratch, producer_path, consumer_path = stage(iso, worktree, name, producer_record, producer,
                                                      consumer_record, evidence)
        lane = Lane(str(iso))
        consumers = [c["key"] for c in lane.consumers_of(NAME, exclude=KEY)]
        run, verdict = run_gate(engine, iso, scratch)
        details = verdict.get("details") or []
        checked = [c.get("name") for c in verdict.get("contracts") or []]
        # A zero exit is a no-op unless the gate checked this name AND the store resolved our consumer for it.
        no_op = any("no consumers" in d for d in details) or NAME not in checked or CONSUMER not in consumers
        named = any(CONSUMER in d for d in details) or CONSUMER in (verdict.get("breaking_consumers") or [])
        receipt = {
            "ticket": KEY,
            "contract": NAME,
            "run": name,
            "mutation": mutation,
            "command": ["python3", ".claude/skills/run-ticket-lane/engine/contract_gate.py", "<isolated-instance>",
                        KEY, "--worktree", f"<scratch worktree-{name}>"],
            "exit": run.returncode,
            "expectedExit": expected,
            "verdict": verdict,
            "resolved": {
                "producer": KEY,
                "producerSource": f"this round's candidate proposal (worktree contracts/{SLUG}.yaml"
                                  + ("" if producer_record is producer else ", deliberately mutated") + ")",
                "producerIsUnmutatedCandidate": sha(producer_path) == sha(candidate),
                "producersOfNameInStore": [p["key"] for p in lane.producers_of(NAME)],
                "consumersOfName": consumers,
                "checkerSawPair": not no_op,
                "consumerNamedInVerdict": named,
                "rejectedAsNoOp": no_op,
            },
            "coverage": [{"consumer": CONSUMER, "label": LABEL, "record": f"consumer-{name}.yaml",
                          "sha256": sha(consumer_path)}],
            "sha256": {"candidateProducerYaml": sha(candidate), "producerYaml": sha(producer_path),
                       "consumerYaml": sha(consumer_path), "schemaJson": sha(scratch / "contracts" / SCHEMA)},
            "passed": run.returncode == expected and not no_op and (expected != 1 or named),
            "countsAsCompatibility": run.returncode == 0 and not no_op,
        }
        (evidence / f"receipt-{name}.json").write_text(json.dumps(receipt, indent=2) + "\n")
        summary.append({"run": name, "exit": run.returncode, "expected": expected, "passed": receipt["passed"]})

    # Isolated --publish readback: the UNMUTATED candidate against the green consumer, into the isolated store only.
    scratch, producer_path, consumer_path = stage(iso, worktree, "publish", producer, producer, mirror(producer),
                                                  evidence)
    run, verdict = run_gate(engine, iso, scratch, publish=True)
    stored = iso / f"contracts/{SLUG}.yaml"
    stored_schema = iso / "contracts" / SCHEMA
    readback = {
        "storedRecordExists": stored.is_file(),
        "storedRecordEqualsCandidate": stored.is_file() and yaml.safe_load(stored.read_text()) == producer,
        "storedRecordSha256": sha(stored) if stored.is_file() else None,
        "storedSchemaExists": stored_schema.is_file(),
        "storedSchemaSha256": sha(stored_schema) if stored_schema.is_file() else None,
        "storedSchemaEqualsCandidate": stored_schema.is_file() and sha(stored_schema) == sha(
            worktree / "contracts" / SCHEMA),
        "producersOfNameAfterPublish": [p["key"] for p in Lane(str(iso)).producers_of(NAME)],
        "untouchedPublishedRecords": all(
            sha(iso / "contracts" / n) == h for n, h in store_before.items()),
    }
    ok = (run.returncode == 0 and verdict.get("published") is True and readback["storedRecordEqualsCandidate"]
          and readback["storedSchemaEqualsCandidate"] and readback["producersOfNameAfterPublish"] == [KEY]
          and readback["untouchedPublishedRecords"])
    publish = {
        "ticket": KEY,
        "contract": NAME,
        "run": "isolated-publish-readback",
        "scope": "ISOLATED store only (<worktree>/.build/contract-gate-msgr-7-5/MSGR); the real board store is "
                 "published by the workflow's Contracts phase, never by the implementer",
        "command": ["python3", ".claude/skills/run-ticket-lane/engine/contract_gate.py", "<isolated-instance>", KEY,
                    "--worktree", "<scratch worktree-publish>", "--publish"],
        "exit": run.returncode,
        "verdict": verdict,
        "coverage": [{"consumer": CONSUMER, "label": LABEL, "record": "consumer-publish.yaml",
                      "sha256": sha(consumer_path)}],
        "sha256": {"candidateProducerYaml": sha(candidate), "schemaJson": sha(worktree / "contracts" / SCHEMA)},
        "readback": readback,
        "passed": ok,
    }
    (evidence / "receipt-isolated-publish-readback.json").write_text(json.dumps(publish, indent=2) + "\n")
    summary.append({"run": "isolated-publish-readback", "exit": run.returncode, "expected": 0, "passed": ok})
    print(json.dumps(summary, indent=2))
    return 0 if all(s["passed"] for s in summary) else 1


if __name__ == "__main__":
    sys.exit(main())

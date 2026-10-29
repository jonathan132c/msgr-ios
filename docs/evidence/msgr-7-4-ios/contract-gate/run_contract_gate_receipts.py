#!/usr/bin/env python3
"""MSGR-7.4-IOS AC-5 evidence: run the kit's contract_gate.py on an ISOLATED copy of the MSGR contract store with
this round's candidate producer proposal (contracts/msgr-7-4-ios.yaml in the worktree) against a candidate CONSUMER
expectation fixture for MSGR-12.7-DESKTOP (which has no stored or implemented record), and retain one receipt per run.

Usage: run_contract_gate_receipts.py <kit-root> <isolated-instance-dir> <worktree> <evidence-dir>

Every receipt binds the verdict to sha256 of the exact producer yaml, consumer yaml and schema json checked, resolves
the producer/name/consumer pair through the kit's own Lane contract readers, and labels the consumer coverage
`expectation-fixture` (never registered-store or implemented-candidate-proposal). A run whose details say "no
consumers" is rejected as a no-op. Writes only into the isolated instance, a scratch copy of the worktree's contracts
beside it, and <evidence-dir>; never into the real board store.
"""
import copy
import hashlib
import json
import shutil
import subprocess
import sys
from pathlib import Path

import yaml

KEY = "MSGR-7.4-IOS"
CONSUMER = "MSGR-12.7-DESKTOP"
NAME = "msgr-linked-initial-state-v1"
LABEL = "expectation-fixture"


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def mirror(producer):
    """The consumer's expectation: every producer field required, every wire fact asserted as published."""
    spec = next(e for e in producer["exposes"] if e["name"] == NAME)["spec"]
    return {
        "key": CONSUMER,
        "note": "CANDIDATE EXPECTATION FIXTURE written by MSGR-7.4-IOS for its own gate evidence; not a stored, "
                "registered or implemented MSGR-12.7-DESKTOP record.",
        "dependsOn": [{"name": NAME, "requires": {"fields": list(spec["fields"]),
                                                   "wire": copy.deepcopy(spec["wire"])}}],
    }


def variants(producer):
    green = mirror(producer)
    out = [("green", producer, green, 0, "the consumer mirrors every producer field and wire fact")]
    removed = copy.deepcopy(producer)
    spec = removed["exposes"][0]["spec"]
    spec["fields"].remove("settings.linkPreviews")
    del spec["wire"]["settings.linkPreviews"]
    out.append(("breaking-required-field-removed", removed, green, 1,
                "the PRODUCER drops settings.linkPreviews, which the consumer requires"))
    renamed = copy.deepcopy(green)
    renamed["dependsOn"][0]["requires"]["wire"]["snapshotChunk.snapshotId"]["name"] = "snapshotID"
    out.append(("breaking-wire-name-mismatch", producer, renamed, 1,
                "the consumer decodes snapshotChunk.snapshotId as `snapshotID`"))
    optional = copy.deepcopy(green)
    optional["dependsOn"][0]["requires"]["wire"]["contacts.profileKey"]["optional"] = False
    out.append(("boundary-optional", producer, optional, 1,
                "producer omits contacts.profileKey when unknown (optional: true); consumer requires it present"))
    enum = copy.deepcopy(green)
    enum["dependsOn"][0]["requires"]["wire"]["conversations.kind"]["enum"] = ["direct", "group"]
    out.append(("boundary-enum", producer, enum, 1,
                "consumer cannot decode conversations.kind `noteToSelf`, which the producer emits"))
    unverifiable = copy.deepcopy(green)
    unverifiable["dependsOn"][0]["requires"]["wire"]["settings.theme"] = {"name": "theme", "optional": False}
    out.append(("unverifiable-wire-assertion", producer, unverifiable, 2,
                "consumer asserts wire facts for settings.theme, for which the producer publishes none"))
    return out


def main():
    kit, iso, worktree, evidence = (Path(a).resolve() for a in sys.argv[1:5])
    engine = kit / ".claude/skills/run-ticket-lane/engine"
    sys.path.insert(0, str(engine))
    from lane_lib import Lane  # noqa: E402 — the kit's own contract readers

    producer = yaml.safe_load((worktree / "contracts/msgr-7-4-ios.yaml").read_text())
    evidence.mkdir(parents=True, exist_ok=True)
    summary = []
    for name, producer_record, consumer_record, expected, mutation in variants(producer):
        scratch = iso.parent / f"worktree-{name}"
        shutil.rmtree(scratch, ignore_errors=True)
        shutil.copytree(worktree / "contracts", scratch / "contracts")
        producer_path = scratch / "contracts/msgr-7-4-ios.yaml"
        if producer_record is not producer:
            producer_path.write_text(yaml.safe_dump(producer_record, sort_keys=False, width=100))
        consumer_path = iso / "contracts/msgr-12-7-desktop.yaml"
        consumer_path.write_text(yaml.safe_dump(consumer_record, sort_keys=False, width=100))
        shutil.copyfile(consumer_path, evidence / f"consumer-{name}.yaml")
        if producer_record is not producer:
            shutil.copyfile(producer_path, evidence / f"producer-{name}.yaml")
        schema_path = scratch / "contracts/schemas/linked-initial-state-v1.json"

        lane = Lane(str(iso))
        consumers = [c["key"] for c in lane.consumers_of(NAME, exclude=KEY)]
        run = subprocess.run(
            [sys.executable, str(engine / "contract_gate.py"), str(iso), KEY, "--worktree", str(scratch)],
            capture_output=True, text=True, check=False,
        )
        verdict = json.loads(run.stdout)
        details = verdict.get("details") or []
        checked = [c.get("name") for c in verdict.get("contracts") or []]
        # A zero exit is a no-op unless the gate checked this name AND the store resolved our consumer for it (a
        # compatible mock pair legitimately reports no details; the breaking runs prove the same pair is seen).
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
                "producerSource": "this round's candidate proposal (worktree contracts/msgr-7-4-ios.yaml"
                                  + ("" if producer_record is producer else ", deliberately mutated") + ")",
                "producersOfNameInStore": [p["key"] for p in lane.producers_of(NAME)],
                "consumersOfName": consumers,
                "checkerSawPair": not no_op,
                "consumerNamedInVerdict": named,
                "rejectedAsNoOp": no_op,
            },
            "coverage": [{"consumer": CONSUMER, "label": LABEL, "record": f"consumer-{name}.yaml",
                          "sha256": sha(consumer_path)}],
            "sha256": {"producerYaml": sha(producer_path), "consumerYaml": sha(consumer_path),
                       "schemaJson": sha(schema_path)},
            "passed": run.returncode == expected and not no_op and (expected != 1 or named),
            "countsAsCompatibility": run.returncode == 0 and not no_op,
        }
        (evidence / f"receipt-{name}.json").write_text(json.dumps(receipt, indent=2) + "\n")
        summary.append({"run": name, "exit": run.returncode, "expected": expected, "passed": receipt["passed"]})
    print(json.dumps(summary, indent=2))
    return 0 if all(s["passed"] for s in summary) else 1


if __name__ == "__main__":
    sys.exit(main())

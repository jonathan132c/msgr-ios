#!/usr/bin/env python3
"""MSGR-5.15-IOS AC6 evidence: run the kit's contract_gate.py on an ISOLATED copy of the MSGR contract store holding
this round's candidate CONSUMER proposal (contracts/msgr-5-15-ios.yaml in the worktree) beside the unchanged published
upstream PRODUCER records, once per consumed name, plus deliberate breaking mutations; retain one receipt per run.

Usage: run_contract_gate_receipts.py <kit-root> <board-dir> <worktree> <evidence-dir>

MSGR-5.15-IOS exposes nothing, so every leg is a consumed name: the gate is run for the name's PRODUCER ticket (the
gate checks a producer's exposes against every store consumer), with the candidate placed in the isolated store as a
consumer. The producer/name/consumer triple is resolved through the kit's own Lane contract readers and asserted:
exactly one registered producer per name (the expected one), and MSGR-5.15-IOS among its consumers. A zero exit that
did not check the name, or did not resolve our consumer, is rejected as a no-op.

Green legs use the producer's STORE record as published (no --worktree). Producer mutations are passed as a scratch
--worktree proposal, so the isolated store's published producer bytes never change; consumer mutations replace the
isolated store's candidate record. Every receipt binds the verdict to sha256 of the exact producer yaml, consumer
yaml(s) and schema json checked, and labels each checked consumer: MSGR-5.15-IOS `implemented-candidate-proposal`,
every other store consumer `registered-store`. No expectation-fixture is used. The isolated store is rebuilt under
<worktree>/.build/contract-gate-msgr-5-15/ from <board-dir>'s config.json, impl/config.json, normalized/ and
contracts/; the board is only READ. Writes only inside <worktree>. Publication is the workflow's Contracts phase.
"""
import copy
import hashlib
import json
import shutil
import subprocess
import sys
from pathlib import Path

import yaml

KEY = "MSGR-5.15-IOS"
SLUG = "msgr-5-15-ios"
CANDIDATE_LABEL = "implemented-candidate-proposal"
STORE_LABEL = "registered-store"
COPIED = ("config.json", "impl/config.json", "normalized/stories.yaml", "normalized/dependencies.yaml")

# name -> (expected registered producer, a field the candidate requires that the removal mutation drops)
NAMES = {
    "msgr-server-attachment-upload-url-request-v1": ("MSGR-1.15-SERVER", "contentLength"),
    "msgr-server-attachment-upload-url-response-v1": ("MSGR-1.15-SERVER", "uploadUrl"),
    "msgr-server-attachment-blob-put-v1": ("MSGR-1.15-SERVER", "content-length"),
    "msgr-server-attachment-download-url-response-v1": ("MSGR-1.15-SERVER", "downloadUrl"),
    "attachment-pointer": ("MSGR-5.4-ANDROID", "digest"),
    "content-document-attachment": ("MSGR-5.4-ANDROID", "attachments"),
    "chunked-aead-v1": ("MSGR-5.5-IOS", "vector"),
}


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def slug(key):
    return key.lower().replace(".", "-")


def build_store(board, iso, candidate):
    """A fresh isolated copy of the board's store, with this round's candidate consumer proposal placed in it."""
    shutil.rmtree(iso, ignore_errors=True)
    for rel in COPIED:
        src = board / rel
        if src.is_file():
            (iso / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(src, iso / rel)
    shutil.copytree(board / "contracts", iso / "contracts", ignore=shutil.ignore_patterns("*.lock"))
    shutil.copyfile(candidate, iso / f"contracts/{SLUG}.yaml")


def entry(record, name, side):
    items = record["exposes"] if side == "exposes" else record["dependsOn"]
    return next(e for e in items if e["name"] == name)


def producer_mutation(fn):
    def apply(record, name):
        out = copy.deepcopy(record)
        fn(entry(out, name, "exposes")["spec"])
        return out
    return apply


def consumer_mutation(fn):
    def apply(record, name):
        out = copy.deepcopy(record)
        fn(entry(out, name, "dependsOn")["requires"])
        return out
    return apply


def drop(field):
    def fn(spec):
        spec["fields"].remove(field)
        (spec.get("wire") or {}).pop(field, None)
    return fn


def set_fact(field, fact, value):
    def fn(spec_or_requires):
        spec_or_requires["wire"][field][fact] = value
    return fn


def runs():
    """(run id, name, producer mutation | None, consumer mutation | None, expected exit, ours breaking, why)."""
    out = []
    for name, (_, field) in NAMES.items():
        out.append((f"green-{name}", name, None, None, 0, False,
                    "the published producer record against the candidate consumer"))
        out.append((f"breaking-required-field-removed-{name}", name, producer_mutation(drop(field)), None, 1, True,
                    f"the PRODUCER drops `{field}`, which the candidate requires"))
    out += [
        ("breaking-wire-name-mismatch-producer-attachment-pointer", "attachment-pointer",
         producer_mutation(set_fact("digest", "name", "sha256")), None, 1, True,
         "the PRODUCER serializes attachment-pointer.digest as `sha256`; the candidate decodes `digest`"),
        ("breaking-wire-name-mismatch-consumer-download-url", "msgr-server-attachment-download-url-response-v1",
         None, consumer_mutation(set_fact("downloadUrl", "name", "downloadURL")), 1, True,
         "the CONSUMER decodes downloadUrl as `downloadURL`; the producer serializes `downloadUrl`"),
        ("boundary-nullable-required-key", "attachment-pointer",
         producer_mutation(set_fact("key", "nullable", True)), None, 1, True,
         "producer marks attachment-pointer.key nullable: true; the candidate (guard-ed) cannot decode null"),
        ("boundary-nullable-tolerated-file-name", "attachment-pointer",
         producer_mutation(set_fact("fileName", "nullable", True)), None, 1, False,
         "producer marks attachment-pointer.fileName nullable: true; the candidate decodes null as absent "
         "(Swift Optional, decodeIfPresent) and is NOT broken — MSGR-5.14-ANDROID asserts nullable: false and is"),
        ("boundary-optional-upload-headers", "msgr-server-attachment-upload-url-response-v1",
         producer_mutation(set_fact("uploadHeaders", "optional", True)), None, 1, True,
         "producer marks uploadHeaders optional: true; the candidate's non-optional [String: String] requires it"),
        ("unverifiable-wire-assertion-chunked-aead", "chunked-aead-v1",
         None, consumer_mutation(lambda req: req["wire"].update({"algorithm": {"name": "algorithm",
                                                                               "optional": False}})), 2, False,
         "the CONSUMER asserts a wire fact for chunked-aead-v1.algorithm, for which the producer publishes no "
         "`wire:` block — unverifiable, exit 2, never a pass"),
    ]
    return out


def run_gate(engine, iso, producer, scratch):
    cmd = [sys.executable, str(engine / "contract_gate.py"), str(iso), producer]
    if scratch:
        cmd += ["--worktree", str(scratch)]
    run = subprocess.run(cmd, capture_output=True, text=True, check=False)
    return run, json.loads(run.stdout)


def main():
    kit, board, worktree, evidence = (Path(a).resolve() for a in sys.argv[1:5])
    engine = kit / ".claude/skills/run-ticket-lane/engine"
    sys.path.insert(0, str(engine))
    from lane_lib import Lane  # noqa: E402 — the kit's own contract readers

    candidate = worktree / f"contracts/{SLUG}.yaml"
    candidate_record = yaml.safe_load(candidate.read_text())
    assert candidate_record["exposes"] == [], "MSGR-5.15-IOS must expose nothing"
    assert [d["name"] for d in candidate_record["dependsOn"]] == list(NAMES), "dependsOn is not the assigned set"
    root = worktree / ".build/contract-gate-msgr-5-15"
    iso = root / "MSGR"
    evidence.mkdir(parents=True, exist_ok=True)
    for stale in evidence.glob("receipt-*.json"):
        stale.unlink()
    summary = []
    for run_id, name, mutate_producer, mutate_consumer, expected, ours_breaking, why in runs():
        build_store(board, iso, candidate)
        published = {p.name: sha(p) for p in sorted((iso / "contracts").glob("*.yaml"))}
        lane = Lane(str(iso))
        expected_producer = NAMES[name][0]
        producers = [p["key"] for p in lane.producers_of(name)]
        producer_store = iso / f"contracts/{slug(expected_producer)}.yaml"
        producer_path, scratch = producer_store, None
        if mutate_producer:
            scratch = root / f"worktree-{run_id}"
            shutil.rmtree(scratch, ignore_errors=True)
            (scratch / "contracts").mkdir(parents=True)
            producer_path = scratch / f"contracts/{slug(expected_producer)}.yaml"
            mutated = mutate_producer(yaml.safe_load(producer_store.read_text()), name)
            producer_path.write_text(yaml.safe_dump(mutated, sort_keys=False, width=100))
            shutil.copyfile(producer_path, evidence / f"producer-{run_id}.yaml")
        consumer_path = iso / f"contracts/{SLUG}.yaml"
        if mutate_consumer:
            consumer_path.write_text(yaml.safe_dump(mutate_consumer(candidate_record, name), sort_keys=False,
                                                    width=100))
            shutil.copyfile(consumer_path, evidence / f"consumer-{run_id}.yaml")
            lane = Lane(str(iso))
        consumers = [c["key"] for c in lane.consumers_of(name, exclude=expected_producer)]
        run, verdict = run_gate(engine, iso, expected_producer, scratch)
        details = verdict.get("details") or []
        checked = [c.get("name") for c in verdict.get("contracts") or []]
        no_op = (any(d.startswith(f"{name}: no consumers") for d in details) or name not in checked
                 or KEY not in consumers or producers != [expected_producer])
        ours_named = KEY in (verdict.get("breaking_consumers") or [])
        schema_rel = (entry(yaml.safe_load(producer_store.read_text()), name, "exposes").get("spec") or {}).get("path")
        schema = {}
        if schema_rel:
            schema = {"path": schema_rel, "storeSha256": sha(iso / "contracts" / schema_rel),
                      "worktreeSha256": sha(worktree / "contracts" / schema_rel)}
        coverage = [{"consumer": c,
                     "label": CANDIDATE_LABEL if c == KEY else STORE_LABEL,
                     "record": f"contracts/{slug(c)}.yaml",
                     "sha256": sha(iso / f"contracts/{slug(c)}.yaml")} for c in consumers]
        passed = (run.returncode == expected and not no_op and ours_named == ours_breaking
                  and (expected != 2 or verdict.get("error") is True))
        receipt = {
            "ticket": KEY,
            "contract": name,
            "run": run_id,
            "mutation": why,
            "command": ["python3", ".claude/skills/run-ticket-lane/engine/contract_gate.py", "<isolated-instance>",
                        expected_producer] + (["--worktree", f"<scratch worktree-{run_id}>"] if scratch else []),
            "exit": run.returncode,
            "expectedExit": expected,
            "expectedCandidateBreaking": ours_breaking,
            "verdict": verdict,
            "resolved": {
                "producer": expected_producer,
                "producerSource": "published store record, unchanged" if not mutate_producer
                else "published store record, deliberately mutated as a scratch --worktree proposal",
                "producersOfNameInStore": producers,
                "consumer": KEY,
                "consumerSource": "this round's candidate proposal (worktree contracts/msgr-5-15-ios.yaml"
                                  + (", deliberately mutated)" if mutate_consumer else ", unchanged)"),
                "consumersOfName": consumers,
                "checkerSawPair": not no_op,
                "candidateNamedBreaking": ours_named,
                "rejectedAsNoOp": no_op,
            },
            "coverage": coverage,
            "sha256": {
                "candidateConsumerYaml": sha(candidate),
                "consumerYamlChecked": sha(consumer_path),
                "publishedProducerYaml": published[producer_store.name],
                "producerYamlChecked": sha(producer_path),
                "schema": schema or None,
            },
            "passed": passed,
            "countsAsCompatibility": run.returncode == 0 and not no_op,
        }
        (evidence / f"receipt-{run_id}.json").write_text(json.dumps(receipt, indent=2) + "\n")
        summary.append({"run": run_id, "exit": run.returncode, "expected": expected, "passed": passed})
    (evidence / "summary.json").write_text(json.dumps({"ticket": KEY, "candidateConsumerSha256": sha(candidate),
                                                        "runs": summary}, indent=2) + "\n")
    print(json.dumps(summary, indent=2))
    return 0 if all(s["passed"] for s in summary) else 1


if __name__ == "__main__":
    sys.exit(main())

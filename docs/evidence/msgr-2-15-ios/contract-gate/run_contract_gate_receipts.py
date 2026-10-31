#!/usr/bin/env python3
"""MSGR-2.15-IOS AC-5 evidence: run the kit's contract_gate.py, on the PRODUCER key, against an ISOLATED copy of the
MSGR instance whose contract store holds this round's candidate CONSUMER proposal (the worktree's
contracts/msgr-2-15-ios.yaml) beside the exact published upstream producer records (msgr-1-13-server.yaml for the five
msgr-server-* names, msgr-2-9-ios.yaml for profile-cipher-v1 and content-profile-key), and retain one receipt per run.

Usage: run_contract_gate_receipts.py <kit-root> <board-dir> <isolated-instance-dir> <worktree> <evidence-dir>

Why the producer key: the gate checks a record's EXPOSES against the stored consumers, so a run on MSGR-2.15-IOS (which
exposes nothing) would check nothing. Every receipt binds the verdict to sha256 of the exact producer yaml, consumer
yaml and schema json checked, resolves the producer/name/consumer pair through the kit's own Lane contract readers,
labels each checked consumer (`implemented-candidate-proposal` for MSGR-2.15-IOS, `registered-store` for every other
stored consumer) and is rejected as a no-op unless the checker saw this name with MSGR-2.15-IOS among its consumers.
Writes only into <isolated-instance-dir> (rebuilt from scratch) and <evidence-dir>; never into the real board store.
"""
import copy
import hashlib
import json
import shutil
import subprocess
import sys
from pathlib import Path

import yaml

CONSUMER = "MSGR-2.15-IOS"
CONSUMER_FILE = "msgr-2-15-ios.yaml"
SERVER = ("MSGR-1.13-SERVER", "msgr-1-13-server.yaml")
CIPHER = ("MSGR-2.9-IOS", "msgr-2-9-ios.yaml")
SERVER_NAMES = [
    "msgr-server-profile-put-request-v1",
    "msgr-server-profile-get-response-v1",
    "msgr-server-avatar-upload-url-request-v1",
    "msgr-server-avatar-upload-url-response-v1",
    "msgr-server-avatar-blob-put-v1",
]
CIPHER_NAMES = ["profile-cipher-v1", "content-profile-key"]
CIPHER_SCHEMA = "schemas/profile-cipher-v1.json"


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def load(path):
    return yaml.safe_load(Path(path).read_text())


def dump(record, path):
    Path(path).write_text(yaml.safe_dump(record, sort_keys=False, width=100))


def dep(record, name):
    return next(d for d in record["dependsOn"] if d["name"] == name)


def expose(record, name):
    return next(e for e in record["exposes"] if e["name"] == name)


def variants(consumer, server, cipher):
    """(run, producer key/file, producer record or None = the stored one, consumer record, names, expected, why)."""
    out = [
        ("green-server", SERVER, None, consumer, SERVER_NAMES, 0,
         "the candidate consumer against the published MSGR-1.13-SERVER record, unchanged"),
        ("green-cipher", CIPHER, None, consumer, CIPHER_NAMES, 0,
         "the candidate consumer against the published MSGR-2.9-IOS record, unchanged"),
    ]
    dropped = copy.deepcopy(server)
    spec = expose(dropped, "msgr-server-profile-get-response-v1")["spec"]
    spec["fields"].remove("updatedAt")
    del spec["wire"]["updatedAt"]
    out.append(("breaking-required-field-removed", SERVER, dropped, consumer, SERVER_NAMES, 1,
                "the PRODUCER drops updatedAt, which the consumer requires (required-field removal)"))
    renamed = copy.deepcopy(consumer)
    dep(renamed, "msgr-server-profile-get-response-v1")["requires"]["wire"]["avatarUrl"]["name"] = "avatarURL"
    out.append(("breaking-wire-name-mismatch", SERVER, None, renamed, SERVER_NAMES, 1,
                "the consumer decodes avatarUrl as `avatarURL`"))
    optional = copy.deepcopy(consumer)
    dep(optional, "msgr-server-profile-get-response-v1")["requires"]["wire"]["avatarUrl"]["optional"] = False
    out.append(("boundary-optional", SERVER, None, optional, SERVER_NAMES, 1,
                "producer omits avatarUrl without an avatar (optional: true); consumer requires it present"))
    nullable = copy.deepcopy(server)
    expose(nullable, "msgr-server-profile-get-response-v1")["spec"]["wire"]["updatedAt"]["nullable"] = True
    out.append(("boundary-nullable", SERVER, nullable, consumer, SERVER_NAMES, 1,
                "producer may send updatedAt null; the consumer (ProfileResponse.updatedAt: String) cannot decode null"))
    profile_key = copy.deepcopy(consumer)
    dep(profile_key, "content-profile-key")["requires"]["wire"]["profileKey"]["optional"] = False
    out.append(("boundary-optional-profile-key", CIPHER, None, profile_key, CIPHER_NAMES, 1,
                "producer omits text.profileKey (optional: true); consumer requires it on every text"))
    unverifiable = copy.deepcopy(consumer)
    dep(unverifiable, "profile-cipher-v1")["requires"]["wire"] = {"kdf": {"name": "kdf", "optional": False}}
    out.append(("unverifiable-wire-assertion", CIPHER, None, unverifiable, CIPHER_NAMES, 2,
                "consumer asserts wire facts for profile-cipher-v1.kdf, for which the producer publishes none"))
    return out


def isolate(board, iso):
    """A fresh isolated instance: the board's config, lane config, normalized specs and contract store, nothing else."""
    shutil.rmtree(iso, ignore_errors=True)
    (iso / "impl").mkdir(parents=True)
    shutil.copyfile(board / "config.json", iso / "config.json")
    shutil.copyfile(board / "impl/config.json", iso / "impl/config.json")
    shutil.copytree(board / "normalized", iso / "normalized")
    shutil.copytree(board / "contracts", iso / "contracts", ignore=shutil.ignore_patterns("contracts.lock"))


def main():
    kit, board, iso, worktree, evidence = (Path(a).resolve() for a in sys.argv[1:6])
    engine = kit / ".claude/skills/run-ticket-lane/engine"
    sys.path.insert(0, str(engine))
    from lane_lib import Lane  # noqa: E402 — the kit's own contract readers

    candidate_path = worktree / "contracts" / CONSUMER_FILE
    consumer = load(candidate_path)
    server = load(board / "contracts" / SERVER[1])
    cipher = load(board / "contracts" / CIPHER[1])
    evidence.mkdir(parents=True, exist_ok=True)
    summary = []
    for run, (producer_key, producer_file), producer_record, consumer_record, names, expected, why in variants(
        consumer, server, cipher
    ):
        isolate(board, iso)
        consumer_path = iso / "contracts" / CONSUMER_FILE
        if consumer_record is consumer:
            shutil.copyfile(candidate_path, consumer_path)  # the exact candidate bytes, not a re-dump
        else:
            dump(consumer_record, consumer_path)
            shutil.copyfile(consumer_path, evidence / f"consumer-{run}.yaml")
        command = [sys.executable, str(engine / "contract_gate.py"), str(iso), producer_key]
        producer_path = iso / "contracts" / producer_file
        producer_source = "registered-store (published record, unchanged)"
        if producer_record is not None:
            scratch = iso.parent / f"{iso.name}-producer-{run}"
            shutil.rmtree(scratch, ignore_errors=True)
            (scratch / "contracts").mkdir(parents=True)
            producer_path = scratch / "contracts" / producer_file
            dump(producer_record, producer_path)
            shutil.copyfile(producer_path, evidence / f"producer-{run}.yaml")
            command += ["--worktree", str(scratch)]
            producer_source = "the published record, deliberately mutated (--worktree proposal)"
        schema_path = iso / "contracts" / CIPHER_SCHEMA

        lane = Lane(str(iso))
        resolved = {name: {"producers": [p["key"] for p in lane.producers_of(name)],
                           "consumers": [c["key"] for c in lane.consumers_of(name, exclude=producer_key)]}
                    for name in names}
        run_result = subprocess.run(command, capture_output=True, text=True, check=False)
        try:
            verdict = json.loads(run_result.stdout)
        except ValueError:
            verdict = {"unparseable": run_result.stdout[-2000:], "stderr": run_result.stderr[-2000:]}
        details = verdict.get("details") or []
        checked = [c.get("name") for c in verdict.get("contracts") or []]
        saw_pair = all(name in checked and CONSUMER in resolved[name]["consumers"]
                       and producer_key in resolved[name]["producers"] for name in names)
        no_op = (not saw_pair) or any(f"{n}: no consumers" in d for n in names for d in details)
        named = CONSUMER in (verdict.get("breaking_consumers") or []) or any(CONSUMER in d for d in details)
        coverage = []
        for name in names:
            for key in resolved[name]["consumers"]:
                is_candidate = key == CONSUMER
                record = consumer_path if is_candidate else iso / "contracts" / f"{key.lower().replace('.', '-')}.yaml"
                coverage.append({
                    "contract": name,
                    "consumer": key,
                    "label": "implemented-candidate-proposal" if is_candidate else "registered-store",
                    "record": record.name,
                    "sha256": sha(record) if record.exists() else None,
                })
        receipt = {
            "ticket": CONSUMER,
            "run": run,
            "mutation": why,
            "contracts": names,
            "command": ["python3", ".claude/skills/run-ticket-lane/engine/contract_gate.py", "<isolated-instance>",
                        producer_key] + (["--worktree", f"<scratch {iso.name}-producer-{run}>"]
                                         if producer_record is not None else []),
            "exit": run_result.returncode,
            "expectedExit": expected,
            "verdict": verdict,
            "resolved": {
                "producer": producer_key,
                "producerSource": producer_source,
                "consumer": CONSUMER,
                "consumerSource": "this round's candidate proposal (worktree contracts/msgr-2-15-ios.yaml"
                                  + ("" if consumer_record is consumer else ", deliberately mutated") + ")",
                "byName": resolved,
                "checkerSawPair": saw_pair,
                "consumerNamedInVerdict": named,
                "rejectedAsNoOp": no_op,
            },
            "coverage": coverage,
            "sha256": {
                "producerYaml": sha(producer_path),
                "consumerYaml": sha(consumer_path),
                "candidateProposal": sha(candidate_path),
                "schemaJson": {CIPHER_SCHEMA: sha(schema_path)} if producer_key == CIPHER[0] else None,
            },
            "passed": run_result.returncode == expected and not no_op and (expected != 1 or named),
            "countsAsCompatibility": run_result.returncode == 0 and not no_op,
        }
        (evidence / f"receipt-{run}.json").write_text(json.dumps(receipt, indent=2) + "\n")
        summary.append({"run": run, "exit": run_result.returncode, "expected": expected, "passed": receipt["passed"]})
    print(json.dumps(summary, indent=2))
    return 0 if all(s["passed"] for s in summary) else 1


if __name__ == "__main__":
    sys.exit(main())

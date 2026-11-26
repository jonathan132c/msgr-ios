#!/usr/bin/env python3
"""Rehearse MSGR-9.5-IOS contract pairs on isolated stores beneath this worktree.

Run with --kit <kit-root> --instance <MSGR-board>. Never modifies the live instance.
Mock checks only field/wire facts. Expectation fixtures are not implemented restore/lifecycle consumers.
The checker wrapper records the pairs actually handed to the registered checker without changing its verdict.
"""
import argparse
import hashlib
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

import yaml

from backup_contract_receipts import isolate, resolve, slug_of

TICKET = "MSGR-9.5-IOS"
PAID = "msgr-ios-backup-paid-media-v1"
PRODUCERS = {
    "MSGR-1.12-SERVER": ["msgr-server-backups-tier-v1", "msgr-server-backups-media-upload-url-v1",
                         "msgr-server-backups-upload-url-response-v1"],
    "MSGR-9.4-IOS": ["msgr-ios-backup-coordinator-v1", "msgr-ios-backup-archive-v1"],
    "MSGR-5.5-IOS": ["chunked-aead-v1"],
}
ENGINE_FILES = ["contract_gate.py", "contract_checkers.py", "lane_contracts.py", "lane_lib.py"]
REFERENCES = ["contracts/schemas/backup-paid-media-v1.json", "contracts/vectors/backup-paid-media-v1.json",
              "Tests/Fixtures/backup-paid-media-v1.json", "Tests/Fixtures/backup-paid-archive-v1.jsonl",
              "contracts/schemas/chunked-aead-v1.json"]
BOOTSTRAP = """
import json, runpy, sys
from pathlib import Path
engine, trace, gate, *args = sys.argv[1:]
sys.path.insert(0, engine)
import contract_checkers
seen = []
def wrap(checker):
    def observed(spec, consumers, resolve):
        seen.extend({'name': spec.get('name'), 'consumer': c['key']} for c in consumers)
        return checker(spec, consumers, resolve)
    return observed
contract_checkers.CHECKERS.update({k: wrap(v) for k, v in contract_checkers.CHECKERS.items()})
sys.argv = [gate, *args]
try:
    runpy.run_path(gate, run_name='__main__')
finally:
    Path(trace).write_text(json.dumps(seen))
"""


def digest(data):
    return hashlib.sha256(data).hexdigest()


def encode(record):
    return yaml.safe_dump(record, sort_keys=False, allow_unicode=True, width=100).encode()


def referenced_files(record):
    paths = []
    for entry in record.get("exposes") or []:
        spec = entry.get("spec") or {}
        schemas = spec.get("schema") or []
        schemas = [schemas] if isinstance(schemas, str) else schemas
        for path in [*schemas, *([spec["path"]] if spec.get("path") else [])]:
            relative = Path(path)
            if relative.is_absolute() or ".." in relative.parts:
                raise ValueError(f"reference escapes contracts: {path}")
            if path not in paths:
                paths.append(path)
    return paths


def copy_references(record, source, destination):
    """Resolve exact proposal inputs; this proves file identity, not schema validity under mock."""
    copied = []
    for relative in referenced_files(record):
        data = (source / "contracts" / relative).read_bytes()
        target = destination / "contracts" / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
        copied.append({"file": f"contracts/{relative}", "sha256": digest(target.read_bytes())})
    return copied


def reference_hashes(root):
    return [{"file": f, "sha256": digest((root / f).read_bytes())} for f in REFERENCES]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kit", type=Path, required=True)
    parser.add_argument("--instance", type=Path, required=True)
    args = parser.parse_args()
    os.environ.setdefault("PYTHONDONTWRITEBYTECODE", "1")
    root = Path(__file__).resolve().parent.parent
    engine = args.kit.resolve() / ".claude/skills/run-ticket-lane/engine"
    candidate_path = f"contracts/{slug_of(TICKET)}.yaml"
    candidate_bytes = (root / candidate_path).read_bytes()
    candidate = yaml.safe_load(candidate_bytes)
    exposes = candidate.get("exposes") or []
    depends = candidate.get("dependsOn") or []
    if len(exposes) != 1 or exposes[0].get("name") != PAID or exposes[0].get("type") != "mock" \
            or not exposes[0].get("spec", {}).get("fields") \
            or sorted(d.get("name") for d in depends) != sorted(n for ns in PRODUCERS.values() for n in ns):
        raise ValueError("empty, unknown or unassigned contract declaration")
    references = reference_hashes(root)
    engine_hashes = [{"file": f, "sha256": digest((engine / f).read_bytes())} for f in ENGINE_FILES]
    generator_hashes = [{"file": f, "sha256": digest((root / f).read_bytes())}
                        for f in ["scripts/backup_paid_contract_receipts.py", "scripts/backup_contract_receipts.py"]]
    records = {TICKET: candidate_bytes}
    record_paths = {TICKET: candidate_path}
    categories = {TICKET: "implemented-candidate-proposal"}
    for key in PRODUCERS:
        records[key] = (args.instance / "contracts" / f"{slug_of(key)}.yaml").read_bytes()
        record_paths[key] = f"contracts/{slug_of(key)}.yaml"
        categories[key] = "registered-store"
    consumers = []
    for key in ["MSGR-9.6-IOS", "MSGR-9.7-IOS"]:
        published = args.instance / "contracts" / f"{slug_of(key)}.yaml"
        if published.exists():
            records[key] = published.read_bytes()
            record_paths[key] = f"contracts/{slug_of(key)}.yaml"
            categories[key] = "registered-store"
        else:
            records[key] = (root / "docs/evidence/msgr-9-5-ios" / f"expectation-fixture-{slug_of(key)}.yaml").read_bytes()
            record_paths[key] = f"docs/evidence/msgr-9-5-ios/expectation-fixture-{slug_of(key)}.yaml"
            categories[key] = "expectation-fixture"
        consumers.append(key)
    pairs = [(TICKET, PAID, key) for key in consumers]
    pairs += [(key, name, TICKET) for key, names in PRODUCERS.items() for name in names]
    upstream_references = []
    for key in PRODUCERS:
        for path in referenced_files(yaml.safe_load(records[key])):
            data = (args.instance / "contracts" / path).read_bytes()
            upstream_references.append({"producer": key, "file": f"contracts/{path}", "sha256": digest(data)})
    parent = root / ".build"
    parent.mkdir(exist_ok=True)
    scenarios = []
    with tempfile.TemporaryDirectory(prefix="backup-paid-contracts-", dir=parent) as temporary:
        temporary = Path(temporary)
        store = temporary / "instance"
        isolate(args.instance, store, {k: v.decode() for k, v in records.items()})
        copy_references(candidate, root, store)
        resolved = resolve(engine, store, sorted({n for _, n, _ in pairs}))
        for producer, name, consumer in pairs:
            actual = resolved["names"][name]
            if actual["producers"] != [producer] or consumer not in actual["consumers"]:
                raise ValueError(f"unresolved assigned pair: {producer}/{name}/{consumer}: {actual}")

        def run_pair(producer, name, consumer, label, want=0, mutate=None, unknown=False, mutate_consumer=False):
            proposal = yaml.safe_load(records[producer])
            if mutate:
                spec = next(e["spec"] for e in proposal["exposes"] if e["name"] == name)
                mutate(spec)
            if unknown:
                next(e for e in proposal["exposes"] if e["name"] == name)["type"] = "unregistered-checker"
            proposed = records[producer] if not mutate and not unknown else encode(proposal)
            consumer_bytes = records[consumer]
            if mutate_consumer:
                changed = yaml.safe_load(consumer_bytes)
                requirement = next(d["requires"] for d in changed["dependsOn"] if d["name"] == name)
                field = next(iter(requirement["wire"]))
                requirement["wire"][field]["name"] = "incompatible_candidate_decoder"
                consumer_bytes = encode(changed)
                (store / "contracts" / f"{slug_of(consumer)}.yaml").write_bytes(consumer_bytes)
            worktree = temporary / f"proposal-{len(scenarios)}"
            (worktree / "contracts").mkdir(parents=True)
            (worktree / "contracts" / f"{slug_of(producer)}.yaml").write_bytes(proposed)
            producer_references = copy_references(
                proposal, root if producer == TICKET else args.instance, worktree
            )
            trace = temporary / f"trace-{len(scenarios)}.json"
            gate_args = [str(store), producer, "--worktree", str(worktree)]
            child = [sys.executable, "-c", BOOTSTRAP, str(engine), str(trace), str(engine / "contract_gate.py"), *gate_args]
            result = subprocess.run(child, capture_output=True, text=True, timeout=180)
            verdict = json.loads(result.stdout)
            observed = json.loads(trace.read_text())
            if mutate_consumer:
                (store / "contracts" / f"{slug_of(consumer)}.yaml").write_bytes(records[consumer])
            checked = {"name": name, "consumer": consumer} in observed
            ok = result.returncode == want and (checked or unknown)
            if want == 0:
                ok = ok and not verdict.get("error") and not verdict.get("breaking") and checked
            elif want == 1:
                ok = ok and consumer in verdict.get("breaking_consumers", [])
            else:
                ok = ok and verdict.get("error") is True
            scenario = {
                "scenario": label, "name": name, "producer": producer, "consumer": consumer,
                "producerCoverage": categories[producer], "consumerCoverage": categories[consumer],
                "producerRecord": record_paths[producer], "consumerRecord": record_paths[consumer],
                "producerSha256": digest(proposed), "consumerSha256": digest(consumer_bytes),
                "producerReferences": producer_references,
                "upstreamReferences": upstream_references,
                "references": references, "engine": engine_hashes, "generators": generator_hashes,
                "gateArgv": [sys.executable, str(engine / "contract_gate.py"), *gate_args],
                "childArgv": child, "checkedPairs": observed, "expectedExit": want,
                "exit": result.returncode, "verdict": verdict, "pass": bool(ok),
                "countsAsCompatibilityEvidence": want == 0 and checked and bool(ok),
            }
            scenarios.append(scenario)

        for producer, name, consumer in pairs:
            run_pair(producer, name, consumer, "compatible")
            spec = next(e["spec"] for e in yaml.safe_load(records[producer])["exposes"] if e["name"] == name)
            requirement = next(d["requires"] for d in yaml.safe_load(records[consumer])["dependsOn"] if d["name"] == name)
            if requirement.get("wire"):
                run_pair(producer, name, consumer, "candidate consumer wire-name mismatch", 1, mutate_consumer=True)
            required = requirement["fields"][0]
            run_pair(producer, name, consumer, "required-field removal", 1,
                     lambda s, field=required: s["fields"].remove(field))
            for field, fact in (requirement.get("wire") or {}).items():
                run_pair(producer, name, consumer, f"wire-name mismatch: {field}", 1,
                         lambda s, f=field: s["wire"][f].update(name="broken_wire_name"))
                run_pair(producer, name, consumer, f"unverifiable wire: {field}", 2,
                         lambda s, f=field: s["wire"].pop(f))
                if fact.get("nullable") is False:
                    run_pair(producer, name, consumer, f"nullable boundary: {field}", 1,
                             lambda s, f=field: s["wire"][f].update(nullable=True))
                if fact.get("optional") is False:
                    run_pair(producer, name, consumer, f"optional boundary: {field}", 1,
                             lambda s, f=field: s["wire"][f].update(optional=True))
                if "enum" in fact:
                    run_pair(producer, name, consumer, f"enum boundary: {field}", 1,
                             lambda s, f=field: s["wire"][f].update(enum=[*s["wire"][f]["enum"], "unknown-spelling"]))
        run_pair(TICKET, PAID, consumers[0], "unknown checker is unverifiable", 2, unknown=True)

        # Rejected no-ops are retained explicitly and never counted as compatible pairs.
        bare = temporary / "bare"
        isolate(args.instance, bare, {})
        # The live store now registers consumers of PAID; the "no consumers" case drops them from its private copy.
        for path in sorted((bare / "contracts").glob("*.yaml")):
            record = yaml.safe_load(path.read_text(encoding="utf-8"))
            if not isinstance(record, dict) or record.get("key") == TICKET:
                continue
            kept = [d for d in record.get("dependsOn") or [] if d.get("name") != PAID]
            if len(kept) != len(record.get("dependsOn") or []):
                path.write_bytes(encode({**record, "dependsOn": kept}))
        no_ops = []
        for label, proposed in [("empty declaration", {"key": TICKET, "exposes": [], "dependsOn": []}),
                                ("no consumers", candidate)]:
            worktree = temporary / f"no-op-{len(no_ops)}"
            (worktree / "contracts").mkdir(parents=True)
            (worktree / candidate_path).write_bytes(encode(proposed))
            command = [sys.executable, str(engine / "contract_gate.py"), str(bare), TICKET, "--worktree", str(worktree)]
            result = subprocess.run(command, capture_output=True, text=True, timeout=180)
            verdict = json.loads(result.stdout)
            checked_contracts = verdict.get("contracts") or []
            no_consumers = any("no consumers" in d for d in verdict.get("details") or [])
            no_ops.append({"scenario": label, "gateArgv": command, "exit": result.returncode, "verdict": verdict,
                           "rejectedAsCompatibilityEvidence": not checked_contracts or no_consumers,
                           "countsAsCompatibilityEvidence": False})

        # Publication rehearsal is the real gate on an isolated instance; canonical YAML is the engine's record bytes.
        publish_store = temporary / "publish-instance"
        isolate(args.instance, publish_store, {k: v.decode() for k, v in records.items()})
        for relative in referenced_files(candidate):
            (publish_store / "contracts" / relative).unlink(missing_ok=True)
        command = [sys.executable, str(engine / "contract_gate.py"), str(publish_store), TICKET,
                   "--worktree", str(root), "--publish"]
        result = subprocess.run(command, capture_output=True, text=True, timeout=180)
        verdict = json.loads(result.stdout)
        stored_bytes = (publish_store / candidate_path).read_bytes()
        schemas_equal = all((publish_store / f).read_bytes() == (root / f).read_bytes() for f in
                            ["contracts/schemas/backup-paid-media-v1.json", "contracts/vectors/backup-paid-media-v1.json"])
        references_copied = set(referenced_files(candidate)).issubset(verdict.get("copied_files") or [])
        back = resolve(engine, publish_store, [PAID], read_back=TICKET)
        publish = {"gateArgv": command, "exit": result.returncode, "verdict": verdict,
                   "storedRecordSha256": digest(stored_bytes), "candidateSha256": digest(candidate_bytes),
                   "canonicalRecordBytesEqual": stored_bytes == encode(candidate), "schemasEqual": schemas_equal,
                   "referencesCopiedByGate": references_copied,
                   "readBack": back, "references": references, "engine": engine_hashes,
                   "pass": result.returncode == 0 and verdict.get("published") is True and schemas_equal and references_copied
                   and stored_bytes == encode(candidate) and back.get("record") == candidate}

        def scrub(value):
            text = json.dumps(value)
            for path, label in [(temporary, "<isolated>"), (root, "<worktree>"),
                                (args.kit.resolve(), "<kit>"), (args.instance.resolve(), "<instance>")]:
                text = text.replace(str(path), label)
            return json.loads(text)

        receipt = scrub({"ticket": TICKET, "status": "executed", "resolved": resolved["names"],
                         "inputs": [{"key": k, "record": record_paths[k], "coverage": categories[k],
                                     "sha256": digest(v)} for k, v in records.items()],
                         "pairs": [{"producer": p, "name": n, "consumer": c, "consumerCoverage": categories[c]}
                                   for p, n, c in pairs], "candidateSha256": digest(candidate_bytes),
                         "references": references, "engine": engine_hashes, "generators": generator_hashes,
                         "upstreamReferences": upstream_references, "rejectedNoOps": no_ops,
                         "scenarios": scenarios, "publicationRehearsal": publish,
                         "allPass": all(s["pass"] for s in scenarios) and publish["pass"]
                         and all(s["rejectedAsCompatibilityEvidence"] for s in no_ops),
                         "pending": ["workflow publication/read-back", "live restore/lifecycle registration",
                                     "Android restore execution", "Jira Blocks merge-order prerequisites"],
                         "limits": "Mock proves field/wire facts only; schema, crypto, signatures and runtime need Swift tests."})
    if (root / candidate_path).read_bytes() != candidate_bytes or reference_hashes(root) != references:
        raise ValueError("candidate/schema/vector inputs changed during execution; regenerate receipts")
    for item in engine_hashes:
        if digest((engine / item["file"]).read_bytes()) != item["sha256"]:
            raise ValueError("engine changed during execution; regenerate receipts")
    for key, value in records.items():
        base = args.instance if categories[key] == "registered-store" else root
        if (base / record_paths[key]).read_bytes() != value:
            raise ValueError(f"record {key} changed during execution; regenerate receipts")
    for item in upstream_references:
        if digest((args.instance / item["file"]).read_bytes()) != item["sha256"]:
            raise ValueError("upstream schema/vector changed during execution; regenerate receipts")
    destination = root / "docs/evidence/msgr-9-5-ios/contract-receipts.json"
    destination.write_text(json.dumps(receipt, indent=2) + "\n")
    return 0 if receipt["allPass"] else 1


if __name__ == "__main__":
    sys.exit(main())

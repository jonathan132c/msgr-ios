#!/usr/bin/env python3
"""Gate macOS-compiled owned Sources coverage; iOS-only code needs simulator evidence."""
import argparse
import json
import math
import subprocess
from pathlib import Path

METRICS = ('lines', 'functions')
SOURCE_ROOTS = ('Sources',)


def validate_package(package, root):
    targets = package.get('targets') if isinstance(package, dict) else None
    if not isinstance(targets, list) or not targets:
        raise ValueError('Missing Swift package targets')
    sources = [(root / name).resolve() for name in SOURCE_ROOTS]
    production = 0
    for target in targets:
        if not isinstance(target, dict) or not isinstance(target.get('type'), str):
            raise ValueError('Malformed package target')
        if target['type'] == 'test':
            continue
        if not isinstance(target.get('path'), str) or not target['path']:
            raise ValueError('Missing production target path')
        path = (root / target['path']).resolve()
        if not any(path.is_relative_to(source) for source in sources):
            raise ValueError(f"Production target outside covered roots: {target.get('name')} at {path}")
        production += 1
    if production == 0:
        raise ValueError('No production package targets')


def measure(report, root):
    if not isinstance(report, dict) or report.get('type') != 'llvm.coverage.json.export':
        raise ValueError('Expected LLVM coverage JSON')
    if not isinstance(report.get('data'), list) or not report['data']:
        raise ValueError('Missing coverage data')
    source = (root / 'Sources').resolve()
    seen, totals = set(), {key: [0, 0] for key in METRICS}
    for unit in report['data']:
        if not isinstance(unit, dict) or not isinstance(unit.get('files'), list):
            raise ValueError('Malformed file list')
        for entry in unit['files']:
            if not isinstance(entry, dict) or not isinstance(entry.get('filename'), str) or not entry['filename']:
                raise ValueError('Invalid filename')
            path = (root / entry['filename']).resolve()
            if path in seen:
                raise ValueError('Duplicate coverage filename')
            seen.add(path)
            for key in METRICS:
                row = entry.get('summary', {}).get(key, {})
                count, covered = row.get('count'), row.get('covered')
                if type(count) is not int or type(covered) is not int or not 0 <= covered <= count:
                    raise ValueError('Invalid coverage counts')
                if path.is_relative_to(source) and path != source:
                    totals[key][0] += count
                    totals[key][1] += covered
    if any(count == 0 for count, _ in totals.values()):
        raise ValueError('No executable owned production source')
    return {key: covered * 100 / count for key, (count, covered) in totals.items()}


def enforce(metrics, floors):
    if not isinstance(floors, dict) or set(floors) != set(METRICS):
        raise ValueError('Unknown or missing coverage floor')
    for key in METRICS:
        floor = floors[key]
        if type(floor) not in (int, float) or not math.isfinite(floor) or not 0 < floor <= 100:
            raise ValueError('Invalid positive coverage floor')
        if metrics[key] < floor:
            raise ValueError(f'{key}: {metrics[key]:.2f}% < {floor}%')


def self_test():
    def entry(path, count, covered):
        return {'filename': path, 'summary': {key: {'count': count, 'covered': covered} for key in METRICS}}
    def report(files):
        return {'type': 'llvm.coverage.json.export', 'data': [{'files': files}]}
    def rejects(call):
        try:
            call()
        except ValueError:
            return
        raise AssertionError('Invalid coverage passed')
    root = Path('/ci-fixture')
    sample = report([entry('Sources/a.swift', 10, 8), entry('Sources/uncovered.swift', 10, 0), entry('Tests/a.swift', 99, 99), entry('.build/checkouts/dep/Sources/a.swift', 999, 999), entry('Sources/../../escape.swift', 999, 999)])
    metrics = measure(sample, root)
    assert metrics == {'lines': 40, 'functions': 40}
    enforce(metrics, {'lines': 40, 'functions': 40})
    for floor in [41, 0, -1, 101, True, '40', None, float('nan'), float('inf')]:
        rejects(lambda: enforce(metrics, {'lines': floor, 'functions': 40}))
    rejects(lambda: enforce(metrics, {'lines': 40, 'functions': 40, 'typo': 1}))
    for rows in [[], [entry('Tests/a.swift', 10, 10)], [entry('Sources/a.swift', 0, 0)], [entry('Sources/a.swift', 1, 2)], [entry('Sources/a.swift', 1, 1)] * 2]:
        rejects(lambda: measure(report(rows), root))
    validate_package({'targets': [{'type': 'library', 'path': 'Sources/Owned'}, {'type': 'test', 'path': 'Tests/Owned'}]}, root)
    for path in ['OtherProduction', 'Sources/../../Dependency', '.build/checkouts/pkg/Sources', 'SourcesLookalike']:
        rejects(lambda: validate_package({'targets': [{'type': 'library', 'path': path}]}, root))
    print('Coverage rejection and package-target scope proofs passed')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--report', type=Path)
    parser.add_argument('--measure', action='store_true')
    parser.add_argument('--self-test', action='store_true')
    args = parser.parse_args()
    try:
        if args.self_test:
            self_test()
            return 0
        if args.report is None:
            parser.error('--report is required')
        described = subprocess.run(['swift', 'package', 'describe', '--type', 'json'], check=True, capture_output=True, text=True)
        validate_package(json.loads(described.stdout), Path.cwd())
        metrics = measure(json.loads(args.report.read_text()), Path.cwd())
        print(json.dumps(metrics, sort_keys=True))
        if not args.measure:
            enforce(metrics, json.loads(Path('coverage-baseline.json').read_text())['floors'])
        return 0
    except (OSError, ValueError, TypeError, AttributeError, subprocess.SubprocessError) as error:
        print('Coverage error:', error)
        return 1


if __name__ == '__main__':
    raise SystemExit(main())

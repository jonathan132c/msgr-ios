#!/usr/bin/env python3
"""MSGR-24.2-IOS: the app process's log volume over one UI run, and who produced it.

`scripts/log-volume-evidence.sh` captures `log stream --style ndjson --level debug --predicate 'process == "Msgr"'`
on the simulator while the same UI suites run, then calls this to write the evidence:

    python3 scripts/log_volume_evidence.py udid NAME OS                     # the simulator's UDID, or exit 1
    python3 scripts/log_volume_evidence.py record --phase before|after --capture LOG --start S --end S \
        --status N --evidence DIR [--xcresult PATH] [--crash-dir DIR] [--crash-copy-dir DIR]
                                                                        # writes DIR/<phase>.json (+ summary.txt)
    python3 scripts/log_volume_evidence.py --self-test

A record holds the line count, the mean lines/second over the run's wall time, the peak lines in any one second (the
burst that trips the firehose quarantine), and the per-subsystem and per-sender-image breakdown (the sender image
names the library that called os_log, e.g. XCTAutomationSupport inside the app process). Any Msgr crash report
written during the run is copied to --crash-copy-dir (default .build/log-volume-evidence/<phase>/crash-reports,
gitignored: a host report carries the user's home path, host model and crashReporterKey, so it never lands in the
committed evidence directory); the record keeps only each report's file name and whether it names the
high-logging-volume quarantine: a crash during capture is a receipt, distinct from a run that was only noisy.
"""
import argparse
import collections
import json
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

QUARANTINE = '__LIBTRACE_CLIENT_QUARANTINED_DUE_TO_HIGH_LOGGING_VOLUME__'
TOP = 15
# The app's own reports only (`Msgr-<date>-<time>.ips`), never another Msgr-prefixed process's.
CRASH_GLOB = 'Msgr-*.ips'
RAW_DIR = Path('.build/log-volume-evidence')


def udid(name, os_version):
    raw = subprocess.check_output(['xcrun', 'simctl', 'list', 'devices', '-j'], text=True)
    for runtime, devices in json.loads(raw)['devices'].items():
        if runtime.endswith('iOS-' + os_version.replace('.', '-')):
            for device in devices:
                if device.get('name') == name and device.get('isAvailable', True):
                    return device['udid']
    return None


def entries(lines):
    """The app process's events: every JSON object line (the stream's header and blank lines are skipped)."""
    for line in lines:
        line = line.strip()
        if not line.startswith('{'):
            continue
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if isinstance(event, dict) and Path(event.get('processImagePath') or '').name == 'Msgr':
            yield event


def analyse(lines, seconds):
    count, per_second = 0, collections.Counter()
    subsystems, senders, types, sender_types = (collections.Counter() for _ in range(4))
    persisted, persisted_per_second, persisted_senders = 0, collections.Counter(), collections.Counter()
    for event in entries(lines):
        count += 1
        second = str(event.get('timestamp', ''))[:19]
        per_second[second] += 1
        if event.get('messageType') != 'Debug':
            persisted += 1
            persisted_per_second[second] += 1
            persisted_senders[Path(event.get('senderImagePath') or '(unknown)').name] += 1
        subsystems[event.get('subsystem') or '(none)'] += 1
        sender = Path(event.get('senderImagePath') or '(unknown)').name
        senders[sender] += 1
        kind = event.get('messageType') or event.get('eventType') or '(none)'
        types[kind] += 1
        sender_types[f'{sender} {kind}'] += 1
    return {
        'lines': count,
        'seconds': round(seconds, 1),
        'linesPerSecond': round(count / seconds, 1) if seconds > 0 else None,
        'peakLinesInOneSecond': max(per_second.values(), default=0),
        # Debug lines are produced only because the capture streams at --level debug; the rest is what the process
        # writes into the unified log on every run, the volume the quarantine counts.
        'nonDebugLines': persisted,
        'nonDebugLinesPerSecond': round(persisted / seconds, 1) if seconds > 0 else None,
        'nonDebugPeakLinesInOneSecond': max(persisted_per_second.values(), default=0),
        'nonDebugBySenderImage': dict(persisted_senders.most_common(TOP)),
        'bySubsystem': dict(subsystems.most_common(TOP)),
        'bySenderImage': dict(senders.most_common(TOP)),
        'byMessageType': dict(types.most_common(TOP)),
        'bySenderImageAndMessageType': dict(sender_types.most_common(TOP)),
    }


def crash_reports(directory, start, end, destination):
    """Msgr crash reports modified inside the run, copied into destination (never the committed evidence directory);
    each record holds only the file name and whether it names the quarantine."""
    found = []
    base = Path(directory).expanduser()
    if not base.is_dir():
        return found
    for path in sorted(base.glob(CRASH_GLOB)):
        modified = path.stat().st_mtime
        if start <= modified <= end + 60:
            destination.mkdir(parents=True, exist_ok=True)
            shutil.copy2(path, destination / path.name)
            text = path.read_text(errors='replace')
            found.append({'file': path.name, 'quarantine': QUARANTINE in text,
                          'excBadAccess': 'EXC_BAD_ACCESS' in text})
    return found


def test_summary(xcresult):
    if not xcresult or not Path(xcresult).exists():
        return None
    try:
        raw = subprocess.check_output(['xcrun', 'xcresulttool', 'get', 'test-results', 'summary', '--path',
                                       str(xcresult)], text=True)
        data = json.loads(raw)
    except (OSError, subprocess.CalledProcessError, ValueError):
        return None
    return {key: data.get(key) for key in ('result', 'totalTestCount', 'passedTests', 'failedTests', 'skippedTests')}


def summary(evidence):
    phases = {}
    for phase in ('before', 'after'):
        path = evidence / f'{phase}.json'
        if path.exists():
            phases[phase] = json.loads(path.read_text())
    lines = ['MSGR-24.2-IOS app-process log volume (log stream --level debug, process == "Msgr")']
    for phase, record in phases.items():
        volume = record['volume']
        producer = next(iter(volume['nonDebugBySenderImage']), 'none')
        crashes = record['crashReports']
        lines += [
            f"{phase}: suites {', '.join(record['suites'])}; xcodebuild exit {record['status']}; "
            f"tests {record['tests']}",
            f"{phase}: all levels {volume['lines']} lines in {volume['seconds']} s = {volume['linesPerSecond']} "
            f"lines/s, peak {volume['peakLinesInOneSecond']} in one second",
            f"{phase}: without debug {volume['nonDebugLines']} lines = {volume['nonDebugLinesPerSecond']} lines/s, "
            f"peak {volume['nonDebugPeakLinesInOneSecond']} in one second; producers {volume['nonDebugBySenderImage']}",
            f"{phase}: top non-debug producer {producer}; subsystems {dict(list(volume['bySubsystem'].items())[:5])}",
            f"{phase}: crash reports during the run: {len(crashes)}"
            f" ({sum(c['quarantine'] for c in crashes)} naming the logging-volume quarantine)",
        ]
    if set(phases) == {'before', 'after'}:
        before, after = phases['before']['volume'], phases['after']['volume']
        lines.append(f"change: without debug {before['nonDebugLinesPerSecond']} -> {after['nonDebugLinesPerSecond']} "
                     f"lines/s (peak {before['nonDebugPeakLinesInOneSecond']} -> "
                     f"{after['nonDebugPeakLinesInOneSecond']}); all levels {before['linesPerSecond']} -> "
                     f"{after['linesPerSecond']} lines/s")
    reproduced = any(c['quarantine'] for p in phases.values() for c in p['crashReports'])
    if reproduced:
        lines.append('reproduction: a crash report naming the logging-volume quarantine was written during a captured run')
    elif phases:
        lines.append('reproduction: the quarantine crash did not reproduce in the captured runs; the mitigation is '
                     "applied on the crash reports' reading (MSGR-24.2-IOS Task 2) and the rates above are the measure")
    (evidence / 'summary.txt').write_text('\n'.join(lines) + '\n')
    return lines


def crash_copy_dir(args):
    return Path(args.crash_copy_dir) if args.crash_copy_dir else RAW_DIR / args.phase / 'crash-reports'


def record(args):
    evidence = Path(args.evidence)
    evidence.mkdir(parents=True, exist_ok=True)
    seconds = args.end - args.start
    # Streamed line by line: a noisy run captures gigabytes.
    with open(args.capture, encoding='utf-8', errors='replace') as capture:
        volume = analyse(capture, seconds)
    result = {
        'phase': args.phase,
        'suites': args.suite,
        'status': args.status,
        'startedAt': datetime.fromtimestamp(args.start, timezone.utc).isoformat(timespec='seconds'),
        'volume': volume,
        'tests': test_summary(args.xcresult),
        'crashReports': crash_reports(args.crash_dir, args.start, args.end, crash_copy_dir(args)),
    }
    (evidence / f'{args.phase}.json').write_text(json.dumps(result, indent=2) + '\n')
    print('\n'.join(summary(evidence)))
    return 0


SAMPLE = [
    'Filtering the log data using "process == \\"Msgr\\""',
    json.dumps({'timestamp': '2026-11-13 10:00:00.100000+0000', 'processImagePath': '/x/Msgr.app/Msgr',
                'senderImagePath': '/Library/XCTAutomationSupport', 'subsystem': 'com.apple.dt.xctest',
                'messageType': 'Fault'}),
    json.dumps({'timestamp': '2026-11-13 10:00:00.900000+0000', 'processImagePath': '/x/Msgr.app/Msgr',
                'senderImagePath': '/Library/XCTAutomationSupport', 'subsystem': 'com.apple.dt.xctest',
                'messageType': 'Fault'}),
    json.dumps({'timestamp': '2026-11-13 10:00:01.500000+0000', 'processImagePath': '/x/Msgr.app/Msgr',
                'senderImagePath': '/x/Msgr.app/Msgr', 'subsystem': 'com.jonathanecole.msgr',
                'messageType': 'Default'}),
    json.dumps({'timestamp': '2026-11-13 10:00:01.700000+0000', 'processImagePath': '/x/Msgr.app/Msgr',
                'senderImagePath': '/System/CoreFoundation', 'subsystem': 'com.apple.defaults',
                'messageType': 'Debug'}),
    json.dumps({'timestamp': '2026-11-13 10:00:01.600000+0000', 'processImagePath': '/usr/libexec/other',
                'senderImagePath': '/usr/libexec/other', 'subsystem': 'com.apple.other'}),
    '{not json',
]


def self_test():
    volume = analyse(SAMPLE, 2.0)
    expected = {'lines': 4, 'seconds': 2.0, 'linesPerSecond': 2.0, 'peakLinesInOneSecond': 2,
                'nonDebugLines': 3, 'nonDebugLinesPerSecond': 1.5, 'nonDebugPeakLinesInOneSecond': 2,
                'nonDebugBySenderImage': {'XCTAutomationSupport': 2, 'Msgr': 1},
                'bySubsystem': {'com.apple.dt.xctest': 2, 'com.jonathanecole.msgr': 1, 'com.apple.defaults': 1},
                'bySenderImage': {'XCTAutomationSupport': 2, 'Msgr': 1, 'CoreFoundation': 1},
                'byMessageType': {'Fault': 2, 'Default': 1, 'Debug': 1},
                'bySenderImageAndMessageType': {'XCTAutomationSupport Fault': 2, 'Msgr Default': 1,
                                                'CoreFoundation Debug': 1}}
    if volume != expected:
        print(f'FAIL: log_volume_evidence self-test: {volume}')
        return 1
    crashes = crash_self_test()
    if crashes:
        print(f'FAIL: log_volume_evidence self-test: {crashes}')
        return 1
    print('ok: log_volume_evidence counts only the Msgr process, its peak second and its producers')
    return 0


def crash_self_test():
    """The app's own report is copied to the raw directory only; another Msgr-prefixed process's is ignored."""
    with tempfile.TemporaryDirectory() as tmp:
        reports, copies = Path(tmp) / 'reports', Path(tmp) / 'raw' / 'crash-reports'
        reports.mkdir()
        (reports / 'Msgr-2026-11-13-100000.ips').write_text(f'EXC_BAD_ACCESS {QUARANTINE}')
        (reports / 'MsgrHelper-2026-11-13-100000.ips').write_text('EXC_BAD_ACCESS')
        found = crash_reports(reports, 0, 4e9, copies)
        default = crash_copy_dir(argparse.Namespace(crash_copy_dir=None, phase='after'))
        if found != [{'file': 'Msgr-2026-11-13-100000.ips', 'quarantine': True, 'excBadAccess': True}]:
            return f'crash records {found}'
        if sorted(p.name for p in copies.iterdir()) != ['Msgr-2026-11-13-100000.ips']:
            return f'crash copies {sorted(copies.iterdir())}'
        if default != RAW_DIR / 'after' / 'crash-reports':
            return f'default crash copy directory {default}'
    return None


def main():
    if sys.argv[1:] == ['--self-test']:
        return self_test()
    if sys.argv[1:2] == ['udid'] and len(sys.argv) == 4:
        found = udid(sys.argv[2], sys.argv[3])
        if not found:
            return 1
        print(found)
        return 0
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('command', choices=['record'])
    parser.add_argument('--phase', choices=['before', 'after'], required=True)
    parser.add_argument('--capture', required=True)
    parser.add_argument('--start', type=float, required=True)
    parser.add_argument('--end', type=float, required=True)
    parser.add_argument('--status', type=int, required=True)
    parser.add_argument('--evidence', required=True)
    parser.add_argument('--suite', action='append', default=[])
    parser.add_argument('--xcresult')
    parser.add_argument('--crash-dir', default='~/Library/Logs/DiagnosticReports')
    parser.add_argument('--crash-copy-dir')
    return record(parser.parse_args())


if __name__ == '__main__':
    sys.exit(main())

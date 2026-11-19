#!/usr/bin/env python3
"""Prove current continuity regressions pass and the instrumented pre-fix regression fails its phase assertions.

Execution belongs to the controller. A prepared Swift adapter is bound to its package root, so the baseline
copy needs its own controller-prepared adapter; this tool never changes that adapter's options or environment.
"""

import argparse
import difflib
import hashlib
import io
import json
import math
from pathlib import Path
import re
import subprocess
import tarfile
import time
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / '.build' / 'msgr-11-152'
TREE = OUTPUT / 'pre-fix-tree'
BASELINE = '6feefb324eea59700dc6d93c06eb1095374efebe'
FEATURE = Path('Sources/MsgrConversationFeature')
TESTS = Path('Tests/MsgrConversationFeatureTests')
TEST = 'testReceivePreservesOriginAndAdvancesPhases'
SUITE = 'TypingIndicatorContinuityTests'
SELECTION = f'{SUITE}.{TEST}'
GREEN_TESTS = (
    TEST,
    'testFadeRetains140MillisecondEaseInOpacityAndOffset',
    'testReducedMotionKeepsIndicatorStillWhileFadeAdvances',
    'testExpiryRemovesRowWithoutFade',
    'testExplicitStopRemovesRowWithoutAdvancingClock',
    'testTypingRefreshPreservesOrigin',
    'testFadeCompletionRemovesRowAndNextSessionGetsFreshOrigin',
    'testNewTypingCancelsFadeWithExistingLiveSemantics',
    'testFadePreservesMeasuredRowHeightAndGap',
)
COPIES = (
    FEATURE / 'TypingIndicatorObservation.swift',
    TESTS / 'TypingIndicatorContinuityTests.swift',
    TESTS / 'TypingIndicatorContinuityTestHost.swift',
)
INPUTS = tuple(FEATURE / name for name in (
    'ConversationListNotices.swift', 'TypingIndicatorView.swift', 'MessageEntranceModifier.swift',
    'TypingIndicatorAnimation.swift', 'MessageMotion.swift',
)) + COPIES + (Path('scripts/typing-indicator-continuity-proof.py'),)


def replace_once(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f'baseline instrumentation anchor must occur exactly once: {old!r}')
    return text.replace(old, new, 1)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def save(name, data):
    OUTPUT.mkdir(parents=True, exist_ok=True)
    (OUTPUT / name).write_text(json.dumps(data, indent=2, sort_keys=True) + '\n')


def instrument_indicator(text):
    text = replace_once(
        text, '    let text: String\n',
        '    let text: String\n'
        '    @Environment(\\.typingIndicatorObservedFade) private var observedFade\n',
    )
    text = replace_once(
        text, '@State private var start = Date()',
        '@State private var start = TypingIndicatorClock.date(fallback: Date())',
    )
    text = replace_once(
        text, '        TimelineView(.animation(minimumInterval: nil, paused: reduced)) { context in\n'
        '            let elapsed = context.date.timeIntervalSince(start)',
        '        let controlledDate = TypingIndicatorClock.controlledDate\n'
        '        TimelineView(.animation(minimumInterval: nil, paused: reduced)) { context in\n'
        '            let date = controlledDate ?? context.date\n'
        '            let elapsed = date.timeIntervalSince(start)',
    )
    # The copied suite pins the host's Reduce Motion through the same DEBUG seam the fixed tree carries.
    text = replace_once(
        text, '        public static var uiTestReducesMotion = false\n',
        '        public static var uiTestReducesMotion = false\n'
        '        static var testSystemReducesMotion: Bool?\n',
    )
    text = replace_once(
        text, '            system || uiTestReducesMotion\n',
        '            (testSystemReducesMotion ?? system) || uiTestReducesMotion\n',
    )
    # The original textStyle and dots still render from the original elapsed value. Only their input clock and
    # this local layout observer are injected. The separate branches, fresh @State and original effects remain.
    return replace_once(
        text, '                dots(elapsed: elapsed, reduced: reduced)\n            }\n        }',
        '''                dots(elapsed: elapsed, reduced: reduced)
            }
            .modifier(TypingIndicatorFrameObservation(frame: TypingIndicatorFrame(
                origin: start,
                date: date,
                fadeStart: observedFade?.start,
                shimmerOffset: reduced ? nil : TypingIndicatorAnimation.shimmerOffset(at: elapsed),
                dots: TypingIndicatorAnimation.dots.map {
                    Self.dotPose(dot: $0, elapsed: elapsed, reduced: reduced)
                },
                fade: observedFade.map {
                    MessageMotion.typingFadePose(
                        elapsed: date.timeIntervalSince($0.start), reduced: reduced
                    )
                } ?? TypingFadePose(opacity: 1, offsetY: 0),
                timelinePaused: reduced
            )))
        }''',
    )


def prepare(baseline):
    if not re.fullmatch(r'[0-9a-f]{40}', baseline):
        raise ValueError('baseline must be a full commit hash')
    if TREE.exists():
        raise ValueError(f'refusing to overwrite the existing proof copy: {TREE}')
    archive = subprocess.run(
        ['git', 'archive', baseline], cwd=ROOT, check=True, stdout=subprocess.PIPE, timeout=60,
    ).stdout
    TREE.mkdir(parents=True)
    with tarfile.open(fileobj=io.BytesIO(archive)) as source:
        source.extractall(TREE, filter='data')
    patches = []
    for filename in ('TypingIndicatorView.swift', 'MessageEntranceModifier.swift'):
        path = TREE / FEATURE / filename
        before = path.read_text()
        if filename == 'TypingIndicatorView.swift':
            after = instrument_indicator(before)
        else:
            after = replace_once(
                before, 'elapsed: context.date.timeIntervalSince(fade.start)',
                'elapsed: TypingIndicatorClock.date(fallback: context.date).timeIntervalSince(fade.start)',
            )
            after = replace_once(
                after, '            TypingIndicatorView(text: fade.text)\n',
                '            TypingIndicatorView(text: fade.text)\n'
                '                .environment(\\.typingIndicatorObservedFade, fade)\n',
            )
        path.write_text(after)
        patches.extend(difflib.unified_diff(
            before.splitlines(keepends=True), after.splitlines(keepends=True),
            fromfile=f'baseline/{FEATURE / filename}', tofile=f'instrumented/{FEATURE / filename}',
        ))
    for relative in COPIES:
        destination = TREE / relative
        destination.write_bytes((ROOT / relative).read_bytes())
    observation = TREE / FEATURE / 'TypingIndicatorObservation.swift'
    observation.write_text(observation.read_text() + '''
// Baseline observation marker only; the parent keeps the original fade effects.
extension EnvironmentValues {
    @Entry var typingIndicatorObservedFade: TypingFade?
}
''')
    for relative in COPIES:
        patches.extend(difflib.unified_diff(
            [], (TREE / relative).read_text().splitlines(keepends=True),
            fromfile='/dev/null', tofile=f'instrumented/{relative}',
        ))
    (OUTPUT / 'instrumentation.diff').write_text(''.join(patches))
    observed = [FEATURE / name for name in (
        'ConversationListNotices.swift', 'TypingIndicatorView.swift', 'MessageEntranceModifier.swift',
    )] + list(COPIES)
    manifest = {
        'baseline': baseline,
        'selection': SELECTION,
        'tree': str(TREE),
        'sourceHashes': {str(path): digest(TREE / path) for path in observed},
        'copiedInputHashes': {str(path): digest(ROOT / path) for path in COPIES},
        'noticesUnmodified': True,
        'instrumentation': 'Clock injection, fade observation marker and frame/geometry preference only.',
    }
    save('baseline-manifest.json', manifest)
    save('proof.json', {'verified': False, 'status': 'prepared, not executed', 'baseline': baseline})


def check_copy(baseline):
    manifest = json.loads((OUTPUT / 'baseline-manifest.json').read_text())
    if manifest['baseline'] != baseline:
        raise ValueError('prepared baseline does not match the requested commit')
    for relative, expected in manifest['sourceHashes'].items():
        if digest(TREE / relative) != expected:
            raise ValueError(f'instrumented baseline changed after preparation: {relative}')
    for relative, expected in manifest['copiedInputHashes'].items():
        if digest(ROOT / relative) != expected:
            raise ValueError(f'proof input changed; prepare a fresh baseline copy: {relative}')
    return manifest


def executed_cases(xml, expected):
    suite = ET.parse(xml).getroot()
    cases = list(suite.iter('testcase'))
    names = [case.get('name', '').removesuffix('()') for case in cases]
    if len(names) != len(expected) or set(names) != set(expected) or any(
        case.get('classname', '').split('.')[-1] != SUITE for case in cases
    ):
        raise ValueError('proof must execute exactly the named continuity tests')
    if list(suite.iter('skipped')) or list(suite.iter('error')):
        raise ValueError('skips and infrastructure errors do not prove the regression')
    return cases


def continuity_frames(path):
    frames = json.loads(path.read_text())['frames']
    if len(frames) != 5:
        raise ValueError('the five requested continuity frames were not recorded')
    origin = frames[0]['origin']
    for frame, elapsed in zip(frames, (0, 0.42, 0.42, 0.49, 0.559)):
        numbers = [frame[key] for key in ('origin', 'date', 'shimmerOffset', 'rowHeight')]
        numbers += [dot[key] for dot in frame['dots'] for key in ('rise', 'opacity')]
        if not all(isinstance(n, (int, float)) and math.isfinite(n) for n in numbers):
            raise ValueError('continuity frames must contain finite rendered phases and geometry')
        if abs(frame['date'] - origin - elapsed) > 1e-6:
            raise ValueError('continuity frames must use the requested controlled timestamps')
        if frame['rowHeight'] <= 0 or frame['timelinePaused'] or len(frame['dots']) != 3:
            raise ValueError('continuity proof requires a measured, animating three-dot row')
    live, fading = frames[1:3]
    if frames[0]['fadeStart'] is not None or live['fadeStart'] is not None:
        raise ValueError('the initial and last live frames must precede the fade')
    if live['date'] != fading['date'] or any(frame['fadeStart'] != live['date'] for frame in frames[2:]):
        raise ValueError('last live and first fade frames must share the controlled 420 ms timestamp')
    return frames


def verify_red(baseline, exit_code):
    manifest = check_copy(baseline)
    xml = TREE / '.build/msgr-11-152/pre-fix.xml'
    if xml.stat().st_mtime_ns < (OUTPUT / 'baseline-manifest.json').stat().st_mtime_ns:
        raise ValueError('xUnit evidence predates the prepared copy')
    cases = executed_cases(xml, (TEST,))
    failures = list(cases[0].iter('failure'))
    messages = '\n'.join(failure.get('message', '') + ' ' + ''.join(failure.itertext()) for failure in failures)
    # SwiftPM's XCTest reporter can record a generic XML failure. Its matching
    # test's raw diagnostics carry the actual assertion messages.
    log_path = OUTPUT / 'pre-fix.log'
    if log_path.stat().st_mtime_ns < (OUTPUT / 'baseline-manifest.json').stat().st_mtime_ns:
        raise ValueError('baseline diagnostics predate the prepared copy')
    log = log_path.read_text()
    case_marker = f'.{SUITE} {TEST}] : '
    case_errors = [line for line in log.splitlines() if ' error: -[' in line and case_marker in line]
    assertions = '\n'.join(line for line in case_errors if 'XCTAssertEqual failed:' in line)
    required = (
        'continuity origin must survive live-to-fading identity',
        'continuity shimmer jumps at the branch transition',
        'continuity dots jump at the branch transition',
    )
    diagnostics = f'{messages}\n{assertions}'
    if exit_code != 1 or not failures or not all(message in diagnostics for message in required):
        raise ValueError('missing the expected origin, shimmer and dot assertion failures')
    rejected = ('XCTUnwrap failed', 'Asynchronous wait failed', 'Timed out', 'time out')
    if any(message in messages + log for message in rejected):
        raise ValueError('a timeout or missing hosted frame invalidates the proof')
    trace_path = TREE / '.build/msgr-11-152/continuity-frame-trace.json'
    if trace_path.stat().st_mtime_ns < (OUTPUT / 'baseline-manifest.json').stat().st_mtime_ns:
        raise ValueError('frame trace evidence predates the prepared copy')
    frames = continuity_frames(trace_path)
    live, fading = frames[1:3]
    if abs(live['date'] - live['origin'] - 0.42) > 1e-6 or live['date'] != fading['date']:
        raise ValueError('last live and first fade frames must share the controlled 420 ms timestamp')
    if live['origin'] == fading['origin'] or fading['origin'] != fading['date']:
        raise ValueError('baseline trace does not show a fresh animation origin on receive')
    if live['shimmerOffset'] == fading['shimmerOffset'] or live['dots'] == fading['dots']:
        raise ValueError('baseline trace does not exhibit the phase reset')
    (OUTPUT / 'pre-fix.xml').write_bytes(xml.read_bytes())
    (OUTPUT / 'pre-fix-frame-trace.json').write_bytes(trace_path.read_bytes())
    result = {
        'verified': True, 'baseline': baseline, 'selection': SELECTION, 'exitCode': exit_code,
        'scope': 'pre-fix-red-only', 'expectedAssertionFailures': list(required), 'manifest': manifest,
    }
    save('pre-fix-proof.json', result)
    return result


def run_tests(tree, swift, selection, label):
    adapter = Path(swift).resolve(strict=True)
    if not adapter.is_relative_to(tree / '.build/gantry-native-runtime'):
        raise ValueError('the controller must supply a prepared Swift adapter bound to the test tree')
    # Both artifacts must come from this execution, including when a prepared copy is run again.
    xml = tree / f'.build/msgr-11-152/{label}.xml'
    xml.parent.mkdir(parents=True, exist_ok=True)
    xml.unlink(missing_ok=True)
    (xml.parent / 'continuity-frame-trace.json').unlink(missing_ok=True)
    record = {
        'argv': [str(adapter), 'test', '--parallel', '--num-workers', '1', '--disable-swift-testing',
                 '--filter', selection, '--xunit-output', str(xml)],
        'cwd': str(tree), 'startedAtNs': time.time_ns(), 'complete': False, 'exitCode': None,
    }
    save(f'{label}-run.json', record)
    try:
        with (OUTPUT / f'{label}.log').open('w') as log:
            result = subprocess.run(
                record['argv'], cwd=tree, stdout=log, stderr=subprocess.STDOUT, timeout=900, check=False,
            )
        record.update(complete=True, exitCode=result.returncode)
        return result.returncode
    finally:
        record['endedAtNs'] = time.time_ns()
        save(f'{label}-run.json', record)


def run_red(baseline, swift):
    check_copy(baseline)
    return verify_red(baseline, run_tests(TREE, swift, SELECTION, 'pre-fix'))


def run_green(swift):
    exit_code = run_tests(ROOT, swift, SUITE, 'green')
    cases = executed_cases(OUTPUT / 'green.xml', GREEN_TESTS)
    if exit_code != 0 or any(list(case.iter('failure')) for case in cases):
        raise ValueError('all nine continuity regressions must pass on the current tree')
    trace_path = OUTPUT / 'continuity-frame-trace.json'
    frames = continuity_frames(trace_path)
    live, fading = frames[1:3]
    if any(frame['origin'] != frames[0]['origin'] for frame in frames):
        raise ValueError('green trace must retain the live animation origin throughout the fade')
    if live['shimmerOffset'] != fading['shimmerOffset'] or live['dots'] != fading['dots']:
        raise ValueError('green trace must preserve shimmer and all dot phases at the transition')
    for previous, frame in zip(frames[2:], frames[3:]):
        if previous['shimmerOffset'] == frame['shimmerOffset'] or previous['dots'] == frame['dots']:
            raise ValueError('green trace must keep advancing shimmer and dots during the fade')
    (OUTPUT / 'green-frame-trace.json').write_bytes(trace_path.read_bytes())
    return {'selection': SUITE, 'tests': list(GREEN_TESTS), 'exitCode': exit_code}


def run_proof(baseline, swift, baseline_swift):
    check_copy(baseline)
    inputs = {str(path): digest(ROOT / path) for path in INPUTS}
    green = run_green(swift)
    red = run_red(baseline, baseline_swift)
    if inputs != {str(path): digest(ROOT / path) for path in INPUTS}:
        raise ValueError('current proof inputs changed during execution; run again on the final tree')
    artifacts = (
        'green.xml', 'green-frame-trace.json', 'green.log', 'green-run.json',
        'pre-fix.xml', 'pre-fix-frame-trace.json', 'pre-fix.log', 'pre-fix-run.json',
        'instrumentation.diff', 'baseline-manifest.json',
    )
    return {
        'verified': True, 'scope': 'green-and-pre-fix-red', 'baseline': baseline,
        'green': green, 'red': red, 'currentInputHashes': inputs,
        'artifactHashes': {name: digest(OUTPUT / name) for name in artifacts},
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--prepare', action='store_true')
    mode.add_argument('--pre-fix-red', action='store_true')
    mode.add_argument('--verify-red', action='store_true')
    mode.add_argument('--prove', action='store_true', help='require current-suite green AND assertion-level baseline red')
    parser.add_argument('--baseline', default=BASELINE)
    parser.add_argument('--swift', help='controller-prepared adapter for the current tree (--prove) or baseline')
    parser.add_argument('--baseline-swift', help='controller-prepared baseline adapter for --prove')
    parser.add_argument('--exit-code', type=int, help='terminal status of the controller-owned baseline test')
    args = parser.parse_args()
    save('proof.json', {'verified': False, 'status': 'in progress', 'baseline': args.baseline})
    try:
        if args.prepare:
            prepare(args.baseline)
        elif args.prove:
            if not args.swift or not args.baseline_swift:
                raise ValueError('--prove requires --swift and --baseline-swift for their respective trees')
            result = run_proof(args.baseline, args.swift, args.baseline_swift)
            save('proof.json', result)
            print(json.dumps({
                'verified': True, 'green': result['green'],
                'red': {key: result['red'][key] for key in ('selection', 'exitCode', 'expectedAssertionFailures')},
                'artifacts': str(OUTPUT),
            }, sort_keys=True))
        elif args.pre_fix_red:
            if not args.swift:
                raise ValueError('--pre-fix-red requires --swift for the controller-prepared baseline adapter')
            save('proof.json', run_red(args.baseline, args.swift))
        else:
            if args.exit_code is None or args.exit_code < 0:
                raise ValueError('--verify-red requires a nonnegative --exit-code')
            save('proof.json', verify_red(args.baseline, args.exit_code))
    except (
        OSError, ValueError, TypeError, KeyError, IndexError,
        ET.ParseError, subprocess.SubprocessError, tarfile.TarError,
    ) as error:
        save('proof.json', {'verified': False, 'status': 'incomplete', 'reason': str(error)})
        parser.exit(1, f'Continuity proof incomplete: {error}\n')


if __name__ == '__main__':
    main()

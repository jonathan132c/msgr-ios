#!/usr/bin/env python3
"""Canonical UI runner. Rollout copies this file; edit this source, never a copy.

Focused = mandatory smoke + native contracts + changed tests + mapped features.
Narrow = ONLY changed tests + mapped features of the in-`narrowScope` change set (README: modes);
it never seeds smoke/always, never runs the whole suite, and every outcome writes a full receipt.
Coverage gaps stay pending for nightly or explicitly requested full suites.
The caller owns compilation, simulator/device admission, and the overall deadline.
"""
import argparse
import fnmatch
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path


def atomic(path, data):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=path.name + '.')
    try:
        with os.fdopen(fd, 'w') as stream:
            json.dump(data, stream, indent=2)
            stream.write('\n')
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def git(root, *args):
    return subprocess.check_output(['git', *args], cwd=root, text=True).strip()


def changes(root, base):
    """Diff the merge-base plus staged/unstaged/untracked work, never HEAD~1."""
    try:
        anchor = git(root, 'merge-base', base, 'HEAD')
        raw = subprocess.check_output(
            ['git', 'diff', '--name-status', '-z', '--no-renames', anchor], cwd=root)
        pieces = raw.decode().split('\0')
        rows = [(pieces[i], pieces[i + 1]) for i in range(0, len(pieces) - 1, 2)]
        extra = git(root, 'ls-files', '--others', '--exclude-standard').splitlines()
        return rows + [('A', p) for p in extra], anchor
    except (OSError, subprocess.CalledProcessError, UnicodeError, IndexError):
        return None, None


def inventory(root, policy):
    found, paths = set(), {}
    kind = policy.get('kind')
    if policy.get('version') != 1 or kind not in ('xcode', 'gradle'):
        raise ValueError('unsupported UI policy version or kind')
    if set(policy) - {'version', 'kind', 'testRoots', 'smoke', 'always', 'features', 'safePaths', 'fullOnly',
                      'narrowScope'}:
        raise ValueError('unknown UI policy keys')
    scope = policy.get('narrowScope')  # optional for focused/full; REQUIRED by --mode narrow (narrow())
    if 'narrowScope' in policy and not (isinstance(scope, list) and scope
                                        and all(isinstance(g, str) and g for g in scope)):
        raise ValueError('narrowScope must be a non-empty list of path globs')
    for entry in policy['testRoots']:
        directory = root / entry['path']
        if not directory.is_dir():
            raise ValueError('missing test root: ' + entry['path'])
        for path in sorted(directory.rglob('*.swift' if kind == 'xcode' else '*.kt')):
            source = path.read_text()
            # Strip comments so examples and prose cannot invent a test class.
            source = re.sub(r'/\*.*?\*/|//[^\n]*', '', source, flags=re.S)
            if kind == 'xcode':
                declarations = re.findall(r'\bclass\s+(\w+)\s*:\s*(\w+)', source)
                names = [name for name, base in declarations if base.endswith('TestCase')]
                extensions = re.findall(r'\bextension\s+(\w+)\s*\{', source)
                methods = re.findall(r'\bfunc\s+(test\w+)\s*\(', source)
                classes = [entry['target'] + '/' + n for n in names] if methods else []
                ids = classes + [n + '/' + m for n in classes for m in methods]
                if methods:
                    ids += [entry['target'] + '/' + n for n in extensions if n.endswith(('Test', 'Tests', 'TestCase'))]
                unsupported = bool(methods and not names
                                   and not any(n.endswith(('Test', 'Tests', 'TestCase')) for n in extensions))
                if classes:
                    found.add(entry['target'])
            else:
                package = re.search(r'^package\s+([\w.]+)', source, re.M)
                names = re.findall(r'^\s*(?:open\s+|internal\s+)?class\s+(\w*(?:Test|Tests))\b', source, re.M)
                classes = [package[1] + '.' + n for n in names] if package and '@Test' in source else []
                ids = classes
                nested = re.search(r'^[ \t]+(?:inner\s+)?class\s+\w*(?:Test|Tests)\b', source, re.M)
                unsupported = bool('@Test' in source and (not classes or nested))
            found.update(ids)
            paths[path.relative_to(root).as_posix()] = None if unsupported else classes
    if not found:
        raise ValueError('UI inventory is empty')
    return found, paths


def select(root, policy, changed, mode):
    known, test_paths = inventory(root, policy)
    smoke, always = policy.get('smoke'), policy.get('always', [])
    if not isinstance(smoke, list) or not smoke or any(v not in known for v in smoke):
        raise ValueError('mandatory smoke selectors must exist in the test inventory')
    if not isinstance(always, list) or any(v not in known for v in always):
        raise ValueError('always selectors must exist in the test inventory')
    selected = set(smoke + always)
    classes = {v for v in known if policy['kind'] == 'gradle' or v.count('/') == 1}
    full_only = policy.get('fullOnly', [])
    if not isinstance(full_only, list) or any(not isinstance(v, str) for v in full_only):
        raise ValueError('fullOnly must list known full-suite-only classes')
    patterns = always + [v for feature in policy.get('features', []) for v in feature['tests']]
    recognized = {v for v in classes if v in full_only
                  or any(s == v or s.startswith(v + '/') for s in smoke)
                  or any(fnmatch.fnmatchcase(v, p) or v.startswith(p + '/') or p.startswith(v + '/') for p in patterns)}
    result = {'mode': mode, 'reason': 'explicit-full' if mode == 'full' else 'mapped-changes',
              'selected': [], 'inventoryCount': len(known), 'changedPaths': changed,
              'coverageGaps': [], 'fullSuitePending': mode in ('focused', 'narrow')}
    gaps = result['coverageGaps']

    def gap(reason, path=None):
        gaps.append(dict(reason=reason, path=path))

    # Mandatory native contract targets are independent of UI feature selection.
    ui_classes = {v for v in classes if not any(v == a or v.startswith(a + '/') for a in always)}
    ui_methods = {v for v in known if any(v.startswith(c + '/') for c in ui_classes)}
    if mode == 'narrow':
        selected = narrow(policy, changed, known, test_paths, ui_classes, ui_methods, gap, result)
        if classes - recognized or set(full_only) - classes:
            result['warnings'].append(dict(reason='test-inventory-needs-policy-update', path=None))
    if mode == 'focused':
        if changed is None:
            gap('comparison-history-unavailable')
        for path, tests in test_paths.items():
            if tests is None:
                gap('unsupported-test-declaration', path)
        if classes - recognized or set(full_only) - classes:
            gap('test-inventory-needs-policy-update')
        for status, path in changed or []:
            if status not in ('M', 'A'):
                gap('deleted-or-renamed', path)
                continue
            if path in test_paths and test_paths[path]:
                selected.update(test_paths[path])
                continue
            matched, tests = mapped(policy, path, known, ui_classes, ui_methods, gap)
            selected.update(tests)
            if not matched and not any(fnmatch.fnmatchcase(path, p) for p in policy.get('safePaths', [])):
                gap('unmapped-or-shared', path)
    if gaps and mode != 'full':
        first = gaps[0]
        result['reason'] = first['reason'] + (':' + first['path'] if first['path'] else '')
    # A whole target/class already covers its methods; avoid redundant Xcode selectors.
    selected = {v for v in selected if not any(v.startswith(other + '/') for other in selected if other != v)}
    result['selected'] = sorted(selected) if result['mode'] in ('focused', 'narrow') else []
    return result


def mapped(policy, path, known, ui_classes, ui_methods, gap):
    """(any rule matched, tests of the FIRST usable ordered rule or an empty set)."""
    matched, always = False, policy.get('always', [])
    for feature in policy.get('features', []):
        if not any(fnmatch.fnmatchcase(path, p) for p in feature['paths']):
            continue
        tests = {v for v in known if any(fnmatch.fnmatchcase(v, p) for p in feature['tests'])}
        matched = True
        if not tests:
            gap('feature-mapping-selects-no-tests', path)
            continue
        covered = {v for v in ui_classes if any(v == t or v.startswith(t + '/') for t in tests)}
        broad_target = policy['kind'] == 'xcode' and any('/' not in t and t not in always for t in tests)
        all_methods = bool(ui_methods) and all(any(m == t or m.startswith(t + '/') for t in tests) for m in ui_methods)
        if broad_target or (len(ui_classes) > 1 and (covered == ui_classes or all_methods)):
            gap('whole-ui-suite-feature-mapping', path)
            continue
        return True, tests  # first usable ordered rule; deferred scopes cannot hide later coverage
    return matched, set()


NARROW_OUTCOMES = ('ran-selected', 'skipped-safe', 'no-ui-change', 'smoke-floor')


def narrow(policy, changed, known, test_paths, ui_classes, ui_methods, gap, result):
    """Only the in-`narrowScope` change set drives the outcome; out-of-scope paths are ignored, and
    repo-wide inventory findings are `warnings`, never outcome drivers. Never smoke/always seeded:
    a gap with nothing selected runs exactly `smoke` (`smoke-floor`), never the whole suite."""
    scope = policy.get('narrowScope')
    if not scope:
        raise ValueError('--mode narrow needs the UI policy narrowScope (the UI phase paths)')
    in_scope = [(s, p) for s, p in changed or [] if any(fnmatch.fnmatchcase(p, g) for g in scope)]
    roots = tuple(entry['path'].rstrip('/') + '/' for entry in policy['testRoots'])
    result['warnings'] = [dict(reason='unsupported-test-declaration', path=p) for p, t in test_paths.items()
                          if t is None and p not in {q for _, q in in_scope}]
    if changed is None:  # no UI_BASE_SHA (no origin/main default here) or an unreadable diff
        gap('comparison-history-unavailable')
    selected = set()
    for status, path in in_scope:
        safe = any(fnmatch.fnmatchcase(path, p) for p in policy.get('safePaths', []))
        if status not in ('M', 'A'):
            if not (safe or path.startswith(roots)):  # safePaths BEFORE the deleted/renamed gap
                gap('deleted-or-renamed', path)
            continue
        if path in test_paths and test_paths[path] is None:
            gap('unsupported-test-declaration', path)
            continue
        if test_paths.get(path):
            selected.update(test_paths[path])
            continue
        matched, tests = mapped(policy, path, known, ui_classes, ui_methods, gap)
        selected.update(tests)
        if not matched and not safe:
            gap('unmapped-or-shared', path)
    outcome = ('ran-selected' if selected else 'smoke-floor' if result['coverageGaps']
               else 'skipped-safe' if in_scope else 'no-ui-change')
    result.update(narrowOutcome=outcome, inScopePathCount=len(in_scope))
    return set(policy['smoke']) if outcome == 'smoke-floor' else selected


def selection_args(policy, plan):
    if plan['mode'] == 'full':
        return []
    if not plan['selected']:
        raise ValueError('focused selection is empty')
    if policy['kind'] == 'xcode':
        return ['-only-testing:' + v for v in plan['selected']]
    return ['-Pandroid.testInstrumentationRunnerArguments.class=' + ','.join(plan['selected'])]


def describe_selection(root, policy, changed, plan):
    """Advisory explanation only: never feed diagnostics back into selection or authority."""
    result = dict(status='available', paths=[], fallbackReasons=[], executedTests=None,
                  selectedSelectors=None, mandatorySmokeSelectors=None,
                  alwaysSelectors=None, featureSelectors=None)
    try:
        result.update(mandatorySmokeSelectors=len(policy.get('smoke', [])),
                      alwaysSelectors=len(policy.get('always', [])))
        known, test_paths = inventory(root, policy)
        if plan['reason'] not in ('mapped-changes', 'explicit-full'):
            result['fallbackReasons'].append(plan['reason'])
        features = set()
        for status, path in changed or []:
            if plan['mode'] == 'narrow' and not any(fnmatch.fnmatchcase(path, g) for g in policy['narrowScope']):
                continue  # ignored by narrow selection; never reported as a fallback
            matches = [i for i, rule in enumerate(policy.get('features', []))
                       if any(fnmatch.fnmatchcase(path, p) for p in rule['paths'])]
            row = dict(path=path, matchingRules=matches, selectedRule=None)
            if status not in ('M', 'A'):
                row['classification'] = 'deleted-or-renamed'
            elif path in test_paths and test_paths[path]:
                row['classification'] = 'changed-test'
            elif matches:
                row.update(classification='feature', selectedRule=matches[0])
                patterns = policy['features'][matches[0]]['tests']
                features.update(v for v in known if any(fnmatch.fnmatchcase(v, p) for p in patterns))
            elif any(fnmatch.fnmatchcase(path, p) for p in policy.get('safePaths', [])):
                row['classification'] = 'safe-path'
            else:
                row['classification'] = 'unmapped-or-shared'
            if row['classification'] in ('deleted-or-renamed', 'unmapped-or-shared'):
                reason = row['classification'] + ':' + path
                if reason not in result['fallbackReasons']:
                    result['fallbackReasons'].append(reason)
            result['paths'].append(row)
        result['featureSelectors'] = len(features)
        if plan['mode'] in ('focused', 'narrow'):
            counts = dict(target=0, **{'class': 0}, method=0)
            for value in plan['selected']:
                unit = ('class' if policy['kind'] == 'gradle' else
                        ('target', 'class', 'method')[min(value.count('/'), 2)])
                counts[unit] += 1
            result['selectedSelectors'] = counts
    except (KeyError, OSError, TypeError, ValueError, AttributeError):
        # The authoritative selector already ran. A diagnostic cannot add a new refusal.
        result.update(status='unavailable', paths=[], featureSelectors=None)
    return result


def main():
    started = time.monotonic()
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--policy', default=str(Path(__file__).with_name('ui-policy.json')))
    parser.add_argument('--mode', choices=('focused', 'full', 'narrow'), default='focused')
    parser.add_argument('--base', default=None)
    parser.add_argument('--receipt', default='.build/ui-selection.json')
    parser.add_argument('--plan-only', action='store_true')
    parser.add_argument('--command-suite', action='store_true', help='Run an unfiltered component suite without device selection')
    parser.add_argument('command', nargs=argparse.REMAINDER)
    args = parser.parse_args()
    root = Path.cwd()
    policy_bytes = Path(args.policy).read_bytes() if not args.command_suite else None
    policy = json.loads(policy_bytes) if policy_bytes is not None else {}
    # Narrow mode has NO origin/main default: only the lane's UI_BASE_SHA (the ticket's merge-base)
    # names its change set; without it the change set is unknown and the run takes smoke-floor.
    base = args.base or os.environ.get('UI_BASE_SHA') or (None if args.mode == 'narrow' else 'origin/main')
    changed, anchor = (changes(root, base) if base else (None, None)) \
        if args.mode in ('focused', 'narrow') and not args.command_suite else ([], None)
    plan = (select(root, policy, changed, args.mode) if not args.command_suite else
            {'mode': 'full', 'reason': 'unfiltered-component-suite', 'selected': [],
             'inventoryCount': None, 'changedPaths': []})
    command = args.command[1:] if args.command[:1] == ['--'] else args.command
    if any(v.startswith(('-only-testing', '-skip-testing', '-Pandroid.testInstrumentationRunnerArguments'))
           for v in command):
        raise ValueError('caller-supplied test selectors are forbidden')
    # Nothing to run, and nothing silently green: no native call, but the SAME full receipt
    # (lifecycleRunId, digests, complete, exitCode 0) so admission still binds it to this producer.
    nothing = plan.get('narrowOutcome') in ('skipped-safe', 'no-ui-change')
    skip = nothing and not args.plan_only
    command = [] if nothing else command + selection_args(policy, plan)
    diagnostics = (describe_selection(root, policy, changed, plan) if not args.command_suite else
                   dict(status='available', paths=[], fallbackReasons=[], executedTests=None,
                        selectedSelectors=None, mandatorySmokeSelectors=None,
                        alwaysSelectors=None, featureSelectors=None))
    plan.update(version=1, base=anchor, head=git(root, 'rev-parse', 'HEAD'),
                dirty=bool(git(root, 'status', '--porcelain')),
                workflowRun=os.environ.get('GITHUB_RUN_ID'),
                workflowAttempt=os.environ.get('GITHUB_RUN_ATTEMPT'),
                job=os.environ.get('GITHUB_JOB'),
                command=command, complete=False, exitCode=None,
                runId=uuid.uuid4().hex, lifecycleRunId=os.environ.get('GANTRY_TEST_RUN'),
                runnerSha256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
                policySha256=hashlib.sha256(policy_bytes).hexdigest() if policy_bytes is not None else None,
                diagnostics=diagnostics, executionState='planned' if args.plan_only else 'running',
                timings=dict(selection=time.monotonic() - started, execution=None, runner=None),
                environment={k: os.environ[k] for k in ('RUNNER_OS', 'RUNNER_ARCH') if k in os.environ})
    if skip:
        plan.update(complete=True, exitCode=0, executionState='completed')
        plan['timings']['execution'] = 0
    plan['timings']['runner'] = time.monotonic() - started
    atomic(args.receipt, plan)
    print(json.dumps(plan), flush=True)
    if args.plan_only or skip:
        return 0
    if not command:
        plan['executionState'] = 'failed-to-start'
        atomic(args.receipt, plan)
        raise ValueError('an execution command is required')
    executing = time.monotonic()
    try:
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        from native_fail_fast import producer, run
        if producer(command):
            plan['helperSha256'] = {name: hashlib.sha256(Path(__file__).with_name(name).read_bytes()).hexdigest()
                                    for name in ('native_fail_fast.py', 'process_scope.py')}
            atomic(args.receipt, plan)
            def record_first(first):
                plan.update(firstFailure=first, failureInventoryComplete=False)
                atomic(args.receipt, plan)
            result = run(command, root, record_first)
            code = result.pop('exitCode')
            plan.update(result)
        else:
            code = subprocess.run(command, check=False).returncode
        plan.update(complete=code >= 0, exitCode=code,
                    executionState='completed' if code >= 0 else 'interrupted')
        plan['timings']['execution'] = time.monotonic() - executing
        return code if code >= 0 else 1
    except OSError:
        plan['executionState'] = 'failed-to-start'
        raise
    except (RuntimeError, InterruptedError, subprocess.TimeoutExpired, ImportError):
        plan.update(executionState='interrupted', complete=False, exitCode=125)
        raise
    except KeyboardInterrupt:
        plan['executionState'] = 'interrupted'
        plan['timings']['execution'] = time.monotonic() - executing
        raise
    finally:
        plan['timings']['runner'] = time.monotonic() - started
        atomic(args.receipt, plan)


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (ValueError, KeyError, OSError, RuntimeError, InterruptedError, subprocess.TimeoutExpired, ImportError) as exc:
        print('UI regression runner refused: ' + str(exc), file=sys.stderr)
        sys.exit(125 if isinstance(exc, (RuntimeError, InterruptedError, subprocess.TimeoutExpired, ImportError)) else 2)

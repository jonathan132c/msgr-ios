"""Synthetic verifier regressions; these do not substitute for the controller's real Swift proof."""

import contextlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    'typing_continuity_proof', ROOT / 'scripts/typing-indicator-continuity-proof.py',
)
proof = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(proof)


class TypingIndicatorContinuityProofTests(unittest.TestCase):
    def setUp(self):
        (ROOT / '.build').mkdir(exist_ok=True)
        self.directory = tempfile.TemporaryDirectory(prefix='typing-proof-verifier-', dir=ROOT / '.build')
        self.addCleanup(self.directory.cleanup)
        root = Path(self.directory.name)
        output = root / '.build/msgr-11-152'
        tree = output / 'pre-fix-tree'
        for name, value in [('ROOT', root), ('OUTPUT', output), ('TREE', tree)]:
            patcher = patch.object(proof, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        for relative in proof.INPUTS:
            path = root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text('synthetic verifier input\n')
        for relative in proof.COPIES:
            path = tree / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes((root / relative).read_bytes())
        proof.save('baseline-manifest.json', {
            'baseline': proof.BASELINE,
            'sourceHashes': {str(path): proof.digest(tree / path) for path in proof.COPIES},
            'copiedInputHashes': {str(path): proof.digest(root / path) for path in proof.COPIES},
        })
        (output / 'instrumentation.diff').write_text('synthetic verifier instrumentation\n')
        self.adapters = []
        for package in (root, tree):
            adapter = package / '.build/gantry-native-runtime/synthetic/bin/swift'
            adapter.parent.mkdir(parents=True, exist_ok=True)
            adapter.touch()
            self.adapters.append(str(adapter))
        self.green_names = list(proof.GREEN_TESTS)
        self.green_exit = 0
        self.red_exit = 1
        self.red_messages = [
            'continuity origin must survive live-to-fading identity',
            'continuity shimmer jumps at the branch transition',
            'continuity dots jump at the branch transition',
        ]
        self.generic_xml_failure = False
        self.raw_failure_test = proof.TEST
        self.xml_mutation = lambda suite, red: None
        self.trace_mutation = lambda trace, red: None
        self.omit_trace = False
        self.timeout = False
        self.selections = []

    def trace(self, red):
        frames = []
        for index, elapsed in enumerate((0, 0.42, 0.42, 0.49, 0.559)):
            phase = elapsed - (0.42 if red and index >= 2 else 0)
            frames.append({
                'origin': 1000.42 if red and index >= 2 else 1000,
                'date': 1000 + elapsed,
                'fadeStart': 1000.42 if index >= 2 else None,
                'shimmerOffset': phase,
                'dots': [{'rise': phase + dot * 0.01, 'opacity': 0.5 + phase / 2} for dot in range(3)],
                'rowHeight': 13,
                'timelinePaused': False,
            })
        return {'frames': frames}

    def fake_swift(self, argv, *, cwd, **kwargs):
        self.assertIn('--parallel', argv)
        self.assertEqual(argv[argv.index('--num-workers') + 1], '1')
        red = cwd == proof.TREE
        selection = argv[argv.index('--filter') + 1]
        self.selections.append(selection)
        xml = Path(argv[argv.index('--xunit-output') + 1])
        trace_path = xml.parent / 'continuity-frame-trace.json'
        self.assertFalse(xml.exists(), 'the runner must discard XML left by an earlier execution')
        self.assertFalse(trace_path.exists(), 'the runner must discard a trace left by an earlier execution')
        if self.timeout:
            raise subprocess.TimeoutExpired(argv, 900)
        names = ([proof.TEST] if red else self.green_names) if selection == (
            proof.SELECTION if red else proof.SUITE
        ) else []
        suite = ET.Element('testsuite')
        for name in names:
            case = ET.SubElement(suite, 'testcase', name=name, classname=f'MsgrConversationFeatureTests.{proof.SUITE}')
            if red and self.generic_xml_failure:
                ET.SubElement(case, 'failure', message='failure')
                for message in self.red_messages:
                    print(f'Fixture.swift:1: error: -[MsgrConversationFeatureTests.{proof.SUITE} '
                          f'{self.raw_failure_test}] : XCTAssertEqual failed: {message}', file=kwargs['stdout'])
            elif red:
                for message in self.red_messages:
                    ET.SubElement(case, 'failure', message=message)
        self.xml_mutation(suite, red)
        ET.ElementTree(suite).write(xml)
        trace = self.trace(red)
        self.trace_mutation(trace, red)
        if not self.omit_trace:
            trace_path.write_text(json.dumps(trace))
        return subprocess.CompletedProcess(argv, self.red_exit if red else self.green_exit)

    def run_cli(self):
        argv = ['proof', '--prove', '--swift', self.adapters[0], '--baseline-swift', self.adapters[1]]
        with patch.object(sys, 'argv', argv), patch.object(proof.subprocess, 'run', side_effect=self.fake_swift):
            with contextlib.redirect_stderr(io.StringIO()), contextlib.redirect_stdout(io.StringIO()):
                proof.main()

    def assert_incomplete(self):
        # A previously verified result must never survive an unsuccessful rerun.
        proof.save('proof.json', {'verified': True})
        with self.assertRaises(SystemExit) as result:
            self.run_cli()
        self.assertEqual(result.exception.code, 1)
        record = json.loads((proof.OUTPUT / 'proof.json').read_text())
        self.assertFalse(record['verified'])
        self.assertEqual(record['status'], 'incomplete')

    def test_complete_proof_runs_exact_green_and_red_selections_and_preserves_results(self):
        self.run_cli()
        self.assertEqual(self.selections, ['TypingIndicatorContinuityTests',
                                         'TypingIndicatorContinuityTests.testReceivePreservesOriginAndAdvancesPhases'])
        result = json.loads((proof.OUTPUT / 'proof.json').read_text())
        self.assertTrue(result['verified'])
        self.assertEqual(result['scope'], 'green-and-pre-fix-red')
        self.assertEqual(len(result['green']['tests']), 9)
        for label, code in [('green', 0), ('pre-fix', 1)]:
            run = json.loads((proof.OUTPUT / f'{label}-run.json').read_text())
            self.assertTrue(run['complete'])
            self.assertEqual(run['exitCode'], code)
            self.assertGreaterEqual(run['endedAtNs'], run['startedAtNs'])
        for name, digest in result['artifactHashes'].items():
            self.assertEqual(proof.digest(proof.OUTPUT / name), digest)

    def test_green_missing_the_continuity_regression_is_rejected(self):
        self.green_names.remove(proof.TEST)
        self.assert_incomplete()
        self.assertEqual(self.selections, [proof.SUITE])

    def test_wrong_test_class_cannot_impersonate_the_continuity_suite(self):
        self.xml_mutation = lambda suite, red: suite[0].set('classname', 'OtherTests')
        self.assert_incomplete()

    def test_skips_and_infrastructure_errors_are_not_green_evidence(self):
        for tag in ('skipped', 'error', 'failure'):
            with self.subTest(tag=tag):
                self.xml_mutation = lambda suite, red: ET.SubElement(suite[0], tag)
                self.assert_incomplete()

    def test_nonzero_green_exit_cannot_be_hidden_by_passing_xml(self):
        self.green_exit = 1
        self.assert_incomplete()

    def test_green_trace_must_advance_during_the_fade(self):
        def freeze(trace, red):
            if not red:
                for frame in trace['frames'][3:]:
                    frame['dots'] = trace['frames'][2]['dots']
        self.trace_mutation = freeze
        self.assert_incomplete()

    def test_baseline_must_fail_each_named_origin_shimmer_and_dot_assertion(self):
        for missing in range(3):
            with self.subTest(missing=missing):
                messages = self.red_messages
                self.red_messages = messages[:missing] + messages[missing + 1:]
                self.assert_incomplete()
                self.red_messages = messages

    def test_generic_xml_failure_requires_the_selected_tests_assertion_diagnostics(self):
        self.generic_xml_failure = True
        self.run_cli()
        self.raw_failure_test = 'testUnrelated'
        self.assert_incomplete()

    def test_passing_baseline_and_nonassertion_exit_statuses_are_rejected(self):
        for code in (0, 2, 124, -9):
            with self.subTest(code=code):
                self.red_exit = code
                self.assert_incomplete()

    def test_skipped_baseline_cannot_supply_red_evidence(self):
        def skip(suite, red):
            if red:
                ET.SubElement(suite[0], 'skipped')
        self.xml_mutation = skip
        self.assert_incomplete()

    def test_expected_assertions_plus_a_timeout_do_not_prove_red(self):
        self.red_messages.append('Asynchronous wait failed: timed out awaiting the hosted frame')
        self.assert_incomplete()

    def test_baseline_assertions_without_a_phase_reset_trace_are_rejected(self):
        def retain_origin(trace, red):
            if red:
                for frame in trace['frames']:
                    frame['origin'] = 1000
        self.trace_mutation = retain_origin
        self.assert_incomplete()

    def test_proof_is_invalidated_if_current_source_changes_during_execution(self):
        def edit_source(trace, red):
            if red:
                (proof.ROOT / proof.FEATURE / 'TypingIndicatorAnimation.swift').write_text('changed during proof')
        self.trace_mutation = edit_source
        self.assert_incomplete()

    def test_a_baseline_adapter_cannot_run_the_current_tree(self):
        self.adapters[0] = self.adapters[1]
        self.assert_incomplete()
        self.assertEqual(self.selections, [])

    def test_stale_artifacts_cannot_supply_a_missing_trace(self):
        (proof.OUTPUT / 'green.xml').write_text('<testsuite/>')
        (proof.OUTPUT / 'continuity-frame-trace.json').write_text(json.dumps(self.trace(False)))
        self.omit_trace = True
        self.assert_incomplete()

    def test_timeout_leaves_an_incomplete_terminal_record_and_proof(self):
        self.timeout = True
        self.assert_incomplete()
        run = json.loads((proof.OUTPUT / 'green-run.json').read_text())
        self.assertFalse(run['complete'])
        self.assertIsNone(run['exitCode'])
        self.assertIn('endedAtNs', run)


if __name__ == '__main__':
    unittest.main()

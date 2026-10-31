"""Promptly cancel a recognized native producer after its first completed failing test."""
import os
import re
import selectors
import signal
import subprocess
import sys
import time
from pathlib import Path

from process_scope import ProcessScope

XCTEST = re.compile(r"^Test Case '(?P<test>[^'\r\n]+)' failed \([0-9.]+ seconds\)\.$")
GRADLE = re.compile(r'^(?P<test>[A-Za-z_$][\w.$]* > .+) FAILED$')
ANSI = re.compile(r'\x1b\[[0-9;]*m')
GRADLE_EXIT_GRACE = 2.0
# Build infrastructure that outlives its client by design and produces no test result: the same vocabulary
# the lifecycle supervisor excuses (its EXCUSED_STRAGGLER), plus Xcode's build service, which `xcodebuild
# test` spawns on a fresh runner. Still reaped with the scope; never a verdict. Every hosted run after the
# canonical rollout had ended "owned child processes did not stop" AFTER a green suite because of these.
EXCUSED_STRAGGLER = re.compile(r'org\.gradle\.launcher\.daemon\.bootstrap\.GradleDaemon'
                               r'|org\.jetbrains\.kotlin\.daemon\.KotlinCompileDaemon'
                               r'|DVTInstrumentsFoundation\.framework/Resources/DTServiceHub'
                               r'|(^|/)XCBBuildService(\s|$)')


def straggler_names(owned):
    """`ps` command lines for the owned pids; an unreadable one is named by pid and never excused."""
    names = {pid: str(pid) + ' (command unreadable)' for pid in owned}
    listing = subprocess.run(['ps', '-o', 'pid=,command=', '-p', ','.join(str(pid) for pid in owned)],
                             capture_output=True, text=True)
    if listing.returncode == 0:
        for line in listing.stdout.splitlines():
            fields = line.strip().split(None, 1)
            if len(fields) == 2 and re.fullmatch(r'[1-9][0-9]*', fields[0]) and int(fields[0]) in names:
                names[int(fields[0])] = line.strip()
    return names


def producer(command):
    name = Path(command[0]).name if command else ''
    if name == 'xcodebuild' and any(a in ('test', 'test-without-building') for a in command[1:]):
        return 'xctest'
    if name == 'swift' and command[1:2] == ['test']:
        return 'xctest'
    if name in ('gradle', 'gradlew'):
        return 'gradle'
    return None


def failure(line, kind):
    match = (XCTEST if kind == 'xctest' else GRADLE).fullmatch(ANSI.sub('', line.rstrip('\r\n')).rstrip(' \t'))
    if match:
        return dict(producer=kind, test=match['test'], line=line.rstrip('\r\n'),
                    observedAt=time.time(), observedMonotonic=time.monotonic())
    return None


def run(command, root, on_failure):
    kind = producer(command)
    if kind is None:
        raise ValueError('unsupported native test producer')
    scope = ProcessScope(root)  # refuse missing/unsafe ownership before any test starts
    proc = None
    first = None

    def interrupt(signum, _frame):
        raise InterruptedError(f'native test interrupted by signal {signum}')

    handlers = {sig: signal.signal(sig, interrupt) for sig in (signal.SIGINT, signal.SIGTERM)}
    try:
        proc = scope.launch(command, root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        os.set_blocking(proc.stdout.fileno(), False)
        pending, eof, observations = b'', False, []

        def observe(text):
            nonlocal first
            started = re.fullmatch(r"Test Case '([^'\r\n]+)' started\.", ANSI.sub('', text))
            if kind == 'xctest' and started:
                observations.append(dict(kind='case-start', test=started[1], observedAt=time.time(),
                                         observedMonotonic=time.monotonic()))
            observed = failure(text, kind)
            if observed:
                observations.append(dict(kind='case-failure', **observed))
                if first is None:
                    first = observed
                    on_failure(first)  # durable cause BEFORE owned cancellation

        def consume(raw):
            nonlocal pending, first
            sys.stdout.buffer.write(raw)
            sys.stdout.buffer.flush()
            pending += raw
            while b'\n' in pending:
                line, pending = pending.split(b'\n', 1)
                text = line.decode('utf-8', errors='replace')
                observe(text)

        with selectors.DefaultSelector() as selector:
            selector.register(proc.stdout, selectors.EVENT_READ)
            while not eof and first is None:
                for _key, _mask in selector.select(timeout=0.05):
                    raw = os.read(proc.stdout.fileno(), 65536)
                    if raw:
                        consume(raw)
                    else:
                        eof = True
                if proc.poll() is not None:
                    break
        if first:
            scope.stop()
        actual = proc.wait(timeout=10)
        # One finalization path: no pending record is interpreted until EOF is proven.
        def drain(deadline, stop_on_failure=False):
            nonlocal eof
            while not eof:
                if time.monotonic() >= deadline:
                    return
                try:
                    raw = os.read(proc.stdout.fileno(), 65536)
                except BlockingIOError:
                    return
                if raw:
                    consume(raw)
                else:
                    eof = True
                if stop_on_failure and first:
                    return
        finalization_deadline = time.monotonic() + GRADLE_EXIT_GRACE
        drain(finalization_deadline, stop_on_failure=first is None)
        # A successful client can exit just before its owned helpers (Gradle's single-use daemon, an
        # Xcode helper). Wait for natural disappearance without signaling; root exit alone never
        # authorizes green.
        leftover = {}
        if actual == 0 and first is None:
            while first is None:
                leftover = scope.owned()
                if not leftover or time.monotonic() >= finalization_deadline:
                    break
                time.sleep(min(0.05, max(0, finalization_deadline - time.monotonic())))
                drain(finalization_deadline, stop_on_failure=True)
        if first:
            scope.stop()
            # A failure ends the natural-success path. Collect the canceled producer's
            # remaining output under a separate bounded drain; never extend a green deadline.
            finalization_deadline = time.monotonic() + 1.0
            drain(finalization_deadline)
        elif leftover or scope.owned():
            names = straggler_names(leftover or scope.owned())
            leaked = [name for name in names.values() if not EXCUSED_STRAGGLER.search(name)]
            scope.stop()  # excused build infrastructure is reaped with the scope, never a verdict
            if leaked:
                raise RuntimeError('native command left owned descendants running: '
                                   + '; '.join(name[:120] for name in leaked))
            # A reaped straggler may have held the output pipe; collect its tail under the same
            # bounded drain the failure path uses, never extending the green deadline itself.
            finalization_deadline = time.monotonic() + 1.0
        if not eof:
            drain(finalization_deadline)
        if not eof:
            raise RuntimeError('native output remains open after owned cleanup')
        if pending:
            observe(pending.decode('utf-8', errors='replace'))
            pending = b''
        if first:
            scope.stop()
        return dict(exitCode=1 if first else actual, actualExitCode=actual,
                    firstFailure=first, events=observations, cleanupComplete=True,
                    cleanupCompletedAt=time.time(),
                    failureInventoryComplete=first is None and actual == 0)

    except OSError as exc:
        if proc is None:
            raise
        raise RuntimeError('native execution I/O failed') from exc
    finally:
        try:
            scope.stop()
            if proc is not None:
                proc.wait(timeout=10)
                proc.stdout.close()
        except OSError as exc:
            raise RuntimeError('native cleanup I/O failed') from exc
        finally:
            for sig, handler in handlers.items():
                signal.signal(sig, handler)

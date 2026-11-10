"""Private child process scope using the installed lifecycle's birth-checked cleanup API."""
import importlib
import json
import math
import os
import secrets
import selectors
import subprocess
import sys
import time
from pathlib import Path

EXEC_START_TIMEOUT = 30.0
# ONE budget for stop(). A single iteration forks `ps` FIVE times, each bounded by the
# lifecycle's PS_TIMEOUT (15 s): owned() once, terminate() once to enumerate and once per
# signal (TERM, KILL) to defeat PID recycling, then the confirming owned(); plus the TERM grace
# (the part pool passes 3.0 s). At 5 s the budget could not cover its own worst case on a loaded
# host, so an ordinary red part (rc 1) became `owned child processes did not stop before cleanup
# deadline` and the whole suite 125 — DK-55.3-FORGE validate, 2026-11-09 23:22Z. Same rule as
# test_lifecycle_state.LOCK_WAIT_SECS: >= 5 * PS_TIMEOUT + grace, with headroom. Pinned by
# test/process_scope_test.py; sha-pinned by test_ui.RUNNER_HELPERS (bump on any edit).
CLEANUP_TIMEOUT = 90.0

# Separate control FD preserves the native command's original stdin and exact argv/cwd.
CHILD = """import json,os,sys
fd,error_fd=int(sys.argv[1]),int(sys.argv[2])
os.set_inheritable(error_fd,False)
permission=os.read(fd,1)
os.close(fd)
if permission != b'g': sys.exit(125)
try: os.execvpe(sys.argv[3],sys.argv[3:],os.environ)
except OSError as exc:
 data=json.dumps({'errno':exc.errno,'strerror':exc.strerror,'filename':exc.filename}).encode()
 while data: data=data[os.write(error_fd,data):]
 sys.exit(125)
"""


class ProcessScope:
    def __init__(self, root):
        hooks = Path(root).resolve() / '.claude/hooks'
        if not (hooks / 'test_lifecycle_state.py').is_file():
            raise RuntimeError('lifecycle process ownership is unavailable')
        sys.path.insert(0, str(hooks))
        self.state = importlib.import_module('test_lifecycle_state')
        if Path(self.state.__file__).resolve() != (hooks / 'test_lifecycle_state.py').resolve():
            raise RuntimeError('lifecycle process ownership module mismatch')
        if not self.state.identity():
            raise RuntimeError('cannot establish caller process ownership')
        self.token = secrets.token_hex(32)
        # A nested owner adds its own key and preserves every ancestor's private capability.
        self.key = 'GANTRY_PROCESS_SCOPE_' + self.token[:16]
        self.marker = self.key.encode() + b'=' + self.token.encode()
        self.children = []
        self.cleanup_deadline = None
        self.cleanup_term_grace = None
        self.cleanup_complete = False
        self.cleanup_known = {}
        self.cleanup_signalled = set()

    def environment(self):
        if self.cleanup_deadline is not None:
            raise RuntimeError("process scope is closed")
        return {**os.environ, self.key: self.token}

    def register(self, proc):
        if self.cleanup_deadline is not None:
            raise RuntimeError("process scope is closed")
        table = self.state.process_table()
        child = self.state.identity(proc.pid, table)
        if not child or table[proc.pid]['group'] != proc.pid:
            raise RuntimeError('cannot establish child identity/session')
        self.children.append(child)
        return child

    def launch(self, command, cwd, **options):
        read_fd, write_fd = os.pipe()
        error_read = error_write = None
        proc = None
        try:
            error_read, error_write = os.pipe()
            proc = subprocess.Popen([sys.executable, '-c', CHILD, str(read_fd), str(error_write), *command],
                                    pass_fds=(read_fd, error_write), cwd=cwd, env=self.environment(),
                                    start_new_session=True, **options)
            os.close(error_write)
            error_write = None
            self.register(proc)
            os.write(write_fd, b'g')
            # EOF proves exec succeeded; the native program cannot inherit this error channel.
            failed = b''
            os.set_blocking(error_read, False)
            deadline = time.monotonic() + EXEC_START_TIMEOUT
            with selectors.DefaultSelector() as selector:
                selector.register(error_read, selectors.EVENT_READ)
                while True:
                    remaining = deadline - time.monotonic()
                    if remaining <= 0 or not selector.select(timeout=remaining):
                        raise subprocess.TimeoutExpired(command, EXEC_START_TIMEOUT)
                    try:
                        chunk = os.read(error_read, 4096)
                    except BlockingIOError:
                        continue
                    if not chunk:
                        break
                    failed += chunk
                    if len(failed) > 1_048_576:
                        raise RuntimeError('native exec failure exceeds the error-channel bound')
            if failed:
                detail = json.loads(failed)
                raise OSError(detail['errno'], detail['strerror'], detail['filename'])
            return proc
        except BaseException:
            # Closing the gate refuses work even if ownership registration was interrupted.
            os.close(write_fd)
            write_fd = None
            self.stop()
            if proc is not None:
                proc.wait(timeout=10)
                for stream in (proc.stdin, proc.stdout, proc.stderr):
                    if stream is not None:
                        stream.close()
            raise
        finally:
            for fd in (read_fd, write_fd, error_read, error_write):
                if fd is not None:
                    os.close(fd)

    @staticmethod
    def _check_budget(deadline):
        if deadline is not None and time.monotonic() >= deadline:
            raise RuntimeError('owned child processes did not stop before cleanup deadline')

    def _observe_ancestry(self, table, deadline=None):
        self._check_budget(deadline)
        targets = dict(self.cleanup_known)
        self.state.descendants(None, targets, table)
        self.cleanup_known.update(targets)
        for child in self.children:
            self._check_budget(deadline)
            self.state.descendants(child, targets, table)
            self.cleanup_known.update(targets)
        return targets

    def observe(self):
        """Record live worker ancestry before parents exit; never signal or start cleanup."""
        return self._observe_ancestry(self.state.process_table())

    def owned(self, deadline=None):
        self._check_budget(deadline)
        table = self.state.process_table()
        targets = self._observe_ancestry(table, deadline)
        for pid, row in table.items():
            self._check_budget(deadline)
            if row['uid'] != os.getuid() or row['zombie']:
                continue
            who = self.state.identity(pid, table)
            self._check_budget(deadline)
            if who and self.marker in self.state.process_environment(pid):
                self._check_budget(deadline)
                if self.state.alive(who):
                    targets[pid] = who
                    self.cleanup_known[pid] = who
        # Observed ownership survives token removal and parent exit during natural teardown.
        for who in list(self.cleanup_known.values()):
            self._check_budget(deadline)
            if self.state.alive(who):
                targets.setdefault(who['pid'], who)
        self.cleanup_known.update(targets)
        return targets

    def stop(self, *, term_grace=None):
        # One budget includes TERM grace and post-KILL settlement. An in-progress lifecycle
        # terminate call can overshoot by at most its three bounded process-table snapshots
        # (3 * PS_TIMEOUT); the grace is capped to the remaining budget and never reset.
        if self.cleanup_complete:
            return
        if self.cleanup_deadline is None:
            grace = float(self.state.REAP_GRACE if term_grace is None else term_grace)
            if not math.isfinite(grace) or grace < 0:
                raise ValueError('invalid process cleanup grace')
            self.cleanup_term_grace = grace
            self.cleanup_deadline = time.monotonic() + CLEANUP_TIMEOUT
        deadline = self.cleanup_deadline
        known, signalled = self.cleanup_known, self.cleanup_signalled
        while True:
            if time.monotonic() >= deadline:
                raise RuntimeError('owned child processes did not stop before cleanup deadline')
            remaining = self.owned(deadline=deadline)
            for who in known.values():
                if time.monotonic() >= deadline:
                    raise RuntimeError('owned child processes did not stop before cleanup deadline')
                if self.state.alive(who):
                    remaining.setdefault(who['pid'], who)
            if not remaining:
                self.cleanup_complete = True
                return
            fresh = {pid: who for pid, who in remaining.items()
                     if (pid, who['start']) not in signalled}
            if fresh:
                budget = deadline - time.monotonic()
                if budget <= 0:
                    raise RuntimeError('owned child processes did not stop before cleanup deadline')
                # Retain observed identities even if termination is interrupted mid-call.
                known.update(fresh)
                targets = self.state.terminate(None, fresh, grace=min(self.cleanup_term_grace, budget))
                known.update(targets)
                signalled.update((pid, who['start']) for pid, who in targets.items())
            else:
                time.sleep(min(0.05, max(0, deadline - time.monotonic())))

#!/usr/bin/env python3
"""MSGR-4.23-IOS AC1: Note to Self, driven through the REAL app on a simulator against a LOCAL relay.

Boots, all on 127.0.0.1 and all torn down at exit:
  1. Postgres (a throwaway postgres:16-alpine container) and msgr-server from its own checkout, built in this run's
     scratch directory (profile_avatar_evidence.build_server), with VERIFICATION_SENDER=log;
  2. a TLS front for the relay (a byte pipe, so HTTP and the delivery WebSocket both pass) under a self-signed CA
     certificate for IP 127.0.0.1, installed into the simulator's trust store (`simctl keychain add-root-cert`) after
     the simulator's keychain is reset and the app uninstalled, so the run starts from a never-registered device;
  3. an https helper on the same certificate whose GET /code answers the newest verification code the relay's log
     sender wrote (the test runner fetches it; nothing else does).
Then regenerates the project and runs ONLY MsgrUITests/NoteToSelfLiveUITests with MSGR_BASE_URL overridden on the
xcodebuild command line (project.yml documents that override), its own DerivedData (the gate's stays untouched), and
the runner environment MSGR_NTS_RELAY / MSGR_NTS_NUMBER / MSGR_NTS_BODY. Writes docs/evidence/msgr-4-23-ios/
(run.json, summary.txt, ui-tests.json) and exits 0 only when the test ran and passed and the relay log never held the
note's text.

    bash scripts/note-to-self-evidence.sh            # MSGR_SERVER_REPO=<msgr-server checkout> to override
"""
import base64
import datetime as dt
import json
import os
import plistlib
import shutil
import socket
import ssl
import subprocess
import sys
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import profile_avatar_evidence as relaykit  # noqa: E402  (shared relay boot: postgres, server build, waits)

ROOT = Path(__file__).resolve().parent.parent
EVIDENCE = ROOT / 'docs/evidence/msgr-4-23-ios'
TEST_ID = 'MsgrUITests/NoteToSelfLiveUITests'
TEST_CASE = 'NoteToSelfLiveUITests/testANoteToSelfTextIsSentPersistsAcrossARelaunchAndPreviewsInTheChatList()'
BUNDLE_ID = 'com.jonathanecole.msgr'
TEAM_ID = 'C7NXKNYHK8'  # MsgrKeychain.sharedAccessGroup's prefix
SIMULATOR = os.environ.get('SIMULATOR', 'iPhone 15')
IOS_VERSION = os.environ.get('IOS_VERSION', '17.5')
NUMBER = '+14155550123'
STEPS = [
    ('register', 'Registered through the real number and code screens against the local relay'),
    ('open', 'Opened the pinned row titled Note to Self from the chat list'),
    ('sent', 'The sent text appears in Note to Self with a status line reading Sent'),
    ('relaunch', 'After app.terminate() + app.launch() the text is still shown, still Sent'),
    ('preview', "The chat-list row chat-row-note-to-self previews the text (its value contains it)"),
]


def certificate(scratch):
    """A self-signed CA certificate that is also the server certificate for IP 127.0.0.1 (ATS: RSA 2048, SHA-256,
    serverAuth, short validity)."""
    cert, key = scratch / 'relay.pem', scratch / 'relay.key'
    openssl = shutil.which('openssl', path='/opt/homebrew/bin:/usr/local/bin:/usr/bin') or 'openssl'
    relaykit.run([openssl, 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-sha256', '-days', '2',
                  '-keyout', str(key), '-out', str(cert), '-subj', '/CN=msgr NTS proof 127.0.0.1',
                  '-addext', 'subjectAltName=IP:127.0.0.1', '-addext', 'extendedKeyUsage=serverAuth',
                  '-addext', 'basicConstraints=critical,CA:TRUE', '-addext', 'keyUsage=critical,digitalSignature,'
                  'keyEncipherment,keyCertSign'])
    return cert, key


def tls_context(cert, key):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(cert, key)
    return context


def tls_front(context, port, upstream_port):
    """Terminates TLS on `port` and pipes every connection's bytes to the plain relay."""
    listener = socket.socket()
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind(('127.0.0.1', port))
    listener.listen(64)

    def pipe(source, sink):
        try:
            while chunk := source.recv(65536):
                sink.sendall(chunk)
        except OSError:
            pass
        finally:
            for end in (source, sink):
                try:
                    end.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass

    def serve(raw):
        try:
            client = context.wrap_socket(raw, server_side=True)
        except (OSError, ssl.SSLError):
            raw.close()
            return
        upstream = socket.create_connection(('127.0.0.1', upstream_port))
        threading.Thread(target=pipe, args=(client, upstream), daemon=True).start()
        pipe(upstream, client)

    def accept():
        while True:
            try:
                raw, _ = listener.accept()
            except OSError:
                return
            threading.Thread(target=serve, args=(raw,), daemon=True).start()
    threading.Thread(target=accept, daemon=True).start()
    return listener


def code_helper(context, relay_log):
    """GET /code: the newest verificationCode the relay's log sender wrote, waiting up to 60 s for one."""
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):  # noqa: N802 (http.server's name)
            codes = []

            def logged():
                for line in Path(relay_log).read_text().splitlines():
                    try:
                        entry = json.loads(line)
                    except ValueError:
                        continue
                    if 'verificationCode' in entry:
                        codes.append(str(entry['verificationCode']))
                return bool(codes)
            deadline = time.monotonic() + 60
            while not logged() and time.monotonic() < deadline:
                time.sleep(0.25)
            body = (codes[-1] if self.path.startswith('/code') and codes else '').encode()
            self.send_response(200 if body else 404)
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    httpd = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    httpd.socket = context.wrap_socket(httpd.socket, server_side=True)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd


def start_relay(entry, database_url, public_base, log_path):
    port = relaykit.free_port()
    env = {k: v for k, v in os.environ.items() if not k.startswith('MSGR_')}
    env.update({
        'PORT': str(port), 'DATABASE_URL': database_url, 'PUBLIC_BASE_URL': public_base,
        'VERIFICATION_SENDER': 'log', 'ARGON2_MEMORY_KIB': '19456', 'RATE_LIMIT_PER_MIN': '6000',
        'NUMBER_HASH_PEPPER': base64.b64encode(os.urandom(32)).decode(),
        'MSGR_DESTINATION_SEAL_SECRET': base64.b64encode(os.urandom(32)).decode(),
    })
    log = open(log_path, 'w')
    process = subprocess.Popen(['node', str(entry)], env=env, stdout=log, stderr=subprocess.STDOUT)

    def healthy():
        if process.poll() is not None:
            raise SystemExit(f'note-to-self-evidence: msgr-server exited {process.returncode}; see {log_path}')
        try:
            return urllib.request.urlopen(f'http://127.0.0.1:{port}/healthz', timeout=2).status == 200
        except OSError:
            return False
    relaykit.wait_for('msgr-server /healthz', healthy, 90)
    return process, port


def simulator_udid():
    devices = json.loads(relaykit.run(['xcrun', 'simctl', 'list', '-j', 'devices', 'available']))['devices']
    runtime_suffix = 'iOS-' + IOS_VERSION.replace('.', '-')
    for runtime, entries in devices.items():
        if runtime.endswith(runtime_suffix):
            for device in entries:
                if device['name'] == SIMULATOR:
                    return device['udid']
    raise SystemExit(f'note-to-self-evidence: no available {SIMULATOR} simulator on iOS {IOS_VERSION}')


def prepare_simulator(udid, cert):
    """Boots it, forgets any earlier registration (app + keychain) and trusts this run's certificate."""
    subprocess.run(['xcrun', 'simctl', 'boot', udid], capture_output=True)
    relaykit.run(['xcrun', 'simctl', 'bootstatus', udid, '-b'])
    subprocess.run(['xcrun', 'simctl', 'uninstall', udid, BUNDLE_ID], capture_output=True)
    relaykit.run(['xcrun', 'simctl', 'keychain', udid, 'reset'])
    relaykit.run(['xcrun', 'simctl', 'keychain', udid, 'add-root-cert', str(cert)])


def ui_results(result_bundle):
    if not result_bundle.is_dir():
        return {}
    raw = subprocess.run(['xcrun', 'xcresulttool', 'get', 'test-results', 'tests', '--path', str(result_bundle)],
                         capture_output=True, text=True)
    return json.loads(raw.stdout) if raw.returncode == 0 and raw.stdout.strip() else {}


def case_result(results):
    def nodes(node):
        yield node
        for child in node.get('children', []):
            yield from nodes(child)
    for root in results.get('testNodes', []):
        for node in nodes(root):
            if node.get('nodeType') == 'Test Case' and node.get('nodeIdentifier') == TEST_CASE:
                return node.get('result', '?')
    return 'Did not run'


def write_evidence(summary, results):
    EVIDENCE.mkdir(parents=True, exist_ok=True)
    (EVIDENCE / 'run.json').write_text(json.dumps(summary, indent=2, sort_keys=True) + '\n')
    (EVIDENCE / 'ui-tests.json').write_text(json.dumps(results, indent=2, sort_keys=True) + '\n')
    result = summary.get('uiTest', {}).get('result', 'Did not run')
    lines = [f"MSGR-4.23-IOS Note to Self on a simulator against a local relay — {summary['finishedAt']}",
             f"simulator: {summary.get('simulator', 'none')}; msgr-server {summary['server']['commit']}",
             f"xcodebuild exit {summary.get('uiTest', {}).get('exit')}; {TEST_CASE}: {result}"]
    for key, text in STEPS:
        lines.append(f"{'PASS' if result == 'Passed' else 'UNVERIFIED'}  {key}: {text}")
    lines.append(f"relay log holds the note's text: {'YES (FAIL)' if summary['leaks'] else 'no'}")
    lines.append('EVIDENCE HOLDS: every step ran and passed' if summary['passed'] else 'EVIDENCE INCOMPLETE')
    (EVIDENCE / 'summary.txt').write_text('\n'.join(lines) + '\n')
    print('\n'.join(lines))


def main():
    repo = relaykit.server_repo()
    stamp = dt.datetime.now(dt.timezone.utc).strftime('%Y%m%dT%H%M%SZ')
    scratch = ROOT / '.build/note-to-self-evidence' / stamp
    scratch.mkdir(parents=True)
    pg_name = f'msgr-nts-proof-{os.getpid()}'
    body = f'Note to self {base64.b32encode(os.urandom(5)).decode().lower()}'
    relay = front = helper = None
    results = {}
    summary = {'passed': False, 'leaks': [], 'body': body}
    try:
        cert, key = certificate(scratch)
        context = tls_context(cert, key)
        relay_log = scratch / 'relay.log'
        relay_log.touch()
        database_url = relaykit.postgres(pg_name)
        entry = relaykit.build_server(repo, scratch)
        # The front's port is the relay's PUBLIC_BASE_URL, so it is chosen before the relay starts.
        front_port = relaykit.free_port()
        base = f'https://127.0.0.1:{front_port}'
        relay, relay_port = start_relay(entry, database_url, base, relay_log)
        front = tls_front(context, front_port, relay_port)
        helper = code_helper(context, relay_log)
        udid = simulator_udid()
        prepare_simulator(udid, cert)
        summary['simulator'] = f'{SIMULATOR} iOS {IOS_VERSION} ({udid})'
        relaykit.run(['xcodegen', 'generate', '--quiet'], cwd=ROOT)
        result_bundle = scratch / 'ui.xcresult'
        env = dict(os.environ,
                   TEST_RUNNER_MSGR_NTS_RELAY=f'https://127.0.0.1:{helper.server_address[1]}',
                   TEST_RUNNER_MSGR_NTS_NUMBER=NUMBER, TEST_RUNNER_MSGR_NTS_BODY=body)
        test = subprocess.run([
            'xcodebuild', 'test', '-workspace', 'xcode/Msgr.xcworkspace', '-scheme', 'Msgr',
            '-destination', f'id={udid}', '-derivedDataPath', '.build/NoteToSelfDerivedData',
            '-resultBundlePath', str(result_bundle), f'-only-testing:{TEST_ID}', '-parallel-testing-enabled', 'NO',
            '-disableAutomaticPackageResolution', '-onlyUsePackageVersionsFromResolvedFile', '-skipPackageUpdates',
            f'MSGR_BASE_URL={base}',
            # The team (testflight.yml passes DEVELOPMENT_TEAM the same way): without it $(AppIdentifierPrefix) is
            # empty or whatever team this Mac's Xcode resolves, the keychain-access-groups entitlement never names
            # MsgrKeychain.sharedAccessGroup and the simulator's real Keychain refuses the credential write ("Could not
            # save this device's credential").
            f'DEVELOPMENT_TEAM={TEAM_ID}', f'AppIdentifierPrefix={TEAM_ID}.',
        ], cwd=ROOT, env=env, capture_output=True, text=True)
        (scratch / 'xcodebuild.log').write_text(test.stdout + test.stderr)
        xcent = ROOT / ('.build/NoteToSelfDerivedData/Build/Intermediates.noindex/Msgr.build/Debug-iphonesimulator/'
                        'Msgr.build/Msgr.app-Simulated.xcent')
        summary['keychainAccessGroups'] = (plistlib.loads(xcent.read_bytes()).get('keychain-access-groups', [])
                                           if xcent.is_file() else [])
        results = ui_results(result_bundle)
        summary['uiTest'] = {'exit': test.returncode, 'result': case_result(results),
                             'resultBundle': str(result_bundle.relative_to(ROOT))}
        relay_text = relay_log.read_text()
        summary['leaks'] = [needle for needle in (body,) if needle in relay_text]
        summary['relayLog'] = str(relay_log.relative_to(ROOT))
        summary['passed'] = (test.returncode == 0 and summary['uiTest']['result'] == 'Passed'
                             and not summary['leaks'])
        if not summary['passed']:
            print((test.stdout + test.stderr)[-6000:], file=sys.stderr)
    finally:
        for server in (helper,):
            if server is not None:
                server.shutdown()
        if front is not None:
            front.close()
        if relay is not None:
            relay.terminate()
            relay.wait(timeout=20)
        subprocess.run(['docker', 'rm', '-f', pg_name], capture_output=True)
    summary['finishedAt'] = dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
    summary['server'] = {
        'commit': relaykit.run(['git', '-C', str(repo), 'rev-parse', '--short=12', 'HEAD']).strip(),
        'uncommittedSourceChanges': bool(relaykit.run(['git', '-C', str(repo), 'status', '--porcelain', '--', 'src',
                                                       'migrations', 'package.json', 'package-lock.json']).strip()),
    }
    summary['test'] = TEST_CASE
    write_evidence(summary, results)
    return 0 if summary['passed'] else 1


if __name__ == '__main__':
    sys.exit(main())

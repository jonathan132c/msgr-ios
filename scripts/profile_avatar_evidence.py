#!/usr/bin/env python3
"""MSGR-2.15-IOS AC1 + AC2: the driven two-client profile-picture proof against a LOCAL RELAY.

Boots, all on 127.0.0.1 and all torn down at exit:
  1. Postgres (a throwaway postgres:16-alpine container);
  2. msgr-server from its own checkout (src + migrations + lockfile copied into this run's scratch directory, `npm ci`
     and tsc there, never in the server repo), started through dist/server/entry.js so its migrations run, with
     VERIFICATION_SENDER=log;
  3. an S3-compatible object store over TLS (a self-signed certificate for IP 127.0.0.1) that VERIFIES every SigV4
     presigned signature the relay mints, refuses an Authorization header, and logs method / key / status only.
Then verifies two registration sessions (the code read from the relay's log sender), runs
LiveProfileAvatarTwoClientTests with MSGR_AVATAR_LIVE_DIR, scans the relay log for leaks and writes the evidence to
docs/evidence/msgr-2-15-ios/two-client/. Exit 0 only when every step passed.

    bash scripts/profile-avatar-evidence.sh            # MSGR_SERVER_REPO=<msgr-server checkout> to override
"""
import base64
import datetime as dt
import hashlib
import hmac
import json
import os
import shutil
import socket
import ssl
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
EVIDENCE = ROOT / 'docs/evidence/msgr-2-15-ios/two-client'
TEST = 'MsgrAppShellTests.LiveProfileAvatarTwoClientTests'
BUCKET = 'msgr-avatar-proof'
ACCESS_KEY = 'proof-access-key'
SECRET_KEY = base64.b64encode(os.urandom(24)).decode()
REGION = 'us-east-1'
SCREENSHOTS = ['b-chat-row-p1.png', 'b-header-p1.png', 'b-chat-row-p2.png', 'b-header-p2.png']


def server_repo():
    override = os.environ.get('MSGR_SERVER_REPO')
    candidates = [Path(override)] if override else [ROOT.parent / 'msgr-server', ROOT.parent.parent / 'msgr-server']
    for candidate in candidates:
        if (candidate / 'src/server/entry.ts').is_file() and (candidate / 'package-lock.json').is_file():
            return candidate.resolve()
    sys.exit('profile-avatar-evidence: no msgr-server checkout found (set MSGR_SERVER_REPO)')


def free_port():
    with socket.socket() as probe:
        probe.bind(('127.0.0.1', 0))
        return probe.getsockname()[1]


def run(argv, **kwargs):
    return subprocess.run(argv, check=True, capture_output=True, text=True, **kwargs).stdout


def wait_for(what, probe, timeout):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if probe():
            return
        time.sleep(0.25)
    raise SystemExit(f'profile-avatar-evidence: timed out waiting for {what}')


# ---- S3-compatible object store ------------------------------------------------------------------------------

def sigv4_ok(method, raw_path, raw_query, headers):
    """Re-derive the relay's SigV4 query presign (UNSIGNED-PAYLOAD) and compare; 'valid' or why not."""
    if '&X-Amz-Signature=' not in raw_query:
        return 'unsigned'
    canonical_query, signature = raw_query.rsplit('&X-Amz-Signature=', 1)
    params = dict(urllib.parse.parse_qsl(canonical_query, keep_blank_values=True))
    try:
        access, day, region, service, terminal = params['X-Amz-Credential'].split('/')
        date = params['X-Amz-Date']
        signed = params['X-Amz-SignedHeaders'].split(';')
        expires = int(params['X-Amz-Expires'])
    except (KeyError, ValueError):
        return 'malformed'
    if (access, region, service, terminal) != (ACCESS_KEY, REGION, 's3', 'aws4_request'):
        return 'wrong-scope'
    issued = dt.datetime.strptime(date, '%Y%m%dT%H%M%SZ').replace(tzinfo=dt.timezone.utc)
    if dt.datetime.now(dt.timezone.utc) > issued + dt.timedelta(seconds=expires):
        return 'expired'
    canonical_headers = ''.join(f'{name}:{(headers.get(name) or "").strip()}\n' for name in signed)
    request = '\n'.join([method, raw_path, canonical_query, canonical_headers, ';'.join(signed), 'UNSIGNED-PAYLOAD'])
    to_sign = '\n'.join(['AWS4-HMAC-SHA256', date, f'{day}/{region}/s3/aws4_request',
                         hashlib.sha256(request.encode()).hexdigest()])
    key = f'AWS4{SECRET_KEY}'.encode()
    for part in (day, region, 's3', 'aws4_request'):
        key = hmac.new(key, part.encode(), hashlib.sha256).digest()
    expected = hmac.new(key, to_sign.encode(), hashlib.sha256).hexdigest()
    return 'valid' if hmac.compare_digest(expected, signature) else 'bad-signature'


def object_store(cert, key, log_path):
    objects = {}
    lock = threading.Lock()

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):  # never print URLs (they carry signatures)
            pass

        def handle_one(self):
            raw_path, _, raw_query = self.path.partition('?')
            prefix = f'/{BUCKET}/'
            object_key = urllib.parse.unquote(raw_path[len(prefix):]) if raw_path.startswith(prefix) else ''
            verdict = sigv4_ok(self.command, raw_path, raw_query, self.headers)
            authorization = 'Authorization' in self.headers
            body = b''
            if self.command == 'PUT':
                body = self.rfile.read(int(self.headers.get('Content-Length') or 0))
            if verdict != 'valid' or authorization or not object_key:
                status, payload = 403, b''
            elif self.command == 'PUT':
                with lock:
                    objects[object_key] = body
                status, payload = 200, b''
            elif self.command == 'GET':
                with lock:
                    stored = objects.get(object_key)
                status, payload = (200, stored) if stored is not None else (404, b'')
            else:
                with lock:
                    objects.pop(object_key, None)
                status, payload = 204, b''
            with lock, open(log_path, 'a') as log:
                log.write(json.dumps({'method': self.command, 'key': object_key, 'status': status,
                                      'authorization': authorization, 'signature': verdict}) + '\n')
            self.send_response(status)
            self.send_header('Content-Length', str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

        do_PUT = do_GET = do_DELETE = handle_one

    httpd = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    httpd.socket = context.wrap_socket(httpd.socket, server_side=True)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd


def certificate(scratch):
    cert, key, der = scratch / 'store.pem', scratch / 'store.key', scratch / 'store.der'
    openssl = shutil.which('openssl', path='/opt/homebrew/bin:/usr/local/bin:/usr/bin') or 'openssl'
    run([openssl, 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-sha256', '-days', '2',
         '-keyout', str(key), '-out', str(cert), '-subj', '/CN=127.0.0.1',
         '-addext', 'subjectAltName=IP:127.0.0.1', '-addext', 'extendedKeyUsage=serverAuth'])
    run([openssl, 'x509', '-in', str(cert), '-outform', 'der', '-out', str(der)])
    return cert, key, der


# ---- relay ----------------------------------------------------------------------------------------------------

def postgres(name):
    password = base64.b16encode(os.urandom(12)).decode()
    run(['docker', 'run', '-d', '--rm', '--name', name, '-e', f'POSTGRES_PASSWORD={password}',
         '-e', 'POSTGRES_DB=msgr', '-p', '127.0.0.1::5432', 'postgres:16-alpine'])
    port = run(['docker', 'port', name, '5432/tcp']).strip().splitlines()[0].rsplit(':', 1)[1]

    def ready():
        probe = subprocess.run(['docker', 'exec', name, 'pg_isready', '-U', 'postgres', '-d', 'msgr', '-h', '127.0.0.1'],
                               capture_output=True)
        return probe.returncode == 0
    wait_for('postgres', ready, 60)
    return f'postgres://postgres:{password}@127.0.0.1:{port}/msgr'


def build_server(repo, scratch):
    """A private copy of the committed server (src, migrations, the lockfile's exact dependencies), built in scratch:
    the server checkout is only read, so a stale node_modules there can neither break nor be repaired by this run."""
    out = scratch / 'server'
    out.mkdir(parents=True)
    for name in ('package.json', 'package-lock.json', 'tsconfig.json'):
        shutil.copyfile(repo / name, out / name)
    for name in ('src', 'migrations'):
        shutil.copytree(repo / name, out / name)
    run(['npm', 'ci', '--ignore-scripts', '--no-audit', '--no-fund'], cwd=out)
    run([str(out / 'node_modules/.bin/tsc'), '-p', str(out / 'tsconfig.json'),
         '--declaration', 'false', '--sourceMap', 'false'])
    return out / 'dist/server/entry.js'


def start_relay(entry, database_url, store_port, cert, log_path):
    port = free_port()
    env = {k: v for k, v in os.environ.items() if not k.startswith('MSGR_')}
    env.update({
        'PORT': str(port), 'DATABASE_URL': database_url, 'PUBLIC_BASE_URL': f'http://127.0.0.1:{port}',
        'VERIFICATION_SENDER': 'log', 'ARGON2_MEMORY_KIB': '19456', 'RATE_LIMIT_PER_MIN': '6000',
        'NUMBER_HASH_PEPPER': base64.b64encode(os.urandom(32)).decode(),
        'MSGR_DESTINATION_SEAL_SECRET': base64.b64encode(os.urandom(32)).decode(),
        'OBJECT_STORE_ENDPOINT': f'https://127.0.0.1:{store_port}', 'OBJECT_STORE_REGION': REGION,
        'OBJECT_STORE_BUCKET': BUCKET, 'OBJECT_STORE_ACCESS_KEY_ID': ACCESS_KEY,
        'OBJECT_STORE_SECRET_ACCESS_KEY': SECRET_KEY, 'NODE_EXTRA_CA_CERTS': str(cert),
    })
    log = open(log_path, 'w')
    process = subprocess.Popen(['node', str(entry)], env=env, stdout=log, stderr=subprocess.STDOUT)
    base = f'http://127.0.0.1:{port}'

    def healthy():
        if process.poll() is not None:
            raise SystemExit(f'profile-avatar-evidence: msgr-server exited {process.returncode}; see {log_path}')
        try:
            return urllib.request.urlopen(f'{base}/healthz', timeout=2).status == 200
        except OSError:
            return False
    wait_for('msgr-server /healthz', healthy, 90)
    return process, base


def call(base, method, path, body):
    request = urllib.request.Request(f'{base}{path}', method=method, data=json.dumps(body).encode(),
                                     headers={'Content-Type': 'application/json'})
    with urllib.request.urlopen(request, timeout=10) as response:
        raw = response.read()
        return json.loads(raw) if raw else {}


def verified_session(base, number, log_path):
    session = call(base, 'POST', '/v1/registration/session', {'number': number})['sessionId']
    seen = len(Path(log_path).read_text().splitlines())
    call(base, 'POST', f'/v1/registration/session/{session}/code', {'transport': 'sms'})
    codes = []

    def code_logged():
        for line in Path(log_path).read_text().splitlines()[seen:]:
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            if 'verificationCode' in entry:
                codes.append(entry['verificationCode'])
        return bool(codes)
    wait_for('the verification code in the relay log', code_logged, 15)
    call(base, 'PUT', f'/v1/registration/session/{session}/verify', {'code': codes[-1]})
    return session


# ---- evidence -------------------------------------------------------------------------------------------------

def leaks(relay_log):
    """What must never appear in the relay log: decrypted names, presigned signatures, plaintext pictures."""
    text = Path(relay_log).read_text()
    return [needle for needle in ('Avery Proof', 'X-Amz-Signature', 'X-Amz-Credential') if needle in text]


def write_evidence(summary):
    EVIDENCE.mkdir(parents=True, exist_ok=True)
    (EVIDENCE / 'run.json').write_text(json.dumps(summary, indent=2, sort_keys=True) + '\n')
    status = 'PASS' if summary['passed'] else 'FAIL'
    steps = summary.get('steps', {})

    def mark(step):
        return steps.get(step, 'FAIL' if summary['passed'] is False else 'UNVERIFIED')
    rows = [
        ('2', "A's save uploads the sealed avatar (presigned PUT, signature verified, no Authorization) and "
              '`PUT /v1/profile` carries its `avatarKey`', mark('2'), ''),
        ('4', "B's chat row for A draws P1 (`ConversationRowView` rendered)", mark('4-row'), 'b-chat-row-p1.png'),
        ('4', "B's conversation header draws P1 (`ConversationHeader` rendered)", mark('4-header'),
         'b-header-p1.png'),
        ('6', "After A changes to P2 and B's next fetch, the row draws P2, not P1", mark('6-row'),
         'b-chat-row-p2.png'),
        ('6', "After A changes to P2 and B's next fetch, the header draws P2, not P1", mark('6-header'),
         'b-header-p2.png'),
        ('6', 'No decrypted name or presigned URL in the relay log', 'PASS' if not summary['leaks'] else 'FAIL', ''),
    ]
    table = '\n'.join(f'| {s} | {o} | {r} | {f"[{f}]({f})" if f else ""} |' for s, o, r, f in rows)
    (EVIDENCE / 'README.md').write_text(f"""# MSGR-2.15-IOS — driven two-client avatar proof (AC1 + AC2)

**Status: {status}** — run {summary['finishedAt']} by `scripts/profile-avatar-evidence.sh` against a local msgr-server
(`{summary['server']['commit']}`), a throwaway Postgres and a TLS S3-compatible object store that verified every
presigned signature. Two clients, A and B, each composed like the app (`AppEnvironment`, `ProfileHub`,
`LiveProfileEditor`, `LiveConversationMessaging`, `makeDeliveryParts`, `makeChatList`, `makeConversation`), registered
with real verified sessions; `LiveProfileAvatarTwoClientTests` drives them and renders B's screens. Object-store
requests: {summary['objectStore']}. Full record: [run.json](run.json).

| Step | Observation | Result | Screenshot |
| --- | --- | --- | --- |
{table}

The step numbers are the procedure's in [docs/manual-tests.md](../../../manual-tests.md) ("MSGR-2.15-IOS — profile
picture shared and changed across two devices"). B's next fetch is the foreground profile refresh after the 6 h stale
window; the test moves B's last-fetch time back by that window instead of waiting it out.
""")


def main():
    repo = server_repo()
    stamp = dt.datetime.now(dt.timezone.utc).strftime('%Y%m%dT%H%M%SZ')
    scratch = ROOT / '.build/profile-avatar-evidence' / stamp
    live = scratch / 'live'
    shots = live / 'screenshots'
    shots.mkdir(parents=True)
    pg_name = f'msgr-avatar-proof-{os.getpid()}'
    relay = store = None
    summary = {'passed': False, 'leaks': [], 'steps': {}, 'objectStore': {}}
    try:
        cert, key, der = certificate(scratch)
        object_log = live / 'object-store.jsonl'
        object_log.touch()
        store = object_store(cert, key, object_log)
        database_url = postgres(pg_name)
        relay_log = scratch / 'relay.log'
        relay, base = start_relay(build_server(repo, scratch), database_url, store.server_address[1], cert, relay_log)
        sessions = [verified_session(base, number, relay_log) for number in ('+14155550151', '+14155550152')]
        (live / 'config.json').write_text(json.dumps({
            'baseURL': base, 'certificateDER': str(der), 'objectLog': str(object_log),
            'sessionA': sessions[0], 'sessionB': sessions[1], 'evidenceDir': str(shots),
        }))
        env = dict(os.environ, MSGR_AVATAR_LIVE_DIR=str(live))
        test = subprocess.run(['swift', 'test', '--filter', TEST], cwd=ROOT, env=env, capture_output=True, text=True)
        (scratch / 'swift-test.log').write_text(test.stdout + test.stderr)
        executed = 'Executed 1 test, with 0 failures' in test.stdout + test.stderr
        result = live / 'result.json'
        summary['steps'] = json.loads(result.read_text())['steps'] if result.is_file() else {}
        summary['leaks'] = leaks(relay_log)
        requests = [json.loads(line) for line in object_log.read_text().splitlines()]
        summary['objectStore'] = {
            f'{m}': sum(1 for r in requests if r['method'] == m) for m in ('PUT', 'GET', 'DELETE')
        }
        summary['objectStore']['unsignedOrRefused'] = sum(1 for r in requests if r['status'] == 403)
        summary['swiftTest'] = {'exit': test.returncode, 'executedWithoutFailures': executed}
        summary['passed'] = (test.returncode == 0 and executed and not summary['leaks']
                             and len(summary['steps']) == 5 and summary['objectStore']['unsignedOrRefused'] == 0)
        if not summary['passed']:
            print((test.stdout + test.stderr)[-6000:], file=sys.stderr)
    finally:
        if relay is not None:
            relay.terminate()
            relay.wait(timeout=20)
        if store is not None:
            store.shutdown()
        subprocess.run(['docker', 'rm', '-f', pg_name], capture_output=True)
    summary['finishedAt'] = dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
    summary['server'] = {
        'commit': run(['git', '-C', str(repo), 'rev-parse', '--short=12', 'HEAD']).strip(),
        'uncommittedSourceChanges': bool(run(['git', '-C', str(repo), 'status', '--porcelain', '--', 'src',
                                              'migrations', 'package.json', 'package-lock.json']).strip()),
    }
    summary['test'] = TEST
    EVIDENCE.mkdir(parents=True, exist_ok=True)
    for name in SCREENSHOTS:
        if (shots / name).is_file():
            shutil.copyfile(shots / name, EVIDENCE / name)
    write_evidence(summary)
    print(json.dumps(summary, indent=2, sort_keys=True))
    return 0 if summary['passed'] else 1


if __name__ == '__main__':
    sys.exit(main())

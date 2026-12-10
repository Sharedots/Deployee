"""Pair the Android app with a trusted Git checkout or managed project workspace on this runner."""

import argparse
from collections import deque
from hashlib import sha256
import hmac
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import secrets
import shutil
import ssl
import subprocess
import sys
import tempfile
import threading
from urllib.parse import parse_qs, urlparse
import zipfile

from runner.legacy_python import deployee_runner as runner


FIELDS = (
    'revision', 'directory', 'runtime', 'version', 'install', 'build', 'start',
    'health-path', 'port', 'cpu-cores', 'memory-mib', 'image',
)

PROJECT_RE = re.compile(r'^[a-z0-9][a-z0-9._-]{0,63}$')
REV_RE = re.compile(r'^[a-f0-9]{40}$|^[a-f0-9]{64}$')
MAX_IMPORT_ZIP_BYTES = 64 * 1024 * 1024
MAX_IMPORT_EXTRACTED_BYTES = 192 * 1024 * 1024
MAX_IMPORT_FILE_BYTES = 48 * 1024 * 1024

_SECRET_PATTERNS = (
    re.compile(r'(Bearer\s+)[A-Za-z0-9._~+/=-]{8,}', re.IGNORECASE),
    re.compile(r'\b(?:gh[pousr]_[A-Za-z0-9_]{10,}|github_pat_[A-Za-z0-9_]{10,})'),
)


def redact_secrets(text):
    if not text:
        return text
    text = _SECRET_PATTERNS[0].sub(r'\1[REDACTED]', text)
    text = _SECRET_PATTERNS[1].sub('[REDACTED]', text)
    return text


class MobileRunner:
    def __init__(self, repo, state, env_file=None, project_name=None):
        self.repo = repo
        self.state = state
        self.env_file = env_file
        self.project_name = project_name or repo.name
        self.lock = threading.Lock()
        self.job = None
        self.lines = deque(maxlen=100)
        self.revision_map = {}
        self._load_meta()

    def _meta_path(self):
        return self.state / 'project.json'

    def _load_meta(self):
        path = self._meta_path()
        if path.is_file():
            try:
                data = json.loads(path.read_text(encoding='utf-8'))
                if isinstance(data.get('repo_name'), str):
                    self.project_name = data['repo_name']
                if isinstance(data.get('revisions'), dict):
                    self.revision_map = dict(data['revisions'])
            except (OSError, ValueError):
                pass

    def _save_meta(self, repo_name=None, branch=None, github_rev=None, local_rev=None):
        self.state.mkdir(mode=0o700, parents=True, exist_ok=True)
        if repo_name:
            self.project_name = repo_name
        if github_rev and local_rev:
            self.revision_map[github_rev] = local_rev
        payload = {
            'repo_name': self.project_name,
            'branch': branch,
            'revisions': self.revision_map,
        }
        self._meta_path().write_text(json.dumps(payload, indent=2), encoding='utf-8')

    def _resolve_revision(self, rev):
        if not rev:
            return None
        return self.revision_map.get(rev, rev)

    def args(self, action, data):
        args = [sys.executable, '-m', 'runner.legacy_python.deployee_runner', '--state', str(self.state), action]
        if action != 'rollback':
            if not (data.get('runtime') == 'image' and not self.repo.exists()):
                args.append(str(self.repo))
            for field in FIELDS:
                value = data.get(field)
                if value is not None and (not isinstance(value, str) or len(value) > 4096
                                          or '\x00' in value):
                    raise ValueError(f'Invalid {field}.')
                if field == 'revision' and value:
                    value = self._resolve_revision(value)
                if value:
                    args.append(f'--{field}={value}')
        return args

    def preview(self, data):
        requested_rev = data.get('revision')
        result = subprocess.run(self.args('plan', data), capture_output=True, text=True, timeout=20)
        if result.returncode:
            raise ValueError(result.stderr.strip()[-3000:] or 'Could not plan this deployment.')
        planned = json.loads(result.stdout)
        if requested_rev and REV_RE.fullmatch(requested_rev) and requested_rev in self.revision_map:
            planned['revision'] = requested_rev
        return planned

    def status(self):
        releases = runner.read_state(self.state / 'releases.json')
        active = releases.get('active')
        container_stats = None
        if active and active.get('container'):
            try:
                res = subprocess.run(
                    ['docker', 'stats', '--no-stream', '--format', '{{.CPUPerc}}|{{.MemUsage}}', active['container']],
                    capture_output=True, text=True, timeout=3,
                )
                if res.returncode == 0 and '|' in res.stdout:
                    cpu, mem = res.stdout.strip().split('|', 1)
                    container_stats = {'cpu_percent': cpu.strip(), 'memory_usage': mem.strip()}
            except (OSError, subprocess.SubprocessError):
                pass
        with self.lock:
            payload = dict(project=self.project_name, **releases, job=self.job, output=redact_secrets(''.join(self.lines)[-24000:]))
            if container_stats is not None:
                payload['container_stats'] = container_stats
            return payload

    def logs(self):
        active = runner.read_state(self.state / 'releases.json').get('active')
        if not active:
            return ''
        result = subprocess.run(
            ['docker', 'logs', '--tail', '100', '--', active['container']],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, encoding='utf-8',
            errors='replace', timeout=8,
        )
        return redact_secrets(result.stdout[-24000:])

    def stop_active(self):
        with runner.lock_state_or_none(self.state) if hasattr(runner, 'lock_state_or_none') else runner.locked_state(self.state) as file:
            releases = runner.read_state(file)
            active = releases.get('active')
            if active:
                try:
                    runner.command('docker', 'rm', '-f', active['container'], capture=True)
                except runner.RunnerError:
                    pass
                runner.promote(file, None, releases.get('previous'))
        return {'stopped': True}

    def start(self, action, data):
        if action == 'deploy' and not REV_RE.fullmatch(data.get('revision') or ''):
            raise ValueError('Preview the deployment before starting it.')
        args = self.args(action, data)
        env = data.get('env', {})
        if not isinstance(env, dict) or len(env) > 100:
            raise ValueError('Provide at most 100 environment variables.')
        for key, value in env.items():
            if (not re.fullmatch(r'[A-Za-z_][A-Za-z_0-9]*', key) or key == 'PORT'
                    or not isinstance(value, str) or any(x in value for x in ('\n', '\r', '\x00'))):
                raise ValueError('Use valid environment names and one-line values. PORT is assigned by the runner.')
        with self.lock:
            if self.job == 'running':
                raise ValueError('A deployment operation is already running.')
            self.job = 'running'
            self.lines.clear()
        threading.Thread(target=self.run, args=(action, args, env), name='deployee-job').start()

    def run(self, action, args, env):
        success = False
        try:
            with tempfile.TemporaryDirectory(prefix='deployee-env-') as directory:
                env_file = self.env_file
                if env:
                    env_file = Path(directory) / 'runtime.env'
                    base = self.env_file.read_text(encoding='utf-8') if self.env_file else ''
                    overrides = '\n'.join(f'{key}={value}' for key, value in env.items())
                    env_file.write_text(base.rstrip('\n') + '\n' + overrides + '\n', encoding='utf-8')
                if env_file and action == 'deploy':
                    args.extend(['--env-file', str(env_file)])
                with subprocess.Popen(
                    args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                    encoding='utf-8', errors='replace',
                ) as process:
                    for chunk in iter(lambda: process.stdout.readline(4096), ''):
                        with self.lock:
                            self.lines.append(redact_secrets(chunk))
                    success = process.wait() == 0
        except OSError as error:
            with self.lock:
                self.lines.append(f'Runner could not start the operation: {type(error).__name__}.')
        finally:
            with self.lock:
                self.job = 'succeeded' if success else 'failed'

    def import_zip(self, raw_bytes, github_revision, repo_name=None, branch=None):
        if not REV_RE.fullmatch(github_revision or ''):
            raise ValueError('Provide a valid 40- or 64-character commit revision.')
        if not 0 < len(raw_bytes) <= MAX_IMPORT_ZIP_BYTES:
            raise ValueError('Archive size is outside allowed limits.')
        with tempfile.TemporaryDirectory(prefix='deployee-import-') as tmp:
            extracted = Path(tmp) / 'source'
            extracted.mkdir()
            _safe_extract_zip(raw_bytes, extracted)
            self.repo.parent.mkdir(parents=True, exist_ok=True)
            if not (self.repo / '.git').is_dir():
                if self.repo.exists():
                    shutil.rmtree(self.repo)
                self.repo.mkdir(parents=True, exist_ok=True)
                runner.command('git', 'init', '-q', cwd=self.repo)
            else:
                for item in self.repo.iterdir():
                    if item.name == '.git':
                        continue
                    if item.is_dir():
                        shutil.rmtree(item)
                    else:
                        item.unlink()
            for item in extracted.iterdir():
                dest = self.repo / item.name
                if item.is_dir():
                    shutil.copytree(item, dest)
                else:
                    shutil.copy2(item, dest)
            runner.command('git', 'add', '-A', cwd=self.repo)
            runner.command(
                'git', '-c', 'user.name=DePloyee', '-c', 'user.email=deployee@local',
                'commit', '--allow-empty', '-qm', f'Import {github_revision}',
                cwd=self.repo,
            )
            local_commit = runner.command('git', 'rev-parse', 'HEAD', capture=True, cwd=self.repo).strip()
            self._save_meta(
                repo_name=repo_name or self.project_name,
                branch=branch,
                github_rev=github_revision,
                local_rev=local_commit,
            )
            return {'project': self.project_name, 'revision': github_revision, 'local_commit': local_commit}


def _safe_extract_zip(raw_bytes, output_dir):
    total_bytes = 0
    with zipfile.ZipFile(io.BytesIO(raw_bytes)) as zf:
        entries = zf.infolist()
        if not 1 <= len(entries) <= 16000:
            raise ValueError('Archive entry count is invalid.')
        # Reject any unsafe path segments before prefix detection.
        top_dirs = set()
        for info in entries:
            name = info.filename.rstrip('/')
            if not name:
                continue
            if '\\' in info.filename or ':' in info.filename or info.filename.startswith('/'):
                raise ValueError(f'Unsafe archive path: {info.filename}')
            raw_parts = name.split('/')
            if any(p in ('', '.', '..') for p in raw_parts):
                raise ValueError(f'Unsafe archive path: {info.filename}')
            top_dirs.add(raw_parts[0])
        strip_prefix = len(top_dirs) == 1 and any('/' in e.filename.rstrip('/') for e in entries)
        for info in entries:
            # Reject symlinks (external_attr >> 16 == 0o120000)
            mode = (info.external_attr >> 16) & 0o170000
            if mode == 0o120000:
                raise ValueError('Symlinks are not supported in repository archives.')
            name = info.filename.rstrip('/')
            if not name:
                continue
            parts = name.split('/')
            if strip_prefix:
                if len(parts) == 1:
                    continue
                parts = parts[1:]
            rel = PurePosixPath(*parts)
            if (rel.is_absolute() or '..' in rel.parts or '\\' in info.filename
                    or ':' in info.filename or any(p in ('', '.', '..') for p in rel.parts)):
                raise ValueError(f'Unsafe archive path: {info.filename}')
            target = output_dir.joinpath(*rel.parts)
            if info.is_dir():
                target.mkdir(parents=True, exist_ok=True)
                continue
            if info.file_size > MAX_IMPORT_FILE_BYTES:
                raise ValueError(f'File too large in archive: {info.filename}')
            total_bytes += info.file_size
            if total_bytes > MAX_IMPORT_EXTRACTED_BYTES:
                raise ValueError('Extracted repository exceeds size limit.')
            target.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(info, 'r') as src, target.open('wb') as dst:
                shutil.copyfileobj(src, dst)
            if (info.external_attr >> 16) & 0o111:
                target.chmod(0o755)


class ProjectManager:
    def __init__(self, projects_dir, state_dir, env_file=None, workload_port=None):
        self.projects_dir = projects_dir
        self.state_dir = state_dir
        self.env_file = env_file
        self.workload_port = workload_port
        self.lock = threading.Lock()
        self.runners = {}
        self.active_project = 'default'
        self._load_active_project()

    def _active_file(self):
        return self.state_dir / 'active-project'

    def _load_active_project(self):
        path = self._active_file()
        if path.is_file():
            val = path.read_text(encoding='utf-8').strip()
            if PROJECT_RE.fullmatch(val):
                self.active_project = val

    def _set_active_project(self, project_id):
        self.active_project = project_id
        self.state_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        self._active_file().write_text(project_id, encoding='utf-8')

    def get(self, project_id=None):
        pid = (project_id or self.active_project or 'default').strip().lower()
        if not PROJECT_RE.fullmatch(pid):
            raise ValueError('Invalid project identifier.')
        with self.lock:
            existing = self.runners.get(pid)
            if existing is None:
                proj_root = self.projects_dir / pid
                existing = MobileRunner(proj_root / 'repo', proj_root / 'state', self.env_file, project_name=pid)
                self.runners[pid] = existing
            return pid, existing

    def active_host_port(self):
        _, mgr = self.get(self.active_project)
        active = runner.read_state(mgr.state / 'releases.json').get('active')
        if active and isinstance(active.get('host_port'), int):
            return active['host_port']
        return None


def make_workload_server(port, project_manager):
    class WorkloadHandler(BaseHTTPRequestHandler):
        def log_message(self, *_args):
            pass

        def _forward(self):
            target_port = project_manager.active_host_port()
            if target_port is None:
                body = b'No active DePloyee backend deployment.'
                self.send_response(503)
                self.send_header('Content-Type', 'text/plain; charset=utf-8')
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            length = int(self.headers.get('Content-Length', '0') or '0')
            body = self.rfile.read(length) if length > 0 else None
            headers = {
                k: v for k, v in self.headers.items()
                if k.lower() not in ('host', 'connection', 'keep-alive', 'transfer-encoding')
            }
            conn = http.client.HTTPConnection('127.0.0.1', target_port, timeout=30)
            try:
                conn.request(self.command, self.path, body=body, headers=headers)
                resp = conn.getresponse()
                resp_body = resp.read()
                self.send_response(resp.status, resp.reason)
                for k, v in resp.getheaders():
                    if k.lower() not in ('transfer-encoding', 'connection'):
                        self.send_header(k, v)
                self.send_header('Content-Length', str(len(resp_body)))
                self.end_headers()
                if self.command != 'HEAD':
                    self.wfile.write(resp_body)
            except (OSError, http.client.HTTPException):
                err = b'Backend container did not respond.'
                self.send_response(502)
                self.send_header('Content-Type', 'text/plain; charset=utf-8')
                self.send_header('Content-Length', str(len(err)))
                self.end_headers()
                self.wfile.write(err)
            finally:
                conn.close()

        do_GET = _forward
        do_HEAD = _forward
        do_POST = _forward
        do_PUT = _forward
        do_DELETE = _forward
        do_PATCH = _forward
        do_OPTIONS = _forward

    return ThreadingHTTPServer(('0.0.0.0', port), WorkloadHandler)


def make_server(port, manager, token, tls=None, project_manager=None):
    class PhoneServer(ThreadingHTTPServer):
        def finish_request(self, request, client_address):
            request.settimeout(8)
            with tls.wrap_socket(request, server_side=True) as connection:
                super().finish_request(connection, client_address)

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_args):
            pass

        def send_json(self, status, body):
            encoded = json.dumps(body).encode('utf-8')
            self.send_response(status)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('X-Content-Type-Options', 'nosniff')
            self.send_header('Content-Length', str(len(encoded)))
            self.end_headers()
            self.wfile.write(encoded)

        def authorized(self):
            supplied = self.headers.get('Authorization', '').encode('utf-8')
            if hmac.compare_digest(supplied, f'Bearer {token}'.encode('utf-8')):
                return True
            self.send_json(401, {'error': 'Runner pairing code is incorrect.'})
            return False

        def _resolve_target(self, query_project=None, body_project=None):
            if project_manager is None:
                return None, manager
            pid, target = project_manager.get(body_project or query_project)
            return pid, target

        def do_GET(self):
            if not self.authorized():
                return
            try:
                parsed = urlparse(self.path)
                params = parse_qs(parsed.query)
                query_project = params.get('project', [None])[0]
                pid, target = self._resolve_target(query_project=query_project)
                if parsed.path == '/v1/status':
                    payload = target.status()
                    if project_manager is not None:
                        payload['project_id'] = pid
                        payload['workload_port'] = project_manager.workload_port
                    self.send_json(200, payload)
                elif parsed.path == '/v1/logs':
                    self.send_json(200, {'output': target.logs()})
                elif parsed.path == '/v1/resources':
                    self.send_json(200, runner.host_resources())
                else:
                    self.send_json(404, {'error': 'Unknown runner endpoint.'})
            except runner.RunnerError as error:
                self.send_json(503, {'error': str(error)})
            except (OSError, ValueError, subprocess.SubprocessError) as error:
                self.send_json(400 if isinstance(error, ValueError) else 503,
                               {'error': str(error) if isinstance(error, ValueError) else 'Could not read runner state or logs.'})

        def do_POST(self):
            if not self.authorized():
                return
            try:
                parsed = urlparse(self.path)
                if parsed.path == '/v1/import':
                    length = int(self.headers.get('Content-Length', '0'))
                    if not 0 < length <= MAX_IMPORT_ZIP_BYTES:
                        raise ValueError('Archive size must be between 1 byte and 64 MiB.')
                    self.connection.settimeout(30)
                    raw = self.rfile.read(length)
                    pid, target = self._resolve_target(body_project=self.headers.get('X-Deployee-Project'))
                    if project_manager is not None and pid:
                        project_manager._set_active_project(pid)
                    result = target.import_zip(
                        raw,
                        self.headers.get('X-Deployee-Revision', ''),
                        repo_name=self.headers.get('X-Deployee-Repo'),
                        branch=self.headers.get('X-Deployee-Branch'),
                    )
                    self.send_json(200, result)
                    return

                length = int(self.headers.get('Content-Length', '0'))
                if not 0 < length <= 65536 or self.headers.get_content_type() != 'application/json':
                    raise ValueError('Expected a JSON request under 64 KB.')
                self.connection.settimeout(5)
                data = json.loads(self.rfile.read(length))
                if not isinstance(data, dict):
                    raise ValueError('Expected an object.')
                pid, target = self._resolve_target(body_project=data.get('project'))
                if parsed.path == '/v1/plan':
                    self.send_json(200, target.preview(data))
                elif parsed.path in ('/v1/deploy', '/v1/rollback'):
                    if project_manager is not None and pid:
                        project_manager._set_active_project(pid)
                    target.start(parsed.path.removeprefix('/v1/'), data)
                    self.send_json(202, {'job': 'running'})
                elif parsed.path == '/v1/stop':
                    self.send_json(200, target.stop_active())
                else:
                    self.send_json(404, {'error': 'Unknown runner endpoint.'})
            except (TypeError, ValueError) as error:
                self.send_json(400, {'error': str(error)})
            except (OSError, subprocess.SubprocessError):
                self.send_json(503, {'error': 'Runner operation could not be started.'})

    if tls:
        return PhoneServer(('0.0.0.0', port), Handler)
    return ThreadingHTTPServer(('127.0.0.1', port), Handler)


def pairing_code(state):
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    file = state / 'pairing-code'
    try:
        fd = os.open(file, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    except FileExistsError:
        saved = file.read_text(encoding='ascii').strip()
        if not re.fullmatch(r'[A-Za-z0-9_-]{43}', saved):
            raise ValueError('The runner pairing code file is invalid.')
        return saved
    with os.fdopen(fd, 'w', encoding='ascii') as output:
        token = secrets.token_urlsafe(32)
        output.write(token + '\n')
    return token


def write_bootstrap(state, token, fingerprint):
    path = state / 'bootstrap.json'
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, 'w', encoding='utf-8') as out:
        json.dump({'token': token, 'fingerprint': fingerprint}, out)
        out.write('\n')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('repo', type=Path, nargs='?')
    parser.add_argument('--projects-dir', type=Path)
    parser.add_argument('--state', type=Path, default=Path('.deployee-runner'))
    parser.add_argument('--env-file', type=Path)
    parser.add_argument('--port', type=int, default=9731)
    parser.add_argument('--workload-port', type=int)
    parser.add_argument('--phone-tls', type=Path, nargs=2, metavar=('CERT', 'KEY'),
                        help='Serve HTTPS on the VM network for a pinned Android connection.')
    options = parser.parse_args()
    if options.projects_dir is None and (options.repo is None or not options.repo.is_dir()):
        parser.error('Select an existing local Git checkout or --projects-dir.')
    if options.env_file and not options.env_file.is_file():
        parser.error('Select an existing environment file.')
    state_dir = options.state.resolve()
    project_manager = None
    manager = None
    if options.projects_dir is not None:
        project_manager = ProjectManager(
            options.projects_dir.resolve(), state_dir, options.env_file, options.workload_port,
        )
    else:
        manager = MobileRunner(options.repo.resolve(), state_dir, options.env_file)
    token = pairing_code(state_dir)
    tls = None
    fingerprint = None
    if options.phone_tls:
        cert, key = options.phone_tls
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.minimum_version = ssl.TLSVersion.TLSv1_2
        try:
            tls.load_cert_chain(cert, key)
            fingerprint = sha256(ssl.PEM_cert_to_DER_cert(cert.read_text(encoding='ascii'))).hexdigest()
        except (OSError, ValueError) as error:
            parser.error(f'Could not load the phone TLS certificate and key: {error}')
        write_bootstrap(state_dir, token, fingerprint)
    if options.workload_port and project_manager is not None:
        workload_srv = make_workload_server(options.workload_port, project_manager)
        threading.Thread(target=workload_srv.serve_forever, daemon=True, name='deployee-workload-proxy').start()
    with make_server(options.port, manager, token, tls, project_manager=project_manager) as server:
        if tls:
            print(f'Certificate fingerprint {fingerprint}', flush=True)
        print(f'Runner URL {"https" if tls else "http"}://127.0.0.1:{server.server_port}', flush=True)
        print(f'Pairing code {token}', flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == '__main__':
    main()

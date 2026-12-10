from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
import io
import json
import unittest
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.request import Request, urlopen
import zipfile

from runner.legacy_python.mobile_api import MobileRunner, ProjectManager, make_server, make_workload_server, pairing_code
from runner.legacy_python.tests.docker_smoke import write_revision
from runner.legacy_python import deployee_runner as runner


class MobileApiTest(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        self.repo = root / 'mobile-backend'
        self.repo.mkdir()
        runner.command('git', 'init', '-q', cwd=self.repo)
        write_revision(self.repo, 'node', 'first')
        self.state = root / 'state'
        self.token = pairing_code(self.state)
        server = make_server(0, MobileRunner(self.repo, self.state), self.token)
        thread = Thread(target=server.serve_forever)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(thread.join)
        self.addCleanup(server.shutdown)
        self.url = f'http://127.0.0.1:{server.server_port}/v1/'

    def request(self, route, body=None, authorized=True):
        headers = {'Content-Type': 'application/json'}
        if authorized:
            headers['Authorization'] = f'Bearer {self.token}'
        data = None if body is None else json.dumps(body).encode()
        with urlopen(Request(self.url + route, data=data, headers=headers), timeout=8) as response:
            return json.load(response)

    def test_pairing_requires_the_code_and_survives_new_server(self):
        self.assertEqual(pairing_code(self.state), self.token)
        with self.assertRaises(HTTPError) as error:
            self.request('status', authorized=False)
        self.assertEqual(error.exception.code, 401)
        self.assertEqual(self.request('status')['project'], 'mobile-backend')

    def test_preview_detects_runtime_and_resolves_exact_commit(self):
        plan = self.request('plan', {
            'start': 'node server.js', 'port': '8090', 'cpu-cores': '0.5', 'memory-mib': '96',
        })
        self.assertEqual(plan['runtime'], 'node')
        self.assertEqual(plan['install'], 'npm ci')
        self.assertEqual(plan['start'], 'node server.js')
        self.assertEqual(plan['port'], 8090)
        self.assertEqual(plan['cpu_cores'], 0.5)
        self.assertEqual(plan['memory_mib'], 96)
        self.assertRegex(plan['revision'], '^[a-f0-9]{40}$')

    def test_reports_docker_resources_through_authenticated_endpoint(self):
        capacity = {'cpu_cores': 8, 'memory_mib': 4096, 'swap_limit': True}
        with patch.object(runner, 'host_resources', return_value=capacity):
            self.assertEqual(self.request('resources'), capacity)

    def test_deploy_rejects_moving_refs_and_bad_environment_before_docker(self):
        with self.assertRaises(HTTPError) as error:
            self.request('deploy', {'revision': 'HEAD'})
        self.assertEqual(error.exception.code, 400)
        revision = self.request('plan', {})['revision']
        with self.assertRaises(HTTPError) as error:
            self.request('deploy', {'revision': revision, 'env': {'PORT': '9999'}})
        self.assertEqual(error.exception.code, 400)
        self.assertIsNone(self.request('status')['job'])

    def test_import_zip_and_project_scoped_plan(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            state = root / 'state'
            projects = root / 'projects'
            token = pairing_code(state)
            pm = ProjectManager(projects, state, workload_port=18080)
            srv = make_server(0, None, token, project_manager=pm)
            t = Thread(target=srv.serve_forever)
            t.start()
            self.addCleanup(srv.server_close)
            self.addCleanup(t.join)
            self.addCleanup(srv.shutdown)
            base = f'http://127.0.0.1:{srv.server_port}/v1/'

            buf = io.BytesIO()
            with zipfile.ZipFile(buf, 'w') as zf:
                zf.writestr('owner-repo-abc1234/Dockerfile', 'FROM busybox:1.37-musl\nCMD ["sleep","60"]\n')
            rev = 'a' * 40
            req = Request(
                base + 'import',
                data=buf.getvalue(),
                headers={
                    'Authorization': f'Bearer {token}',
                    'Content-Type': 'application/zip',
                    'X-Deployee-Project': 'demo-app',
                    'X-Deployee-Revision': rev,
                    'X-Deployee-Repo': 'owner/repo',
                    'X-Deployee-Branch': 'main',
                },
            )
            with urlopen(req, timeout=8) as resp:
                imported = json.load(resp)
            self.assertEqual(imported['revision'], rev)

            plan_req = Request(
                base + 'plan',
                data=json.dumps({'project': 'demo-app', 'revision': rev}).encode(),
                headers={'Authorization': f'Bearer {token}', 'Content-Type': 'application/json'},
            )
            with urlopen(plan_req, timeout=8) as resp:
                plan = json.load(resp)
            self.assertEqual(plan['runtime'], 'docker')
            self.assertEqual(plan['revision'], rev)

            # Reject path traversal in zip
            bad_buf = io.BytesIO()
            with zipfile.ZipFile(bad_buf, 'w') as zf:
                zf.writestr('../evil.txt', 'nope')
            bad_req = Request(
                base + 'import',
                data=bad_buf.getvalue(),
                headers={
                    'Authorization': f'Bearer {token}',
                    'Content-Type': 'application/zip',
                    'X-Deployee-Project': 'demo-app',
                    'X-Deployee-Revision': rev,
                },
            )
            with self.assertRaises(HTTPError) as err:
                urlopen(bad_req, timeout=8)
            self.assertEqual(err.exception.code, 400)

    def test_workload_proxy_isolates_management_routes(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            pm = ProjectManager(root / 'projects', root / 'state', workload_port=0)
            wsrv = make_workload_server(0, pm)
            wt = Thread(target=wsrv.serve_forever)
            wt.start()
            self.addCleanup(wsrv.server_close)
            self.addCleanup(wt.join)
            self.addCleanup(wsrv.shutdown)
            # Without active release, returns 503 (never exposes /v1/status)
            with self.assertRaises(HTTPError) as err:
                urlopen(f'http://127.0.0.1:{wsrv.server_port}/v1/status', timeout=5)
            self.assertEqual(err.exception.code, 503)

    def test_prebuilt_image_plan_and_validation(self):
        plan = self.request('plan', {'runtime': 'image', 'image': 'nginx:alpine', 'port': '8080'})
        self.assertEqual(plan['runtime'], 'image')
        self.assertEqual(plan['image'], 'nginx:alpine')
        self.assertEqual(plan['reason'], 'prebuilt image')
        with self.assertRaises(HTTPError) as err:
            self.request('plan', {'runtime': 'image', 'image': '--privileged', 'port': '8080'})
        self.assertEqual(err.exception.code, 400)

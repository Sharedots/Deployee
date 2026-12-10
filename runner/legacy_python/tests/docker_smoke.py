"""Exercise a real build, HTTP request, rejected rollout, and rollback."""

from argparse import Namespace
from pathlib import Path
import subprocess
import json
import sys
from tempfile import TemporaryDirectory
from urllib.request import urlopen

from runner.legacy_python import deployee_runner as runner


def write_revision(repo, runtime, body):
    if runtime == 'node':
        (repo / 'package.json').write_text(
            '{"name":"smoke","version":"1.0.0","scripts":{"start":"node server.js"}}',
            encoding='utf-8',
        )
        (repo / 'package-lock.json').write_text(
            '{"name":"smoke","version":"1.0.0","lockfileVersion":3,"packages":'
            '{"":{"name":"smoke","version":"1.0.0"}}}', encoding='utf-8',
        )
        (repo / 'server.js').write_text(
            "require('http').createServer((request, response) => "
            f"response.end('{body}')).listen(Number(process.env.PORT), '0.0.0.0');",
            encoding='utf-8',
        )
    else:
        (repo / 'server.py').write_text(
            'import os\nfrom http.server import BaseHTTPRequestHandler, HTTPServer\n'
            'class Handler(BaseHTTPRequestHandler):\n'
            '    def do_GET(self):\n'
            '        self.send_response(200)\n'
            '        self.end_headers()\n'
            f'        self.wfile.write(b"{body}")\n'
            'HTTPServer(("0.0.0.0", int(os.environ["PORT"])), Handler).serve_forever()\n',
            encoding='utf-8',
        )
        if runtime == 'python':
            (repo / 'requirements.txt').touch()
            (repo / 'deployee.toml').write_text('start = "python server.py"\n', encoding='utf-8')
        else:
            recipe = 'Containerfile' if runtime == 'containerfile' else 'Dockerfile'
            (repo / recipe).write_text(
                'FROM python:3.13-slim-bookworm\nCOPY server.py /app/server.py\n'
                'CMD ["python", "/app/server.py"]\n', encoding='utf-8',
            )
    runner.command('git', 'add', '--all', cwd=repo)
    runner.command('git', '-c', 'user.name=DePloyee CI', '-c', 'user.email=ci@example.test',
                   'commit', '-qm', body, cwd=repo)


def read_body(release):
    with urlopen(f"http://127.0.0.1:{release['host_port']}/", timeout=3) as response:
        return response.read().decode()


def verify_limits(release):
    config = json.loads(runner.command(
        'docker', 'inspect', '--format', '{{json .HostConfig}}',
        release['container'], capture=True,
    ))
    assert config['NanoCpus'] == 500_000_000
    assert config['Memory'] == 96 * runner.MIB
    capacity = runner.host_resources()
    if capacity['swap_limit']:
        assert config['MemorySwap'] == config['Memory']
    hardware = runner.command('docker', 'info', '--format', '{{.CgroupVersion}}', capture=True)
    if hardware.strip() == '2':
        cpu, period, memory = map(int, runner.command(
            'docker', 'exec', release['container'], 'cat', '/sys/fs/cgroup/cpu.max',
            '/sys/fs/cgroup/memory.max', capture=True,
        ).split())
        assert cpu * 2 == period, (cpu, period)
        assert memory == 96 * runner.MIB, memory


def scenario(runtime):
    with TemporaryDirectory() as directory:
        repo = Path(directory) / 'repo'
        repo.mkdir()
        state = Path(directory) / 'releases.json'
        runner.command('git', 'init', '-q', cwd=repo)
        successful = []
        try:
            for body in ('first release', 'second release'):
                write_revision(repo, runtime, body)
                with runner.snapshot(repo, 'HEAD', '.') as (revision, source):
                    settings = runner.plan(source, Namespace(cpu_cores=0.5, memory_mib=96))
                    assert settings['runtime'] == ('docker' if runtime == 'containerfile' else runtime)
                    release = runner.deploy(state, source, revision, settings,
                                            Namespace(health_timeout=15, env_file=None))
                    successful.append(release)
                    assert read_body(release) == body
                    verify_limits(release)
            if runtime == 'node':
                with runner.snapshot(repo, 'HEAD', '.') as (revision, source):
                    settings = runner.plan(source, Namespace(start='exit 7'))
                    try:
                        runner.deploy(state, source, revision, settings,
                                      Namespace(health_timeout=2, env_file=None))
                    except runner.RunnerError as error:
                        assert 'exited during startup with code 7' in str(error), str(error)
                    else:
                        raise AssertionError('A broken deployment was promoted.')
                assert runner.read_state(state)['active'] == successful[-1]
            assert read_body(runner.rollback(state, 5)) == 'first release'
        finally:
            for release in successful:
                name = release['container']
                subprocess.run(['docker', 'rm', '-f', name], check=True)
                subprocess.run(['docker', 'image', 'rm', name], check=True)


if __name__ == '__main__':
    scenario(sys.argv[1])

import argparse
from pathlib import Path
import tempfile
import unittest

from runner.legacy_python.deployee_runner import RunnerError, command, dockerfile, plan, snapshot


class PlanningTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.source = Path(directory.name)

    def write(self, name, content):
        file = self.source / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(content, encoding='utf-8')

    def test_node_infers_lockfile_and_scripts(self):
        self.write('package.json', '{"scripts":{"start":"node server.js","build":"node build.js"}}')
        self.write('package-lock.json', '{}')
        settings = plan(self.source, argparse.Namespace())
        self.assertEqual(settings['runtime'], 'node')
        self.assertEqual(settings['install'], 'npm ci')
        self.assertEqual(settings['build'], 'npm run build')
        self.assertEqual(settings['start'], 'npm start')

    def test_python_config_and_cli_overrides(self):
        self.write('requirements.txt', '')
        self.write('deployee.toml', 'start = "python app.py"\nhealth_path = "/ready"\n')
        settings = plan(self.source, argparse.Namespace(
            start='python -m server', port=9000, version='3.12',
        ))
        self.assertEqual(settings['reason'], 'requirements.txt')
        self.assertEqual(settings['port'], 9000)
        self.assertEqual(settings['health_path'], '/ready')
        self.assertIn('FROM python:3.12-slim-bookworm', dockerfile(settings))
        self.assertIn('CMD ["/bin/sh", "-c", "python -m server"]', dockerfile(settings))

    def test_dockerfile_takes_priority_but_runtime_can_be_overridden(self):
        self.write('Dockerfile', 'FROM scratch\n')
        self.write('Containerfile', 'FROM scratch\n')
        self.write('package.json', '{"scripts":{"start":"node server.js"}}')
        self.write('package-lock.json', '{}')
        settings = plan(self.source, argparse.Namespace())
        self.assertEqual((settings['runtime'], settings['reason']), ('docker', 'Dockerfile'))
        settings = plan(self.source, argparse.Namespace(runtime='node'))
        self.assertEqual((settings['runtime'], settings['start']), ('node', 'npm start'))

    def test_containerfile_is_a_docker_recipe(self):
        self.write('Containerfile', 'FROM scratch\n')
        settings = plan(self.source, argparse.Namespace())
        self.assertEqual((settings['runtime'], settings['reason']), ('docker', 'Containerfile'))

    def test_ambiguous_language_runtimes_require_an_explicit_choice(self):
        self.write('package.json', '{}')
        self.write('requirements.txt', '')
        with self.assertRaisesRegex(RunnerError, 'node, python'):
            plan(self.source, argparse.Namespace())

    def test_rejects_bad_config_and_invalid_health_path(self):
        self.write('Dockerfile', 'FROM scratch\n')
        self.write('deployee.toml', 'health_path = "/bad path"\n')
        with self.assertRaisesRegex(RunnerError, 'Health path'):
            plan(self.source, argparse.Namespace())
        self.write('deployee.toml', 'typo = true\n')
        with self.assertRaisesRegex(RunnerError, 'Unknown configuration'):
            plan(self.source, argparse.Namespace())

    def test_snapshot_reads_selected_committed_directory_only(self):
        command('git', 'init', '-q', cwd=self.source)
        self.write('api/app.py', 'committed content')
        self.write('other.txt', 'outside')
        command('git', 'add', '--all', cwd=self.source)
        command('git', '-c', 'user.email=test@example.test', '-c', 'user.name=Test',
                'commit', '-qm', 'saved', cwd=self.source)
        self.write('api/app.py', 'dirty change')
        self.write('api/.env', 'untracked file')
        with snapshot(self.source, 'HEAD', 'api') as (revision, source):
            self.assertRegex(revision, '^[0-9a-f]{40,64}$')
            self.assertEqual([file.name for file in source.iterdir()], ['app.py'])
            self.assertEqual((source / 'app.py').read_text(), 'committed content')
        with self.assertRaisesRegex(RunnerError, 'relative'):
            with snapshot(self.source, 'HEAD', '../outside'):
                self.fail('Unsafe snapshot was opened')

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch

from runner.legacy_python import deployee_runner as runner


class HealthHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200 if self.path == '/ready' else 302)
        self.send_header('Location', '/ready')
        self.end_headers()

    def log_message(self, *_args):
        pass


class ReleaseTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)
        (self.directory / 'Containerfile').write_text('FROM scratch\n', encoding='utf-8')
        server = ThreadingHTTPServer(('127.0.0.1', 0), HealthHandler)
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(thread.join)
        self.addCleanup(server.shutdown)
        self.port = server.server_port
        self.old = dict(revision='old', container='old', health_path='/ready', host_port=self.port)
        self.state = self.directory / 'releases.json'
        runner.promote(self.state, self.old, None)

    def test_run_publishes_candidate_only_after_health_and_can_roll_back(self):
        release, commands = self.deploy('/ready')
        build_args = commands.call_args_list[0].args
        self.assertIn(str(self.directory / 'Containerfile'), build_args)
        self.assertEqual(build_args[build_args.index('-t') + 1], release['container'])
        self.assertEqual(runner.read_state(self.state)['active'], release)
        self.assertEqual(runner.read_state(self.state)['previous'], self.old)
        self.assertIn('127.0.0.1::8080', commands.call_args_list[1].args)
        flags = commands.call_args_list[1].args
        self.assertEqual(flags[flags.index('--cpus') + 1], '0.5')
        self.assertEqual(flags[flags.index('--memory') + 1], '128m')
        self.assertEqual(flags[flags.index('--memory-swap') + 1], '128m')
        self.assertEqual(commands.call_args_list[3].args[:4],
                         ('docker', 'update', '--restart', 'unless-stopped'))
        self.assertEqual(runner.rollback(self.state, 1), self.old)
        self.assertEqual(runner.read_state(self.state)['active'], self.old)

    def test_health_redirect_does_not_promote_and_candidate_is_removed(self):
        with self.assertRaisesRegex(runner.RunnerError, 'Health check failed'):
            self.deploy('/redirect')
        self.assertEqual(runner.read_state(self.state)['active'], self.old)
        self.assertEqual(self.commands.call_args_list[4].args[:3], ('docker', 'rm', '-f'))
        self.assertEqual(self.commands.call_args_list[5].args[:3], ('docker', 'image', 'rm'))

    def test_early_exit_reports_container_exit_code_and_preserves_active_release(self):
        with self.assertRaisesRegex(runner.RunnerError, 'exited during startup with code 7'):
            self.deploy('/ready', [
                None, 'new-container', runner.RunnerError('docker port failed'),
                '{"Status":"exited","ExitCode":7}', '', '',
            ])
        self.assertEqual(runner.read_state(self.state)['active'], self.old)

    def test_lock_blocks_overlapping_update(self):
        with runner.locked_state(self.directory):
            with self.assertRaisesRegex(runner.RunnerError, 'Another operation'):
                with runner.locked_state(self.directory):
                    self.fail('Concurrent writer was admitted')
        with runner.locked_state(self.directory):
            self.assertEqual(runner.read_state(self.state)['active'], self.old)

    def test_capacity_rejects_overcommit_before_build(self):
        with patch.object(runner, 'command') as command, patch.object(
            runner, 'host_resources', return_value={'cpu_cores': 2, 'memory_mib': 128},
        ):
            with self.assertRaisesRegex(runner.RunnerError, '2 CPU cores'):
                runner.deploy(self.state, self.directory, 'b' * 40,
                              {'cpu_cores': 3, 'memory_mib': 128}, argparse.Namespace())
            with self.assertRaisesRegex(runner.RunnerError, '128 MiB'):
                runner.deploy(self.state, self.directory, 'b' * 40,
                              {'cpu_cores': 2, 'memory_mib': 256}, argparse.Namespace())
            command.assert_not_called()
        self.assertEqual(runner.read_state(self.state)['active'], self.old)

    def deploy(self, path, results=None):
        settings = dict(runtime='docker', port=8080, health_path=path, cpu_cores=0.5, memory_mib=128)
        options = argparse.Namespace(env_file=None, health_timeout=1)
        if results is None:
            results = [
                None, 'new-container', f'127.0.0.1:{self.port}', '{"Status":"running"}', '', '',
            ]
        with patch.object(runner, 'command', side_effect=results) as commands, patch.object(
            runner, 'host_resources', return_value={'cpu_cores': 4, 'memory_mib': 1024, 'swap_limit': True},
        ):
            self.commands = commands
            release = runner.deploy(self.state, self.directory, 'b' * 40, settings, options)
        return release, commands

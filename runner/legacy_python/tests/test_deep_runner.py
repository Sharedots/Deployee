from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from runner.legacy_python import deployee_runner as dr
from runner.legacy_python import mobile_api


class DeepRunnerTest(unittest.TestCase):
    def test_deploy_rejects_non_commit_moving_refs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            runner = mobile_api.MobileRunner(root / 'repo', root / 'state')
            for bad_ref in ('main', 'HEAD', 'v1.0.0', 'abc123', ''):
                with self.assertRaises(ValueError):
                    runner.start('deploy', {'revision': bad_ref})

    def test_plan_validates_bounds_and_rejects_bad_ports_and_health_paths(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            runner = mobile_api.MobileRunner(root / 'repo', root / 'state')
            with self.assertRaises(ValueError):
                runner.preview({
                    'runtime': 'image',
                    'image': 'nginxinc/nginx-unprivileged:alpine',
                    'port': '80',  # < 1024 rejected or invalid
                    'health-path': 'no-leading-slash',
                })

    def test_docker_run_args_include_cgroup_cpu_and_memory_limits(self):
        calls = []

        def fake_command(*args, **kwargs):
            calls.append(args)
            if args[:3] == ('docker', 'image', 'inspect'):
                return '["nginx@sha256:abcdef0123456789"] sha256:1111'
            if args[:2] == ('docker', 'port'):
                return '127.0.0.1:45123\n'
            return ''

        with tempfile.TemporaryDirectory() as tmp:
            state_file = Path(tmp) / 'releases.json'
            options = type('Opts', (), {'env_file': None, 'health_timeout': 5})()
            settings = {
                'runtime': 'image',
                'image': 'nginxinc/nginx-unprivileged:alpine',
                'port': 8080,
                'health_path': '/',
                'cpu_cores': 0.5,
                'memory_mib': 96,
            }
            with patch.object(dr, 'host_resources', return_value={'cpu_cores': 2, 'memory_mib': 1467, 'swap_limit': True}), \
                 patch.object(dr, 'command', side_effect=fake_command), \
                 patch.object(dr, 'healthy', return_value=True), \
                 patch.object(dr, 'promote') as mock_promote:
                dr.deploy(state_file, Path(tmp), 'a' * 40, settings, options)

            run_calls = [c for c in calls if len(c) >= 2 and c[:2] == ('docker', 'run')]
            self.assertEqual(len(run_calls), 1)
            run_args = run_calls[0]
            self.assertIn('--cpus', run_args)
            self.assertIn('0.5', run_args)
            self.assertIn('--memory', run_args)
            self.assertIn('96m', run_args)
            self.assertIn('--memory-swap', run_args)
            self.assertIn('--pids-limit', run_args)
            self.assertIn('no-new-privileges', run_args)
            mock_promote.assert_called_once()
            promoted_release = mock_promote.call_args[0][1]
            self.assertEqual(promoted_release['image_digest'], 'sha256:abcdef0123456789')

    def test_logs_redacts_bearer_and_github_tokens(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            runner = mobile_api.MobileRunner(root / 'repo', root / 'state')
            fake_state = {'active': {'container': 'c1'}, 'previous': None}
            fake_proc = type('Proc', (), {
                'stdout': 'ok\nAuthorization: Bearer super_secret_xyz123\nghp_1234567890abcdef1234567890abcdef\n',
            })()
            with patch.object(mobile_api.runner, 'read_state', return_value=fake_state), \
                 patch.object(mobile_api.subprocess, 'run', return_value=fake_proc):
                out = runner.logs()
            self.assertNotIn('super_secret_xyz123', out)
            self.assertNotIn('ghp_1234567890abcdef1234567890abcdef', out)
            self.assertIn('[REDACTED]', out)


if __name__ == '__main__':
    unittest.main()

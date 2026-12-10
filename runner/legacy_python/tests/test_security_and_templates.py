from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from runner.legacy_python import mobile_api


class SecurityAndTemplatesTest(unittest.TestCase):
    def test_redact_secrets_scrubs_bearer_and_github_tokens(self):
        raw = (
            'Authorization: Bearer abcdef1234567890\n'
            'ghp_1234567890abcdef1234567890abcdef\n'
            'github_pat_11ABCDEF0123456789_xyz\n'
        )
        redacted = mobile_api.redact_secrets(raw)
        self.assertNotIn('abcdef1234567890', redacted)
        self.assertNotIn('ghp_1234567890abcdef1234567890abcdef', redacted)
        self.assertNotIn('github_pat_11ABCDEF0123456789_xyz', redacted)
        self.assertIn('[REDACTED]', redacted)

    def test_template_image_payload_routes_through_standard_plan(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            runner = mobile_api.MobileRunner(root / 'repo', root / 'state')
            planned = runner.preview({
                'runtime': 'image',
                'image': 'nginxinc/nginx-unprivileged:alpine',
                'port': '8080',
                'health-path': '/',
                'cpu-cores': '0.5',
                'memory-mib': '96',
            })
            self.assertEqual(planned['runtime'], 'image')
            self.assertEqual(planned['image'], 'nginxinc/nginx-unprivileged:alpine')
            self.assertEqual(planned['port'], 8080)
            self.assertEqual(planned['health_path'], '/')
            self.assertEqual(planned['cpu_cores'], 0.5)
            self.assertEqual(planned['memory_mib'], 96)

    def test_status_redacts_secrets_in_job_output(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            runner = mobile_api.MobileRunner(root / 'repo', root / 'state')
            runner.lines.append('error with Bearer my_secret_token_987654321\n')
            with patch.object(mobile_api.runner, 'read_state', return_value={'active': None, 'previous': None}):
                status = runner.status()
            self.assertNotIn('my_secret_token_987654321', status['output'])
            self.assertIn('[REDACTED]', status['output'])


if __name__ == '__main__':
    unittest.main()

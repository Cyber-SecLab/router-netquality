# SPDX-License-Identifier: MIT
# Copyright (c) 2026 LaoZ (SecLab)
import contextlib
import io
import json
from pathlib import Path
import shlex
import tarfile
import tempfile
import unittest
from unittest.mock import patch

import deploy


class FakeRouter:
    def __init__(self, owned=False, states=None, conflict=None, compatible=True):
        self.commands = []
        self.owned = deploy.manifest_for(deploy.source_files()) if owned else []
        self.states = iter(states or ['idle'] * 10)
        self.conflict = conflict
        self.compatible = compatible
        self.hashes = {e['path']: e['sha256'] for e in deploy.manifest_for(deploy.source_files())}

    def run(self, command, stdin=None, output=None):
        self.commands.append(command)
        if command == deploy.STATE_COMMAND:
            return next(self.states) + '\n'
        if command == 'ubus -v list repeater':
            return '"status" "scan" "devices"' + (' "connect"' if self.compatible else '')
        if 'cat /etc/netquality/deployment-manifest.json' in command:
            return json.dumps(self.owned)
        if command.startswith('if [ -e') and self.conflict and self.conflict in command:
            raise RuntimeError('Refusing unowned existing file')
        if command.startswith('sha256sum '):
            path = shlex.split(command)[1]
            return self.hashes[path] + '  ' + path + '\n'
        if output is not None:
            with tarfile.open(fileobj=output, mode='w:gz') as tar:
                body = b'synthetic backup fixture, no router data'
                info = tarfile.TarInfo('etc/config/netquality')
                info.size = len(body)
                tar.addfile(info, io.BytesIO(body))
        return ''


class DeploymentTests(unittest.TestCase):
    def run_deploy(self, router, directory):
        args = deploy.parser().parse_args(['--host', '192.0.2.1', '--output-dir', str(directory / 'dist'),
                                          '--backup-dir', str(directory / 'backups')])
        with patch.object(deploy, 'Router', return_value=router), contextlib.redirect_stdout(io.StringIO()):
            deploy.deploy(args)

    def test_dry_run_never_creates_transport(self):
        with patch.object(deploy, 'Router', side_effect=AssertionError('must not connect')), \
                patch.object(deploy.subprocess, 'run', side_effect=AssertionError('must not run SSH')), \
                contextlib.redirect_stdout(io.StringIO()) as output:
            deploy.main(['--dry-run', '--host', '192.0.2.1'])
        self.assertIn('no SSH connection', output.getvalue())

    def test_fresh_install_does_not_import_existing_app(self):
        self.assertNotIn('netquality.manual', deploy.STATE_COMMAND)
        router = FakeRouter()
        with tempfile.TemporaryDirectory() as directory:
            self.run_deploy(router, Path(directory))
            self.assertFalse((Path(directory) / 'backups').exists())
        install = next(c for c in router.commands if c.startswith('set -e\numask 077'))
        self.assertTrue(any(line.startswith('cp ') and line.endswith(' /etc/config/netquality') for line in install.splitlines()))

    def test_update_preserves_config_and_creates_private_backup(self):
        router = FakeRouter(owned=True)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.run_deploy(router, root)
            archives = list((root / 'backups').glob('*.tar.gz'))
            self.assertEqual(len(archives), 1)
            self.assertEqual(archives[0].stat().st_mode & 0o777, 0o600)
            self.assertEqual((root / 'backups').stat().st_mode & 0o777, 0o700)
            self.assertTrue(archives[0].with_suffix('.gz.sha256').exists())
        install = next(c for c in router.commands if c.startswith('set -e\numask 077'))
        self.assertFalse(any(line.startswith('cp ') and line.endswith(' /etc/config/netquality') for line in install.splitlines()))
        self.assertTrue(any(line.startswith('cp ') and line.endswith(' /usr/sbin/netqualityd') for line in install.splitlines()))

    def test_active_job_prevents_mutation(self):
        router = FakeRouter(states=['busy'])
        with tempfile.TemporaryDirectory() as directory, self.assertRaisesRegex(RuntimeError, 'Router state'):
            self.run_deploy(router, Path(directory))
        self.assertFalse(any('tar -xzf' in c or c.startswith('set -e\numask 077') for c in router.commands))

    def test_job_starting_during_staging_prevents_install(self):
        router = FakeRouter(states=['idle', 'busy'])
        with tempfile.TemporaryDirectory() as directory, self.assertRaisesRegex(RuntimeError, 'Router state'):
            self.run_deploy(router, Path(directory))
        self.assertFalse(any(c.startswith('set -e\numask 077') for c in router.commands))

    def test_recovery_checkpoint_blocks_install(self):
        router = FakeRouter(states=['recovery'])
        with tempfile.TemporaryDirectory() as directory, self.assertRaisesRegex(RuntimeError, 'recovery'):
            self.run_deploy(router, Path(directory))

    def test_existing_unowned_file_is_not_overwritten(self):
        router = FakeRouter(conflict='/etc/config/netquality')
        with tempfile.TemporaryDirectory() as directory, self.assertRaisesRegex(RuntimeError, 'unowned'):
            self.run_deploy(router, Path(directory))
        self.assertFalse(any(c.startswith('set -e\numask 077') for c in router.commands))

    def test_generic_openwrt_without_vendor_api_rejected(self):
        router = FakeRouter(compatible=False)
        with tempfile.TemporaryDirectory() as directory, self.assertRaisesRegex(RuntimeError, 'repeater API'):
            self.run_deploy(router, Path(directory))

    def test_ssh_options_are_explicit(self):
        args = deploy.parser().parse_args(['--host', '192.0.2.2', '--port', '2222', '--identity', '/tmp/example-key', '--ssh-config', '/dev/null'])
        command = deploy.Router(args).ssh
        self.assertIn('2222', command)
        self.assertIn('/tmp/example-key', command)
        self.assertIn('/dev/null', command)
        self.assertEqual(command[-1], 'root@192.0.2.2')

    def test_extra_runtime_secret_is_not_deployable_source(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            for name in deploy.INSTALL_PATHS:
                path = base / 'root' / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text('synthetic source')
            secret = base / 'root/etc/netquality/recovery.json'
            secret.parent.mkdir(parents=True)
            secret.write_text('{"key":"synthetic"}')
            with self.assertRaisesRegex(RuntimeError, 'inventory mismatch'):
                deploy.source_files(base)


if __name__ == '__main__':
    unittest.main()

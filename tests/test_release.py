# SPDX-License-Identifier: MIT
# Copyright (c) 2026 LaoZ (SecLab)
from pathlib import Path
import shutil
import tarfile
import tempfile
import unittest

from scripts import build_release


class ReleaseTests(unittest.TestCase):
    def fixture(self, directory):
        base = Path(directory) / 'source'
        base.mkdir()
        shutil.copytree(build_release.BASE / 'root', base / 'root')
        for name in build_release.TOP_FILES:
            shutil.copy2(build_release.BASE / name, base / name)
        for name in ('docs', 'tests', 'scripts'):
            (base / name).mkdir()
        (base / 'docs/example.md').write_text('Synthetic documentation')
        (base / 'tests/example.lua').write_text('print("synthetic test")')
        return base

    def test_private_and_generated_artifacts_excluded(self):
        with tempfile.TemporaryDirectory() as directory:
            base = self.fixture(directory)
            for name in ('.local/backups/private.tar.gz', 'dist/runtime.json', 'browser-page.txt',
                         'verification.json', 'docs/real-router.png', 'docs/.private/report.md',
                         'tests/__pycache__/cached.py'):
                path = base / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text('PRIVATE-SYNTHETIC-FIXTURE')
            _, files = build_release.collect_files(base)
            names = {f.relative_to(base).as_posix() for f in files}
            self.assertIn('docs/example.md', names)
            self.assertIn('LICENSE', names)
            self.assertNotIn('verification.json', names)
            self.assertFalse(any('.local' in name or '.private' in name or '__pycache__' in name for name in names))
            archive, _, _ = build_release.build(Path(directory) / 'release', base)
            with tarfile.open(archive) as tar:
                for member in tar:
                    if member.isfile():
                        self.assertNotIn(b'PRIVATE-SYNTHETIC-FIXTURE', tar.extractfile(member).read())

    def test_archive_has_licenses_checksums_and_neutral_metadata(self):
        with tempfile.TemporaryDirectory() as directory:
            base = self.fixture(directory)
            archive, checksum, _ = build_release.build(Path(directory) / 'release', base)
            self.assertTrue(checksum.exists())
            with tarfile.open(archive) as tar:
                names = tar.getnames()
                self.assertIn('router-netquality-2.1.0/LICENSE', names)
                self.assertIn('router-netquality-2.1.0/root/usr/share/netquality/LICENSE', names)
                self.assertIn('router-netquality-2.1.0/SOURCE-SHA256SUMS', names)
                for member in tar:
                    self.assertEqual((member.uid, member.gid, member.mtime), (0, 0, 0))
                    self.assertFalse(member.name.startswith('/'))
                    self.assertNotIn('..', Path(member.name).parts)

    def test_build_is_reproducible(self):
        with tempfile.TemporaryDirectory() as directory:
            base = self.fixture(directory)
            first, _, _ = build_release.build(Path(directory) / 'one', base)
            second, _, _ = build_release.build(Path(directory) / 'two', base)
            self.assertEqual(first.read_bytes(), second.read_bytes())

    def test_missing_license_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            base = self.fixture(directory)
            (base / 'LICENSE').unlink()
            with self.assertRaisesRegex(RuntimeError, 'LICENSE'):
                build_release.collect_files(base)

    def test_router_license_cannot_drift(self):
        with tempfile.TemporaryDirectory() as directory:
            base = self.fixture(directory)
            (base / 'root/usr/share/netquality/LICENSE').write_text('incorrect fixture license')
            with self.assertRaisesRegex(RuntimeError, 'differs'):
                build_release.collect_files(base)

    def test_unexpected_runtime_file_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            base = self.fixture(directory)
            path = base / 'root/etc/netquality/recovery.json'
            path.parent.mkdir()
            path.write_text('{"key":"synthetic private fixture"}')
            with self.assertRaisesRegex(RuntimeError, 'inventory mismatch'):
                build_release.collect_files(base)

    def test_symlink_cannot_pull_in_outside_file(self):
        with tempfile.TemporaryDirectory() as directory:
            base = self.fixture(directory)
            target = Path(directory) / 'private.md'
            target.write_text('outside fixture')
            link = base / 'docs/linked.md'
            try:
                link.symlink_to(target)
            except OSError:
                self.skipTest('filesystem does not support symlinks')
            with self.assertRaisesRegex(RuntimeError, 'symlinks'):
                build_release.collect_files(base)


if __name__ == '__main__':
    unittest.main()

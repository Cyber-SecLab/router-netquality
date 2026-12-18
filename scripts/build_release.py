#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 LaoZ (SecLab)
"""Build a source-only release from an explicit inventory, never router data."""
import argparse
import gzip
import hashlib
import io
from pathlib import Path
import re
import sys
import tarfile

BASE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(BASE))
from deploy import EXECUTABLES, source_files  # noqa: E402

TOP_FILES = ('README.md', 'README.en.md', 'LICENSE', 'VERSION', 'CHANGELOG.md', 'CONTRIBUTING.md', '.gitignore', 'deploy.py')
SOURCE_DIRS = {'docs': {'.md'}, 'tests': {'.lua', '.py', '.mjs'}, 'scripts': {'.py'}}


def collect_files(base=BASE):
    files = list(source_files(base))
    for name in TOP_FILES:
        path = base / name
        if path.is_symlink() or not path.is_file():
            raise RuntimeError('Missing/unsafe release file: ' + name)
        files.append(path)
    license_text = (base / 'LICENSE').read_text()
    if not license_text.strip() or 'TODO' in license_text or '待选择' in license_text:
        raise RuntimeError('Choose and complete LICENSE before publishing')
    if (base / 'root/usr/share/netquality/LICENSE').read_text() != license_text:
        raise RuntimeError('Router LICENSE differs from the project LICENSE')
    version = (base / 'VERSION').read_text().strip()
    if not re.fullmatch(r'\d+\.\d+\.\d+(?:[-+][A-Za-z0-9.-]+)?', version):
        raise RuntimeError('VERSION must be a plain semantic version')
    for directory, extensions in SOURCE_DIRS.items():
        for path in (base / directory).rglob('*'):
            if path.is_symlink():
                raise RuntimeError('Release source must not contain symlinks: ' + str(path))
            relative = path.relative_to(base)
            if any(part.startswith('.') or part == '__pycache__' for part in relative.parts):
                continue
            if path.is_file() and path.suffix in extensions:
                files.append(path)
    return version, sorted(set(files), key=lambda f: f.relative_to(base).as_posix())


def build(output, base=BASE):
    version, files = collect_files(base)
    output.mkdir(parents=True, exist_ok=True)
    prefix = 'router-netquality-' + version
    archive = output / (prefix + '.tar.gz')
    checksums = []
    with archive.open('wb') as raw:
        with gzip.GzipFile(filename='', fileobj=raw, mode='wb', mtime=0) as compressed:
            with tarfile.open(fileobj=compressed, mode='w', format=tarfile.PAX_FORMAT) as tar:
                for path in files:
                    relative = path.relative_to(base).as_posix()
                    content = path.read_bytes()
                    checksums.append(hashlib.sha256(content).hexdigest() + '  ' + relative + '\n')
                    info = tarfile.TarInfo(prefix + '/' + relative)
                    info.size = len(content)
                    root_relative = relative[5:] if relative.startswith('root/') else None
                    info.mode = 0o755 if root_relative in EXECUTABLES or relative == 'deploy.py' else 0o644
                    info.uid = info.gid = 0
                    info.mtime = 0
                    tar.addfile(info, io.BytesIO(content))
                content = ''.join(checksums).encode()
                info = tarfile.TarInfo(prefix + '/SOURCE-SHA256SUMS')
                info.size = len(content)
                info.mode = 0o644
                tar.addfile(info, io.BytesIO(content))
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    checksum_path = archive.with_suffix(archive.suffix + '.sha256')
    checksum_path.write_text(digest + '  ' + archive.name + '\n')
    return archive, checksum_path, len(files)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true', help='Check inventory/license locally without writing an archive')
    parser.add_argument('--output-dir', type=Path, default=BASE / 'dist')
    args = parser.parse_args(argv)
    if args.check:
        version, files = collect_files()
        print('Release inventory OK:', version, len(files), 'source files; LICENSE included')
        return
    archive, checksum, count = build(args.output_dir.expanduser().resolve())
    print('Source release:', archive)
    print('Checksum:', checksum)
    print('Files:', count, '(no router backups, screenshots or runtime state)')


if __name__ == '__main__':
    try:
        main()
    except (RuntimeError, OSError, ValueError) as error:
        print('Release build failed:', error, file=sys.stderr)
        sys.exit(1)

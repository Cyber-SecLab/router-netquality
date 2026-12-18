#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 LaoZ (SecLab)
"""Install/update the LuCI app over SSH; dry-run is entirely local."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import subprocess
import sys
import tarfile
from datetime import datetime, timezone

BASE = Path(__file__).resolve().parent
INSTALL_PATHS = frozenset({
    'etc/config/netquality', 'etc/init.d/netquality',
    'etc/hotplug.d/iface/95-netquality-connections',
    'usr/lib/lua/netquality/connections.lua', 'usr/lib/lua/netquality/core.lua',
    'usr/lib/lua/netquality/jobs.lua', 'usr/lib/lua/netquality/manual.lua',
    'usr/lib/lua/netquality/runtime.lua', 'usr/libexec/netquality-track',
    'usr/libexec/rpcd/netquality', 'usr/sbin/netqualityd',
    'usr/share/luci/menu.d/luci-app-netquality.json',
    'usr/share/rpcd/acl.d/luci-app-netquality.json',
    'usr/share/netquality/LICENSE',
    'www/luci-static/resources/view/netquality/overview.js',
})
EXECUTABLES = frozenset({
    'etc/init.d/netquality', 'etc/hotplug.d/iface/95-netquality-connections',
    'usr/libexec/netquality-track', 'usr/libexec/rpcd/netquality', 'usr/sbin/netqualityd',
})
MUTABLE_CONFIG = '/etc/config/netquality'


def source_files(base=BASE):
    root = base / 'root'
    actual = set()
    for f in root.rglob('*'):
        if f.is_symlink():
            raise RuntimeError('Symlinks are not deployable: ' + str(f))
        if f.is_file():
            actual.add(f.relative_to(root).as_posix())
    if actual != INSTALL_PATHS:
        raise RuntimeError('Source inventory mismatch; missing=%s unexpected=%s' %
                           (sorted(INSTALL_PATHS - actual), sorted(actual - INSTALL_PATHS)))
    return [root / name for name in sorted(INSTALL_PATHS)]


def manifest_for(files, base=BASE):
    return [{'path': '/' + f.relative_to(base / 'root').as_posix(),
             'sha256': hashlib.sha256(f.read_bytes()).hexdigest(),
             'mode': '0755' if f.relative_to(base / 'root').as_posix() in EXECUTABLES else '0644'}
            for f in files]


class Router:
    def __init__(self, args):
        self.ssh = ['ssh', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', '-p', str(args.port)]
        if args.identity:
            self.ssh += ['-i', str(Path(args.identity).expanduser())]
        if args.ssh_config:
            self.ssh += ['-F', str(Path(args.ssh_config).expanduser())]
        self.ssh += [args.user + '@' + args.host]

    def run(self, command, stdin=None, output=None):
        result = subprocess.run(self.ssh + [command], stdin=stdin,
                                stdout=output if output else subprocess.PIPE,
                                stderr=subprocess.PIPE, timeout=120)
        if result.returncode:
            message = result.stderr.decode(errors='replace').strip()
            raise RuntimeError(message or 'Router command failed with exit code %s' % result.returncode)
        return '' if output else result.stdout.decode()


# No netquality module is imported here: this must work on a fresh router.
STATE_COMMAND = "lua -e " + shlex.quote("""
local fs=require "nixio.fs"
local b=assert(require("ubus").connect())
local s=b:call("service","list",{name="netquality"}) or {}
for _,v in pairs(s.netquality and s.netquality.instances or {}) do
 if v.running then print("busy"); return end
end
if fs.access("/etc/netquality/recovery.json") then print("recovery"); return end
if fs.access("/tmp/netquality/request.json") or fs.access("/tmp/netquality/request.lock") then print("pending"); return end
print("idle")
""")


def require_idle(router):
    state = router.run(STATE_COMMAND).strip()
    if state != 'idle':
        raise RuntimeError('Router state is %r. Finish/cancel the job or restore the original connection before deploying.' % state)


def preflight(router):
    router.run('set -e\nfor tool in lua ubus curl timeout tar sha256sum; do command -v "$tool" >/dev/null; done\n'
               'test -x /etc/init.d/rpcd\ntest -x /etc/rc.common\n'
               'lua -e ' + shlex.quote('for _,m in ipairs({"luci.jsonc","nixio","nixio.fs","uci","ubus"}) do assert(require(m)) end'))
    methods = router.run('ubus -v list repeater')
    if not all(('"' + name + '"') in methods for name in ('status', 'scan', 'connect', 'devices')):
        raise RuntimeError('Required GL.iNet repeater API is missing; generic OpenWrt is not supported.')
    router.run('ubus list network.interface.wwan')
    require_idle(router)


def read_owned(router):
    raw = router.run('if [ -f /etc/netquality/deployment-manifest.json ]; then '
                     'cat /etc/netquality/deployment-manifest.json; else echo "[]"; fi')
    data = json.loads(raw)
    if not isinstance(data, list) or not all(isinstance(e, dict) and isinstance(e.get('path'), str) for e in data):
        raise RuntimeError('Installed ownership manifest is invalid; inspect it before continuing.')
    return {e['path'] for e in data}


def backup_existing(router, directory):
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    directory.chmod(0o700)
    stamp = datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')
    path = directory / ('netquality-before-update-' + stamp + '-' + secrets.token_hex(3) + '.tar.gz')
    candidates = ['/' + p for p in sorted(INSTALL_PATHS)] + ['/etc/netquality']
    commands = ['set -e', 'set --']
    for name in candidates:
        quoted = shlex.quote(name)
        commands.append('if [ -e ' + quoted + ' ]; then set -- "$@" ' + shlex.quote(name.lstrip('/')) + '; fi')
    commands.append('tar -czf - -C / "$@"')
    try:
        with path.open('xb') as stream:
            path.chmod(0o600)
            router.run('\n'.join(commands), output=stream)
        with tarfile.open(path, 'r:gz') as archive:
            for member in archive:
                if member.isfile():
                    stream = archive.extractfile(member)
                    while stream.read(1024 * 1024):
                        pass
    except Exception:
        # Keep the incomplete file for diagnosis; never call it a valid backup.
        raise RuntimeError('Pre-update backup failed; installation not started. Inspect ' + str(path))
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    path.with_suffix(path.suffix + '.sha256').write_text(digest + '  ' + path.name + '\n')
    print('Private update backup:', path)


def deploy(args):
    files = source_files()
    manifest = manifest_for(files)
    if args.dry_run:
        print('DRY RUN: no SSH connection and no router changes.')
        print('Target:', args.user + '@' + args.host, 'port', args.port)
        print('Fresh install and existing installs both supported.')
        for entry in manifest:
            print(entry['mode'], entry['path'])
        return
    router = Router(args)
    preflight(router)
    owned = read_owned(router)
    for entry in manifest:
        name = entry['path']
        if name not in owned:
            quoted = shlex.quote(name)
            router.run('if [ -e ' + quoted + ' ] || [ -L ' + quoted + ' ]; then '
                       'echo ' + shlex.quote('Refusing unowned existing file: ' + name) + ' >&2; exit 1; fi')
    output = Path(args.output_dir).expanduser().resolve()
    output.mkdir(parents=True, exist_ok=True)
    manifest_path = output / 'deployment-manifest.json'
    manifest_path.write_text(json.dumps(manifest, indent=2) + '\n')
    archive_path = output / 'netquality-deploy.tar.gz'
    with tarfile.open(archive_path, 'w:gz') as tar:
        for f, entry in zip(files, manifest):
            info = tar.gettarinfo(str(f), arcname=entry['path'].lstrip('/'))
            info.mode = int(entry['mode'], 8)
            with f.open('rb') as stream:
                tar.addfile(info, stream)
        for f in sorted((BASE / 'tests').glob('*.lua')):
            tar.add(f, arcname='tests/' + f.name)
        tar.add(manifest_path, arcname='deployment-manifest.json')
    stage = '/tmp/netquality-install-' + secrets.token_hex(8)
    with archive_path.open('rb') as stream:
        router.run('umask 077; mkdir ' + shlex.quote(stage) + '; tar -xzf - -C ' + shlex.quote(stage), stdin=stream)
    checks = ['lua tests/core.lua', 'lua tests/runtime.lua', 'lua tests/connections.lua',
              'lua tests/worker.lua', 'sh -n etc/init.d/netquality',
              'sh -n etc/hotplug.d/iface/95-netquality-connections']
    check_command = 'cd ' + shlex.quote(stage) + '; export LUA_PATH=' + shlex.quote(stage + '/usr/lib/lua/?.lua;;') + '; '
    print(router.run(check_command + ' && '.join(checks)).strip())
    require_idle(router)
    if owned:
        backup_existing(router, Path(args.backup_dir).expanduser().resolve())
    require_idle(router)
    install = ['set -e', 'umask 077', 'mkdir -p /etc/netquality']
    for entry in manifest:
        name = entry['path']
        if name == MUTABLE_CONFIG and name in owned:
            continue
        install += ['mkdir -p ' + shlex.quote(str(Path(name).parent)),
                    'cp ' + shlex.quote(stage + name) + ' ' + shlex.quote(name),
                    'chmod ' + entry['mode'] + ' ' + shlex.quote(name)]
    install += ['cp ' + shlex.quote(stage + '/deployment-manifest.json') + ' /etc/netquality/deployment-manifest.json',
                'chmod 600 /etc/config/netquality /etc/netquality/deployment-manifest.json']
    router.run('\n'.join(install))
    for entry in manifest:
        if entry['path'] == MUTABLE_CONFIG and entry['path'] in owned:
            continue
        if router.run('sha256sum ' + shlex.quote(entry['path'])).split()[0] != entry['sha256']:
            raise RuntimeError('Installed checksum mismatch: ' + entry['path'])
    print('Verified installed program checksums:', len(manifest), 'files')
    router.run("lua -e 'local fs=require\"nixio.fs\"; for p in fs.glob(\"/tmp/luci-indexcache.*\") do fs.unlink(p) end'")
    router.run('/etc/init.d/rpcd restart')
    router.run("uci set netquality.main.enabled='0'; uci set netquality.main.autostart='0'; "
               "uci set netquality.main.max_candidates='0'; uci commit netquality; "
               '/etc/init.d/netquality enable; /etc/init.d/netquality start')
    print(router.run('ubus -v list netquality').strip())
    print('Installed. Open LuCI > Network > 网络质量检测; no test was started.')
    print('Source staging directory (contains no saved router credentials):', stage)


def parser():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--host', default=os.environ.get('NETQUALITY_ROUTER_HOST', '192.168.8.1'))
    p.add_argument('--user', default=os.environ.get('NETQUALITY_ROUTER_USER', 'root'))
    p.add_argument('--port', type=int, default=int(os.environ.get('NETQUALITY_SSH_PORT', '22')))
    p.add_argument('--identity', default=os.environ.get('NETQUALITY_SSH_IDENTITY'))
    p.add_argument('--ssh-config', help='Optional SSH config path; /dev/null ignores local SSH configuration')
    p.add_argument('--dry-run', action='store_true', help='Print install paths locally; never connect to the router')
    p.add_argument('--output-dir', default=str(BASE / 'dist'), help='Local generated deployment files')
    p.add_argument('--backup-dir', default=str(BASE / '.local' / 'backups'), help='Private local backups when updating')
    return p


def main(argv=None):
    p = parser()
    args = p.parse_args(argv)
    if not re.fullmatch(r'[A-Za-z0-9_.:\[\]-]+', args.host) or args.host.startswith('-'):
        p.error('Invalid SSH hostname/address')
    if not re.fullmatch(r'[A-Za-z0-9_.-]+', args.user) or args.user.startswith('-'):
        p.error('Invalid SSH username')
    if not 1 <= args.port <= 65535:
        p.error('SSH port must be 1..65535')
    deploy(args)


if __name__ == '__main__':
    try:
        main()
    except (RuntimeError, OSError, ValueError, subprocess.SubprocessError) as error:
        print('Deployment failed:', error, file=sys.stderr)
        sys.exit(1)

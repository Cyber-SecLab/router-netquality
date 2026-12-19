# Deployment, Updates, and Rollback

[简体中文](DEPLOYMENT.md) | **English**

## 1. Compatibility and prerequisites

The application and LuCI page have been validated on **GL.iNet GL-MT3600BE, vendor firmware 4.9.1, OpenWrt 21.02-SNAPSHOT**.

This is not a generic OpenWrt wireless plugin. It depends on GL.iNet's `repeater` ubus service and `network.interface.wwan`, so it cannot be installed directly on stock OpenWrt without those interfaces. Other GL.iNet models and firmware versions require separate validation.

The router needs:

- SSH access with root privileges.
- LuCI, rpcd, procd, and the Lua modules `luci.jsonc`, `nixio`, `nixio.fs`, `uci`, and `ubus`.
- The commands `lua`, `ubus`, `curl`, `timeout`, `tar`, and `sha256sum`.
- The interfaces `repeater.status`, `repeater.scan`, `repeater.connect`, and `repeater.devices`.
- A previous connection to the target Wi-Fi through the vendor administration page, so its saved authentication settings can be read.

Your computer needs Python 3.9 or later and an OpenSSH client. Linux or WSL with POSIX file permissions is recommended. The deployment tool uses only the Python standard library; no pip dependencies are required. Browser integration tests are optional and are not an installation dependency.

First log in directly to verify the host fingerprint, privileges, and prerequisites:

```sh
ssh root@192.168.8.1
ubus -v list repeater
ubus call repeater devices
ubus call network.interface.wwan status
```

These commands can return network information. Do not paste unredacted output into public issues. The installer keeps SSH host-key checking enabled and does not automatically accept unfamiliar fingerprints.

## 2. Download and preview

Download the repository or extract a source release. Enter the directory containing `deploy.py` and `root/`.

```sh
python3 deploy.py --help
python3 deploy.py --dry-run --host 192.168.8.1
```

`--dry-run` checks the local source inventory and lists installation paths. **It makes no SSH connection and changes nothing on the router.**

## 3. First installation

Confirm that non-interactive SSH login works:

```sh
ssh -o BatchMode=yes root@192.168.8.1 true
python3 deploy.py --host 192.168.8.1
```

To specify an address, SSH port, or key:

```sh
python3 deploy.py \
  --host 192.168.8.1 \
  --user root \
  --port 22 \
  --identity ~/.ssh/id_ed25519
```

You can also set `NETQUALITY_ROUTER_HOST`, `NETQUALITY_ROUTER_USER`, `NETQUALITY_SSH_PORT`, and `NETQUALITY_SSH_IDENTITY`. Command-line options take precedence.

By default, the tool uses your normal SSH configuration. Only if that configuration is broken, or you intentionally need to ignore it, use:

```sh
python3 deploy.py --host 192.168.8.1 --ssh-config /dev/null
```

This option does not bypass host-key checking or modify your SSH configuration.

The installer performs these steps:

1. Checks commands, Lua modules, vendor APIs, and job state. A first installation does not require this application to be present already.
2. Refuses to overwrite existing files that are not registered as belonging to this project.
3. Uploads source to a randomly named `/tmp/netquality-install-*` directory and runs offline tests using the router's Lua environment.
4. Checks job state again, installs files, and verifies SHA-256 checksums.
5. Preserves existing target URLs, request counts, connection history, and authentication settings.
6. Registers rpcd/LuCI interfaces, disables legacy scheduled settings, and enables a boot entry used only to recover an interrupted job.

It does not restart networking or Wi-Fi services, switch BSSIDs, or automatically start scans or website tests. Installation is not a whole-device transaction; power loss or a write failure may require repair from backup.

## 4. Open the page

Log in to LuCI and open **Network → 网络质量检测** (Network Quality). The validated environment uses:

```text
http://192.168.8.1:8080/cgi-bin/luci/admin/network/netquality
```

Use the address, port, and HTTPS settings configured for your router's LuCI service. The vendor administration page and LuCI may use different ports.

Deployment restarts rpcd, so existing management sessions may require a new login. If the menu is missing, first force-refresh the page; do not restart Wi-Fi just to refresh the menu.

Defaults are Google, three requests per BSSID, and an eight-second timeout per request. You can manually enter any HTTPS domain/URL directly at the top of the page (`https://` is auto-completed and the new URL is automatically saved as the next default when starting a test), or choose the Google, Baidu, or Cloudflare preset. **A full test starts only after you click and confirm the scan.**

The current page uses Chinese labels:

| Label | Meaning |
| --- | --- |
| 扫描并逐个实测 | Scan and test every candidate |
| 仅检测当前连接 | Test the current connection only |
| 停止测试并恢复原连接 | Stop testing and restore the original connection |
| 重试恢复原连接 | Retry restoring the original connection |
| 确认连接 | Confirm the final connection |
| 保存设置 | Save settings |

## 5. Updates and private backups

After upgrading from 2.2.0 or earlier to 2.2.1, force-refresh the browser and log back into LuCI if needed. Updating does not rerun previous jobs. Earlier failures remain as history, with legacy timeout records labeled on the page. Start a new job manually to use uptime-based deadlines; no router reboot is required.

Finish the current test, or use **停止测试并恢复原连接** (Stop testing and restore the original connection). If recovery has not succeeded, resolve it before replacing the running application.

Then run the same deployment command from the new version's source directory:

```sh
python3 deploy.py --host 192.168.8.1
```

When an existing installation ownership manifest is found, the installer first downloads the current project files, settings, history, and `/etc/netquality/` into:

```text
.local/backups/netquality-before-update-<UTC-timestamp>-<random-suffix>.tar.gz
```

It also creates a matching `.sha256` file. A backup failure stops installation. Backups may contain Wi-Fi passwords and recovery credentials. Directory permissions are set to 700 and archives to 600; do not upload them publicly.

Use `--backup-dir` to choose another private directory and `--output-dir` to choose where generated deployment archives and manifests are written. Deployment output defaults to `dist/` and should not be manually committed to Git.

This backup covers application files. It is not an image of the entire firmware, bootloader, or wireless calibration partitions. If you need a complete device configuration backup before the first installation, use the router's native backup feature separately.

## 6. Roll back an installed version

Replace the example address and backup filename with your own values. First ensure that the router is accessible through its local management network.

1. Stop testing through the page and confirm that restoration has completed. Do not stop the entire service during a candidate test.
2. Copy the previous version's application backup to the router:

```sh
scp .local/backups/netquality-before-update-EXAMPLE.tar.gz \
  root@192.168.8.1:/tmp/netquality-restore.tar.gz
```

3. On the router, inspect the archive and restore only a trusted backup you saved:

```sh
set -e
tar -tzf /tmp/netquality-restore.tar.gz
test ! -e /etc/netquality/recovery.json
/etc/init.d/netquality stop
tar -xzf /tmp/netquality-restore.tar.gz -C /
/etc/init.d/rpcd restart
/etc/init.d/netquality enable
/etc/init.d/netquality start
```

If `recovery.json` exists, the pre-restore check fails. Resolve recovery of the original connection first. Do not delete this file to make an unresolved recovery appear complete.

Restoring an archive overwrites files it contains but does not remove files added by a newer version. For cross-version rollbacks, also compare installation manifests and review removal of menu, RPC, and hotplug files unused by the previous version. Keep connection history and private settings unless you explicitly intend to clear them.

Some OpenWrt SSH servers lack SFTP. If a newer `scp` client cannot transfer files, check its `-O` option or stream the archive over SSH standard input. Do not disable host-key checking to work around file transfer issues.

## 7. Troubleshooting

```sh
ubus -v list netquality
ubus call netquality status
ubus call service list '{"name":"netquality"}'
logread -e netquality
```

- `Required GL.iNet repeater API is missing`: the firmware does not meet the vendor API dependency. Installing an ordinary LuCI package does not solve this.
- A previous stage-timeout message remains after an update: completed job results are retained; this does not mean the job is still running. Version 2.2.1 uses uptime-based deadlines to avoid false timeouts during NTP corrections. Refresh the page and manually start a new test to replace the previous result.
- `task_error` in a status response describes a task failure and should be displayed normally. Only an interface-level `error` is treated as a failed call. A genuine stage or overall-job timeout still makes the guard attempt to restore the original connection.
- `busy` / `pending`: a job or queued request exists. Finish or cancel it through the page first.
- `recovery`: restoration of the original connection has not been confirmed. Use the page's recovery entry point first.
- `Refusing unowned existing file`: a path exists but is not owned by the installation manifest. Check its origin and back it up rather than forcing an overwrite.
- Every candidate fails against a new target: check website reachability, DNS, router time, authentication, and access restrictions before concluding that all APs are faulty.
- SSH or the page disconnects during testing: allow local protection to run, reconnect to the local management network, and inspect progress. Restoration may still fail if the original AP is unavailable.

Logs and status can contain SSIDs, BSSIDs, MAC addresses, IP addresses, and URLs. Use synthetic examples or redact real identifiers before posting publicly.

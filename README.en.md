# router-netquality

[简体中文](README.md) | **English**

**Current version: 2.2.1**

A LuCI tool for GL.iNet's vendor OpenWrt firmware: **manually scan all visible BSSIDs of the same Wi-Fi network, connect to each one to test a website, restore the original connection, then let the user confirm the final switch.**

It helps choose an access point when a strong signal still produces unreliable web access. Measuring an unconnected AP's Internet quality requires connecting to it, so this tool tests actual connections instead of ranking candidates by RSSI alone.

## What's new in 2.2.1

- Stage, overall-job, and association waits use uptime-based deadlines to avoid false timeouts when NTP corrects the system clock. Boot identifiers keep deadlines from different boots separate.
- Task failure details are separate from RPC errors, allowing the page to render results and controls after a failed test. Legacy timeout records are clearly labeled.
- Actual elapsed execution time is displayed. Genuine timeouts, cancellation, and worker failures still trigger local recovery protection.

After updating, force-refresh the page and log back into LuCI if needed. Previous failures remain as history; a new scan still requires manual confirmation. No router reboot is needed. See the [changelog](CHANGELOG.md) (Chinese).

## Features

- **On-demand operation:** no scheduled tests, no idle test process, and no page polling while idle.
- **All visible candidates:** deduplicates BSSIDs, includes weak signals, and keeps the original connection as a baseline.
- **Website measurements:** supports manually entering any HTTPS domain/URL directly at the top of the page (omitting `https://` is auto-completed, and starting a test automatically saves it as the next default), with quick presets for Google, Baidu, and Cloudflare; records success rate and HTML download time for the current test.
- **Local recovery protection:** worker and guard processes run on the router and continue if SSH or the browser disconnects. Errors, timeouts, and cancellation trigger an attempt to restore the original BSSID.
- **Explicit final selection:** finishing a test does not automatically leave the router on the recommended AP. A separate confirmation is required.
- **Persistent connection history:** tracks normal connections, explicit user selections, and test connections separately. Refreshing the page and automatic restoration do not inflate normal connection counts.
- **History-aware recommendations:** current success rate takes priority; when performance is similar, APs with more recorded normal connections are preferred.

## Compatibility

Validated on **GL.iNet GL-MT3600BE, vendor firmware 4.9.1 / OpenWrt 21.02-SNAPSHOT**.

The application depends on GL.iNet's `repeater` ubus service, `network.interface.wwan`, LuCI/rpcd/procd, and Lua modules. **It is not a generic plugin that can be installed on every OpenWrt router.** Other devices and firmware versions have not been validated.

## Quick installation

Install Python 3.9+ and OpenSSH on your computer. First ensure that SSH keys or an SSH agent allow non-interactive root login to the router.

```sh
# From the project root: preview locally without connecting to the router
python3 deploy.py --dry-run --host 192.168.8.1

# Install for the first time or update an existing installation
python3 deploy.py --host 192.168.8.1
```

Options include `--port`, `--identity`, `--ssh-config`, and `--backup-dir`. The default address is a common GL.iNet factory LAN address; replace it with your router's actual address.

After installation, log in to LuCI and open **Network → 网络质量检测** (Network Quality). The URL in the validated environment is:

```text
http://192.168.8.1:8080/cgi-bin/luci/admin/network/netquality
```

Installation registers the application and management interfaces without starting a scan or switching BSSIDs. Updates first save a private application backup and preserve existing settings and history. Restarting rpcd may require logging back into LuCI.

See the [deployment, update, backup, rollback, and troubleshooting guide](docs/DEPLOYMENT.en.md) for full instructions.

## Usage

The current LuCI application uses Chinese labels; their meanings are explained below.

1. Connect to the target Wi-Fi once through the vendor's administration page so its authentication settings are saved.
2. When the network becomes unreliable, enter the target URL at the top of the page (such as `baidu.com` or a full `https://` URL, or pick a preset), click **扫描并逐个实测** (Scan and test each BSSID), and confirm. A newly entered URL is automatically saved as the default for future tests.
3. Wait for all candidates to finish, or click **停止测试并恢复原连接** (Stop testing and restore the original connection). Defaults are three website requests per candidate and an eight-second timeout per request.
4. The router first attempts to restore the original connection. The page displays test rankings, recorded normal connection counts, and the recommendation.
5. Click **确认连接** (Confirm connection) beside a candidate and confirm again to make the final switch.

Testing temporarily affects Internet access. Closing the page does not stop the task. Do not stop the entire service during a test, because that stops both testing and protection. Recovery can still fail if the original AP disappears, authentication expires, power is lost, or the driver fails; the page retains a recovery entry point.

## Interpreting results

Success rate measures successful HTTPS requests to the target website. Timing measures the total HTML download time, **not ICMP latency or a complete browser load that includes scripts, images, and other resources**. Requests originate from the router and do not measure the computer-to-router link.

All visible candidates with the same SSID are tested. APs absent from the scan or advertising a hidden name cannot be included automatically. Candidates requiring authentication, showing an identity change, or having no successful samples cannot become recommendations merely because of historical counts. Connection counting starts when the new recording functionality is enabled; old HTTP samples are not converted into connection counts.

See [architecture, counting definitions, ranking, and limitations](docs/ARCHITECTURE.md) (Chinese).

## Deliverables and validation

The project includes a LuCI page, permission-controlled RPC, a one-shot test process, local recovery protection, event-driven connection accounting, deployment tooling, and tests.

There are **129 Lua checks** and **17 deployment/release tooling tests**. They cover URL normalization and validation, full candidate planning, ranking, count deduplication, authentication, process failures, timeouts, cancellation, failed recovery, explicit selection, and recovery after restart. The LuCI page and normal test/restore/confirm workflow have been validated on the device listed above. Failure recovery is primarily checked with simulated devices; this does not establish coverage of every hardware fault.

- [Deliverables, requirement mapping, and validation boundaries](docs/PROJECT_RESULTS.md) (Chinese)
- [Local tests and optional live-router acceptance tests](docs/TESTING.md) (Chinese)
- [Changelog](CHANGELOG.md) (Chinese)

## Project layout

```text
root/          Lua, LuCI, RPC, init, and hotplug files installed on the router
tests/         Lua checks, tooling tests, and optional browser acceptance tests
scripts/       Source release builder
docs/          Deployment, architecture, testing, and project results
deploy.py      Configurable SSH installer/updater
VERSION        Current application version
```

`dist/`, `.local/`, and real router runtime data are not source files and should not be committed. Use the release builder to avoid publishing backups, screenshots, SSIDs, BSSIDs, or authentication parameters.

## Building a source release

```sh
python3 scripts/build_release.py --check
python3 scripts/build_release.py
```

The output is `dist/router-netquality-2.2.1.tar.gz` and its `.sha256` file. The archive includes source, documentation, tests, the MIT license, and source checksums; it excludes router runtime data. It is a source release, not a firmware image or an ipk package. Extract it and follow the deployment instructions.

This project uses the [MIT License](LICENSE).

Copyright (c) 2026 LaoZ (SecLab)

See [CONTRIBUTING.md](CONTRIBUTING.md) (Chinese) for contribution instructions.

External dependencies such as OpenWrt, LuCI, GL.iNet vendor services, and curl remain subject to their own licenses. Their implementations are not bundled in this repository.

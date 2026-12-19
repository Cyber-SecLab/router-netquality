# 部署、更新和回退

**简体中文** | [English](DEPLOYMENT.en.md)

## 1. 适用范围

已在 **GL.iNet GL-MT3600BE、厂商固件 4.9.1、OpenWrt 21.02-SNAPSHOT** 上验证应用运行和 LuCI 页面。

这不是通用 OpenWrt 无线插件。它依赖 GL.iNet 的 `repeater` ubus 服务及 `network.interface.wwan`，不能直接安装到缺少这些接口的原生 OpenWrt。其他 GL.iNet 型号和固件需要另行验证。

路由器需要：

- root 权限的 SSH 登录。
- LuCI、rpcd、procd，以及 Lua 模块 `luci.jsonc`、`nixio`、`nixio.fs`、`uci`、`ubus`。
- `lua`、`ubus`、`curl`、`timeout`、`tar`、`sha256sum`。
- `repeater.status`、`repeater.scan`、`repeater.connect`、`repeater.devices` 接口。
- 已经在厂商管理页面连接过待测 Wi-Fi，能够读取该网络保存的认证配置。

本机需要 Python 3.9 或更高版本及 OpenSSH 客户端，建议使用 Linux 或 WSL 的 POSIX 文件权限环境。部署工具仅使用 Python 标准库，不需要 pip 依赖。浏览器集成测试是可选项，不是部署依赖。

先直接登录路由器检查主机指纹、权限和上述条件：

```sh
ssh root@192.168.8.1
ubus -v list repeater
ubus call repeater devices
ubus call network.interface.wwan status
```

返回内容可能包含网络信息，不要把未经处理的输出贴到公开 issue。部署器保留 SSH 主机密钥检查，不自动接受陌生主机指纹。

## 2. 下载并预览

下载仓库源码或解压源码发布包，进入含 `deploy.py` 和 `root/` 的目录。

```sh
python3 deploy.py --help
python3 deploy.py --dry-run --host 192.168.8.1
```

`--dry-run` 只检查本地源码清单并显示目标路径，**不会建立 SSH 连接，不会改路由器**。

## 3. 首次安装

先确认能以非交互方式登录：

```sh
ssh -o BatchMode=yes root@192.168.8.1 true
python3 deploy.py --host 192.168.8.1
```

如果使用其他地址、SSH 端口或密钥：

```sh
python3 deploy.py \
  --host 192.168.8.1 \
  --user root \
  --port 22 \
  --identity ~/.ssh/id_ed25519
```

也可设置 `NETQUALITY_ROUTER_HOST`、`NETQUALITY_ROUTER_USER`、`NETQUALITY_SSH_PORT`、`NETQUALITY_SSH_IDENTITY`。命令行参数优先。

默认使用本机正常的 SSH 配置。仅当本机 SSH 配置损坏，或需要刻意忽略它时，使用：

```sh
python3 deploy.py --host 192.168.8.1 --ssh-config /dev/null
```

这个选项不会绕过主机指纹校验，也不会更改本机 SSH 配置。

部署器会按顺序：

1. 检查命令、Lua 模块、厂商 API 和任务状态；首次安装不要求路由器上已有本项目。
2. 拒绝覆盖未登记为本项目所有的现有文件。
3. 将源码上传至随机命名的 `/tmp/netquality-install-*` 目录，在路由器的 Lua 环境运行离线测试。
4. 再次检查任务状态，安装文件并校验 SHA-256。
5. 保留已有检测网址、请求次数、连接历史和认证配置。
6. 重新注册 rpcd/LuCI，关闭旧版定时选项，注册仅用于恢复未完成任务的开机入口。

它不重启网络或无线服务，不调用 BSSID 切换，不自动发起扫描或网站实测。安装过程不是整机事务；遇到断电或文件写入失败时，需要依据备份修复。

## 4. 打开页面

登录 LuCI，进入 **网络 → 网络质量检测**。验证环境的入口为：

```text
http://192.168.8.1:8080/cgi-bin/luci/admin/network/netquality
```

实际地址、端口和 HTTPS 设置以你路由器的 LuCI 配置为准。厂商主页面与 LuCI 可能使用不同端口。

部署会重启 rpcd，已有管理会话可能需要重新登录。找不到菜单时先强制刷新页面；不要为此重启无线连接。

页面默认 Google、每个 BSSID 请求 3 次、单次超时 8 秒。可以直接在页面顶部手动输入任意 HTTPS 域名/网址（可省略 `https://`，启动测试时自动保存为下次默认网址），或选择 Google、百度、Cloudflare 预设。**只有点击并确认扫描后，才会开始全量测试。**

## 5. 更新与私密备份

从 2.2.0 或更早版本升级到 2.2.1 后，应强制刷新浏览器，必要时重新登录 LuCI。升级不会自动重跑旧任务；之前的失败仍保留为历史，页面会注明旧版超时记录。新一轮任务由用户手动启动，使用开机运行时长计时，无需重启路由器。

先在页面完成测试或点击“停止测试并恢复原连接”。恢复未成功时先处理恢复，不要直接覆盖运行中的程序。

然后在新版本源码目录运行同一部署命令：

```sh
python3 deploy.py --host 192.168.8.1
```

部署器发现已安装的所有权清单后，会先把现有项目文件、配置、历史和 `/etc/netquality/` 下载到：

```text
.local/backups/netquality-before-update-<UTC时间>-<随机后缀>.tar.gz
```

并生成对应的 `.sha256` 文件。备份失败会阻止后续安装。备份可能含 Wi-Fi 密码和恢复凭据；目录权限为 700、归档为 600，不能公开上传。

可以用 `--backup-dir` 指定另外的私密目录，用 `--output-dir` 指定部署归档和清单输出目录。默认部署产物在 `dist/`，不应手工提交到 Git。

该备份是应用文件备份，不是整个固件、引导程序或无线校准分区镜像。第一次安装前若需要整机配置备份，可另外使用路由器原生备份功能。

## 6. 回退已有版本

以下命令中的地址和备份文件名必须换成自己的值。先保证路由器可以通过本地管理网络访问。

1. 通过页面停止测试并确认恢复完成，不能在轮测中直接停掉整个服务。
2. 把旧版本的应用备份送到路由器：

```sh
scp .local/backups/netquality-before-update-EXAMPLE.tar.gz \
  root@192.168.8.1:/tmp/netquality-restore.tar.gz
```

3. 在路由器上检查归档，只恢复自己保存的可信备份：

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

如果 `recovery.json` 存在，上面的恢复前检查不会通过；应先处理原连接恢复。不要通过删除这个文件来假装已经恢复。

回退归档只覆盖其中已有文件，不自动删除新版本增加的文件。跨版本回退时还应比较两个版本的部署清单，审查并移除旧版本不使用的菜单、RPC 和 hotplug 文件。保留连接历史及私密配置，除非明确要清空它们。

某些 OpenWrt SSH 服务没有 SFTP。遇到新版 `scp` 无法传输时，可检查其 `-O` 选项，或使用 SSH 标准输入传送归档；不要为此关闭主机密钥校验。

## 7. 故障排查

```sh
ubus -v list netquality
ubus call netquality status
ubus call service list '{"name":"netquality"}'
logread -e netquality
```

- `Required GL.iNet repeater API is missing`：当前固件不符合依赖，不能靠安装普通 LuCI 包解决。
- 更新后仍显示上次“测试阶段超时”：这是保留的旧任务结果，不代表任务仍在运行。2.2.1 起用开机运行时长计时，避免 NTP 校时误判；刷新页面后手动重新启动，旧提示才会被新任务结果替换。
- 状态接口中的 `task_error`：表示任务本身的失败说明，页面应正常展示；只有接口层 `error` 才作为调用失败处理。真正达到阶段或整轮时限时，保护进程仍会尝试恢复原连接。
- `busy` / `pending`：已有任务或排队请求，先在页面完成或取消它。
- `recovery`：原连接恢复尚未确认，先用页面的恢复入口处理。
- `Refusing unowned existing file`：路径已存在但不属于安装清单。先核对来源和备份，不要强行覆盖。
- 新目标全部访问失败：检查网站是否可达、DNS、路由器时间、认证和访问限制，不能直接认定所有 AP 都坏了。
- SSH 或网页在测试时断开：等待本机保护执行，重新连接本地管理网络查看进度。原 AP 本身不可用时仍可能恢复失败。

以上日志和状态可能含 SSID、BSSID、MAC、地址和网址。公开反馈时使用合成示例或先脱敏。

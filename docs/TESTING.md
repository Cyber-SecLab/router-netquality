# 测试说明

## 离线应用检查

这些命令不连接路由器，不使用真实 Wi-Fi 密码，不扫描或切换无线网络。需要本机 Lua；源码兼容的目标运行时是路由器 Lua 5.1，开发环境也使用较新 Lua 运行相同检查。

在项目根目录执行：

```sh
LUA_PATH='./root/usr/lib/lua/?.lua;;' lua tests/core.lua
LUA_PATH='./root/usr/lib/lua/?.lua;;' lua tests/runtime.lua
LUA_PATH='./root/usr/lib/lua/?.lua;;' lua tests/connections.lua
LUA_PATH='./root/usr/lib/lua/?.lua;;' lua tests/worker.lua
```

预期分别为 46、16、23、44 项，总计 129 项。模拟设备使用合成 SSID、MAC 和测试字符串，不代表真实用户网络。

`tests/worker.lua` 会模拟无法关联的 AP、保护缺失、进程异常、阶段超时、取消、认证、身份变化、恢复失败、最终选择及重启恢复。模拟不能替代驱动、硬件和供电故障的实际验证。

2.2.1 的回归情形还包括：系统日期前跳一小时不误触发保护、日期后退时真正的期限仍生效、阶段与整轮超时分开判断、启动标识改变时恢复原连接、关联与队列等待使用开机运行时长，以及失败任务通过 `task_error` 展示而不阻断状态接口。测试只改变模拟时钟，不调整真实设备的系统日期。

## 部署和发布工具检查

```sh
python3 -m unittest discover -s tests -p 'test_*.py' -v
python3 deploy.py --dry-run --host 192.0.2.1
python3 scripts/build_release.py --check
```

这里使用文档示例地址和模拟 SSH 传输，不修改真实路由器。`--dry-run` 不运行 SSH。工具测试应验证首次安装、已有配置保留、活跃任务拒绝、路径冲突拒绝和发布排除规则。

当前共有 17 项 Python 工具测试，与上述 129 项应用 Lua 检查分开统计。

如果安装了 Node.js，可以额外检查 JavaScript 语法：

```sh
node --check root/www/luci-static/resources/view/netquality/overview.js
node --check tests/browser.mjs
```

## 可选的真实 LuCI 浏览器验收

这是有管理权限的集成测试，不是离线检查。需要已经部署应用、可用 SSH root 登录、Node.js 的 `fetch` / `WebSocket` API 和 Chromium 可执行文件。

它会临时更改目标网址并尝试恢复原设置，创建最终撤销的临时管理会话。已有完成结果时保留它们；没有结果时只检测当前连接。它不确认真正的 BSSID 轮测或最终切换。不要与部署或其他用户的测试任务同时运行。

显式启用并指定自己的设备：

```sh
NETQUALITY_RUN_ROUTER_TESTS=1 \
NETQUALITY_ROUTER_HOST=192.168.8.1 \
NETQUALITY_LUCI_URL=http://192.168.8.1:8080 \
node tests/browser.mjs
```

可选环境变量：

| 变量 | 含义 |
| --- | --- |
| `NETQUALITY_ROUTER_USER` | SSH 用户，默认 root |
| `NETQUALITY_SSH_PORT` | SSH 端口，默认 22 |
| `NETQUALITY_SSH_IDENTITY` | SSH 私钥路径 |
| `NETQUALITY_SSH_CONFIG` | 本机 SSH 配置路径，可按需设为 `/dev/null` |
| `NETQUALITY_LUCI_URL` | LuCI 所在的站点地址及端口 |
| `NETQUALITY_CHROMIUM_BINARY` | Chromium 可执行文件名或路径 |

浏览器使用独立临时用户目录和随机调试端口，不复用个人浏览器配置。真实页面文本、截图和验收结果写入 `.local/browser/`，不会进入源码发布包。HTTPS 管理页面应配置相应的可信证书，不建议通过关闭证书校验处理。

## 部署时在路由器检查

部署器会先上传到临时目录，用该固件的原生 Lua 运行上述应用逻辑检查，并检查启动及 hotplug 脚本语法。通过检查、确认没有活跃任务并完成必要备份后才安装。

源码清单或校验不一致会停止部署。首次安装仍需要真实兼容设备；离线 SSH 模拟不等于已在所有出厂固件上验证首次安装。

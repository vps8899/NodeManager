# Node Manager

Node Manager 是一个轻量级、高度模块化的 Linux VPS 多协议节点部署与管理工具。采用 **Sing-box** 作为统一核心引擎，提供清晰直观的 SSH 交互菜单，支持一键搭建主流代理协议、内置 HTTPS 订阅分发，以及 **Cloudflare WARP 智能解锁 Google / Gemini / Antigravity（防送中自愈）**。

## 核心特性

- **一键组合部署**：支持单选一键自动搭建推荐节点组合（`VLESS + REALITY`、`Hysteria2`、`TUIC v5`、`VLESS + VMess 双引擎 Argo 隧道`），开箱即用。
- **Sing-box 统一核心**：采用 Sing-box 核心驱动，资源占用低，统一管理多协议入站、分流规则与 WireGuard 出站。
- **WARP 智能解锁 Google / Gemini / Antigravity**：
  - 基于 Sing-box 原生用户态 WireGuard 出站 + Split DNS + 本地 `.srs` 规则集，不改 `/etc/resolv.conf`，不写 `iptables/ipset` 死规则，与 Argo 隧道及现有节点完全兼容。
  - **精准分流**：仅接管 Google 全家桶（搜索 / Play 商店 / 账号）、YouTube、Gemini 及 Antigravity 等 Google/AI 生态，其余流量 100% 走 VPS 原生直连。
  - **高精度防送中 + 双栈优选**：同时校验 `policies.google.com/terms`、`youtube.com`、`gemini.google.com/app` 与 `antigravity.google`；双栈均干净时自动锁定 `prefer_ipv6`（兼顾纯净 IPv6 与纯 IPv4 域名 `antigravity.google`），并自动拦截 Google 域名 QUIC (UDP 443) 防止浏览器转圈卡死。
  - **每小时无人值守自愈**：内置 `node-manager-warp-checker.timer` 定期巡检，发现送中或隧道异常后二次防抖复测，自动轮换 Endpoint、切栈或重注册凭证；内置 `flock` 防重入锁、密钥配置 `700`/`600` 权限保护与日志自动轮转。
- **内置 HTTPS 订阅服务**：集成轻量级订阅服务（`node-manager-sub`），首次安装自动尝试申请 Let's Encrypt IP HTTPS 证书，客户端直接导入订阅链接即可更新。
- **免域名防封 (双引擎 Argo)**：集成 Cloudflare Argo Tunnel，一键生成 VLESS + VMess 双协议 WS 隧道与优选节点，无需自备域名。
- **Xray 证书固定适配 (`pinSHA256`)**：订阅中自动注入 SHA-256 证书指纹，解决 v2rayN 等客户端因自签名证书无法连接的问题。
- **代码与数据解耦**：程序目录 (`/usr/local/NodeManager`) 与数据目录 (`/etc/node-manager/`) 完全分离，升级脚本不会覆盖已有节点与 WARP 凭证。
- **自适应系统环境**：兼容纯 IPv4、纯 IPv6 与双栈 VPS，自动安装依赖并放行 UFW / firewalld / iptables 端口。

## 支持协议

- **VLESS + REALITY + Vision**（推荐，优化线路防封）
- **Hysteria2**（UDP 加速，普通线路提速）
- **TUIC v5**（UDP 低延迟加速）
- **VLESS + VMess + WS + TLS + Argo**（双引擎免域名隧道）

## 安装与升级

在 Linux VPS（支持 Debian / Ubuntu / CentOS / AlmaLinux / Rocky）中以 `root` 运行：

```bash
bash <(curl -Ls https://raw.githubusercontent.com/vps8899/NodeManager/main/install.sh)
```

安装完成后，在任意终端输入快捷命令即可重新呼出管理菜单：

```bash
node-manager
```

## 交互菜单功能一览

1. **一键创建推荐节点组合**（VLESS + HY2 + TUIC + 双协议 Argo）
2. **添加 VLESS + Reality 节点**
3. **添加 Hysteria2 节点**
4. **添加 TUIC v5 节点**
5. **添加 VLESS + VMess 双引擎 Argo 隧道**
6. **查看所有节点与订阅链接**
7. **重载 Sing-box 服务**
8. **查看 Sing-box 日志**
9. **为订阅链接申请 HTTPS 证书**（Let's Encrypt IP 证书）
10. **WARP 解锁 Google / Gemini 管理**（开启解锁 / 送中检测 / 手动刷新出口 IP / 定时巡检开关 / 查看巡检日志 / 关闭恢复直连）
11. **完全卸载 Node Manager**

> 如果您只需在已有其他面板（如 3x-ui / Xray / Hysteria2）的 VPS 上单独使用 WARP 解锁功能，可使用独立版仓库：[warp-google-unlock](https://github.com/vps8899/warp-google-unlock)。

## WARP 常用快捷命令

除菜单选项 `10` 外，也可在终端直接调用 WARP 管理子命令：

```bash
bash /usr/local/NodeManager/utils/warp.sh status     # 查看 WARP 开关、入口、出站栈与判定地区
bash /usr/local/NodeManager/utils/warp.sh check      # 立即实测 Google 地区与 Gemini / Antigravity 可用性
bash /usr/local/NodeManager/utils/warp.sh refresh    # 手动刷新 WARP 出口 IP（随机轮换防乒乓）
bash /usr/local/NodeManager/utils/warp.sh logs       # 查看每小时巡检定时器与运行日志
```

## 目录结构说明

- `/usr/local/NodeManager/`：程序代码目录，随时可通过重新运行安装脚本更新。
- `/etc/node-manager/database/nodes.json`：节点 JSON 数据库，持久化记录所有已添加节点。
- `/etc/node-manager/sing-box/config.json`：自动生成的 Sing-box 配置文件（权限 `600`）。
- `/etc/node-manager/sing-box/rules/`：本地 `.srs` 分流规则集目录（`geosite-google.srs` / `geosite-google-gemini.srs`）。
- `/etc/node-manager/warp/warp.json`：WARP 设备凭证、入口及健康状态配置（权限 `600`）。
- `/etc/node-manager/output/sub.txt`：自动生成的 Base64 订阅内容文件。
- `/etc/node-manager/logs/`：Sing-box 与 WARP 定时巡检日志目录（自动轮转防占满磁盘）。

## 常见问题 (FAQ)

**1. 为什么添加节点后连不上？**
请检查云服务器商家（如 AWS、GCP、阿里云、腾讯云、Oracle 等）控制台网页端的安全组/防火墙是否已放行对应端口（VLESS / 订阅服务需要 TCP，Hysteria2 / TUIC 需要 UDP）。脚本已自动放行系统内部防火墙。

**2. 订阅链接怎么使用？**
在菜单中选择 **6. 查看所有节点与订阅链接**，即可获取内置 HTTPS 订阅 URL 与明文节点链接，直接导入 v2rayN / Shadowrocket / Nekobox 等客户端即可自动更新。

**3. VPS 的 IP 被 Google 送中、Gemini 提示地区不支持 (1060) 或 Antigravity 打不开怎么办？**
在菜单中选择 **10. WARP 解锁 Google / Gemini 管理** -> **1. 一键开启 / 重新初始化 WARP 解锁**。脚本会自动申请免费 WARP 凭证、优选未送中的出口并开启每小时自动巡检自愈；普通网站流量仍走 VPS 原生直连，不影响节点速度与 Argo 隧道。

**4. 如何彻底卸载？**
直接运行 `node-manager` 并选择菜单 **11. 卸载 Node Manager** 即可自动清理所有服务、定时任务与数据；也可手动执行：
```bash
systemctl disable --now sing-box node-manager-sub node-manager-warp-checker.timer 2>/dev/null || true
rm -rf /etc/node-manager /usr/local/NodeManager /usr/local/bin/node-manager \
       /etc/systemd/system/sing-box.service /etc/systemd/system/node-manager-sub.service \
       /etc/systemd/system/node-manager-warp-checker.*
systemctl daemon-reload
```
**注意：卸载会删除所有节点数据与 WARP 凭证！**

## 贡献指南

欢迎开发者参与贡献！由于项目采用模块化设计，扩展新协议只需：
1. 在 `protocols/` 下新建协议脚本（如 `p_shadowsocks.sh`）；
2. 实现 `add_xxx()` 方法，将 `inbound` JSON 结构写入 `nodes.json` 数据库；
3. 在 `menu.sh` 中注册对应菜单选项；
4. 提交 Pull Request。

## 许可证 (License)

本项目采用 [MIT License](LICENSE) 开源。

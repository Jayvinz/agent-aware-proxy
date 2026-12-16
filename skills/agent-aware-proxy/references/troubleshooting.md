# 故障排查

按顺序排查，每一步都有明确的判断依据。

## 1. status 返回 no

```
PROXY_AVAILABLE=no
```

开头那一行如果带着 `REASON=no-curl`，直接看第 2 条，其余部分不用往下读。

**原因**：按概率排，先排除前两条再怀疑第三条。

1. 代理软件没启动，或端口不在候选列表。
2. 环境里没有 `curl`：端口预检和出网探测都靠它，脚本启动时会打一行警告，
   `status` 输出 `PROXY_AVAILABLE=no REASON=no-curl`（**不是**代理的问题，重启客户端、
   查 netstat 都是白费）。装一个即可：`apt install curl` / `dnf install curl` /
   `brew install curl` / `winget install --id curl.curl`。
   Windows 10 1803+、macOS、主流 Linux 发行版都自带。
3. **1.6.5 及更早**在 Git Bash / MSYS2 上会误报。那几版的端口预检用 `/dev/tcp`，
   而这些 bash 编译时没开 net redirections，`/dev/tcp` 路径根本不存在，
   于是所有候选端口在进入真实出网探测之前就被跳过，`status` 恒定返回 no——
   但代理其实是好的。1.6.6 起预检改用 `curl`，升级即可。

判定当前 bash 到底有没有 `/dev/tcp`：

```bash
(exec 3<>/dev/tcp/127.0.0.1/1) 2>&1
# bash: connect: Connection refused                     → 有 net redirections，正常
# bash: /dev/tcp/127.0.0.1/1: No such file or directory  → 没有，1.6.5 及更早必误报
```

**别用 `[ -e /dev/tcp ]` 判断**：即使 bash 支持 `/dev/tcp`，它也不是真实的文件系统入口，
Linux 上同样返回 false，会把人骗到反方向。

**处理**：

```bash
# 看进程（Windows）
tasklist | grep -i -E "clash|v2ray|xray|sing|mihomo|shadowsocks|surge"

# 看端口监听（Windows）
netstat -ano | grep LISTEN | grep -E ":(7890|7897|10808|10809|1080)"

# macOS / Linux
ps -A | grep -i -E "clash|v2ray|xray|sing-box"
lsof -iTCP -sTCP:LISTEN -P | grep -E ":(7890|7897|10808|10809|1080)"

# 端口非默认时手动指定（SKILL 指向技能目录的绝对路径）
SKILL=<技能安装目录>/agent-aware-proxy
PROXY_HTTP_PORTS=7897 env bash "$SKILL/scripts/proxy.sh" status
PROXY_SOCKS_PORTS=10808 env bash "$SKILL/scripts/proxy.sh" status
```

## 常见客户端的默认端口

| 客户端 | HTTP | SOCKS5 | 备注 |
|---|---|---|---|
| Clash for Windows | 7890 | 7891 | 7890 常为 mixed（两种协议都吃） |
| Clash Verge / Verge Rev | 7890 | 7890 | mixed 端口，默认混合 |
| ClashX / ClashX Pro (macOS) | 7890 | 7891 | |
| Mihomo / Clash Meta | 7890 | 7891 | |
| V2RayN | 10809 | 10808 | 旧版 http 为 1081 |
| V2Ray (原版) | 1081 | 1080 | |
| Xray | 10809 | 10808 | 与 V2RayN 一致 |
| sing-box | 2080 | 2081 | 取决于 inbound 配置 |
| Shadowsocks | — | 1080 | 只有 socks |
| Hiddify | 12334 | 12335 | 版本不同有差异 |
| NekoRay / NekoBox | 2080 | 2081 | |
| Surge (macOS) | 6152 | 6153 | |
| Quantumult X (iOS/macOS) | 6152 | 6153 | |
| Privoxy | 8118 | — | 只有 http |

**注意**：很多客户端把 HTTP 和 SOCKS5 合并在一个 mixed 端口上（如 Clash 的 7890），
此时两种协议都能用，脚本会识别成 http（优先）但底层端口同样支持 socks5。

## 2. 有端口但 check 全超时

`status` 有输出，但 `check` 里代理列也超时。

**原因**：代理进程在，但节点过期、订阅失效，或规则把该域名 REJECT 了。

**处理**：

1. 让用户打开客户端面板确认节点延迟
2. 临时切「全局」模式验证——全局模式不经过分流规则
3. 全局能通、规则模式不通 → 是分流规则问题

## 3. 代理下返回 403 / 407

| 状态码 | 含义 | 处理 |
|---|---|---|
| 407 | 代理要求认证 | 若开了认证需写成 `http://user:pass@127.0.0.1:port` |
| 403 | 目标站点拒绝 | 可能是该站点识别了代理 IP，换节点 |

## 4. 只有某个域名不通

其余都正常，只有 github.com 或 pypi.org 挂。

**原因**：客户端分流规则把该域名指到了 DIRECT 或 REJECT。

**处理**：临时切全局模式验证。若全局可通，说明是规则问题。

## 5. 直连反而更快

代理耗时 > 直连耗时。

**处理**：**别硬套代理**。国内站点（gitee、阿里云镜像、npmmirror）走代理反而绕远路。
判断标准看 `check` 的对比结果，谁快用谁。

## 6. 探测到 SOCKS5 但某个工具报错

只认 HTTP 代理的工具（如部分老版本 npm、某些 GUI 工具）遇到纯 SOCKS 端口会失败。

**处理**：让用户在客户端里**同时开启 HTTP 端口**。Clash 系列通常默认就是 mixed 端口，
无需额外配置；纯 Shadowsocks 客户端则需要额外开一个 HTTP inbound。

## 7. 命令报「不是内部或外部命令」

Windows 下 `wrap` 输出的命令用了 POSIX 转义（`%q`），复制到 cmd.exe 里会出问题。

**处理**：在 Git Bash / WSL 里执行，或改用 `run` 子命令由脚本直接调用。

## 8. 代理生效但仍下载失败

**原因**：目标不是 HTTP 流量（如 git 的 SSH、docker 的 daemon 连接）。

参见 `references/tool-matrix.md` 的「完全不支持的工具」一节。

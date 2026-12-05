# 故障排查

按顺序排查，每一步都有明确的判断依据。

## 1. status 返回 no

```
PROXY_AVAILABLE=no
```

**原因**：Clash 没启动，或端口不在候选列表。

**处理**：

```bash
# 确认进程是否在跑（Windows）
tasklist | grep -i clash

# 看看 7890 有没有在监听
netstat -ano | grep LISTEN | grep 7890

# 端口非默认时手动指定
CLASH_PORTS=7897 bash scripts/clash.sh status
```

常见 Clash 客户端默认端口：

| 客户端 | 默认端口 |
|---|---|
| Clash for Windows | 7890 |
| Clash Verge / Verge Rev | 7897 |
| ClashX / ClashX Pro (macOS) | 7890 |
| Mihomo / Clash Meta | 7890 |
| V2RayN | 10808 (socks) / 10809 (http) |

## 2. 有端口但 check 全超时

`status` 有输出，但 `check` 里代理列也超时。

**原因**：Clash 进程在，但节点过期、订阅失效，或规则把该域名 REJECT 了。

**处理**：

1. 让用户打开 Clash 面板确认节点延迟
2. 临时切「全局」模式验证——全局模式绕过分流规则
3. 全局能通、规则模式不通 → 是分流规则问题

## 3. 代理下返回 403 / 407

| 状态码 | 含义 | 处理 |
|---|---|---|
| 407 | 代理要求认证 | Clash 一般不开认证；若开了需改成 `http://user:pass@127.0.0.1:port` |
| 403 | 目标站点拒绝 | 可能是该站点识别了代理 IP，换节点 |

## 4. 只有某个域名不通

其余都正常，只有 github.com 或 pypi.org 挂。

**原因**：Clash 分流规则把该域名指到了 DIRECT 或 REJECT。

**处理**：临时切全局模式验证。若全局可通，说明是规则问题，让用户检查 Clash 配置的 `rules` 段。

## 5. 直连反而更快

代理耗时 > 直连耗时。

**处理**：**别硬套代理**。国内站点（gitee、阿里云镜像、npmmirror）走代理反而绕远路。
判断标准看 `check` 的对比结果，谁快用谁。

## 6. 命令报「不是内部或外部命令」

Windows 下 `wrap` 输出的命令用了 POSIX 转义（`%q`），复制到 cmd.exe 里会出问题。

**处理**：在 Git Bash 里执行，或改用 `run` 子命令由脚本直接调用。

## 7. 代理生效但仍下载失败

**原因**：目标不是 HTTP 流量（如 git 的 SSH、docker 的 daemon 连接）。

参见 `references/tool-matrix.md` 的「完全不支持的工具」一节。

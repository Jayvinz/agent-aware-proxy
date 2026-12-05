---
name: proxy-accelerate
display_name: 本地代理加速
display_name_en: Local Proxy Accelerator
description: "本地代理加速技能。当下载、安装依赖、clone 仓库、拉取模型等操作变慢、超时或失败时自动使用；把本地 Clash/V2Ray 代理地址显式拼到命令行参数上（绝不写入全局配置），覆盖 npm/pnpm/yarn、pip/uv/conda、git、curl/wget、Docker、HuggingFace、Go/Rust/Flutter/Maven/Gradle 依赖与 Playwright/puppeteer 浏览器下载。触发词：下载慢、装不上、依赖装不下来、超时、代理、加速、翻墙、clash、走代理，以及 ETIMEDOUT/ECONNRESET/ECONNREFUSED/Connection was reset/Failed to fetch/Could not resolve host 等网络报错。端口自动探测，无需询问。不适用于：需要修改 daemon 级配置的 docker pull（应改用 Docker Desktop 的代理设置）。"
description_zh: 探测本地 Clash/V2Ray 代理并按各工具原生语法把代理显式拼进命令行，只注入不落盘；Clash 关闭时自动回落直连，不留任何全局配置副作用。
description_en: Detect the local Clash/V2Ray proxy and pass it explicitly on the command line per tool's own syntax. Inject-only, never writes global config; falls back to direct connection when the proxy is down.
examples_zh:
  - "npm install 卡住不动了，帮我加速"
  - "git clone 这个仓库一直超时"
  - "pip 装依赖特别慢，走一下代理"
examples_en:
  - "npm install is stuck, accelerate it"
  - "git clone keeps timing out"
  - "pip install is very slow, route it through the proxy"
version: 1.0.0
author: "Jayvinz"
license: MIT
tags:
  - network
  - proxy
  - clash
  - download
  - dependency
agent_created: true
---

# proxy-accelerate — 本地代理显式加速

用户机器常驻 Clash（实测 `127.0.0.1:7890`）。**端口自动探测，不要问用户。**

下文用 `$SKILL` 代指本技能所在目录，执行前先确定：

```bash
SKILL="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null)"   # 已知路径时直接写死
# 常见安装位置：
#   ~/.workbuddy/skills/proxy-accelerate
#   <项目>/.workbuddy/skills/proxy-accelerate
```

## 铁律：只注入，不落盘

**绝对禁止**修改任何全局配置：`~/.gitconfig`、`~/.npmrc`、`~/.config/pip/pip.ini`、
`~/.bashrc`、`~/.zshrc`、`~/.cargo/config.toml`、Docker daemon 配置。

原因：全局配置是一次性写死，Clash 一关**所有下载全挂**，这比慢更糟。
代理参数必须**随命令生灭**——拼在命令行上，或作为该进程的环境变量。

本技能**没有** persist / unpersist 这类子命令，也不应该有。

## 第一步：让 agent 感知代理状态

```bash
bash "$SKILL/scripts/clash.sh" status
```

输出（单行可解析）：

```
PROXY_AVAILABLE=yes PORT=7890 URL=http://127.0.0.1:7890 LATENCY=0.37s
```

不可用时输出 `PROXY_AVAILABLE=no`，退出码 1。**先看这一行再决定要不要注入。**

## 第二步：生成显式带代理参数的命令

```bash
bash "$SKILL/scripts/clash.sh" wrap <工具> [参数...]
```

`wrap` 按工具原生语法把代理**拼进命令行**，输出可直接粘贴。
加 `WRAP_PURE=1` 只输出命令本体（无注释），便于程序取用：

```bash
WRAP_PURE=1 bash "$SKILL/scripts/clash.sh" wrap npm install
# → npm install --proxy=http://127.0.0.1:7890 --https-proxy=http://127.0.0.1:7890
```

各工具实际生成形式：

| 工具 | 生成结果 |
|---|---|
| git | `git -c http.proxy=... -c https.proxy=... clone URL` |
| npm / pnpm | `npm install --proxy=... --https-proxy=...` |
| pip / pip3 | `pip install xxx --proxy http://...` |
| yarn | `yarn add xxx --proxy ... --https-proxy ...` |
| curl | `curl -x http://... URL` |
| wget | `wget -e use_proxy=yes -e https_proxy=... URL` |
| cargo | `cargo --config 'http.proxy="..."' ...` |
| 其他（uv/conda/go…） | `env HTTP_PROXY=... HTTPS_PROXY=... <命令>` |

完整对照见 `@references/tool-matrix.md`。

直接执行用 `run`，参数同上：

```bash
bash "$SKILL/scripts/clash.sh" run npm install
```

代理不可用时会自动降级为直连，不会让命令失败。

## 手动拼（当工具不在表里）

Bash 工具不保留 shell 状态，注入与执行必须写在同一条命令里：

```bash
HTTP_PROXY=http://127.0.0.1:7890 HTTPS_PROXY=http://127.0.0.1:7890 \
NO_PROXY=127.0.0.1,localhost,::1 npm install
```

## 什么情况该出手

用户说"慢/卡/超时/装不上"，或命令报 `ETIMEDOUT`、`ECONNRESET`、
`Failed to fetch`、`Could not resolve host` 时，**直接注入重跑，不要先解释**。

## 工具特例

- **Docker**：`docker pull` 不认命令行代理，也不读 shell 环境变量，只认 daemon 配置。
  这是唯一例外，属用户显式决策，先告诉用户再改。详见 `@references/tool-matrix.md`。
- **SSH 形式的 git**：`git@github.com:x/y.git` 完全不吃 HTTP 代理。
  **优先建议改用 HTTPS URL**（最简单），而不是去写 `~/.ssh/config` 的 ProxyCommand。
- **HuggingFace**：代理之外可加 `HF_ENDPOINT=https://hf-mirror.com` 双保险。
- **Go**：`GOPROXY=https://goproxy.cn,direct` 常常比代理更快。

## 诊断

```bash
bash "$SKILL/scripts/clash.sh" check
```

输出代理 vs 直连耗时。实测参考：HuggingFace、Docker Hub **直连超时**，
npm 0.39s vs 0.92s。顺手把这个对比给用户看，比讲原理有用。

## 排障

先读 `@references/troubleshooting.md`。最常见的三种：

1. `status` 返回 no → Clash 没开或端口非默认（Clash Verge 用 7897）
2. 有端口但 `check` 全超时 → 节点挂了，让用户切节点或开全局模式
3. 直连反而更快 → 别硬套代理

## 沙箱提示

WorkBuddy 会话本身可能已有内置代理（如 `HTTP_PROXY=127.0.0.1:49871`），
**它不是 Clash**。判断依据是目标站点通不通、快不快，不是环境变量有没有值。

## 语气

一句话说清走了哪个端口、快了多少即可，不要讲代理原理。

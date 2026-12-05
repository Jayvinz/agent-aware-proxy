---
name: agent-aware-proxy
display_name: 代理自动感知
display_name_en: Agent-Aware Proxy
description: "代理自动感知技能。自动探测本机正在运行的本地代理客户端（Clash / Clash Verge / Mihomo / V2Ray / V2RayN / Xray / sing-box / Shadowsocks / Hiddify / NekoRay / Surge / Quantumult X / Privoxy 等），识别其 HTTP 或 SOCKS5 端口，再把代理地址按各工具原生语法显式拼到命令行上（绝不写入全局配置）。当下载、安装依赖、clone 仓库、拉取模型、抓取网页、调用外部 API 等操作变慢、超时或失败时自动使用；覆盖 npm/pnpm/yarn、pip/uv/conda、git、curl/wget/aria2c/httpie、Docker、HuggingFace、Go/Rust/Flutter/Maven/Gradle 依赖与 Playwright/puppeteer 浏览器下载。触发词：下载慢、下载文件、下不动、装不上、依赖装不下来、超时、卡住、转半天、抓网页、调 API、请求失败、代理、加速、翻墙、clash、v2ray、socks、走代理、pip 卡住、gradle 同步慢，以及 ETIMEDOUT/ECONNRESET/ECONNREFUSED/Connection was reset/Failed to fetch/Could not resolve host 等网络报错。端口与代理类型全自动探测，无需询问用户。不适用于：需要修改 daemon 级配置的 docker pull（应改用 Docker Desktop 的代理设置），以及 ssh/scp/rsync 这类 TCP 层直连工具（HTTP 代理无效）。"
description_zh: 自动探测本机任一常见代理客户端及其 HTTP/SOCKS5 端口，按各工具原生语法把代理显式拼进命令行；只注入不落盘，代理关闭时自动回落直连，不留任何全局配置副作用。
description_en: Auto-detect any common local proxy client (Clash, V2Ray, Xray, sing-box, Shadowsocks, Surge, and more) plus its HTTP or SOCKS5 port, then pass the proxy explicitly on the command line per tool's own syntax. Inject-only, never writes global config.
examples_zh:
  - "pip install 卡在 Collecting 半天不动，帮我加速"
  - "Gradle 同步依赖下了很久还没完"
  - "用 curl 下个文件老是超时"
  - "wget 下载速度只有几十 K，能不能走代理"
  - "调 GitHub API 一直连不上"
  - "npm install 装不下来，一直超时"
  - "我开了代理，但 pip 还是很慢"
examples_en:
  - "pip install hangs on Collecting, speed it up"
  - "Gradle dependency sync is taking forever"
  - "curl downloads keep timing out"
  - "wget is crawling at 50 KB/s, can it use my proxy"
  - "GitHub API calls keep failing to connect"
  - "npm install keeps timing out"
  - "I have a proxy running but pip is still slow"
version: 1.2.0
author: "Jayvinz"
license: MIT
tags:
  - network
  - proxy
  - clash
  - v2ray
  - socks5
  - download
  - dependency
agent_created: true
---

# agent-aware-proxy — 代理自动感知

自动识别本机正在运行的代理客户端，把代理地址**显式拼到命令行上**。
**端口和代理类型都自动探测，不要问用户。**

下文用 `$SKILL` 代指本技能所在目录：

```bash
SKILL=~/.workbuddy/skills/agent-aware-proxy          # 常见安装位置
# SKILL=<项目>/.workbuddy/skills/agent-aware-proxy
```


## 铁律：只注入，不落盘

**绝对禁止**修改任何全局配置：`~/.gitconfig`、`~/.npmrc`、`~/.config/pip/pip.ini`、
`~/.bashrc`、`~/.zshrc`、`~/.cargo/config.toml`、Docker daemon 配置。

原因：全局配置是一次性写死，代理一关**所有下载全挂**，这比慢更糟。
代理参数必须**随命令生灭**——拼在命令行上，或作为该进程的环境变量。

本技能**没有** persist / unpersist 这类子命令，也不应该有。

## 第一步：感知代理状态

```bash
bash "$SKILL/scripts/proxy.sh" status
```

输出单行可解析，同时告诉你**哪款客户端、什么类型、哪个端口**：

```
PROXY_AVAILABLE=yes TYPE=http HOST=127.0.0.1 PORT=7890 URL=http://127.0.0.1:7890 CLIENT=Clash_Verge LATENCY=545ms SOURCE=cached
```

不可用时输出 `PROXY_AVAILABLE=no`，退出码 1。**先看这一行再决定要不要注入。**

探测顺序是 HTTP 优先、SOCKS5 兜底：

| 类型 | 候选端口（按优先级） |
|---|---|
| HTTP | 7890, 7897, 7891, 10809, 1081, 2080, 8888, 8118, 6152, 20171, 8080, 1080 |
| SOCKS5 | 7891, 10808, 1080, 7898, 6153, 2081, 7897, 7890 |

每个端口都要通过**真实出网请求**才被采纳，所以"端口开着但不是代理"不会被误判。
HTTP 探测失败会重试一次，避免偶发超时把 mixed 端口误判成 SOCKS。

自定义端口：`PROXY_HTTP_PORTS=7890 $0 status`，SOCKS5 对应 `PROXY_SOCKS_PORTS`。

## 结果缓存（重要）

**探测一次约 0.5–1.5s，不要在同一会话里反复探测。** 探测结果会自动缓存 5 分钟：

| 行为 | 表现 |
|---|---|
| 冷启动（首次） | `SOURCE=live`，耗时约 0.5–1.5s |
| 命中缓存 | `SOURCE=cached`，耗时约 0.2s |
| 缓存端口已关闭 | 缓存自动作废，重新探测 |

缓存失效条件：超过 TTL（默认 300s）、端口不再监听、`cache clear`。

控制手段：

```bash
PROXY_CACHE_TTL=0  ... # 本次禁用缓存
PROXY_NO_CACHE=1   ... # 本次强制重新探测
bash "$SKILL/scripts/proxy.sh" cache show   # 看缓存内容
bash "$SKILL/scripts/proxy.sh" cache clear  # 清空缓存
```

### 同一会话内复用

拿到一次结果后，可以把代理写进**当前 shell 的环境变量**，后续命令免探测：

```bash
eval "$(bash "$SKILL/scripts/proxy.sh" env)"    # export HTTP_PROXY=...
npm install && pip install -r req.txt           # 都自动走代理
```

PowerShell 用 `env ps`。**注意这是当前进程的环境变量，不是全局配置**，
关掉终端即消失，也不会影响其他程序。

## 第二步：生成显式带代理参数的命令

```bash
bash "$SKILL/scripts/proxy.sh" wrap <工具> [参数...]
```

`wrap` 按工具原生语法把代理**拼进命令行**，输出可直接粘贴。
加 `WRAP_PURE=1` 只输出命令本体（无注释），便于程序取用：

```bash
WRAP_PURE=1 bash "$SKILL/scripts/proxy.sh" wrap pip install -r requirements.txt
# → pip install -r requirements.txt --proxy http://127.0.0.1:7890
```

各工具实际生成形式（HTTP 代理时）：

| 工具 | 生成结果 |
|---|---|
| git | `git -c http.proxy=... -c https.proxy=... clone URL` |
| npm / pnpm | `npm install --proxy=... --https-proxy=...` |
| pip / pip3 | `pip install xxx --proxy http://...` |
| yarn | `yarn add xxx --proxy ... --https-proxy ...` |
| curl | `curl -x http://... URL`（下载、抓页面、调 API 都用它） |
| wget | `wget -e use_proxy=yes -e http_proxy=... -e https_proxy=... URL` |
| aria2c | `aria2c --all-proxy=http://... URL` |
| httpie / xh | `http --proxy=http:http://... --proxy=https:http://... URL` |
| gradle / gradlew / mvn | `gradle -Dhttps.proxyHost=... -Dhttps.proxyPort=... build` |
| cargo | `cargo --config 'http.proxy="..."' ...` |
| 其他（uv/conda/go…） | `env HTTP_PROXY=... http_proxy=... <命令>`（大小写各导一份） |

完整对照见 `@references/tool-matrix.md`。

直接执行用 `run`，参数同上：

```bash
bash "$SKILL/scripts/proxy.sh" run npm install
```

代理不可用时会自动降级为直连，不会让命令失败。

## 普通文件下载与网页访问

`curl` / `wget` / `aria2c` 这类不叫"装依赖"、但同样吃代理的需求，都在覆盖范围内：

```bash
bash "$SKILL/scripts/proxy.sh" run curl -L -o model.bin https://example.com/model.bin
bash "$SKILL/scripts/proxy.sh" run curl -s https://api.github.com/repos/x/y
bash "$SKILL/scripts/proxy.sh" run aria2c -x 8 https://example.com/big.iso
```

有三个容易踩的点，脚本已处理：

- **wget 不支持 SOCKS5**。把 `socks5://` 塞进 `http_proxy`，wget 不报错也不用它，
  **静默回落直连**。脚本检测到 SOCKS 端口时会直接提示改用 `curl --socks5-hostname`。
- **aria2c 不读环境变量**，只认 `--all-proxy`。
- **Go 系工具不接受 `HTTP_PROXY=socks5://`**，会报 `unsupported protocol scheme`。
  所以 SOCKS 场景只导 `ALL_PROXY`。

## SOCKS5 场景

探测到 SOCKS5 时代码会自动换语法，无需你判断：

| 工具 | SOCKS5 生成结果 |
|---|---|
| git | `git -c http.proxy=socks5h://127.0.0.1:PORT ...`（`h` 让代理解析 DNS） |
| curl | `curl --socks5-hostname 127.0.0.1:PORT URL` |
| aria2c | `aria2c --all-proxy=socks5://127.0.0.1:PORT URL` |
| npm / pip / yarn | `--proxy=socks5://127.0.0.1:PORT` |
| wget | 原样输出 + 警告改用 curl（wget 本身不支持 socks） |
| 其他 | 只导 `ALL_PROXY`/`all_proxy`，不塞 `HTTP_PROXY` |

只认 HTTP 代理的工具遇到纯 SOCKS 端口会失败。此时提示用户让客户端**同时开启 HTTP 端口**
（Clash 系列的 7890 通常是 mixed 端口，两种协议都吃）。

## 手动拼（当工具不在表里）

Bash 工具不保留 shell 状态，注入与执行必须写在同一条命令里：

```bash
HTTP_PROXY=http://127.0.0.1:7890 HTTPS_PROXY=http://127.0.0.1:7890 \
NO_PROXY=127.0.0.1,localhost,::1 npm install
```

## 什么情况该出手

用户说"慢/卡/超时/装不上/转半天"，或命令报 `ETIMEDOUT`、`ECONNRESET`、
`Failed to fetch`、`Could not resolve host` 时，**直接注入重跑，不要先解释**。

高频场景与其真实卡点：

| 用户描述 | 实际卡点 |
|---|---|
| "pip 卡在 Collecting" | PyPI 直连超时 |
| "Gradle 同步依赖转半天" | Maven Central / Google Maven 拉不动 |
| "npm install 装不下来" | registry 握手慢 |
| "模型下载老失败" | HuggingFace 连不上 |
| "docker pull 卡住" | Docker Hub 被阻断，需改 daemon 配置 |

## 工具特例

- **Gradle wrapper 的硬限制**：`-D` 系统属性由 JVM 读取，而 `./gradlew` 需要先下载
  Gradle 发行版才能启动 JVM——那一步 `-D` 根本传不进去。
  **依赖解析用 `wrap`，wrapper 下载用 `env`**：

  ```bash
  eval "$(bash "$SKILL/scripts/proxy.sh" env)"   # 先导出，覆盖 wrapper 下载
  ./gradlew assembleDebug                        # 依赖解析也一并走代理
  ```

  环境变量一次覆盖两个阶段，比只加 `-D` 更省事。用户在 Android 项目里说
  "同步半天"时优先用这条。
- **Docker**：`docker pull` 不认命令行代理，也不读 shell 环境变量，只认 daemon 配置。
  这是唯一例外，属用户显式决策，先告诉用户再改。详见 `@references/tool-matrix.md`。
- **SSH 形式的 git**：`git@github.com:x/y.git` 完全不吃 HTTP 代理。
  **优先建议改用 HTTPS URL**（最简单），而不是去写 `~/.ssh/config` 的 ProxyCommand。
- **HuggingFace**：代理之外可加 `HF_ENDPOINT=https://hf-mirror.com` 双保险。
- **Go**：`GOPROXY=https://goproxy.cn,direct` 常常比代理更快。

## 诊断

```bash
bash "$SKILL/scripts/proxy.sh" check
```

输出客户端名、代理类型、以及代理 vs 直连耗时。实测参考：HuggingFace、Docker Hub
**直连超时**，npm 0.39s vs 0.92s。顺手把这个对比给用户看，比讲原理有用。

## 排障

先读 `@references/troubleshooting.md`。最常见的三种：

1. `status` 返回 no → 代理软件没开，或端口不在候选列表（用 `PROXY_HTTP_PORTS` 指定）
2. 有端口但 `check` 全超时 → 节点挂了，让用户切节点或开全局模式
3. 直连反而更快 → 别硬套代理

## 沙箱提示

WorkBuddy 会话本身可能已有内置代理（如 `HTTP_PROXY=127.0.0.1:49871`），
**它不是用户自己的代理**。判断依据是目标站点通不通、快不快，不是环境变量有没有值。

## 语气

一句话说清"识别到什么客户端、走了哪个端口、快了多少"即可，不要讲代理原理。

---
name: agent-aware-proxy
display_name: 代理自动感知
display_name_en: Agent-Aware Proxy
description: "当下载慢、下载文件、下不动、装不上、依赖装不下来、超时、卡住、转半天、抓网页或调 API 失败时使用。自动探测本机代理客户端（Clash/V2Ray/sing-box/Shadowsocks/Surge 等 13 种）的 HTTP 或 SOCKS5 端口，按各工具原生语法把代理显式拼到命令行，绝不写全局配置；覆盖 npm/pnpm/yarn、pip/uv/conda、git、curl/wget/aria2c/httpie、HuggingFace、Go/Rust/Maven/Gradle 与 Playwright 下载。大文件用 fetch 子命令：先直连开工，慢了自动中止并换代理断点续传，不预先测速、不误判。触发词：代理、加速、走代理、网络慢、外网访问慢、clash、v2ray、socks、请求失败、pip 卡住、gradle 同步慢，以及 ETIMEDOUT/ECONNRESET/ECONNREFUSED/Failed to fetch/Could not resolve host 等网络报错。端口与类型全自动探测，无需询问。仅检测本机已运行的代理服务并注入参数，不提供节点、不修改系统设置。不适用于：docker pull（需改 daemon）、ssh/scp/rsync（TCP 直连）。"
description_zh: 自动探测本机任一常见代理客户端及其 HTTP/SOCKS5 端口，按各工具原生语法把代理显式拼进命令行；只注入不落盘，代理关闭时自动回落直连。
description_en: Auto-detect any common local proxy client (Clash, V2Ray, sing-box, Shadowsocks, Surge, and more) plus its HTTP or SOCKS5 port, then pass the proxy explicitly on the command line. Inject-only, never writes global config.
version: 1.6.7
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

下文用 `$SKILL` 代指本技能所在目录。按你的 Agent 实际加载技能的位置设置，例如：

```bash
SKILL=<技能安装目录>/agent-aware-proxy
```

## 调用约定：一律 `env bash`，不用裸 `bash`

调用脚本统一写成 `env bash "$SKILL/scripts/proxy.sh" ...`；脚本带可执行位时也可以直接
`"$SKILL/scripts/proxy.sh" ...`。**不要**用裸 `bash`、`sh` 或 `source` 去调它。

原因：有些宿主（如 omp）的 Shell Visualization 会把裸 `bash <脚本文件>` 认成被跟踪的
子脚本，把整份 `proxy.sh` 展开成几百行伪代码刷在终端里——那不是脚本的输出，也不代表出错，
但每次调用都会刷屏，而且带这种跟踪单元的 trace 不会被持久化。`env bash` 与直接执行走的
是普通子进程，只显示一行命令本身，功能与退出码完全一样。

## 铁律：只注入，不落盘

**绝对禁止**修改任何全局配置——包括但不限于：各包管理器的用户级配置、shell 启动脚本
（bash/zsh profile）、版本管理工具的全局配置，以及 Docker daemon 配置。

原因：全局配置是一次性写死，代理一关**所有下载全挂**，这比慢更糟。
代理参数必须**随命令生灭**——拼在命令行上，或作为该进程的环境变量。

本技能**不含** persist / unpersist 这类子命令，也不要新增。

本技能**只读进程列表与本机端口**，不读写任何上述配置文件。

## 安全边界

本技能是**纯本地只读工具**，行为范围如下：

| 项 | 实际行为 |
|---|---|
| 网络 | 只向固定探测靶（默认 `cp.cloudflare.com`，可配置）发 HEAD/GET 请求以验证端口，**不上传任何数据** |
| 读取 | 只读进程列表、本机端口连通性、自身缓存文件 |
| 写入 | 只写本技能自己的缓存目录（一行纯文本，内容是「端口 + 延迟」，无任何凭据） |
| 修改系统 | **无**。不改注册表、不改系统网络设置、不改任何全局配置 |
| 下载执行 | **无**。不拉取任何远程脚本、不在运行时下载代码 |
| 凭据 | **不涉及**。不读取、不保存、不传输任何账号密码或密钥 |

**不提供代理服务本身**：技能只检测本机**已经运行**的代理客户端并为其注入参数，
不含任何节点、订阅或网络接入能力。用户没有自建或已购代理服务时，本技能无事可做。

文中出现的 `eval "$(env bash ... proxy.sh env)"` 是标准的 shell 变量导入写法，
`$(...)` 的输出来自本地脚本自身，不含外部输入，也不存在远程命令执行路径。

## 第一步：感知代理状态

```bash
env bash "$SKILL/scripts/proxy.sh" status
```

输出单行可解析，同时给出**客户端、类型、端口**三项信息：

```
PROXY_AVAILABLE=yes TYPE=http HOST=127.0.0.1 PORT=7890 URL=http://127.0.0.1:7890 CLIENT=Clash_Verge LATENCY=545ms SOURCE=cached
```

不可用时输出 `PROXY_AVAILABLE=no`，退出码 1。**先看这一行再决定要不要注入。**

两种 `no` 要分开处理：

| 首行 | 含义 | 该怎么办 |
|---|---|---|
| `PROXY_AVAILABLE=no` | 代理没启动，或端口不在候选列表 | 让用户开客户端；或 `PROXY_HTTP_PORTS=...` 指定端口 |
| `PROXY_AVAILABLE=no REASON=no-curl` | 环境里没有 `curl`，探测根本没法进行 | **不是代理的问题**，装 curl，别去查网络 |

遇到 `REASON=no-curl` 就不要再重试、也不要改端口去试，装完 `curl` 再跑一次即可。

探测顺序是 HTTP 优先、SOCKS5 兜底：

| 类型 | 候选端口（按优先级） |
|---|---|
| HTTP | 7890, 7897, 7891, 10809, 1081, 2080, 8888, 8118, 6152, 12334, 20171, 8080, 1080 |
| SOCKS5 | 7891, 10808, 1080, 7898, 6153, 2081, 12335, 7897, 7890 |

每个端口都要通过**真实出网请求**才被采纳，所以"端口开着但不是代理"不会被误判：
探测拿到 4xx 时不算数，还会再用 CONNECT 确认一次——真代理支持 CONNECT，本机那些
dev server / Jupyter（8080、8888 都在候选表里）只会回"不支持这个方法"。
HTTP 探测失败会重试一次，避免偶发超时把 mixed 端口误判成 SOCKS。

自定义端口：`PROXY_HTTP_PORTS=7890 env bash "$SKILL/scripts/proxy.sh" status`，SOCKS5 对应 `PROXY_SOCKS_PORTS`。

## 结果缓存（重要）

**探测一次约 0.5–2s，不要在同一会话里反复探测。** 结果自动缓存 5 分钟：
首次 `SOURCE=live`，之后 `SOURCE=cached`（约 0.2s）。缓存里的端口若已停止监听，
自动作废重探——不会出现"代理关了技能还以为能用"。

失效条件：超过 TTL（默认 300s）、端口不再监听、`cache clear`。控制手段：

```bash
PROXY_CACHE_TTL=0  ... # 本次禁用缓存
PROXY_NO_CACHE=1   ... # 本次强制重探（且不写缓存）
env bash "$SKILL/scripts/proxy.sh" cache show   # 看缓存内容
env bash "$SKILL/scripts/proxy.sh" cache clear  # 清空缓存
```

### 同一会话内复用

拿到一次结果后，可以把代理写进**当前 shell 的环境变量**，后续命令免探测：

```bash
eval "$(env bash "$SKILL/scripts/proxy.sh" env)"    # export HTTP_PROXY=...
npm install && pip install -r req.txt           # 都自动走代理
```

PowerShell 用 `env ps`。**注意这是当前进程的环境变量，不是全局配置**，
关掉终端即消失，也不会影响其他程序。

## 第二步：生成显式带代理参数的命令

```bash
env bash "$SKILL/scripts/proxy.sh" wrap <工具> [参数...]
```

`wrap` 按工具原生语法把代理**拼进命令行**，输出可直接粘贴。
加 `WRAP_PURE=1` 只输出命令本体（无注释），便于程序取用：

```bash
WRAP_PURE=1 env bash "$SKILL/scripts/proxy.sh" wrap pip install -r requirements.txt
# → pip install -r requirements.txt --proxy http://127.0.0.1:7890
```

支持的工具有 git、npm/pnpm/yarn、pip、cargo、gradle/mvn、curl、wget、aria2c、
httpie/xh，其余走环境变量兜底。**各工具的具体生成形式与 SOCKS5 变体见
`@references/tool-matrix.md`**，需要核对语法时再读。

直接执行用 `run`，参数同上：

```bash
env bash "$SKILL/scripts/proxy.sh" run npm install
```

代理不可用时会自动降级为直连，不会让命令失败。

## 下载大文件：用 fetch，它会自己换路

**不要先测速再决定走不走代理。** 直接下真东西，慢了它自己换：

```bash
env bash "$SKILL/scripts/proxy.sh" fetch <URL> [输出文件]
```

它的行为是这样一条时间线：

1. 先直连开工。**快的时候和普通下载毫无区别，零额外开销**，不会为了判断白白等几秒。
2. 同时按文件大小算时间预算（默认 20 秒内该下完）。连续 4 秒达不到所需速度，
   就判定"这条路过不去"，**立刻中止**，而不是硬等到预算耗尽。
3. 换成代理，用 `-C -` **从断点续传**——已经下的字节不重下。
4. 结束输出 `FETCH=ok VIA=proxy|direct`，并校验字节数与远端大小一致。

真实数字（128.7MB 的 Gradle 发行包，SHA-256 与官方一致）：

| 走法 | 结果 |
|---|---|
| 纯直连（不加任何东西） | 卡在 ~40KB/s，几分钟下不完 |
| 纯代理 | 约 30 秒 |
| `fetch` | 6 秒发现直连太慢 → 换代理 → **共 14 秒** |

为什么不用「先 ping 一下」或「先下 1KB 试试」：小请求通不代表大文件能下。
下面的对比是实测的——HEAD 请求 0.98 秒正常返回 200，但真正下载 5 秒只拿到 0.9MB：

| 方式 | 5 秒拿到 |
|---|---|
| 直连 | 0.9 MB |
| 走代理 | 84 MB |

同理**不要用域名/IP 归属地判断**。实测一个境外域名解析到国内 IP 却完全连不通，
反过来国内镜像也可能比代理快。判据只能是"真实下载时哪条路更快"。

可调参数：`PROXY_FETCH_MAX_SECS`（预算秒数）、`PROXY_FETCH_MIN_SPEED`
（小文件兜底速度）、`PROXY_FETCH_STALL_SECS`（连续多久算慢）、
`PROXY_FETCH_NO_PROXY=1`（只直连不换路）。

## 下载过程不归你管时：用 race

`./gradlew`、`npm install`、`pip install` 这些会自己下载，脚本插不进手，
只能事前给个建议。这时用 `race`，它让两条路各下一小段真实数据，谁快用谁：

```bash
env bash "$SKILL/scripts/proxy.sh" race <URL>
# RACE=proxy HOST=services.gradle.org DIRECT=12KB/s VIA=4.3MB/s
```

代价是要花几秒测速。**能接管下载就用 `fetch`，不要用 `race`。**

## 普通文件下载与网页访问

`curl` / `wget` / `aria2c` 这类不叫"装依赖"、但同样吃代理的需求，都在覆盖范围内：

```bash
env bash "$SKILL/scripts/proxy.sh" run curl -L -o model.bin https://example.com/model.bin
env bash "$SKILL/scripts/proxy.sh" run curl -s https://api.github.com/repos/x/y
env bash "$SKILL/scripts/proxy.sh" run aria2c -x 8 https://example.com/big.iso
```

三个已知陷阱**脚本已内部处理**，无需人工处理：

- wget 无 SOCKS5 支持，遇到 SOCKS 端口会改提示用 curl
- aria2c 不读环境变量，只用 `--all-proxy`
- Go 系工具不接受 `HTTP_PROXY=socks5://`，SOCKS 场景只导 `ALL_PROXY`

遇到这几条的细节与手工写法，见 `@references/tool-matrix.md` 的「下载与接口访问」一节。

## SOCKS5 场景

探测到 SOCKS5 时代码自动换语法（git 用 `socks5h://` 让代理解析 DNS、curl 用
`--socks5-hostname`、其余 `--proxy=socks5://`），无需人工判断；wget 会原样输出并
警告改用 curl。

只认 HTTP 代理的工具遇到纯 SOCKS 端口会失败。此时提示用户让客户端**同时开启 HTTP 端口**
（Clash 系列的 7890 通常是 mixed 端口，两种协议都吃）。

只走 TCP 的工具（ssh/scp/rsync）不吃任何代理变量，见下方「工具特例」。兜底分支只导
`ALL_PROXY`/`all_proxy`，不塞 `HTTP_PROXY`。

## 手动拼（当工具不在表里）

Bash 工具不保留 shell 状态，注入与执行必须写在同一条命令里：

```bash
HTTP_PROXY=http://127.0.0.1:7890 HTTPS_PROXY=http://127.0.0.1:7890 \
NO_PROXY=127.0.0.1,localhost,::1 npm install
```

## 什么情况该出手

用户说"慢/卡/超时/装不上/转半天"，或命令报 `ETIMEDOUT`、`ECONNRESET`、
`Failed to fetch`、`Could not resolve host` 时，**直接注入重跑，不要先解释**。

## 工具特例

- **Gradle**：`-D` 只作用于已启动的 JVM，而 `./gradlew` 要先下载发行版才能起 JVM，
  那一步 `-D` 无效。**依赖解析用 `wrap`，wrapper 下载用 `env`**；拿不准就直接用这条，
  它同时覆盖两个阶段：`eval "$(env bash "$SKILL/scripts/proxy.sh" env)"` 然后 `./gradlew assembleDebug`。
  Android 项目说"同步半天"时优先用这条。原理见 `@references/tool-matrix.md`。
- **Docker**：`docker pull` 不认命令行代理，也不读环境变量，只认 daemon 配置。
  这是唯一例外，属用户显式决策，先告知再改。详见 `@references/tool-matrix.md`。
- **SSH 形式的 git**：`git@github.com:x/y.git` 不吃 HTTP 代理。**优先建议换 HTTPS URL**，
  不要引导用户去改 SSH 客户端的 ProxyCommand 配置。
- **HuggingFace**：可叠加 `HF_ENDPOINT=https://hf-mirror.com`。
- **Go**：`GOPROXY=https://goproxy.cn,direct` 常常比代理更快。

## 诊断

```bash
env bash "$SKILL/scripts/proxy.sh" check
```

输出客户端名、代理类型、代理 vs 直连耗时。实测参考：HuggingFace **直连超时**，
npm 0.39s vs 0.92s。顺手把对比给用户看，比讲原理有用。注意 Docker Hub 那行只代表
registry 可达性，`docker pull` 仍须 daemon 配置。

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

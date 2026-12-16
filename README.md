<img src="assets/agent-aware-proxy-icon-512.png" width="96" alt="agent-aware-proxy icon">

# agent-aware-proxy

**自动找出你本机正在跑的代理，把代理参数显式拼进每一条命令。**

支持 Clash Verge、Mihomo、V2RayN、sing-box、Shadowsocks、Surge 等 13 种客户端 ·
HTTP 与 SOCKS5 双协议 · 10 个子命令 · 支持 pip / npm / git / Gradle / Maven / curl 等 20+ 种工具

> **核心承诺：只注入，不落盘。**
> 绝不写 `~/.gitconfig`、`~/.npmrc`、`pip.ini`、`~/.cargo/config.toml` 或 shell profile。
> 代理参数随命令生灭——代理关了，你的项目不会跟着一起坏。

[English](README.en.md) · [安装](#安装) · [用法](#用法) · [支持范围](#支持范围) · [它不做的事](#三件它故意不做的事)

---

## 问题

你每次都要跟 Agent 重复同一句话：*"我本地有代理，加速一下下载。"*
每个新会话、每次 `pip install` 卡在 `Collecting`、每次 Gradle 同步转半天。

最直觉的解法——把代理写进全局配置——是**陷阱**。代理一关，所有项目的下载全挂，
报错还很难懂（`ECONNREFUSED`），结果比原来更糟。

第二个常被忽略的问题：**不是所有人都用 Clash。** 有人跑 V2RayN 的 10809，有人用
Shadowsocks 只有 SOCKS5 端口，有人用 sing-box 的 2080。写死 `7890` 只覆盖一种客户端。

## 它怎么做

```
① 按进程名识别客户端        ② 用真实出网请求验证端口        ③ 按工具原生语法注入
   verge-mihomo → Clash      cp.cloudflare.com 返回 204        pip ... --proxy http://...
```

第 ② 步很关键：光看端口开着不够，**必须真的能出网**才算数。所以"端口开着但不是代理"
不会被误判——拿到 4xx 只算"可疑"，还会再用 CONNECT 确认一次（真代理支持 CONNECT，
本机 dev server / Jupyter 只会回"不支持这个方法"）。节点挂掉也会被发现。

探测结果缓存 5 分钟（见[探测与缓存](#探测与缓存)），同一会话里不会反复探。

## 安装

### 让 Agent 自己装

把下面这段直接发给你的 Agent：

> 请帮我安装 agent-aware-proxy 技能：克隆仓库
> https://github.com/Jayvinz/agent-aware-proxy ，然后把 `skills/agent-aware-proxy/`
> 目录复制到你这个 Agent 加载用户级 `SKILL.md` 技能的位置（父目录不存在就创建）。
> 装完后确认 SKILL.md 存在于该路径，并把路径告诉我。

### 手动安装

```bash
git clone https://github.com/Jayvinz/agent-aware-proxy.git
cp -r agent-aware-proxy/skills/agent-aware-proxy <你的技能目录>/
```

Windows（PowerShell）：

```powershell
git clone https://github.com/Jayvinz/agent-aware-proxy.git
Copy-Item -Recurse agent-aware-proxy\skills\agent-aware-proxy <你的技能目录>\
```

`<你的技能目录>` 是 Agent 扫描 `SKILL.md` 格式技能的那个文件夹。不确定在哪，直接问它：
"你从哪里加载技能？"

### WorkBuddy 图形界面安装（推荐，免命令行）

<img src="assets/workbuddy-gui-install.png" alt="WorkBuddy 技能面板：左侧「专家·技能·连接器」，顶部「技能」标签，搜索 Agent-Aware Proxy 后点卡片右侧的加号安装">

搜索 `Agent-Aware Proxy`，点卡片右侧的 **＋** 即可。装完即生效，之后在对话里说
"下载好慢"或"pip 装不上"就会自动调用。

> 列表数据来自 SkillHub，刚发布的版本可能需要一点时间才显示出来。

### 验证安装

```bash
SKILL=~/.workbuddy/skills/agent-aware-proxy   # 换成你的实际安装路径
env bash "$SKILL/scripts/proxy.sh" status
```

期望输出：

```
PROXY_AVAILABLE=yes TYPE=http HOST=127.0.0.1 PORT=7890 URL=http://127.0.0.1:7890 CLIENT=Clash_Verge LATENCY=371ms SOURCE=live
```

> 示例统一写 `env bash` 而不是裸 `bash`：有的宿主（如 omp）的 Shell Visualization 会把
> `bash <脚本文件>` 当成被跟踪的子脚本，把整份脚本展开成几百行伪代码刷屏。`env bash` 走的是
> 普通子进程，只显示一行命令，功能和退出码不变。直接执行 `"$SKILL/scripts/proxy.sh"` 也行。

| 字段 | 含义 |
|---|---|
| `TYPE` | `http` 或 `socks5` |
| `CLIENT` | 识别到的客户端名，空格以下划线表示（`Clash_Verge` = Clash Verge） |
| `SOURCE` | `live` 首次探测 / `cached` 命中缓存 |
| `LATENCY` | 探测往返耗时 |

拿到 `PROXY_AVAILABLE=no` 且退出码 1，说明代理没启动或端口不在候选列表——见
[troubleshooting.md](skills/agent-aware-proxy/references/troubleshooting.md)。

## 用法

### 命令一览

```bash
SKILL=~/.workbuddy/skills/agent-aware-proxy
```

| 子命令 | 输出 | 什么时候用 |
|---|---|---|
| `status` | 单行 `KEY=VALUE` | **Agent 感知入口，先跑这个** |
| `client` | 客户端名 | 只想确认"检测到了什么" |
| `url` | 代理 URL | 传给不认识代理的工具，自己拼 |
| `env [shell\|ps]` | `export ...` 语句 | `eval` 后整个 shell 会话复用，免重复探测 |
| `wrap <工具> ...` | 可粘贴的完整命令 | 需要看到或复制实际命令 |
| `run <命令> ...` | 直接执行 | 不关心语法，只要它跑起来 |
| `fetch <URL> [文件]` | 下载结果 | **下大文件，慢了自动换代理** |
| `race <URL>` | 该走哪条路的建议 | 下载由别的程序管（如 `./gradlew`） |
| `check` | 代理 vs 直连耗时表 | 证明代理确实更快 |
| `cache [show\|clear]` | 缓存内容 / 清空 | 排查"为什么它说没代理" |

不带参数执行等价于 `status`。

### 下大文件：`fetch` 会自己换路

这是整个项目里最实用的一条。**不用先测速再决定**，直接下，慢了它自己切：

```bash
env bash "$SKILL/scripts/proxy.sh" fetch https://services.gradle.org/distributions/gradle-9.9.3-bin.zip
```

实际时间线（128.7MB，SHA-256 与官方一致）：

| 走法 | 结果 |
|---|---|
| 纯直连 | 卡在 ~40KB/s，几分钟下不完 |
| 纯代理 | 约 30 秒 |
| `fetch` | 6 秒发现直连太慢 → 换代理续传 → **共 14 秒** |

快的时候它和普通下载完全没有区别：不预赛、不预热、不额外等待。只有真的慢了才多花那几秒。

### 为什么不做"先 ping 一下"或"先下 1KB 试试"

因为**小请求通不代表大文件能下**。实测同一个 URL：

| 探测方式 | 结论 |
|---|---|
| HEAD 请求 | 0.98 秒返回 200，看起来完全正常 |
| 真下载 5 秒 | 只拿到 0.9MB |

用域名/IP 归属地判断同样不可靠：实测有境外域名解析到国内 IP 却完全连不通，
也有国内镜像比走代理还快。唯一的判据只能是「真实下载时哪条路更快」。

### 下载过程不归你管时：`race`

`./gradlew`、`npm install`、`pip install` 这些自己会去下载，脚本插不进手，
只能事前给建议。`race` 让两条路各下一小段真实数据，谁快用谁：

```bash
env bash "$SKILL/scripts/proxy.sh" race https://services.gradle.org/distributions/gradle-9.9.3-bin.zip
# RACE=proxy HOST=services.gradle.org DIRECT=12KB/s VIA=4.3MB/s
```

代价是要花几秒测速，所以**能接管下载就用 `fetch`**。

### 典型场景

**装依赖**——用 `run` 最省事，它自动套对该工具的语法：

```bash
env bash "$SKILL/scripts/proxy.sh" run pip install -r requirements.txt
env bash "$SKILL/scripts/proxy.sh" run npm install
env bash "$SKILL/scripts/proxy.sh" run git clone https://github.com/x/y.git
```

**下文件 / 抓网页 / 调 API**——同样是 `run`，不只是"装依赖"：

```bash
env bash "$SKILL/scripts/proxy.sh" run curl -L -o model.bin https://example.com/model.bin
env bash "$SKILL/scripts/proxy.sh" run curl -s https://api.github.com/repos/x/y
env bash "$SKILL/scripts/proxy.sh" run aria2c -x 8 https://example.com/big.iso
```

**一整个会话都走代理**——导出环境变量，后续命令免探测：

```bash
eval "$(env bash "$SKILL/scripts/proxy.sh" env)"     # PowerShell 用 env ps
npm install && pip install -r req.txt && cargo build
```

> 这是**当前进程**的环境变量，不是全局配置。关掉终端即消失，不影响其他程序。

**只看命令不执行**——`wrap` 输出可直接粘贴：

```bash
env bash "$SKILL/scripts/proxy.sh" wrap gradle assembleDebug
# → gradle -Dhttp.proxyHost=127.0.0.1 -Dhttp.proxyPort=7890 ... assembleDebug
```

加 `WRAP_PURE=1` 只输出命令本体、不带注释，便于程序取用。

**Gradle / Android 项目同步慢**——用 `env` 而不是 `wrap`，理由见
[Gradle 的硬限制](#gradle-的一个硬限制)：

```bash
eval "$(env bash "$SKILL/scripts/proxy.sh" env)"
./gradlew assembleDebug
```

### 探测与缓存

首次探测 0.5–2 秒；结果缓存在系统缓存目录下的 `agent-aware-proxy/state`（尊重 `XDG_CACHE_HOME`，未设置时用临时目录），有效期 5 分钟。
缓存只存"哪个端口可用"，不含任何凭据，且**端口停止监听即自动作废**——不会出现
"代理关了技能还以为能用"。

| 环境变量 | 作用 |
|---|---|
| `PROXY_CACHE_TTL=0` | 本次禁用缓存 |
| `PROXY_NO_CACHE=1` | 本次强制重探，且不写缓存 |
| `PROXY_HTTP_PORTS=...` | 覆盖 HTTP 候选端口（空格分隔） |
| `PROXY_SOCKS_PORTS=...` | 覆盖 SOCKS5 候选端口 |
| `PROXY_PROBE_PRIMARY=...` | 换主探测靶（默认 `http://cp.cloudflare.com/`） |
| `PROXY_PROBE_TIMEOUT=4` | 单次探测超时（秒） |
| `WRAP_PURE=1` | `wrap` 只输出命令本体 |

`PROXY_NO_CACHE=1` 时**既不读也不写**缓存。这点是有意设计的：否则一次临时探测
（比如试验新的端口候选）会污染真实缓存，让后续 `status` 读到假结果。

## 支持范围

### 客户端（13 种）

Clash Verge · Mihomo · Clash · V2RayN · Xray · V2Ray · sing-box · Hiddify ·
NekoRay · Shadowsocks · Surge · Quantumult X · Privoxy

按**进程名**识别，不依赖配置文件。识别到客户端名只用于展示和日志，真正决定能不能用的
是端口探测——所以**不在这个列表里的客户端也能用**，只要它监听在候选端口上，或用
`PROXY_HTTP_PORTS` 指定。

### 工具语法

`wrap` / `run` 按各工具**真正支持的语法**注入，而不是到处塞环境变量。
以下是实测输出（HTTP 代理场景，`127.0.0.1:7890`）：

| 工具 | 生成形式 |
|---|---|
| `pip` / `pip3` | `--proxy http://...` |
| `npm` / `npx` / `pnpm` / `pnpx` | `--proxy=... --https-proxy=...` |
| `yarn` | `--proxy ... --https-proxy ...` |
| `git` | `-c http.proxy=... -c https.proxy=...` |
| `curl` | `-x http://...` |
| `wget` / `wget2` | `-e use_proxy=yes -e http_proxy=... -e https_proxy=...` |
| `aria2c` | `--all-proxy=...` |
| `httpie` / `xh` / `curlie` / `http` | `--proxy=http:... --proxy=https:...` |
| `cargo` | `--config http.proxy="..."` |
| `gradle` / `mvn`（含 wrapper） | `-Dhttp.proxyHost=... -Dhttp.proxyPort=... -Dhttps.*` |
| 其余工具 | 兜底注入 `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY` 及小写变体 |

SOCKS5 场景会自动换语法：git 用 `socks5h://`（让代理解析 DNS，避开污染）、
curl 用 `--socks5-hostname`、其余用 `--socks5://`。

完整对照与手工写法见
[tool-matrix.md](skills/agent-aware-proxy/references/tool-matrix.md)。

### 端口

| 类型 | 候选端口（按优先级） |
|---|---|
| HTTP | 7890, 7897, 7891, 10809, 1081, 2080, 8888, 8118, 6152, 12334, 20171, 8080, 1080 |
| SOCKS5 | 7891, 10808, 1080, 7898, 6153, 2081, 12335, 7897, 7890 |

HTTP 优先、SOCKS5 兜底。HTTP 探测失败会重试一次，避免偶发抖动把 mixed 端口
（如 Clash 的 7890，两种协议都通）误判成 SOCKS。

### 三个脚本已经避开的坑

这些陷阱不查文档查不出来，脚本内部已处理，**你不需要记**：

**wget 不支持 SOCKS5。** 把 `socks5://` 写进 `http_proxy`，wget 既不报错也不用它，
**静默回落到直连**。你以为加了代理，其实在裸连。只有 SOCKS 端口时脚本会直接提示改用
`curl --socks5-hostname`。

**aria2c 完全不读 `HTTP_PROXY`。** 它只认 `--all-proxy` 这类命令行参数，塞环境变量等于没塞。

**Go 系工具不接受 `HTTP_PROXY=socks5://`。** 会直接报 `unsupported protocol scheme`，
比不加代理更糟。所以 SOCKS 场景只导 `ALL_PROXY`，不碰 `HTTP_PROXY`；HTTP 场景则大小写
各导一份，因为 curl / wget / Python 对小写更敏感。

### Gradle 的一个硬限制

Gradle 通过 JVM 系统属性读代理，所以 `-D` 能生效。但**用 `./gradlew` 时，下载发行版
那一步 `-D` 传不进去**——`gradlew` 是个脚本，得先下到 Gradle 发行版才能启动 JVM，
那时系统属性无从谈起。

所以：**依赖解析用 `wrap`，wrapper 下载用 `env`。** 拿不准就直接用 `env`，两个阶段一起覆盖。

## 实测数据

以下是在 Clash Verge（HTTP 7890）环境下的实测结果，方法为
`curl -w '%{http_code} %{time_total}'`，单次超时 15 秒：

| 目标 | 走代理 | 直连 |
|---|---|---|
| npm registry | 0.48s | 1.02s |
| GitHub | 0.65s | **15.0s 超时** |
| PyPI | 2.96s | **15.0s 超时** |
| HuggingFace | 0.50s | **超时** |
| Docker Hub | 1.11s | **超时** |

部分国际站点在特定网络环境下，直连不是"慢"，而是**直接超时**。

`proxy.sh check` 会在你自己的网络里复现这张表——比任何原理讲解都有说服力。
数字随节点和时段波动，看量级不看小数。

> **Docker Hub 那行测的是 `registry-1.docker.io` 的可达性，不是 `docker pull` 的速度。**
> 后者由 daemon 发请求，命令行代理管不到（见下节）。

## 三件它故意不做的事

**`docker pull`。** Docker CLI 既不认命令行代理参数，也不读 shell 环境变量，只认 daemon 配置
（`~/.docker/config.json` 的 `proxies.default`，或 Docker Desktop 的 Settings → Resources → Proxies）。
这是唯一真正需要改配置文件的情况，所以技能选择**告诉你**，而不是偷偷改。详见
[tool-matrix.md](skills/agent-aware-proxy/references/tool-matrix.md#docker-pull)。

**SSH 形式的 git。** `git@github.com:user/repo.git` 完全无视 `HTTP_PROXY`。
技能会建议换成 HTTPS URL，而不是带着你配 `ProxyCommand`。

**`ssh` / `scp` / `rsync`。** 这些走 TCP 而非 HTTP，代理环境变量对它们无效。
硬塞变量只会让你以为生效了。技能会原样输出命令，并附 `ProxyCommand` 写法供你自选。

## 什么时候会自动触发

技能的 `description` 里写足了触发条件，所以当命令报 `ETIMEDOUT`、`ECONNRESET`、
`Failed to fetch`、`Could not resolve host`，或你说出下面这类话时，Agent 会自己用上它：

| 你会怎么说 | 实际卡在哪 |
|---|---|
| "pip 装依赖卡在 Collecting" | PyPI 直连超时 |
| "Gradle 同步依赖转半天" | Maven Central / Google Maven 拉不动 |
| "npm install 装不下来" | registry 握手慢 |
| "用 curl 下个文件老是超时" | 目标站点直连不通 |
| "wget 速度只有几十 K" | 国际链路被限速 |
| "调 GitHub API 连不上" | api.github.com 握手失败 |
| "下载模型一直失败" | HuggingFace 连不上 |
| "docker pull 卡住" | Docker Hub 直连超时（需另配 daemon，见上） |

## 依赖

| 依赖 | 为什么需要 | 缺失时 |
|---|---|---|
| **bash ≥ 4** | 依赖 `${var//x/y}` 等 bash 特性 | 无法运行（macOS 自带 bash 3.2 需自装新版） |
| **curl ≥ 7.30** | 端口预检、出网探测、`check` 测速全靠它 | 启动即告警，`status` 返回 `no REASON=no-curl` |
| GNU `date` | 计算探测耗时（`date +%s%N`） | 可运行，`LATENCY` 显示异常值 |

Windows 上用 Git Bash 或 WSL 均可；PowerShell 原生不支持 `.sh`，需经由 bash 调用。

## 目录结构

```
skills/agent-aware-proxy/
├── SKILL.md                        # 技能说明书（Agent 读这个）
├── scripts/
│   └── proxy.sh                    # 全部逻辑（单文件，无外部依赖）
└── references/
    ├── tool-matrix.md              # 各工具原生代理语法对照
    └── troubleshooting.md          # 8 类常见故障排查
```

## 许可

MIT，见 [LICENSE](LICENSE)。

<img src="assets/agent-aware-proxy-icon-512.png" width="96" alt="agent-aware-proxy icon">

# agent-aware-proxy

一个 AI Agent 技能：自动找出你本机正在跑的代理软件 —— Clash、Clash Verge、Mihomo、V2Ray、
V2RayN、Xray、sing-box、Shadowsocks、Hiddify、NekoRay、Surge、Quantumult X、Privoxy ——
然后**每次都在命令行上显式指定**，而不是写死配置。

它绝不碰 `~/.gitconfig`、`~/.npmrc`、`pip.ini` 或 shell profile。这个区别很关键：
全局代理配置写一次，代理哪天不跑了，所有下载都会以 `ECONNREFUSED` 报错失败。
本技能改为按命令注入，随命令生灭，不留后遗症。

English docs: [README.en.md](README.en.md).

## 它解决什么

你每次都要跟 Agent 重复同一句话：*"我本地有代理，加速一下下载。"*
每个会话、每次 `pip install` 卡在 `Collecting`、每次 Gradle 同步依赖转圈半天。

而最直觉的解法——把代理写进全局配置——是个陷阱。代理一关，所有项目的下载全挂，
报错还很难懂。结果比原来更糟。

还有第二个常被忽略的问题：**不是所有人都用 Clash。** 有人跑 V2RayN 的 10809，
有人用 Shadowsocks 只有 SOCKS5 端口，有人用 sing-box 的 2080。
写死 `7890` 只能覆盖一种客户端，对其他人全废。

## 提供什么

一个技能、六个子命令、零全局写入：

| 命令 | 作用 |
|---|---|
| `proxy.sh status` | 单行可解析，含客户端、类型、端口、延迟 |
| `proxy.sh client` | 只输出探测到的客户端名 |
| `proxy.sh url` | 只输出代理 URL |
| `proxy.sh env` | 输出可直接 eval 的环境变量 |
| `proxy.sh wrap <工具> ...` | 按该工具自己的语法生成代理参数 |
| `proxy.sh run <命令> ...` | 同上，但直接执行 |
| `proxy.sh check` | 代理 vs 直连耗时对比表 |

### 探测机制

先按进程名识别客户端，再用**真实出网请求**验证候选端口——所以"端口开着但不是代理"
不会被误判。

```
PROXY_AVAILABLE=yes TYPE=http HOST=127.0.0.1 PORT=7890 URL=http://127.0.0.1:7890 CLIENT=Clash_Verge LATENCY=545ms SOURCE=cached
```

HTTP 优先、SOCKS5 兜底，两种协议都支持，且工具语法会自动适配：
git 用 `socks5h://`、curl 用 `--socks5-hostname`、npm 用 `--proxy=socks5://`。

内置端口覆盖：

| 类型 | 候选端口 |
|---|---|
| HTTP | 7890, 7897, 7891, 10809, 1081, 2080, 8888, 8118, 6152, 20171, 8080, 1080 |
| SOCKS5 | 7891, 10808, 1080, 7898, 6153, 2081, 7897, 7890 |

端口特殊时用 `PROXY_HTTP_PORTS` / `PROXY_SOCKS_PORTS` 覆盖。

### 结果缓存

**探测一次约 0.5–1.5 秒，同一会话里不该反复探测。** 结果自动缓存 5 分钟：

| 场景 | 表现 |
|---|---|
| 首次探测 | `SOURCE=live`，0.5–1.5s |
| 命中缓存 | `SOURCE=cached`，约 0.2s |
| 代理已关闭 | 缓存自动作废并重新探测 |

缓存只存"哪个端口可用"，不存任何凭据，且端口停止监听即失效——不会出现
"代理关了技能还以为能用"的情况。

`wrap` 用的是各工具真正支持的语法，而不是到处塞环境变量：

```bash
git -c http.proxy=http://127.0.0.1:7890 -c https.proxy=... clone URL
npm install --proxy=http://127.0.0.1:7890 --https-proxy=...
pip install requests --proxy http://127.0.0.1:7890
curl -x http://127.0.0.1:7890 URL
wget -e use_proxy=yes -e http_proxy=... URL
aria2c --all-proxy=http://127.0.0.1:7890 URL
cargo --config 'http.proxy="..."' build
gradle -Dhttps.proxyHost=127.0.0.1 -Dhttps.proxyPort=7890 build
```

### 普通文件下载也在覆盖范围

不只是"装依赖"。抓网页、下文件、调外部 API 都算：

```bash
proxy.sh run curl -L -o model.bin https://example.com/model.bin
proxy.sh run curl -s https://api.github.com/repos/x/y
proxy.sh run aria2c -x 8 https://example.com/big.iso
```

这里有三个不查文档就查不出来的坑，脚本已经避开：

**wget 不支持 SOCKS5。** 把 `socks5://` 写进 `http_proxy` 环境变量，wget 既不报错
也不使用它，**静默回落到直连**。这是最坑的一种失败——你以为加了代理，其实在裸连。
只有 SOCKS 端口时脚本会直接提示改用 `curl --socks5-hostname`。

**aria2c 完全不读 `HTTP_PROXY`。** 它只认 `--all-proxy` 这类命令行参数，
塞环境变量等于没塞。

**Go 系工具不接受 `HTTP_PROXY=socks5://`。** 会直接报 `unsupported protocol scheme`。
所以 SOCKS 场景下脚本只导 `ALL_PROXY`，不碰 `HTTP_PROXY`；HTTP 场景则大小写各导一份，
因为 curl / wget 这些对小写更敏感。

### Gradle 的一个硬限制

Gradle 通过 JVM 系统属性读代理，所以 `-D` 能生效。但要注意：

**Gradle wrapper 下载发行版那一步，`-D` 传不进去。** 因为 `./gradlew` 本身就是个脚本，
它要先下到 Gradle 发行版才能跑起来，那时 JVM 还没启动，系统属性无从谈起。

这一步只能靠 `HTTP_PROXY` 环境变量或 `gradle.properties` 里的 `systemProp.*`。
本技能的做法是先导出环境变量再调：

```bash
SKILL=~/.workbuddy/skills/agent-aware-proxy   # 换成你的实际安装路径
eval "$(bash "$SKILL/scripts/proxy.sh" env)"
./gradlew build
```

环境变量同时覆盖了 wrapper 下载和后续依赖解析，是最省事的方式。

## 实测数据，不是推测

在中国大陆网络的机器上，某些站点对直连不是"慢"，是**直接死**：

| 目标 | 走代理 | 直连 |
|---|---|---|
| npm registry | 0.39s | 0.92s |
| PyPI | 2.2s | **15s 超时** |
| HuggingFace | 0.52s | **超时** |
| Docker Hub | 1.34s | **超时** |

`proxy.sh check` 会在你自己的网络环境里复现这张表。

注意最后一行测的是 `registry-1.docker.io` 的**可达性**，不是 `docker pull` 的速度——
后者由 daemon 发请求，命令行的代理管不到（见下文「三件它故意不做的事」）。

## 安装

### 一句话让 Agent 装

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

不知道技能目录在哪，直接问 Agent："你从哪里加载技能？"

### 验证安装

```bash
bash <你的技能目录>/agent-aware-proxy/scripts/proxy.sh status
```

期望输出 `PROXY_AVAILABLE=yes` 并带上探测到的客户端名。若是 `PROXY_AVAILABLE=no`，
说明代理没启动或端口不在候选列表里，见
`skills/agent-aware-proxy/references/troubleshooting.md`。

## 什么时候会自动触发

技能的 description 里写足了触发条件，所以当命令报 `ETIMEDOUT`、`ECONNRESET`、
`Failed to fetch`、`Could not resolve host`，或你说出下面这类话时，Agent 会自己用上它：

| 你会怎么说 | 实际卡在哪 |
|---|---|
| "pip 装依赖卡在 Collecting 不动" | PyPI 直连超时 |
| "Gradle 同步依赖转半天" | Maven Central / Google Maven 拉不动 |
| "npm install 装不下来" | registry 握手慢 |
| "用 curl 下个文件老是超时" | 目标站点直连不通 |
| "wget 速度只有几十 K" | 国际链路被限速 |
| "调 GitHub API 连不上" | api.github.com 握手失败 |
| "下载模型一直失败" | HuggingFace 连不上 |
| "docker pull 卡住" | Docker Hub 被墙（需另配 daemon） |

## 三件它故意不做的事

**`docker pull`。** Docker CLI 既不认命令行代理参数，也不读 shell 环境变量，只认 daemon 配置。
这是唯一真正需要改配置文件的情况，所以技能选择告诉你，而不是偷偷改。
详见 `references/tool-matrix.md`。

**SSH 形式的 git。** `git@github.com:user/repo.git` 完全无视 `HTTP_PROXY`。
技能会建议你换成 HTTPS URL，而不是带着你配 `ProxyCommand`。

**`ssh` / `scp` / `rsync`。** 这些走 TCP 而不是 HTTP，代理环境变量对它们无效。
硬塞环境变量只会让你以为生效了。技能会原样输出命令并附上 `ProxyCommand` 写法供你自选。

## 目录结构

```
skills/agent-aware-proxy/
├── SKILL.md
├── scripts/
│   └── proxy.sh
└── references/
    ├── tool-matrix.md
    └── troubleshooting.md
```

## 许可

MIT，见 [LICENSE](LICENSE)。

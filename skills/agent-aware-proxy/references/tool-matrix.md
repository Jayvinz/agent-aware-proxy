# 各工具代理参数对照表

代理参数必须**拼在命令行上**，不能写进全局配置。下表是每种工具的原生写法。

下文 `URL` 指 HTTP 代理地址（`http://127.0.0.1:7890`），`S5` 指 SOCKS5 地址
（`socks5://127.0.0.1:1080`）。脚本会根据探测到的类型自动选用。

## 支持命令行参数的工具

| 工具 | HTTP 写法 | SOCKS5 写法 |
|---|---|---|
| git | `git -c http.proxy=URL -c https.proxy=URL <cmd>` | `-c http.proxy=socks5h://host:port`（`h` 让代理解析 DNS） |
| npm | `npm <cmd> --proxy=URL --https-proxy=URL` | 同位置换 S5 |
| pnpm | `pnpm <cmd> --proxy=URL --https-proxy=URL` | 同上 |
| npx | `npx <cmd> --proxy=URL` | 同上 |
| pip / pip3 | `pip install X --proxy URL` | **空格，不是等号**；S5 需装 `pysocks` |
| yarn | `yarn <cmd> --proxy URL --https-proxy URL` | 同上 |
| curl | `curl -x URL <url>` | `curl --socks5-hostname host:port <url>` |
| wget | `wget -e use_proxy=yes -e http_proxy=URL -e https_proxy=URL <url>` | **不支持 socks**，见下方说明 |
| aria2c | `aria2c --all-proxy=URL <url>` | `--all-proxy=socks5://host:port` |
| httpie / xh | `http --proxy=http:URL --proxy=https:URL <url>` | 只能用 `ALL_PROXY` 环境变量 |
| cargo | `cargo --config 'http.proxy="URL"' <cmd>` | 同位置换 S5 |
| gradle / gradlew / mvn | `gradle -Dhttps.proxyHost=127.0.0.1 -Dhttps.proxyPort=7890 <task>` | 见下方专节，有硬限制 |

## 下载与接口访问（curl / wget / aria2c）

这类是"普通文件下载和网页访问"的主力，坑比包管理器多。

### curl

最省心，HTTP 和 SOCKS5 都原生支持：

```bash
curl -x http://127.0.0.1:7890 -L -o out.zip https://example.com/f.zip
curl --socks5-hostname 127.0.0.1:7890 https://api.github.com/repos/x/y
```

`socks5-hostname` 里的 `hostname` 表示**让代理解析域名**，避免本地 DNS 被污染。
文件下载、抓网页、调 API 都适用。

### wget 不支持 SOCKS5 —— 这是最坑的一点

GNU wget 和 wget2 **都没有 SOCKS 支持**。把 `socks5://` 写进 `http_proxy`
环境变量，wget 既不报错也不使用，直接**静默回落到直连**。
结果就是：看起来走了代理，实际在裸连，速度慢还查不出原因。

脚本遇到这种情况会直接提示换 curl，而不是生成一条假命令。
手工场景同理——只有 SOCKS 端口时改用：

```bash
curl --socks5-hostname 127.0.0.1:7891 -O https://example.com/f.zip
```

HTTP 代理下 wget 正常，但 `-e use_proxy=yes` 别省，部分发行版默认不开。

### aria2c 不读环境变量

aria2c **完全不看 `HTTP_PROXY`**，只能命令行给：

```bash
aria2c --all-proxy=http://127.0.0.1:7890 -x 8 -s 8 https://example.com/f.zip
```

`--all-proxy` 同时管 http/https/ftp。也可细化成 `--http-proxy` / `--https-proxy`。

### 只认环境变量的那批

`ALL_PROXY` / `http_proxy` 这类变量对各程序的支持并不统一：

| 程序 | 认什么 |
|---|---|
| curl / wget | 大小写都认，**小写优先** |
| Python requests / urllib | 大小写都认（urllib 只认 `http_proxy`） |
| Go `net/http` | 只认 `HTTP_PROXY` / `HTTPS_PROXY`，且**不接受 `socks5://`** |
| Ruby / Node | 大多大小写都认 |

所以兜底分支会**大小写各导一份**；SOCKS5 场景只导 `ALL_PROXY`，
不往 `HTTP_PROXY` 里塞 `socks5://`——那会让 Go 系工具报
`unsupported protocol scheme` 而直接失败。

## Gradle 专节

Gradle 跑在 JVM 上，读的是 JVM 系统属性，不是 `--proxy` 这类参数。

### 依赖解析

在任务名前加 `-D`（顺序不能反，`-D` 属于 JVM 启动参数）：

```bash
./gradlew -Dhttp.proxyHost=127.0.0.1 -Dhttp.proxyPort=7890 \
          -Dhttps.proxyHost=127.0.0.1 -Dhttps.proxyPort=7890 \
          -Dhttp.nonProxyHosts="localhost|127.0.0.1|::1" \
          assembleDebug
```

### 硬限制：wrapper 下载这一步管不到

`./gradlew` 是 shell 脚本，它要**先下载 Gradle 发行版**才能启动 JVM。
下载发生前 JVM 不存在，`-D` 自然无从生效。

所以 `gradle.properties` 里的 `systemProp.*` 也救不了这一步——同理，那也要 JVM 起来才读。

**唯一办法是环境变量**，它作用于脚本自身发起的那次下载：

```bash
eval "$(env bash "$SKILL/scripts/proxy.sh" env)"
./gradlew assembleDebug
```

环境变量同时覆盖 wrapper 下载和后续依赖解析，是 Android 项目里最省事的做法。
如果不想用环境变量，也可以直接改 `gradle/wrapper/gradle-wrapper.properties` 的
`distributionUrl` 指向镜像，但那会写进仓库，属于团队决策。

### Android 项目额外提示

Android 依赖多来自 `dl.google.com` 和 Maven Central，国内直连经常卡在
`Downloading https://dl.google.com/...`。除了代理，也可以叠加镜像：

```groovy
// settings.gradle 或 build.gradle
maven { url 'https://maven.aliyun.com/repository/google' }
maven { url 'https://maven.aliyun.com/repository/public' }
```

## 只能用环境变量的工具

这些工具不认命令行代理参数，但认环境变量。**仍是进程级，不落盘**：

```bash
HTTP_PROXY=http://127.0.0.1:7890 \
HTTPS_PROXY=http://127.0.0.1:7890 \
ALL_PROXY=socks5://127.0.0.1:1080 \
NO_PROXY=127.0.0.1,localhost,::1 \
<命令>
```

适用：uv、conda、go、maven、flutter、playwright、puppeteer、huggingface-cli，
以及大多数 CLI 工具（它们普遍读 `HTTP(S)_PROXY` / `ALL_PROXY`）。

gradle 属于"命令行与环境变量各管一半"的特殊情况，见上方专节。

## 完全不支持的工具

### docker pull

Docker CLI **不读**命令行代理参数，也**不读** shell 的环境变量——它只认 daemon 配置。

唯一办法是在 Docker 的 daemon 配置中声明 `proxies.default` 段（该文件由 Docker 自己维护，
本技能不读也不写）：

```json
{
  "proxies": {
    "default": {
      "httpProxy": "http://127.0.0.1:7890",
      "httpsProxy": "http://127.0.0.1:7890",
      "noProxy": "127.0.0.1,localhost"
    }
  }
}
```

或 Docker Desktop → Settings → Resources → Proxies。

**这是唯一需要改配置文件的情况**，必须先征得用户同意，因为 Clash 关了 docker pull 就会失败。

### SSH 形式的 git

`git@github.com:user/repo.git` 走 SSH 协议，`HTTP_PROXY` 对它**完全无效**。

两条路：

1. **改用 HTTPS URL**（推荐）—— `git clone https://github.com/user/repo.git`，最简单可靠。
2. 在 SSH 客户端配置里为 github.com 追加一个 Host 段，走 ProxyCommand：

```
Host github.com
  HostName github.com
  User git
  ProxyCommand connect -H 127.0.0.1:7890 %h %p
```

Windows Git Bash 需自带 `connect.exe`（Git for Windows 通常自带）。除非用户明确要求，优先选方案 1。
配置写在 SSH 客户端自己的配置文件里，本技能不读也不写该文件。

## 镜像源（与代理互补）

某些场景换镜像比走代理更快，可作为双保险：

| 生态 | 变量 / 命令 | 值 |
|---|---|---|
| HuggingFace | `HF_ENDPOINT` | `https://hf-mirror.com` |
| Go | `GOPROXY` | `https://goproxy.cn,direct` |
| npm | `--registry` | `https://registry.npmmirror.com` |
| pip | `-i` | `https://pypi.tuna.tsinghua.edu.cn/simple` |
| Playwright | `PLAYWRIGHT_DOWNLOAD_HOST` | `https://npmmirror.com/mirrors/playwright` |

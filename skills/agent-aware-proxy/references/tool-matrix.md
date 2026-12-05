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
| wget | `wget -e use_proxy=yes -e https_proxy=URL <url>` | wget 不支持 socks，只能环境变量或放弃 |
| cargo | `cargo --config 'http.proxy="URL"' <cmd>` | 同位置换 S5 |

## 只能用环境变量的工具

这些工具不认命令行代理参数，但认环境变量。**仍是进程级，不落盘**：

```bash
HTTP_PROXY=http://127.0.0.1:7890 \
HTTPS_PROXY=http://127.0.0.1:7890 \
ALL_PROXY=socks5://127.0.0.1:1080 \
NO_PROXY=127.0.0.1,localhost,::1 \
<命令>
```

适用：uv、conda、go、maven、gradle、flutter、playwright、puppeteer、huggingface-cli，
以及大多数 CLI 工具（它们普遍读 `HTTP(S)_PROXY` / `ALL_PROXY`）。

## 完全不支持的工具

### docker pull

Docker CLI **不读**命令行代理参数，也**不读** shell 的环境变量——它只认 daemon 配置。

唯一办法是改 `~/.docker/config.json`：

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
2. 配 `~/.ssh/config` 走 ProxyCommand：

```
Host github.com
  HostName github.com
  User git
  ProxyCommand connect -H 127.0.0.1:7890 %h %p
```

Windows Git Bash 需自带 `connect.exe`（Git for Windows 通常自带）。除非用户明确要求，优先选方案 1。

## 镜像源（与代理互补）

某些场景换镜像比走代理更快，可作为双保险：

| 生态 | 变量 / 命令 | 值 |
|---|---|---|
| HuggingFace | `HF_ENDPOINT` | `https://hf-mirror.com` |
| Go | `GOPROXY` | `https://goproxy.cn,direct` |
| npm | `--registry` | `https://registry.npmmirror.com` |
| pip | `-i` | `https://pypi.tuna.tsinghua.edu.cn/simple` |
| Playwright | `PLAYWRIGHT_DOWNLOAD_HOST` | `https://npmmirror.com/mirrors/playwright` |

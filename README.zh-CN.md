# proxy-accelerate

一个把下载重新变快的 AI Agent 技能：它通过你本机的 Clash/V2Ray 代理加速下载，
而且是**每次都在命令行上显式指定**，不是写死配置。

它绝不碰 `~/.gitconfig`、`~/.npmrc`、`pip.ini` 或 shell profile。这个区别很关键：
全局代理配置写一次，Clash 哪天不跑了，所有下载都会以 `ECONNREFUSED` 报错失败。
本技能改为按命令注入，随命令生灭，不留后遗症。

English docs: [README.md](README.md).

## 它解决什么

你每次都要跟 Agent 重复同一句话：*"我本地有 Clash，用它加速一下下载。"*
每个会话、每次 `npm install` 卡住、每次 `git clone` 超时。

而最直觉的解法——把代理写进全局配置——是个陷阱。Clash 一关，所有项目的下载全挂，
报错还很难懂。结果比原来更糟。

## 提供什么

一个技能、四个子命令、零全局写入：

| 命令 | 作用 |
|---|---|
| `clash.sh status` | 单行可解析状态：`PROXY_AVAILABLE=yes PORT=7890 LATENCY=0.37s` |
| `clash.sh wrap <工具> ...` | 按该工具自己的语法生成代理参数，可直接粘贴 |
| `clash.sh run <命令> ...` | 同上，但直接执行 |
| `clash.sh check` | 代理 vs 直连耗时对比表 |

端口自动探测，覆盖 Clash for Windows（7890）、Clash Verge（7897）、V2RayN（10809）等。
可用 `CLASH_PORTS=xxxx` 覆盖。

`wrap` 用的是各工具真正支持的语法，而不是到处塞环境变量：

```bash
git -c http.proxy=http://127.0.0.1:7890 -c https.proxy=... clone URL
npm install --proxy=http://127.0.0.1:7890 --https-proxy=...
pip install requests --proxy http://127.0.0.1:7890
curl -x http://127.0.0.1:7890 URL
wget -e use_proxy=yes -e https_proxy=... URL
cargo --config 'http.proxy="..."' build
```

## 实测数据，不是推测

在中国大陆网络的机器上，某些站点对直连不是"慢"，是**直接死**：

| 目标 | 走代理 | 直连 |
|---|---|---|
| npm registry | 0.39s | 0.92s |
| PyPI | 2.2s | **15s 超时** |
| HuggingFace | 0.52s | **超时** |
| Docker Hub | 1.34s | **超时** |

`clash.sh check` 会在你自己的网络环境里复现这张表。给人看这个对比，
比讲一堆代理原理有用得多。

## 安装

### 一句话让 Agent 装

把下面这段贴给你的 Agent：

> 请帮我安装 proxy-accelerate 技能：克隆仓库
> https://github.com/Jayvinz/proxy-accelerate ，然后把 `skills/proxy-accelerate/`
> 目录复制到你这个 Agent 加载用户级 `SKILL.md` 技能的位置（父目录不存在就创建）。
> 装完后确认 SKILL.md 存在于该路径，并把路径告诉我。

### 手动安装

```bash
git clone https://github.com/Jayvinz/proxy-accelerate.git
cp -r proxy-accelerate/skills/proxy-accelerate <你的技能目录>/
```

Windows（PowerShell）：

```powershell
git clone https://github.com/Jayvinz/proxy-accelerate.git
Copy-Item -Recurse proxy-accelerate\skills\proxy-accelerate <你的技能目录>\
```

不知道技能目录在哪，直接问 Agent："你从哪里加载技能？"

### 验证安装

```bash
bash <你的技能目录>/proxy-accelerate/scripts/clash.sh status
```

期望输出 `PROXY_AVAILABLE=yes PORT=...`。若是 `PROXY_AVAILABLE=no`，
说明 Clash 没启动或端口不在候选列表里，见
`skills/proxy-accelerate/references/troubleshooting.md`。

## 什么时候会自动触发

技能的 description 里写足了触发条件，所以当命令报 `ETIMEDOUT`、`ECONNRESET`、
`Failed to fetch`、`Could not resolve host`，或你说"下载好慢""装不上""clone 一直超时"时，
Agent 会自己用上它。

## 两件它故意不做的事

**`docker pull`。** Docker CLI 既不认命令行代理参数，也不读 shell 环境变量，只认 daemon 配置。
这是唯一真正需要改配置文件的情况，所以技能选择告诉你，而不是偷偷改。
详见 `references/tool-matrix.md`。

**SSH 形式的 git。** `git@github.com:user/repo.git` 完全无视 `HTTP_PROXY`。
技能会建议你换成 HTTPS URL，而不是带着你配 `ProxyCommand`。

## 目录结构

```
skills/proxy-accelerate/
├── SKILL.md
├── scripts/
│   └── clash.sh
└── references/
    ├── tool-matrix.md
    └── troubleshooting.md
```

## 许可

MIT，见 [LICENSE](LICENSE)。

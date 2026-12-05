<img src="assets/agent-aware-proxy-icon-512.png" width="96" alt="agent-aware-proxy icon">

# agent-aware-proxy

An AI-agent skill that finds whatever local proxy you're running — Clash, Clash Verge, Mihomo,
V2Ray, V2RayN, Xray, sing-box, Shadowsocks, Hiddify, NekoRay, Surge, Quantumult X, Privoxy — and
passes it **explicitly on the command line, every time**.

It never touches `~/.gitconfig`, `~/.npmrc`, `pip.ini`, or your shell profile. That distinction
matters: a written-once global proxy config means every download breaks the day the proxy stops
running. This skill injects per command instead, so it lives and dies with the command.

中文说明见 [README.md](README.md)（默认）。

## The problem

You keep typing the same sentence to your agent: *"I have a proxy running locally, use it to speed
up the download."* Every session. Every slow `npm install`. Every failed `git clone`.

And the obvious fix — writing the proxy into global config — is a trap. Turn the proxy off, and every
download in every project fails with a confusing `ECONNREFUSED`. You end up worse than before.

There's a second problem most tools ignore: **people don't all run Clash.** Some run V2RayN on 10809,
some run Shadowsocks with only a SOCKS5 port, some run sing-box on 2080. Hardcoding `7890` covers one
client and fails for everyone else.

## What you get

One skill, five subcommands, zero global writes:

| Command | What it does |
|---|---|
| `proxy.sh status` | One parseable line with client, type, port, latency |
| `proxy.sh client` | Just the detected client name |
| `proxy.sh url` | Just the proxy URL |
| `proxy.sh wrap <tool> ...` | Emits the tool's own native proxy syntax, ready to paste |
| `proxy.sh run <cmd> ...` | Same, but executes directly |
| `proxy.sh check` | Proxy vs direct latency table |

### Detection

The skill identifies the running client by process name, then verifies candidate ports with a real
outbound request — so an open port that isn't a proxy never gets picked.

```
PROXY_AVAILABLE=yes TYPE=http HOST=127.0.0.1 PORT=7890 URL=http://127.0.0.1:7890 CLIENT=Clash_Verge LATENCY=545ms
```

HTTP is tried first, SOCKS5 as fallback. Both protocol families are supported, and the tool syntax
adapts automatically: `socks5h://` for git, `--socks5-hostname` for curl, `--proxy=socks5://` for npm.

Ports covered out of the box:

| Type | Candidate ports |
|---|---|
| HTTP | 7890, 7897, 7891, 10809, 1081, 2080, 8888, 8118, 6152, 20171, 8080, 1080 |
| SOCKS5 | 7891, 10808, 1080, 7898, 6153, 2081, 7897, 7890 |

Override with `PROXY_HTTP_PORTS` / `PROXY_SOCKS_PORTS` when your setup is unusual.

`wrap` speaks each tool's real syntax rather than dumping environment variables everywhere:

```bash
git -c http.proxy=http://127.0.0.1:7890 -c https.proxy=... clone URL
npm install --proxy=http://127.0.0.1:7890 --https-proxy=...
pip install requests --proxy http://127.0.0.1:7890
curl -x http://127.0.0.1:7890 URL
wget -e use_proxy=yes -e http_proxy=... URL
aria2c --all-proxy=http://127.0.0.1:7890 URL
cargo --config 'http.proxy="..."' build
```

## Plain file downloads count too

It isn't only about installing dependencies. Fetching a page, pulling a file, calling an
external API — same treatment:

```bash
proxy.sh run curl -L -o model.bin https://example.com/model.bin
proxy.sh run curl -s https://api.github.com/repos/x/y
proxy.sh run aria2c -x 8 https://example.com/big.iso
```

Three gotchas you won't find without reading the docs, all handled:

**wget has no SOCKS5 support.** Put `socks5://` in `http_proxy` and wget neither errors nor
uses it — it **silently falls back to a direct connection**. That's the worst kind of failure:
you believe the proxy is on while traffic goes out bare. When only a SOCKS port is available,
the script tells you to switch to `curl --socks5-hostname` instead.

**aria2c ignores `HTTP_PROXY` entirely.** It only honours `--all-proxy` and friends;
exporting environment variables does nothing.

**Go programs reject `HTTP_PROXY=socks5://`** with `unsupported protocol scheme`. So in SOCKS
mode the script exports `ALL_PROXY` only, and never touches `HTTP_PROXY`. In HTTP mode it
exports both upper and lower case, since curl and wget favour the lowercase ones.

## Measured, not assumed

On a machine in mainland China, direct connections to some hosts don't just get slow — they die:

| Target | Via proxy | Direct |
|---|---|---|
| npm registry | 0.39s | 0.92s |
| PyPI | 2.2s | **15s timeout** |
| HuggingFace | 0.52s | **timeout** |
| Docker Hub | 1.34s | **timeout** |

`proxy.sh check` reproduces this table on your own network, which is usually more persuasive than
any explanation of how proxies work.

The last row measures **reachability** of `registry-1.docker.io`, not `docker pull` throughput — the
daemon issues that request, and a command-line proxy cannot touch it (see "Three things it
deliberately does not do" below).

## Install

### One-click install for AI agents

Paste this to your agent:

> Please install the agent-aware-proxy skill for me: clone the repository
> https://github.com/Jayvinz/agent-aware-proxy and copy the `skills/agent-aware-proxy/` folder into
> the directory where this agent loads user-level `SKILL.md`-format skills (create parent
> directories if missing). When done, confirm that SKILL.md exists at the installed path and report
> the path back to me.

### Manual install

```bash
git clone https://github.com/Jayvinz/agent-aware-proxy.git
cp -r agent-aware-proxy/skills/agent-aware-proxy <your-agent-skills-dir>/
```

Windows (PowerShell):

```powershell
git clone https://github.com/Jayvinz/agent-aware-proxy.git
Copy-Item -Recurse agent-aware-proxy\skills\agent-aware-proxy <your-agent-skills-dir>\
```

`<your-agent-skills-dir>` is the folder your agent scans for `SKILL.md`-format skills. If you are
not sure where that is, ask your agent: "which directory do you load skills from?"

### Verify the install

```bash
bash <your-agent-skills-dir>/agent-aware-proxy/scripts/proxy.sh status
```

Expect `PROXY_AVAILABLE=yes` plus the detected client name. If you get `PROXY_AVAILABLE=no`, the
proxy isn't running or its port isn't in the candidate list — see
`skills/agent-aware-proxy/references/troubleshooting.md`.

## When it fires

The skill's description carries the trigger conditions, so the agent reaches for it on its own when
a command fails with `ETIMEDOUT`, `ECONNRESET`, `Failed to fetch`, or `Could not resolve host`, or
when you say something like:

| What you say | What's actually stuck |
|---|---|
| "pip install hangs on Collecting" | PyPI times out when reached directly |
| "Gradle sync takes forever" | Maven Central / Google Maven won't load |
| "npm install won't finish" | Slow registry handshake |
| "curl downloads keep timing out" | Target host unreachable directly |
| "wget is crawling at 50 KB/s" | Throttled international route |
| "GitHub API calls keep failing" | api.github.com handshake fails |
| "model download keeps failing" | HuggingFace unreachable |
| "docker pull is stuck" | Docker Hub blocked (needs a daemon-level config) |

## Three things it deliberately does not do

**`docker pull`.** Docker CLI reads neither command-line proxy flags nor shell environment
variables — only the daemon config. That is the single case where a config file is genuinely
required, so the skill tells you instead of silently doing it. See `references/tool-matrix.md`.

**SSH-form git.** `git@github.com:user/repo.git` ignores `HTTP_PROXY` entirely. The skill recommends
switching to an HTTPS URL rather than walking you through `ProxyCommand` setup.

**`ssh` / `scp` / `rsync`.** These speak TCP, not HTTP, so proxy environment variables do nothing
for them. Stuffing the variables in would only create the illusion that they work. The skill emits
the command untouched and shows the `ProxyCommand` form if you want it.

## Layout

```
skills/agent-aware-proxy/
├── SKILL.md
├── scripts/
│   └── proxy.sh
└── references/
    ├── tool-matrix.md
    └── troubleshooting.md
```

## License

MIT. See [LICENSE](LICENSE).

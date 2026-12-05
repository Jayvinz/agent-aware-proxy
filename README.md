# proxy-accelerate

An AI-agent skill that makes downloads fast again by routing them through your local Clash/V2Ray
proxy — **explicitly, on the command line, every time**.

It never touches `~/.gitconfig`, `~/.npmrc`, `pip.ini`, or your shell profile. That distinction
matters: a written-once global proxy config means every download breaks the day Clash stops running.
This skill instead injects the proxy per command, so it lives and dies with the command.

中文说明见 [README.zh-CN.md](README.zh-CN.md).

## The problem

You keep typing the same sentence to your agent: *"I have Clash running locally, use it to speed up
the download."* Every session. Every slow `npm install`. Every failed `git clone`.

And the obvious fix — writing the proxy into global config — is a trap. Turn Clash off, and every
download in every project fails with a confusing `ECONNREFUSED`. You end up worse than before.

## What you get

One skill, four subcommands, zero global writes:

| Command | What it does |
|---|---|
| `clash.sh status` | One parseable line: `PROXY_AVAILABLE=yes PORT=7890 LATENCY=0.37s` |
| `clash.sh wrap <tool> ...` | Emits the tool's own native proxy syntax, ready to paste |
| `clash.sh run <cmd> ...` | Same, but executes directly |
| `clash.sh check` | Proxy vs direct latency table |

Port auto-detection covers Clash for Windows (7890), Clash Verge (7897), V2RayN (10809), and a few
more. Override with `CLASH_PORTS=xxxx`.

`wrap` speaks each tool's real syntax rather than dumping environment variables everywhere:

```bash
git -c http.proxy=http://127.0.0.1:7890 -c https.proxy=... clone URL
npm install --proxy=http://127.0.0.1:7890 --https-proxy=...
pip install requests --proxy http://127.0.0.1:7890
curl -x http://127.0.0.1:7890 URL
wget -e use_proxy=yes -e https_proxy=... URL
cargo --config 'http.proxy="..."' build
```

## Measured, not assumed

On a machine in mainland China, direct connections to some hosts don't just get slow — they die:

| Target | Via proxy | Direct |
|---|---|---|
| npm registry | 0.39s | 0.92s |
| PyPI | 2.2s | **15s timeout** |
| HuggingFace | 0.52s | **timeout** |
| Docker Hub | 1.34s | **timeout** |

`clash.sh check` reproduces this table on your own network, which is usually more persuasive than
any explanation of how proxies work.

## Install

### One-click install for AI agents

Paste this to your agent:

> Please install the proxy-accelerate skill for me: clone the repository
> https://github.com/Jayvinz/proxy-accelerate and copy the `skills/proxy-accelerate/` folder into
> the directory where this agent loads user-level `SKILL.md`-format skills (create parent
> directories if missing). When done, confirm that SKILL.md exists at the installed path and report
> the path back to me.

### Manual install

```bash
git clone https://github.com/Jayvinz/proxy-accelerate.git
cp -r proxy-accelerate/skills/proxy-accelerate <your-agent-skills-dir>/
```

Windows (PowerShell):

```powershell
git clone https://github.com/Jayvinz/proxy-accelerate.git
Copy-Item -Recurse proxy-accelerate\skills\proxy-accelerate <your-agent-skills-dir>\
```

`<your-agent-skills-dir>` is the folder your agent scans for `SKILL.md`-format skills. If you are
not sure where that is, ask your agent: "which directory do you load skills from?"

### Verify the install

```bash
bash <your-agent-skills-dir>/proxy-accelerate/scripts/clash.sh status
```

Expect `PROXY_AVAILABLE=yes PORT=...`. If you get `PROXY_AVAILABLE=no`, Clash isn't running or its
port isn't in the candidate list — see `skills/proxy-accelerate/references/troubleshooting.md`.

## When it fires

The skill's description carries the trigger conditions, so the agent reaches for it on its own when
a command fails with `ETIMEDOUT`, `ECONNRESET`, `Failed to fetch`, or `Could not resolve host`, or
when you say anything like "download is slow", "install won't finish", "clone keeps timing out".

## Two things it deliberately does not do

**`docker pull`.** Docker CLI reads neither command-line proxy flags nor shell environment
variables — only the daemon config. That is the single case where a config file is genuinely
required, so the skill tells you instead of silently doing it. See
`references/tool-matrix.md`.

**SSH-form git.** `git@github.com:user/repo.git` ignores `HTTP_PROXY` entirely. The skill recommends
switching to an HTTPS URL rather than walking you through `ProxyCommand` setup.

## Layout

```
skills/proxy-accelerate/
├── SKILL.md
├── scripts/
│   └── clash.sh
└── references/
    ├── tool-matrix.md
    └── troubleshooting.md
```

## License

MIT. See [LICENSE](LICENSE).

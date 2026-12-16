<img src="assets/agent-aware-proxy-icon-512.png" width="96" alt="agent-aware-proxy icon">

# agent-aware-proxy

**Finds whatever proxy you're running locally, then passes it explicitly on every command.**

13 clients incl. Clash Verge, Mihomo, V2RayN, sing-box, Shadowsocks, Surge ·
HTTP and SOCKS5 · 10 subcommands · 20+ tools incl. pip, npm, git, Gradle, Maven, curl

> **The one promise: inject only, never persist.**
> It never touches `~/.gitconfig`, `~/.npmrc`, `pip.ini`, `~/.cargo/config.toml`, or your shell
> profile. Proxy settings live and die with the command — so when you turn your proxy off, your
> projects don't break with it.

[中文](README.md) · [Install](#install) · [Usage](#usage) · [Coverage](#coverage) · [What it won't do](#three-things-it-deliberately-does-not-do)

---

## The problem

You keep typing the same sentence to your agent: *"I have a proxy running locally, use it to speed
up the download."* Every new session. Every `pip install` stuck on `Collecting`. Every Gradle sync
spinning for minutes.

The obvious fix — writing the proxy into global config — is a **trap**. Turn the proxy off and every
download in every project fails with a confusing `ECONNREFUSED`. You end up worse than before.

There's a second problem most tools ignore: **people don't all run Clash.** Some run V2RayN on 10809,
some run Shadowsocks with only a SOCKS5 port, some run sing-box on 2080. Hardcoding `7890` covers one
client and fails for everyone else.

## How it works

```
① identify the client by process name   ② verify the port with a real request   ③ inject natively
   verge-mihomo → Clash                    cp.cloudflare.com returns 204            pip ... --proxy http://...
```

Step ② is what matters. An open port proves nothing — it has to actually **reach the internet**.
A 4xx answer is treated as "suspicious" and confirmed with a CONNECT probe (real proxies support
CONNECT; a local dev server or Jupyter only answers "method not supported"), so an open port that
isn't a proxy never gets picked, and a dead node gets caught instead of silently ruining your download.

Results are cached for 5 minutes (see [Detection and caching](#detection-and-caching)), so it won't
re-probe within a session.

## Install

### Let your agent install it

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

`<your-agent-skills-dir>` is the folder your agent scans for `SKILL.md`-format skills. Not sure where
that is? Ask it: "which directory do you load skills from?"

### WorkBuddy GUI install (recommended, no terminal)

<img src="assets/workbuddy-gui-install.png" alt="WorkBuddy skills panel: 专家·技能·连接器 in the left sidebar, the 技能 tab on top, searching for Agent-Aware Proxy and clicking the plus on the card">

Search for `Agent-Aware Proxy` and click the **＋** on its card. It's active immediately — say
"this download is slow" or "pip install won't finish" in any conversation and the agent picks it up.

> Listing data comes from SkillHub, so a freshly published version may take a moment to show up.

### Verify the install

```bash
SKILL=~/.workbuddy/skills/agent-aware-proxy   # replace with your actual install path
env bash "$SKILL/scripts/proxy.sh" status
```

Expected output:

```
PROXY_AVAILABLE=yes TYPE=http HOST=127.0.0.1 PORT=7890 URL=http://127.0.0.1:7890 CLIENT=Clash_Verge LATENCY=371ms SOURCE=live
```

> Examples use `env bash` rather than bare `bash`: some hosts (omp, for one) treat
> `bash <script>` as a tracked sub-script and expand the whole file into hundreds of lines of
> pseudo-code in their Shell Visualization. `env bash` runs as a plain subprocess and shows a
> single command line; behaviour and exit code are identical. Executing
> `"$SKILL/scripts/proxy.sh"` directly works too.

| Field | Meaning |
|---|---|
| `TYPE` | `http` or `socks5` |
| `CLIENT` | Detected client name, spaces shown as underscores (`Clash_Verge` = Clash Verge) |
| `SOURCE` | `live` first probe / `cached` cache hit |
| `LATENCY` | Probe round-trip time |

`PROXY_AVAILABLE=no` with exit code 1 means the proxy isn't running, or its port isn't in the
candidate list — see
[troubleshooting.md](skills/agent-aware-proxy/references/troubleshooting.md).

## Usage

### Commands

```bash
SKILL=~/.workbuddy/skills/agent-aware-proxy
```

| Subcommand | Output | When to use |
|---|---|---|
| `status` | One `KEY=VALUE` line | **The agent's entry point — run this first** |
| `client` | Client name | Confirm what was detected |
| `url` | Proxy URL | Hand to something unaware of proxies, build your own call |
| `env [shell\|ps]` | `export ...` statements | `eval` once, reuse across the whole shell session |
| `wrap <tool> ...` | Paste-ready command | You want to see or copy the actual command |
| `run <cmd> ...` | Executes directly | You don't care about syntax, you just want it to run |
| `fetch <URL> [file]` | Download result | **Big downloads — switches to the proxy when slow** |
| `race <URL>` | Which path to take | The download is driven by another program (e.g. `./gradlew`) |
| `check` | Proxy vs direct latency table | Prove the proxy is actually faster |
| `cache [show\|clear]` | Cache contents / clear | Debug "why does it say there's no proxy" |

Running with no arguments is equivalent to `status`.

### Big downloads: `fetch` switches lanes on its own

This is the most useful part of the whole project. **Don't benchmark first and then decide** —
just start downloading; it will switch by itself if the path is slow:

```bash
env bash "$SKILL/scripts/proxy.sh" fetch https://services.gradle.org/distributions/gradle-9.9.3-bin.zip
```

Real timeline (128.7 MB, SHA-256 matches the official checksum):

| Path | Result |
|---|---|
| Direct only | Stalls around 40 KB/s, never finishes |
| Proxy only | About 30 seconds |
| `fetch` | Detects the stall at 6 s → resumes over the proxy → **14 s total** |

When things are already fast it behaves exactly like a plain download: no warm-up,
no pre-race, no extra wait. You only pay those few seconds when the path is actually slow.

### Why not "ping it first" or "fetch 1 KB to test"

Because **a small request succeeding says nothing about a large file**. Same URL, measured:

| Probe | Conclusion |
|---|---|
| HEAD request | Returns 200 in 0.98 s — looks perfectly fine |
| Actual download, 5 s | Only 0.9 MB came through |

Domain/IP geolocation is just as unreliable: one tested overseas domain resolved to a
domestic IP yet was completely unreachable, and domestic mirrors can be slower than the
proxy. The only valid criterion is "which path is actually faster when downloading for real".

### When the download isn't yours to drive: `race`

`./gradlew`, `npm install`, `pip install` download on their own — the script can't take over,
so the best it can do is advise up front. `race` pulls a small slice of real data over each
path and picks the faster one:

```bash
env bash "$SKILL/scripts/proxy.sh" race https://services.gradle.org/distributions/gradle-9.9.3-bin.zip
# RACE=proxy HOST=services.gradle.org DIRECT=12KB/s VIA=4.3MB/s
```

It costs a few seconds of benchmarking, so **prefer `fetch` whenever you can take over the download**.

### Common tasks

**Installing dependencies** — `run` is the least work; it picks the right syntax per tool:

```bash
env bash "$SKILL/scripts/proxy.sh" run pip install -r requirements.txt
env bash "$SKILL/scripts/proxy.sh" run npm install
env bash "$SKILL/scripts/proxy.sh" run git clone https://github.com/x/y.git
```

**Downloading files / fetching pages / calling APIs** — same `run`, and it isn't only about packages:

```bash
env bash "$SKILL/scripts/proxy.sh" run curl -L -o model.bin https://example.com/model.bin
env bash "$SKILL/scripts/proxy.sh" run curl -s https://api.github.com/repos/x/y
env bash "$SKILL/scripts/proxy.sh" run aria2c -x 8 https://example.com/big.iso
```

**Proxy the whole session** — export the environment once, skip re-probing:

```bash
eval "$(env bash "$SKILL/scripts/proxy.sh" env)"     # use `env ps` in PowerShell
npm install && pip install -r req.txt && cargo build
```

> These are **process-level** environment variables, not global config. They vanish when the terminal
> closes and don't affect other programs.

**See the command without running it** — `wrap` emits something you can paste:

```bash
env bash "$SKILL/scripts/proxy.sh" wrap gradle assembleDebug
# → gradle -Dhttp.proxyHost=127.0.0.1 -Dhttp.proxyPort=7890 ... assembleDebug
```

Add `WRAP_PURE=1` to emit only the command itself, with no comment, for programmatic use.

**Slow Gradle / Android sync** — use `env`, not `wrap`. See
[Gradle's hard limit](#gradles-hard-limit):

```bash
eval "$(env bash "$SKILL/scripts/proxy.sh" env)"
./gradlew assembleDebug
```

### Detection and caching

The first probe takes 0.5–2s. Results are cached in `agent-aware-proxy/state` under the system cache
directory (honours `XDG_CACHE_HOME`, falls back to the temp directory) for 5 minutes.
The cache holds only "which port works" — no credentials — and is **invalidated as soon as the port
stops listening**, so it can never claim a dead proxy is alive.

| Variable | Effect |
|---|---|
| `PROXY_CACHE_TTL=0` | Disable caching for this run |
| `PROXY_NO_CACHE=1` | Force a fresh probe, and don't write to cache |
| `PROXY_HTTP_PORTS=...` | Override HTTP candidate ports (space-separated) |
| `PROXY_SOCKS_PORTS=...` | Override SOCKS5 candidate ports |
| `PROXY_PROBE_PRIMARY=...` | Change the primary probe target (default `http://cp.cloudflare.com/`) |
| `PROXY_PROBE_TIMEOUT=4` | Per-probe timeout in seconds |
| `WRAP_PURE=1` | `wrap` emits only the command, no comment |

With `PROXY_NO_CACHE=1` the cache is **neither read nor written**. That's deliberate: otherwise one
ad-hoc probe (experimenting with new port candidates, say) would poison the real cache and make
subsequent `status` calls report a false result.

## Coverage

### Clients (13)

Clash Verge · Mihomo · Clash · V2RayN · Xray · V2Ray · sing-box · Hiddify ·
NekoRay · Shadowsocks · Surge · Quantumult X · Privoxy

Detection is by **process name**, not config files. The client name is for display and logging only —
what actually decides whether things work is the port probe. So **a client not on this list still
works**, as long as it listens on a candidate port or you point `PROXY_HTTP_PORTS` at it.

### Tool syntax

`wrap` and `run` use each tool's **actual** supported syntax rather than dumping environment
variables everywhere. Measured output (HTTP proxy, `127.0.0.1:7890`):

| Tool | Emitted form |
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
| `gradle` / `mvn` (incl. wrappers) | `-Dhttp.proxyHost=... -Dhttp.proxyPort=... -Dhttps.*` |
| anything else | Fallback injects `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY` plus lowercase variants |

In SOCKS5 mode the syntax adapts: `socks5h://` for git (proxy-side DNS, dodges poisoning),
`--socks5-hostname` for curl, `--socks5://` elsewhere.

Full matrix and hand-written equivalents:
[tool-matrix.md](skills/agent-aware-proxy/references/tool-matrix.md).

### Ports

| Type | Candidate ports (in priority order) |
|---|---|
| HTTP | 7890, 7897, 7891, 10809, 1081, 2080, 8888, 8118, 6152, 12334, 20171, 8080, 1080 |
| SOCKS5 | 7891, 10808, 1080, 7898, 6153, 2081, 12335, 7897, 7890 |

HTTP first, SOCKS5 as fallback. A failed HTTP probe is retried once so an intermittent hiccup can't
misclassify a mixed port (like Clash's 7890, which speaks both) as SOCKS.

### Three traps the script already avoids

You can't find these without reading the docs, and you don't need to — they're handled:

**wget has no SOCKS5 support.** Put `socks5://` in `http_proxy` and wget neither errors nor uses it —
it **silently falls back to a direct connection**. You believe the proxy is on while traffic goes out
bare. When only a SOCKS port is available, the script tells you to switch to `curl --socks5-hostname`.

**aria2c ignores `HTTP_PROXY` entirely.** It only honours `--all-proxy` and friends; exporting
environment variables does nothing.

**Go programs reject `HTTP_PROXY=socks5://`** with `unsupported protocol scheme`, which is worse than
having no proxy at all. So in SOCKS mode the script exports `ALL_PROXY` only and never touches
`HTTP_PROXY`. In HTTP mode it exports both upper and lower case, since curl, wget, and Python favour
the lowercase ones.

### Gradle's hard limit

Gradle reads proxies through JVM system properties, so `-D` works. But **with `./gradlew`, the step
that downloads the distribution can't receive `-D`** — `gradlew` is a shell script that has to fetch
Gradle before a JVM exists, and at that point system properties don't exist either.

So: **use `wrap` for dependency resolution, `env` for the wrapper download.** If unsure, just use
`env` — it covers both phases at once.

## Measured, not assumed

Measured on Clash Verge (HTTP 7890) with `curl -w '%{http_code} %{time_total}'`, 15s per-request
timeout:

| Target | Via proxy | Direct |
|---|---|---|
| npm registry | 0.48s | 1.02s |
| GitHub | 0.65s | **15.0s timeout** |
| PyPI | 2.96s | **15.0s timeout** |
| HuggingFace | 0.50s | **timeout** |
| Docker Hub | 1.11s | **timeout** |

On some networks these hosts don't just get slow when reached directly — they time out entirely.

`proxy.sh check` reproduces this table on your own network, which is more persuasive than any
explanation of how proxies work. Numbers move with node and time of day; read the order of magnitude,
not the decimals.

> **The Docker Hub row measures reachability of `registry-1.docker.io`, not `docker pull`
> throughput.** The daemon issues that request, and a command-line proxy cannot touch it (next
> section).

## Three things it deliberately does not do

**`docker pull`.** Docker CLI reads neither command-line proxy flags nor shell environment variables —
only the daemon config (`proxies.default` in `~/.docker/config.json`, or Settings → Resources →
Proxies in Docker Desktop). That's the single case where a config file is genuinely required, so the
skill **tells you** instead of silently writing it. See
[tool-matrix.md](skills/agent-aware-proxy/references/tool-matrix.md#docker-pull).

**SSH-form git.** `git@github.com:user/repo.git` ignores `HTTP_PROXY` entirely. The skill recommends
switching to an HTTPS URL rather than walking you through `ProxyCommand` setup.

**`ssh` / `scp` / `rsync`.** These speak TCP, not HTTP, so proxy environment variables do nothing for
them. Stuffing the variables in would only create the illusion that they work. The skill emits the
command untouched and shows the `ProxyCommand` form if you want it.

## When it fires

The skill's `description` carries the trigger conditions, so the agent reaches for it on its own when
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
| "docker pull is stuck" | Docker Hub blocked (needs a daemon-level config, see above) |

## Requirements

| Requirement | Why | If missing |
|---|---|---|
| **bash ≥ 4** | Uses `${var//x/y}` and other bash features | Won't run (macOS ships bash 3.2; install a newer one) |
| **curl ≥ 7.30** | Port pre-check, outbound probing and `check` all go through it | Warns at startup, `status` returns `no REASON=no-curl` |
| GNU `date` | Measures probe latency (`date +%s%N`) | Runs, but `LATENCY` reports nonsense |

On Windows, Git Bash and WSL both work. Native PowerShell can't run `.sh` — call it through bash.

## Layout

```
skills/agent-aware-proxy/
├── SKILL.md                        # The skill spec (this is what the agent reads)
├── scripts/
│   └── proxy.sh                    # All the logic (single file, no external deps)
└── references/
    ├── tool-matrix.md              # Per-tool native proxy syntax
    └── troubleshooting.md          # 8 common failure modes
```

## License

MIT. See [LICENSE](LICENSE).

#!/usr/bin/env bash
# proxy.sh — agent-aware-proxy
# 探测本机常用 VPN/代理软件的本地端口，并按各工具原生语法把代理显式拼到命令行上。
# 设计原则：只读探测 + 按次注入。绝不写入任何全局配置（gitconfig/npmrc/pip.ini/shell profile）。
set -uo pipefail

# ---------- 候选端口 ----------
# 覆盖主流客户端；顺序即优先级（靠前的更常见，命中更快）
HTTP_PORTS="${PROXY_HTTP_PORTS:-7890 7897 7891 10809 1081 2080 8888 8118 6152 20171 8080 1080}"
SOCKS_PORTS="${PROXY_SOCKS_PORTS:-7891 10808 1080 7898 6153 2081 7897 7890}"

# ---------- 缓存 ----------
# 缓存位置：优先 XDG（不随 $TMPDIR 被清），失败则退回临时目录
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/agent-aware-proxy"
CACHE_FILE="$CACHE_DIR/state"
CACHE_TTL="${PROXY_CACHE_TTL:-300}"   # 秒；0 表示禁用缓存

c_green() { printf '\033[32m%s\033[0m\n' "$1"; }
c_red()   { printf '\033[31m%s\033[0m\n' "$1"; }
c_dim()   { printf '\033[90m%s\033[0m\n' "$1"; }

# ---------- 识别代理客户端 ----------
detect_client() {
  local out=""
  if command -v tasklist >/dev/null 2>&1; then
    out=$(tasklist 2>/dev/null)
  elif command -v ps >/dev/null 2>&1; then
    out=$(ps -A -o comm= 2>/dev/null)
  fi
  [ -z "$out" ] && { echo "unknown"; return; }

  case "$out" in
    *verge-mihomo*|*clash-verge*)   echo "Clash Verge" ;;
    *clash*meta*|*mihomo*)          echo "Mihomo" ;;
    *clash*)                        echo "Clash" ;;
    *v2rayN*|*v2rayn*)              echo "V2RayN" ;;
    *xray*)                         echo "Xray" ;;
    *v2ray*)                        echo "V2Ray" ;;
    *sing-box*|*singbox*)           echo "sing-box" ;;
    *Hiddify*|*hiddify*)            echo "Hiddify" ;;
    *nekoray*|*nekobox*)            echo "NekoRay" ;;
    *shadowsocks*)                  echo "Shadowsocks" ;;
    *trojan*)                       echo "Trojan" ;;
    *Surge*)                        echo "Surge" ;;
    *Quantumult*)                   echo "Quantumult X" ;;
    *privoxy*)                      echo "Privoxy" ;;
    *)                              echo "unknown" ;;
  esac
}

# ---------- 端口可用性 ----------
tcp_open() { (echo > "/dev/tcp/127.0.0.1/$1") >/dev/null 2>&1; }

# HTTP 代理：真实请求验证能出网
# 混合端口（如 Clash 的 7890）两种协议都通，HTTP 应优先；
# 单次请求偶发超时会误判成 SOCKS，故失败后重试一次。
http_works() {
  local port="$1" code attempt
  for attempt in 1 2; do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 6 \
           -x "http://127.0.0.1:${port}" https://registry.npmjs.org/ 2>/dev/null)
    case "$code" in 200|301|302|403|404) return 0 ;; esac
  done
  return 1
}

# SOCKS5 代理：走 socks5h 让代理解析 DNS
socks_works() {
  local port="$1" code attempt
  for attempt in 1 2; do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 6 \
           --socks5-hostname "127.0.0.1:${port}" https://registry.npmjs.org/ 2>/dev/null)
    case "$code" in 200|301|302|403|404) return 0 ;; esac
  done
  return 1
}

# ---------- 缓存读写 ----------
# 缓存格式: <时间戳> <类型> <端口> <延迟> <客户端名（下划线化）>
cache_read() {
  [ "$CACHE_TTL" = "0" ] && return 1
  [ -r "$CACHE_FILE" ] || return 1

  local ts type port latency client now age
  read -r ts type port latency client < "$CACHE_FILE" 2>/dev/null || return 1
  [ -n "${ts:-}" ] && [ -n "${port:-}" ] && [ -n "${client:-}" ] || return 1

  now=$(date +%s)
  age=$(( now - ts ))
  [ "$age" -lt 0 ] && return 1          # 时钟回拨，视为失效
  [ "$age" -gt "$CACHE_TTL" ] && return 1

  # 端口必须还开着，否则缓存作废（代理已关闭）
  tcp_open "$port" || return 1

  # 客户端名保持下划线形式输出，否则空格会破坏下游的列解析；显示时再还原
  echo "$type $port $latency $client"
  return 0
}

cache_write() {
  local type="$1" port="$2" latency="$3" client="$4"
  [ "$CACHE_TTL" = "0" ] && return 0
  mkdir -p "$CACHE_DIR" 2>/dev/null || return 0
  printf '%s %s %s %s %s\n' "$(date +%s)" "$type" "$port" "$latency" "${client// /_}" \
    > "$CACHE_FILE" 2>/dev/null || true
}

cache_clear() { rm -f "$CACHE_FILE" 2>/dev/null || true; }

# ---------- 主探测 ----------
# 输出四列: <类型> <端口> <延迟> <客户端名>
# 客户端名一并走输出流，因为调用方多用 $(probe)，子 shell 里的全局变量传不出去。
probe() {
  local port t0 t1 dt cname
  # PROXY_NO_CACHE=1 表示"既不吃缓存，也不写缓存"——否则一次临时探测
  # （比如改变端口候选做实验）会污染真实缓存，导致后续 status 读到假结果。
  local no_cache="${PROXY_NO_CACHE:-0}"

  if [ "$no_cache" != "1" ]; then
    local hit
    hit=$(cache_read)
    [ -n "$hit" ] && { echo "$hit cached"; return 0; }
  fi

  for port in $HTTP_PORTS; do
    tcp_open "$port" || continue
    t0=$(date +%s%N 2>/dev/null || echo 0)
    if http_works "$port"; then
      t1=$(date +%s%N 2>/dev/null || echo 0)
      dt=$(( (t1 - t0) / 1000000 ))
      cname=$(detect_client); cname="${cname/ /_}"
      [ "$no_cache" != "1" ] && cache_write http "$port" "${dt}ms" "$cname"
      echo "http $port ${dt}ms $cname live"; return 0
    fi
  done
  for port in $SOCKS_PORTS; do
    tcp_open "$port" || continue
    t0=$(date +%s%N 2>/dev/null || echo 0)
    if socks_works "$port"; then
      t1=$(date +%s%N 2>/dev/null || echo 0)
      dt=$(( (t1 - t0) / 1000000 ))
      cname=$(detect_client); cname="${cname/ /_}"
      [ "$no_cache" != "1" ] && cache_write socks5 "$port" "${dt}ms" "$cname"
      echo "socks5 $port ${dt}ms $cname live"; return 0
    fi
  done

  [ "$no_cache" != "1" ] && cache_clear
  return 1
}

url_of() { [ "$1" = "http" ] && echo "http://127.0.0.1:$2" || echo "socks5://127.0.0.1:$2"; }

# ---------- status：给 agent 的感知入口 ----------
cmd_status() {
  local r type port latency client url src
  if ! r=$(probe); then
    echo "PROXY_AVAILABLE=no"
    c_dim "未发现可用代理。已尝试 HTTP: $HTTP_PORTS" >&2
    c_dim "以及 SOCKS5: $SOCKS_PORTS" >&2
    c_dim "自定义: PROXY_HTTP_PORTS=7890 $0 status" >&2
    return 1
  fi
  read -r type port latency client src <<< "$r"
  url=$(url_of "$type" "$port")

  echo "PROXY_AVAILABLE=yes TYPE=${type} HOST=127.0.0.1 PORT=${port} URL=${url} CLIENT=${client} LATENCY=${latency} SOURCE=${src}"
  c_dim "客户端: ${client//_/ } | ${url} | ${latency} (${src})" >&2
  return 0
}

# 输出可直接 eval 的环境变量，供同一会话内复用、避免重复探测
cmd_env() {
  local r type port latency url fmt="${1:-shell}"
  if ! r=$(probe); then return 1; fi
  read -r type port latency _client _src <<< "$r"
  url=$(url_of "$type" "$port")

  case "$fmt" in
    ps|powershell)
      printf '$env:HTTP_PROXY="%s"; $env:HTTPS_PROXY="%s"; $env:ALL_PROXY="%s"; $env:NO_PROXY="127.0.0.1,localhost,::1"\n' \
        "$url" "$url" "$url"
      ;;
    *)
      printf 'export HTTP_PROXY=%s HTTPS_PROXY=%s ALL_PROXY=%s NO_PROXY=127.0.0.1,localhost,::1\n' \
        "$url" "$url" "$url"
      ;;
  esac
}

cmd_url() {
  local r type port latency
  r=$(probe) || return 1
  read -r type port latency _client _src <<< "$r"
  url_of "$type" "$port"
}

# ---------- 按工具生成命令行 ----------
build_cmd() {
  local url="$1" type="$2"; shift 2
  local tool="$1"; shift
  local base; base=$(basename "$tool")
  local hp="$url"

  case "$base" in
    git)
      local u="$url"
      [ "$type" = "socks5" ] && u="socks5h://127.0.0.1:${url##*:}"
      CMD=("$tool" -c "http.proxy=$u" -c "https.proxy=$u" "$@") ;;
    npm|npx|pnpm|pnpx)
      CMD=("$tool" "$@" "--proxy=$hp" "--https-proxy=$hp") ;;
    pip|pip3)
      CMD=("$tool" "$@" "--proxy" "$hp") ;;
    yarn)
      CMD=("$tool" "$@" "--proxy" "$hp" "--https-proxy" "$hp") ;;
    # ---- 传输/下载类：普通文件下载与接口访问 ----
    curl)
      if [ "$type" = "socks5" ]; then
        # socks5h 让代理解析 DNS（目标域名不在本地解析，避免 DNS 污染）
        CMD=("$tool" "--socks5-hostname" "127.0.0.1:${url##*:}" "$@")
      else
        CMD=("$tool" "-x" "$hp" "$@")
      fi ;;
    wget|wget2)
      if [ "$type" = "socks5" ]; then
        # GNU wget / wget2 都不支持 SOCKS：写进环境变量也会被静默忽略而回落到直连，
        # 这是最坑的一种失败——看起来加了代理，其实没有。所以显式提示换工具。
        CMD=("$tool" "$@")
        NOTE="wget 不支持 SOCKS5 代理（会静默回落直连）。改用 curl --socks5-hostname 127.0.0.1:${url##*:}，或让客户端同时开启 HTTP 端口"
      else
        # -e use_proxy=yes 必需：distro 版 wget 的默认值不一定为 on
        CMD=("$tool" "-e" "use_proxy=yes" \
             "-e" "http_proxy=$hp" "-e" "https_proxy=$hp" \
             "-e" "ftp_proxy=$hp" "$@")
      fi ;;
    aria2c)
      # aria2c 完全不读 HTTP_PROXY 环境变量，只有 --*-proxy 系列参数有效
      if [ "$type" = "socks5" ]; then
        CMD=("$tool" "--all-proxy=socks5://127.0.0.1:${url##*:}" "$@")
      else
        CMD=("$tool" "--all-proxy=$hp" "$@")
      fi ;;
    http|https|httpie|xh|curlie)
      # HTTPie / xh 只认自己的 --proxy，且要写成 "协议:代理" 的形式
      if [ "$type" = "socks5" ]; then
        CMD=(env "ALL_PROXY=socks5://127.0.0.1:${url##*:}" \
             "all_proxy=socks5://127.0.0.1:${url##*:}" "$tool" "$@")
      else
        CMD=("$tool" "--proxy=http:$hp" "--proxy=https:$hp" "$@")
      fi ;;
    cargo)
      CMD=("$tool" --config "http.proxy=\"$hp\"" "$@") ;;
    gradle|gradlew|mvn|mvnw)
      # JVM 系走系统属性，-D 必须放在任务名之前。
      # 注意：这些系统属性只作用于 JVM，对 wrapper 下载发行版无效（那一步要先有发行版才能跑）。
      local host portnum
      host="${hp#*://}"; host="${host%%:*}"
      portnum="${hp##*:}"
      CMD=("$tool" \
        "-Dhttp.proxyHost=$host" "-Dhttp.proxyPort=$portnum" \
        "-Dhttps.proxyHost=$host" "-Dhttps.proxyPort=$portnum" \
        "-Dhttp.nonProxyHosts=localhost|127.0.0.1|::1" \
        "$@") ;;
    docker)
      CMD=("$tool" "$@")
      NOTE="docker pull 不认命令行代理：改配 ~/.docker/config.json 的 proxies.default" ;;
    winget|choco|scoop)
      # 包管理器走系统 WinINet / 自身配置，没有命令行代理开关
      CMD=("$tool" "$@")
      NOTE="$tool 不支持命令行代理：winget 跟随系统代理设置，choco 需 choco config set proxy" ;;
    ssh|scp|sftp|rsync|nc|telnet)
      # 这类是 TCP 层直连，HTTP 代理帮不上；硬塞环境变量只会让人误以为生效
      CMD=("$tool" "$@")
      NOTE="$tool 走 TCP 而非 HTTP，代理无效；需要时用 ssh -o ProxyCommand='nc -X connect -x 127.0.0.1:${url##*:} %h %p'" ;;
    *)
      # 通用兜底：大小写各导一份。很多程序（curl / wget / Python / Ruby）
      # 优先读小写，只给大写会漏掉一部分。
      if [ "$type" = "socks5" ]; then
        # 不给 HTTP_PROXY 塞 socks5:// —— Go 一类工具会直接报
        # "unsupported protocol scheme"，反而让命令失败。
        CMD=(env "ALL_PROXY=socks5://127.0.0.1:${url##*:}" \
             "all_proxy=socks5://127.0.0.1:${url##*:}" \
             "NO_PROXY=127.0.0.1,localhost,::1" \
             "no_proxy=127.0.0.1,localhost,::1" "$tool" "$@")
        NOTE="$tool 只认 HTTP 代理时可能不生效；建议让客户端同时开启 HTTP 端口"
      else
        CMD=(env "HTTP_PROXY=$hp" "HTTPS_PROXY=$hp" "ALL_PROXY=$hp" \
             "http_proxy=$hp" "https_proxy=$hp" "all_proxy=$hp" \
             "NO_PROXY=127.0.0.1,localhost,::1" \
             "no_proxy=127.0.0.1,localhost,::1" "$tool" "$@")
      fi ;;
  esac
}

cmd_wrap() {
  if [ $# -lt 2 ]; then c_red "用法: $0 wrap <工具> [参数...]"; return 1; fi
  local r type port latency url
  NOTE=""
  if ! r=$(probe); then
    c_dim "# 代理不可用，已原样输出命令" >&2
    printf '%q ' "$@"; echo; return 0
  fi
  read -r type port latency _client _src <<< "$r"
  url=$(url_of "$type" "$port")

  build_cmd "$url" "$type" "$@"
  printf '%q ' "${CMD[@]}"; echo
  [ "${WRAP_PURE:-0}" = "1" ] && return 0

  if [ -n "$NOTE" ]; then
    c_dim "# $NOTE" >&2
  elif [ "$type" = "socks5" ]; then
    c_dim "# SOCKS5 代理；只认 HTTP 代理的工具需让客户端同时开启 http 端口" >&2
  else
    c_dim "# HTTP 代理 $url（仅本命令生效，不落盘）" >&2
  fi
}

cmd_run() {
  if [ $# -lt 1 ]; then c_red "用法: $0 run <命令...>"; return 1; fi
  local r type port latency url
  NOTE=""
  if ! r=$(probe); then
    c_dim "[proxy] 代理不可用，直连执行" >&2
    "$@"; return $?
  fi
  read -r type port latency _client _src <<< "$r"
  url=$(url_of "$type" "$port")
  build_cmd "$url" "$type" "$@"
  # 工具本身不吃代理时给出警告，避免"看起来走了代理其实没有"
  [ -n "$NOTE" ] && c_dim "[proxy] 注意: $NOTE" >&2
  c_dim "[proxy] $url :: $*" >&2
  "${CMD[@]}"
}

# ---------- 测速对比 ----------
cmd_check() {
  local r type port latency url
  if ! r=$(probe); then c_red "无可用代理，无法对比"; return 1; fi
  read -r type port latency _client _src <<< "$r"
  url=$(url_of "$type" "$port")

  printf '客户端: %s   代理: %s   延迟: %s\n\n' "$_client" "$url" "$latency"
  printf '%-20s %-16s %-16s\n' "目标" "经代理" "直连"
  printf '%-20s %-16s %-16s\n' "--------------------" "----------------" "----------------"

  probe_one() {
    local target="$1" use_proxy="$2" out code t
    local pflag=(-x "$url")
    [ "$type" = "socks5" ] && pflag=(--socks5-hostname "127.0.0.1:${port}")
    if [ "$use_proxy" = "1" ]; then
      out=$(curl -s -o /dev/null -w '%{http_code} %{time_total}' --max-time 15 "${pflag[@]}" "$target" 2>/dev/null)
    else
      out=$(curl --noproxy '*' -s -o /dev/null -w '%{http_code} %{time_total}' --max-time 15 "$target" 2>/dev/null)
    fi
    code="${out%% *}"; t="${out##* }"
    if [ -z "$out" ]; then echo "失败"; return; fi
    if [ "$code" = "000" ]; then echo "超时"; else printf '%ss' "$t"; fi
  }
  row() { printf '%-20s %-16s %-16s\n' "$1" "$(probe_one "$2" 1)" "$(probe_one "$2" 0)"; }

  row "npm registry" "https://registry.npmjs.org/"
  row "GitHub"       "https://github.com/"
  row "PyPI"         "https://pypi.org/simple/"
  row "HuggingFace"  "https://huggingface.co/"
  row "Docker Hub"   "https://registry-1.docker.io/v2/"
}

case "${1:-status}" in
  status)  cmd_status ;;
  url)     cmd_url ;;
  env)     shift; cmd_env "${1:-shell}" ;;
  client)  detect_client ;;
  wrap)    shift; cmd_wrap "$@" ;;
  run)     shift; cmd_run "$@" ;;
  check)   cmd_check ;;
  cache)
    case "${2:-show}" in
      show)  [ -r "$CACHE_FILE" ] && cat "$CACHE_FILE" || echo "(无缓存)" ;;
      clear) cache_clear; c_green "缓存已清空" ;;
      *) echo "用法: $0 cache [show|clear]" ;;
    esac ;;
  *) echo "用法: $0 {status|url|env [shell|ps]|client|wrap <工具> [参数...]|run <命令...>|check|cache [show|clear]}"; exit 1 ;;
esac

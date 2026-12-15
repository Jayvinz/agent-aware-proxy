#!/usr/bin/env bash
# proxy.sh — agent-aware-proxy
# 探测本机常用代理软件的本地端口，并按各工具原生语法把代理显式拼到命令行上。
# 设计原则：只读探测 + 按次注入。绝不写入任何全局配置（各工具的全局配置、shell 启动脚本）。
set -uo pipefail

# ---------- 候选端口 ----------
# 覆盖主流客户端；顺序即优先级（靠前的更常见，命中更快）。
# 这份列表必须与 references/troubleshooting.md 的客户端端口表保持一致，
# 否则文档承诺"能自动识别"而脚本实际探不到。
HTTP_PORTS="${PROXY_HTTP_PORTS:-7890 7897 7891 10809 1081 2080 8888 8118 6152 12334 20171 8080 1080}"
SOCKS_PORTS="${PROXY_SOCKS_PORTS:-7891 10808 1080 7898 6153 2081 12335 7897 7890}"

# ---------- 探测靶 ----------
# 选靶原则：走代理路径短、无重定向、体积极小、不会被节点规则 REJECT。
# 实测 cp.cloudflare.com 每次都能在 1s 内返回 204，是最稳的主靶。
# 不用 gstatic/generate_204 —— 部分节点规则直接 REJECT，会误判成"代理不可用"。
# 备用靶用于主靶被规则拦截时兜底，避免漏报整个代理。
PROBE_PRIMARY="${PROXY_PROBE_PRIMARY:-http://cp.cloudflare.com/}"
PROBE_FALLBACK="${PROXY_PROBE_FALLBACK:-https://registry.npmjs.org/ https://github.com/}"
PROBE_TIMEOUT="${PROXY_PROBE_TIMEOUT:-4}"   # 单次超时（秒）


# ---------- 缓存 ----------
# 缓存位置：尊重 XDG 缓存目录约定；未设置时退回系统临时目录。
# 内容只有「端口 + 延迟」一行纯文本，不含任何凭据。
if [ -n "${XDG_CACHE_HOME:-}" ]; then
  CACHE_DIR="$XDG_CACHE_HOME/agent-aware-proxy"
else
  CACHE_DIR="${TMPDIR:-/tmp}/agent-aware-proxy-cache"
fi
CACHE_FILE="$CACHE_DIR/state"
CACHE_TTL="${PROXY_CACHE_TTL:-300}"   # 秒；0 表示禁用缓存

c_green() { printf '\033[32m%s\033[0m\n' "$1"; }
c_red()   { printf '\033[31m%s\033[0m\n' "$1"; }
c_yellow(){ printf '\033[33m%s\033[0m\n' "$1"; }
c_dim()   { printf '\033[90m%s\033[0m\n' "$1"; }

# ---------- 运行环境自检 ----------
# curl 是本脚本唯一的硬依赖：端口预检和出网探测都靠它。缺了就当场说清楚，
# 而不是让 status 静默地一律返回 no（那种失败最难诊断）。
HAVE_CURL=0
if command -v curl >/dev/null 2>&1; then
  HAVE_CURL=1
else
  c_yellow "[proxy] 警告: 找不到 curl —— 端口预检与出网探测都靠它，只能按「无可用代理」处理" >&2
fi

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
    *Surge*)                        echo "Surge" ;;
    *Quantumult*)                   echo "Quantumult X" ;;
    *privoxy*)                      echo "Privoxy" ;;
    *)                              echo "unknown" ;;
  esac
}

# ---------- 端口可用性 ----------
# 为什么不用 /dev/tcp：MSYS / Git Bash 以及部分精简编译的 bash 没开 net redirections，
# /dev/tcp 这个路径根本不存在。用它做预检会让所有候选端口在进入真实出网探测之前就被
# continue 掉，于是 status 恒返回 no —— 而代理其实好得很（issue #1）。
#
# 这类环境里 `[ -e /dev/tcp ]` / `[ -d /dev/tcp ]` 都是 false，靠它判断同样不可靠：
# 即便 bash 支持 /dev/tcp，它也不是真实文件系统入口，Linux 上照样返回 false。
#
# 所以改用 curl 探端口——它本来就是硬依赖，退出码还能区分"连不上"和"连上了但没说人话"。
#   --noproxy '*'      环境里若已有 HTTP_PROXY / ALL_PROXY，curl 会把这个请求交给那个代理，
#                      于是每个端口都"连得上"，预检恒通过、缓存永不失效。必须强制直连。
#   --connect-timeout  只关心 TCP 能否建立，不等响应体
#   --max-time         兜住"连上了但一直不回话"的服务。回环端口正常都是毫秒级，
#                      1 秒绰绰有余；真超时了也只是 exit 28，照样判"开着"，不会漏
# 只有退出码 7（failed to connect）才判为无人监听。52 empty reply / 56 recv failure /
# 35 TLS 握手失败都说明连接已经建立——SOCKS5 端口收到 HTTP 请求正是这种反应。
tcp_open() {
  # 没有 curl 就一律判"没人监听"：不是自以为端口开着把活干下去，而是让整条探测链
  # 干脆失败。这样缓存里的旧结果也不会在没有验证能力时被当成有效值读出来。
  [ "$HAVE_CURL" = "1" ] || return 1
  local rc=0
  curl -s -o /dev/null --noproxy '*' --connect-timeout 1 --max-time 1 \
       "http://127.0.0.1:${1}/" 2>/dev/null || rc=$?
  [ "$rc" -eq 7 ] && return 1
  return 0
}

# 判定"出网成功"的状态码。三态，因为 4xx 本身是有歧义的：
#   0 = 是真代理（拿到了目标站点的真实响应）
#   1 = 不是代理（000 是 curl 连不上，其余是没法解释的响应）
#   2 = 可疑：4xx 既可能是"代理通了、只是节点把目标站点拒了"，
#       也可能是"这端口压根不是代理，只是本机某个 HTTP 服务对代理式请求回了 404"
#       （Jupyter 的 8888、各种 dev server 的 8080 都在候选端口表里）。
# 可疑的交给 _probe_connect 定夺，不要在这里直接采信。
_probe_ok() {
  case "$1" in
    200|204|301|302|307|308) return 0 ;;
    403|404|405)             return 2 ;;
  esac
  return 1
}

# 用 CONNECT 给 4xx 消歧：真代理会认真回应 CONNECT（200 隧道建成 / 407 要认证 /
# 502、503、504 上游失败），而本地普通 HTTP 服务只会回"不支持这个方法"——
# python 是 501，nginx 是 400。%{http_connect} 正好是 CONNECT 请求的响应码，
# 000 表示压根没拿到 CONNECT 响应。
# 注意 501 必须判"不是代理"：它字面意思就是"不支持这个方法"，是普通服务的招牌反应；
# 只有 502/503/504 才是"代理想做但上游不通"。这个区别不写死就会把 dev server 放过去。
# 只有出现 4xx 才会走到这里，正常代理不多花一次请求。
_probe_connect() {
  local port="$1" hc
  hc=$(curl -s -o /dev/null -w '%{http_connect}' --max-time "$PROBE_TIMEOUT" \
       -x "http://127.0.0.1:${port}" "https://$(_host_of "$PROBE_PRIMARY")/" 2>/dev/null)
  case "$hc" in 2??|407|502|503|504) return 0 ;; esac
  return 1
}

# 用给定代理形态验证能否出网。
# 先用单个主靶（快，通常 <1s）；失败再用备用靶逐个试。
# 为什么要备用靶：某些节点规则会把特定域名 REJECT，只打一个目标会把
# "规则拦截"误判成"代理不可用"，进而漏报整个代理。
_probe_via() {
  local kind="$1" port="$2" u code rc ambiguous=0
  local curlproxy
  if [ "$kind" = "socks5" ]; then
    curlproxy=(--socks5-hostname "127.0.0.1:${port}")
  else
    curlproxy=(-x "http://127.0.0.1:${port}")
  fi

  for u in "$PROBE_PRIMARY" $PROBE_FALLBACK; do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time "$PROBE_TIMEOUT" \
           "${curlproxy[@]}" "$u" 2>/dev/null)
    _probe_ok "$code"; rc=$?
    [ "$rc" -eq 0 ] && return 0
    [ "$rc" -eq 2 ] && ambiguous=1
  done

  # 一圈下来只见过 4xx：可能是真代理（节点把这些靶子都拒了），也可能根本不是代理。
  # SOCKS5 不存在这种歧义——非 SOCKS 服务连握手都过不去。
  if [ "$ambiguous" = "1" ] && [ "$kind" = "http" ]; then
    _probe_connect "$port" && return 0
  fi
  return 1
}

# HTTP 代理：混合端口（如 Clash 的 7890）两种协议都通，HTTP 应优先。
# 重试一次以抵御偶发抖动；两次都失败才判定不是 HTTP 代理。
http_works() {
  local port="$1"
  _probe_via http "$port" && return 0
  _probe_via http "$port" && return 0
  return 1
}

# SOCKS5 代理：同样给两次机会
socks_works() {
  local port="$1"
  _probe_via socks5 "$port" && return 0
  _probe_via socks5 "$port" && return 0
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

# ---------- 两条路实测对比 ----------
# 解决的真实问题：小请求通 ≠ 大文件能下。
# 实测 services.gradle.org：HEAD 请求 0.98s 正常返回，但直连 5s 只拿到 0.9MB，
# 而走代理 5s 拿到 84MB —— 相差约 90 倍。只看"站点可达"必然误判。
#
# 所以判据不是"能不能访问"，而是"同样的下载动作，哪条路真的更快"。
# 这样不依赖 ICMP ping（很多服务器不回应），也不依赖地理/国别假设——
# 直连更快就走直连，代理更快就走代理，在任何网络环境下都成立。
#
# 注意：这里只是**预估**，用于无法接管下载过程的场景（如 ./gradlew、npm install）。
# 能接管下载时用 fetch（见下），它不预先测速，而是边下边判、慢就换路。

BENCH_SECS="${PROXY_BENCH_SECS:-2}"          # 每轮测多久
BENCH_ROUNDS="${PROXY_BENCH_ROUNDS:-2}"      # 每条路测几轮，取最快的一轮
BENCH_RANGE="${PROXY_BENCH_RANGE:-8388608}"  # 单轮最多读多少字节（8MB），防流量浪费
BENCH_OK="${PROXY_BENCH_OK:-1048576}"        # 直连达到此速度（1MB/s）就不必再测代理

# 限时截断下载，输出 "<字节数> <速度>"
# -r 限制单轮最多读 BENCH_RANGE 字节，避免为了测速白下整个大文件；
# --max-time 兜住慢链路。真的下完了 speed_download 仍按实际耗时算，不会虚高。
_measure_throughput() {
  local url="$1" use_proxy="$2" proxy_url="$3" out
  local pflag=()
  if [ "$use_proxy" = "1" ]; then
    case "$proxy_url" in
      socks5://*) pflag=(--socks5-hostname "${proxy_url#socks5://}") ;;
      *)          pflag=(-x "$proxy_url") ;;
    esac
  else
    pflag=(--noproxy '*')
  fi

  out=$(curl -sL "${pflag[@]}" --max-time "$BENCH_SECS" -r "0-$BENCH_RANGE" \
        -o /dev/null -w '%{size_download} %{speed_download}' "$url" 2>/dev/null)
  echo "${out:-0 0}"
}

# 多轮采样取最快的一轮。
# 单轮不可靠：同一条链路连测三次可能从 40KB/s 跳到 4.6MB/s。
# 判断关心的是「这条路能跑多快」，抖动属于噪声，取最大值才是对能力的估计。
# 输出 "<最大速度> <该轮字节数>"
_best_speed() {
  local url="$1" use_proxy="$2" proxy_url="$3"
  local i out size spd best=0 best_size=0
  for i in $(seq 1 "$BENCH_ROUNDS"); do
    out=$(_measure_throughput "$url" "$use_proxy" "$proxy_url")
    size=$(_to_int "${out%% *}")
    spd=$(_to_int "${out##* }")
    if [ "$spd" -gt "$best" ]; then best="$spd"; best_size="$size"; fi
  done
  echo "$best $best_size"
}

_host_of() {
  local h="${1#*://}"
  h="${h%%/*}"
  h="${h%%:*}"
  echo "$h"
}

# 把 curl -w 的输出转成整数（该值可能带小数，也可能为空）
_to_int() {
  local v="${1:-0}"
  v="${v%%.*}"
  case "$v" in ''|*[!0-9]*) v=0 ;; esac
  echo "$v"
}

_fmt_bytes() {
  local b="$1"
  if [ "$b" -ge 1048576 ]; then
    echo "$((b / 1048576)).$(( (b % 1048576) * 10 / 1048576 ))MB"
  elif [ "$b" -ge 1024 ]; then
    echo "$((b / 1024))KB"
  else
    echo "${b}B"
  fi
}

_fmt_speed() {
  local s="$1"
  if [ "$s" -ge 1048576 ]; then
    echo "$((s / 1048576)).$(( (s % 1048576) * 10 / 1048576 ))MB/s"
  elif [ "$s" -ge 1024 ]; then
    echo "$((s / 1024))KB/s"
  else
    echo "${s}B/s"
  fi
}

# ---------- race：两条路各下一小段，谁快用谁 ----------
# 判据是「同样的下载动作，哪条路真的更快」，不是 IP 归属地、也不是 ICMP 可达性。
# 因此不限地域：直连快就走直连，代理快就走代理，换到任何网络环境都成立。
#
# 适用：下载过程不由本脚本接管，只能事前给个建议（如 ./gradlew、npm install）。
# 代价：要先花几秒测速。能接管下载时用 fetch，它一遍就下完，不做预赛。
cmd_race() {
  local target="${1:-}"
  if [ -z "$target" ]; then
    c_red "用法: $0 race <URL 或 域名>"; return 1
  fi

  # 只给了域名时补上 https://，否则 curl 会当成协议错误
  case "$target" in
    *://*) : ;;
    *)     target="https://$target" ;;
  esac

  local host
  host=$(_host_of "$target")
  [ -z "$host" ] && { c_red "无法从 '$target' 解析出主机名"; return 1; }

  local r type port latency _c _s url
  if r=$(probe); then
    read -r type port latency _c _s <<< "$r"
    url=$(url_of "$type" "$port")
  else
    echo "RACE=direct HOST=$host PROXY_AVAILABLE=no"
    c_dim "无可用代理，只能直连" >&2
    return 0
  fi

  # 先测直连。直连已经够快就不必再花时间测代理——这是最常见的情形（装依赖走官方源）
  local d_spd d_size p_spd p_size
  read -r d_spd d_size <<< "$(_best_speed "$target" 0 "")"
  local verdict reason
  if [ "$d_spd" -ge "$BENCH_OK" ]; then
    p_spd=0; p_size=0
    verdict="direct"; reason="直连已达 $(_fmt_speed "$BENCH_OK") 以上，无需代理"
  else
    read -r p_spd p_size <<< "$(_best_speed "$target" 1 "$url")"

    if [ "$d_size" -eq 0 ] && [ "$p_size" -eq 0 ]; then
      # 两条路都拿不到字节：通常是 URL 需要登录、方法不对，或本机整体断网
      verdict="unknown"; reason="两条路都没取到数据，检查 URL 是否可直接下载"
    elif [ "$p_size" -eq 0 ]; then
      verdict="direct"; reason="代理取不到数据，直连可用"
    elif [ "$d_size" -eq 0 ]; then
      verdict="proxy";  reason="直连取不到数据，代理可用"
    elif [ "$p_spd" -gt $(( d_spd * 150 / 100 )) ]; then
      verdict="proxy";  reason="代理实测更快"
    elif [ "$d_spd" -gt $(( p_spd * 150 / 100 )) ]; then
      verdict="direct"; reason="直连实测更快"
    else
      # 差距不到 1.5 倍，属抖动范围。小文件两条路都能下完，直连即可，省一次转发
      verdict="direct"; reason="两条路实测相当"
    fi
  fi

  echo "RACE=$verdict HOST=$host PROXY=$url DIRECT=$(_fmt_speed "$d_spd") VIA=$(_fmt_speed "$p_spd")"

  case "$verdict" in
    proxy|direct)
      c_dim "实测：直连 $(_fmt_speed "$d_spd")，代理 $(_fmt_speed "$p_spd") → 建议$([ "$verdict" = proxy ] && echo 走代理 || echo 直连)" >&2
      ;;
    *) c_dim "$reason" >&2 ;;
  esac
  [ "$verdict" = "unknown" ] && return 1
  return 0
}

# ---------- fetch：开始下载，慢了立刻换代理接着下 ----------
# 设计要点：不预先测速，直接下真东西。快的时候和普通下载毫无区别，零额外开销。
#
# 「慢」的判据不是速度绝对值，而是**耗时超出预期**。
# 固定速度阈值行不通：实测 258KB/s 下 5.5MB 要 22 秒，人已经不耐烦了，
# 但 258KB/s 高于任何"像样的"阈值；而同样 258KB/s 下 300MB 更该早切。
# 所以按文件大小算时间预算：预估耗时超过预算就中止、换代理续传。
#
#   可接受速度 = max(PROXY_FETCH_MIN_SPEED, 大小 ÷ PROXY_FETCH_MAX_SECS)
#   到点没下完就断，换路。已下的字节用 -C - 续传，不重下。
#
# 参数：fetch <URL> [输出文件]
# 环境变量：
#   PROXY_FETCH_MAX_SECS  直连最多容忍多少秒（默认 20）
#   PROXY_FETCH_MIN_SPEED 速度下限，小文件兜底（字节/秒，默认 1MB/s）
#   PROXY_FETCH_NO_PROXY  设为 1 则只用直连，不换代理
# 退出码：0 成功；1 失败（含两条路都失败）
cmd_fetch() {
  local url="${1:-}" out="${2:-}"
  if [ -z "$url" ]; then
    c_red "用法: $0 fetch <URL> [输出文件]"; return 1
  fi
  case "$url" in
    *://*) : ;;
    *)     url="https://$url" ;;
  esac

  # 没指定输出文件就用 URL 末段
  if [ -z "$out" ]; then
    out="${url%%\?*}"
    out="${out##*/}"
    [ -z "$out" ] && out="index.html"
  fi

  local host; host=$(_host_of "$url")
  local label; label="$(basename "$out")"
  local budget="${PROXY_FETCH_MAX_SECS:-20}"
  local min_speed="${PROXY_FETCH_MIN_SPEED:-1048576}"

  # 先问文件多大（拿不到就按 0 处理，退化为纯时间上限）
  local total; total=$(_remote_size "$url")
  local limit="$budget" need=0
  if [ "$total" -gt 0 ]; then
    # 按「预算内下完」反推该多快，太慢就别耗着
    need=$(( total / budget ))
    [ "$need" -lt "$min_speed" ] && need="$min_speed"
    limit=$(( total / need + 1 ))
    [ "$limit" -lt 6 ] && limit=6          # 至少给 6 秒，别把秒传的小文件误杀
    [ "$limit" -gt "$budget" ] && limit="$budget"
  fi

  local t0; t0=$(date +%s)
  local PURL=""

  # 双重熔断：
  #   --speed-limit/--speed-time  连续 stall 秒达不到 need 就先断（早发现，几秒内）
  #   --max-time                  兜底总时长（应对断续抖动，速度均值达标但总超时）
  # 没有 --speed-time 的话，40KB/s 的链路会把整个预算耗完才发现慢——那不叫尽早。
  local stall="${PROXY_FETCH_STALL_SECS:-4}"
  local guard=(--max-time "$limit")
  [ "$need" -gt 0 ] && guard+=(--speed-limit "$(( need * 3 / 4 ))" --speed-time "$stall")

  _do_fetch() {  # $1=1 走代理
    local pflag=()
    if [ "$1" = "1" ]; then
      case "$PURL" in
        socks5://*) pflag=(--socks5-hostname "${PURL#socks5://}") ;;
        *)          pflag=(-x "$PURL") ;;
      esac
    else
      pflag=(--noproxy '*')
    fi
    curl -sSL "${pflag[@]}" -C - "${guard[@]}" -o "$out" "$url" 2>/dev/null
  }

  local size_before size_after
  _size_of() { [ -f "$out" ] && wc -c < "$out" 2>/dev/null | tr -d ' ' || echo 0; }

  # ---- 第一段：直连 ----
  c_dim "下载 ${label}${total:+（$(_fmt_bytes "$total")）}，直连，预算 ${limit}s" >&2
  size_before=$(_size_of)
  if _do_fetch 0 && ! _incomplete "$url" "$out" "$total"; then
    _fetch_report "$host" "direct" "$t0" "$out"
    return 0
  fi

  # 判断失败原因，换代理前说清楚
  size_after=$(_size_of)
  local reason
  if [ "$size_after" -gt "$size_before" ]; then
    reason="直连太慢（${limit}s 只下了 $(_fmt_bytes "$size_after")）"
  else
    reason="直连中断"
  fi

  if [ "${PROXY_FETCH_NO_PROXY:-0}" = "1" ]; then
    c_red "$reason，且已禁用代理" >&2
    return 1
  fi

  local r type port latency _c _s
  if ! r=$(probe); then
    c_red "$reason，且未发现可用代理" >&2
    return 1
  fi
  read -r type port latency _c _s <<< "$r"
  PURL=$(url_of "$type" "$port")

  c_yellow "$reason → 换代理续传" >&2
  # 代理这一程不再套直连的速度期望——它是补救路径，不该因为同一个门槛被二次打断。
  # 只留一个宽松的总时长上限（预算的 6 倍），防止彻底卡死。
  guard=(--max-time $(( budget * 6 )))
  if _do_fetch 1 && ! _incomplete "$url" "$out" "$total"; then
    _fetch_report "$host" "proxy" "$t0" "$out"
    return 0
  fi

  # 代理续传也没成。可能是服务端不支持 Range，导致 -C - 拼出坏文件：覆盖重下一次
  if [ "$(_size_of)" -gt 0 ]; then
    c_dim "续传未完成，重下一次（覆盖）" >&2
    rm -f "$out"
    local pflag=()
    case "$PURL" in
      socks5://*) pflag=(--socks5-hostname "${PURL#socks5://}") ;;
      *)          pflag=(-x "$PURL") ;;
    esac
    if curl -sSL "${pflag[@]}" --max-time $(( budget * 6 )) -o "$out" "$url" 2>/dev/null \
       && ! _incomplete "$url" "$out" "$total"; then
      _fetch_report "$host" "proxy" "$t0" "$out"
      return 0
    fi
  fi

  c_red "直连和代理都没下完。可尝试：curl -v '$url'" >&2
  return 1
}

# 取远端文件大小，只发极小的探测请求，不下载内容。
# 两道兜底：
#   ① HEAD 里的 Content-Length —— 但很多 CDN（如 Cloudflare）HEAD 不返回它
#   ② 取 1 个字节，从 Content-Range: bytes 0-0/总长 里读总长
# 都拿不到就返回 0，调用方退化为「只用时间上限」。
_remote_size() {
  local url="$1" len cr
  len=$(curl -sIL --max-time 10 "$url" 2>/dev/null | tr -d '\r' | \
        sed -n 's/^[Cc]ontent-[Ll]ength: *\([0-9][0-9]*\).*/\1/p' | tail -1)
  case "$len" in ''|*[!0-9]*) len=0 ;; esac
  if [ "$len" -eq 0 ]; then
    cr=$(curl -sL --max-time 10 -r 0-0 -o /dev/null -D - "$url" 2>/dev/null | tr -d '\r' | \
         sed -n 's|^[Cc]ontent-[Rr]ange: *bytes [0-9]*-[0-9]*/\([0-9][0-9]*\).*|\1|p' | tail -1)
    case "$cr" in ''|*[!0-9]*) cr=0 ;; esac
    len="$cr"
  fi
  echo "$len"
}

# 校验是否下全：有 Content-Length 就比字节数，没有则只判文件非空
_incomplete() {
  local url="$1" out="$2" total="$3"
  local size; size=$([ -f "$out" ] && wc -c < "$out" 2>/dev/null | tr -d ' ' || echo 0)
  [ "$size" -eq 0 ] && return 0
  [ "$total" -gt 0 ] && [ "$size" -ne "$total" ] && return 0
  return 1
}

# 统一的收尾报告
_fetch_report() {
  local host="$1" via="$2" t0="$3" out="$4"
  local dur size avg
  dur=$(( $(date +%s) - t0 )); [ "$dur" -eq 0 ] && dur=1
  size=$([ -f "$out" ] && wc -c < "$out" 2>/dev/null | tr -d ' ' || echo 0)
  avg=$(( size / dur ))
  echo "FETCH=ok VIA=$via HOST=$host SIZE=$(_fmt_bytes "$size") TIME=${dur}s AVG=$(_fmt_speed "$avg") FILE=$out"
  if [ "$via" = "proxy" ]; then
    c_green "经代理完成：$(_fmt_bytes "$size") / ${dur}s（$(_fmt_speed "$avg")）" >&2
  else
    c_green "直连完成：$(_fmt_bytes "$size") / ${dur}s（$(_fmt_speed "$avg")）" >&2
  fi
}


# ---------- status：给 agent 的感知入口 ----------
cmd_status() {
  local r type port latency client url src
  if ! r=$(probe); then
    # 缺 curl 和"代理没开"是两回事，必须能分辨：前者换网络、重启客户端都没用。
    # 给出 REASON 让调用方（尤其是 agent）不必去猜，也不至于误导人去看 netstat。
    if [ "$HAVE_CURL" = "0" ]; then
      echo "PROXY_AVAILABLE=no REASON=no-curl"
      c_yellow "缺少 curl：端口预检与出网探测都靠它，问题不在代理本身" >&2
      c_dim "Windows 10 1803+ / macOS / 主流 Linux 通常已自带 curl，装好后重试：" >&2
      c_dim "  Debian/Ubuntu: sudo apt install curl" >&2
      c_dim "  CentOS/Fedora: sudo dnf install curl" >&2
      c_dim "  macOS(Homebrew): brew install curl" >&2
      c_dim "  Windows: winget install --id curl.curl" >&2
      return 1
    fi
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

  # SOCKS5 场景只导 ALL_PROXY：把 socks5:// 塞进 HTTP_PROXY 会让 Go 系工具
  # 报 "unsupported protocol scheme" 直接失败，比不加代理更糟。
  local hp sp no="127.0.0.1,localhost,::1"
  if [ "$type" = "socks5" ]; then
    hp=""; sp="$url"
  else
    hp="$url"; sp=""
  fi

  case "$fmt" in
    ps|powershell)
      if [ -n "$hp" ]; then
        printf '$env:HTTP_PROXY="%s"; $env:HTTPS_PROXY="%s"; $env:ALL_PROXY="%s"; $env:NO_PROXY="%s"\n' \
          "$hp" "$hp" "$hp" "$no"
      else
        printf '$env:ALL_PROXY="%s"; $env:NO_PROXY="%s"\n' "$sp" "$no"
      fi
      ;;
    *)
      if [ -n "$hp" ]; then
        # 大小写各导一份：curl / wget / Python 对小写更敏感
        printf 'export HTTP_PROXY=%s HTTPS_PROXY=%s ALL_PROXY=%s http_proxy=%s https_proxy=%s all_proxy=%s NO_PROXY=%s no_proxy=%s\n' \
          "$hp" "$hp" "$hp" "$hp" "$hp" "$hp" "$no" "$no"
      else
        printf 'export ALL_PROXY=%s all_proxy=%s NO_PROXY=%s no_proxy=%s\n' \
          "$sp" "$sp" "$no" "$no"
      fi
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
      NOTE="docker pull 不认命令行代理：需改 Docker daemon 的全局代理配置（详见 references/tool-matrix.md）" ;;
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
  race)    shift; cmd_race "$@" ;;
  fetch)   shift; cmd_fetch "$@" ;;
  cache)
    case "${2:-show}" in
      show)  [ -r "$CACHE_FILE" ] && cat "$CACHE_FILE" || echo "(无缓存)" ;;
      clear) cache_clear; c_green "缓存已清空" ;;
      *) echo "用法: $0 cache [show|clear]" ;;
    esac ;;
  *) cat <<EOF
用法: $0 <子命令> [参数]

  status              显示探测结果（机器可读）
  url                 只输出代理地址
  env [shell|ps]      输出可直接应用的环境变量
  client              显示代理客户端名称
  wrap <工具> [参数]   用该工具的原生语法带上代理
  run <命令...>       带代理执行任意命令
  fetch <URL> [文件]  下载，慢了自动换代理续传（推荐用于大文件）
  race <URL>          两条路各测一小段，给出该走哪条的建议
  check               各站点走代理/直连的连通性对比
  cache [show|clear]  查看或清空探测缓存
EOF
     exit 1 ;;
esac

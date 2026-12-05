#!/usr/bin/env bash
# clash.sh — 本地代理探测 + 命令行显式传参
# 设计原则：只读探测，绝不写入任何全局配置（gitconfig / npmrc / pip.ini / shell profile）
# 代理参数按工具原生语法显式拼到命令行上，随命令生灭，Clash 关了也不留后遗症。
set -uo pipefail

CANDIDATE_PORTS="${CLASH_PORTS:-7890 7891 7897 7899 10808 10809 1080 20171 8080 8889}"

c_green() { printf '\033[32m%s\033[0m\n' "$1"; }
c_red()   { printf '\033[31m%s\033[0m\n' "$1"; }
c_dim()   { printf '\033[90m%s\033[0m\n' "$1"; }

# ---------- 探测 ----------
detect_port() {
  local port
  for port in $CANDIDATE_PORTS; do
    if (echo > "/dev/tcp/127.0.0.1/${port}") >/dev/null 2>&1; then
      local code
      code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 6 \
             -x "http://127.0.0.1:${port}" https://registry.npmjs.org/ 2>/dev/null)
      if [ "$code" = "200" ] || [ "$code" = "301" ] || [ "$code" = "302" ]; then
        echo "$port"; return 0
      fi
    fi
  done
  return 1
}

# ---------- status：给 agent 的感知入口（单行、可解析） ----------
cmd_status() {
  local port t code
  if port=$(detect_port); then
    code=$(curl -s -o /dev/null -w '%{http_code} %{time_total}' --max-time 6 \
           -x "http://127.0.0.1:${port}" https://registry.npmjs.org/ 2>/dev/null)
    t="${code##* }"
    echo "PROXY_AVAILABLE=yes PORT=${port} URL=http://127.0.0.1:${port} LATENCY=${t}s"
    return 0
  fi
  echo "PROXY_AVAILABLE=no"
  c_dim "Clash 未运行，或端口不在候选列表：${CANDIDATE_PORTS}" >&2
  return 1
}

cmd_detect() {
  local port
  if port=$(detect_port); then
    echo "$port"
    return 0
  fi
  c_red "未发现可用本地 HTTP 代理（候选端口：${CANDIDATE_PORTS}）" >&2
  c_dim "端口不同时：CLASH_PORTS=你的端口 $0 detect" >&2
  return 1
}

# ---------- 构造命令行：按工具原生语法显式注入代理参数 ----------
# 用法：build_cmd <工具> [参数...]
# 结果写入全局数组 CMD
build_cmd() {
  local p="$1"; shift
  local tool="$1"; shift
  local base; base=$(basename "$tool")

  case "$base" in
    git)
      # 标志必须放在子命令之前
      CMD=("$tool" -c "http.proxy=$p" -c "https.proxy=$p" "$@") ;;
    npm|npx|pnpx)
      CMD=("$tool" "$@" "--proxy=$p" "--https-proxy=$p") ;;
    pip|pip3)
      CMD=("$tool" "$@" "--proxy" "$p") ;;
    yarn)
      CMD=("$tool" "$@" "--proxy" "$p" "--https-proxy" "$p") ;;
    curl)
      CMD=("$tool" "-x" "$p" "$@") ;;
    wget)
      CMD=("$tool" "-e" "use_proxy=yes" "-e" "https_proxy=$p" "-e" "http_proxy=$p" "$@") ;;
    cargo)
      CMD=("$tool" --config "http.proxy=\"$p\"" "$@") ;;
    docker)
      # docker pull 不吃命令行代理参数，只能靠 daemon 配置，故原样返回并提示
      CMD=("$tool" "$@")
      DOCKER_NOTE=1 ;;
    *)
      # 未知工具：退回环境变量（仍是本进程级，不落盘）
      CMD=(env "HTTP_PROXY=$p" "HTTPS_PROXY=$p" "ALL_PROXY=$p" \
           "NO_PROXY=127.0.0.1,localhost,::1" "$tool" "$@") ;;
  esac
}

cmd_wrap() {
  if [ $# -lt 2 ]; then
    c_red "用法: $0 wrap <工具> [参数...]"; return 1
  fi
  local port p
  DOCKER_NOTE=0
  if port=$(detect_port); then
    p="http://127.0.0.1:${port}"
  else
    c_dim "# 代理不可用，已原样输出命令" >&2
    printf '%q ' "$@"; echo; return 0
  fi

  local tool="$1"
  build_cmd "$p" "$@"
  # pure=1 时只输出可粘贴命令，供 agent 直接取用
  local pure=0
  [ "${WRAP_PURE:-0}" = "1" ] && pure=1
  if [ "$pure" = "1" ]; then
    printf '%q ' "${CMD[@]}"; echo
    return 0
  fi
  printf '%q ' "${CMD[@]}"; echo
  if [ "$DOCKER_NOTE" = "1" ]; then
    c_dim "# docker pull 不支持命令行代理：改配 ~/.docker/config.json 的 proxies.default" >&2
  else
    c_dim "# 环境变量（同一命令内生效，不落盘）: HTTP_PROXY=$p HTTPS_PROXY=$p NO_PROXY=127.0.0.1,localhost,::1" >&2
  fi
}

cmd_run() {
  if [ $# -lt 1 ]; then c_red "用法: $0 run <命令...>"; return 1; fi
  local port p
  if port=$(detect_port); then
    p="http://127.0.0.1:${port}"
    c_dim "[proxy] $p :: $*" >&2
  else
    c_dim "[proxy] 代理不可用，直连执行" >&2
    "$@"; return $?
  fi
  build_cmd "$p" "$@"
  "${CMD[@]}"
}

# ---------- 测速对比 ----------
cmd_check() {
  local port
  if ! port=$(detect_port); then c_red "无可用代理，无法对比"; return 1; fi
  local p="http://127.0.0.1:${port}"
  printf '%-20s %-16s %-16s\n' "目标" "经代理($port)" "直连"
  printf '%-20s %-16s %-16s\n' "--------------------" "----------------" "----------------"

  probe() {
    local url="$1" use_proxy="$2" out code t
    if [ "$use_proxy" = "1" ]; then
      out=$(curl -s -o /dev/null -w '%{http_code} %{time_total}' --max-time 15 -x "$p" "$url" 2>/dev/null)
    else
      out=$(curl --noproxy '*' -s -o /dev/null -w '%{http_code} %{time_total}' --max-time 15 "$url" 2>/dev/null)
    fi
    code="${out%% *}"; t="${out##* }"
    if [ -z "$out" ]; then echo "失败"; return; fi
    if [ "$code" = "000" ]; then echo "超时"; else printf '%ss' "$t"; fi
  }
  test_one() { printf '%-20s %-16s %-16s\n' "$1" "$(probe "$2" 1)" "$(probe "$2" 0)"; }

  test_one "npm registry" "https://registry.npmjs.org/"
  test_one "GitHub"       "https://github.com/"
  test_one "PyPI"         "https://pypi.org/simple/"
  test_one "HuggingFace"  "https://huggingface.co/"
  test_one "Docker Hub"   "https://registry-1.docker.io/v2/"
}

case "${1:-status}" in
  status)  cmd_status ;;
  detect)  cmd_detect ;;
  wrap)    shift; cmd_wrap "$@" ;;
  run)     shift; cmd_run "$@" ;;
  check)   cmd_check ;;
  *) echo "用法: $0 {status|detect|wrap <工具> [参数...]|run <命令...>|check}"; exit 1 ;;
esac

#!/usr/bin/env bash
# =============================================================================
# 监控栈外部探活（T-01）
# =============================================================================
# 跑在 SERVER2 (192.168.1.1) —— 必须是与 SERVER3 不同的机器
# 原因：Prometheus 自己挂了，跑在它上面的检查脚本也会一起挂，等于没监控
#
# 阶段一（2026-12-20）：改走 SERVER3 OpenResty 的 /_probe/* 固定健康路径；
#   只把 HTTP 200 当作健康，401/403/502/503/000 均视为失败（不再把 403 当健康）。
# 探测 3 个端点，连续 3 次失败才报警（避免瞬时抖动），恢复时发恢复通知
#
# 用法：
#   sudo bash probe-monitoring.sh --dry-run     # 只探测不发送
#   sudo bash probe-monitoring.sh               # 正常执行（供 cron 调用）
#
# 依赖：
#   /etc/monitoring-probe/dingtalk        含 webhook（600），格式见下方说明
#   状态文件：/var/tmp/monitoring-probe.state
# =============================================================================
set -uo pipefail   # 故意不用 -e：单点失败要继续检查其余端点

for _c in curl openssl date; do
  if ! command -v "$_c" >/dev/null 2>&1; then
    echo "缺少命令：$_c（探活脚本依赖它，请先由运维/用户安装该基础系统工具；本脚本不会自动安装软件）" >&2
    exit 1
  fi
done
command -v logger >/dev/null 2>&1 || echo "WARN: 缺少 logger（可选，日志仍会输出到标准输出；本脚本不会自动安装）" >&2

SERVER3_IP="${SERVER3_IP:-192.168.1.3}"
PROBE_PORT="${PROBE_PORT:-9091}"          # 经 SERVER3 OpenResty 管理入口（/_probe/*）
STATE_FILE="/var/tmp/monitoring-probe.state"
LOG_TAG="monitoring-probe"
FAIL_THRESHOLD=3                          # 连续失败次数才报警（cron 每 2 分钟 → 约 6 分钟）
DRY_RUN=0

# 钉钉配置（600）：两行，第一行 webhook，第二行 secret（不启用加签则第二行留空）
SECRET_FILE="/etc/monitoring-probe/dingtalk"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0"; exit 0 ;;
    *) echo "未知参数：$1"; exit 1 ;;
  esac
done

log() { logger -t "$LOG_TAG" -- "$*" 2>/dev/null || true; echo "[$(date '+%F %T')] $*"; }

# ---------------------------------------------------------------------------
# 发送钉钉（带加签）
# ---------------------------------------------------------------------------
send_dingtalk() {
  local title="$1" text="$2"

  if [[ $DRY_RUN -eq 1 ]]; then
    log "[DRY-RUN] 将发送钉钉：$title | $text"
    return 0
  fi

  if [[ ! -f "$SECRET_FILE" ]]; then
    log "ERROR: 缺少钉钉配置文件 $SECRET_FILE，无法发送报警"
    return 1
  fi

  local webhook secret
  webhook="$(sed -n '1p' "$SECRET_FILE")"
  secret="$(sed -n '2p' "$SECRET_FILE" | tr -d '[:space:]')"

  if [[ -z "$webhook" ]]; then
    log "ERROR: $SECRET_FILE 第一行为空，无法发送"
    return 1
  fi

  # 加签：sign = base64(HMAC-SHA256(timestamp + "\n" + secret))
  if [[ -n "$secret" ]]; then
    local ts sign
    ts="$(date +%s)000"
    sign="$(printf '%s\n%s' "$ts" "$secret" | openssl dgst -sha256 -hmac "$secret" -binary \
            | base64 | sed -e 's/+/%2B/g' -e 's|/|%2F|g' -e 's/=/%3D/g')"
    webhook="${webhook}&timestamp=${ts}&sign=${sign}"
  fi

  local payload
  payload="$(printf '{"msgtype":"markdown","markdown":{"title":"%s","text":"%s"}}' "$title" "$text")"

  if curl -fsS -m 10 -H 'Content-Type: application/json' \
       -d "$payload" "$webhook" >/dev/null 2>&1; then
    log "钉钉已发送：$title"
  else
    log "ERROR: 钉钉发送失败（检查 webhook/加签/限流）"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# 探测单个端点
# ---------------------------------------------------------------------------
check_endpoint() {
  local name="$1" url="$2"
  local code
  code="$(curl --noproxy '*' -s -o /dev/null -m 8 -w '%{http_code}' "$url" 2>/dev/null || echo 000)"

  # 阶段一：只有 HTTP 200 才算后端健康；401/403/502/503/000 都是失败
  if [[ "$code" == "200" ]]; then
    return 0
  fi
  echo "$name:$code"
  return 1
}

# ---------------------------------------------------------------------------
# 主逻辑
# ---------------------------------------------------------------------------
main() {
  local real_failed=() out

  # 阶段一：走 SERVER3 OpenResty 的受控健康路径，只有 200 才算健康
  # 注意：逐个赋值而不是 failed+=$(...)，避免命令替换的词分割把结果拆碎
  out=$(check_endpoint "Prometheus" "http://${SERVER3_IP}:${PROBE_PORT}/_probe/prometheus")
  [[ -n "$out" ]] && real_failed+=("$out")

  out=$(check_endpoint "Alertmanager" "http://${SERVER3_IP}:${PROBE_PORT}/_probe/alertmanager")
  [[ -n "$out" ]] && real_failed+=("$out")

  out=$(check_endpoint "Grafana" "http://${SERVER3_IP}:${PROBE_PORT}/_probe/grafana")
  [[ -n "$out" ]] && real_failed+=("$out")

  # 读上次状态（--dry-run 是只读探测：不读写状态文件、不发送钉钉）
  local prev_fail=0 prev_alerted=0
  if [[ $DRY_RUN -eq 0 && -f "$STATE_FILE" ]]; then
    read -r prev_fail prev_alerted < "$STATE_FILE" 2>/dev/null || true
  fi

  if [[ ${#real_failed[@]} -eq 0 ]]; then
    # 全部正常
    if [[ $DRY_RUN -eq 0 ]]; then
      if [[ "$prev_alerted" == "1" ]]; then
        send_dingtalk "监控栈已恢复" "### 监控栈恢复\n- 已能访问 Prometheus / Alertmanager / Grafana\n- 时间：$(date '+%F %T')"
      fi
      printf '0 0\n' > "$STATE_FILE"
    fi
    log "OK: 3/3 端点正常"
    exit 0
  fi

  # 有失败
  if [[ $DRY_RUN -eq 1 ]]; then
    log "[DRY-RUN] FAIL: ${real_failed[*]}（不改状态、不发送钉钉）"
    exit 1
  fi
  local cur_fail=$((prev_fail + 1))
  log "FAIL(${cur_fail}/${FAIL_THRESHOLD}): ${real_failed[*]}"

  if [[ $cur_fail -ge $FAIL_THRESHOLD && "$prev_alerted" != "1" ]]; then
    send_dingtalk "监控栈不可用" "### 监控栈不可用（连续 ${cur_fail} 次探测失败）\n- 失败项：${real_failed[*]}\n- 主机：${SERVER3_IP}\n- 时间：$(date '+%F %T')\n\n**注意：此时你可能收不到任何业务告警，先修监控再谈其他**"
    printf '%s 1\n' "$cur_fail" > "$STATE_FILE"
  else
    printf '%s %s\n' "$cur_fail" "$prev_alerted" > "$STATE_FILE"
  fi
  exit 1
}

main

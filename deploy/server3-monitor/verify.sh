#!/usr/bin/env bash
# =============================================================================
# 监控栈自检（T-07：升级后验证 / 日常巡检）
# =============================================================================
# 用法：
#   bash verify.sh                    # 检查并输出 PASS/FAIL/WARN
#   bash verify.sh --quick            # 只查容器与 Prometheus 就绪
#
# 与验收文档的关系：
#   docs/07-阶段一验收测试计划.md 是人工逐项验收清单（FT-P1-01~30）；
#   本脚本是监控栈日常巡检/升级后自检的可执行子集。
#   退出码：0 全通过，1 有 FAIL
# =============================================================================
set -uo pipefail

MONITOR_DIR="${MONITOR_DIR:-/opt/monitoring}"
SERVER3_IP="${SERVER3_IP:-192.168.1.3}"
ENTRY_PORT="${ENTRY_PORT:-9091}"
UI_HTPASSWD="${UI_HTPASSWD:-/etc/monitoring-openresty/htpasswd}"
PROM="http://127.0.0.1:9090"
QUICK=0

PASS=0
FAIL=0
WARN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --quick) QUICK=1; shift ;;
    -h|--help) awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0"; exit 0 ;;
    *) echo "未知参数：$1"; exit 1 ;;
  esac
done

ok()   { printf '\033[32m[PASS]\033[0m %s\n' "$*"; PASS=$((PASS+1)); }
fail() { printf '\033[31m[FAIL]\033[0m %s\n' "$*"; FAIL=$((FAIL+1)); }
warn() { printf '\033[33m[WARN]\033[0m %s\n' "$*"; WARN=$((WARN+1)); }

echo "=============================================================="
echo " 监控栈自检  $(date '+%F %T')"
echo "=============================================================="

# ---------------------------------------------------------------------------
# 1. 容器
# ---------------------------------------------------------------------------
if command -v docker >/dev/null 2>&1 && [[ -f "$MONITOR_DIR/docker-compose.yml" ]]; then
  cd "$MONITOR_DIR" || exit 1
  # 必须用 -a 才会列出已停止容器；否则 TOTAL 只统计 running，永远"全部运行"
  TOTAL="$(docker compose ps -a --format '{{.Name}}' 2>/dev/null | wc -l)"
  RUNNING="$(docker compose ps -a --format '{{.Name}} {{.State}}' 2>/dev/null | awk '$2=="running"' | wc -l)"
  if [[ "$TOTAL" -gt 0 && "$RUNNING" -eq "$TOTAL" ]]; then
    ok "容器运行中：${RUNNING}/${TOTAL}"
  elif [[ "$RUNNING" -gt 0 ]]; then
    fail "容器未全部运行：${RUNNING}/${TOTAL}"
    docker compose ps -a --format '{{.Name}} {{.State}}' 2>/dev/null | awk '$2!="running"' | sed 's/^/         /'
  else
    fail "没有容器在运行"
  fi
else
  fail "找不到 $MONITOR_DIR/docker-compose.yml 或 docker"
fi

# ---------------------------------------------------------------------------
# 2. Prometheus 就绪
# ---------------------------------------------------------------------------
if curl --noproxy '*' -sf -m 5 "${PROM}/-/ready" >/dev/null 2>&1; then
  ok "Prometheus 就绪"
else
  fail "Prometheus 未就绪（curl --noproxy '*' ${PROM}/-/ready）"
fi

# ---------------------------------------------------------------------------
# 3. 采集目标
# ---------------------------------------------------------------------------
if curl --noproxy '*' -sf -m 5 "${PROM}/api/v1/targets" >/dev/null 2>&1; then
  UP="$(curl --noproxy '*' -s -m 5 "${PROM}/api/v1/targets" | grep -o '"health":"up"' | wc -l)"
  DOWN="$(curl --noproxy '*' -s -m 5 "${PROM}/api/v1/targets" | grep -o '"health":"down"' | wc -l)"
  if [[ "$DOWN" -eq 0 ]]; then
    ok "采集目标全部 UP：${UP}"
  else
    warn "采集目标 UP=${UP} DOWN=${DOWN}（SERVER1/2 未装 agent 或 RDS 不可达时会 down）"
    curl --noproxy '*' -s -m 5 "${PROM}/api/v1/targets" \
      | grep -o '"scrapeUrl":"[^"]*","globalUrl[^}]*"health":"down"' \
      | head -5 | sed 's/^/         /' || true
  fi
else
  fail "无法读取 /api/v1/targets"
fi

# ---------------------------------------------------------------------------
# 4. 规则加载无错误
# ---------------------------------------------------------------------------
if curl --noproxy '*' -sf -m 5 "${PROM}/api/v1/rules" >/dev/null 2>&1; then
  ERRS="$(curl --noproxy '*' -s -m 5 "${PROM}/api/v1/rules" | grep -o '"health":"err"' | wc -l)"
  NRULES="$(curl --noproxy '*' -s -m 5 "${PROM}/api/v1/rules" | grep -o '"name":"[^"]*"' | sort -u | wc -l)"
  if [[ "$ERRS" -eq 0 ]]; then
    ok "规则加载正常（${NRULES} 条）"
  else
    fail "有 ${ERRS} 条规则加载错误"
  fi
else
  fail "无法读取 /api/v1/rules"
fi

# ---------------------------------------------------------------------------
# 5. 安全基线：admin API 与 lifecycle 必须关闭（默认 false，compose 不传开启参数）
# ---------------------------------------------------------------------------
FLAGS="$(curl --noproxy '*' -fsS -m 5 "${PROM}/api/v1/status/flags" 2>/dev/null || true)"
if [[ -z "$FLAGS" ]]; then
  fail "读不到 /api/v1/status/flags（无法确认 admin API/lifecycle 已关闭）"
else
  if echo "$FLAGS" | grep -q '"web.enable-admin-api":"false"'; then
    ok "admin API 已关闭"
  else
    fail "admin API 未关闭（delete_series 可删历史数据）"
  fi
  if echo "$FLAGS" | grep -q '"web.enable-lifecycle":"false"'; then
    ok "lifecycle 接口已关闭"
  else
    fail "lifecycle 接口未关闭（可被远程触发 reload/关机）"
  fi
fi

if [[ $QUICK -eq 1 ]]; then
  echo
  echo "PASS=$PASS FAIL=$FAIL WARN=$WARN（--quick 模式，跳过后续项）"
  [[ $FAIL -eq 0 ]] && exit 0 || exit 1
fi

# ---------------------------------------------------------------------------
# 6. 入口反代 401（阶段一：SERVER3 宿主机 OpenResty 替代原 nginx）
# ---------------------------------------------------------------------------
CODE="$(curl --noproxy '*' -s -o /dev/null -m 5 -w '%{http_code}' "http://${SERVER3_IP}:${ENTRY_PORT}/grafana/" 2>/dev/null || echo 000)"
if [[ "$CODE" == "401" ]]; then
  ok "入口 Basic Auth 生效（401，宿主机 OpenResty 9091）"
elif [[ "$CODE" == "000" ]]; then
  fail "入口 ${SERVER3_IP}:${ENTRY_PORT} 不可达（检查宿主机 OpenResty 与 9091 监听）"
else
  warn "入口返回 ${CODE}（预期 401；若已配 TLS 反代可忽略）"
fi

if command -v docker >/dev/null 2>&1; then
  if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'monitoring-nginx'; then
    fail "发现旧 monitoring-nginx 容器仍在运行（阶段一应由宿主机 OpenResty 替代）"
  else
    ok "无旧 monitoring-nginx 容器运行"
  fi
fi

if command -v openresty >/dev/null 2>&1; then
  if openresty -t >/dev/null 2>&1; then
    ok "openresty -t 通过"
  else
    fail "openresty -t 失败"
  fi
else
  warn "本机无 openresty 命令（如入口为独立主机请忽略）"
fi

# ---------------------------------------------------------------------------
# 7. 凭据文件权限
# ---------------------------------------------------------------------------
check_perm() {
  local f="$1" want="$2" want_owner="${3:-}"
  if [[ -L "$f" ]]; then
    fail "不能是符号链接：$f"
    return
  fi
  if [[ ! -f "$f" ]]; then
    fail "文件不存在：$f"
    return
  fi
  local got owner
  got="$(stat -c '%a' "$f")"
  if [[ "$got" == "$want" ]]; then
    ok "权限 ${got}：$f"
  else
    fail "权限异常（期望 ${want} 实际 ${got}）：$f"
  fi
  if [[ -n "$want_owner" ]]; then
    owner="$(stat -c '%u:%g' "$f")"
    if [[ "$owner" == "$want_owner" ]]; then
      ok "属主 ${owner}：$f"
    else
      fail "属主异常（期望 ${want_owner} 实际 ${owner}）：$f（webhook-dingtalk 容器以 gid 65534 运行，需 root:65534 440）"
    fi
  fi
}
check_perm "$MONITOR_DIR/.env" "600"
check_perm "$MONITOR_DIR/secrets/grafana_admin_password" "600"
check_perm "$MONITOR_DIR/dingtalk/config.yml" "440" "0:65534"
check_perm "$UI_HTPASSWD" "640"

# 监控目录与 dingtalk 目录必须 root:root 755（非 root 不能在目录内替换/重命名 config.yml）
if [[ -L "$MONITOR_DIR" ]]; then
  fail "目录不能是符号链接：$MONITOR_DIR"
elif [[ -d "$MONITOR_DIR" ]]; then
  MON_DIR_OWNER="$(stat -c '%u:%g' "$MONITOR_DIR" 2>/dev/null || true)"
  MON_DIR_MODE="$(stat -c '%a' "$MONITOR_DIR" 2>/dev/null || true)"
  if [[ "$MON_DIR_OWNER" == "0:0" && "$MON_DIR_MODE" == "755" ]]; then
    ok "目录属主/权限 0:0 755：$MONITOR_DIR"
  else
    fail "目录属主/权限异常（期望 0:0 755 实际 ${MON_DIR_OWNER:-未知} ${MON_DIR_MODE:-未知}）：$MONITOR_DIR"
  fi
else
  fail "目录不存在：$MONITOR_DIR"
fi

DINGTALK_DIR="$MONITOR_DIR/dingtalk"
if [[ -L "$DINGTALK_DIR" ]]; then
  fail "目录不能是符号链接：$DINGTALK_DIR"
elif [[ -d "$DINGTALK_DIR" ]]; then
  DT_DIR_OWNER="$(stat -c '%u:%g' "$DINGTALK_DIR" 2>/dev/null || true)"
  DT_DIR_MODE="$(stat -c '%a' "$DINGTALK_DIR" 2>/dev/null || true)"
  if [[ "$DT_DIR_OWNER" == "0:0" && "$DT_DIR_MODE" == "755" ]]; then
    ok "目录属主/权限 0:0 755：$DINGTALK_DIR"
  else
    fail "目录属主/权限异常（期望 0:0 755 实际 ${DT_DIR_OWNER:-未知} ${DT_DIR_MODE:-未知}）：$DINGTALK_DIR"
  fi
else
  fail "目录不存在：$DINGTALK_DIR"
fi

# ---------------------------------------------------------------------------
# 8. 最近备份
# ---------------------------------------------------------------------------
BK_DIR="${BACKUP_DIR:-/opt/monitoring-backup}"
if [[ -d "$BK_DIR" ]]; then
  LATEST="$(ls -t "$BK_DIR"/conf-*.tar.gz 2>/dev/null | head -1 || true)"
  if [[ -n "$LATEST" ]]; then
    # 超过 48 小时视为过期
    if find "$LATEST" -mtime -2 | grep -q .; then
      ok "最近备份：$(basename "$LATEST")"
    else
      warn "最近备份超过 2 天：$(basename "$LATEST")"
    fi
  else
    warn "没有找到备份文件（$BK_DIR）"
  fi
else
  warn "备份目录不存在：$BK_DIR"
fi

# ---------------------------------------------------------------------------
echo
echo "=============================================================="
printf ' PASS=%d  FAIL=%d  WARN=%d\n' "$PASS" "$FAIL" "$WARN"
echo "=============================================================="
[[ $FAIL -eq 0 ]] && exit 0 || exit 1

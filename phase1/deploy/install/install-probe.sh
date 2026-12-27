#!/usr/bin/env bash
# 在探活主机（默认 server2）安装外部探活：libexec 脚本 + secrets 配置 + cron 锚点
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../common/paths.sh"
source "$SCRIPT_DIR/../common/lib.sh"
source "$SCRIPT_DIR/../common/manifest.sh"
source "$SCRIPT_DIR/../common/load-config.sh"
HOST_NAME=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --name) HOST_NAME="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,3p' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done
# PROBE_HOST 由 load-config.sh 解析（none/disabled 时为空）
[[ -n "${PROBE_HOST:-}" ]] || { skip "未配置探活主机（PROBE_HOST=none/未设置），跳过探活安装"; exit 0; }
[[ "$HOST_NAME" == "$PROBE_HOST" ]] || { skip "本机（$HOST_NAME）不是探活主机（$PROBE_HOST），跳过探活安装"; exit 0; }
step "安装外部探活（每 2 分钟检查 SERVER3 9091 探活路径，失败发钉钉）"
if [[ "$P1_DRY_RUN" == "1" ]]; then plan "安装 $P1_LIBEXEC/probe-monitoring.sh + $P1_SECRETS/probe-dingtalk + cron 锚点"; exit 0; fi
need_cmd curl openssl sha256sum od awk sed tr mktemp; need_root
mkdir -p "$P1_LIBEXEC" "$P1_SECRETS"
install -m 0700 "$P1_PKG_DIR/deploy/probe/probe-monitoring.sh" "$P1_LIBEXEC/probe-monitoring.sh" || die "安装探活脚本失败"
manifest_add file "$P1_LIBEXEC/probe-monitoring.sh"
cfg="$P1_SECRETS/probe-dingtalk"
if [[ ! -f "$cfg" ]]; then
  w=""; s=""
  if [[ "$P1_YES" != "1" ]]; then
    read -r -p "  探活钉钉 webhook URL（可留空，留空则只记录日志不发钉钉）: " w || true
    read -r -p "  探活钉钉加签 secret（可留空）: " s || true
  fi
  ( umask 077; printf '%s\n%s\n' "$w" "$s" > "$cfg" ) || die "写入 $cfg 失败"
  [[ -n "$w" ]] || warn "未填写探活钉钉 webhook：探活失败只写日志，不发钉钉；可编辑 $cfg 后生效"
  ok "已生成 $cfg（600）"
fi
chmod 600 "$cfg"; manifest_add file "$cfg"
cron="$P1_CRON_DIR/monitoring-probe"
printf '*/2 * * * * root SERVER3_IP=%s MONITOR_UI_PORT=%s P1_ROOT=%s /bin/bash %s\n' "$SERVER3_IP" "$MONITOR_UI_PORT" "$P1_ROOT" "$P1_LIBEXEC/probe-monitoring.sh" > "$cron"
chmod 644 "$cron"; manifest_add file "$cron"
ln -sfn "$cron" "$P1_CRON_SYSTEM_DIR/monitoring-probe" || die "创建探活 cron 符号链接失败"
manifest_add symlink "$P1_CRON_SYSTEM_DIR/monitoring-probe" "$cron"
manifest_add cron monitoring-probe
bash "$P1_LIBEXEC/probe-monitoring.sh" --dry-run >/dev/null || die "探活脚本 dry-run 失败" "bash $P1_LIBEXEC/probe-monitoring.sh --dry-run"
ok "外部探活已安装（/etc/cron.d/monitoring-probe 每 2 分钟）"
audit_log "probe-install" "ok"

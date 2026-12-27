#!/usr/bin/env bash
# =============================================================================
# 备份本机阶段一 OpenResty/证书配置（不含 CA 根私钥）
# 用法：
#   sudo bash backup-config.sh --conf-dir /etc/openresty/conf.d \
#        --out-dir /var/backups/monitoring-host
# 产出：/var/backups/monitoring-host/host-config-YYYYMMDD-HHMMSS.tar.gz (600)
# 注意：包含服务端/客户端私钥，必须 600、禁止外传；建议再用离线密钥/加密介质归档。
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common/lib.sh
source "$SCRIPT_DIR/../common/lib.sh"

CONF_DIR="/etc/openresty/conf.d"
OUT_DIR="/var/backups/monitoring-host"
TLS_DIR="/etc/monitoring-tls"
UI_DIR="/etc/monitoring-openresty"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --conf-dir) CONF_DIR="${2:-}"; shift 2 ;;
        --out-dir)  OUT_DIR="${2:-}"; shift 2 ;;
        --tls-dir)  TLS_DIR="${2:-}"; shift 2 ;;
        --ui-dir)   UI_DIR="${2:-}"; shift 2 ;;
        -h|--help)  sed -n '2,10p' "$0"; exit 0 ;;
        *) die "未知参数：$1" ;;
    esac
done

require_root
require_cmd_hint tar "tar 是系统基础工具，请先由运维/用户安装；本脚本不会自动安装软件。"
mkdir -p "$OUT_DIR"
chmod 700 "$OUT_DIR"
TS="$(date +%Y%m%d-%H%M%S)"
OUT="$OUT_DIR/host-config-${TS}.tar.gz"

STAGE="$(mktemp -d /tmp/host-backup.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/conf" "$STAGE/tls" "$STAGE/ui"

if [[ -d "$CONF_DIR" ]]; then
    find "$CONF_DIR" -maxdepth 1 -type f \( -name 'monitoring-*.conf' -o -name '*monitoring*.conf' \) \
        -exec cp -a {} "$STAGE/conf/" \; 2>/dev/null || true
fi
if [[ -d "$TLS_DIR" ]]; then
    for f in "$TLS_DIR"/*.crt "$TLS_DIR"/*.key; do
        [[ -f "$f" && ! -L "$f" ]] || continue
        [[ "$(basename "$f")" == "ca.key" ]] && continue
        cp -a "$f" "$STAGE/tls/"
    done
fi
if [[ -d "$UI_DIR" ]]; then
    for f in "$UI_DIR"/*; do
        [[ -f "$f" && ! -L "$f" ]] || continue
        cp -a "$f" "$STAGE/ui/"
    done
fi

find "$STAGE" -type f -exec chmod 600 {} \; 2>/dev/null || true
( umask 077; tar czf "$OUT" -C "$STAGE" . )
chmod 600 "$OUT"
log "已备份本机 OpenResty/证书配置：$OUT（600，含私钥，禁止外传/建议加密归档）"

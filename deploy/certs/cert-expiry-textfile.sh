#!/usr/bin/env bash
# =============================================================================
# 证书到期指标写入 node_exporter textfile（阶段一）
# 用法（建议每台主机 root cron 每日/每 6 小时执行）：
#   bash cert-expiry-textfile.sh --host server1 --tls-dir /etc/monitoring-tls \
#        --out /var/lib/node_exporter/textfile/tls_cert_expiry.prom
# 只读证书公钥（*.crt），不读取/输出私钥内容；不含 CA 私钥。
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common/lib.sh
source "$SCRIPT_DIR/../common/lib.sh"

HOST_LABEL="$(hostname)"
TLS_DIR="/etc/monitoring-tls"
EXTRA_DIRS=()
OUT="/var/lib/node_exporter/textfile/tls_cert_expiry.prom"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --host)      HOST_LABEL="${2:-}"; shift 2 ;;
        --tls-dir)   TLS_DIR="${2:-}"; shift 2 ;;
        --extra-dir) EXTRA_DIRS+=("${2:-}"); shift 2 ;;
        --out)       OUT="${2:-}"; shift 2 ;;
        -h|--help)   sed -n '2,9p' "$0"; exit 0 ;;
        *) die "未知参数：$1" ;;
    esac
done

require_cmd_hint openssl "openssl 是系统基础工具，请先由运维/用户安装（如 apt install -y openssl / yum install openssl）；本脚本不会自动安装软件。"
require_cmd_hint date "date 属于 coreutils 基础系统工具，请先由运维/用户安装；本脚本不会自动安装软件。"
[[ -n "$HOST_LABEL" ]] || die "--host 不能为空"
[[ "$HOST_LABEL" =~ ^[A-Za-z0-9._-]+$ ]] || die "--host 含非法字符"

TMP="$(mktemp "${OUT}.tmp.XXXXXX")"
trap 'rm -f "$TMP"' EXIT
{
    echo "# HELP monitoring_tls_cert_expiry_timestamp_seconds Certificate expiry time (epoch seconds)"
    echo "# TYPE monitoring_tls_cert_expiry_timestamp_seconds gauge"
} > "$TMP"

found=0
for dir in "$TLS_DIR" ${EXTRA_DIRS[@]+"${EXTRA_DIRS[@]}"}; do
    if [[ -z "$dir" || ! -d "$dir" ]]; then
        warn "证书目录不存在，跳过：$dir"
        continue
    fi
    for crt in "$dir"/*.crt; do
        [[ -f "$crt" && ! -L "$crt" ]] || continue
        cert_name="$(basename "$crt" .crt)"
        [[ "$cert_name" =~ ^[A-Za-z0-9._-]+$ ]] || continue
        end_date="$(openssl x509 -enddate -noout -in "$crt" 2>/dev/null | cut -d= -f2- || true)"
        if [[ -z "$end_date" ]]; then
            warn "无法解析证书到期时间，跳过：$crt"
            continue
        fi
        if end_epoch="$(date -u -d "$end_date" +%s 2>/dev/null)"; then
            printf 'monitoring_tls_cert_expiry_timestamp_seconds{host="%s",cert="%s"} %s\n' \
                "$HOST_LABEL" "$cert_name" "$end_epoch" >> "$TMP"
            found=1
        else
            warn "无法解析证书到期时间（date 解析失败），跳过：$crt（$end_date）"
        fi
    done
done

if [[ $found -eq 0 ]]; then
    die "未在 $TLS_DIR 等目录找到可读的 *.crt，未写入指标文件 $OUT"
fi
mkdir -p "$(dirname "$OUT")"
mv -f "$TMP" "$OUT"
chmod 644 "$OUT"
log "已写入证书到期指标：$OUT（host=$HOST_LABEL）"

#!/usr/bin/env bash
# 证书到期指标（独立运行，不依赖安装包；仅被 cron 调用，只读证书公钥，不输出私钥）
# 用法：cert-expiry-textfile.sh --host server1 --tls-dir /opt/monitoring/tls [--extra-dir DIR] --out /opt/monitoring/textfile/tls_cert_expiry.prom
set -euo pipefail
HOST_LABEL="$(hostname)"; TLS_DIR="/opt/monitoring/tls"; OUT="/opt/monitoring/textfile/tls_cert_expiry.prom"
EXTRA_DIRS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --host) HOST_LABEL="${2:-}"; shift 2 ;;
    --tls-dir) TLS_DIR="${2:-}"; shift 2 ;;
    --extra-dir) EXTRA_DIRS+=("${2:-}"); shift 2 ;;
    --out) OUT="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,3p' "$0"; exit 0 ;;
    *) echo "未知参数：$1" >&2; exit 2 ;;
  esac
done
command -v openssl >/dev/null 2>&1 || { echo "缺少 openssl" >&2; exit 1; }
command -v date >/dev/null 2>&1 || { echo "缺少 date" >&2; exit 1; }
tmp="$(mktemp /tmp/cert-expiry.XXXXXX)" || { echo "无法创建临时文件" >&2; exit 1; }
trap 'rm -f "$tmp"' EXIT
{
  echo "# HELP monitoring_tls_cert_expiry_timestamp_seconds TLS certificate expiry unix timestamp"
  echo "# TYPE monitoring_tls_cert_expiry_timestamp_seconds gauge"
  dirs=("$TLS_DIR")
  for d in "${EXTRA_DIRS[@]}"; do [[ -n "$d" ]] && dirs+=("$d"); done
  seen=""
  for d in "${dirs[@]}"; do
    [[ -d "$d" ]] || continue
    for crt in "$d"/*.crt; do
      [[ -f "$crt" ]] || continue
      real="$(readlink -f "$crt" 2>/dev/null || echo "$crt")"
      case " $seen " in *" $real "*) continue ;; esac
      seen="$seen $real"
      end="$(openssl x509 -in "$crt" -noout -enddate 2>/dev/null | cut -d= -f2- || true)"
      [[ -n "$end" ]] || continue
      ep="$(date -u -d "$end" +%s 2>/dev/null || true)"
      [[ -n "$ep" ]] || continue
      base="$(basename "$crt")"
      echo "monitoring_tls_cert_expiry_timestamp_seconds{host=\"${HOST_LABEL}\",cert=\"${base}\"} ${ep}"
    done
  done
} > "$tmp"
mkdir -p "$(dirname "$OUT")"
install -m 644 "$tmp" "$OUT"

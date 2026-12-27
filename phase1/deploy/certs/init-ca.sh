#!/usr/bin/env bash
# 生成内部 CA：$P1_ROOT/ca/{ca.key(600),ca.crt(644)}（默认 10 年）
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../common/paths.sh"
source "$SCRIPT_DIR/../common/lib.sh"
CN="monitoring-ca"; DAYS=3650
while [[ $# -gt 0 ]]; do
  case "$1" in
    --cn) CN="${2:-}"; shift 2 ;;
    --days) DAYS="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,3p' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done
need_cmd openssl; need_root
if [[ -e "$P1_CA/ca.key" || -e "$P1_CA/ca.crt" ]]; then
  die "CA 已存在：$P1_CA（不覆盖，避免已签发证书失效）" "ls -l $P1_CA"
fi
mkdir -p "$P1_CA"; chmod 700 "$P1_CA"
umask 077
openssl genrsa -out "$P1_CA/ca.key" 4096 >/dev/null 2>&1 || die "生成 CA 私钥失败" "openssl genrsa"
chmod 600 "$P1_CA/ca.key"
openssl req -x509 -new -nodes -key "$P1_CA/ca.key" -sha256 -days "$DAYS" -subj "/CN=${CN}" -out "$P1_CA/ca.crt" >/dev/null 2>&1 \
  || die "生成 CA 证书失败" "openssl req"
chmod 644 "$P1_CA/ca.crt"
ok "CA 已创建：$P1_CA/ca.crt（私钥 $P1_CA/ca.key 600，请离线保存）"

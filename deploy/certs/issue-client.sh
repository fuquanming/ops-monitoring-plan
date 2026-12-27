#!/usr/bin/env bash
# =============================================================================
# 签发客户端证书（90 天，clientAuth）
# 用法：
#   sudo bash issue-client.sh --ca-dir /root/monitoring-ca \
#     --name prometheus --cn prometheus --out-dir ./out/prometheus
# 输出：<out-dir>/<name>.crt、<out-dir>/<name>.key、cert-info.txt
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common/lib.sh
source "$SCRIPT_DIR/../common/lib.sh"

CA_DIR=""
NAME=""
CN=""
OUT_DIR=""
DAYS=90

while [[ $# -gt 0 ]]; do
    case "$1" in
        --ca-dir)  CA_DIR="${2:-}"; shift 2 ;;
        --name)    NAME="${2:-}"; shift 2 ;;
        --cn)      CN="${2:-}"; shift 2 ;;
        --out-dir) OUT_DIR="${2:-}"; shift 2 ;;
        --days)    DAYS="${2:-}"; shift 2 ;;
        -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
        *) die "未知参数：$1" ;;
    esac
done

require_cmd_hint openssl "openssl 是系统基础工具，请先由运维/用户安装（如 apt install -y openssl / yum install openssl）；本脚本不会自动安装软件。"
require_root
[[ -n "$CA_DIR" && -n "$NAME" ]] || die "必须提供 --ca-dir 和 --name"
[[ -n "$CN" ]] || CN="$NAME"
[[ -n "$OUT_DIR" ]] || OUT_DIR="./out/$NAME"
[[ -f "$CA_DIR/ca.crt" && -f "$CA_DIR/ca.key" ]] || die "CA 文件不存在：$CA_DIR"

umask 077
mkdir -p "$OUT_DIR"
chmod 700 "$OUT_DIR"
T_OUT="$(mktemp /tmp/issue-client.XXXXXX)"
trap 'rm -f "${T_OUT:-}"' EXIT
if ! openssl genrsa -out "$OUT_DIR/${NAME}.key" 2048 >"$T_OUT" 2>&1; then
    cat "$T_OUT" >&2
    die "生成客户端私钥失败（openssl genrsa，见上面输出）。"
fi
chmod 600 "$OUT_DIR/${NAME}.key"
if ! openssl req -new -key "$OUT_DIR/${NAME}.key" -subj "/CN=${CN}" -out "$OUT_DIR/${NAME}.csr" >"$T_OUT" 2>&1; then
    cat "$T_OUT" >&2
    die "生成客户端证书请求失败（openssl req，见上面输出）。"
fi

EXT="$OUT_DIR/${NAME}.ext"
cat > "$EXT" <<EOF
basicConstraints=CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=clientAuth
EOF

if ! openssl x509 -req -in "$OUT_DIR/${NAME}.csr" \
    -CA "$CA_DIR/ca.crt" -CAkey "$CA_DIR/ca.key" -CAcreateserial \
    -out "$OUT_DIR/${NAME}.crt" -days "$DAYS" -sha256 -extfile "$EXT" >"$T_OUT" 2>&1; then
    cat "$T_OUT" >&2
    die "签发客户端证书失败（openssl x509，见上面输出）。"
fi
chmod 644 "$OUT_DIR/${NAME}.crt"
rm -f "$OUT_DIR/${NAME}.csr" "$OUT_DIR/${NAME}.ext"
cat > "$OUT_DIR/cert-info.txt" <<EOF
name=$NAME
cn=$CN
days=$DAYS
issued_at=$(date -u '+%FT%TZ')
expires_at=$(openssl x509 -enddate -noout -in "$OUT_DIR/${NAME}.crt" | cut -d= -f2-)
EOF
log "客户端证书已签发：$OUT_DIR/${NAME}.crt（CN=$CN 有效期 ${DAYS} 天）"

#!/usr/bin/env bash
# =============================================================================
# 签发服务端证书（90 天，SAN 含 IP/DNS）
# 用法：
#   sudo bash issue-server.sh --ca-dir /root/monitoring-ca \
#     --name server1 --cn server1 --san-ip 192.168.1.2 --out-dir ./out/server1
# 输出：<out-dir>/server.crt、server.key、cert-info.txt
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
SAN_IPS=()
SAN_DNS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --ca-dir)  CA_DIR="${2:-}"; shift 2 ;;
        --name)    NAME="${2:-}"; shift 2 ;;
        --cn)      CN="${2:-}"; shift 2 ;;
        --san-ip)  SAN_IPS+=("${2:-}"); shift 2 ;;
        --san-dns) SAN_DNS+=("${2:-}"); shift 2 ;;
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
(( ${#SAN_IPS[@]} + ${#SAN_DNS[@]} > 0 )) || die "至少提供一个 --san-ip 或 --san-dns"

SAN=""
for ip in "${SAN_IPS[@]}"; do
    [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || die "非法 IP：$ip"
    SAN+="${SAN:+,}IP:$ip"
done
for d in "${SAN_DNS[@]}"; do
    SAN+="${SAN:+,}DNS:$d"
done

umask 077
mkdir -p "$OUT_DIR"
chmod 700 "$OUT_DIR"
T_OUT="$(mktemp /tmp/issue-server.XXXXXX)"
trap 'rm -f "${T_OUT:-}"' EXIT
if ! openssl genrsa -out "$OUT_DIR/server.key" 2048 >"$T_OUT" 2>&1; then
    cat "$T_OUT" >&2
    die "生成服务端私钥失败（openssl genrsa，见上面输出）。"
fi
chmod 600 "$OUT_DIR/server.key"
if ! openssl req -new -key "$OUT_DIR/server.key" -subj "/CN=${CN}" -out "$OUT_DIR/server.csr" >"$T_OUT" 2>&1; then
    cat "$T_OUT" >&2
    die "生成服务端证书请求失败（openssl req，见上面输出）。"
fi

EXT="$OUT_DIR/server.ext"
cat > "$EXT" <<EOF
basicConstraints=CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=${SAN}
EOF

if ! openssl x509 -req -in "$OUT_DIR/server.csr" \
    -CA "$CA_DIR/ca.crt" -CAkey "$CA_DIR/ca.key" -CAcreateserial \
    -out "$OUT_DIR/server.crt" -days "$DAYS" -sha256 -extfile "$EXT" >"$T_OUT" 2>&1; then
    cat "$T_OUT" >&2
    die "签发服务端证书失败（openssl x509，见上面输出）。"
fi
chmod 644 "$OUT_DIR/server.crt"
rm -f "$OUT_DIR/server.csr" "$OUT_DIR/server.ext"
cat > "$OUT_DIR/cert-info.txt" <<EOF
name=$NAME
cn=$CN
san=$SAN
days=$DAYS
issued_at=$(date -u '+%FT%TZ')
expires_at=$(openssl x509 -enddate -noout -in "$OUT_DIR/server.crt" | cut -d= -f2-)
EOF
log "服务端证书已签发：$OUT_DIR/server.crt（CN=$CN SAN=$SAN 有效期 ${DAYS} 天）"

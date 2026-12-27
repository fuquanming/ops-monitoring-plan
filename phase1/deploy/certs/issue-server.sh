#!/usr/bin/env bash
# 签发服务端证书（90 天，serverAuth，SAN IP）
# 用法：issue-server.sh --name server1 --cn server1 --san-ip 192.168.1.2 --out-dir <dir>
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../common/paths.sh"
source "$SCRIPT_DIR/../common/lib.sh"
NAME=""; CN=""; SAN_IPS=(); OUT_DIR=""; DAYS=90
while [[ $# -gt 0 ]]; do
  case "$1" in
    --name) NAME="${2:-}"; shift 2 ;;
    --cn) CN="${2:-}"; shift 2 ;;
    --san-ip) SAN_IPS+=("${2:-}"); shift 2 ;;
    --out-dir) OUT_DIR="${2:-}"; shift 2 ;;
    --days) DAYS="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,4p' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done
need_cmd openssl
[[ -n "$NAME" && ${#SAN_IPS[@]} -gt 0 ]] || die "必须提供 --name 和 --san-ip" "issue-server.sh --name server1 --cn server1 --san-ip 192.168.1.2 --out-dir <dir>"
[[ -n "$CN" ]] || CN="$NAME"
for _san in "${SAN_IPS[@]}"; do validate_ipv4 "$_san" || die "SAN_IP 不是合法 IPv4：$_san"; done
SAN_CNF=""
for _san in "${SAN_IPS[@]}"; do SAN_CNF="${SAN_CNF:+$SAN_CNF,}IP:$_san"; done
[[ -n "$OUT_DIR" ]] || OUT_DIR="$P1_CA_OUT/$NAME"
[[ -f "$P1_CA/ca.crt" && -f "$P1_CA/ca.key" ]] || die "CA 不存在：$P1_CA（先运行 init-ca.sh 或 install.sh --role ca）" "ls -l $P1_CA"
umask 077; mkdir -p "$OUT_DIR"; chmod 700 "$OUT_DIR"
T="$(mktemp -d /tmp/phase1-issue.XXXXXX)"; trap 'rm -rf "$T"' EXIT
openssl genrsa -out "$OUT_DIR/${NAME}.key" 2048 >/dev/null 2>&1 || die "生成服务端私钥失败"
chmod 600 "$OUT_DIR/${NAME}.key"
openssl req -new -key "$OUT_DIR/${NAME}.key" -subj "/CN=${CN}" -out "$T/req.csr" >/dev/null 2>&1 || die "生成 CSR 失败"
cat > "$T/ext.cnf" <<EXT
basicConstraints=CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=${SAN_CNF}
EXT
openssl x509 -req -in "$T/req.csr" -CA "$P1_CA/ca.crt" -CAkey "$P1_CA/ca.key" -CAcreateserial \
  -out "$OUT_DIR/${NAME}.crt" -days "$DAYS" -sha256 -extfile "$T/ext.cnf" >/dev/null 2>&1 || die "签发服务端证书失败"
chmod 644 "$OUT_DIR/${NAME}.crt"

#!/usr/bin/env bash
# 签发客户端证书（90 天，clientAuth）
# 用法：issue-client.sh --name prometheus --cn prometheus --out-dir <dir>
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../common/paths.sh"
source "$SCRIPT_DIR/../common/lib.sh"
NAME=""; CN=""; OUT_DIR=""; DAYS=90
while [[ $# -gt 0 ]]; do
  case "$1" in
    --name) NAME="${2:-}"; shift 2 ;;
    --cn) CN="${2:-}"; shift 2 ;;
    --out-dir) OUT_DIR="${2:-}"; shift 2 ;;
    --days) DAYS="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,4p' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done
need_cmd openssl
[[ -n "$NAME" ]] || die "必须提供 --name" "issue-client.sh --name prometheus --cn prometheus --out-dir <dir>"
[[ -n "$CN" ]] || CN="$NAME"
[[ -n "$OUT_DIR" ]] || OUT_DIR="$P1_CA_OUT/$NAME"
[[ -f "$P1_CA/ca.crt" && -f "$P1_CA/ca.key" ]] || die "CA 不存在：$P1_CA（先运行 init-ca.sh 或 install.sh --role ca）" "ls -l $P1_CA"
umask 077; mkdir -p "$OUT_DIR"; chmod 700 "$OUT_DIR"
T="$(mktemp -d /tmp/phase1-issue.XXXXXX)"; trap 'rm -rf "$T"' EXIT
openssl genrsa -out "$OUT_DIR/${NAME}.key" 2048 >/dev/null 2>&1 || die "生成客户端私钥失败"
chmod 600 "$OUT_DIR/${NAME}.key"
openssl req -new -key "$OUT_DIR/${NAME}.key" -subj "/CN=${CN}" -out "$T/req.csr" >/dev/null 2>&1 || die "生成 CSR 失败"
cat > "$T/ext.cnf" <<EXT
basicConstraints=CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=clientAuth
EXT
openssl x509 -req -in "$T/req.csr" -CA "$P1_CA/ca.crt" -CAkey "$P1_CA/ca.key" -CAcreateserial \
  -out "$OUT_DIR/${NAME}.crt" -days "$DAYS" -sha256 -extfile "$T/ext.cnf" >/dev/null 2>&1 || die "签发客户端证书失败"
chmod 644 "$OUT_DIR/${NAME}.crt"

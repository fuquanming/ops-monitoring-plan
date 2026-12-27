#!/usr/bin/env bash
# =============================================================================
# 内部 CA 初始化（阶段一）
# 用法：
#   sudo bash init-ca.sh --ca-dir /root/monitoring-ca --cn monitoring-ca
# 注意：CA 私钥只应离线/受限保存，不进入生产在线备份与 Git。
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common/lib.sh
source "$SCRIPT_DIR/../common/lib.sh"

CA_DIR="/root/monitoring-ca"
CN="monitoring-ca"
DAYS=3650

while [[ $# -gt 0 ]]; do
    case "$1" in
        --ca-dir) CA_DIR="${2:-}"; shift 2 ;;
        --cn)     CN="${2:-}"; shift 2 ;;
        --days)   DAYS="${2:-}"; shift 2 ;;
        -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
        *) die "未知参数：$1" ;;
    esac
done

require_cmd_hint openssl "openssl 是系统基础工具，请先由运维/用户安装（如 apt install -y openssl / yum install openssl）；本脚本不会自动安装软件。"
require_root
[[ -n "$CA_DIR" && -n "$CN" ]] || die "参数不能为空"
if [[ -e "$CA_DIR/ca.key" || -e "$CA_DIR/ca.crt" ]]; then
    die "CA 已存在（$CA_DIR），拒绝覆盖；如需重建请先人工备份/移走旧 CA"
fi

mkdir -p "$CA_DIR"
chmod 700 "$CA_DIR"
T_OUT="$(mktemp /tmp/init-ca.XXXXXX)"
trap 'rm -f "${T_OUT:-}"' EXIT

if ! openssl genrsa -out "$CA_DIR/ca.key" 4096 >"$T_OUT" 2>&1; then
    cat "$T_OUT" >&2
    die "生成 CA 私钥失败（openssl genrsa，见上面输出）。"
fi
chmod 600 "$CA_DIR/ca.key"
if ! openssl req -x509 -new -nodes -key "$CA_DIR/ca.key" -sha256 -days "$DAYS" \
    -subj "/CN=${CN}" -out "$CA_DIR/ca.crt" \
    -addext "basicConstraints=critical,CA:TRUE" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" >"$T_OUT" 2>&1; then
    cat "$T_OUT" >&2
    die "生成 CA 证书失败（openssl req，见上面输出）。"
fi
chmod 644 "$CA_DIR/ca.crt"
log "CA 已创建：$CA_DIR/ca.crt（私钥 $CA_DIR/ca.key 600，请离线保存）"

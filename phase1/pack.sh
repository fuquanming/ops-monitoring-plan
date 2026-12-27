#!/usr/bin/env bash
# 可选：把安装包加密成 phase1-ops.tar.gz.enc（口令用 read -rsp 输入，不进历史）
# 用法：bash pack.sh [--out /path/phase1-ops.tar.gz.enc]
# 解压：openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in phase1-ops.tar.gz.enc | tar xz -C /tmp
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="$(dirname "$SCRIPT_DIR")/phase1-ops.tar.gz.enc"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) OUT="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,4p' "$0"; exit 0 ;;
    *) echo "未知参数：$1" >&2; exit 1 ;;
  esac
done
command -v openssl >/dev/null 2>&1 || { echo "缺少 openssl" >&2; exit 1; }
read -rsp "设置加密口令（至少 8 位）: " p; echo
[[ ${#p} -ge 8 ]] || { echo "口令至少 8 位" >&2; exit 1; }
read -rsp "再输入一次确认: " p2; echo
[[ "$p" == "$p2" ]] || { echo "两次输入不一致" >&2; exit 1; }
trap 'rm -f "$OUT.tmp"' EXIT
( umask 077; tar czf - -C "$(dirname "$SCRIPT_DIR")" "$(basename "$SCRIPT_DIR")" | P1_PACK_PASS="$p" openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt -pass env:P1_PACK_PASS -out "$OUT.tmp" ) || { rm -f "$OUT.tmp"; echo "加密打包失败" >&2; exit 1; }
mv -f "$OUT.tmp" "$OUT"; chmod 600 "$OUT"
unset p p2 P1_PACK_PASS
echo "已生成加密包：$OUT"
echo "解压示例：openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in $OUT | tar xz -C /tmp"

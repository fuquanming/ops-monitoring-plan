#!/usr/bin/env bash
# 配置备份：打包 etc/tls/state/inventory/secrets 到 $P1_ROOT/backups/conf-<ts>.tar.gz（600），保留最近 10 份
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../common/paths.sh"
source "$SCRIPT_DIR/../common/lib.sh"
source "$SCRIPT_DIR/../common/evidence.sh"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --root) [[ $# -ge 2 && -n "$2" ]] || die "参数 --root 缺少取值"; P1_ROOT="$2"; shift 2 ;;
    -h|--help) sed -n '2,3p' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done
P1_ROOT="$(normalize_root "$P1_ROOT")" || die "--root 非法或危险（需绝对路径、至少两级、不能是 /、/opt、/etc、/tmp 等系统/共享目录、不能含 .. 或特殊字符/符号链接）：${P1_ROOT:-空}" "检查 --root 参数"
export P1_ROOT
source "$SCRIPT_DIR/../common/paths.sh"
need_root
mkdir -p "$P1_BACKUPS"; chmod 700 "$P1_BACKUPS"
ts="$(date +%Y%m%d-%H%M%S)"
out="$P1_BACKUPS/conf-$ts.tar.gz"
items=()
for d in etc tls state secrets; do [[ -d "$P1_ROOT/$d" ]] && items+=("$d"); done
[[ ${#items[@]} -gt 0 ]] || die "没有可备份的配置目录（$P1_ROOT）" "ls -l $P1_ROOT"
( umask 077; tar czf "$out" -C "$P1_ROOT" "${items[@]}" ) || die "备份失败：$out" "df -h $P1_BACKUPS"
chmod 600 "$out"
ls -1t "$P1_BACKUPS"/conf-*.tar.gz 2>/dev/null | tail -n +11 | while IFS= read -r old; do rm -f -- "$old"; done || true
ok "已备份配置：$out（600，保留最近 10 份）"
evidence_add "backup" "$out"

#!/usr/bin/env bash
# 清理安装临时物：只删非必须文件（上传的安装包、/tmp 证书包/临时目录、旧日志/旧备份、CA out）
# 绝不删：$P1_ROOT 下运行必需文件与 state/（卸载依据）
set -euo pipefail
_root_pre=""
for ((i=1;i<=$#;i++)); do a="${!i}"; if [[ "$a" == "--root" ]]; then j=$((i+1)); _root_pre="${!j:-}"; fi; done
[[ -n "$_root_pre" ]] && export P1_ROOT="$_root_pre"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export P1_PACKAGE_DIR="${P1_PACKAGE_DIR:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
source "$SCRIPT_DIR/../common/paths.sh"
source "$SCRIPT_DIR/../common/lib.sh"
source "$SCRIPT_DIR/../common/evidence.sh"
REMOVE_PKG=0
need_val() { [[ $# -ge 2 && -n "${2:-}" ]] || die "参数 $1 缺少取值（--help 查看用法）"; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --remove-package-dir) REMOVE_PKG=1; shift ;;
    --dry-run) P1_DRY_RUN=1; shift ;;
    --yes|-y) P1_YES=1; shift ;;
    --root) need_val "$1" "${2:-}"; P1_ROOT="$2"; shift 2 ;;
    -h|--help) awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done
[[ -n "$_root_pre" ]] && P1_ROOT="$_root_pre"
P1_ROOT="$(normalize_root "$P1_ROOT")" || die "--root 非法或危险（需绝对路径、至少两级、不能是 /、/opt、/etc、/tmp 等系统/共享目录、不能含 .. 或特殊字符/符号链接）：${P1_ROOT:-空}" "检查 --root 参数"
export P1_ROOT P1_DRY_RUN P1_YES
source "$SCRIPT_DIR/../common/paths.sh"
if [[ "$P1_DRY_RUN" != "1" ]]; then need_root; fi
step "清理安装临时文件（只保留必须文件）"
deleted=(); kept=()
del() { local p="$1"; if [[ -e "$p" || -L "$p" ]]; then if [[ "$P1_DRY_RUN" == "1" ]]; then plan "删除 $p"; else rm -rf -- "$p" && deleted+=("$p"); fi; fi; }
shopt -s nullglob
# 1) /tmp 下本工具 mktemp 前缀的临时目录/解压目录（不使用过宽的 phase1-*.??????，避免误删加密包/其它文件）
for p in /tmp/phase1-certs-extract.* /tmp/phase1-ne-dl.* /tmp/phase1-render.* /tmp/phase1-gw.* /tmp/phase1-ui.* /tmp/phase1-dk.* /tmp/phase1-issue.* /tmp/phase1-exporter-* /tmp/phase1-mwadd.* /tmp/phase1-jvmadd.* /tmp/phase1-merge.* /tmp/phase1-view.* /tmp/phase1-view-apply.*; do
  [[ "$p" == "$P1_PKG_DIR" ]] && continue
  del "$p"
done
# 2) 证书包（新位置 /root/phase1-certs-*.tar.gz；旧位置 /tmp/phase1-certs-*.tar.gz 兼容清理）：
#    - 证书机（存在 ca/ca.crt）的证书包在 ca/out/bundles，由第 4 步 ca/out 统一处理；/root 旧包默认保留需确认
#    - 其他主机安装后本地包已无用，直接清理
if [[ -d "$P1_CA" && ( -f "$P1_CA/ca.crt" || -f "$P1_CA/ca.key" ) ]]; then
  bundles=(/root/phase1-certs-*.tar.gz /tmp/phase1-certs-*.tar.gz)
  if [[ ${#bundles[@]} -gt 0 ]]; then
    if [[ "$P1_DRY_RUN" == "1" ]] || confirm "证书机：删除 /root 或 /tmp 下的 phase1-certs-*.tar.gz？（确认已复制到各主机后再删）" n; then
      for p in "${bundles[@]}"; do del "$p"; done
    else
      kept+=("phase1-certs-*.tar.gz（证书包，未删除；确认已复制到各主机后重跑 clean 并回答 y，或手工清理）")
    fi
  fi
else
  for p in /root/phase1-certs-*.tar.gz /tmp/phase1-certs-*.tar.gz; do del "$p"; done
fi
shopt -u nullglob
# 3) 上传的安装包目录（仅 /tmp、/var/tmp 下默认清理；其它位置需显式 --remove-package-dir）
if [[ -d "$P1_PKG_DIR" && "$P1_PKG_DIR" != "$P1_ROOT" && "$P1_PKG_DIR" != "$P1_ROOT"/* ]]; then
  case "$P1_PKG_DIR" in
    /tmp/*|/var/tmp/*)
      if [[ "$P1_DRY_RUN" == "1" ]] || confirm "删除上传的安装包目录 $P1_PKG_DIR？" y; then del "$P1_PKG_DIR"; fi
      ;;
    *)
      if [[ $REMOVE_PKG -eq 1 ]]; then
        if [[ "$P1_DRY_RUN" == "1" ]] || confirm "删除安装包目录 $P1_PKG_DIR（不在 /tmp，请确认不是你的仓库）？" n; then del "$P1_PKG_DIR"; fi
      else
        kept+=("$P1_PKG_DIR（不在 /tmp，未自动删除；需要删请加 --remove-package-dir）")
      fi
      ;;
  esac
fi
# 4) 证书机签发输出（保留 ca.key/ca.crt；证书包在 ca/out/bundles，默认保留，确认已复制后再删）
if [[ -d "$P1_CA_OUT" ]]; then
  if [[ "$P1_DRY_RUN" == "1" ]] || confirm "删除证书机签发输出目录 $P1_CA_OUT（含证书包 bundles；保留 $P1_CA/ca.key 与 ca.crt）？" n; then del "$P1_CA_OUT"; else kept+=("$P1_CA_OUT（含证书包，未删除；确认已复制到各主机后重跑 clean 并回答 y，或手工清理）"); fi
fi
# 5) 旧日志（保留最近 20 个普通日志文件；绝不动 audit.log 与 openresty/ 等子目录）与旧备份（保留最近 10 个）
if [[ -d "$P1_LOGS" ]]; then
  log_files=()
  shopt -s nullglob
  for f in "$P1_LOGS"/*; do
    [[ -f "$f" && "$(basename "$f")" != "audit.log" ]] && log_files+=("$f")
  done
  shopt -u nullglob
  if [[ ${#log_files[@]} -gt 20 ]]; then
    mapfile -t old_logs < <(ls -1t -- "${log_files[@]}" | tail -n +21)
    for f in "${old_logs[@]}"; do del "$f"; done
  fi
fi
if [[ -d "$P1_BACKUPS" ]]; then
  shopt -s nullglob
  bk_entries=("$P1_BACKUPS"/*)
  shopt -u nullglob
  if [[ ${#bk_entries[@]} -gt 10 ]]; then
    mapfile -t old_bk < <(ls -1t -- "${bk_entries[@]}" | tail -n +11)
    for f in "${old_bk[@]}"; do del "$f"; done
  fi
fi
if [[ "$P1_DRY_RUN" == "1" ]]; then
  say ""; say "  [DRY-RUN] 未删除任何文件"
else
  say ""; ok "已清理 ${#deleted[@]} 项"
  for p in "${deleted[@]}"; do say "  - 已删除：$p"; done
fi
say "必须保留（运行必需 + 卸载依据，不清理）："
say "  $P1_ROOT/{runtime,libexec,etc,tls,secrets,state,textfile,data,logs,backups,run}（以及系统锚点/容器/规则）"
for k in "${kept[@]}"; do warn "保留：$k"; done
audit_log "clean" "ok"

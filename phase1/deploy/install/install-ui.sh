#!/usr/bin/env bash
# 安装监控主机 9091 页面入口（htpasswd + 模板渲染 + 符号链接 + reload + 401 自检）
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../common/paths.sh"
source "$SCRIPT_DIR/../common/lib.sh"
source "$SCRIPT_DIR/../common/manifest.sh"
source "$SCRIPT_DIR/../common/load-config.sh"
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) sed -n '2,3p' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done
step "安装 9091 管理页面入口（监听 ${SERVER3_IP}:${MONITOR_UI_PORT} HTTPS + Basic Auth）"
if [[ "$P1_DRY_RUN" == "1" ]]; then plan "生成 htpasswd（$P1_SECRETS/htpasswd）与 $P1_OR_DIR/monitoring-s3-ui-9091.conf，符号链接到 OpenResty conf.d 并 reload"; exit 0; fi
conf_dir="$(detect_conf_dir || true)"
[[ -n "$conf_dir" ]] || die "找不到 OpenResty 配置目录" "ls -ld /usr/local/openresty/nginx/conf/conf.d"
need_cmd openssl curl; need_root
wg="$(detect_worker_group)"
step "htpasswd（用户名 ops，密码至少 8 位，输入不回显）"
mkdir -p "$P1_SECRETS"; chmod 750 "$P1_SECRETS"; chgrp "$wg" "$P1_SECRETS" 2>/dev/null || true
ht="$P1_SECRETS/htpasswd"
if [[ -f "$ht" ]]; then
  ok "已存在 $ht（保留，不覆盖）"
else
  user="${HTPASSWD_USER:-ops}"
  if [[ "$P1_YES" == "1" ]]; then
    pass="$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-12)"
    warn "非交互模式：已生成随机监控入口口令（用户 ${user}）：${pass}  —— 请立即记录并妥善保存"
  else
    while true; do
      read -rsp "  请设置监控入口口令（用户 ${user}，至少 8 位）: " pass; echo
      [[ ${#pass} -ge 8 ]] || { warn "口令至少 8 位，请重新输入"; continue; }
      read -rsp "  再输入一次确认: " pass2; echo
      [[ "$pass" == "$pass2" ]] && break
      warn "两次输入不一致，请重新输入"
    done
  fi
  hash="$(printf '%s\n' "$pass" | openssl passwd -apr1 -stdin)" || die "生成口令哈希失败（openssl passwd）"
  [[ -n "$hash" ]] || die "口令哈希为空"
  ( umask 077; printf '%s:%s\n' "$user" "$hash" > "$ht" ) || die "写入 $ht 失败"
  chown root:"$wg" "$ht" 2>/dev/null || true; chmod 640 "$ht"
  unset pass pass2 hash
  ok "已生成 $ht（640，属组 $wg）"
fi
manifest_add dir "$P1_SECRETS"; manifest_add file "$ht"
target="$P1_OR_DIR/monitoring-s3-ui-9091.conf"
tmp="$(mktemp /tmp/phase1-ui.XXXXXX)"; trap 'rm -f "$tmp"' EXIT
render_tpl "$P1_PKG_TEMPLATES/s3-ui-9091.conf.tpl" "$tmp" \
  "BIND_IP=$SERVER3_IP" "PORT=$MONITOR_UI_PORT" "LOG_DIR=$P1_LOGS/openresty" "UI_HTPASSWD=$ht" "TLS_DIR=$P1_TLS" \
  "SERVER1_IP=$SERVER1_IP" "SERVER2_IP=$SERVER2_IP" "SERVER3_IP=$SERVER3_IP" \
  || die "渲染 9091 模板失败" "检查 $P1_PKG_TEMPLATES/s3-ui-9091.conf.tpl"
grep -Eq '^[[:space:]]*auth_basic_user_file[[:space:]]+' "$tmp" && grep -qF "$ht;" "$tmp" || die "9091 配置缺少 auth_basic_user_file" "检查模板"
grep -Eq '^[[:space:]]*deny[[:space:]]+all;' "$tmp" || die "9091 配置缺少 deny all" "检查模板"
grep -Eq "^[[:space:]]*listen[[:space:]]+${SERVER3_IP}:${MONITOR_UI_PORT}[[:space:]]+ssl;" "$tmp" || die "9091 配置缺少 TLS listen" "检查模板"
grep -Eq '^[[:space:]]*ssl_certificate[[:space:]]+' "$tmp" && grep -qF "$P1_TLS/server.crt;" "$tmp" || die "9091 配置缺少 ssl_certificate" "检查模板"
grep -Eq '^[[:space:]]*ssl_certificate_key[[:space:]]+' "$tmp" && grep -qF "$P1_TLS/server.key;" "$tmp" || die "9091 配置缺少 ssl_certificate_key" "检查模板"
grep -qF 'href="grafana/"' "$tmp" || die "9091 首页链接不是相对路径（模板过旧，经 /monitoring/ 反代会跳到 /grafana/）" "检查模板 $P1_PKG_TEMPLATES/s3-ui-9091.conf.tpl"
grep -Eq '^[[:space:]]*charset[[:space:]]+utf-8;' "$tmp" || die "9091 配置缺少 charset utf-8（中文页面会乱码）" "检查模板 $P1_PKG_TEMPLATES/s3-ui-9091.conf.tpl"
grep -qF 'charset="utf-8"' "$tmp" || die "9091 首页缺少 <meta charset=\"utf-8\">" "检查模板 $P1_PKG_TEMPLATES/s3-ui-9091.conf.tpl"
BK="$(backup_file "$target" pre-ui)" || die "备份 $target 失败" "ls -ld $P1_BACKUPS"
install -m 644 "$tmp" "$target" || die "写入 $target 失败"
manifest_add file "$target"
link="$conf_dir/monitoring-s3-ui-9091.conf"
UI_LINK_OLD=""; UI_LINK_EXISTED=0; UI_LINK_BK=""
if [[ -L "$link" ]]; then UI_LINK_EXISTED=1; UI_LINK_OLD="$(readlink "$link" 2>/dev/null || true)"
elif [[ -e "$link" ]]; then UI_LINK_EXISTED=1; UI_LINK_BK="$(backup_file "$link" pre-ui-link)" || die "备份 $link 失败" "ls -ld $P1_BACKUPS"; fi
ln -sfn "$target" "$link" || die "创建 9091 符号链接失败：$link" "ls -ld $conf_dir"
manifest_add symlink "$link" "$target"
rollback_ui() {
  if [[ -n "${BK:-}" && -f "$BK" ]]; then cp -a "$BK" "$target" 2>/dev/null || true; else rm -f "$target" 2>/dev/null || true; fi
  if [[ -n "$UI_LINK_OLD" ]]; then ln -sfn "$UI_LINK_OLD" "$link" 2>/dev/null || true
  elif [[ -n "$UI_LINK_BK" && -f "$UI_LINK_BK" ]]; then cp -a "$UI_LINK_BK" "$link" 2>/dev/null || true
  elif [[ $UI_LINK_EXISTED -eq 0 ]]; then rm -f "$link" 2>/dev/null || true; fi
  openresty -t >/dev/null 2>&1 && { reload_openresty || true; }
}
openresty -t >/dev/null 2>&1 || { openresty -t 2>&1 | tail -20; rollback_ui; die "openresty -t 失败（9091）" "openresty -t" "检查 $target"; }
reload_openresty || { rollback_ui; die "OpenResty reload 失败（9091）" "systemctl status openresty" "修复后手工 reload"; }
code=""
for i in $(seq 1 15); do
  code="$(curl --noproxy '*' -s -m 5 --cacert "$P1_TLS/ca.crt" -o /dev/null -w '%{http_code}' "https://${SERVER3_IP}:${MONITOR_UI_PORT}/grafana/" || true)"
  [[ "$code" == "401" || "$code" == "500" ]] && break
  sleep 1
done
if [[ "$code" == "401" ]]; then
  ok "9091 入口正常（无认证返回 401）"
elif [[ "$code" == "500" ]]; then
  rollback_ui
  die "9091 返回 500（Basic Auth 读不到 htpasswd，多为 worker 组权限问题）" "tail -n 20 $P1_LOGS/openresty/monitoring-ui-9091-error.log; ls -ld $P1_SECRETS; ls -l $ht; ps -eo group=,comm= | grep nginx | head -3" "确认 $P1_SECRETS 750、$ht 640 且属组=$wg 后重跑"
else
  rollback_ui
  die "9091 入口自检失败：返回 ${code:-000}（期望 401）" "ss -lntp | grep ${MONITOR_UI_PORT}; tail -n 20 $P1_LOGS/openresty/monitoring-ui-9091-error.log" "检查 SERVER3_IP 是否为非本机地址或配置错误"
fi
audit_log "ui-install" "ok"

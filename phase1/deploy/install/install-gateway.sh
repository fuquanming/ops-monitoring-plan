#!/usr/bin/env bash
# 安装 9443 指标网关：渲染到 $P1_ROOT/etc/openresty/，系统 conf.d 只放符号链接；监控主机额外安装 nat 排除 systemd 单元
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../common/paths.sh"
source "$SCRIPT_DIR/../common/lib.sh"
source "$SCRIPT_DIR/../common/manifest.sh"
source "$SCRIPT_DIR/../common/load-config.sh"
ROLE_ARG=""; HOST_NAME=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --role) ROLE_ARG="${2:-}"; shift 2 ;;
    --name) HOST_NAME="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,3p' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done
[[ -n "$ROLE_ARG" && -n "$HOST_NAME" ]] || die "需要 --role host|monitor 和 --name <主机名>" "查看 $HOSTS_TSV"
row="$(awk -F'\t' -v n="$HOST_NAME" '!/^#/ && $1==n{print; exit}' "$HOSTS_TSV")"
[[ -n "$row" ]] || die "hosts.tsv 中找不到主机：$HOST_NAME" "$HOSTS_TSV"
IFS=$'\t' read -r h_name h_role h_ip h_port h_cn h_san h_en _ <<< "$row"
[[ "$h_en" == "true" ]] || die "主机 $HOST_NAME 未启用（hosts.tsv enabled=$h_en）" "$HOSTS_TSV"
PORT="${h_port:-$MONITOR_HTTPS_PORT}"; [[ "$PORT" =~ ^[0-9]{1,5}$ ]] || die "网关端口非法：$PORT" "$HOSTS_TSV"
if [[ "$ROLE_ARG" == "monitor" ]]; then
  BIND_IP="$DOCKER_GW_IP"; ALLOW_SOURCE="$DOCKER_NETWORK_SUBNET"
else
  BIND_IP="$h_ip"; ALLOW_SOURCE="$SERVER3_IP"
fi
validate_ipv4 "$BIND_IP" || die "网关绑定 IP 非法：$BIND_IP"
[[ "$ROLE_ARG" == "monitor" ]] && { validate_cidr "$ALLOW_SOURCE" || die "ALLOW_SOURCE 非 CIDR：$ALLOW_SOURCE"; } || { validate_ipv4 "$ALLOW_SOURCE" || die "ALLOW_SOURCE 非 IPv4：$ALLOW_SOURCE"; }
step "渲染并安装 9443 指标网关（${BIND_IP}:${PORT} + 127.0.0.1:${PORT}）"
if [[ "$P1_DRY_RUN" == "1" ]]; then
  plan "渲染 $P1_OR_DIR/monitoring-9443.conf（allow $ALLOW_SOURCE + allow 127.0.0.1; deny all; listen $BIND_IP:$PORT + 127.0.0.1:$PORT ssl）"
  plan "符号链接 <OpenResty conf.d>/monitoring-9443.conf → $P1_OR_DIR/monitoring-9443.conf，openresty -t 后 reload"
  [[ "$ROLE_ARG" == "monitor" ]] && plan "安装 nat 排除 systemd 单元（-s/-d $ALLOW_SOURCE -j ACCEPT，位于 POSTROUTING 最前）"
  exit 0
fi
conf_dir="$(detect_conf_dir || true)"
[[ -n "$conf_dir" ]] || die "找不到 OpenResty 配置目录（检查 prod.env 的 OPENRESTY_CONF_DIR 或 /usr/local/openresty/nginx/conf/conf.d）" "ls -ld /usr/local/openresty/nginx/conf/conf.d /etc/openresty/conf.d"
need_cmd openresty curl; need_root
mkdir -p "$P1_OR_DIR" "$P1_ROUTES_DIR" "$P1_LOGS/openresty" "$P1_BACKUPS"
chmod 750 "$P1_LOGS/openresty" 2>/dev/null || true
target="$P1_OR_DIR/monitoring-9443.conf"
tmp="$(mktemp /tmp/phase1-gw.XXXXXX)"; trap 'rm -f "$tmp"' EXIT
render_tpl "$P1_PKG_TEMPLATES/gateway-9443.conf.tpl" "$tmp" \
  "HOST_NAME=$HOST_NAME" "BIND_IP=$BIND_IP" "PORT=$PORT" "TLS_DIR=$P1_TLS" "ALLOW_SOURCE=$ALLOW_SOURCE" \
  "LOG_DIR=$P1_LOGS/openresty" "CLIENT_CN=$PROMETHEUS_CLIENT_CN" "NODE_EXPORTER_PORT=$NODE_EXPORTER_PORT" "ROUTES_DIR=$P1_ROUTES_DIR" \
  || die "渲染 9443 网关模板失败" "检查 $P1_PKG_TEMPLATES/gateway-9443.conf.tpl"
# 静态安全基线断言（防止模板/变量被改坏）
assert_gw() {
  local f="$1" missing=""
  grep -Eq '^[[:space:]]*ssl_verify_client[[:space:]]+on;' "$f" || missing+=" ssl_verify_client=on"
  { grep -Eq '^[[:space:]]*ssl_client_certificate[[:space:]]+' "$f" && grep -qF "$P1_TLS/ca.crt;" "$f"; } || missing+=" ssl_client_certificate"
  grep -Eq "^[[:space:]]*allow[[:space:]]+${ALLOW_SOURCE};" "$f" || missing+=" allow(${ALLOW_SOURCE})"
  grep -Eq '^[[:space:]]*allow[[:space:]]+127\.0\.0\.1;' "$f" || missing+=" allow(127.0.0.1)"
  grep -Eq '^[[:space:]]*deny[[:space:]]+all;' "$f" || missing+=" deny-all"
  grep -Eq "^[[:space:]]*listen[[:space:]]+${BIND_IP}:${PORT}[[:space:]]+ssl;" "$f" || missing+=" listen(${BIND_IP}:${PORT})"
  grep -Eq "^[[:space:]]*listen[[:space:]]+127\\.0\\.0\\.1:${PORT}[[:space:]]+ssl;" "$f" || missing+=" listen(127.0.0.1:${PORT})"
  if grep -E '^[[:space:]]*listen[[:space:]]' "$f" | grep -Ev "^[[:space:]]*listen[[:space:]]+(${BIND_IP}|127\\.0\\.0\\.1):${PORT}[[:space:]]+ssl;$" | grep -q .; then missing+=" unexpected-listen"; fi
  grep -qF "CN=${PROMETHEUS_CLIENT_CN}(,|\$)" "$f" || missing+=" CN(${PROMETHEUS_CLIENT_CN})"
  grep -qF 'if ($ssl_client_s_dn !~' "$f" || missing+=" ssl_client_s_dn"
  grep -qF 'limit_except GET { deny all; }' "$f" || missing+=" limit_except-GET"
  [[ -z "$missing" ]] || die "渲染后的网关配置缺少安全基线：${missing}" "检查模板与 prod.env"
}
assert_gw "$tmp"
BK="$(backup_file "$target" pre-gw)" || die "备份 $target 失败" "ls -ld $P1_BACKUPS"
LINK_BK=""; LINK_OLD_TARGET=""; LINK_EXISTED=0; LINK=""
rollback() {
  if [[ -n "${BK:-}" && -f "$BK" ]]; then cp -a "$BK" "$target" 2>/dev/null || true; else rm -f "$target" 2>/dev/null || true; fi
  if [[ -n "${LINK:-}" ]]; then
    if [[ -n "${LINK_OLD_TARGET:-}" ]]; then ln -sfn "$LINK_OLD_TARGET" "$LINK" 2>/dev/null || true
    elif [[ -n "${LINK_BK:-}" && -f "$LINK_BK" ]]; then cp -a "$LINK_BK" "$LINK" 2>/dev/null || true
    elif [[ ${LINK_EXISTED:-0} -eq 0 ]]; then rm -f "$LINK" 2>/dev/null || true; fi
  fi
  openresty -t >/dev/null 2>&1 && { reload_openresty || true; }
  warn "已回滚网关配置（备份：${BK:-无}）"
}
install -m 644 "$tmp" "$target" || die "写入 $target 失败"
manifest_add dir "$P1_OR_DIR"; manifest_add dir "$P1_ROUTES_DIR"; manifest_add file "$target"
link="$conf_dir/monitoring-9443.conf"; LINK="$link"
if [[ -L "$link" ]]; then LINK_EXISTED=1; LINK_OLD_TARGET="$(readlink "$link" 2>/dev/null || true)"
elif [[ -e "$link" ]]; then LINK_EXISTED=1; LINK_BK="$(backup_file "$link" pre-gw-link)" || die "备份 $link 失败" "ls -ld $P1_BACKUPS"; fi
ln -sfn "$target" "$link" || die "创建配置符号链接失败：$link" "ls -ld $conf_dir"
manifest_add symlink "$link" "$target"
openresty -t >/dev/null 2>&1 || { openresty -t 2>&1 | tail -20; rollback; die "openresty -t 失败" "openresty -t" "检查 $target 与主配置 include"; }
reload_openresty || { rollback; die "OpenResty reload 失败" "systemctl status openresty; openresty -t" "修复后手工 reload"; }
# 就绪探测：本机回环（监控主机带客户端证书 / 主机无证书期望 400）
ok_ready=0
for i in $(seq 1 30); do
  if [[ "$ROLE_ARG" == "monitor" ]]; then
    code="$(curl -sS -m 5 --noproxy '*' --connect-to "${BIND_IP}:${PORT}:127.0.0.1:${PORT}" \
      --cacert "$P1_TLS/ca.crt" --cert "$P1_TLS/prometheus.crt" --key "$P1_TLS/prometheus.key" \
      -o /dev/null -w '%{http_code}' "https://${BIND_IP}:${PORT}/metrics/node" 2>/dev/null || true)"
    case "$code" in 200|502|503|504) ok_ready=1; break ;; esac
  else
    code="$(curl -sS -m 5 --noproxy '*' --connect-to "${BIND_IP}:${PORT}:127.0.0.1:${PORT}" \
      --cacert "$P1_TLS/ca.crt" -o /dev/null -w '%{http_code}' "https://${BIND_IP}:${PORT}/metrics/node" 2>/dev/null || true)"
    [[ "$code" == "400" ]] && { ok_ready=1; break; }
  fi
  sleep 1
done
[[ $ok_ready -eq 1 ]] || { rollback; die "网关就绪探测失败（回环返回 ${code:-000}）" "ss -lntp | grep ${PORT}; tail -n 20 $P1_LOGS/openresty/monitoring-9443-error.log" "确认证书/配置后重跑 install.sh"; }
ok "9443 网关已生效（回环探测通过）"
# 监控主机：nat 排除 systemd 单元（重启后仍自动恢复规则）
if [[ "$ROLE_ARG" == "monitor" ]]; then
  ipt="$(command -v iptables || true)"
  [[ -n "$ipt" ]] || die "缺少 iptables，无法安装 nat 排除规则" "which iptables"
  unit="$P1_SYSTEMD_DIR/monitoring-nat-exclude.service"
  cat > "$unit" <<UNIT
[Unit]
Description=Monitoring nat POSTROUTING exclude rule (phase1)
After=docker.service
Wants=docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
# 删除旧的同名规则（忽略不存在），再插到最前；重复执行结果仍只有一条
ExecStartPre=-$ipt -w -t nat -D POSTROUTING -s ${ALLOW_SOURCE} -d ${ALLOW_SOURCE} -j ACCEPT
ExecStart=$ipt -w -t nat -I POSTROUTING 1 -s ${ALLOW_SOURCE} -d ${ALLOW_SOURCE} -j ACCEPT
ExecStop=-$ipt -w -t nat -D POSTROUTING -s ${ALLOW_SOURCE} -d ${ALLOW_SOURCE} -j ACCEPT

[Install]
WantedBy=multi-user.target
UNIT
  chmod 644 "$unit"; manifest_add file "$unit"
  ln -sfn "$unit" "$P1_SYSTEMD_UNIT_DIR/monitoring-nat-exclude.service" || die "创建 nat 单元符号链接失败"
  manifest_add symlink "$P1_SYSTEMD_UNIT_DIR/monitoring-nat-exclude.service" "$unit"
  manifest_add systemd-unit monitoring-nat-exclude.service
  systemctl daemon-reload || die "systemctl daemon-reload 失败"
  systemctl enable monitoring-nat-exclude.service >/dev/null 2>&1 || die "启用 monitoring-nat-exclude 失败" "systemctl status monitoring-nat-exclude"
  systemctl restart monitoring-nat-exclude.service || die "启动 monitoring-nat-exclude 失败" "journalctl -u monitoring-nat-exclude -n 30"
  manifest_add iptables "nat POSTROUTING -s ${ALLOW_SOURCE} -d ${ALLOW_SOURCE} -j ACCEPT"
  mkdir -p "$P1_STATE"; printf 'nat POSTROUTING -s %s -d %s -j ACCEPT\n' "$ALLOW_SOURCE" "$ALLOW_SOURCE" > "$P1_NAT_STATE"; chmod 600 "$P1_NAT_STATE"; manifest_add file "$P1_NAT_STATE"
  ok "nat POSTROUTING 排除规则已生效（-s/-d ${ALLOW_SOURCE} -j ACCEPT，位于最前）"
fi
audit_log "gateway-install($HOST_NAME)" "ok"

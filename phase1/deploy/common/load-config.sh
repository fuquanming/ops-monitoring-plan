# shellcheck shell=bash
# 从安装包读取环境事实（prod.env 优先，没有则用 example），并校验关键项
# 主机 IP/角色/端口/证书 SAN 的唯一事实源是 hosts.tsv；prod.env 只放站点级参数与角色主机名
P1_ENV_SRC="${P1_ENV_SRC:-}"
if [[ -z "$P1_ENV_SRC" || ! -f "$P1_ENV_SRC" ]]; then
  for _envf in "$P1_ENV_FILE" "$P1_PKG_INVENTORY/prod.env" "$P1_PKG_INVENTORY/prod.env.example"; do
    if [[ -f "$_envf" ]]; then P1_ENV_SRC="$_envf"; break; fi
  done
fi
[[ -f "$P1_ENV_SRC" ]] || die "缺少环境配置文件：$P1_ENV_FILE 或 $P1_PKG_INVENTORY/prod.env（或 prod.env.example）" "ls -l $P1_ENV_FILE $P1_PKG_INVENTORY"
cfg_get() { read_env_val "$1" "$P1_ENV_SRC"; }
SERVER1_IP=""; SERVER2_IP=""; SERVER3_IP=""
MONITOR_HOST=""; MONITOR_IP=""; MONITOR_SAN=""; MONITOR_PORT=""
UI_PROXY_HOST="$(cfg_get UI_PROXY_HOST)"; UI_PROXY_HOST="${UI_PROXY_HOST:-server1}"
PROBE_HOST="$(cfg_get PROBE_HOST)"; PROBE_HOST="${PROBE_HOST:-server2}"
MONITOR_HTTPS_PORT="$(cfg_get MONITOR_HTTPS_PORT)"; MONITOR_HTTPS_PORT="${MONITOR_HTTPS_PORT:-9443}"
MONITOR_UI_PORT="$(cfg_get MONITOR_UI_PORT)"; MONITOR_UI_PORT="${MONITOR_UI_PORT:-9091}"
NODE_EXPORTER_PORT="$(cfg_get NODE_EXPORTER_PORT)"; NODE_EXPORTER_PORT="${NODE_EXPORTER_PORT:-9100}"
DOCKER_NETWORK_NAME="$(cfg_get DOCKER_NETWORK_NAME)"; DOCKER_NETWORK_NAME="${DOCKER_NETWORK_NAME:-monitoring}"
DOCKER_NETWORK_SUBNET="$(cfg_get DOCKER_NETWORK_SUBNET)"; DOCKER_NETWORK_SUBNET="${DOCKER_NETWORK_SUBNET:-172.31.240.0/24}"
DOCKER_GW_IP="$(cfg_get DOCKER_GW_IP)"; DOCKER_GW_IP="${DOCKER_GW_IP:-172.31.240.1}"
PROMETHEUS_CLIENT_CN="$(cfg_get PROMETHEUS_CLIENT_CN)"; PROMETHEUS_CLIENT_CN="${PROMETHEUS_CLIENT_CN:-prometheus}"
OPENRESTY_CONF_DIR="$(cfg_get OPENRESTY_CONF_DIR)"; OPENRESTY_CONF_DIR="${OPENRESTY_CONF_DIR:-$P1_OPENRESTY_CONF_DIR_DEFAULT}"
CERT_WARN_DAYS="$(cfg_get CERT_WARN_DAYS)"; CERT_WARN_DAYS="${CERT_WARN_DAYS:-30}"
validate_ipv4 "$DOCKER_GW_IP" || die "prod.env 中 DOCKER_GW_IP 不是合法 IPv4：$DOCKER_GW_IP" "$P1_ENV_SRC"
validate_cidr "$DOCKER_NETWORK_SUBNET" || die "prod.env 中 DOCKER_NETWORK_SUBNET 不是合法 CIDR：$DOCKER_NETWORK_SUBNET" "$P1_ENV_SRC"
[[ "$PROMETHEUS_CLIENT_CN" =~ ^[A-Za-z0-9_-]+$ ]] || die "PROMETHEUS_CLIENT_CN 只允许字母/数字/下划线/短横线：$PROMETHEUS_CLIENT_CN" "$P1_ENV_SRC"
validate_port "$MONITOR_HTTPS_PORT" || die "prod.env 中 MONITOR_HTTPS_PORT 非法（1-65535）：$MONITOR_HTTPS_PORT" "$P1_ENV_SRC"
validate_port "$MONITOR_UI_PORT" || die "prod.env 中 MONITOR_UI_PORT 非法（1-65535）：$MONITOR_UI_PORT" "$P1_ENV_SRC"
validate_port "$NODE_EXPORTER_PORT" || die "prod.env 中 NODE_EXPORTER_PORT 非法（1-65535）：$NODE_EXPORTER_PORT" "$P1_ENV_SRC"
[[ "$DOCKER_NETWORK_NAME" =~ ^[A-Za-z0-9_.-]+$ ]] || die "prod.env 中 DOCKER_NETWORK_NAME 非法：$DOCKER_NETWORK_NAME" "$P1_ENV_SRC"
[[ "$CERT_WARN_DAYS" =~ ^[0-9]{1,4}$ ]] || die "prod.env 中 CERT_WARN_DAYS 非法：$CERT_WARN_DAYS" "$P1_ENV_SRC"
[[ "$OPENRESTY_CONF_DIR" == /* && "$OPENRESTY_CONF_DIR" != *" "* && "$OPENRESTY_CONF_DIR" =~ ^/[A-Za-z0-9_./-]+$ ]] || die "prod.env 中 OPENRESTY_CONF_DIR 非法（需绝对路径且无空格）：$OPENRESTY_CONF_DIR" "$P1_ENV_SRC"
[[ "$UI_PROXY_HOST" =~ ^[A-Za-z0-9_-]+$ ]] || die "prod.env 中 UI_PROXY_HOST 非法（应为 hosts.tsv 中的主机名，如 server1）：$UI_PROXY_HOST" "$P1_ENV_SRC"
if [[ "$PROBE_HOST" != "none" && "$PROBE_HOST" != "disabled" ]]; then
  [[ "$PROBE_HOST" =~ ^[A-Za-z0-9_-]+$ ]] || die "prod.env 中 PROBE_HOST 非法（应为 hosts.tsv 中的主机名，如 server2；不需要探活可设为 none）：$PROBE_HOST" "$P1_ENV_SRC"
fi
# 主机清单查找顺序：显式 HOSTS_TSV → 已安装根 etc/inventory → CA 根 ca/inventory → 安装包 inventory → 示例
if [[ -z "${HOSTS_TSV:-}" ]]; then
  for _h in "$P1_INV_DIR/hosts.tsv" "$P1_CA/inventory/hosts.tsv" "$P1_PKG_INVENTORY/hosts.tsv" "$P1_PKG_INVENTORY/hosts.tsv.example"; do
    if [[ -f "$_h" ]]; then HOSTS_TSV="$_h"; break; fi
  done
fi
[[ -n "${HOSTS_TSV:-}" && -f "$HOSTS_TSV" ]] || die "缺少主机清单：$P1_PKG_INVENTORY/hosts.tsv（或 hosts.tsv.example）" "ls -l $P1_PKG_INVENTORY"
# 从 hosts.tsv 推导角色 IP（单一事实源）：monitor 主机、UI_PROXY_HOST、PROBE_HOST
_mon_count=0; _ui_ip=""; _probe_ip=""
while IFS=$'\t' read -r _n _r _ip _gw _cn _san _en _rest || [[ -n "${_n:-}" ]]; do
  [[ -z "${_n:-}" || "$_n" == \#* ]] && continue
  [[ "${_en:-}" == "true" ]] || continue
  case "$_r" in host|monitor) ;; *) die "hosts.tsv 中 $_n 的 role 非法（只能是 host|monitor）：$_r" "$HOSTS_TSV" ;; esac
  validate_ipv4 "$_ip" || die "hosts.tsv 中 $_n 的 ip 非法：$_ip" "$HOSTS_TSV"
  validate_ipv4 "$_san" || die "hosts.tsv 中 $_n 的 san_ip 非法：$_san" "$HOSTS_TSV"
  validate_port "$_gw" || die "hosts.tsv 中 $_n 的 gateway_port 非法：$_gw" "$HOSTS_TSV"
  if [[ "$_r" == "monitor" ]]; then
    _mon_count=$((_mon_count + 1)); MONITOR_HOST="$_n"; MONITOR_IP="$_ip"; MONITOR_SAN="$_san"; MONITOR_PORT="$_gw"
  fi
  if [[ "$_n" == "$UI_PROXY_HOST" ]]; then _ui_ip="$_ip"; fi
  if [[ "$_n" == "$PROBE_HOST" ]]; then _probe_ip="$_ip"; fi
done < "$HOSTS_TSV"
[[ $_mon_count -eq 1 ]] || die "hosts.tsv 必须恰好有 1 个启用的 monitor 主机（当前 ${_mon_count}）" "$HOSTS_TSV"
[[ -n "$_ui_ip" ]] || die "UI_PROXY_HOST=$UI_PROXY_HOST 在 hosts.tsv 中不存在或未启用" "$HOSTS_TSV" "把 prod.env 的 UI_PROXY_HOST 改成实际页面反代来源主机名（如 server1）"
if [[ "$PROBE_HOST" == "none" || "$PROBE_HOST" == "disabled" ]]; then
  PROBE_HOST=""; _probe_ip="127.0.0.1"
else
  [[ -n "$_probe_ip" ]] || die "PROBE_HOST=$PROBE_HOST 在 hosts.tsv 中不存在或未启用" "$HOSTS_TSV" "把 prod.env 的 PROBE_HOST 改成实际探活主机名（如 server2）；不需要探活可设为 none"
fi
[[ "$MONITOR_SAN" == "$DOCKER_GW_IP" ]] || die "hosts.tsv 中 monitor 主机 $MONITOR_HOST 的 san_ip=$MONITOR_SAN 与 prod.env 的 DOCKER_GW_IP=$DOCKER_GW_IP 不一致" "$HOSTS_TSV" "把 hosts.tsv 中 monitor 的 san_ip 改为 $DOCKER_GW_IP（或调整 prod.env）"
SERVER1_IP="$_ui_ip"; SERVER2_IP="$_probe_ip"; SERVER3_IP="$MONITOR_IP"
# 兼容旧 prod.env：若仍保留 SERVER*_IP 行，必须与 hosts.tsv 推导值一致（避免两处配置不一致）
_legacy_s1="$(cfg_get SERVER1_IP)"; _legacy_s2="$(cfg_get SERVER2_IP)"; _legacy_s3="$(cfg_get SERVER3_IP)"
if [[ -n "$_legacy_s1" && "$_legacy_s1" != "$SERVER1_IP" ]]; then
  die "prod.env 中 SERVER1_IP=$_legacy_s1 与 hosts.tsv 中 UI_PROXY_HOST=$UI_PROXY_HOST 的 IP=$SERVER1_IP 不一致；IP 以 hosts.tsv 为准，请删除 prod.env 的 SERVER1_IP 行或改成一致（或用 monitoring-ctl.sh host-ip-set 同步）" "$P1_ENV_SRC"
fi
if [[ -n "$_legacy_s2" && "$_legacy_s2" != "$SERVER2_IP" ]]; then
  die "prod.env 中 SERVER2_IP=$_legacy_s2 与 hosts.tsv 中 PROBE_HOST=${PROBE_HOST:-none} 的 IP=$SERVER2_IP 不一致；IP 以 hosts.tsv 为准，请删除 prod.env 的 SERVER2_IP 行或改成一致（或用 monitoring-ctl.sh host-ip-set 同步）" "$P1_ENV_SRC"
fi
if [[ -n "$_legacy_s3" && "$_legacy_s3" != "$SERVER3_IP" ]]; then
  die "prod.env 中 SERVER3_IP=$_legacy_s3 与 hosts.tsv 中 monitor 主机 $MONITOR_HOST 的 IP=$SERVER3_IP 不一致；IP 以 hosts.tsv 为准，请删除 prod.env 的 SERVER3_IP 行或改成一致（或用 monitoring-ctl.sh host-ip-set 同步）" "$P1_ENV_SRC"
fi
MONITOR_BASE_URL="$(cfg_get MONITOR_BASE_URL)"
if [[ -z "$MONITOR_BASE_URL" ]]; then MONITOR_BASE_URL="https://${SERVER3_IP}:${MONITOR_UI_PORT}"; fi
[[ "$MONITOR_BASE_URL" =~ ^https?://[^[:space:]]+$ ]] || die "prod.env 中 MONITOR_BASE_URL 非法（需 http(s):// 开头且无空白）：$MONITOR_BASE_URL" "$P1_ENV_SRC"

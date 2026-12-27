# shellcheck shell=bash
# =============================================================================
# 唯一路径定义（阶段一新版）：所有脚本 source 本文件，不在别处写死 /opt/monitoring
# 服务器上唯一实体目录：$P1_ROOT；系统里只保留少量锚点（符号链接/规则/用户/Docker）
# =============================================================================
P1_ROOT="${P1_ROOT:-/opt/monitoring}"
while [[ "$P1_ROOT" == */ && "$P1_ROOT" != "/" ]]; do P1_ROOT="${P1_ROOT%/}"; done
P1_RUNTIME="$P1_ROOT/runtime"          # node_exporter 二进制（运行必需）
P1_LIBEXEC="$P1_ROOT/libexec"          # 仅 cron 调用的只读运行脚本（cert-expiry / probe）
P1_ETC="$P1_ROOT/etc"
P1_ENV_DIR="$P1_ETC/env"
P1_ENV_FILE="$P1_ENV_DIR/prod.env"
P1_INV_DIR="$P1_ETC/inventory"
P1_OR_DIR="$P1_ETC/openresty"
P1_ROUTES_DIR="$P1_OR_DIR/routes"
P1_SYSTEMD_DIR="$P1_ETC/systemd"
P1_CRON_DIR="$P1_ETC/cron.d"
P1_COMPOSE_DIR="$P1_ETC/compose"
P1_COMPOSE_FILE="$P1_COMPOSE_DIR/docker-compose.yml"
P1_PROM_DIR="$P1_ETC/prometheus"
P1_PROM_TARGETS="$P1_PROM_DIR/targets"
P1_PROM_TLS="$P1_PROM_DIR/tls"   # Prometheus 最小客户端证书目录（仅 ca.crt/prometheus.crt/prometheus.key）
P1_ALERTMANAGER_DIR="$P1_ETC/alertmanager"
P1_BLACKBOX_DIR="$P1_ETC/blackbox"
P1_BLACKBOX_TLS="$P1_BLACKBOX_DIR/tls"   # Blackbox 最小客户端证书目录（仅 ca.crt/prometheus.crt/prometheus.key）
P1_GRAFANA_DIR="$P1_ETC/grafana"
P1_TLS="$P1_ROOT/tls"
P1_SECRETS="$P1_ROOT/secrets"
P1_STATE="$P1_ROOT/state"
P1_TEXTFILE="$P1_ROOT/textfile"
P1_LOGS="$P1_ROOT/logs"
P1_BACKUPS="$P1_ROOT/backups"
P1_DATA="$P1_ROOT/data"
P1_RUN="$P1_ROOT/run"
P1_CA="$P1_ROOT/ca"
P1_CA_OUT="$P1_CA/out"
P1_MANIFEST="$P1_STATE/manifest.list"
P1_UFW_STATE="$P1_STATE/ufw-rules.list"
P1_NAT_STATE="$P1_STATE/nat-no-snat.list"
P1_CREATED_STATE="$P1_STATE/created.list"
P1_VERSION_FILE="$P1_STATE/version.json"
P1_AUDIT_LOG="$P1_LOGS/audit.log"
# 管理脚本只在原安装包（phase1/）里；服务器上不放管理脚本
P1_PKG_DIR="${P1_PACKAGE_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
P1_PKG_INVENTORY="$P1_PKG_DIR/deploy/inventory"
P1_PKG_TEMPLATES="$P1_PKG_DIR/deploy/render/templates"
P1_PKG_MONITOR="$P1_PKG_DIR/deploy/monitor"
P1_PKG_CERTS="$P1_PKG_DIR/deploy/certs"
# 系统锚点（无法放进根目录的极少数位置）
P1_SYSTEMD_UNIT_DIR="/etc/systemd/system"
P1_CRON_SYSTEM_DIR="/etc/cron.d"
P1_OPENRESTY_CONF_DIR_DEFAULT="/usr/local/openresty/nginx/conf/conf.d"
P1_OPENRESTY_CONF_DIR_ALT="/etc/openresty/conf.d"

#!/usr/bin/env bash
# =============================================================================
# 渲染并安装 OpenResty 9443 监控网关（阶段一：/metrics/node，mTLS）
# 用法（root；SERVER1/2 需 --bind-ip 本机 IP，SERVER3 用 DOCKER_GW_IP）：
#   sudo bash install-host-gateway.sh --env-file ../inventory/prod.env \
#        --role server1 --bind-ip 192.168.1.2 --conf-dir /etc/openresty/conf.d
# 选项：--dry-run 只渲染打印；--apply-ufw 追加监控专用最小 ufw allow 规则并记录（不修改 ufw 默认策略/开关、不删除原规则）
# 说明：SERVER3 会幂等添加 nat POSTROUTING 排除规则（-s/-d DOCKER_NETWORK_SUBNET -j ACCEPT，避免宿主机访问网关 IP
#       被 Docker MASQUERADE 改写源地址），记录在 /etc/monitoring-phase1/nat-no-snat.list，卸载时由卸载脚本删除。
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common/lib.sh
source "$SCRIPT_DIR/../common/lib.sh"

ENV_FILE="$SCRIPT_DIR/../inventory/prod.env"
ROLE=""
BIND_IP=""
CONF_DIR=""
TPL="$SCRIPT_DIR/templates/openresty-gateway-9443.conf.tpl"
LOG_DIR="/var/log/openresty"
ROUTES_INCLUDE_DIR="/etc/monitoring-openresty/routes"
SERVICE_NAME="openresty"
BACKUP_DIR="/var/backups/monitoring-phase1"
NAT_STATE_FILE="${PHASE1_NAT_STATE:-/etc/monitoring-phase1/nat-no-snat.list}"
DRY_RUN=0
APPLY_UFW=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --env-file) ENV_FILE="${2:-}"; shift 2 ;;
        --role) ROLE="${2:-}"; shift 2 ;;
        --bind-ip) BIND_IP="${2:-}"; shift 2 ;;
        --conf-dir) CONF_DIR="${2:-}"; shift 2 ;;
        --template) TPL="${2:-}"; shift 2 ;;
        --log-dir) LOG_DIR="${2:-}"; shift 2 ;;
        --routes-include-dir) ROUTES_INCLUDE_DIR="${2:-}"; shift 2 ;;
        --service-name) SERVICE_NAME="${2:-}"; shift 2 ;;
        --backup-dir) BACKUP_DIR="${2:-}"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --apply-ufw) APPLY_UFW=1; shift ;;
        -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
        *) die "未知参数：$1" ;;
    esac
done

[[ -n "$ROLE" ]] || die "必须指定 --role server1|server2|server3"
case "$ROLE" in
    server1|server2|server3) ;;
    *) die "--role 只能是 server1|server2|server3" ;;
esac
load_env_file "$ENV_FILE"
req_var SERVER1_IP SERVER2_IP SERVER3_IP MONITOR_HTTPS_PORT NODE_EXPORTER_PORT TLS_DIR PROMETHEUS_CLIENT_CN

if [[ -z "$CONF_DIR" ]]; then
    die "必须指定 --conf-dir（现场 OpenResty 的 conf.d 目录）"
fi
[[ "$SERVICE_NAME" =~ ^[A-Za-z0-9_.@-]+$ ]] || die "--service-name 含非法字符：$SERVICE_NAME"
if [[ -z "$BIND_IP" ]]; then
    case "$ROLE" in
        server1) BIND_IP="$SERVER1_IP" ;;
        server2) BIND_IP="$SERVER2_IP" ;;
        server3) BIND_IP="${DOCKER_GW_IP:-}" ;;
    esac
fi
[[ -n "$BIND_IP" ]] || die "无法确定 --bind-ip（可使用 inventory 的 SERVERn_IP/DOCKER_GW_IP）"

if [[ "$ROLE" == server3 ]]; then
    [[ -n "${DOCKER_GW_IP:-}" ]] || die "server3 需要 DOCKER_GW_IP"
    [[ -n "${DOCKER_NETWORK_SUBNET:-}" ]] || die "server3 需要 DOCKER_NETWORK_SUBNET"
    ALLOW_SOURCE="$DOCKER_NETWORK_SUBNET"
else
    ALLOW_SOURCE="$SERVER3_IP"
fi
[[ -n "$ALLOW_SOURCE" ]] || die "ALLOW_SOURCE 为空"
# 拒绝过宽的来源/CN（防 prod.env 误配把 allow 放宽成全网或把 CN 变成正则通配）
case "$ALLOW_SOURCE" in
    all|any|0.0.0.0/0|0.0.0.0|::/0|::) die "ALLOW_SOURCE 不能是全网地址：$ALLOW_SOURCE" ;;
esac
[[ "$PROMETHEUS_CLIENT_CN" =~ ^[A-Za-z0-9_-]+$ ]] || \
    die "PROMETHEUS_CLIENT_CN 只允许字母、数字、下划线、短横线：$PROMETHEUS_CLIENT_CN"

# 基本值校验（避免模板注入非法字符）
for pair in "ROLE=$ROLE" "BIND_IP=$BIND_IP" "ALLOW_SOURCE=$ALLOW_SOURCE" \
            "SERVER1_IP=$SERVER1_IP" "SERVER2_IP=$SERVER2_IP" "SERVER3_IP=$SERVER3_IP" \
            "MONITOR_HTTPS_PORT=$MONITOR_HTTPS_PORT" "NODE_EXPORTER_PORT=$NODE_EXPORTER_PORT" \
            "TLS_DIR=$TLS_DIR" "PROMETHEUS_CLIENT_CN=$PROMETHEUS_CLIENT_CN" \
            "LOG_DIR=$LOG_DIR" "ROUTES_INCLUDE_DIR=$ROUTES_INCLUDE_DIR"; do
    validate_safe_value "${pair%%=*}" "${pair#*=}"
done
[[ "$BIND_IP" != "0.0.0.0" && "$BIND_IP" != "::" ]] || die "禁止监听 0.0.0.0/::"
[[ "$BIND_IP" != "127.0.0.1" ]] || die "--bind-ip 不能是 127.0.0.1（模板已固定监听 127.0.0.1 回环，避免重复 listen）"
for _p in "MONITOR_HTTPS_PORT=$MONITOR_HTTPS_PORT" "NODE_EXPORTER_PORT=$NODE_EXPORTER_PORT"; do
    _pn="${_p%%=*}"; _pv="${_p#*=}"
    [[ "$_pv" =~ ^[0-9]{1,5}$ ]] && (( 10#$_pv >= 1 && 10#$_pv <= 65535 )) || die "${_pn} 非法（需 1-65535）：$_pv"
done
# 严格 IPv4（拒绝前导零八位组，如 00.0.0.0/010.001.1.1）
valid_ipv4_strict() {
    local ip="$1" a b c d oct
    [[ "$ip" =~ ^(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$ ]] || return 1
    IFS=. read -r a b c d <<< "$ip"
    for oct in "$a" "$b" "$c" "$d"; do (( 10#$oct <= 255 )) || return 1; done
    return 0
}
# ALLOW_SOURCE 必须是严格 IPv4 或 IPv4/CIDR（前缀 1-32，拒绝 /0、前导零与非法八位组）
valid_ipv4_or_cidr() {
    local v="$1" ip prefix="" oct
    [[ "$v" =~ ^((0|[1-9][0-9]{0,2})\.){3}(0|[1-9][0-9]{0,2})(/(0|[1-9][0-9]?))?$ ]] || return 1
    ip="${v%%/*}"
    if [[ "$v" == */* ]]; then prefix="${v#*/}"; fi
    local IFS=.
    for oct in $ip; do (( 10#$oct <= 255 )) || return 1; done
    if [[ -n "$prefix" ]]; then (( 10#$prefix >= 1 && 10#$prefix <= 32 )) || return 1; fi
    return 0
}
valid_ipv4_strict "$BIND_IP" || die "BIND_IP 不是合法 IPv4（不允许前导零/非 IPv4）：$BIND_IP"
valid_ipv4_or_cidr "$ALLOW_SOURCE" || die "ALLOW_SOURCE 不是合法 IPv4/CIDR：$ALLOW_SOURCE"
if [[ "$ROLE" == "server3" ]]; then
    [[ "$ALLOW_SOURCE" == */* ]] || die "SERVER3 的 DOCKER_NETWORK_SUBNET 必须是 CIDR（如 172.31.240.0/24），当前为：$ALLOW_SOURCE"
fi

TMP="$(mktemp /tmp/openresty-gateway-9443.XXXXXX)"
trap 'rm -f "$TMP"' EXIT
render_template "$TPL" "$TMP" \
    "ROLE=$ROLE" \
    "BIND_IP=$BIND_IP" \
    "ALLOW_SOURCE=$ALLOW_SOURCE" \
    "SERVER1_IP=$SERVER1_IP" \
    "SERVER2_IP=$SERVER2_IP" \
    "SERVER3_IP=$SERVER3_IP" \
    "MONITOR_HTTPS_PORT=$MONITOR_HTTPS_PORT" \
    "NODE_EXPORTER_PORT=$NODE_EXPORTER_PORT" \
    "TLS_DIR=$TLS_DIR" \
    "PROMETHEUS_CLIENT_CN=$PROMETHEUS_CLIENT_CN" \
    "LOG_DIR=$LOG_DIR" \
    "ROUTES_INCLUDE_DIR=$ROUTES_INCLUDE_DIR"

# 渲染后静态断言安全基线（防止模板/变量被改坏：必须强制客户端证书、信任 CA、只放行预期来源、拒绝其余、校验 CN）
assert_rendered_baseline() {
    local f="$1" missing=""
    # 行首锚定（避免被 limit_except 内的 deny all / 注释里的字样误满足）
    grep -Eq '^[[:space:]]*ssl_verify_client[[:space:]]+on;' "$f" || missing+=" ssl_verify_client=on"
    grep -qF "ssl_client_certificate ${TLS_DIR}/ca.crt;" "$f" || missing+=" ssl_client_certificate(${TLS_DIR}/ca.crt)"
    grep -Eq "^[[:space:]]*allow[[:space:]]+${ALLOW_SOURCE};" "$f" || missing+=" allow(${ALLOW_SOURCE})"
    grep -Eq '^[[:space:]]*allow[[:space:]]+127\.0\.0\.1;' "$f" || missing+=" allow(127.0.0.1)"
    # 只允许上面两条 allow（防止模板/变量被改成 allow all 或额外网段）
    if grep -E '^[[:space:]]*allow[[:space:]]' "$f" | grep -Ev "^[[:space:]]*allow[[:space:]]+(${ALLOW_SOURCE}|127\.0\.0\.1);$" | grep -q .; then missing+=" unexpected-allow"; fi
    grep -Eq '^[[:space:]]*deny[[:space:]]+all;' "$f" || missing+=" deny-all"
    # listen 白名单：只允许 BIND_IP:PORT ssl 与 127.0.0.1:PORT ssl（含裸端口/0.0.0.0/[::]/* 等通配写法一律拒绝）
    grep -Eq "^[[:space:]]*listen[[:space:]]+${BIND_IP}:${MONITOR_HTTPS_PORT}[[:space:]]+ssl;" "$f" || missing+=" listen(${BIND_IP}:${MONITOR_HTTPS_PORT})"
    grep -Eq "^[[:space:]]*listen[[:space:]]+127\.0\.0\.1:${MONITOR_HTTPS_PORT}[[:space:]]+ssl;" "$f" || missing+=" listen(127.0.0.1:${MONITOR_HTTPS_PORT})"
    if grep -E '^[[:space:]]*listen[[:space:]]' "$f" | grep -Ev "^[[:space:]]*listen[[:space:]]+(${BIND_IP}|127\.0\.0\.1):${MONITOR_HTTPS_PORT}[[:space:]]+ssl;$" | grep -q .; then missing+=" unexpected-listen"; fi
    grep -qF 'limit_except GET { deny all; }' "$f" || missing+=" limit_except-GET"
    grep -qF "CN=${PROMETHEUS_CLIENT_CN}" "$f" || missing+=" CN(${PROMETHEUS_CLIENT_CN})"
    grep -qF 'if ($ssl_client_s_dn !~' "$f" || missing+=" ssl_client_s_dn"
    [[ -z "$missing" ]] || die "渲染后的配置缺少安全基线：${missing}"
}
assert_rendered_baseline "$TMP"

if [[ $DRY_RUN -eq 1 ]]; then
    log "DRY-RUN：渲染结果如下（未写入任何文件）"
    cat "$TMP"
    exit 0
fi

require_root
require_openresty
[[ -f "$TLS_DIR/server.crt" && -f "$TLS_DIR/server.key" && -f "$TLS_DIR/ca.crt" ]] || \
    die "缺少 TLS 文件：$TLS_DIR/server.crt / server.key / ca.crt（先签发并部署证书）"
mkdir -p "$CONF_DIR" "$LOG_DIR" "$ROUTES_INCLUDE_DIR" "$BACKUP_DIR"
chmod 750 "$LOG_DIR"

TARGET="$CONF_DIR/monitoring-9443.conf"
BK=""
if [[ -f "$TARGET" ]]; then
    BK="$(backup_file "$TARGET" "$BACKUP_DIR")"
fi

restore_target() {
    if [[ -n "$BK" && -f "$BK" ]]; then
        if cp -a "$BK" "$TARGET"; then
            log "已恢复原配置：$TARGET（来自 $BK）"
            return 0
        fi
        warn "恢复原配置失败：$BK -> $TARGET"
        return 1
    fi
    if rm -f "$TARGET"; then
        log "已删除新配置：$TARGET"
        return 0
    fi
    warn "删除新配置失败：$TARGET"
    return 1
}

openresty_reload_now() {
    local units=""
    if command -v systemctl >/dev/null 2>&1; then
        units="$(systemctl list-unit-files 2>/dev/null || true)"
        if grep -q "^${SERVICE_NAME}\.service" <<< "$units"; then
            if systemctl is-active --quiet "$SERVICE_NAME"; then
                if systemctl reload "$SERVICE_NAME"; then return 0; fi
                warn "systemctl reload $SERVICE_NAME 失败，尝试 openresty -s reload"
            else
                if systemctl start "$SERVICE_NAME"; then return 0; fi
                warn "systemctl start $SERVICE_NAME 失败，尝试 openresty -s reload"
            fi
        fi
    fi
    openresty -s reload
}

RELOADED=0

rollback_and_die() {
    local reason="$1" reload_note="" restored=0
    if restore_target; then
        restored=1
    fi
    if [[ $restored -eq 1 && $RELOADED -eq 1 ]] && command -v openresty >/dev/null 2>&1; then
        if openresty -t >/dev/null 2>&1; then
            if openresty_reload_now; then
                reload_note="已按恢复后的配置重新 reload OpenResty"
            else
                reload_note="恢复配置后 OpenResty reload 失败，请手工执行 systemctl reload $SERVICE_NAME 或 openresty -s reload"
            fi
        else
            reload_note="恢复后的 OpenResty 配置 openresty -t 未通过，未重新 reload，请手工检查"
        fi
    fi
    if [[ $restored -eq 1 ]]; then
        die "$reason；已恢复原配置${reload_note:+（$reload_note）}"
    fi
    die "$reason；且回滚失败：无法恢复 $TARGET（原配置备份：${BK:-无}）${reload_note:+；$reload_note}。请立即手工检查 $TARGET 与 openresty -t 的输出。"
}

print_gateway_diagnostics() {
    log "---- 诊断信息（${BIND_IP}:${MONITOR_HTTPS_PORT}）----"
    if command -v ss >/dev/null 2>&1; then
        ss -lntp 2>/dev/null | grep -F ":${MONITOR_HTTPS_PORT}" >&2 || log "ss：没有进程监听端口 ${MONITOR_HTTPS_PORT}"
    else
        log "ss 命令不存在，跳过端口监听检查"
    fi
    if command -v openresty >/dev/null 2>&1; then
        log "openresty -T 中包含本配置次数：$(openresty -T 2>/dev/null | grep -c 'monitoring-9443\.conf' || true)"
    fi
    if command -v systemctl >/dev/null 2>&1; then
        systemctl status "$SERVICE_NAME" --no-pager -l 2>&1 | tail -n 15 >&2 || true
    fi
    tail -n 15 "$LOG_DIR/monitoring-9443-error.log" 2>/dev/null >&2 || true
    log "---- 诊断信息结束 ----"
}

T_OUT="$(mktemp /tmp/openresty-test.XXXXXX)"
T_T="$(mktemp /tmp/openresty-T.XXXXXX)"
trap 'rm -f "${TMP:-}" "${T_OUT:-}" "${T_T:-}"' EXIT

install -m 0644 "$TMP" "$TARGET"

if ! openresty -t >"$T_OUT" 2>&1; then
    cat "$T_OUT" >&2
    rollback_and_die "openresty -t 失败"
fi
if ! openresty -T >"$T_T" 2>&1; then
    cat "$T_T" >&2
    rollback_and_die "openresty -T 失败，无法确认配置是否被主配置 include"
fi
if ! grep -q 'monitoring-9443\.conf' "$T_T"; then
    rollback_and_die "配置未被 OpenResty 主配置 include（检查 nginx.conf 是否 include $CONF_DIR/*.conf）"
fi

# 重载/启动（异步生效）：等待新监听真正就绪；若本机有 mTLS 客户端证书，再验证 /metrics/node（200 或上游未就绪 502/503/504）
if ! openresty_reload_now; then
    rollback_and_die "OpenResty 重载/启动失败（检查 systemctl status $SERVICE_NAME 与 openresty -t 的输出）"
fi
RELOADED=1

# 方案 A：在 nat POSTROUTING 最前面排除监控子网互访，避免宿主机访问网关 IP（路由走 lo，出接口不是 br-xxx）
# 命中 Docker 的 `-A POSTROUTING -s <subnet> ! -o br-xxx -j MASQUERADE` 被 SNAT 成 eth0 IP（nginx 看到公网 IP → deny all 403）。
# 幂等且保持规则位于最前（Docker 重启/重建网络后重跑本脚本会自动恢复到最前）；子网记录到状态文件供卸载删除。
ensure_nat_no_snat() {
    local subnet="$1" first f
    if [[ "$subnet" != */* ]]; then subnet="${subnet}/32"; fi
    command -v iptables >/dev/null 2>&1 || { log "缺少 iptables，无法添加 nat POSTROUTING 排除规则"; return 1; }
    first="$(iptables -t nat -S POSTROUTING 2>/dev/null | awk '!/^-P /{print; exit}' || true)"
    if [[ "$first" == *"-s ${subnet} -d ${subnet} -j ACCEPT"* ]]; then
        log "nat POSTROUTING 排除规则已就绪（位于最前）：-s ${subnet} -d ${subnet} -j ACCEPT"
    else
        # 清掉可能存在的重复/非首条旧规则（只匹配本函数精确规则），再插到最前
        while iptables -t nat -D POSTROUTING -s "$subnet" -d "$subnet" -j ACCEPT 2>/dev/null; do :; done
        iptables -t nat -I POSTROUTING 1 -s "$subnet" -d "$subnet" -j ACCEPT || { log "添加 nat POSTROUTING 排除规则失败"; return 1; }
        log "已添加 nat POSTROUTING 排除规则（位于最前）：-s ${subnet} -d ${subnet} -j ACCEPT（仅避免同网段互访被 Docker MASQUERADE，不改其它规则）"
    fi
    f="$NAT_STATE_FILE"
    if mkdir -p "$(dirname "$f")" 2>/dev/null; then
        chmod 700 "$(dirname "$f")" 2>/dev/null || true
        if [[ ! -f "$f" ]]; then : > "$f" 2>/dev/null || log "警告：创建 nat 规则记录文件失败：$f"; fi
        chmod 600 "$f" 2>/dev/null || true
        if [[ -f "$f" ]] && ! grep -qxF "$subnet" "$f" 2>/dev/null; then printf '%s\n' "$subnet" >> "$f" || log "警告：写入 nat 规则记录文件失败：$f"; fi
    else
        log "警告：创建 nat 规则记录目录失败：$(dirname "$f")"
    fi
    return 0
}

wait_gateway_ready() {
    local i code pat ss_out cli_crt cli_key listening have_client=0 warned=0
    pat="${BIND_IP}:${MONITOR_HTTPS_PORT}"
    cli_crt="${PROMETHEUS_TLS_DIR:-/opt/monitoring/tls}/prometheus.crt"
    cli_key="${PROMETHEUS_TLS_DIR:-/opt/monitoring/tls}/prometheus.key"
    # SERVER3 必须同时存在客户端证书与私钥；缺失/不完整时不能降级为无证书探测
    if [[ "$ROLE" == "server3" ]]; then
        if [[ ! -f "$cli_crt" || ! -f "$cli_key" ]]; then
            log "SERVER3 缺少客户端证书/私钥：${cli_crt} / ${cli_key}（应成对存在；请先运行 install.sh 安装证书）"
            return 1
        fi
    fi
    if [[ -f "$cli_crt" && -f "$cli_key" ]]; then have_client=1; fi
    for i in $(seq 1 30); do
        listening=0
        if command -v ss >/dev/null 2>&1; then
            ss_out="$(ss -lntp 2>/dev/null || true)"
            if grep -qF "$pat" <<< "$ss_out"; then listening=1; fi
        else
            listening=1   # 没有 ss 时降级为直接 curl 探测
        fi
        if [[ $listening -eq 1 ]]; then
            if ! command -v curl >/dev/null 2>&1 || [[ ! -f "$TLS_DIR/ca.crt" ]]; then
                log "缺少 curl 或服务端 CA（$TLS_DIR/ca.crt），无法验证 TLS/mTLS，拒绝判定就绪"
                return 1
            fi
            if [[ $have_client -eq 1 ]]; then
                # 走 127.0.0.1 回环监听探测（--connect-to 只改 TCP 目标；Host 头与证书校验仍按 URL 主机 BIND_IP，IP 字面量不发 SNI）：
                # 源地址是 127.0.0.1，被模板 allow 127.0.0.1 放行，且不经过 Docker 的 MASQUERADE
                # （宿主机直连 BIND_IP 会因出接口 lo 命中 `! -o br-xxx -j MASQUERADE` 被 SNAT 成 eth0 IP → deny all 403）。
                # 200=正常；502/503/504=已通过 mTLS+CN+allow，仅上游 node_exporter 尚未就绪（步骤 8 早于步骤 9）；
                # 403 表示 CN/证书/allow 真的不匹配，视为失败。
                code="$(curl -s --noproxy '*' -o /dev/null -m 3 -w '%{http_code}' \
                    --connect-to "${BIND_IP}:${MONITOR_HTTPS_PORT}:127.0.0.1:${MONITOR_HTTPS_PORT}" \
                    --cacert "$TLS_DIR/ca.crt" --cert "$cli_crt" --key "$cli_key" \
                    "https://${BIND_IP}:${MONITOR_HTTPS_PORT}/metrics/node" || true)"
                case "$code" in
                    200|502|503|504) return 0 ;;
                esac
            else
                # 没有客户端证书（SERVER1/2 正常安装不装客户端证书）：走回环访问 /healthz，
                # 强制要求客户端证书时 nginx 会返回 400（证明 TLS 正常且 ssl_verify_client on 生效）；
                # 只有 ssl_verify_client on 在 TLS 层拒绝无证书时才返回 400；返回 200/403 等其它状态均不视为就绪。
                code="$(curl -s --noproxy '*' -o /dev/null -m 3 -w '%{http_code}' \
                    --connect-to "${BIND_IP}:${MONITOR_HTTPS_PORT}:127.0.0.1:${MONITOR_HTTPS_PORT}" \
                    --cacert "$TLS_DIR/ca.crt" "https://${BIND_IP}:${MONITOR_HTTPS_PORT}/healthz" || true)"
                if [[ "$code" == "400" ]]; then
                    if [[ $warned -eq 0 ]]; then
                        warn "未检测到客户端证书（$cli_crt）：已校验 TLS 与 ssl_verify_client on（无证书返回 400），未做带证书的 mTLS 校验"
                        warned=1
                    fi
                    return 0
                fi
            fi
        fi
        sleep 1
    done
    return 1
}

if ! command -v ss >/dev/null 2>&1 && ! command -v curl >/dev/null 2>&1; then
    rollback_and_die "缺少 ss 与 curl，无法校验 ${BIND_IP}:${MONITOR_HTTPS_PORT} 是否就绪"
fi
if ! wait_gateway_ready; then
    print_gateway_diagnostics
    rollback_and_die "OpenResty 重载/启动后等待 30 次探测，${BIND_IP}:${MONITOR_HTTPS_PORT} 仍未就绪（本机经 127.0.0.1 回环探测：SERVER3 带客户端证书访问 /metrics/node 需返回 200/502/503/504，403 为 CN/证书/allow 不匹配；SERVER1/2 无客户端证书访问 /healthz 应返回 400。检查：ss -lntp 是否同时监听 127.0.0.1:${MONITOR_HTTPS_PORT} 与 ${BIND_IP}:${MONITOR_HTTPS_PORT}、openresty -t、${LOG_DIR}/monitoring-9443-error.log）"
fi
# SERVER3：添加 nat POSTROUTING 排除规则（方案 A），使宿主机直连 DOCKER_GW_IP:9443 不再被 Docker MASQUERADE 改写源地址
if [[ "$ROLE" == "server3" ]]; then
    if ! ensure_nat_no_snat "$ALLOW_SOURCE"; then
        rollback_and_die "添加 nat POSTROUTING 排除规则失败（-s ${ALLOW_SOURCE} -d ${ALLOW_SOURCE} -j ACCEPT）；网关配置已回滚。请检查 iptables 后重跑"
    fi
fi

log "已安装并生效：$TARGET（$ROLE，监听 $BIND_IP:$MONITOR_HTTPS_PORT + 127.0.0.1:$MONITOR_HTTPS_PORT）"

if [[ $APPLY_UFW -eq 1 ]]; then
    if [[ "$ROLE" == server3 ]]; then
        [[ -n "${DOCKER_NETWORK_SUBNET:-}" ]] || die "--apply-ufw 需要 DOCKER_NETWORK_SUBNET"
        validate_safe_value DOCKER_NETWORK_SUBNET "$DOCKER_NETWORK_SUBNET"
        ufw_allow_once "$DOCKER_NETWORK_SUBNET" "$MONITOR_HTTPS_PORT"
    else
        ufw_allow_once "$SERVER3_IP" "$MONITOR_HTTPS_PORT"
    fi
fi

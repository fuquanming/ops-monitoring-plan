#!/usr/bin/env bash
# =============================================================================
# 安装 SERVER3 宿主机 OpenResty 管理入口（9091 替代原 nginx 容器）
# 用法（root）：
#   sudo bash install-s3-ui.sh --env-file ../inventory/prod.env --conf-dir /etc/openresty/conf.d
# 选项：--dry-run 只渲染；--apply-ufw 追加监控专用最小 ufw allow 规则并记录（不修改 ufw 默认策略/开关、不删除原规则）；--skip-nginx-stop 暂不停 nginx 容器
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common/lib.sh
source "$SCRIPT_DIR/../common/lib.sh"

ENV_FILE="$SCRIPT_DIR/../inventory/prod.env"
CONF_DIR=""
TPL="$SCRIPT_DIR/templates/openresty-s3-ui-9091.conf.tpl"
LOG_DIR="/var/log/openresty"
SERVICE_NAME="openresty"
BACKUP_DIR="/var/backups/monitoring-phase1"
UI_GROUP=""
DRY_RUN=0
APPLY_UFW=0
SKIP_NGINX_STOP=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --env-file) ENV_FILE="${2:-}"; shift 2 ;;
        --conf-dir) CONF_DIR="${2:-}"; shift 2 ;;
        --template) TPL="${2:-}"; shift 2 ;;
        --log-dir) LOG_DIR="${2:-}"; shift 2 ;;
        --service-name) SERVICE_NAME="${2:-}"; shift 2 ;;
        --backup-dir) BACKUP_DIR="${2:-}"; shift 2 ;;
        --ui-group) UI_GROUP="${2:-}"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --apply-ufw) APPLY_UFW=1; shift ;;
        --skip-nginx-stop) SKIP_NGINX_STOP=1; shift ;;
        -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
        *) die "未知参数：$1" ;;
    esac
done

[[ -n "$CONF_DIR" ]] || die "必须指定 --conf-dir（SERVER3 OpenResty conf.d 目录）"
[[ "$SERVICE_NAME" =~ ^[A-Za-z0-9_.@-]+$ ]] || die "--service-name 含非法字符：$SERVICE_NAME"
load_env_file "$ENV_FILE"
req_var SERVER1_IP SERVER2_IP SERVER3_IP MONITOR_UI_PORT UI_HTPASSWD MONITOR_DIR

for pair in "SERVER1_IP=$SERVER1_IP" "SERVER2_IP=$SERVER2_IP" "SERVER3_IP=$SERVER3_IP" \
            "MONITOR_UI_PORT=$MONITOR_UI_PORT" "UI_HTPASSWD=$UI_HTPASSWD" \
            "MONITOR_DIR=$MONITOR_DIR" "LOG_DIR=$LOG_DIR"; do
    validate_safe_value "${pair%%=*}" "${pair#*=}"
done

TMP="$(mktemp /tmp/openresty-s3-ui-9091.XXXXXX)"
trap 'rm -f "$TMP"' EXIT
render_template "$TPL" "$TMP" \
    "SERVER1_IP=$SERVER1_IP" \
    "SERVER2_IP=$SERVER2_IP" \
    "SERVER3_IP=$SERVER3_IP" \
    "MONITOR_UI_PORT=$MONITOR_UI_PORT" \
    "UI_HTPASSWD=$UI_HTPASSWD" \
    "LOG_DIR=$LOG_DIR"

if [[ $DRY_RUN -eq 1 ]]; then
    log "DRY-RUN：渲染结果如下（未写入任何文件）"
    cat "$TMP"
    exit 0
fi

require_root
require_openresty
require_cmd_hint curl "curl 是基础系统工具，请先由运维/用户安装（如 apt install -y curl / yum install curl）；本脚本不会自动安装。"
mkdir -p "$CONF_DIR" "$LOG_DIR" "$BACKUP_DIR"
chmod 750 "$LOG_DIR"

# 1) 备份原 nginx 配置与 compose，迁移 htpasswd
if [[ -d "$MONITOR_DIR/nginx" || -f "$MONITOR_DIR/docker-compose.yml" ]]; then
    ts="$(date +%Y%m%d-%H%M%S)"
    BK_DIR="$BACKUP_DIR/s3-nginx-$ts"
    ( umask 077; mkdir -p "$BK_DIR" ) || die "创建备份目录失败：$BK_DIR"
    chmod 700 "$BK_DIR"
    if [[ -d "$MONITOR_DIR/nginx" ]]; then
        cp -a "$MONITOR_DIR/nginx" "$BK_DIR/" || die "备份原 nginx 配置失败：$MONITOR_DIR/nginx"
    fi
    if [[ -f "$MONITOR_DIR/docker-compose.yml" ]]; then
        cp -a "$MONITOR_DIR/docker-compose.yml" "$BK_DIR/" || die "备份原 docker-compose.yml 失败"
    fi
    chmod -R go-rwx "$BK_DIR" || die "收紧备份目录权限失败：$BK_DIR"
    log "已备份原 nginx 配置/compose → $BK_DIR（700，仅 root 可读）"
fi

detect_ui_group() {
    local f u g
    for f in /usr/local/openresty/nginx/conf/nginx.conf /etc/openresty/nginx.conf; do
        [[ -f "$f" ]] || continue
        u="$(awk '$1 == "user" { gsub(";", "", $2); print $2; exit }' "$f" 2>/dev/null || true)"
        if [[ -n "$u" ]]; then
            if getent group "$u" >/dev/null 2>&1; then
                printf '%s\n' "$u"
                return 0
            fi
            g="$(id -gn "$u" 2>/dev/null || true)"
            if [[ -n "$g" ]] && getent group "$g" >/dev/null 2>&1; then
                printf '%s\n' "$g"
                return 0
            fi
        fi
    done
    if getent group www-data >/dev/null 2>&1; then
        printf '%s\n' www-data
    elif getent group nobody >/dev/null 2>&1; then
        printf '%s\n' nobody
    fi
}

SRC_HTPASSWD="$MONITOR_DIR/nginx/.htpasswd"
if [[ -f "$SRC_HTPASSWD" ]]; then
    install -d -m 750 "$(dirname "$UI_HTPASSWD")"
    install -m 640 "$SRC_HTPASSWD" "$UI_HTPASSWD"
    if [[ -z "$UI_GROUP" ]]; then
        UI_GROUP="$(detect_ui_group || true)"
    fi
    if [[ -n "$UI_GROUP" ]]; then
        getent group "$UI_GROUP" >/dev/null 2>&1 || die "指定的 --ui-group 不存在：$UI_GROUP"
        chgrp "$UI_GROUP" "$UI_HTPASSWD"
        # 父目录也必须让 worker 组可进入（否则 worker 打不开 htpasswd → 9091 返回 500）
        chgrp "$UI_GROUP" "$(dirname "$UI_HTPASSWD")" 2>/dev/null || true
        chmod 750 "$(dirname "$UI_HTPASSWD")" || true
        log "htpasswd 已迁移：$SRC_HTPASSWD → $UI_HTPASSWD（640，group=$UI_GROUP；目录 $(dirname "$UI_HTPASSWD") 750 group=$UI_GROUP）"
    else
        warn "未检测到 OpenResty worker 组，htpasswd 保持 root:root 640；若 Basic Auth 返回 500 请用 --ui-group 指定 worker 组"
        log "htpasswd 已迁移：$SRC_HTPASSWD → $UI_HTPASSWD（640）"
    fi
elif [[ ! -f "$UI_HTPASSWD" ]]; then
    die "找不到 htpasswd：$SRC_HTPASSWD（也没已有 $UI_HTPASSWD）；请先完成监控栈安装生成口令文件"
fi

# 2) 渲染并安装 OpenResty 配置；先做语法检查（此时不停止 nginx，失败不影响原入口）
TARGET="$CONF_DIR/monitoring-s3-ui-9091.conf"
BK=""
if [[ -f "$TARGET" ]]; then
    BK="$(backup_file "$TARGET" "$BACKUP_DIR")"
fi
NGINX_STOPPED=0
RELOADED=0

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

rollback_and_die() {
    local reason="$1" nginx_note="" reload_note="" restored=0
    if restore_target; then
        restored=1
    fi
    # 先恢复配置并 reload OpenResty（释放 SERVER3_IP:9091），再拉起旧 nginx 容器，避免端口冲突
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
    if [[ $NGINX_STOPPED -eq 1 ]]; then
        if docker start monitoring-nginx; then
            sleep 1
            if docker ps --format '{{.Names}} {{.State}}' | awk '$1=="monitoring-nginx" && $2=="running"{f=1} END{exit !f}'; then
                nginx_note="已重新启动原 monitoring-nginx 容器"
            else
                nginx_note="已尝试启动原 monitoring-nginx 容器，但未处于 running，请执行 docker ps -a 与 docker logs monitoring-nginx 检查"
            fi
        else
            nginx_note="【严重】回滚失败：无法重新启动原 monitoring-nginx 容器，请立即手工执行：docker start monitoring-nginx"
        fi
    fi
    if [[ $restored -eq 1 ]]; then
        die "$reason；已恢复原配置${reload_note:+（$reload_note）}${nginx_note:+（$nginx_note）}"
    fi
    die "$reason；且回滚失败：无法恢复 $TARGET（原配置备份：${BK:-无}）${reload_note:+；$reload_note}${nginx_note:+；$nginx_note}"
}

print_ui_diagnostics() {
    log "---- 诊断信息（${SERVER3_IP}:${MONITOR_UI_PORT}）----"
    if command -v ss >/dev/null 2>&1; then
        ss -lntp 2>/dev/null | grep -F ":${MONITOR_UI_PORT}" >&2 || log "ss：没有进程监听端口 ${MONITOR_UI_PORT}"
    else
        log "ss 命令不存在，跳过端口监听检查"
    fi
    if command -v openresty >/dev/null 2>&1; then
        log "openresty -T 中包含本配置次数：$(openresty -T 2>/dev/null | grep -c 'monitoring-s3-ui-9091\.conf' || true)"
    fi
    if command -v systemctl >/dev/null 2>&1; then
        systemctl status "$SERVICE_NAME" --no-pager -l 2>&1 | tail -n 15 >&2 || true
    fi
    tail -n 15 "$LOG_DIR/monitoring-ui-9091-error.log" 2>/dev/null >&2 || true
    log "---- 诊断信息结束 ----"
}

T_OUT="$(mktemp /tmp/openresty-test-ui.XXXXXX)"
T_T="$(mktemp /tmp/openresty-T-ui.XXXXXX)"
trap 'rm -f "${TMP:-}" "${T_OUT:-}" "${T_T:-}"' EXIT

install -m 0644 "$TMP" "$TARGET"

if ! openresty -t >"$T_OUT" 2>&1; then
    cat "$T_OUT" >&2
    rollback_and_die "openresty -t 失败（未 reload；原 nginx 未停止）"
fi
# 防止 --conf-dir 未被主配置 include：配置语法通过但实际不生效
if ! openresty -T >"$T_T" 2>&1; then
    cat "$T_T" >&2
    rollback_and_die "openresty -T 失败，无法确认配置是否被主配置 include（未 reload；原 nginx 未停止）"
fi
if ! grep -q 'monitoring-s3-ui-9091\.conf' "$T_T"; then
    rollback_and_die "配置未被 OpenResty 主配置 include（检查 nginx.conf 是否 include $CONF_DIR/*.conf；原 nginx 未停止）"
fi

# 3) 停止原 nginx 容器释放 9091（仅 stop，保留容器用于失败回滚）
if ! command -v docker >/dev/null 2>&1; then
    rollback_and_die "未检测到 docker：SERVER3 需要 Docker 来停止/清理旧 monitoring-nginx 容器（本脚本不会自动安装 Docker）。请先安装 Docker 后重试（原 nginx 未停止）"
fi
if [[ $SKIP_NGINX_STOP -eq 0 ]]; then
    if docker ps --format '{{.Names}}' | grep -qx 'monitoring-nginx'; then
        if ! docker stop monitoring-nginx; then
            rollback_and_die "停止旧 monitoring-nginx 容器失败（未 reload，原 nginx 仍在运行）"
        fi
        NGINX_STOPPED=1
        log "已停止原 monitoring-nginx 容器（保留用于失败回滚；备份见上）"
    fi
fi

# 4) 重载/启动 OpenResty（异步生效）：先等新端口真正监听并给出 HTTP 响应，再判断 401
if ! openresty_reload_now; then
    rollback_and_die "OpenResty 重载/启动失败（请检查 systemctl status $SERVICE_NAME 与 openresty -t 的输出）"
fi
RELOADED=1

wait_ui_ready() {
    local i code
    for i in $(seq 1 30); do
        code="$(curl --noproxy '*' -s -o /dev/null -m 2 -w '%{http_code}' "http://${SERVER3_IP}:${MONITOR_UI_PORT}/grafana/" || true)"
        if [[ -n "$code" && "$code" != "000" ]]; then
            return 0
        fi
        sleep 1
    done
    return 1
}

if ! wait_ui_ready; then
    print_ui_diagnostics
    rollback_and_die "OpenResty 重载/启动后等待 30 秒，${SERVER3_IP}:${MONITOR_UI_PORT} 仍无 HTTP 响应（端口未监听或 OpenResty 未加载新配置）"
fi

# 本地自检：无认证应 401（监听在 SERVER3_IP，不是 127.0.0.1）
code="$(curl --noproxy '*' -s -o /dev/null -m 5 -w '%{http_code}' "http://${SERVER3_IP}:${MONITOR_UI_PORT}/grafana/" || true)"
if [[ "$code" == "401" ]]; then
    log "自检通过：http://${SERVER3_IP}:${MONITOR_UI_PORT}/grafana/ 无认证返回 401"
else
    print_ui_diagnostics
    rollback_and_die "管理入口自检失败：http://${SERVER3_IP}:${MONITOR_UI_PORT}/grafana/ 返回 $code（预期 401）。若为 500，通常是 OpenResty worker 组读不到 htpasswd：请用 --ui-group <worker组> 重跑"
fi

# 5) 自检通过后才删除已停止的旧 nginx 容器（避免回滚时容器已被删无法拉起）
if [[ $NGINX_STOPPED -eq 1 ]]; then
    if docker rm monitoring-nginx; then
        log "已删除旧 monitoring-nginx 容器（备份见上）"
    else
        warn "旧 monitoring-nginx 容器删除失败，请手工执行：docker rm monitoring-nginx（不影响新入口，但请清理）"
    fi
fi
log "SERVER3 管理入口已由 OpenResty 接管：$SERVER3_IP:$MONITOR_UI_PORT"

if [[ $APPLY_UFW -eq 1 ]]; then
    ufw_allow_once "$SERVER1_IP" "$MONITOR_UI_PORT"
    ufw_allow_once "$SERVER2_IP" "$MONITOR_UI_PORT"
fi

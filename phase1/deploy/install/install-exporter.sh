#!/usr/bin/env bash
# =============================================================================
# 独立 Exporter 安装总入口（所有安装产物在 /opt/monitoring 下，按 node_exporter 模式）
# 用法：
#   sudo bash deploy/install/install-exporter.sh list
#   sudo bash deploy/install/install-exporter.sh install <组件> [--bin <离线二进制>]
#   sudo bash deploy/install/install-exporter.sh verify <组件>
#   sudo bash deploy/install/install-exporter.sh uninstall <组件>
# 全局选项：--root <dir> --dry-run --yes
# 组件独立维护：deploy/install/exporters/<组件>/{module.conf,install.sh,verify.sh,uninstall.sh,模板}
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_root_pre=""
for ((i=1;i<=$#;i++)); do a="${!i}"; if [[ "$a" == "--root" ]]; then j=$((i+1)); _root_pre="${!j:-}"; fi; done
[[ -n "$_root_pre" ]] && export P1_ROOT="$_root_pre"
source "$SCRIPT_DIR/../common/paths.sh"
source "$SCRIPT_DIR/../common/lib.sh"
source "$SCRIPT_DIR/../common/manifest.sh"
source "$SCRIPT_DIR/../common/evidence.sh"
P1_ACTION="exporter"; P1_ROLE="${P1_ROLE:-}"; P1_HOST_NAME="${P1_HOST_NAME:-$(hostname 2>/dev/null || true)}"
ACTION=""; MODULE=""; EXPORTER_OFFLINE_BIN=""; EXPORTER_BIN_SHA_EXPECTED=""
usage() { awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0"; exit 0; }
while [[ $# -gt 0 ]]; do
    case "$1" in
        --root) [[ $# -ge 2 && -n "$2" ]] || die "--root 缺少取值"; P1_ROOT="$2"; shift 2 ;;
        --dry-run) P1_DRY_RUN=1; export P1_DRY_RUN; shift ;;
        --yes|-y) P1_YES=1; export P1_YES; shift ;;
        --bin) [[ $# -ge 2 && -n "$2" ]] || die "--bin 缺少取值"; EXPORTER_OFFLINE_BIN="$2"; shift 2 ;;
        --bin-sha256) [[ $# -ge 2 && -n "$2" ]] || die "--bin-sha256 缺少取值"; EXPORTER_BIN_SHA_EXPECTED="$2"; shift 2 ;;
        -h|--help|help) usage ;;
        list|install|verify|uninstall)
            [[ -z "$ACTION" ]] || die "多余操作参数：$1（用法见 --help）"
            ACTION="$1"; shift ;;
        *)
            if [[ -n "$ACTION" && -z "$MODULE" ]]; then MODULE="$1"; shift
            else die "未知参数：$1（用法见 --help）"; fi ;;
    esac
done
P1_ROOT="$(normalize_root "${P1_ROOT:-}")" || die "--root 非法或危险：${P1_ROOT:-空}" "检查 --root 参数"
export P1_ROOT
source "$SCRIPT_DIR/../common/paths.sh"
source "$SCRIPT_DIR/../common/lib.sh"
source "$SCRIPT_DIR/../common/manifest.sh"
P1_ACTION="exporter-${ACTION:-help}"; export P1_ACTION
EXPORTERS_DIR="$SCRIPT_DIR/exporters"
MODULE_DIR=""
BK_EXPORTER=""
INSTALL_IN_PROGRESS=0

load_module() {
    [[ -n "$MODULE" ]] || die "缺少组件名（例：install redis）" "可用组件：bash $0 list"
    [[ "$MODULE" =~ ^[a-z][a-z0-9_-]{1,31}$ ]] || die "组件名非法：$MODULE" "仅允许小写字母/数字/_/-"
    MODULE_DIR="$EXPORTERS_DIR/$MODULE"
    [[ -f "$MODULE_DIR/module.conf" ]] || die "未找到 Exporter 模块：$MODULE" "ls $EXPORTERS_DIR" "可用组件：bash $0 list"
    # shellcheck disable=SC1091
    source "$MODULE_DIR/module.conf"
    [[ -f "$MODULE_DIR/install.sh" ]] || die "模块缺少 install.sh：$MODULE_DIR"
    # shellcheck disable=SC1091
    source "$MODULE_DIR/install.sh"
    [[ -f "$MODULE_DIR/verify.sh" ]] && source "$MODULE_DIR/verify.sh"
    [[ -f "$MODULE_DIR/uninstall.sh" ]] && source "$MODULE_DIR/uninstall.sh"
}

for cf in "$EXPORTERS_DIR"/common/*.sh; do [[ -f "$cf" ]] && source "$cf"; done

rollback_on_exit() {
    local rc=$?
    if [[ -n "${EXPORTER_TMP_DIR:-}" ]]; then rm -rf "$EXPORTER_TMP_DIR" 2>/dev/null || true; fi
    if [[ "${INSTALL_IN_PROGRESS:-0}" -eq 1 ]]; then
        INSTALL_IN_PROGRESS=0
        if exporter_rollback; then
            audit_log "exporter-install(${MODULE_ID:-$MODULE})" "failed-rolled-back" 1
        else
            audit_log "exporter-install(${MODULE_ID:-$MODULE})" "failed-rollback-incomplete" 1
        fi
    fi
    return $rc
}

cmd_list() {
    local mf
    say "可用 Exporter 模块（安装目录：$P1_ROOT/runtime；配置：$P1_ROOT/secrets；unit：$P1_ROOT/etc/systemd）："
    shopt -s nullglob
    local found=0
    for mf in "$EXPORTERS_DIR"/*/module.conf; do
        found=1
        (
            # shellcheck disable=SC1090
            source "$mf"
            st="未安装"
            [[ -x "$P1_RUNTIME/$EXPORTER_BIN" ]] && st="已安装"
            printf '  %-10s %-8s %-12s %s:%s  %s\n' "$MODULE_ID" "$EXPORTER_VERSION" "$EXPORTER_BIN" "$LISTEN_ADDR" "$LISTEN_PORT" "$st"
        )
    done
    shopt -u nullglob
    [[ $found -eq 1 ]] || die "未发现任何 Exporter 模块：$EXPORTERS_DIR" "ls $EXPORTERS_DIR"
}

cmd_install() {
    load_module
    [[ "$P1_DRY_RUN" == "1" ]] || need_root
    exporter_preflight
    p1_init_files
    if [[ "$P1_DRY_RUN" != "1" ]]; then
        if [[ -f "$P1_RUNTIME/$EXPORTER_BIN" ]] && command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
            local code skip=1
            code="$(curl --noproxy '*' -sS -m 5 -o /dev/null -w '%{http_code}' "http://${LISTEN_ADDR}:${LISTEN_PORT}/metrics" 2>/dev/null || echo 000)"
            [[ "$code" == "200" ]] || skip=0
            manifest_has "file|$P1_RUNTIME/$EXPORTER_BIN|" || skip=0
            manifest_has "file|$CONFIG_FILE|" || skip=0
            manifest_has "file|$P1_SYSTEMD_DIR/$SERVICE_NAME.service|" || skip=0
            manifest_has "systemd-unit|$SERVICE_NAME.service|" || skip=0
            if [[ -n "$EXPORTER_OFFLINE_BIN" && -f "$EXPORTER_OFFLINE_BIN" ]]; then
                [[ "$(sha256sum "$P1_RUNTIME/$EXPORTER_BIN" | awk '{print $1}')" == "$(sha256sum "$EXPORTER_OFFLINE_BIN" | awk '{print $1}')" ]] || skip=0
            fi
            if [[ $skip -eq 1 ]] && ( exporter_security_audit ) >/dev/null 2>&1 && ( module_verify_extra ) >/dev/null 2>&1; then
                ok "$EXPORTER_BIN 已安装且 manifest/安全审计/组件校验通过（跳过重复安装）"
                return 0
            fi
        fi
    fi
    module_prompts
    if [[ "$P1_DRY_RUN" == "1" ]]; then
        plan "安装 $EXPORTER_BIN 到 $P1_RUNTIME/$EXPORTER_BIN（固定版本+SHA256 或 --bin 离线文件）"
        plan "配置 $CONFIG_FILE（600，密码不落命令行/日志）"
        plan "系统用户/组 $SERVICE_USER:$SERVICE_GROUP（如不存在则创建并写 manifest）"
        plan "systemd unit $P1_SYSTEMD_DIR/$SERVICE_NAME.service + $P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service 符号链接"
        plan "只监听 ${LISTEN_ADDR}:${LISTEN_PORT}；自测 http://${LISTEN_ADDR}:${LISTEN_PORT}/metrics 200；失败自动回滚"
        return 0
    fi
    p1_lock
    exporter_backup_init
    INSTALL_IN_PROGRESS=1
    trap rollback_on_exit EXIT
    exporter_install_binary
    exporter_ensure_user_group
    module_write_config
    exporter_install_systemd
    module_verify_extra
    exporter_security_audit
    INSTALL_IN_PROGRESS=0
    audit_log "exporter-install($MODULE_ID)" "ok"
    evidence_add "exporter:installed" "id=$MODULE_ID version=$EXPORTER_VERSION sha=${EXPORTER_BIN_SHA:-unknown} source=$( [[ -n "$EXPORTER_OFFLINE_BIN" ]] && echo offline || echo download ) backup=$BK_EXPORTER" || true
    ok "Exporter 安装完成：$MODULE_ID（$EXPORTER_BIN，仅监听 ${LISTEN_ADDR}:${LISTEN_PORT}）"
    say "  下一步：bash monitoring-ctl.sh middleware-add 选择 Exporter 类，生成 9443 路由与 middleware 清单"
}

cmd_verify() {
    load_module
    need_root
    p1_init_files
    exporter_security_audit
    module_verify_extra
    audit_log "exporter-verify($MODULE_ID)" "ok"
    ok "Exporter 校验通过：$MODULE_ID"
}

uninstall_rollback_on_exit() {
    local rc=$?
    if [[ "${UNINSTALL_IN_PROGRESS:-0}" -eq 1 ]]; then
        UNINSTALL_IN_PROGRESS=0
        local unit="$P1_SYSTEMD_DIR/$SERVICE_NAME.service" symlink="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"
        if [[ -f "$BK_UNINSTALL/$EXPORTER_BIN" ]]; then install -m 0755 "$BK_UNINSTALL/$EXPORTER_BIN" "$P1_RUNTIME/$EXPORTER_BIN" 2>/dev/null || true; fi
        if [[ -f "$BK_UNINSTALL/config" ]]; then install -m 600 "$BK_UNINSTALL/config" "$CONFIG_FILE" 2>/dev/null || true; fi
        if [[ -f "$BK_UNINSTALL/unit.service" ]]; then install -m 644 "$BK_UNINSTALL/unit.service" "$unit" 2>/dev/null || true; fi
        if [[ -n "${UNINSTALL_SYMLINK_TARGET:-}" ]]; then mkdir -p "$P1_SYSTEMD_UNIT_DIR" 2>/dev/null || true; ln -sfn "$UNINSTALL_SYMLINK_TARGET" "$symlink" 2>/dev/null || true; fi
        if [[ -f "$BK_UNINSTALL/manifest.list" ]]; then cp -a "$BK_UNINSTALL/manifest.list" "$P1_MANIFEST" 2>/dev/null || true; fi
        if command -v systemctl >/dev/null 2>&1; then
            systemctl daemon-reload >/dev/null 2>&1 || true
            if [[ "${UNINSTALL_SERVICE_WAS_ACTIVE:-0}" -eq 1 && -f "$unit" ]]; then
                systemctl enable "$SERVICE_NAME" >/dev/null 2>&1 || true
                systemctl restart "$SERVICE_NAME" >/dev/null 2>&1 || true
            fi
        fi
        warn "卸载失败，已尝试从备份恢复（备份保留：$BK_UNINSTALL）"
        audit_log "exporter-uninstall($MODULE_ID)" "failed-rolled-back" 1
    fi
    return $rc
}

cmd_uninstall() {
    load_module
    [[ "$P1_DRY_RUN" == "1" ]] || need_root
    p1_init_files
    local unit="$P1_SYSTEMD_DIR/$SERVICE_NAME.service"
    local symlink="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"
    if [[ "$P1_DRY_RUN" == "1" ]]; then
        plan "仅当 manifest 登记 systemd-unit 时停止并禁用服务：$SERVICE_NAME"
        plan "仅删除 manifest 登记且属于本工具的产物：$P1_RUNTIME/$EXPORTER_BIN、$CONFIG_FILE、$unit、$symlink、user/group $SERVICE_USER:$SERVICE_GROUP"
        plan "不修改 Redis 等中间件配置/服务；先备份后删除；失败自动从备份恢复"
        return 0
    fi
    p1_lock
    mkdir -p "$P1_BACKUPS" || die "创建备份目录失败：$P1_BACKUPS" "ls -ld $P1_ROOT"
    local bku
    bku="$(mktemp -d "$P1_BACKUPS/exporter-uninstall-${MODULE_ID}-$(date +%Y%m%d-%H%M%S).XXXXXX")" || die "创建卸载备份目录失败" "ls -ld $P1_BACKUPS"
    BK_UNINSTALL="$bku"
    if [[ -f "$P1_RUNTIME/$EXPORTER_BIN" ]]; then cp -a "$P1_RUNTIME/$EXPORTER_BIN" "$bku/$EXPORTER_BIN" || die "卸载前备份二进制失败（未修改任何文件）：$P1_RUNTIME/$EXPORTER_BIN" "ls -ld $P1_BACKUPS; df -h $P1_ROOT"; fi
    if [[ -f "$CONFIG_FILE" ]]; then cp -a "$CONFIG_FILE" "$bku/config" || die "卸载前备份配置失败（未修改任何文件）：$CONFIG_FILE" "ls -ld $P1_BACKUPS; df -h $P1_ROOT"; fi
    if [[ -f "$unit" ]]; then cp -a "$unit" "$bku/unit.service" || die "卸载前备份 unit 失败（未修改任何文件）：$unit" "ls -ld $P1_BACKUPS; df -h $P1_ROOT"; fi
    if [[ -f "$P1_MANIFEST" ]]; then cp -a "$P1_MANIFEST" "$bku/manifest.list" || die "卸载前备份 manifest 失败（未修改任何文件）：$P1_MANIFEST" "ls -ld $P1_BACKUPS; df -h $P1_ROOT"; fi
    UNINSTALL_SYMLINK_TARGET=""
    [[ -L "$symlink" ]] && UNINSTALL_SYMLINK_TARGET="$(readlink "$symlink" 2>/dev/null || true)"
    UNINSTALL_SERVICE_WAS_ACTIVE=0
    if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then UNINSTALL_SERVICE_WAS_ACTIVE=1; fi
    local service_managed=0
    if manifest_has "systemd-unit|$SERVICE_NAME.service|"; then service_managed=1; fi
    UNINSTALL_IN_PROGRESS=1
    trap uninstall_rollback_on_exit EXIT
    if [[ $service_managed -eq 1 ]]; then
        if command -v systemctl >/dev/null 2>&1; then
            systemctl disable --now "$SERVICE_NAME" >/dev/null 2>&1 || die "停止/禁用受管服务失败：$SERVICE_NAME（未删除文件，备份：$bku）" "systemctl status $SERVICE_NAME --no-pager -l" "修复服务状态后重试"
        fi
    else
        skip "manifest 未登记 systemd-unit $SERVICE_NAME.service：不停用非本工具管理服务"
    fi
    remove_manifest_path() {
        local l="$1" p="$2"
        if manifest_has "$l"; then
            if [[ -e "$p" || -L "$p" ]]; then rm -f -- "$p" || die "删除失败：$p（备份：$bku）" "ls -ld $p"; fi
            manifest_remove "$l" || die "更新 manifest 失败：$l（备份：$bku）" "ls -l $P1_MANIFEST"
            say "  [删除] $p"
        else
            skip "manifest 未登记，跳过：$p"
        fi
    }
    remove_manifest_path "file|$P1_RUNTIME/$EXPORTER_BIN|" "$P1_RUNTIME/$EXPORTER_BIN"
    remove_manifest_path "file|$CONFIG_FILE|" "$CONFIG_FILE"
    remove_manifest_path "file|$unit|" "$unit"
    if manifest_has "symlink|$symlink|$unit"; then
        if [[ -L "$symlink" || -e "$symlink" ]]; then rm -f -- "$symlink" || die "删除符号链接失败：$symlink（备份：$bku）" "ls -ld $symlink"; fi
        manifest_remove "symlink|$symlink|$unit" || die "更新 manifest 失败（备份：$bku）"
        say "  [删除] $symlink"
    fi
    if [[ $service_managed -eq 1 ]]; then
        manifest_remove "systemd-unit|$SERVICE_NAME.service|" || die "更新 manifest 失败（备份：$bku）"
    fi
    if command -v systemctl >/dev/null 2>&1; then
        systemctl daemon-reload >/dev/null 2>&1 || die "systemctl daemon-reload 失败（备份：$bku）" "systemctl daemon-reload"
    fi
    if manifest_has "user|$SERVICE_USER|"; then
        if id "$SERVICE_USER" >/dev/null 2>&1; then
            if userdel "$SERVICE_USER" >/dev/null 2>&1; then manifest_remove "user|$SERVICE_USER|" || true; else warn "userdel $SERVICE_USER 失败，保留 manifest 记录"; fi
        else
            manifest_remove "user|$SERVICE_USER|" || true
        fi
    fi
    if manifest_has "group|$SERVICE_GROUP|"; then
        if getent group "$SERVICE_GROUP" >/dev/null 2>&1; then
            if groupdel "$SERVICE_GROUP" >/dev/null 2>&1; then manifest_remove "group|$SERVICE_GROUP|" || true; else warn "groupdel $SERVICE_GROUP 失败，保留 manifest 记录"; fi
        else
            manifest_remove "group|$SERVICE_GROUP|" || true
        fi
    fi
    rmdir "$P1_SECRETS" 2>/dev/null || true   # 仅在空目录时删除；不影响既有 htpasswd 等
    module_uninstall_extra || true
    UNINSTALL_IN_PROGRESS=0
    trap - EXIT
    audit_log "exporter-uninstall($MODULE_ID)" "ok"
    ok "Exporter 已卸载：$MODULE_ID（备份：$bku；未修改中间件配置/服务）"
}

case "$ACTION" in
    list) cmd_list ;;
    install) cmd_install ;;
    verify) cmd_verify ;;
    uninstall) cmd_uninstall ;;
    "") usage ;;
    *) die "未知操作：$ACTION（可用：list|install|verify|uninstall）" ;;
esac

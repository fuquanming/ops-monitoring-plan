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
SOURCE_FILE="${BASH_SOURCE[0]}"
while [[ -h "$SOURCE_FILE" ]]; do
    SOURCE_DIR="$(cd -P "$(dirname "$SOURCE_FILE")" && pwd)"
    SOURCE_FILE="$(readlink "$SOURCE_FILE")"
    [[ "$SOURCE_FILE" == /* ]] || SOURCE_FILE="$SOURCE_DIR/$SOURCE_FILE"
done
SCRIPT_DIR="$(cd -P "$(dirname "$SOURCE_FILE")" && pwd)"
PHASE2_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
COMMON_DIR="$PHASE2_ROOT/lib"
[[ -d "$COMMON_DIR" ]] || { printf '[失败] 公共库目录不存在：%s\\n' "$COMMON_DIR" >&2; exit 1; }
for _lib in paths.sh lib.sh manifest.sh evidence.sh; do
    [[ -f "$COMMON_DIR/$_lib" ]] || { printf '[失败] 缺少公共库：%s\\n' "$COMMON_DIR/$_lib" >&2; exit 1; }
done
_root_pre=""
for ((i=1;i<=$#;i++)); do a="${!i}"; if [[ "$a" == "--root" ]]; then j=$((i+1)); _root_pre="${!j:-}"; fi; done
[[ -n "$_root_pre" ]] && export P1_ROOT="$_root_pre"
_P1_SYSTEMD_UNIT_DIR_OVERRIDE="${P1_SYSTEMD_UNIT_DIR:-}"
_P1_TMP_DIR_OVERRIDE="${P1_TMP_DIR:-}"
source "$COMMON_DIR/paths.sh"
source "$COMMON_DIR/lib.sh"
source "$COMMON_DIR/manifest.sh"
source "$COMMON_DIR/evidence.sh"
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
source "$COMMON_DIR/paths.sh"
source "$COMMON_DIR/lib.sh"
source "$COMMON_DIR/manifest.sh"
P1_SYSTEMD_UNIT_DIR="${_P1_SYSTEMD_UNIT_DIR_OVERRIDE:-/etc/systemd/system}"
P1_TMP_DIR="${_P1_TMP_DIR_OVERRIDE:-/tmp}"
has_control_chars() {
    LC_ALL=C grep -q '[[:cntrl:]]' <<< "$1"
}
validate_override_dir() {
    local name="$1" value="$2"
    [[ "$value" == /* && "$value" != "/" && "$value" != *".."* && "$value" != *"//"* ]] || die "$name 路径非法：$value"
    has_control_chars "$value" && die "$name 路径含控制字符：$value"
    [[ -d "$value" && ! -L "$value" ]] || die "$name 必须是已存在的真实目录：$value"
    [[ "$(realpath -e "$value" 2>/dev/null)" == "$value" ]] || die "$name 必须为规范化路径：$value"
    [[ "$name" != "P1_TMP_DIR" || -w "$value" ]] || die "P1_TMP_DIR 不可写：$value"
}
if [[ "$ACTION" == install || "$ACTION" == verify || "$ACTION" == uninstall ]]; then
    validate_override_dir P1_SYSTEMD_UNIT_DIR "$P1_SYSTEMD_UNIT_DIR"
    validate_override_dir P1_TMP_DIR "$P1_TMP_DIR"
    if [[ "$P1_ROOT" == "/opt/monitoring" ]]; then
        [[ "$P1_SYSTEMD_UNIT_DIR" == "/etc/systemd/system" && "$P1_TMP_DIR" == "/tmp" ]] || die "生产默认根目录必须使用默认 systemd/tmp 路径；自定义覆盖仅允许 fixture 演练"
    else
        [[ "$P1_SYSTEMD_UNIT_DIR" == "$P1_ROOT/"* && "$P1_TMP_DIR" == "$P1_ROOT/"* ]] || die "非默认 --root 演练必须将 P1_SYSTEMD_UNIT_DIR/P1_TMP_DIR 同时隔离在 P1_ROOT 内"
    fi
fi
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
    [[ -f "$MODULE_DIR/install.sh" ]] || die "模块缺少必需文件 install.sh：$MODULE_DIR"
    [[ -f "$MODULE_DIR/verify.sh" ]] || die "模块缺少必需文件 verify.sh：$MODULE_DIR"
    # module.conf 是随包受信代码；模块顶层仅允许变量/函数定义。
    source "$MODULE_DIR/module.conf"
    source "$MODULE_DIR/install.sh"
    source "$MODULE_DIR/verify.sh"
    [[ ! -f "$MODULE_DIR/uninstall.sh" ]] || source "$MODULE_DIR/uninstall.sh"
    local fn
    for fn in module_prompts module_write_config module_render_config module_render_unit module_verify_extra; do
        declare -F "$fn" >/dev/null 2>&1 || die "模块 $MODULE 缺少必需函数：$fn"
    done
    [[ "${MODULE_ID:-}" == "$MODULE" ]] || die "MODULE_ID 必须与目录名一致：$MODULE"
    [[ -n "${EXPORTER_VERSION:-}" ]] || die "模块缺少 EXPORTER_VERSION"
    [[ "${EXPORTER_BIN:-}" =~ ^[A-Za-z0-9._-]+$ && "$EXPORTER_BIN" != *".."* ]] || die "EXPORTER_BIN 必须是安全 basename：${EXPORTER_BIN:-空}"
    [[ "${LISTEN_ADDR:-}" == "127.0.0.1" ]] || die "Exporter 仅允许监听 127.0.0.1：${LISTEN_ADDR:-空}"
    validate_port "${LISTEN_PORT:-}" || die "LISTEN_PORT 非法：${LISTEN_PORT:-空}"
    [[ "${SERVICE_NAME:-}" =~ ^[A-Za-z0-9_.@-]+$ ]] || die "SERVICE_NAME 非法：${SERVICE_NAME:-空}"
    [[ "${SERVICE_USER:-}" =~ ^[a-z_][a-z0-9_-]*[$]?$ ]] || die "SERVICE_USER 非法：${SERVICE_USER:-空}"
    [[ "${SERVICE_GROUP:-}" =~ ^[a-z_][a-z0-9_-]*[$]?$ ]] || die "SERVICE_GROUP 非法：${SERVICE_GROUP:-空}"
    [[ "${CONFIG_FILE:-}" == "$P1_ROOT/"* ]] || die "CONFIG_FILE 必须位于 P1_ROOT 内：${CONFIG_FILE:-空}"
    [[ "${UNIT_TEMPLATE:-}" != */* && -f "$MODULE_DIR/$UNIT_TEMPLATE" ]] || die "UNIT_TEMPLATE 必须指向模块目录内现存模板"
    [[ "${ENV_TEMPLATE:-}" != */* && -f "$MODULE_DIR/$ENV_TEMPLATE" ]] || die "ENV_TEMPLATE 必须指向模块目录内现存模板"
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
            trap - EXIT
            exit 3
        fi
    fi
    return "$rc"
}

uninstall_rollback() {
    local errs="" unit="$P1_SYSTEMD_DIR/$SERVICE_NAME.service" symlink="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"
    [[ -f "$BK_UNINSTALL/$EXPORTER_BIN" ]] && install -m 0755 "$BK_UNINSTALL/$EXPORTER_BIN" "$P1_RUNTIME/$EXPORTER_BIN" 2>/dev/null || {
        [[ ! -f "$BK_UNINSTALL/$EXPORTER_BIN" ]] || errs="$errs restore-bin"
    }
    [[ -f "$BK_UNINSTALL/config" ]] && install -m 600 "$BK_UNINSTALL/config" "$CONFIG_FILE" 2>/dev/null || {
        [[ ! -f "$BK_UNINSTALL/config" ]] || errs="$errs restore-config"
    }
    [[ -f "$BK_UNINSTALL/unit.service" ]] && install -m 644 "$BK_UNINSTALL/unit.service" "$unit" 2>/dev/null || {
        [[ ! -f "$BK_UNINSTALL/unit.service" ]] || errs="$errs restore-unit"
    }
    if [[ -n "${UNINSTALL_SYMLINK_TARGET:-}" ]]; then
        mkdir -p "$P1_SYSTEMD_UNIT_DIR" 2>/dev/null || errs="$errs anchor-dir"
        ln -sfn "$UNINSTALL_SYMLINK_TARGET" "$symlink" 2>/dev/null || errs="$errs restore-symlink"
    fi
    if [[ -f "$BK_UNINSTALL/manifest.list" ]]; then
        cp -a "$BK_UNINSTALL/manifest.list" "$P1_MANIFEST" 2>/dev/null || errs="$errs restore-manifest"
    fi
    if command -v systemctl >/dev/null 2>&1; then
        systemctl daemon-reload >/dev/null 2>&1 || errs="$errs daemon-reload"
        # E03：卸载回滚只恢复 active，不记录/恢复 enabled。
        if [[ "${UNINSTALL_SERVICE_WAS_ACTIVE:-0}" -eq 1 && -f "$unit" ]]; then
            systemctl enable "$SERVICE_NAME" >/dev/null 2>&1 || errs="$errs enable-old"
            systemctl restart "$SERVICE_NAME" >/dev/null 2>&1 || errs="$errs restart-old"
            systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null || errs="$errs old-service-not-active"
        fi
    fi
    if [[ -n "$errs" ]]; then
        warn "卸载回滚不完整：${errs}；备份保留：$BK_UNINSTALL"
        return 1
    fi
    warn "卸载失败，已从备份恢复（备份保留：$BK_UNINSTALL）"
    return 0
}

uninstall_rollback_on_exit() {
    local rc=$?
    if [[ "${UNINSTALL_IN_PROGRESS:-0}" -eq 1 ]]; then
        UNINSTALL_IN_PROGRESS=0
        if uninstall_rollback; then
            audit_log "exporter-uninstall($MODULE_ID)" "failed-rolled-back" 1
        else
            audit_log "exporter-uninstall($MODULE_ID)" "failed-rollback-incomplete" 1
            trap - EXIT
            exit 3
        fi
    fi
    return "$rc"
}

handle_signal() {
    local sig="$1"
    SIGNAL_RECEIVED="$sig"
    if [[ "${INSTALL_IN_PROGRESS:-0}" -eq 1 ]]; then
        INSTALL_IN_PROGRESS=0
        if exporter_rollback; then
            [[ -z "${EXPORTER_TMP_DIR:-}" ]] || rm -rf "$EXPORTER_TMP_DIR" 2>/dev/null || true
            EXPORTER_TMP_DIR=""
            audit_log "exporter-install(${MODULE_ID:-$MODULE})" "failed-rolled-back(signal=$sig)" 1
            trap - EXIT
            exit 1
        else
            [[ -z "${EXPORTER_TMP_DIR:-}" ]] || rm -rf "$EXPORTER_TMP_DIR" 2>/dev/null || true
            EXPORTER_TMP_DIR=""
            audit_log "exporter-install(${MODULE_ID:-$MODULE})" "failed-rollback-incomplete(signal=$sig)" 1
            trap - EXIT
            exit 3
        fi
    elif [[ "${UNINSTALL_IN_PROGRESS:-0}" -eq 1 ]]; then
        UNINSTALL_IN_PROGRESS=0
        if uninstall_rollback; then
            audit_log "exporter-uninstall(${MODULE_ID:-$MODULE})" "failed-rolled-back(signal=$sig)" 1
            trap - EXIT
            exit 1
        else
            audit_log "exporter-uninstall(${MODULE_ID:-$MODULE})" "failed-rollback-incomplete(signal=$sig)" 1
            trap - EXIT
            exit 3
        fi
    fi
    audit_log "exporter-${ACTION:-unknown}" "interrupted(signal=$sig)" 1
    trap - EXIT
    exit 1
}
trap 'handle_signal HUP' HUP
trap 'handle_signal INT' INT
trap 'handle_signal TERM' TERM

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
    trap - EXIT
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


# 卸载前校验全局混合 Manifest。此函数只验证，不删除任何记录。
manifest_validate_for_exporter_uninstall() {
    local mf="$P1_MANIFEST" root_real line type path extra rest pipes
    local uid_mode root_count=0 parent_real path_real expected_unit expected_anchor mf_parent_real
    local mfconf allowed=0 v
    declare -A seen=()
    [[ -f "$mf" && ! -L "$mf" ]] || die "Manifest 必须是普通文件且不能是符号链接：$mf"
    uid_mode="$(stat -c '%u:%a' "$mf" 2>/dev/null || true)"
    [[ "$uid_mode" == "0:600" ]] || die "Manifest 属主/权限不符合要求（期望 uid=0 mode=600，实际 ${uid_mode:-unknown}）：$mf"
    [[ -d "$P1_ROOT" && ! -L "$P1_ROOT" ]] || die "安装根目录不存在或为符号链接：$P1_ROOT"
    root_real="$(realpath -e "$P1_ROOT" 2>/dev/null)" || die "无法解析安装根目录：$P1_ROOT"
    [[ "$root_real" == "$P1_ROOT" ]] || die "安装根目录不是规范化路径：$P1_ROOT（realpath=$root_real）"
    mf_parent_real="$(realpath -e "$(dirname "$mf")" 2>/dev/null)" || die "无法解析 Manifest 所在目录：$(dirname "$mf")"
    [[ "$mf_parent_real" == "$root_real/"* ]] || die "Manifest 所在目录越出安装根目录：$mf"
    expected_unit="$P1_SYSTEMD_DIR/$SERVICE_NAME.service"
    expected_anchor="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"

    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" ]] && continue
        [[ "$line" != *[$'\001'-$'\037'$'\177']* ]] || die "Manifest 含控制字符：$line"
        rest="${line//[^|]/}"
        [[ ${#rest} -eq 2 ]] || die "Manifest 行必须恰好包含两个 |：$line"
        IFS='|' read -r type path extra <<< "$line"
        [[ -n "$type" && -n "$path" ]] || die "Manifest 类型/路径不能为空：$line"
        [[ -z "${seen[$line]+x}" ]] || die "Manifest 存在重复记录：$line"
        seen["$line"]=1

        case "$type" in
            file)
                [[ -z "$extra" && "$path" == /* && "$path" != *".."* && "$path" != *"//"* && "$path" != *"/./"* ]] || die "Manifest file 字段非法：$line"
                [[ "$path" == "$P1_ROOT/"* ]] || die "Manifest file 路径必须严格位于安装根目录下：$path"
                path_real="$(realpath -m "$path" 2>/dev/null)" || die "无法解析 Manifest file 路径：$path"
                [[ "$path_real" == "$path" ]] || die "Manifest file 路径未规范化或经过符号链接：$path"
                parent_real="$(realpath -m "$(dirname "$path")" 2>/dev/null)" || die "无法解析 Manifest file 父目录：$path"
                [[ "$parent_real" == "$root_real" || "$parent_real" == "$root_real/"* ]] || die "Manifest file 父目录越界：$path"
                if [[ -e "$path" || -L "$path" ]]; then
                    [[ -f "$path" && ! -L "$path" ]] || die "Manifest file 目标不是普通文件：$path"
                fi
                ;;
            dir)
                [[ -z "$extra" && "$path" == /* && "$path" != *".."* && "$path" != *"//"* && "$path" != *"/./"* ]] || die "Manifest dir 字段非法：$line"
                if [[ "$path" == "$P1_ROOT" ]]; then
                    ((root_count+=1))
                    [[ -d "$P1_ROOT" && ! -L "$P1_ROOT" && "$(realpath -e "$P1_ROOT" 2>/dev/null)" == "$root_real" ]] || die "Manifest 根目录记录不是真实规范目录：$path"
                else
                    [[ "$path" == "$P1_ROOT/"* ]] || die "Manifest dir 路径越界：$path"
                    path_real="$(realpath -m "$path" 2>/dev/null)" || die "无法解析 Manifest dir 路径：$path"
                    [[ "$path_real" == "$path" ]] || die "Manifest dir 路径未规范化或经过符号链接：$path"
                    parent_real="$(realpath -m "$(dirname "$path")" 2>/dev/null)" || die "无法解析 Manifest dir 父目录：$path"
                    [[ "$parent_real" == "$root_real" || "$parent_real" == "$root_real/"* ]] || die "Manifest dir 父目录越界：$path"
                    if [[ -e "$path" || -L "$path" ]]; then
                        [[ -d "$path" && ! -L "$path" ]] || die "Manifest 子目录不是普通目录：$path"
                        path_real="$(realpath -e "$path" 2>/dev/null)" || die "无法解析 Manifest 子目录：$path"
                        [[ "$path_real" == "$root_real/"* ]] || die "Manifest 子目录 realpath 越界：$path"
                    fi
                fi
                ;;
            symlink)
                [[ "$path" == /* && "$path" != *".."* && "$path" != *"//"* && "$path" != *"/./"* ]] || die "Manifest symlink 链接路径非法：$line"
                [[ "$extra" == "$P1_ROOT" || "$extra" == "$P1_ROOT/"* ]] || die "Manifest symlink 目标不在安装根目录内：$line"
                [[ "$extra" != *".."* && "$extra" != *"//"* && "$extra" != *"/./"* ]] || die "Manifest symlink 目标非法：$line"
                [[ "$(realpath -m "$extra" 2>/dev/null)" == "$extra" ]] || die "Manifest symlink 目标未规范化：$line"
                [[ "$(realpath -m "$(dirname "$path")" 2>/dev/null)/$(basename "$path")" == "$path" ]] || die "Manifest symlink 链接路径未规范化：$line"
                if [[ -e "$path" || -L "$path" ]]; then
                    [[ -L "$path" ]] || die "Manifest symlink 锚点不是符号链接：$path"
                    [[ "$(readlink "$path" 2>/dev/null || true)" == "$extra" ]] || die "Manifest symlink 实际目标与记录不一致：$path"
                fi
                ;;
            systemd-unit)
                [[ -z "$extra" && "$path" =~ ^[A-Za-z0-9_.@-]+\.service$ ]] || die "Manifest systemd-unit 名称非法：$line"
                allowed=0
                case "$path" in node_exporter.service|monitoring-nat-exclude.service) allowed=1 ;; esac
                for mfconf in "$EXPORTERS_DIR"/*/module.conf; do
                    [[ -f "$mfconf" ]] || continue
                    v="$(awk -F= '/^SERVICE_NAME=/{gsub(/[\" ]/,"",$2); print $2; exit}' "$mfconf")"
                    [[ -n "$v" && "$path" == "$v.service" ]] && allowed=1
                done
                [[ $allowed -eq 1 ]] || die "Manifest systemd-unit 不在内置白名单：$path"
                ;;
            user|group)
                [[ -z "$extra" && "$path" =~ ^[a-z_][a-z0-9_-]*[$]?$ ]] || die "Manifest $type 名称非法：$line"
                allowed=0
                [[ "$path" == node_exporter ]] && allowed=1
                for mfconf in "$EXPORTERS_DIR"/*/module.conf; do
                    [[ -f "$mfconf" ]] || continue
                    if [[ "$type" == user ]]; then
                        v="$(awk -F= '/^SERVICE_USER=/{gsub(/[\" ]/,"",$2); print $2; exit}' "$mfconf")"
                    else
                        v="$(awk -F= '/^SERVICE_GROUP=/{gsub(/[\" ]/,"",$2); print $2; exit}' "$mfconf")"
                    fi
                    [[ -n "$v" && "$path" == "$v" ]] && allowed=1
                done
                [[ $allowed -eq 1 ]] || die "Manifest $type 不在内置白名单：$path"
                ;;
            ufw)
                [[ -z "$extra" && "$path" =~ ^allow\ from\ [^[:space:]]+\ to\ any\ port\ [0-9]{1,5}\ proto\ tcp$ ]] || die "Manifest ufw 规则格式非法：$line"
                ;;
            iptables)
                [[ -z "$extra" && "$path" =~ ^nat\ POSTROUTING\ .+\ -j\ ACCEPT$ ]] || die "Manifest iptables 规则格式非法：$line"
                ;;
            docker-image)
                [[ -z "$extra" && "$path" =~ ^[A-Za-z0-9._/@:-]+$ ]] || die "Manifest docker-image 字段非法：$line"
                ;;
            docker-network)
                [[ ( "$extra" == created || -z "$extra" ) && "$path" =~ ^[A-Za-z0-9_.-]+$ ]] || die "Manifest docker-network 字段非法：$line"
                ;;
            cron)
                [[ -z "$extra" && "$path" =~ ^[A-Za-z0-9_.-]+$ ]] || die "Manifest cron 字段非法：$line"
                ;;
            *)
                die "Manifest 存在未知类型或损坏记录：$line"
                ;;
        esac
    done < "$mf"
    [[ $root_count -eq 1 ]] || die "Manifest 必须且仅能包含一条 dir|$P1_ROOT| 根目录记录（实际 $root_count）"
    # 本模块锚点必须精确匹配；其他模块 symlink 仅验证后忽略。
    if manifest_has "symlink|$expected_anchor|$expected_unit"; then
        if [[ -e "$expected_anchor" || -L "$expected_anchor" ]]; then
            [[ -L "$expected_anchor" && "$(readlink "$expected_anchor" 2>/dev/null || true)" == "$expected_unit" ]] || die "本模块 systemd 锚点与 Manifest 不一致：$expected_anchor"
        fi
    fi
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
    manifest_validate_for_exporter_uninstall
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
    if declare -F module_uninstall_extra >/dev/null 2>&1; then module_uninstall_extra || true; fi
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

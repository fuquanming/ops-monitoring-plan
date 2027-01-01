#!/usr/bin/env bash
# =============================================================================
# 监控平台（phase2/）：Exporter Framework 能力模块入口
# 所有安装产物在 /opt/monitoring 下（或 --root 指定根）；纯 Bash + 系统工具。
#
# 用法：
#   sudo bash deploy/platform-ctl.sh exporter list
#   sudo bash deploy/platform-ctl.sh exporter install <组件> [--auto|--online|--offline] [--bin <离线二进制>] [--bin-sha256 <sha256>]
#   sudo bash deploy/platform-ctl.sh exporter verify <组件>
#   sudo bash deploy/platform-ctl.sh exporter uninstall <组件>
# 兼容入口：
#   sudo bash deploy/install-exporter.sh install <组件> ...
#
# 全局选项：--root <dir> --dry-run --yes|-y
# 安装模式（仅 install）：
#   --auto（默认）：探测下载源；可达走在线+SHA256，不可达提示离线 --bin
#   --online      ：必须在线，探测/下载失败直接退出
#   --offline     ：不联网，必须 --offline --bin <路径>
#   --bin <路径>  ：默认离线优先，不进行外网探测
#   --offline-dir ：预留接口（第一版未实现，使用 --offline --bin）
# =============================================================================
set -euo pipefail

# ---------- 1. 定位平台目录（按脚本自身物理路径，不依赖当前工作目录） ----------
SOURCE_FILE="${BASH_SOURCE[0]}"
while [[ -h "$SOURCE_FILE" ]]; do
    SOURCE_DIR="$(cd -P "$(dirname "$SOURCE_FILE")" && pwd)"
    SOURCE_FILE="$(readlink "$SOURCE_FILE")"
    [[ "$SOURCE_FILE" == /* ]] || SOURCE_FILE="$SOURCE_DIR/$SOURCE_FILE"
done
SCRIPT_DIR="$(cd -P "$(dirname "$SOURCE_FILE")" && pwd)"
PLATFORM_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
COMMON_DIR="$PLATFORM_ROOT/lib"
ADAPTER_DIR="$PLATFORM_ROOT/adapters/linux-systemd-openresty"

[[ -d "$COMMON_DIR" ]] || { printf '[失败] 公共库目录不存在：%s\n' "$COMMON_DIR" >&2; exit 1; }
for _lib in paths.sh lib.sh manifest.sh evidence.sh registry.sh allowlist.sh resources.sh; do
    [[ -f "$COMMON_DIR/$_lib" ]] || { printf '[失败] 缺少公共库：%s\n' "$COMMON_DIR/$_lib" >&2; exit 1; }
done
for _adapter in network.sh systemd.sh identity.sh filesystem.sh path.sh openresty.sh archive.sh; do
    [[ -f "$ADAPTER_DIR/$_adapter" ]] || { printf '[失败] 缺少适配脚本：%s\n' "$ADAPTER_DIR/$_adapter" >&2; exit 1; }
done

# 先读取 --root，供 paths.sh 生成路径；环境变量覆盖在读取后校验
_root_pre=""
for ((i=1;i<=$#;i++)); do
    a="${!i}"
    if [[ "$a" == "--root" ]]; then j=$((i+1)); _root_pre="${!j:-}"; fi
done
[[ -n "$_root_pre" ]] && export P1_ROOT="$_root_pre"
_P1_SYSTEMD_UNIT_DIR_OVERRIDE="${P1_SYSTEMD_UNIT_DIR:-}"
_P1_TMP_DIR_OVERRIDE="${P1_TMP_DIR:-}"

# ---------- 2. 加载平台核心与 Linux 适配层 ----------
source "$COMMON_DIR/paths.sh"
source "$COMMON_DIR/lib.sh"
source "$COMMON_DIR/manifest.sh"
source "$COMMON_DIR/evidence.sh"
source "$ADAPTER_DIR/network.sh"
source "$ADAPTER_DIR/systemd.sh"
source "$ADAPTER_DIR/identity.sh"
source "$ADAPTER_DIR/filesystem.sh"
source "$ADAPTER_DIR/path.sh"
source "$ADAPTER_DIR/openresty.sh"
source "$ADAPTER_DIR/archive.sh"

# 注册表/白名单/资源声明三个库只定义函数，装配时不加载注册表：
# 帮助与参数错误路径（validate_* / --help）必须不依赖 registry/modules.conf 是否存在。
source "$COMMON_DIR/registry.sh"
source "$COMMON_DIR/allowlist.sh"
source "$COMMON_DIR/resources.sh"

P1_ACTION="exporter"
P1_ROLE="${P1_ROLE:-}"
P1_HOST_NAME="${P1_HOST_NAME:-$(hostname 2>/dev/null || true)}"

ACTION=""
MODULE=""
EXPORTER_OFFLINE_BIN=""
EXPORTER_BIN_SHA_EXPECTED=""
OFFLINE_DIR_OPT=""
MODE_ONLINE=0
MODE_OFFLINE=0
INSTALL_MODE=""
# EXPORTERS_DIR 只用于加载框架公共代码（common/*.sh）：模块发现一律走注册表，
# 不再沿目录枚举 exporters/<组件>/module.conf（否则等于第二份模块名单，§11 冻结 B）。
EXPORTERS_DIR="$SCRIPT_DIR/exporters"
MODULE_DIR=""
BK_EXPORTER=""
BK_UNINSTALL=""
INSTALL_IN_PROGRESS=0
UNINSTALL_IN_PROGRESS=0

usage() {
    awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0"
    exit 0
}

# ---------- 3. 参数解析 ----------
while [[ $# -gt 0 ]]; do
    case "$1" in
        --root) [[ $# -ge 2 && -n "$2" ]] || die "--root 缺少取值"; P1_ROOT="$2"; shift 2 ;;
        --dry-run) P1_DRY_RUN=1; export P1_DRY_RUN; shift ;;
        --yes|-y) P1_YES=1; export P1_YES; shift ;;
        --auto) MODE_ONLINE=0; MODE_OFFLINE=0; shift ;;
        --online) MODE_ONLINE=1; shift ;;
        --offline) MODE_OFFLINE=1; shift ;;
        --offline-dir) [[ $# -ge 2 && -n "$2" ]] || die "--offline-dir 缺少取值"; OFFLINE_DIR_OPT="$2"; shift 2 ;;
        --bin) [[ $# -ge 2 && -n "$2" ]] || die "--bin 缺少取值"; EXPORTER_OFFLINE_BIN="$2"; shift 2 ;;
        --bin-sha256) [[ $# -ge 2 && -n "$2" ]] || die "--bin-sha256 缺少取值"; EXPORTER_BIN_SHA_EXPECTED="$2"; shift 2 ;;
        -h|--help|help) usage ;;
        list|install|verify|uninstall)
            [[ -z "$ACTION" ]] || die "多余操作参数：$1（用法见 --help）"
            ACTION="$1"; shift ;;
        *)
            if [[ -n "$ACTION" && -z "$MODULE" ]]; then
                MODULE="$1"; shift
            else
                die "未知参数：$1（用法见 --help）"
            fi
            ;;
    esac
done

[[ $MODE_ONLINE -eq 1 && $MODE_OFFLINE -eq 1 ]] && die "--online 与 --offline 不能同时使用" "每次只选一种安装模式"
[[ -n "$OFFLINE_DIR_OPT" ]] && die "--offline-dir 为预留接口，第一版未实现；请使用 --offline --bin <离线二进制>" "检查参数"

# E05：--bin-sha256 必须是 64 位十六进制，且在任何写入/探测之前校验（--dry-run 同样校验）。
# 为什么要归一化成小写：sha256sum 输出小写，artifact.sh 用字符串相等比较，
# 大写输入必然不相等，且报错只写「校验失败」，很难看出是大小写问题。
if [[ -n "${EXPORTER_BIN_SHA_EXPECTED:-}" ]]; then
    [[ "$EXPORTER_BIN_SHA_EXPECTED" =~ ^[0-9a-fA-F]{64}$ ]] \
        || die "--bin-sha256 必须是 64 位十六进制 SHA256：$EXPORTER_BIN_SHA_EXPECTED" "sha256sum <离线二进制>"
    EXPORTER_BIN_SHA_EXPECTED="$(printf '%s' "$EXPORTER_BIN_SHA_EXPECTED" | tr 'A-F' 'a-f')"
fi

P1_ROOT="$(normalize_root "${P1_ROOT:-}")" || die "--root 非法或危险：${P1_ROOT:-空}" "检查 --root 参数"
export P1_ROOT
source "$COMMON_DIR/paths.sh"
source "$COMMON_DIR/lib.sh"
source "$COMMON_DIR/manifest.sh"

P1_SYSTEMD_UNIT_DIR="${_P1_SYSTEMD_UNIT_DIR_OVERRIDE:-/etc/systemd/system}"
P1_TMP_DIR="${_P1_TMP_DIR_OVERRIDE:-/tmp}"

# ---------- 4. 路径隔离校验（--root 不是安全沙箱） ----------
has_control_chars() {
    [[ "$1" == *$'\n'* || "$1" == *$'\r'* ]] && return 0
    LC_ALL=C grep -q '[[:cntrl:]]' <<< "$1"
}

validate_override_dir() {
    local name="$1" value="$2"
    [[ "$value" == /* && "$value" != "/" && "$value" != *".."* && "$value" != *"//"* ]] || die "$name 路径非法：$value"
    has_control_chars "$value" && die "$name 路径含控制字符：$value"
    [[ -d "$value" && ! -L "$value" ]] || die "$name 必须是已存在的真实目录：$value"
    [[ "$(linux_path_realpath_existing "$value" 2>/dev/null)" == "$value" ]] || die "$name 必须为规范化路径：$value"
    [[ "$name" != "P1_TMP_DIR" || -w "$value" ]] || die "P1_TMP_DIR 不可写：$value"
}

if [[ "$ACTION" == install || "$ACTION" == verify || "$ACTION" == uninstall ]]; then
    validate_override_dir P1_SYSTEMD_UNIT_DIR "$P1_SYSTEMD_UNIT_DIR"
    validate_override_dir P1_TMP_DIR "$P1_TMP_DIR"
    if [[ "$P1_ROOT" == "/opt/monitoring" ]]; then
        [[ "$P1_SYSTEMD_UNIT_DIR" == "/etc/systemd/system" && "$P1_TMP_DIR" == "/tmp" ]] || \
            die "生产默认根目录必须使用默认 systemd/tmp 路径；自定义覆盖仅允许 fixture 演练"
    else
        [[ "$P1_SYSTEMD_UNIT_DIR" == "$P1_ROOT/"* && "$P1_TMP_DIR" == "$P1_ROOT/"* ]] || \
            die "非默认 --root 演练必须将 P1_SYSTEMD_UNIT_DIR/P1_TMP_DIR 同时隔离在 P1_ROOT 内"
    fi
fi

P1_ACTION="exporter-${ACTION:-help}"
export P1_ACTION

# ---------- 5. 模块加载与校验（fail-fast） ----------
load_module() {
    [[ -n "$MODULE" ]] || die "缺少组件名（例：install redis）" "可用组件：bash $0 list"
    [[ "$MODULE" =~ ^[a-z][a-z0-9_-]{1,31}$ ]] || die "组件名非法：$MODULE" "仅允许小写字母/数字/_/-"
    MODULE_DIR="$EXPORTERS_DIR/$MODULE"
    [[ -f "$MODULE_DIR/module.conf" ]] || die "未找到 Exporter 模块：$MODULE" "ls $EXPORTERS_DIR" "可用组件：bash $0 list"
    # (a) 必须在 source 之前判定「普通文件、非符号链接、可读」：
    #   source 不可读文件时由 bash 自己报错，文案随版本不同；而资源放行集要用 module.conf 里的
    #   SERVICE_*，拿不到就必须在这里就停，不能等到后面出现「放行集只含内置名」的怪拒绝（§9.6 (a)）。
    [[ -f "$MODULE_DIR/module.conf" && ! -L "$MODULE_DIR/module.conf" && -r "$MODULE_DIR/module.conf" ]] \
        || die "模块元数据不可读、为符号链接或不是普通文件，无法构建资源放行集：$MODULE_DIR/module.conf" "检查文件类型与权限（不得为符号链接）"
    [[ -f "$MODULE_DIR/install.sh" ]] || die "模块缺少必需文件 install.sh：$MODULE_DIR"
    [[ -f "$MODULE_DIR/verify.sh" ]] || die "模块缺少必需文件 verify.sh：$MODULE_DIR"

    # module.conf 是随包受信代码；模块顶层只允许变量/函数定义。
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

    # (b) 资源声明校验：只读，位于 load_module 末尾、任何写操作之前（§9.6 (b)）。
    #   缺文件/形态不可用（rc=5）对 uninstall 是致命的：没有声明就无法证明「只删自己登记的东西」；
    #   install/verify 只告警，保持 M2-1:644 的可达性。其余失败码一律终止。
    local rc=0 why="" fix=""
    if resources_load "$MODULE_DIR" "$MODULE"; then rc=0; else rc=$?; fi
    if [[ $rc -eq 5 ]]; then
        if [[ "${RES_ERROR:-}" == RES_EMPTY ]]; then
            why="资源声明为 0 条"; fix="确认 $MODULE_DIR/resources.conf 未被截断"
        else
            why="资源声明缺失或形态不可用（须为实体普通文件，不得是符号链接）"
            fix="恢复 $MODULE_DIR/resources.conf 为实体普通文件后重试"
        fi
        if [[ "$ACTION" == uninstall ]]; then
            die "模块${why}，拒绝卸载：$MODULE_DIR" "$fix"
        fi
        warn "模块${why}：安装/校验可继续，卸载将被拒绝（$MODULE_DIR）"
    elif [[ $rc -ne 0 ]]; then
        die "模块资源声明非法：$MODULE_DIR/resources.conf（rc=$rc）" "见上一条 [失败] 原因"
    fi
}

# 加载模块公共能力与 Manifest 校验库
for cf in "$EXPORTERS_DIR"/common/*.sh; do
    [[ -f "$cf" ]] && source "$cf"
done
source "$SCRIPT_DIR/lib/manifest-validation.sh"

# ---------- 6. 安装模式选择（自动/在线/离线） ----------
# 安装模式参数校验（放在入口/幂等判断之前，避免已安装时绕过参数错误）
validate_install_mode_options() {
    [[ $MODE_ONLINE -eq 1 && $MODE_OFFLINE -eq 1 ]] && die "--online 与 --offline 不能同时使用" "每次只选一种安装模式"
    [[ -n "$EXPORTER_OFFLINE_BIN" && $MODE_ONLINE -eq 1 ]] && die "--online 与 --bin 不能同时使用：--bin 表示离线安装"
    [[ $MODE_OFFLINE -eq 1 && -z "$EXPORTER_OFFLINE_BIN" ]] && die "离线模式必须提供离线二进制：--offline --bin <路径> [--bin-sha256 <sha256>]" "也可使用 --auto 自动探测"
    return 0
}

resolve_install_mode() {
    local arch_var_url="DOWNLOAD_URL_${EXPORTER_ARCH^^}"
    local url="${!arch_var_url:-}"

    if [[ -n "$EXPORTER_OFFLINE_BIN" ]]; then
        INSTALL_MODE="offline"
        info "安装模式：离线（使用 --bin：$EXPORTER_OFFLINE_BIN）"
        return 0
    fi

    [[ -n "$url" ]] || die "模块 ${MODULE_ID} 未配置 ${EXPORTER_ARCH} 下载地址，且未提供 --bin 离线文件" "检查 module.conf 或使用 --offline --bin"

    if [[ "${P1_DRY_RUN:-0}" == "1" ]]; then
        if [[ $MODE_ONLINE -eq 1 ]]; then
            INSTALL_MODE="online"
            info "DRY-RUN：将使用在线下载（$url）"
        else
            INSTALL_MODE="auto"
            info "DRY-RUN：将自动探测下载源；可达则在线，否则提示离线 --bin"
        fi
        return 0
    fi

    if [[ $MODE_ONLINE -eq 1 ]]; then
        if ! adapter_probe_download_source "$url"; then
            log_info "下载源探测：url=$url result=$NETWORK_PROBE_DETAIL elapsed=${NETWORK_PROBE_ELAPSED}s"
            evidence_add "exporter:probe" "url=$url result=$NETWORK_PROBE_DETAIL elapsed=${NETWORK_PROBE_ELAPSED}s mode=online" || true
            die "在线模式：下载源不可达（$NETWORK_PROBE_DETAIL）" "检查网络/代理或改用离线：--offline --bin <离线二进制>" "在线模式失败不会静默降级"
        fi
        INSTALL_MODE="online"
        log_info "下载源探测：url=$url result=$NETWORK_PROBE_DETAIL elapsed=${NETWORK_PROBE_ELAPSED}s"
        evidence_add "exporter:probe" "url=$url result=$NETWORK_PROBE_DETAIL elapsed=${NETWORK_PROBE_ELAPSED}s mode=online" || true
        info "安装模式：在线（$NETWORK_PROBE_DETAIL）"
        return 0
    fi

    # 自动模式（默认）：可达在线，否则提示离线
    if adapter_probe_download_source "$url"; then
        INSTALL_MODE="online"
        log_info "下载源探测：url=$url result=$NETWORK_PROBE_DETAIL elapsed=${NETWORK_PROBE_ELAPSED}s"
        evidence_add "exporter:probe" "url=$url result=$NETWORK_PROBE_DETAIL elapsed=${NETWORK_PROBE_ELAPSED}s mode=auto" || true
        info "自动检测：下载源可达（$NETWORK_PROBE_DETAIL），使用在线安装"
    else
        log_info "下载源探测：url=$url result=$NETWORK_PROBE_DETAIL elapsed=${NETWORK_PROBE_ELAPSED}s"
        evidence_add "exporter:probe" "url=$url result=$NETWORK_PROBE_DETAIL elapsed=${NETWORK_PROBE_ELAPSED}s mode=auto" || true
        die "自动检测：未检测到下载源可达（$NETWORK_PROBE_DETAIL）；请改用离线安装：sudo bash deploy/install-exporter.sh install $MODULE --offline --bin <离线二进制> [--bin-sha256 <sha256>]" \
            "目标下载源不可达不等于整个外网不可用；可检查网络/代理或直接使用离线 --bin" "不自动安装任何系统依赖"
    fi
}

# ---------- 7. 回滚与信号处理 ----------
rollback_on_exit() {
    local rc=$?
    if [[ -n "${EXPORTER_TMP_DIR:-}" ]]; then
        say "  [清理] 删除临时下载目录：$EXPORTER_TMP_DIR"
        rm -rf "$EXPORTER_TMP_DIR" 2>/dev/null || warn "清理临时下载目录失败，请人工检查：$EXPORTER_TMP_DIR"
    fi
    if [[ "${INSTALL_IN_PROGRESS:-0}" -eq 1 ]]; then
        INSTALL_IN_PROGRESS=0
        warn "安装未完成（退出码 $rc），开始自动回滚：${MODULE_ID:-$MODULE}"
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
    local errs=""
    local unit="$P1_SYSTEMD_DIR/$SERVICE_NAME.service"
    local symlink="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"

    say "  [回滚] 开始回滚本次卸载（备份：${BK_UNINSTALL:-无}）"
    if [[ -f "$BK_UNINSTALL/$EXPORTER_BIN" ]]; then
        say "  [回滚] 恢复二进制：$BK_UNINSTALL/$EXPORTER_BIN → $P1_RUNTIME/$EXPORTER_BIN"
        linux_fs_install_file 0755 "$BK_UNINSTALL/$EXPORTER_BIN" "$P1_RUNTIME/$EXPORTER_BIN" 2>/dev/null || errs="$errs restore-bin"
    fi
    if [[ -f "$BK_UNINSTALL/config" ]]; then
        say "  [回滚] 恢复配置：$BK_UNINSTALL/config → $CONFIG_FILE"
        linux_fs_install_file 600 "$BK_UNINSTALL/config" "$CONFIG_FILE" 2>/dev/null || errs="$errs restore-config"
    fi
    if [[ -f "$BK_UNINSTALL/unit.service" ]]; then
        say "  [回滚] 恢复 unit：$BK_UNINSTALL/unit.service → $unit"
        linux_fs_install_file 644 "$BK_UNINSTALL/unit.service" "$unit" 2>/dev/null || errs="$errs restore-unit"
    fi
    if [[ -n "${UNINSTALL_SYMLINK_TARGET:-}" ]]; then
        say "  [回滚] 恢复 systemd 锚点：$symlink → $UNINSTALL_SYMLINK_TARGET"
        mkdir -p "$P1_SYSTEMD_UNIT_DIR" 2>/dev/null || errs="$errs anchor-dir"
        linux_path_symlink_ensure "$symlink" "$UNINSTALL_SYMLINK_TARGET" 2>/dev/null || errs="$errs restore-symlink"
        exporter_check_anchor_entry_trust_after_ensure "$symlink" "$UNINSTALL_SYMLINK_TARGET" || errs="$errs restore-symlink-owner"
    fi
    if [[ -f "$BK_UNINSTALL/manifest.list" ]]; then
        say "  [回滚] 恢复 manifest：$BK_UNINSTALL/manifest.list → $P1_MANIFEST"
        cp -a "$BK_UNINSTALL/manifest.list" "$P1_MANIFEST" 2>/dev/null || errs="$errs restore-manifest"
    fi
    if command -v systemctl >/dev/null 2>&1; then
        say "  [回滚] 执行：systemctl daemon-reload"
        linux_systemd_daemon_reload >/dev/null 2>&1 || errs="$errs daemon-reload"
        # E03：卸载回滚只恢复 active，不记录/恢复 enabled。
        if [[ "${UNINSTALL_SERVICE_WAS_ACTIVE:-0}" -eq 1 && -f "$unit" ]]; then
            say "  [回滚] 恢复原服务 active 状态：$SERVICE_NAME（enable + restart）"
            linux_systemd_enable "$SERVICE_NAME" >/dev/null 2>&1 || errs="$errs enable-old"
            linux_systemd_restart "$SERVICE_NAME" >/dev/null 2>&1 || errs="$errs restart-old"
            exporter_systemd_is_active "$SERVICE_NAME" || errs="$errs old-service-not-active"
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
        warn "卸载未完成（退出码 $rc），开始从备份自动回滚：${MODULE_ID:-$MODULE}"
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
    # 回滚期间忽略后续信号，避免第二个信号打断回滚
    trap '' INT TERM HUP
    SIGNAL_RECEIVED="$sig"
    warn "收到信号 $sig，开始中断处理"
    if [[ "${INSTALL_IN_PROGRESS:-0}" -eq 1 ]]; then
        INSTALL_IN_PROGRESS=0
        warn "安装被信号 $sig 中断，开始自动回滚：${MODULE_ID:-$MODULE}"
        if exporter_rollback; then
            if [[ -n "${EXPORTER_TMP_DIR:-}" ]]; then
                say "  [清理] 删除临时下载目录：$EXPORTER_TMP_DIR"
                rm -rf "$EXPORTER_TMP_DIR" 2>/dev/null || warn "清理临时下载目录失败，请人工检查：$EXPORTER_TMP_DIR"
            fi
            EXPORTER_TMP_DIR=""
            audit_log "exporter-install(${MODULE_ID:-$MODULE})" "failed-rolled-back(signal=$sig)" 1
            trap - EXIT
            exit 1
        else
            if [[ -n "${EXPORTER_TMP_DIR:-}" ]]; then
                say "  [清理] 删除临时下载目录：$EXPORTER_TMP_DIR"
                rm -rf "$EXPORTER_TMP_DIR" 2>/dev/null || warn "清理临时下载目录失败，请人工检查：$EXPORTER_TMP_DIR"
            fi
            EXPORTER_TMP_DIR=""
            audit_log "exporter-install(${MODULE_ID:-$MODULE})" "failed-rollback-incomplete(signal=$sig)" 1
            trap - EXIT
            exit 3
        fi
    elif [[ "${UNINSTALL_IN_PROGRESS:-0}" -eq 1 ]]; then
        UNINSTALL_IN_PROGRESS=0
        warn "卸载被信号 $sig 中断，开始从备份自动回滚：${MODULE_ID:-$MODULE}"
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

# ---------- 8. 子命令：list ----------
# 模块名单唯一来源是注册表（不再扫 exporters 目录）：目录里残留的已注销模块不得出现在列表里。
# 输出列宽/字段/「未安装」判定与原实现逐字一致（tests/test-exporter-framework.sh 断言依赖它）。
cmd_list() {
    local rc=0 rows="" id="" dir="" cmd="" sub="" conf="" actions="" state=""
    local abs="" raw="" st="" n_enabled=0 n_reserved=0
    if registry_ensure_loaded; then rc=0; else rc=$?; fi
    if [[ $rc -ne 0 ]]; then
        die "读取模块注册表失败（registry rc=$rc）：$(registry_default_path)" "见上一条 [失败] 原因"
    fi
    # 打印必须在加载之后：加载失败时 $REG_FILE 是空的，先打印会给出误导路径（P2-04）
    say "  [列表] 读取模块注册表：$REG_FILE"
    say "可用 Exporter 模块（安装目录：$P1_ROOT/runtime；配置：$P1_ROOT/secrets；unit：$P1_ROOT/etc/systemd）："
    if rows="$(registry_units --cmd exporter)"; then rc=0; else rc=$?; fi
    if [[ $rc -ne 0 ]]; then
        die "读取模块注册表失败（registry rc=$rc）：$REG_FILE" "见上一条 [失败] 原因"
    fi
    while IFS=$'\t' read -r id dir cmd sub conf actions state; do
        [[ -n "$id" ]] || continue
        [[ "$sub" != "-" ]] || continue          # 无组件行不是可安装组件
        if [[ "$state" == reserved ]]; then
            # 预留单元不读 module.conf：目录与配置允许不存在（G0:686）
            n_reserved=$((n_reserved + 1))
            printf '  %-10s %s\n' "$id" "预留（reserved）"
            continue
        fi
        n_enabled=$((n_enabled + 1))
        # 以下两个分支只处理「加载后文件被换掉」的 TOCTOU，不构成第二套字段判定
        if abs="$(pkg_resolve_rel "$conf")"; then :; else
            printf '  %-10s %s\n' "$id" "配置无效（MODULE_CONF 路径非法）"
            continue
        fi
        raw="$(pkg_deploy_root)/$conf"           # 未解析拼接：-L 只能在这里判
        if [[ ! -f "$raw" || -L "$raw" || ! -r "$raw" ]]; then
            printf '  %-10s %s\n' "$id" "配置无效（module.conf 缺失、不可读、为符号链接或非普通文件）"
            continue
        fi
        (
            # module.conf 是随包受信代码；用 source 而不是 awk -F=，
            # 因为 EXPORTER_VERSION 行带行内注释，拆字段会把注释带进列表输出
            # shellcheck disable=SC1090
            source "$raw"
            st="未安装"
            [[ -x "$P1_RUNTIME/$EXPORTER_BIN" ]] && st="已安装"
            printf '  %-10s %-8s %-12s %s:%s  %s\n' "$MODULE_ID" "$EXPORTER_VERSION" "$EXPORTER_BIN" "$LISTEN_ADDR" "$LISTEN_PORT" "$st"
        )
    done <<< "$rows"
    if [[ $n_enabled -eq 0 ]]; then
        if [[ $n_reserved -gt 0 ]]; then
            say "  [列表] 无已启用单元（$n_reserved 个预留）"
            return 0
        fi
        die "未发现任何 Exporter 模块：$REG_FILE" "检查注册表"
    fi
}

# ---------- 9. 子命令：install ----------
cmd_install() {
    say "  [安装] 开始：校验安装模式参数"
    validate_install_mode_options
    load_module
    say "  [安装] 已加载模块：$MODULE_ID v$EXPORTER_VERSION（二进制：$EXPORTER_BIN；服务：$SERVICE_NAME；监听：${LISTEN_ADDR}:${LISTEN_PORT}）"
    [[ "$P1_DRY_RUN" == "1" ]] || need_root
    exporter_preflight
    p1_init_files
    if [[ "$P1_DRY_RUN" == "1" ]]; then
        say "  [DRY-RUN] 不创建日志/证据文件"
    else
        say "  [日志] 日志文件：$P1_LOG_FILE"
        say "  [日志] 证据文件：$P1_EVIDENCE_FILE"
    fi

    # 幂等：已安装、运行正常、manifest/安全/组件校验通过则跳过（不触发网络探测）
    if [[ "$P1_DRY_RUN" != "1" ]]; then
        if [[ -f "$P1_RUNTIME/$EXPORTER_BIN" ]] && command -v systemctl >/dev/null 2>&1 && exporter_systemd_is_active "$SERVICE_NAME"; then
            say "  [安装] 检测到已安装二进制且服务运行中，检查幂等跳过条件"
            local code skip=1
            code="$(curl --noproxy '*' -sS -m 5 -o /dev/null -w '%{http_code}' "http://${LISTEN_ADDR}:${LISTEN_PORT}/metrics" 2>/dev/null || echo 000)"
            say "  [安装] 幂等检查：本机 /metrics HTTP 状态=$code（期望 200）"
            [[ "$code" == "200" ]] || { skip=0; say "  [安装] 幂等条件不满足：/metrics 状态不是 200"; }
            if manifest_has "file|$P1_RUNTIME/$EXPORTER_BIN|"; then say "  [安装] 幂等检查：manifest 已登记二进制"; else skip=0; say "  [安装] 幂等条件不满足：manifest 未登记二进制"; fi
            if manifest_has "file|$CONFIG_FILE|"; then say "  [安装] 幂等检查：manifest 已登记配置"; else skip=0; say "  [安装] 幂等条件不满足：manifest 未登记配置"; fi
            if manifest_has "file|$P1_SYSTEMD_DIR/$SERVICE_NAME.service|"; then say "  [安装] 幂等检查：manifest 已登记 unit"; else skip=0; say "  [安装] 幂等条件不满足：manifest 未登记 unit"; fi
            if manifest_has "systemd-unit|$SERVICE_NAME.service|"; then say "  [安装] 幂等检查：manifest 已登记 systemd-unit"; else skip=0; say "  [安装] 幂等条件不满足：manifest 未登记 systemd-unit"; fi
            if [[ -n "$EXPORTER_OFFLINE_BIN" && -f "$EXPORTER_OFFLINE_BIN" ]]; then
                local cur_sha off_sha
                cur_sha="$(sha256sum "$P1_RUNTIME/$EXPORTER_BIN" | awk '{print $1}')"
                off_sha="$(sha256sum "$EXPORTER_OFFLINE_BIN" | awk '{print $1}')"
                if [[ "$cur_sha" == "$off_sha" ]]; then
                    say "  [安装] 幂等检查：已安装二进制 SHA256 与 --bin 一致（$cur_sha）"
                else
                    skip=0
                    say "  [安装] 幂等条件不满足：已安装二进制 SHA256（$cur_sha）与 --bin（$off_sha）不一致"
                fi
            fi
            if [[ $skip -eq 1 ]]; then
                say "  [安装] 幂等检查：运行安全审计与组件校验（失败将回退到完整安装）"
                if ( exporter_security_audit && module_verify_extra ); then
                    ok "$EXPORTER_BIN 已安装且 manifest/安全审计/组件校验通过（跳过重复安装）"
                    return 0
                fi
                say "  [安装] 幂等条件不满足：安全审计或组件校验未通过，继续执行安装"
            fi
        fi
    fi

    resolve_install_mode
    module_prompts

    if [[ "$P1_DRY_RUN" == "1" ]]; then
        say "  [DRY-RUN] 仅打印安装计划，不写入系统"
        plan "安装模式：$INSTALL_MODE"
        plan "安装 $EXPORTER_BIN 到 $P1_RUNTIME/$EXPORTER_BIN（固定版本+SHA256 或 --bin 离线文件）"
        plan "配置 $CONFIG_FILE（600，密码不落命令行/日志）"
        plan "系统用户/组 $SERVICE_USER:$SERVICE_GROUP（如不存在则创建并写 manifest）"
        plan "systemd unit $P1_SYSTEMD_DIR/$SERVICE_NAME.service + $P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service 符号链接"
        plan "只监听 ${LISTEN_ADDR}:${LISTEN_PORT}；自测 http://${LISTEN_ADDR}:${LISTEN_PORT}/metrics 200；失败自动回滚"
        return 0
    fi

    say "  [锁] 获取并发锁：$P1_RUN/.lock"
    p1_lock
    # F-2：锁内最终守卫（可选契约）。刻意排在 exporter_backup_init 之前：拒绝安装时
    # 连备份目录都不创建（与 F-3 卸载守卫「拒绝即零变更」同口径，见 A-9）。
    # die 时 INSTALL_IN_PROGRESS 仍为 0、manifest 与受管写入均未发生，无需回滚。
    if declare -F module_pre_install_guard >/dev/null 2>&1; then
        say "  [安装] 锁内最终守卫：module_pre_install_guard"
        module_pre_install_guard
    fi
    exporter_backup_init
    INSTALL_IN_PROGRESS=1
    trap rollback_on_exit EXIT
    say "  [安装] 进入写入阶段（任一步失败将自动回滚）"
    # 确保全局 Manifest 含根目录记录（全新根目录独立部署时必需；已有记录由 manifest_add 去重）
    say "  [记录] 确保 manifest 含根目录记录：$P1_ROOT"
    manifest_add dir "$P1_ROOT"
    exporter_install_binary
    exporter_ensure_user_group
    module_write_config
    exporter_install_systemd
    module_verify_extra
    exporter_security_audit
    INSTALL_IN_PROGRESS=0
    trap - EXIT
    say "  [记录] 写审计日志：$P1_AUDIT_LOG"
    audit_log "exporter-install($MODULE_ID)" "ok"
    evidence_add "exporter:installed" "id=$MODULE_ID version=$EXPORTER_VERSION sha=${EXPORTER_BIN_SHA:-unknown} source=$( [[ -n "$EXPORTER_OFFLINE_BIN" ]] && echo offline || echo download ) backup=$BK_EXPORTER" || true
    say "  [记录] 写证据：$P1_EVIDENCE_FILE"
    ok "Exporter 安装完成：$MODULE_ID（$EXPORTER_BIN，仅监听 ${LISTEN_ADDR}:${LISTEN_PORT}）"
    say "  下一步：请通过监控平台后续 middleware/路由模块或现有监控流程生成 9443 路由与清单"
}

# ---------- 10. 子命令：verify ----------
cmd_verify() {
    say "  [校验] 开始校验 Exporter：$MODULE"
    load_module
    say "  [校验] 已加载模块：$MODULE_ID v$EXPORTER_VERSION（服务：$SERVICE_NAME）"
    need_root
    p1_init_files
    if [[ "$P1_DRY_RUN" == "1" ]]; then
        say "  [DRY-RUN] 不创建日志/证据文件"
    else
        say "  [日志] 日志文件：$P1_LOG_FILE"
        say "  [日志] 证据文件：$P1_EVIDENCE_FILE"
    fi
    exporter_security_audit
    module_verify_extra
    say "  [记录] 写审计日志：$P1_AUDIT_LOG"
    audit_log "exporter-verify($MODULE_ID)" "ok"
    ok "Exporter 校验通过：$MODULE_ID"
}

# ---------- 11. 子命令：uninstall ----------
cmd_uninstall() {
    say "  [卸载] 开始：加载模块并校验参数"
    load_module
    say "  [卸载] 已加载模块：$MODULE_ID v$EXPORTER_VERSION（二进制：$EXPORTER_BIN；服务：$SERVICE_NAME）"
    [[ "$P1_DRY_RUN" == "1" ]] || need_root

    local unit="$P1_SYSTEMD_DIR/$SERVICE_NAME.service"
    local symlink="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"

    if [[ "$P1_DRY_RUN" == "1" ]]; then
        say "  [DRY-RUN] 仅打印卸载计划，不写入/不删除"
        plan "仅当 manifest 登记 systemd-unit 时停止并禁用服务：$SERVICE_NAME"
        plan "仅删除 manifest 登记且属于本工具的产物：$P1_RUNTIME/$EXPORTER_BIN、$CONFIG_FILE、$unit、$symlink、user/group $SERVICE_USER:$SERVICE_GROUP"
        plan "不修改 Redis 等中间件配置/服务；先备份后删除；失败自动从备份恢复"
        return 0
    fi

    # 锚点信任门（M2-3 批 4，§0.8 第 6 条）：与安装入口同一个包装函数，此处仍无任何写入
    exporter_check_anchor_trust "$symlink"

    # 先校验 Manifest 与根目录（只读），再初始化日志/锁，避免损坏清单时先产生写入
    manifest_validate_for_exporter_uninstall
    p1_init_files
    say "  [日志] 日志文件：$P1_LOG_FILE"
    say "  [日志] 证据文件：$P1_EVIDENCE_FILE"
    say "  [锁] 获取并发锁：$P1_RUN/.lock"
    p1_lock
    # F-3：锁内最终守卫（可选契约）。die 时备份目录尚未创建、UNINSTALL_IN_PROGRESS
    # 尚未生效 → 拒绝即零变更。
    if declare -F module_pre_uninstall_guard >/dev/null 2>&1; then
        say "  [卸载] 锁内最终守卫：module_pre_uninstall_guard"
        module_pre_uninstall_guard
    fi

    say "  [备份] 准备卸载前备份目录：$P1_BACKUPS"
    mkdir -p "$P1_BACKUPS" || die "创建备份目录失败：$P1_BACKUPS" "ls -ld $P1_ROOT"
    local bku
    bku="$(mktemp -d "$P1_BACKUPS/exporter-uninstall-${MODULE_ID}-$(date +%Y%m%d-%H%M%S).XXXXXX")" || die "创建卸载备份目录失败" "ls -ld $P1_ROOT"
    BK_UNINSTALL="$bku"
    say "  [备份] 备份目录：$bku"

    # 卸载前备份；任何备份失败都在修改受管文件之前停止
    if [[ -f "$P1_RUNTIME/$EXPORTER_BIN" ]]; then
        say "  [备份] 二进制：$P1_RUNTIME/$EXPORTER_BIN → $bku/$EXPORTER_BIN"
        cp -a "$P1_RUNTIME/$EXPORTER_BIN" "$bku/$EXPORTER_BIN" || die "卸载前备份二进制失败（未修改任何文件）：$P1_RUNTIME/$EXPORTER_BIN" "ls -ld $P1_BACKUPS; df -h $P1_ROOT"
    else
        say "  [备份] 二进制不存在，无需备份：$P1_RUNTIME/$EXPORTER_BIN"
    fi
    if [[ -f "$CONFIG_FILE" ]]; then
        say "  [备份] 配置：$CONFIG_FILE → $bku/config"
        cp -a "$CONFIG_FILE" "$bku/config" || die "卸载前备份配置失败（未修改任何文件）：$CONFIG_FILE" "ls -ld $P1_BACKUPS; df -h $P1_ROOT"
    else
        say "  [备份] 配置不存在，无需备份：$CONFIG_FILE"
    fi
    if [[ -f "$unit" ]]; then
        say "  [备份] unit：$unit → $bku/unit.service"
        cp -a "$unit" "$bku/unit.service" || die "卸载前备份 unit 失败（未修改任何文件）：$unit" "ls -ld $P1_BACKUPS; df -h $P1_ROOT"
    else
        say "  [备份] unit 不存在，无需备份：$unit"
    fi
    if [[ -f "$P1_MANIFEST" ]]; then
        say "  [备份] manifest：$P1_MANIFEST → $bku/manifest.list"
        cp -a "$P1_MANIFEST" "$bku/manifest.list" || die "卸载前备份 manifest 失败（未修改任何文件）：$P1_MANIFEST" "ls -ld $P1_BACKUPS; df -h $P1_ROOT"
    else
        say "  [备份] manifest 不存在，无需备份：$P1_MANIFEST"
    fi

    UNINSTALL_SYMLINK_TARGET=""
    if linux_path_is_symlink "$symlink"; then
        UNINSTALL_SYMLINK_TARGET="$(linux_path_readlink "$symlink" 2>/dev/null || true)"
    fi
    if [[ -n "$UNINSTALL_SYMLINK_TARGET" ]]; then
        say "  [卸载] 记录现有 systemd 锚点：$symlink → $UNINSTALL_SYMLINK_TARGET"
    else
        say "  [卸载] 未发现现有 systemd 锚点符号链接：$symlink"
    fi
    UNINSTALL_SERVICE_WAS_ACTIVE=0
    if command -v systemctl >/dev/null 2>&1 && exporter_systemd_is_active "$SERVICE_NAME"; then
        UNINSTALL_SERVICE_WAS_ACTIVE=1
    fi
    say "  [卸载] 原服务 active 状态：$UNINSTALL_SERVICE_WAS_ACTIVE"

    local service_managed=0
    if manifest_has "systemd-unit|$SERVICE_NAME.service|"; then service_managed=1; fi
    say "  [卸载] manifest 是否登记 systemd-unit：$SERVICE_NAME.service → $service_managed"

    UNINSTALL_IN_PROGRESS=1
    trap uninstall_rollback_on_exit EXIT
    say "  [卸载] 进入删除阶段（任一步失败将自动从备份回滚）"

    if [[ $service_managed -eq 1 ]]; then
        if command -v systemctl >/dev/null 2>&1; then
            say "  [卸载] 执行：systemctl disable --now $SERVICE_NAME"
            linux_systemd_disable_now "$SERVICE_NAME" >/dev/null 2>&1 || die "停止/禁用受管服务失败：$SERVICE_NAME（未删除文件，备份：$bku）" "systemctl status $SERVICE_NAME --no-pager -l" "修复服务状态后重试"
            say "  [卸载] 已停止并禁用服务：$SERVICE_NAME"
        else
            skip "未找到 systemctl，跳过停止/禁用服务：$SERVICE_NAME"
        fi
    else
        skip "manifest 未登记 systemd-unit $SERVICE_NAME.service：不停用非本工具管理服务"
    fi

    remove_manifest_path() {
        local l="$1" p="$2"
        if manifest_has "$l"; then
            if [[ -e "$p" || -L "$p" ]]; then
                say "  [删除] 删除受管文件：$p"
                rm -f -- "$p" || die "删除失败：$p（备份：$bku）" "ls -ld $p"
            else
                say "  [删除] 文件已不存在：$p"
            fi
            manifest_remove "$l" || die "更新 manifest 失败：$l（备份：$bku）" "ls -l $P1_MANIFEST"
            say "  [记录] manifest 移除记录：$l"
        else
            skip "manifest 未登记，跳过：$p"
        fi
    }

    remove_manifest_path "file|$P1_RUNTIME/$EXPORTER_BIN|" "$P1_RUNTIME/$EXPORTER_BIN"
    remove_manifest_path "file|$CONFIG_FILE|" "$CONFIG_FILE"
    remove_manifest_path "file|$unit|" "$unit"

    if manifest_has "symlink|$symlink|$unit"; then
        if linux_path_is_symlink "$symlink"; then
            say "  [删除] 删除 systemd 锚点（仅当指向 $unit）：$symlink"
            linux_path_symlink_remove_exact "$symlink" "$unit" || die "拒绝删除 systemd 锚点：$symlink 未指向 $unit（备份：$bku）" "ls -l $symlink" "人工确认该链接来源后再卸载"
        elif [[ -e "$symlink" ]]; then
            die "systemd 锚点存在但不是符号链接，拒绝删除：$symlink（备份：$bku）" "ls -l $symlink" "人工确认该路径内容后再卸载"
        else
            say "  [删除] systemd 锚点已不存在：$symlink"
        fi
        manifest_remove "symlink|$symlink|$unit" || die "更新 manifest 失败（备份：$bku）"
        say "  [记录] manifest 移除记录：symlink|$symlink|$unit"
    else
        skip "manifest 未登记 systemd 锚点，跳过：$symlink"
    fi
    if [[ $service_managed -eq 1 ]]; then
        say "  [记录] manifest 移除记录：systemd-unit|$SERVICE_NAME.service|"
        manifest_remove "systemd-unit|$SERVICE_NAME.service|" || die "更新 manifest 失败（备份：$bku）"
    fi

    if command -v systemctl >/dev/null 2>&1; then
        say "  [卸载] 执行：systemctl daemon-reload"
        linux_systemd_daemon_reload >/dev/null 2>&1 || die "systemctl daemon-reload 失败（备份：$bku）" "systemctl daemon-reload"
    else
        skip "未找到 systemctl，跳过 daemon-reload"
    fi

    # F-1：内置 shared|keep 身份 —— 卸载既不删实体，也不移除 manifest 记录
    local rc_allow_user=0
    allowlist_has user "$SERVICE_USER" >/dev/null 2>&1 || rc_allow_user=$?
    if [[ "$rc_allow_user" -eq 2 ]]; then
        die "放行集类别非法：user" "检查 lib/allowlist.sh"
    fi
    if [[ "$rc_allow_user" -eq 0 ]]; then
        skip "内置共享身份：不删除系统用户，也不移除 manifest 记录：$SERVICE_USER"
    elif manifest_has "user|$SERVICE_USER|"; then
        local rc_user=0
        linux_identity_user_exists "$SERVICE_USER" || rc_user=$?
        case "$rc_user" in
            0)
                if linux_identity_delete_user "$SERVICE_USER" >/dev/null 2>&1; then
                    say "  [卸载] 已删除系统用户：$SERVICE_USER"
                    manifest_remove "user|$SERVICE_USER|" || true
                    say "  [记录] manifest 移除记录：user|$SERVICE_USER|"
                else
                    warn "userdel $SERVICE_USER 失败，保留 manifest 记录"
                fi
                ;;
            1)
                say "  [卸载] 系统用户已不存在，仅移除 manifest 记录：$SERVICE_USER"
                manifest_remove "user|$SERVICE_USER|" || true
                ;;
            *)
                die "无法判定系统用户是否存在：$SERVICE_USER（查询返回 $rc_user）" \
                    "id $SERVICE_USER; echo rc=\$?" \
                    "先修复账号查询（/etc/nsswitch.conf、sssd 或 winbind 状态）后重试卸载"
                ;;
        esac
    else
        skip "manifest 未登记系统用户，跳过：$SERVICE_USER"
    fi
    local rc_allow_group=0
    allowlist_has group "$SERVICE_GROUP" >/dev/null 2>&1 || rc_allow_group=$?
    if [[ "$rc_allow_group" -eq 2 ]]; then
        die "放行集类别非法：group" "检查 lib/allowlist.sh"
    fi
    if [[ "$rc_allow_group" -eq 0 ]]; then
        skip "内置共享身份：不删除系统组，也不移除 manifest 记录：$SERVICE_GROUP"
    elif manifest_has "group|$SERVICE_GROUP|"; then
        local rc_group=0
        linux_identity_group_exists "$SERVICE_GROUP" || rc_group=$?
        case "$rc_group" in
            0)
                if linux_identity_delete_group "$SERVICE_GROUP" >/dev/null 2>&1; then
                    say "  [卸载] 已删除系统组：$SERVICE_GROUP"
                    manifest_remove "group|$SERVICE_GROUP|" || true
                    say "  [记录] manifest 移除记录：group|$SERVICE_GROUP|"
                else
                    warn "groupdel $SERVICE_GROUP 失败，保留 manifest 记录"
                fi
                ;;
            1)
                say "  [卸载] 系统组已不存在，仅移除 manifest 记录：$SERVICE_GROUP"
                manifest_remove "group|$SERVICE_GROUP|" || true
                ;;
            *)
                die "无法判定系统组是否存在：$SERVICE_GROUP（查询返回 $rc_group）" \
                    "getent group $SERVICE_GROUP; echo rc=\$?" \
                    "先修复账号查询（/etc/nsswitch.conf、sssd 或 winbind 状态）后重试卸载"
                ;;
        esac
    else
        skip "manifest 未登记系统组，跳过：$SERVICE_GROUP"
    fi

    if declare -F module_uninstall_extra >/dev/null 2>&1; then
        say "  [卸载] 执行模块专属卸载扩展：module_uninstall_extra"
        module_uninstall_extra || true
    fi

    UNINSTALL_IN_PROGRESS=0
    trap - EXIT
    say "  [记录] 写审计日志：$P1_AUDIT_LOG"
    audit_log "exporter-uninstall($MODULE_ID)" "ok"
    ok "Exporter 已卸载：$MODULE_ID（备份：$bku；未修改中间件配置/服务）"
}

# ---------- 12. 命令分发 ----------
case "$ACTION" in
    list) cmd_list ;;
    install) cmd_install ;;
    verify) cmd_verify ;;
    uninstall) cmd_uninstall ;;
    "") usage ;;
    *) die "未知操作：$ACTION（可用：list|install|verify|uninstall）" ;;
esac

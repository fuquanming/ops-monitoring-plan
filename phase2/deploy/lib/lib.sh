# shellcheck shell=bash
# =============================================================================
# 公共函数：日志/确认/校验/锁/审计（不能静默处理：每步有输出，失败带原因与查哪里）
# =============================================================================
P1_DRY_RUN="${P1_DRY_RUN:-0}"
P1_YES="${P1_YES:-0}"
P1_LOG_FILE="${P1_LOG_FILE:-}"
P1_EVIDENCE_FILE="${P1_EVIDENCE_FILE:-}"
P1_ROLE="${P1_ROLE:-}"
P1_HOST_NAME="${P1_HOST_NAME:-}"

say()  { printf '%s\n' "$*"; }
title(){ printf '\n==============================================================\n %s\n==============================================================\n' "$*"; }
step() { printf '\n--- %s ---\n' "$*"; }
plan() { printf '  [计划] %s\n' "$*"; }
info() { printf '  [说明] %s\n' "$*"; }
ok()   { printf '  [成功] %s\n' "$*"; }
warn() { printf '  [注意] %s\n' "$*" >&2; }
skip() { printf '  [跳过] %s\n' "$*"; }

_log_write() {
    local line="[$(date '+%F %T')] $1"
    if [[ -n "$P1_LOG_FILE" ]]; then
        printf '%s\n' "$line" >> "$P1_LOG_FILE" 2>/dev/null || true
    fi
}
log_info() { say "  [说明] $*"; _log_write "INFO $*"; }
log_warn() { warn "$*"; _log_write "WARN $*"; }
log_ok()   { ok "$*"; _log_write "OK $*"; }

# die <原因> [查哪里] [修复建议]
die() {
    local reason="${1:-未知错误}" where="${2:-}" fix="${3:-}"
    _log_write "FAIL $reason"
    printf '\n[失败] %s\n' "$reason" >&2
    if [[ -n "$where" ]]; then printf '       查哪里：%s\n' "$where" >&2; fi
    if [[ -n "$fix" ]]; then printf '       修复建议：%s\n' "$fix" >&2; fi
    if [[ -n "$P1_LOG_FILE" ]]; then printf '       日志：%s\n' "$P1_LOG_FILE" >&2; fi
    if [[ -n "$P1_EVIDENCE_FILE" ]]; then printf '       证据：%s\n' "$P1_EVIDENCE_FILE" >&2; fi
    exit 1
}

# 非交互环境/--yes 自动回答默认值
confirm() { # confirm "问题" [默认 y|n]
    local prompt="$1" def="${2:-y}" ans=""
    if [[ "$P1_YES" == "1" ]]; then
        if [[ "$def" == "y" ]]; then return 0; else return 1; fi
    fi
    while true; do
        if [[ "$def" == "y" ]]; then
            if ! read -r -p "  $prompt [Y/n]: " ans; then return 1; fi
            ans="${ans:-y}"
        else
            if ! read -r -p "  $prompt [y/N]: " ans; then return 1; fi
            ans="${ans:-n}"
        fi
        case "$ans" in
            y|Y|yes|YES|是) return 0 ;;
            n|N|no|NO|否)   return 1 ;;
            *) printf '  请输入 y 或 n。\n' ;;
        esac
    done
}

need_cmd() {
    local c
    for c in "$@"; do
        command -v "$c" >/dev/null 2>&1 || die "缺少命令：$c" "which $c 或检查 PATH" "请先由运维安装该基础系统工具后重跑"
    done
}
need_root() { [[ ${EUID:-$(id -u)} -eq 0 ]] || die "需要 root（请用 sudo bash $0 ...）" "id -u"; }

# 读取 env 文件某个键（不 source，避免代码执行）
read_env_val() {
    local k="$1" f="${2:-$P1_ENV_FILE}"
    [[ -f "$f" ]] || return 0
    grep -E "^${k}=" "$f" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '\r' || true
}

validate_ipv4() {
    local ip="$1" a b c d oct
    [[ "$ip" =~ ^(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$ ]] || return 1
    IFS=. read -r a b c d <<< "$ip"
    for oct in "$a" "$b" "$c" "$d"; do (( 10#$oct <= 255 )) || return 1; done
    return 0
}
validate_cidr() {
    local v="$1" ip prefix
    [[ "$v" =~ ^((0|[1-9][0-9]{0,2})\.){3}(0|[1-9][0-9]{0,2})/([1-9]|[12][0-9]|3[0-2])$ ]] || return 1
    ip="${v%%/*}"; prefix="${v#*/}"
    validate_ipv4 "$ip" || return 1
    (( 10#$prefix >= 1 && 10#$prefix <= 32 )) || return 1
    return 0
}

# 并发锁（同一台机器同一时间只允许一个管理操作）
p1_lock() {
    if ! command -v flock >/dev/null 2>&1; then
        warn "未找到 flock，跳过并发锁（请确认没有另一个安装/卸载/apply 正在运行）"
        return 0
    fi
    mkdir -p "$P1_RUN" 2>/dev/null || die "创建 $P1_RUN 失败" "ls -ld $P1_ROOT"
    exec 9>"$P1_RUN/.lock" || die "打开锁文件失败：$P1_RUN/.lock" "ls -ld $P1_RUN"
    if ! flock -n 9; then
        audit_log "${P1_ACTION:-lock}" "failed-lock" 1
        die "已有另一个安装/卸载/调整操作正在运行" "ps -ef | grep -E 'install.sh|uninstall.sh|monitoring-ctl' | grep -v grep"
    fi
}

# 审计日志：谁/何时/哪台/做了什么/结果
audit_log() { # audit_log <action> [result] [force]；force=1 时即使 --dry-run 也记录安全拒绝事件
    local action="$1" result="${2:-ok}" force="${3:-0}" target="$P1_AUDIT_LOG" line
    [[ "$P1_DRY_RUN" == "1" && "$force" != "1" ]] && return 0
    line="$(printf '%s\t%s\t%s\t%s\t%s' "$(date '+%F %T')" "${P1_ROLE:-unknown}" "${P1_HOST_NAME:-$(hostname)}" "$action" "$result")"
    if [[ -d "$(dirname "$target")" ]]; then
        printf '%s\n' "$line" >> "$target" 2>/dev/null || warn "审计日志写入失败：$target"
    else
        # 根目录已被卸载删除：写到 root 专属的 /run/phase1（避免 /tmp 固定名被符号链接利用）
        mkdir -p /run/phase1 2>/dev/null || true
        chmod 700 /run/phase1 2>/dev/null || true
        printf '%s\n' "$line" >> "/run/phase1/audit.log" 2>/dev/null || warn "审计日志写入失败：/run/phase1/audit.log"
    fi
}

# 运行命令并记录证据（失败返回非 0，由调用方 die；不静默吞错）
run_ev() {
    local desc="$1"; shift
    local out rc
    say "  [执行] $desc"
    say "         命令：$*"
    _log_write "EXEC $*"
    if out="$("$@" 2>&1)"; then rc=0; else rc=$?; fi
    if [[ -n "$out" ]]; then
        { printf '%s\n' "$out" | sed 's/^/         /' | head -n 40; } || true
        evidence_add "CMD: $*" "$out" || true
    fi
    if [[ $rc -ne 0 ]]; then
        _log_write "EXEC_FAIL rc=$rc cmd=$*"
    fi
    return $rc
}

# 生成一次运行专属的日志/证据文件（dry-run 不创建目录）
p1_init_files() {
    if [[ "$P1_DRY_RUN" == "1" ]]; then
        P1_LOG_FILE=""
        P1_EVIDENCE_FILE=""
        return 0
    fi
    mkdir -p "$P1_LOGS" || die "创建日志目录失败：$P1_LOGS" "ls -ld $P1_ROOT"
    chmod 700 "$P1_LOGS" 2>/dev/null || true
    local ts; ts="$(date +%Y%m%d-%H%M%S)-$$"
    P1_LOG_FILE="$P1_LOGS/${P1_ACTION:-run}-$ts.log"
    P1_EVIDENCE_FILE="$P1_LOGS/evidence-${P1_ACTION:-run}-$ts.txt"
    : > "$P1_LOG_FILE"; chmod 600 "$P1_LOG_FILE" 2>/dev/null || true
    : > "$P1_EVIDENCE_FILE"; chmod 600 "$P1_EVIDENCE_FILE" 2>/dev/null || true
    printf 'time=%s host=%s role=%s root=%s action=%s\n' "$(date '+%F %T')" "$(hostname)" "${P1_ROLE:-}" "$P1_ROOT" "${P1_ACTION:-}" >> "$P1_EVIDENCE_FILE"
}

# 字面量替换（不解释 & \\ 等特殊字符；替代 bash ${var//pat/rep}，避免 Bash 5.2 patsub_replacement 语义差异）
replace_literal() {
    local s="$1" pat="$2" rep="$3" out=""
    while [[ "$s" == *"$pat"* ]]; do
        out+="${s%%"$pat"*}$rep"
        s="${s#*"$pat"}"
    done
    printf '%s' "$out$s"
}

# 模板渲染：@@KEY@@ -> value；渲染后仍有占位符则返回 1
render_tpl() {
    local tpl="$1" out="$2"; shift 2
    local content k v kv
    [[ -f "$tpl" ]] || { warn "模板不存在：$tpl"; return 1; }
    content="$(cat "$tpl")"
    for kv in "$@"; do
        k="${kv%%=*}"; v="${kv#*=}"
        content="$(replace_literal "$content" "@@${k}@@" "$v")"
    done
    if grep -q '@@[A-Za-z_][A-Za-z0-9_]*@@' <<< "$content"; then
        warn "模板仍有未替换占位符：$(grep -o '@@[A-Za-z_][A-Za-z0-9_]*@@' <<< "$content" | sort -u | tr '\n' ' ')"
        return 1
    fi
    printf '%s\n' "$content" > "$out"
}

# 备份已有文件到 $P1_BACKUPS（存在才备份）
backup_file() {
    local f="$1" tag="${2:-bak}"
    [[ -e "$f" ]] || return 0
    mkdir -p "$P1_BACKUPS"; chmod 700 "$P1_BACKUPS" 2>/dev/null || true
    local b="$P1_BACKUPS/$(basename "$f").${tag}-$(date +%Y%m%d-%H%M%S)"
    cp -a "$f" "$b" || die "备份失败：$f → $b" "ls -ld $P1_BACKUPS"
    printf '%s\n' "$b"
}

# 检测 OpenResty 配置目录（优先 prod.env，其次常见路径）
detect_conf_dir() {
    if declare -F linux_openresty_detect_conf_dir >/dev/null 2>&1; then linux_openresty_detect_conf_dir; return $?; fi
    local d
    for d in "${OPENRESTY_CONF_DIR:-}" "$P1_OPENRESTY_CONF_DIR_DEFAULT" "$P1_OPENRESTY_CONF_DIR_ALT"; do
        [[ -n "$d" && -d "$d" ]] && { printf '%s\n' "$d"; return 0; }
    done
    return 1
}

# 检测 OpenResty worker 属组（用于 htpasswd 可读）：优先 nginx.conf 的 user，其次 worker 进程组（跳过 root/master）
detect_worker_group() {
    local g="" f u
    for f in /usr/local/openresty/nginx/conf/nginx.conf /etc/openresty/nginx.conf; do
        [[ -f "$f" ]] || continue
        u="$(awk '$1=="user"{gsub(";","",$2); print $2; exit}' "$f" 2>/dev/null || true)"
        [[ -n "$u" ]] || continue
        if declare -F linux_identity_group_exists >/dev/null 2>&1; then linux_identity_group_exists "$u" >/dev/null 2>/dev/null; else getent group "$u" >/dev/null 2>&1; fi && { printf '%s\n' "$u"; return 0; }
        if declare -F linux_identity_group_for_user >/dev/null 2>&1; then g="$(linux_identity_group_for_user "$u" 2>/dev/null)" || g=""; else g="$(id -gn "$u" 2>/dev/null || true)"; fi
        [[ -n "$g" ]] && { printf '%s\n' "$g"; return 0; }
    done
    g="$(ps -eo group=,comm=,args= 2>/dev/null | awk '$2=="nginx" && $3 ~ /worker/ && $1!="root"{print $1; exit}' || true)"
    [[ -n "$g" ]] || g="$(ps -eo group=,comm= 2>/dev/null | awk '$2=="nginx" && $1!="root"{print $1; exit}' || true)"
    [[ -n "$g" ]] || g="www-data"
    printf '%s\n' "$g"
}

reload_openresty() {
    if declare -F linux_openresty_reload >/dev/null 2>&1; then linux_openresty_reload; return $?; fi
    if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet openresty 2>/dev/null; then
        systemctl reload openresty 2>/dev/null && return 0
    fi
    command -v openresty >/dev/null 2>&1 || return 1
    openresty -s reload >/dev/null 2>&1 && return 0
    return 1
}


# 规范化并校验安装根目录（拒绝 /、系统/共享目录、相对路径、..、特殊字符、符号链接，防 --root 误删）
normalize_root() {
    local r="${1:-}" rest top
    [[ -n "$r" && "$r" == /* ]] || return 1
    [[ "$r" =~ ^/[A-Za-z0-9_./-]+$ ]] || return 1
    [[ "$r" != *".."* && "$r" != *"//"* && "$r" != *"/./"* && "$r" != *"/." && "$r" != *"|"* && "$r" != *"%"* ]] || return 1
    while [[ "$r" == */ ]]; do r="${r%/}"; done
    [[ -n "$r" && "$r" != "/" ]] || return 1
    rest="${r#/}"; [[ "$rest" == */* ]] || return 1   # 至少两级（拒绝 /、/opt、/etc 等顶层目录）
    top="${rest%%/*}"
    case "$top" in bin|sbin|etc|usr|lib|lib64|boot|dev|proc|sys|run|tmp|var|home|root) return 1 ;; esac
    [[ -L "$r" ]] && return 1
    printf '%s\n' "$r"
}
validate_root() {
    [[ -n "$(normalize_root "${1:-}")" ]]
}

# 校验端口 1-65535
validate_port() {
    local p="$1"
    [[ "$p" =~ ^[0-9]{1,5}$ ]] && (( 10#$p >= 1 && 10#$p <= 65535 ))
}

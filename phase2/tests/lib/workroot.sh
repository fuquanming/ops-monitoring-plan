# shellcheck shell=bash
# =============================================================================
# 测试工作根与清理协议（T2）——本文件只有函数与只读常量，无顶层副作用
#
# 约定：
#   * stdout 只输出「结果值」（canonical 路径 / 退出码）；诊断一律 >&2
#   * 不建目录、不取锁、不改调用方变量（OWNED_DIRS / STARTUP_CLEAN_WARN 由函数内部惰性初始化）
#   * 不引入 realpath / readlink -f / diff / rsync / flock：只用 cd+pwd -P、mktemp、ln、
#     mkdir、rmdir、rm -f、sha256sum、cmp、readlink、sort、wc、find、grep
# =============================================================================

WORKROOT_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
WORKROOT_TESTS_DIR="$(cd "$WORKROOT_LIB_DIR/.." && pwd -P)"
WORKROOT_PHASE2_DIR="$(cd "$WORKROOT_TESTS_DIR/.." && pwd -P)"

if [[ -n "${PHASE2_DIR:-}" && "$PHASE2_DIR" != "$WORKROOT_PHASE2_DIR" ]]; then
    printf '[警告] PHASE2_DIR 与推导值不一致，以推导值为准：给定=%s 推导=%s\n' \
        "$PHASE2_DIR" "$WORKROOT_PHASE2_DIR" >&2
fi

# ---------------------------------------------------------------------------
# 工作根：默认值 / 候选 / 8 步校验 / 取根
# ---------------------------------------------------------------------------

workroot_default() {
    printf '%s/.tmp\n' "$WORKROOT_TESTS_DIR"
}

workroot_resolve() {
    printf '%s\n' "${PHASE2_TEST_WORKROOT:-$(workroot_default)}"
}

_workroot_fail() {
    printf '[失败] 工作根不可用：%s\n' "$*" >&2
    return 10
}

# workroot_validate <dir>：成功打印 canonical（且只打印这一行），失败 10
workroot_validate() {
    local dir="${1:-}" canon=""
    [[ -n "$dir" ]] || { _workroot_fail "为空"; return 10; }
    [[ -e "$dir" ]] || { _workroot_fail "不存在：$dir"; return 10; }
    [[ -d "$dir" ]] || { _workroot_fail "不是目录：$dir"; return 10; }
    [[ ! -L "$dir" ]] || { _workroot_fail "工作根本身是符号链接：$dir"; return 10; }
    canon="$( cd -- "$dir" 2>/dev/null && pwd -P )" \
        || { _workroot_fail "无法进入或规范化失败：$dir"; return 10; }
    [[ -w "$canon" ]] || { _workroot_fail "不可写：$canon"; return 10; }
    # 第 7 步：normalize_root 成功时会把结果打到 stdout，必须丢弃，否则会混进 canonical
    if ! ( source "$WORKROOT_PHASE2_DIR/deploy/lib/lib.sh" && normalize_root "$canon" >/dev/null ) 2>/dev/null; then
        _workroot_fail "不满足 normalize_root（顶层目录被禁用或含非法字符）：$canon"
        return 10
    fi
    # 第 8 步：再规范化一次，结果必须稳定
    if [[ "$( ( source "$WORKROOT_PHASE2_DIR/deploy/lib/lib.sh" && normalize_root "$canon" ) 2>/dev/null )" != "$canon" ]]; then
        _workroot_fail "规范化结果不稳定：$canon"
        return 10
    fi
    printf '%s\n' "$canon"
    return 0
}

# workroot_require：校验 +（仅默认值）创建 + 复验；成功打印 canonical 并设 WORKROOT_CANON
workroot_require() {
    local cand def canon=""
    def="$(workroot_default)"
    cand="$(workroot_resolve)"
    if [[ "$cand" == "$def" && ! -e "$cand" ]]; then
        if ! mkdir -p -- "$cand" 2>/dev/null; then
            printf '[失败] 工作根不可用：默认工作根无法创建：%s\n' "$cand" >&2
            return 11
        fi
    fi
    canon="$(workroot_validate "$cand")" || return $?
    WORKROOT_CANON="$canon"
    printf '%s\n' "$WORKROOT_CANON"
    return 0
}

# path_within <child> <parent>：严格包含（不含自身），返回 0/1
path_within() {
    local child="${1:-}" parent="${2:-}"
    [[ -n "$child" && -n "$parent" ]] || return 1
    [[ "$child" == /* && "$parent" == /* ]] || return 1
    while [[ "$child" == */ ]]; do child="${child%/}"; done
    while [[ "$parent" == */ ]]; do parent="${parent%/}"; done
    [[ -n "$child" && -n "$parent" ]] || return 1
    [[ "$child" == "$parent" ]] && return 1
    case "$child/" in
        "$parent"/*) return 0 ;;
        *) return 1 ;;
    esac
}

# ---------------------------------------------------------------------------
# 锁：覆盖全部入口 + 子进程继承 + pid 写失败回收（协作式互斥，不防同 UID 伪造）
# ---------------------------------------------------------------------------

workroot_lock_pid_path() {
    printf '%s/pid\n' "${1:-}"
}

_workroot_lock_dir() {
    printf '%s/.phase2-test-lock\n' "${WORKROOT_CANON:-}"
}

workroot_lock() {
    local lock lock_pid pid cur
    LOCK_HELD=0
    LOCK_INHERITED=0
    if [[ -z "${WORKROOT_CANON:-}" ]]; then
        printf '[失败] 未设置 WORKROOT_CANON，不能取锁（先 workroot_require）\n' >&2
        return 31
    fi
    lock="$(_workroot_lock_dir)"
    lock_pid="$(workroot_lock_pid_path "$lock")"
    if [[ -n "${PHASE2_TEST_LOCK_PID:-}" ]]; then
        cur="$(cat -- "$lock/pid" 2>/dev/null)"
        if [[ "$PHASE2_TEST_LOCK_PID" == "$cur" ]]; then
            LOCK_INHERITED=1
            LOCK_HELD=0
            return 0
        fi
    fi
    if ! mkdir -- "$lock" 2>/dev/null; then
        pid="$(cat -- "$lock/pid" 2>/dev/null || printf '未知')"
        printf '[失败] 测试套件已在运行：pid=%s（可能已退出或无权限） 锁=%s\n' "$pid" "$lock" >&2
        printf '        确认无并发进程后执行：rm -rf -- %s\n' "$lock" >&2
        return 31
    fi
    LOCK_HELD=1
    if ! printf '%s\n' "$$" > "$lock_pid" 2>/dev/null; then
        printf '[失败] 锁目录已建，但 pid 写入失败：%s\n' "$lock" >&2
        rm -f -- "$lock_pid" 2>/dev/null
        rmdir -- "$lock_pid" 2>/dev/null
        if rmdir -- "$lock" 2>/dev/null; then
            printf '[失败] 已回收本次创建的锁目录：%s\n' "$lock" >&2
        else
            printf '[警告] 锁目录含未知内容，未回收，请人工检查：%s\n' "$lock" >&2
        fi
        LOCK_HELD=0
        return 32
    fi
    export PHASE2_TEST_LOCK_PID="$$"
    return 0
}

workroot_unlock() {
    local lock lock_pid
    [[ "${LOCK_HELD:-0}" == 1 ]] || return 0
    [[ -n "${WORKROOT_CANON:-}" ]] || return 0
    lock="$(_workroot_lock_dir)"
    lock_pid="$(workroot_lock_pid_path "$lock")"
    if [[ ! -d "$lock" || -L "$lock" ]]; then
        printf '[告警] 锁目录已异常（缺失或是链接），拒绝删除：%s\n' "$lock" >&2
        return 1
    fi
    if [[ ! -f "$lock/pid" || -L "$lock/pid" ]]; then
        printf '[告警] 锁目录结构异常（pid 缺失或非常规文件），拒绝删除：%s\n' "$lock" >&2
        return 1
    fi
    [[ "$(cat -- "$lock/pid" 2>/dev/null)" == "$$" ]] || return 0
    if rm -f -- "$lock/pid"; then :; else
        printf '[告警] 锁释放失败（pid 文件删不掉）：%s\n' "$lock" >&2
        return 1
    fi
    if rmdir -- "$lock"; then
        LOCK_HELD=0
        return 0
    fi
    printf '[告警] 锁目录含未知内容，拒绝递归删除：%s（人工确认后自行删除）\n' "$lock" >&2
    return 1
}

# ---------------------------------------------------------------------------
# 注册表（换行定界；空值与单个 \n 等价）
# ---------------------------------------------------------------------------

_workroot_registry_add() {
    local canon="$1"
    case "${OWNED_DIRS:-}" in
        *$'\n'"$canon"$'\n'*) return 0 ;;
    esac
    OWNED_DIRS="${OWNED_DIRS:-}"$'\n'"$canon"$'\n'
    return 0
}

_workroot_registry_has() {
    local canon="$1"
    case "${OWNED_DIRS:-}" in
        *$'\n'"$canon"$'\n'*) return 0 ;;
        *) return 1 ;;
    esac
}

_workroot_registry_drop() {
    local canon="$1" line out=""
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        [[ "$line" == "$canon" ]] && continue
        out="$out$line"$'\n'
    done <<< "${OWNED_DIRS:-}"
    OWNED_DIRS="$out"
    return 0
}

# ---------------------------------------------------------------------------
# 归属标记：5 行格式，旧 3 行格式按 ACTIVE 计
# ---------------------------------------------------------------------------

# _workroot_marker_load <dir>：0 读到（_WM_L1.._WM_L5），1 不存在，2 读不出/格式异常
_workroot_marker_load() {
    local f="$1/.phase2-test-owned" n
    _WM_L1=""; _WM_L2=""; _WM_L3=""; _WM_L4=""; _WM_L5=""
    if [[ ! -e "$f" && ! -L "$f" ]]; then return 1; fi
    if [[ ! -f "$f" || -L "$f" ]]; then return 2; fi
    n="$(wc -l < "$f" 2>/dev/null)" || return 2
    n="${n//[[:space:]]/}"
    {
        IFS= read -r _WM_L1 || return 2
        IFS= read -r _WM_L2 || return 2
        IFS= read -r _WM_L3 || return 2
        IFS= read -r _WM_L4 || _WM_L4=""
        IFS= read -r _WM_L5 || _WM_L5=""
    } < "$f"
    case "$n" in
        3) [[ -z "$_WM_L4" && -z "$_WM_L5" ]] || return 2 ;;
        5) ;;
        *) return 2 ;;
    esac
    return 0
}

# _workroot_marker_state：由已加载的行给出 ACTIVE / CLEANUP_ALLOWED
_workroot_marker_state() {
    case "${_WM_L4:-}" in
        "") printf 'ACTIVE\n' ;;
        state=ACTIVE) printf 'ACTIVE\n' ;;
        state=CLEANUP_ALLOWED) printf 'CLEANUP_ALLOWED\n' ;;
        *) return 1 ;;
    esac
}

# _workroot_marker_owned：前 3 行归属匹配
_workroot_marker_owned() {
    local canon="$1"
    [[ "${_WM_L1:-}" == "phase2-tests" ]] || return 1
    [[ "${_WM_L2:-}" == "${WORKROOT_CANON:-}" ]] || return 1
    [[ "${_WM_L3:-}" == "$canon" ]] || return 1
    return 0
}

# _workroot_marker_text <canon> <state> <created>：打印 5 行
_workroot_marker_text() {
    printf 'phase2-tests\n%s\n%s\nstate=%s\ncreated=%s\n' \
        "${WORKROOT_CANON:-}" "$1" "$2" "$3"
}

_workroot_now_utc() {
    date -u +%Y%m%dT%H%M%SZ 2>/dev/null || printf '19700101T000000Z\n'
}

owned_dir_marker_tmp() {
    local dir="${1:-}" tmp
    tmp="$(mktemp -- "$dir/.phase2-test-owned.tmp.XXXXXX" 2>/dev/null)" || return 14
    printf '%s\n' "$tmp"
    return 0
}

# _workroot_marker_publish <canon> <state> <created>：mktemp + 写 + 回读 + ln 无覆盖
_workroot_marker_publish() {
    local canon="$1" state="$2" created="$3" tmp expect got
    tmp="$(owned_dir_marker_tmp "$canon")" || return 14
    expect="$(_workroot_marker_text "$canon" "$state" "$created")"
    if ! printf '%s\n' "$expect" > "$tmp" 2>/dev/null; then
        rm -f -- "$tmp" 2>/dev/null
        return 14
    fi
    got="$(cat -- "$tmp" 2>/dev/null)"
    if [[ "$got" != "$expect" || "$(wc -l < "$tmp" 2>/dev/null | tr -d '[:space:]')" != 5 ]]; then
        rm -f -- "$tmp" 2>/dev/null
        return 14
    fi
    if ln -- "$tmp" "$canon/.phase2-test-owned" 2>/dev/null; then
        rm -f -- "$tmp" 2>/dev/null
        return 0
    fi
    # 发布冲突：只有「重读出的正式标记与本进程应写内容完全一致」才幂等放行
    if _workroot_marker_load "$canon" && [[ "$(_workroot_marker_text "$canon" "${_WM_L4#state=}" "${_WM_L5#created=}")" == "$expect" ]]; then
        rm -f -- "$tmp" 2>/dev/null
        return 0
    fi
    rm -f -- "$tmp" 2>/dev/null
    return 10
}

# ---------------------------------------------------------------------------
# 登记 / 授权 / 状态转换 / 删除
# ---------------------------------------------------------------------------

_workroot_reject() {
    printf '[拒绝] %s\n' "$*" >&2
    return 10
}

owned_dir_register() {
    local dir="${1:-}" canon base st state created
    [[ -n "$dir" && "$dir" == /* ]] || { _workroot_reject "目录参数为空或不是绝对路径"; return 10; }
    [[ ! -L "$dir" ]] || { _workroot_reject "目录本身是符号链接：$dir"; return 10; }
    canon="$( cd -- "$dir" 2>/dev/null && pwd -P )" || { _workroot_reject "无法规范化目录：$dir"; return 10; }
    path_within "$canon" "${WORKROOT_CANON:-}" || { _workroot_reject "目录不在工作根之下：$canon"; return 10; }
    base="${canon##*/}"
    case "$base" in
        regression.*|.tar-test.*|negative-selftest.*) : ;;
        *) _workroot_reject "目录名不属于允许族（regression.* / .tar-test.* / negative-selftest.*）：$base"; return 10 ;;
    esac
    [[ "$canon" != "${WORKROOT_CANON:-}" ]] || { _workroot_reject "不能登记工作根本身"; return 10; }

    if _workroot_marker_load "$canon"; then
        st=0
    else
        st=$?
    fi
    if [[ $st -eq 0 ]]; then
        _workroot_marker_owned "$canon" || { _workroot_reject "既有标记归属不符，拒绝认领：$canon"; return 10; }
        state="$(_workroot_marker_state)" || { _workroot_reject "既有标记状态行非法：$canon"; return 10; }
        if _workroot_registry_has "$canon"; then
            return 0
        fi
        _workroot_reject "目录已存在合法标记但不是本进程登记的（历史目录只能走 crossrun）：$canon"
        return 10
    fi
    [[ $st -eq 1 ]] || { _workroot_reject "既有标记读不出或行数异常：$canon"; return 10; }

    _workroot_registry_add "$canon"
    created="$(_workroot_now_utc)"
    _workroot_marker_publish "$canon" "ACTIVE" "$created"
    st=$?
    if [[ $st -eq 0 ]]; then
        return 0
    fi
    if [[ $st -eq 10 ]]; then
        _workroot_registry_drop "$canon"
        _workroot_reject "发布标记时发现他人内容，已撤销本次登记：$canon"
        return 10
    fi
    # 14：已登记、但标记没写成；保留登记（回收权来自注册表）
    return 14
}

# _workroot_shape_ok <canon>：①②③④⑤⑥ + keep 检查（⑦）
_workroot_shape_ok() {
    local canon="$1" base
    [[ -n "$canon" && "$canon" == /* ]] || return 1
    [[ ! -L "$canon" ]] || return 1
    path_within "$canon" "${WORKROOT_CANON:-}" || return 1
    base="${canon##*/}"
    case "$base" in
        regression.*|.tar-test.*|negative-selftest.*) : ;;
        *) return 1 ;;
    esac
    [[ "$canon" != "${WORKROOT_CANON:-}" ]] || return 1
    return 0
}

# _workroot_authorized_rollback <canon>：crossrun 回滚授权（不查账本、不查 keep）
_workroot_authorized_rollback() {
    local canon="$1" state
    _workroot_shape_ok "$canon" || return 1
    _workroot_marker_load "$canon" || return 1
    _workroot_marker_owned "$canon" || return 1
    state="$(_workroot_marker_state)" || return 1
    [[ "$state" == "CLEANUP_ALLOWED" ]] || return 1
    return 0
}

owned_dir_authorized() {
    local dir="${1:-}" mode="${2:-inproc}" canon state rc
    [[ -n "$dir" && "$dir" == /* ]] || return 10
    [[ ! -L "$dir" ]] || return 10
    canon="$( cd -- "$dir" 2>/dev/null && pwd -P )" || return 10
    _workroot_shape_ok "$canon" || return 10
    if [[ -e "$canon/.phase2-test-keep" || -L "$canon/.phase2-test-keep" ]]; then
        _workroot_reject "存在 keep 标记，拒绝删除：$canon"
        return 10
    fi
    case "$mode" in
        crossrun)
            _workroot_marker_load "$canon" || { _workroot_reject "缺少可读的正式标记：$canon"; return 10; }
            _workroot_marker_owned "$canon" || { _workroot_reject "标记归属不符：$canon"; return 10; }
            state="$(_workroot_marker_state)" || { _workroot_reject "标记状态行非法：$canon"; return 10; }
            [[ "$state" == "CLEANUP_ALLOWED" ]] || { _workroot_reject "标记不是 CLEANUP_ALLOWED：$canon"; return 10; }
            workroot_pending_has "$canon"
            rc=$?
            [[ $rc -eq 0 ]] || { _workroot_reject "账本没有 A 记录（rc=$rc）：$canon"; return 10; }
            workroot_busy_has "$canon"
            rc=$?
            [[ $rc -eq 1 ]] || { _workroot_reject "账本仍有 B 记录或读不出（rc=$rc）：$canon"; return 10; }
            return 0
            ;;
        inproc)
            _workroot_registry_has "$canon" || { _workroot_reject "目录未登记（不在本进程已登记集合）：$canon"; return 10; }
            if _workroot_marker_load "$canon"; then
                _workroot_marker_owned "$canon" || { _workroot_reject "标记归属不符：$canon"; return 10; }
                _workroot_marker_state >/dev/null || { _workroot_reject "标记状态行非法：$canon"; return 10; }
            fi
            return 0
            ;;
        *)
            _workroot_reject "未知授权模式：$mode"
            return 10
            ;;
    esac
}

# owned_dir_set_state <dir> <state> <mode>：mktemp + 写 5 行 + 回读 + mv（唯一状态改写实现）
owned_dir_set_state() {
    local dir="${1:-}" want="${2:-}" mode="${3:-inproc}" canon cur created tmp expect got
    case "$want" in
        ACTIVE|CLEANUP_ALLOWED) : ;;
        *) return 10 ;;
    esac
    canon="$( cd -- "$dir" 2>/dev/null && pwd -P )" || return 10
    if [[ "$mode" == "crossrun" ]]; then
        # 启动清理的回滚：形状 + 归属 + 当前 CLEANUP_ALLOWED，不查账本、不查 keep
        _workroot_authorized_rollback "$canon" || { _workroot_reject "回滚授权不成立：$dir"; return 10; }
        [[ "$want" == "ACTIVE" ]] || { _workroot_reject "crossrun 只允许回退 ACTIVE：$dir"; return 10; }
    else
        owned_dir_authorized "$dir" inproc || return 10
    fi
    if ! _workroot_marker_load "$canon"; then
        # 标记缺失：没有状态可转（登记已成立，删除权在注册表）
        return 0
    fi
    _workroot_marker_owned "$canon" || { _workroot_reject "标记归属不符：$canon"; return 10; }
    cur="$(_workroot_marker_state)" || { _workroot_reject "标记状态行非法：$canon"; return 10; }
    [[ "$cur" == "$want" ]] && return 0
    if [[ "$want" == "ACTIVE" ]]; then
        [[ "$cur" == "CLEANUP_ALLOWED" ]] || return 10
    fi
    created="${_WM_L5#created=}"
    tmp="$(owned_dir_marker_tmp "$canon")" || return 14
    expect="$(_workroot_marker_text "$canon" "$want" "$created")"
    if ! printf '%s\n' "$expect" > "$tmp" 2>/dev/null; then
        rm -f -- "$tmp" 2>/dev/null
        return 14
    fi
    got="$(cat -- "$tmp" 2>/dev/null)"
    if [[ "$got" != "$expect" ]]; then
        rm -f -- "$tmp" 2>/dev/null
        return 14
    fi
    if ! mv -f -- "$tmp" "$canon/.phase2-test-owned" 2>/dev/null; then
        rm -f -- "$tmp" 2>/dev/null
        return 14
    fi
    return 0
}

mark_cleanup_allowed() {
    local dir="${1:-}" canon
    owned_dir_authorized "$dir" inproc || return 10
    canon="$( cd -- "$dir" 2>/dev/null && pwd -P )" || return 10
    if ! _workroot_marker_load "$canon"; then
        return 0
    fi
    _workroot_marker_owned "$canon" || { _workroot_reject "标记归属不符：$canon"; return 10; }
    _workroot_marker_state >/dev/null || { _workroot_reject "标记状态行非法：$canon"; return 10; }
    owned_dir_set_state "$dir" "CLEANUP_ALLOWED" "inproc"
}

mark_active() {
    local dir="${1:-}" mode="${2:-inproc}"
    owned_dir_set_state "$dir" "ACTIVE" "$mode"
}

cleanup_owned_dir() {
    local dir="${1:-}" mode="${2:-inproc}" canon
    case "$dir" in
        *'*'*|*'?'*|*'['*|*']'*)
            printf '[拒绝] 参数含通配符，清理函数只接受单个明确路径：%s\n' "$dir" >&2
            return 10
            ;;
    esac
    canon="$( cd -- "$dir" 2>/dev/null && pwd -P )" || {
        printf '[拒绝] 无法规范化目录：%s\n' "$dir" >&2
        return 10
    }
    owned_dir_authorized "$canon" "$mode" || return 10
    printf '[清理] 目标=%s\n' "$canon" >&2
    if ! rm -rf -- "$canon"; then
        printf '[失败] 删除失败：%s\n' "$canon" >&2
        return 20
    fi
    if [[ -e "$canon" || -L "$canon" ]]; then
        printf '[失败] 删除后仍存在：%s\n' "$canon" >&2
        return 20
    fi
    if ! workroot_pending_drop "$canon"; then
        printf '[告警] 账本记录未能撤销（目录已删，下次 prune 会剔除）\n' >&2
    fi
    _workroot_registry_drop "$canon"
    return 0
}

# ---------------------------------------------------------------------------
# 账本：A（已批准删除）/ B（删除进行中）
# ---------------------------------------------------------------------------

_workroot_ledger_path() {
    printf '%s/.phase2-test-pending\n' "${WORKROOT_CANON:-}"
}

_workroot_canon_ok() {
    local canon="${1:-}"
    [[ -n "$canon" && "$canon" == /* ]] || return 1
    [[ "$canon" =~ ^/[A-Za-z0-9_./-]+$ ]] || return 1
    return 0
}

# _workroot_ledger_check：0 可用；1 不存在（视为空账本）；2 不可用
_workroot_ledger_check() {
    local f="$1" line
    if [[ ! -e "$f" && ! -L "$f" ]]; then return 1; fi
    if [[ ! -f "$f" || -L "$f" ]]; then return 2; fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" ]] && continue
        case "$line" in
            "A "*|"B "*) _workroot_canon_ok "${line#??}" || return 2 ;;
            *) return 2 ;;
        esac
    done < "$f"
    return 0
}

_workroot_has_line() {
    local f="$1" line="$2" rc
    if [[ ! -e "$f" && ! -L "$f" ]]; then return 1; fi
    if [[ ! -f "$f" || -L "$f" ]]; then return 2; fi
    grep -Fxq -- "$line" "$f" 2>/dev/null
    rc=$?
    case "$rc" in
        0) return 0 ;;
        1) return 1 ;;
        *) return 2 ;;
    esac
}

workroot_pending_has() {
    _workroot_has_line "$(_workroot_ledger_path)" "A ${1:-}"
}

workroot_busy_has() {
    _workroot_has_line "$(_workroot_ledger_path)" "B ${1:-}"
}

_workroot_add_line() {
    local canon="$1" kind="$2" f rc
    _workroot_canon_ok "$canon" || {
        printf '[拒绝] 删除凭据参数不合法（空/相对/含非法字符）：%s\n' "$canon" >&2
        return 10
    }
    [[ -n "${WORKROOT_CANON:-}" ]] || {
        printf '[拒绝] 未设置 WORKROOT_CANON，无法写账本\n' >&2
        return 10
    }
    f="$(_workroot_ledger_path)"
    if [[ "$kind" == "A" ]]; then
        workroot_pending_has "$canon"
    else
        workroot_busy_has "$canon"
    fi
    rc=$?
    [[ $rc -eq 0 ]] && return 0
    [[ $rc -eq 2 ]] && {
        printf '[拒绝] 账本读不出，不能确认 %s 凭据是否存在：%s\n' "$kind" "$canon" >&2
        return 10
    }
    if ! printf '%s %s\n' "$kind" "$canon" >> "$f" 2>/dev/null; then
        printf '[拒绝] 账本写入失败，凭据 %s 未能记录：%s\n' "$kind" "$canon" >&2
        return 10
    fi
    return 0
}

workroot_pending_add() {
    _workroot_add_line "${1:-}" "A"
}

workroot_busy_add() {
    _workroot_add_line "${1:-}" "B"
}

workroot_pending_drop() {
    local canon="${1:-}" f tmp line
    _workroot_canon_ok "$canon" || return 0
    [[ -n "${WORKROOT_CANON:-}" ]] || return 14
    f="$(_workroot_ledger_path)"
    if [[ ! -e "$f" && ! -L "$f" ]]; then return 0; fi
    [[ -f "$f" && ! -L "$f" ]] || return 14
    tmp="$(mktemp -- "${WORKROOT_CANON:-}/.phase2-test-pending.tmp.XXXXXX" 2>/dev/null)" || return 14
    if ! : > "$tmp"; then rm -f -- "$tmp" 2>/dev/null; return 14; fi
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        [[ "$line" == "A $canon" || "$line" == "B $canon" ]] && continue
        if ! printf '%s\n' "$line" >> "$tmp"; then
            rm -f -- "$tmp" 2>/dev/null
            return 14
        fi
    done < "$f"
    if ! LC_ALL=C sort -o "$tmp" "$tmp" 2>/dev/null; then
        rm -f -- "$tmp" 2>/dev/null
        return 14
    fi
    if ! mv -f -- "$tmp" "$f" 2>/dev/null; then
        rm -f -- "$tmp" 2>/dev/null
        return 14
    fi
    return 0
}

workroot_pending_prune() {
    local f tmp line kind canon keep
    [[ -n "${WORKROOT_CANON:-}" ]] || return 14
    f="$(_workroot_ledger_path)"
    if [[ ! -e "$f" && ! -L "$f" ]]; then return 0; fi
    _workroot_ledger_check "$f"
    case $? in
        0) : ;;
        *) return 14 ;;
    esac
    tmp="$(mktemp -- "${WORKROOT_CANON:-}/.phase2-test-prune.tmp.XXXXXX" 2>/dev/null)" || return 14
    if ! : > "$tmp"; then rm -f -- "$tmp" 2>/dev/null; return 14; fi
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        kind="${line%% *}"
        canon="${line#* }"
        keep=1
        if [[ ! -e "$canon" && ! -L "$canon" ]]; then
            keep=0                                  # 目录已消失：记录留着也没用
        elif [[ "$kind" == "A" ]]; then
            if _workroot_marker_load "$canon"; then
                if _workroot_marker_owned "$canon"; then
                    case "$(_workroot_marker_state 2>/dev/null)" in
                        CLEANUP_ALLOWED) keep=1 ;;
                        ACTIVE) keep=0 ;;
                        *) keep=1 ;;
                    esac
                else
                    keep=1
                fi
            else
                keep=1                              # 读不出/无法判定 → 保守保留
            fi
        fi
        if [[ $keep -eq 1 ]]; then
            if ! printf '%s\n' "$line" >> "$tmp"; then
                rm -f -- "$tmp" 2>/dev/null
                return 14
            fi
        fi
    done < "$f"
    if ! LC_ALL=C sort -o "$tmp" "$tmp" 2>/dev/null; then
        rm -f -- "$tmp" 2>/dev/null
        return 14
    fi
    if ! mv -f -- "$tmp" "$f" 2>/dev/null; then
        rm -f -- "$tmp" 2>/dev/null
        return 14
    fi
    return 0
}

# ---------------------------------------------------------------------------
# 启动清理：枚举三族候选，逐个 crossrun
# ---------------------------------------------------------------------------

workroot_cleanup_leftovers() {
    local d rc drop_ok
    if [[ "${LOCK_HELD:-0}" != 1 && "${LOCK_INHERITED:-0}" != 1 ]]; then
        printf '[拒绝] 启动清理必须先持有工作根锁\n' >&2
        return 31
    fi
    if [[ -z "${WORKROOT_CANON:-}" ]]; then
        printf '[拒绝] 启动清理需要 WORKROOT_CANON\n' >&2
        return 31
    fi
    STARTUP_CLEAN_WARN=0
    if ! workroot_pending_prune; then
        printf '[告警] 删除账本不可用，本次跳过全部自动清理\n' >&2
        STARTUP_CLEAN_WARN=$((STARTUP_CLEAN_WARN + 1))
        return 0
    fi
    for d in "${WORKROOT_CANON:-}"/regression.* "${WORKROOT_CANON:-}"/.tar-test.* "${WORKROOT_CANON:-}"/negative-selftest.*; do
        if [[ ! -e "$d" && ! -L "$d" ]]; then continue; fi
        # 不能写成 if cleanup_owned_dir …; then continue; fi —— 失败分支下 $? 会被 if 清成 0
        cleanup_owned_dir "$d" crossrun
        rc=$?
        [[ $rc -eq 0 ]] && continue
        if [[ $rc -eq 20 ]]; then
            if workroot_pending_drop "$d"; then drop_ok=1; else drop_ok=0; fi
            # 撤销失败时不能回退标记：A 行仍在，若标记也回 ACTIVE，下一轮 prune 会按
            # 「ACTIVE 的 A 行」把整行剔掉，「下次启动仍会重试删除」就永远不成立。
            # 冻结矩阵（§5.6 启动清理撤销矩阵）：失败/失败 → 会重试。
            if [[ $drop_ok -eq 0 ]]; then
                printf '[严重] 账本未能撤销，下次启动仍会重试删除：%s\n' "$d" >&2
                printf '[严重] 二选一：\n' >&2
                printf '       ① 保留现场：从 %s/.phase2-test-pending 删掉这一整行（精确匹配，勿用正则）\n' "${WORKROOT_CANON:-}" >&2
                printf '          A %s\n' "$d" >&2
                printf '       ② 不再需要现场：rm -rf -- %s\n' "$d" >&2
            elif mark_active "$d" crossrun; then
                printf '[告警] 删除失败，凭据已撤销并回退 ACTIVE：%s\n' "$d" >&2
            else
                printf '[告警] 状态回滚失败，但账本已撤销，跨轮次不会删：%s\n' "$d" >&2
            fi
        fi
        case "$rc" in
            10) printf '[跳过] %s（缺 CLEANUP_ALLOWED / 账本 A 行，或仍有 busy 记录；保留待人工处理）\n' "$d" >&2 ;;
            20) printf '[告警] %s（删除失败，保留）\n' "$d" >&2
                STARTUP_CLEAN_WARN=$((STARTUP_CLEAN_WARN + 1)) ;;
            *)  printf '[告警] %s（未知返回码 %s）\n' "$d" "$rc" >&2
                STARTUP_CLEAN_WARN=$((STARTUP_CLEAN_WARN + 1)) ;;
        esac
    done
    return 0
}

# ---------------------------------------------------------------------------
# 退出码映射 / 独立脚本尾部
# ---------------------------------------------------------------------------

workroot_exit_code_map() {
    case "${1:-}" in
        0)      printf '%s\n' "${2:-0}" ;;
        10|14)  printf '10\n' ;;
        20)     printf '20\n' ;;
        30)     printf '30\n' ;;
        *)      printf '20\n' ;;
    esac
    return 0
}

workroot_script_exit() {
    local ws="$1" orig="$2" clean fin
    if [[ -z "$ws" ]]; then
        clean=10
    elif [[ ! -e "$ws" && ! -L "$ws" ]]; then
        clean=0
    elif cleanup_owned_dir "$ws" inproc; then
        clean=0
    else
        clean=$?
    fi
    if ! workroot_unlock; then
        printf '[告警] 锁释放失败（下次运行可能返回 31）\n' >&2
    fi
    fin="$(workroot_exit_code_map "$clean" "$orig")"
    printf '[结束] 原始退出码=%s\n' "$orig" >&2
    printf '[结束] 清理退出码=%s\n' "$clean" >&2
    printf '[结束] 最终退出码=%s\n' "$fin" >&2
    if [[ -e "$ws" || -L "$ws" ]]; then
        printf '[结束] 现场=保留 %s\n' "$ws" >&2
        printf '[结束] 临时目录未清理，请人工删除：%s\n' "$ws" >&2
    else
        printf '[结束] 现场=已删除\n' >&2
    fi
    exit "$fin"
}

# ---------------------------------------------------------------------------
# 证据 meta（原子、不覆盖）
# ---------------------------------------------------------------------------

write_meta_tmp() {
    local dst="${1:-}" tmp
    tmp="$(mktemp -- "$dst/.meta.txt.tmp.XXXXXX" 2>/dev/null)" || return 30
    printf '%s\n' "$tmp"
    return 0
}

write_meta() {
    local dst="${1:-}" root="$2" workspace="$3" fail_count="$4" rc="$5" keep="$6" cp_rc="$7"
    local base stem utc suffix label tmp
    if [[ ! -d "$dst" ]]; then return 30; fi
    if [[ -e "$dst/meta.txt" || -L "$dst/meta.txt" ]]; then return 30; fi
    base="${dst##*/}"
    [[ "$base" =~ ^(.*)-([A-Za-z0-9]{6})$ ]] || return 30
    stem="${BASH_REMATCH[1]}"
    utc="${stem##*-}"
    stem="${stem%-*}"
    suffix="${stem##*-}"
    label="${stem%-*}"
    [[ "$label" =~ ^[A-Za-z0-9._-]+$ ]] || return 30
    case "$suffix" in fail|error|keep) : ;; *) return 30 ;; esac
    [[ "$utc" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || return 30
    tmp="$(write_meta_tmp "$dst")" || return 30
    if ! {
        printf 'root=%s\n' "$root"
        printf 'workspace=%s\n' "$workspace"
        printf 'fail_count=%s\n' "$fail_count"
        printf 'rc=%s\n' "$rc"
        printf 'keep=%s\n' "$keep"
        printf 'cp_rc=%s\n' "$cp_rc"
        printf 'label=%s\n' "$label"
        printf 'suffix=%s\n' "$suffix"
        printf 'utc=%s\n' "$utc"
    } > "$tmp" 2>/dev/null; then
        rm -f -- "$tmp" 2>/dev/null
        return 30
    fi
    if [[ ! -s "$tmp" ]]; then
        rm -f -- "$tmp" 2>/dev/null
        return 30
    fi
    if ln -- "$tmp" "$dst/meta.txt" 2>/dev/null; then
        rm -f -- "$tmp" 2>/dev/null
        return 0
    fi
    rm -f -- "$tmp" 2>/dev/null
    return 30
}

# shellcheck shell=bash
# =============================================================================
# Linux 适配层：identity（M2-3 批 2，B 组 7 函数）
# 契约：2026.12.27.M2-1.md §2.1（通用规则）/ §2.3（B 组）；设计：M2-3-实施设计.md §3.2
#
# 约定（逐条对应冻结条款）：
#   1. 查询类：0 = 成功；1 = 能确定的否定（**仅** user_exists / group_exists 两个
#      布尔类，§2.1 第 3 条）；2 = 无法判定（命令缺失、参数为空、解析失败）。
#   2. 变更类：原样返回底层 rc，不折叠成 0/1（§2.1 第 2 条）。
#   3. 不写 Manifest、不判断「是否本次创建」、不改已存在账户的属组/shell（§2.3 冻结）。
#   4. stdout 只放值；不打印进度文案，调用方负责用户可见输出与失败处置。
# =============================================================================

# 用户是否存在：0=存在；1=不存在；2=无法判定
linux_identity_user_exists() {
    local u="${1:-}" rc=0
    [[ -n "$u" ]] || return 2
    id "$u" >/dev/null 2>&1 || rc=$?
    case "$rc" in
        0) return 0 ;;
        1) return 1 ;;
        *) return 2 ;;
    esac
}

# 组是否存在：0=存在；1=不存在；2=无法判定
# getent 的 rc 2 = 「键不存在」（能确定的否定）；rc 1 = 数据库不可用（无法判定）
linux_identity_group_exists() {
    local g="${1:-}" rc=0
    [[ -n "$g" ]] || return 2
    getent group "$g" >/dev/null 2>&1 || rc=$?
    case "$rc" in
        0) return 0 ;;
        2) return 1 ;;
        *) return 2 ;;
    esac
}

# 创建系统组：原样透传 rc
linux_identity_create_group() {
    local g="${1:-}"
    [[ -n "$g" ]] || return 2
    groupadd "$g"
}

# 创建系统用户：原样透传 rc；入参顺序 <user> <group> <shell>（§2.3）
linux_identity_create_system_user() {
    local u="${1:-}" g="${2:-}" sh="${3:-}"
    [[ -n "$u" && -n "$g" && -n "$sh" ]] || return 2
    useradd --no-create-home --shell "$sh" --gid "$g" "$u"
}

# 删除用户：原样透传 rc（「是否该删」由调用方的 Manifest/所有权校验决定）
linux_identity_delete_user() {
    local u="${1:-}"
    [[ -n "$u" ]] || return 2
    userdel "$u"
}

# 删除系统组：原样透传 rc（守卫同 delete_user）
linux_identity_delete_group() {
    local g="${1:-}"
    [[ -n "$g" ]] || return 2
    groupdel "$g"
}

# 用户主组名：0 + stdout 单行组名；无法判定 2
linux_identity_group_for_user() {
    local u="${1:-}" out=""
    [[ -n "$u" ]] || return 2
    out="$(id -gn "$u" 2>/dev/null)" || return 2
    out="${out%%$'\n'*}"
    [[ -n "$out" ]] || return 2
    case "$out" in
        *[[:space:]]*) return 2 ;;
    esac
    printf '%s\n' "$out"
}

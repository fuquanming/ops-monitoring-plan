# shellcheck shell=bash
# =============================================================================
# Linux 适配层：filesystem / permissions（M2-3 批 3，C 组 5 函数）
# 契约：2026.12.27.M2-1.md §2.1（通用规则）/ §2.4（C 组）；D1 见实施设计 §0.1
# 设计：M2-3-实施设计.md §3.3
#
# 约定（逐条对应冻结条款）：
#   1. 查询类（mode / owner）：成功 0 + stdout 单值；底层失败回 2 且 stdout 为空，
#      不输出伪值（禁止 unknown / 空串当成功，§2.1 第 3 条）。
#   2. 变更类（chmod / chown / install_file）：原样返回底层 rc，不折叠成 0/1
#      （§2.1 第 2 条）。
#   3. 失败策略留在调用方（§2.4 冻结）：unit / config / secrets = fatal；
#      共享目录权限 = warn 继续。此处只回 rc，不做「该不该继续」的判断。
#   4. 属主取 lstat 语义：`stat -c '%u:%g'` 不带 -L，符号链接返回链接自身属主
#      而不是目标属主（§0.1 契约细化）。
#   5. stdout 只放值；不打印进度文案，调用方负责用户可见输出。
# =============================================================================

# 权限位：0 + stdout 八进制位（例 600）；stat 失败或输出非八进制 → 2
linux_fs_mode() {
    local p="${1:-}" out=""
    [[ -n "$p" ]] || return 2
    out="$(stat -c '%a' "$p" 2>/dev/null)" || return 2
    out="${out%%$'\n'*}"
    [[ -n "$out" ]] || return 2
    case "$out" in
        *[!0-7]*) return 2 ;;
    esac
    printf '%s\n' "$out"
}

# 属主：0 + stdout uid:gid（例 0:0）；stat 失败或输出非 uid:gid → 2
linux_fs_owner() {
    local p="${1:-}" out=""
    [[ -n "$p" ]] || return 2
    out="$(stat -c '%u:%g' "$p" 2>/dev/null)" || return 2
    out="${out%%$'\n'*}"
    [[ "$out" =~ ^[0-9]+:[0-9]+$ ]] || return 2
    printf '%s\n' "$out"
}

# 设置权限位：原样透传 chmod 的 rc
linux_fs_chmod() {
    local mode="${1:-}" p="${2:-}"
    [[ -n "$mode" && -n "$p" ]] || return 2
    chmod "$mode" "$p"
}

# 设置属主/属组：原样透传 chown 的 rc（phase2 当前无调用点，接口按 §2.4 预留）
linux_fs_chown() {
    local owner="${1:-}" p="${2:-}"
    [[ -n "$owner" && -n "$p" ]] || return 2
    chown "$owner" "$p"
}

# 按模式安装单文件：原样透传 install 的 rc
# 参数：<mode> <src> <dst> [install 选项...]
linux_fs_install_file() {
    local mode="${1:-}" src="${2:-}" dst="${3:-}"
    [[ -n "$mode" && -n "$src" && -n "$dst" ]] || return 2
    shift 3
    install -m "$mode" "$@" "$src" "$dst"
}

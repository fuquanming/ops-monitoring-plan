# shellcheck shell=bash
# =============================================================================
# Linux 适配层：path / symlink（M2-3 批 4，D 组 6 函数）
# 契约：2026.12.27.M2-1.md §2.1（通用规则）/ §2.5（D 组）；实施设计 §3.4 / §0.8
#
# 约定（逐条对应冻结条款，改任一条都要同步 M2-1 §2.5）：
#   1. 不 die、不 exit（§2.1 第 1 条）；诊断信息走 stderr，stdout 只放值。
#   2. realpath 的 -e 与 -m 必须分开，不得互替（§2.5 冻结）；失败一律 2，不用 1。
#   3. is_symlink 是布尔类：0 = 是符号链接（含悬空）；1 = 不存在或存在但不是链接。
#      悬空链接指向的目标是否有效由调用方判定，Adapter 不判断（§2.5 末注）。
#   4. ensure 不用 ln -f / -sfn：已存在且指向同一目标 = 幂等成功 0；
#      指向他处或同名非链接 = fail-closed 1，绝不复用「覆盖」语义（§2.5 冻结）。
#   5. remove_exact 固定顺序 is_symlink → readlink → 比较 → rm -- → 复核，
#      不复用跨语句的旧值；返回码只有 0/1，不新增码（M2-1:366/367）。
#   6. 竞态窗口客观存在，本文件只缩小不消除：rm -- 是按路径 unlink 目录项，
#      不跟随、不递归、不写穿；窗口内被替换的对象会被删掉（实施设计 §0.8 第 4 条）。
# =============================================================================

# 规范化「已存在」路径：0 + 绝对路径；realpath -e 失败（不存在/不可达）→ 2
linux_path_realpath_existing() {
    local p="${1:-}" out=""
    [[ -n "$p" ]] || { printf 'linux_path_realpath_existing：路径为空\n' >&2; return 2; }
    out="$(realpath -e -- "$p" 2>/dev/null)" || {
        printf 'linux_path_realpath_existing：realpath -e 失败（路径不存在或不可解析）：%s\n' "$p" >&2
        return 2
    }
    printf '%s\n' "$out"
}

# 规范化「可能不存在」的路径：0 + 绝对路径；realpath -m 失败 → 2
# 不得用 -m 顶替 -e：-m 对不存在的路径也返回成功，会吞掉存在性语义（§2.5）
linux_path_realpath_missing() {
    local p="${1:-}" out=""
    [[ -n "$p" ]] || { printf 'linux_path_realpath_missing：路径为空\n' >&2; return 2; }
    out="$(realpath -m -- "$p" 2>/dev/null)" || {
        printf 'linux_path_realpath_missing：realpath -m 失败：%s\n' "$p" >&2
        return 2
    }
    printf '%s\n' "$out"
}

# 是否符号链接：0 = 是（含悬空）；1 = 不存在，或存在但不是符号链接
linux_path_is_symlink() {
    [[ -L "${1:-}" ]]
}

# 目标可达性（P2-1，G4 审计）：0 = 可达（实体存在）；1 = 不可达（不存在/悬空）；2 = 空入参
# 私有辅助（下划线前缀）：不属于 §2.5 D 组公开契约，仅供 ensure 判定悬空使用。
# 只判「目标」不判「链接」：判链接是否还在会误杀「处理期间链接被删除」的时序（⑨m）。
_linux_path_target_reachable() {
    local t="${1:-}"
    [[ -n "$t" ]] || { printf '_linux_path_target_reachable：目标为空\n' >&2; return 2; }
    [[ -e "$t" ]] && return 0
    return 1
}

# 读取链接目标：0 + 一行目标；读不到（不是链接/不存在/无权限）→ 2
linux_path_readlink() {
    local p="${1:-}" out=""
    [[ -n "$p" ]] || { printf 'linux_path_readlink：路径为空\n' >&2; return 2; }
    out="$(readlink -- "$p" 2>/dev/null)" || {
        printf 'linux_path_readlink：readlink 失败（不存在或不是符号链接）：%s\n' "$p" >&2
        return 2
    }
    printf '%s\n' "$out"
}

# 创建/确认符号链接（fail-closed）：<link> <target>
#   已存在且指向同一目标 → 0（幂等，不重复创建）
#   已存在但指向他处     → 1（拒绝覆盖；绝不调用 ln -f）
#   同名普通文件/目录    → 1（拒绝覆盖）
#   不存在               → ln -s（无 -f）；失败原样 1
linux_path_symlink_ensure() {
    local link="${1:-}" target="${2:-}" actual=""
    [[ -n "$link" && -n "$target" ]] || {
        printf 'linux_path_symlink_ensure：参数为空（link=%s target=%s）\n' "$link" "$target" >&2
        return 1
    }
    if linux_path_is_symlink "$link"; then
        actual="$(linux_path_readlink "$link")" || {
            printf 'linux_path_symlink_ensure：已存在链接但读不到目标：%s\n' "$link" >&2
            return 1
        }
        if [[ "$actual" == "$target" ]]; then
            # 文本目标相同还不够：目标不可达（悬空链接）必须 fail-closed
            # （M2-1 §2.5「linux_path_symlink_ensure」行的悬空口径）
            if _linux_path_target_reachable "$target" 2>/dev/null; then
                printf 'linux_path_symlink_ensure：已存在且指向同一目标，按幂等成功处理：%s → %s\n' "$link" "$actual" >&2
                return 0
            fi
            printf 'linux_path_symlink_ensure：已存在同名链接但目标不可达（悬空），按 fail-closed 拒绝：%s → %s\n' \
                "$link" "$actual" >&2
            return 1
        fi
        printf 'linux_path_symlink_ensure：已存在指向其它目标的链接，拒绝覆盖：%s（现有 %s，期望 %s）\n' \
            "$link" "$actual" "$target" >&2
        return 1
    fi
    if [[ -e "$link" ]]; then
        printf 'linux_path_symlink_ensure：已存在同名普通文件或目录，拒绝覆盖：%s\n' "$link" >&2
        return 1
    fi
    ln -s -- "$target" "$link" 2>/dev/null || {
        printf 'linux_path_symlink_ensure：创建符号链接失败：%s → %s\n' "$link" "$target" >&2
        return 1
    }
    printf 'linux_path_symlink_ensure：已创建符号链接：%s → %s\n' "$link" "$target" >&2
}

# 仅在「当前确实是期望目标的链接」时删除：<link> <expected-target>
#   不存在                    → 0（不存在也视为成功）
#   存在但不是符号链接        → 1（目标不符，拒绝删除）
#   是链接但目标不等于期望值  → 1（拒绝删除）
#   删除失败 / 删除后又出现   → 1（复核不一致）
linux_path_symlink_remove_exact() {
    local link="${1:-}" expected="${2:-}" actual=""
    [[ -n "$link" && -n "$expected" ]] || {
        printf 'linux_path_symlink_remove_exact：参数为空（link=%s expected=%s）\n' "$link" "$expected" >&2
        return 1
    }
    if ! linux_path_is_symlink "$link"; then
        if [[ -e "$link" ]]; then
            printf 'linux_path_symlink_remove_exact：存在但不是符号链接，拒绝删除：%s\n' "$link" >&2
            return 1
        fi
        printf 'linux_path_symlink_remove_exact：目标已不存在，按成功处理：%s\n' "$link" >&2
        return 0
    fi
    actual="$(linux_path_readlink "$link")" || {
        printf 'linux_path_symlink_remove_exact：读不到链接目标，拒绝删除：%s\n' "$link" >&2
        return 1
    }
    if [[ "$actual" != "$expected" ]]; then
        printf 'linux_path_symlink_remove_exact：链接目标与期望不符，拒绝删除：%s（现有 %s，期望 %s）\n' \
            "$link" "$actual" "$expected" >&2
        return 1
    fi
    rm -- "$link" 2>/dev/null || {
        printf 'linux_path_symlink_remove_exact：删除失败：%s\n' "$link" >&2
        return 1
    }
    if linux_path_is_symlink "$link" || [[ -e "$link" ]]; then
        printf 'linux_path_symlink_remove_exact：删除后该路径仍存在（竞态）：%s\n' "$link" >&2
        return 1
    fi
    printf 'linux_path_symlink_remove_exact：已删除指向期望目标的链接：%s → %s\n' "$link" "$actual" >&2
}

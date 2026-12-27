# shellcheck shell=bash
# =============================================================================
# Linux 适配层：在线 Exporter 归档安全校验与提取（纯 Bash + GNU tar）
# 不依赖任何额外语言运行时；无法可靠确认时返回失败，由调用方转离线 --bin。
#
# 安全边界（fail-closed）：
#   1. 必须是 GNU tar；否则拒绝在线安装；
#   2. 解压前检查成员名：拒绝绝对路径、..、反斜杠/控制字符、重复路径、越界；
#   3. 解压前检查成员类型：仅允许普通文件(-)和目录(d)，拒绝链接/设备/FIFO等；
#   4. 只允许归档中恰好一个目标二进制；解压到全新 0700 临时目录；
#   5. 解压后再次校验：无符号链接/特殊文件，目标为普通文件且 realpath 在解压目录内。
# =============================================================================

archive_fail() {
    printf '  [失败] 归档安全校验：%s\n' "$*" >&2
    return 1
}

archive_info() {
    printf '  [归档] %s\n' "$*"
}

archive_warn() {
    printf '  [注意] 归档校验：%s\n' "$*" >&2
}

# 检查 GNU tar/gzip 是否可用。
adapter_archive_require_gnu_tar() {
    command -v tar >/dev/null 2>&1 || { archive_fail "缺少 tar 命令"; return 1; }
    command -v gzip >/dev/null 2>&1 || { archive_fail "缺少 gzip 命令"; return 1; }
    if ! tar --version 2>/dev/null | grep -q 'GNU tar'; then
        archive_fail "在线安装需要 GNU tar（当前 tar 非 GNU tar），请改用离线 --bin"
        return 1
    fi
    return 0
}

# 校验并提取目标二进制。
# 参数：$1 归档路径；$2 全新解压目录（调用方已创建 0700）；$3 目标二进制名
# 成功：返回 0，并设置全局 ARCHIVE_EXTRACTED_BIN 为解压后的普通文件路径
# 失败：返回 1，原因打印到 stderr
adapter_archive_validate_and_extract() {
    local archive="${1:-}"
    local outdir="${2:-}"
    local wanted="${3:-}"
    local list_dir names_file types_file line name norm base
    local type_char name_count type_count found_count=0
    local out_real found found_real p pr
    local -a found_list=()
    local -A seen=()

    ARCHIVE_EXTRACTED_BIN=""
    archive_info "检查 GNU tar/gzip 可用性"
    adapter_archive_require_gnu_tar || return 1
    archive_info "读取归档成员列表：$archive"
    [[ -f "$archive" ]] || { archive_fail "归档不存在：$archive"; return 1; }
    [[ -n "$wanted" ]] || { archive_fail "未指定目标二进制名"; return 1; }
    [[ -d "$outdir" ]] || { archive_fail "解压目录不存在：$outdir"; return 1; }
    if [[ -n "$(find "$outdir" -mindepth 1 -print -quit 2>/dev/null)" ]]; then
        archive_fail "解压目录必须为空：$outdir"
        return 1
    fi

    # 列表临时文件放在归档同目录（通常是受控 0700 临时目录），不污染解压目录。
    list_dir="$(dirname "$archive")"
    names_file="$(mktemp "$list_dir/.archive-names.XXXXXX")" || { archive_fail "创建列表临时文件失败"; return 1; }
    types_file="$(mktemp "$list_dir/.archive-types.XXXXXX")" || { rm -f "$names_file" 2>/dev/null || true; archive_fail "创建列表临时文件失败"; return 1; }
    archive_info "创建临时成员列表文件：$names_file、$types_file"

    # 清空 TAR_OPTIONS/POSIXLY_CORRECT，避免外部环境改变 tar 行为
    if ! env -u TAR_OPTIONS -u POSIXLY_CORRECT tar --quoting-style=escape -tzf "$archive" > "$names_file" 2>/dev/null; then
        if rm -f "$names_file" "$types_file" 2>/dev/null; then
            archive_info "读取成员列表失败，已清理临时成员列表文件"
        else
            archive_warn "读取成员列表失败，清理临时成员列表文件失败：$names_file、$types_file"
        fi
        archive_fail "无法读取归档成员列表"
        return 1
    fi
    if ! env -u TAR_OPTIONS -u POSIXLY_CORRECT tar --quoting-style=literal -tvzf "$archive" > "$types_file" 2>/dev/null; then
        if rm -f "$names_file" "$types_file" 2>/dev/null; then
            archive_info "读取成员类型失败，已清理临时成员列表文件"
        else
            archive_warn "读取成员类型失败，清理临时成员列表文件失败：$names_file、$types_file"
        fi
        archive_fail "无法读取归档成员类型列表"
        return 1
    fi

    name_count="$(wc -l < "$names_file" | tr -d ' ')"
    type_count="$(wc -l < "$types_file" | tr -d ' ')"
    if [[ "$name_count" -eq 0 || "$name_count" -ne "$type_count" ]]; then
        archive_fail "归档成员列表异常（名称 $name_count 行，类型 $type_count 行）"
        return 1
    fi

    # 1) 成员类型：只允许普通文件(-)和目录(d)
    while IFS= read -r line || [[ -n "$line" ]]; do
        type_char="${line:0:1}"
        case "$type_char" in
            -|d) ;;
            *)
                archive_fail "不允许的归档成员类型（仅允许普通文件/目录）：${line}"
                return 1
                ;;
        esac
    done < "$types_file"

    # 2) 成员名：拒绝绝对路径/.. /反斜杠/控制字符/重复/越界
    while IFS= read -r name || [[ -n "$name" ]]; do
        [[ -n "$name" ]] || { archive_fail "归档含空成员名"; return 1; }
        [[ "$name" != *'\'* ]] || { archive_fail "归档成员名含反斜杠/转义字符：$name"; return 1; }
        [[ "$name" != *[$'\001'-$'\037'$'\177']* ]] || { archive_fail "归档成员名含控制字符"; return 1; }
        [[ "$name" != /* ]] || { archive_fail "归档成员名不能是绝对路径：$name"; return 1; }

        norm="$name"
        while [[ "$norm" == ./* ]]; do norm="${norm#./}"; done
        norm="${norm%/}"

        [[ -n "$norm" && "$norm" != "." && "$norm" != ".." ]] || { archive_fail "归档成员路径非法：$name"; return 1; }
        [[ "$norm" != *"//"* && "$norm" != *"/./"* ]] || { archive_fail "归档成员路径未规范化：$name"; return 1; }
        case "/$norm/" in
            */../*) archive_fail "归档成员路径包含 ..：$name"; return 1 ;;
        esac
        if [[ -n "${seen[$norm]+x}" ]]; then
            archive_fail "归档存在重复成员路径：$name"
            return 1
        fi
        seen["$norm"]=1

        base="${norm##*/}"
        if [[ "$base" == "$wanted" ]]; then
            found_count=$((found_count + 1))
        fi
    done < "$names_file"

    if [[ "$found_count" -ne 1 ]]; then
        archive_fail "归档中必须恰好包含一个目标二进制 $wanted（实际 $found_count 个）"
        return 1
    fi
    archive_info "成员校验通过：共 $name_count 项，目标二进制 $wanted 恰好 1 个"

    # 3) 解压到全新目录（不保留属主/权限，不覆盖目录）
    archive_info "解压到临时目录：$outdir"
    if ! env -u TAR_OPTIONS -u POSIXLY_CORRECT tar --no-same-owner --no-same-permissions --no-overwrite-dir \
        -xzf "$archive" -C "$outdir" 2>/dev/null; then
        if rm -f "$names_file" "$types_file" 2>/dev/null; then
            archive_info "解压失败，已清理临时成员列表文件"
        else
            archive_warn "解压失败，清理临时成员列表文件失败：$names_file、$types_file"
        fi
        archive_fail "归档解压失败"
        return 1
    fi
    if rm -f "$names_file" "$types_file" 2>/dev/null; then
        archive_info "已清理临时成员列表文件"
    else
        archive_warn "清理临时成员列表文件失败：$names_file、$types_file"
    fi
    archive_info "解压完成，复核文件类型与路径"

    # 4) 解压后复核：无符号链接/特殊文件，所有路径 realpath 在解压目录内
    if [[ -n "$(find "$outdir" -type l -print -quit 2>/dev/null)" ]]; then
        archive_fail "解压后出现符号链接，拒绝使用"
        return 1
    fi
    if [[ -n "$(find "$outdir" ! -type f ! -type d -print -quit 2>/dev/null)" ]]; then
        archive_fail "解压后出现非普通文件/目录，拒绝使用"
        return 1
    fi

    out_real="$(realpath -e "$outdir" 2>/dev/null || true)"
    [[ -n "$out_real" ]] || { archive_fail "无法解析解压目录 realpath"; return 1; }

    while IFS= read -r p; do
        [[ -n "$p" ]] || continue
        pr="$(realpath -e "$p" 2>/dev/null || true)"
        [[ -n "$pr" && ( "$pr" == "$out_real" || "$pr" == "$out_real/"* ) ]] || {
            archive_fail "解压路径逃出解压目录：$p"
            return 1
        }
    done < <(find "$outdir" -mindepth 1 -print 2>/dev/null)

    mapfile -t found_list < <(find "$outdir" -type f -name "$wanted" -print 2>/dev/null)
    if [[ "${#found_list[@]}" -ne 1 ]]; then
        archive_fail "解压后目标二进制数量不为 1"
        return 1
    fi
    found="${found_list[0]}"
    [[ -f "$found" && ! -L "$found" ]] || { archive_fail "目标二进制不是普通文件：$found"; return 1; }
    found_real="$(realpath -e "$found" 2>/dev/null || true)"
    [[ "$found_real" == "$out_real/"* ]] || { archive_fail "目标二进制路径逃出解压目录：$found"; return 1; }

    ARCHIVE_EXTRACTED_BIN="$found"
    archive_info "目标二进制提取成功：$ARCHIVE_EXTRACTED_BIN"
    return 0
}

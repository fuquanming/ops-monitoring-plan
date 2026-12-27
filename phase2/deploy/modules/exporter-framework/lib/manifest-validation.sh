# shellcheck shell=bash
# =============================================================================
# 卸载前全局混合 Manifest 安全校验（只校验，不删除）
# 说明：
#   - Manifest 是全平台共享清单：type|path|extra，共 11 种合法类型；
#   - file/dir 做路径 containment；symlink 分别校验链接与目标；
#   - systemd-unit/user/group 按内置白名单校验，不做路径 containment；
#   - 其他模块合法记录只校验并忽略；未知/损坏/重复/越界一律 fail-closed。
# 依赖：调用前已加载 lib/{paths,lib,manifest}.sh，且 EXPORTERS_DIR 指向模块目录。
# =============================================================================

manifest_validate_for_exporter_uninstall() {
    local mf="$P1_MANIFEST"
    local root_real line type path extra rest
    local uid_mode root_count=0 line_count=0 parent_real path_real
    local expected_unit expected_anchor mf_parent_real
    local mfconf allowed=0 v
    local -A seen=()

    say "  [校验] 开始卸载前 Manifest 安全校验：$mf"

    # 1) Manifest 文件本身：普通文件、root 所有、600
    [[ -f "$mf" && ! -L "$mf" ]] || die "Manifest 必须是普通文件且不能是符号链接：$mf"
    uid_mode="$(stat -c '%u:%a' "$mf" 2>/dev/null || true)"
    say "  [校验] Manifest 文件属主/权限：${uid_mode:-unknown}（期望 0:600）"
    [[ "$uid_mode" == "0:600" ]] || die "Manifest 属主/权限不符合要求（期望 uid=0 mode=600，实际 ${uid_mode:-unknown}）：$mf"

    # 2) 安装根目录必须是真实、规范目录
    say "  [校验] 安装根目录：$P1_ROOT"
    [[ -d "$P1_ROOT" && ! -L "$P1_ROOT" ]] || die "安装根目录不存在或为符号链接：$P1_ROOT"
    root_real="$(realpath -e "$P1_ROOT" 2>/dev/null)" || die "无法解析安装根目录：$P1_ROOT"
    [[ "$root_real" == "$P1_ROOT" ]] || die "安装根目录不是规范化路径：$P1_ROOT（realpath=$root_real）"
    mf_parent_real="$(realpath -e "$(dirname "$mf")" 2>/dev/null)" || die "无法解析 Manifest 所在目录：$(dirname "$mf")"
    [[ "$mf_parent_real" == "$root_real/"* ]] || die "Manifest 所在目录越出安装根目录：$mf"
    say "  [校验] 根目录规范化与 Manifest 归属检查通过"

    expected_unit="$P1_SYSTEMD_DIR/$SERVICE_NAME.service"
    expected_anchor="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"

    # 3) 逐行校验所有记录（全局混合清单）
    say "  [校验] 逐行校验 Manifest 记录（全局混合清单，允许 11 种类型）"
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" ]] && continue
        line_count=$((line_count + 1))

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
                    # 根目录记录：单独校验，不检查父目录是否在根内
                    root_count=$((root_count + 1))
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
                # 本模块 systemd 锚点路径必须精确指向本模块 unit；不能伪装成“其他模块合法记录”
                if [[ "$path" == "$expected_anchor" && "$extra" != "$expected_unit" ]]; then
                    die "本模块 systemd 锚点必须指向 $expected_unit：$line"
                fi
                ;;
            systemd-unit)
                [[ -z "$extra" && "$path" =~ ^[A-Za-z0-9_.@-]+\.service$ ]] || die "Manifest systemd-unit 名称非法：$line"
                allowed=0
                case "$path" in node_exporter.service|monitoring-nat-exclude.service) allowed=1 ;; esac
                for mfconf in "$EXPORTERS_DIR"/*/module.conf; do
                    [[ -f "$mfconf" ]] || continue
                    v="$(awk -F= '/^SERVICE_NAME=/{gsub(/[" ]/,"",$2); print $2; exit}' "$mfconf")"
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
                        v="$(awk -F= '/^SERVICE_USER=/{gsub(/[" ]/,"",$2); print $2; exit}' "$mfconf")"
                    else
                        v="$(awk -F= '/^SERVICE_GROUP=/{gsub(/[" ]/,"",$2); print $2; exit}' "$mfconf")"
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

    say "  [校验] 已校验 Manifest 记录：$line_count 条（根目录记录：$root_count 条）"
    [[ $root_count -eq 1 ]] || die "Manifest 必须且仅能包含一条 dir|$P1_ROOT| 根目录记录（实际 $root_count）"

    # 本模块锚点：实际存在时必须精确登记且指向本模块 unit；其他模块 symlink 仅验证后忽略。
    if [[ -e "$expected_anchor" || -L "$expected_anchor" ]]; then
        say "  [校验] 检查本模块 systemd 锚点登记：$expected_anchor → $expected_unit"
        manifest_has "symlink|$expected_anchor|$expected_unit" || die "本模块 systemd 锚点存在但 Manifest 未精确登记：$expected_anchor"
        [[ -L "$expected_anchor" && "$(readlink "$expected_anchor" 2>/dev/null || true)" == "$expected_unit" ]] || die "本模块 systemd 锚点与 Manifest 不一致：$expected_anchor"
    else
        say "  [校验] 本模块 systemd 锚点不存在，跳过锚点登记检查：$expected_anchor"
    fi
    ok "Manifest 安全校验通过：共 $line_count 条记录"
}

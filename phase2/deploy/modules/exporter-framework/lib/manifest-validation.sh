# shellcheck shell=bash
# =============================================================================
# 卸载前全局混合 Manifest 安全校验（只校验，不删除）
#
# 用途：
#   1) manifest_validate_record <type> <path> <extra>：单条记录判定（只返回 0/1）
#   2) manifest_allowlists_load：按注册表构建 Manifest 侧放行集（systemd-unit/user/group）
#   3) manifest_validate_for_exporter_uninstall：卸载前全量校验入口（失败即 die）
# 参数：manifest_validate_record 只吃 3 个裸字段；整行上下文（$line）由本文件重新拼出，
#       用于 die 文案里的「原行」定位。
# 退出码：
#   manifest_validate_record   0=合法 / 1=非法（原因已由 die 打到 stderr）
#   manifest_allowlists_load   0=已载入 / 60–65=注册表加载失败（原样透传）
#   manifest_validate_for_exporter_uninstall  正常返回 0；任何非法都 die（exit 1）
# 依赖：调用方已加载 lib/{paths,lib,manifest}.sh；本文件自动补载 registry.sh 与 allowlist.sh
# 作用域：MV_SCOPE 只接受 manifest / resource；空串视为配置错误（fail-closed，不取默认宽集）
# =============================================================================

_MV_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
_MV_DEPLOY_LIB_DIR="$(cd "$_MV_LIB_DIR/../../.." && pwd -P)/lib"

# 只补载缺失的库：重复 source 会把 REG_LOADED 等状态清零，测试里重置过的标志会丢
if ! declare -F registry_load >/dev/null 2>&1; then
    # shellcheck source=/dev/null
    source "$_MV_DEPLOY_LIB_DIR/registry.sh"
fi
if ! declare -F allowlist_has >/dev/null 2>&1; then
    # shellcheck source=/dev/null
    source "$_MV_DEPLOY_LIB_DIR/allowlist.sh"
fi

# Manifest 侧放行集：必须 declare -A（只写 X=() 会变成索引数组，
# 带点号的键 "redis_exporter.service" 会被当算术下标）
declare -A MANIFEST_ALLOW_UNITS=()
declare -A MANIFEST_ALLOW_USERS=()
declare -A MANIFEST_ALLOW_GROUPS=()
MANIFEST_ALLOW_LOADED=0

# 校验上下文：MV_SCOPE 默认空串（不是 manifest）——「忘了设作用域」必须被拒绝
MV_SCOPE=""
MV_NOFS=0
MV_ROOT_REAL=""

# manifest_allowlists_load：把「内置常量 + 注册表里 enabled 且声明了 module.conf 的行」
#   的 SERVICE_NAME/USER/GROUP 汇成三个关联数组。
#   为什么按 enabled 而不按 ACTIONS 过滤：ACTIONS 是「当前 CLI 允许哪些动作」，
#   用它当授权集会让 A 的卸载取决于 B 有没有声明 uninstall（见 §8.3 冻结 1）。
manifest_allowlists_load() {
    local rc=0 rows="" id dir cmd sub conf actions state abs raw
    local v_name="" v_user="" v_grp="" rc1=0 rc2=0 rc3=0 n=""

    MANIFEST_ALLOW_LOADED=0
    MANIFEST_ALLOW_UNITS=()
    MANIFEST_ALLOW_USERS=()
    MANIFEST_ALLOW_GROUPS=()

    if registry_ensure_loaded; then rc=0; else rc=$?; fi
    if [[ "$rc" -ne 0 ]]; then
        return "$rc"
    fi
    if rows="$(registry_units)"; then rc=0; else rc=$?; fi
    if [[ "$rc" -ne 0 ]]; then
        return "$rc"
    fi

    while IFS=$'\t' read -r id dir cmd sub conf actions state; do
        if [[ -z "$id" ]]; then
            continue
        fi
        if [[ "$state" != "enabled" ]]; then
            continue
        fi
        if [[ "$conf" == "-" ]]; then
            continue
        fi
        if abs="$(pkg_resolve_rel "$conf")"; then :; else
            warn "注册表行的 MODULE_CONF 已不可解析，按无效跳过：$conf"
            continue
        fi
        # 实体判定必须在「未解析的拼接路径」上做：realpath 的返回值里 -L 恒假
        raw="$(pkg_deploy_root)/$conf"
        if [[ ! -f "$raw" || -L "$raw" || ! -r "$raw" ]]; then
            warn "module.conf 缺失、不可读或不是实体普通文件，按无效跳过：$raw"
            continue
        fi
        # 三个键先读到临时变量，全部成功才写数组：不允许只放行一半名字
        if v_name="$(module_conf_get "$abs" SERVICE_NAME)"; then rc1=0; else rc1=$?; fi
        if v_user="$(module_conf_get "$abs" SERVICE_USER)"; then rc2=0; else rc2=$?; fi
        if v_grp="$(module_conf_get "$abs" SERVICE_GROUP)"; then rc3=0; else rc3=$?; fi
        if [[ "$rc1" -eq 2 || "$rc2" -eq 2 || "$rc3" -eq 2 ]]; then
            warn "module.conf 不可读，按无效跳过：$abs"
            continue
        fi
        if [[ "$rc1" -eq 0 && "$v_name" =~ ^[A-Za-z0-9_.@-]{1,64}$ ]]; then
            MANIFEST_ALLOW_UNITS["$v_name.service"]=1
        fi
        if [[ "$rc2" -eq 0 && "$v_user" =~ ^[A-Za-z0-9_.@-]{1,64}$ ]]; then
            MANIFEST_ALLOW_USERS["$v_user"]=1
        fi
        if [[ "$rc3" -eq 0 && "$v_grp" =~ ^[A-Za-z0-9_.@-]{1,64}$ ]]; then
            MANIFEST_ALLOW_GROUPS["$v_grp"]=1
        fi
    done <<< "$rows"

    for n in ${ALLOW_SYSTEMD_UNITS[@]+"${ALLOW_SYSTEMD_UNITS[@]}"}; do
        MANIFEST_ALLOW_UNITS["$n"]=1
    done
    for n in ${ALLOW_USERS[@]+"${ALLOW_USERS[@]}"}; do
        MANIFEST_ALLOW_USERS["$n"]=1
    done
    for n in ${ALLOW_GROUPS[@]+"${ALLOW_GROUPS[@]}"}; do
        MANIFEST_ALLOW_GROUPS["$n"]=1
    done

    MANIFEST_ALLOW_LOADED=1
    say "  [校验] Manifest 放行集已载入：systemd-unit=${#MANIFEST_ALLOW_UNITS[@]} 个、user=${#MANIFEST_ALLOW_USERS[@]} 个、group=${#MANIFEST_ALLOW_GROUPS[@]} 个"
    return 0
}

# manifest_validate_record <type> <path> <extra>
#   函数体放子 shell：内部用 die（exit 1）报原因，外层只会拿到 0/1，
#   既能逐字保留原有 die 文案（测试以字面量 grep 这些行），又不让调用方进程退出。
manifest_validate_record() {
    ( _mv_record_impl "$@" )
}

# 单条记录判定的实现（仅在子 shell 内被调用）
_mv_record_impl() {
    local type="${1:-}" path="${2:-}" extra="${3:-}"
    local line path_real parent_real scope_label loaded=0

    line="$type|$path|$extra"

    case "${MV_SCOPE:-}" in
        manifest|resource)
            scope_label="$MV_SCOPE"
            ;;
        *)
            scope_label="${MV_SCOPE:-空}"
            printf '[失败] 放行集作用域非法：%s\n' "$scope_label" >&2
            return 1
            ;;
    esac
    # 只读预检跳过实体检查，只对「尚未写盘」的资源声明成立，不能当卸载校验的捷径
    if [[ "${MV_NOFS:-0}" == "1" && "$scope_label" != "resource" ]]; then
        printf '[失败] 只读预检只允许资源作用域（scope=%s）\n' "$scope_label" >&2
        return 1
    fi
    if [[ "$scope_label" == "manifest" ]]; then
        loaded="${MANIFEST_ALLOW_LOADED:-0}"
    else
        loaded="${RES_ALLOW_LOADED:-0}"
    fi
    if [[ "$loaded" != "1" ]]; then
        printf '[失败] 放行集未载入（scope=%s）\n' "$scope_label" >&2
        return 1
    fi

    case "$type" in
        file)
            [[ -z "$extra" && "$path" == /* && "$path" != *".."* && "$path" != *"//"* && "$path" != *"/./"* ]] || die "Manifest file 字段非法：$line"
            [[ "$path" == "$P1_ROOT/"* ]] || die "Manifest file 路径必须严格位于安装根目录下：$path"
            path_real="$(realpath -m "$path" 2>/dev/null)" || die "无法解析 Manifest file 路径：$path"
            [[ "$path_real" == "$path" ]] || die "Manifest file 路径未规范化或经过符号链接：$path"
            parent_real="$(realpath -m "$(dirname "$path")" 2>/dev/null)" || die "无法解析 Manifest file 父目录：$path"
            [[ "$parent_real" == "$MV_ROOT_REAL" || "$parent_real" == "$MV_ROOT_REAL/"* ]] || die "Manifest file 父目录越界：$path"
            if [[ "${MV_NOFS:-0}" != "1" && ( -e "$path" || -L "$path" ) ]]; then
                [[ -f "$path" && ! -L "$path" ]] || die "Manifest file 目标不是普通文件：$path"
            fi
            ;;
        dir)
            [[ -z "$extra" && "$path" == /* && "$path" != *".."* && "$path" != *"//"* && "$path" != *"/./"* ]] || die "Manifest dir 字段非法：$line"
            if [[ "$path" == "$P1_ROOT" ]]; then
                # 根目录记录：单独校验，不检查父目录是否在根内
                [[ "${MV_NOFS:-0}" != "1" ]] || die "Manifest 根目录记录不允许在只读预检下校验：$path"
                [[ -d "$P1_ROOT" && ! -L "$P1_ROOT" && "$(realpath -e "$P1_ROOT" 2>/dev/null)" == "$MV_ROOT_REAL" ]] || die "Manifest 根目录记录不是真实规范目录：$path"
            else
                [[ "$path" == "$P1_ROOT/"* ]] || die "Manifest dir 路径越界：$path"
                path_real="$(realpath -m "$path" 2>/dev/null)" || die "无法解析 Manifest dir 路径：$path"
                [[ "$path_real" == "$path" ]] || die "Manifest dir 路径未规范化或经过符号链接：$path"
                parent_real="$(realpath -m "$(dirname "$path")" 2>/dev/null)" || die "无法解析 Manifest dir 父目录：$path"
                [[ "$parent_real" == "$MV_ROOT_REAL" || "$parent_real" == "$MV_ROOT_REAL/"* ]] || die "Manifest dir 父目录越界：$path"
                if [[ "${MV_NOFS:-0}" != "1" && ( -e "$path" || -L "$path" ) ]]; then
                    [[ -d "$path" && ! -L "$path" ]] || die "Manifest 子目录不是普通目录：$path"
                    path_real="$(realpath -e "$path" 2>/dev/null)" || die "无法解析 Manifest 子目录：$path"
                    [[ "$path_real" == "$MV_ROOT_REAL/"* ]] || die "Manifest 子目录 realpath 越界：$path"
                fi
            fi
            ;;
        symlink)
            [[ "$path" == /* && "$path" != *".."* && "$path" != *"//"* && "$path" != *"/./"* ]] || die "Manifest symlink 链接路径非法：$line"
            [[ "$extra" == "$P1_ROOT" || "$extra" == "$P1_ROOT/"* ]] || die "Manifest symlink 目标不在安装根目录内：$line"
            [[ "$extra" != *".."* && "$extra" != *"//"* && "$extra" != *"/./"* ]] || die "Manifest symlink 目标非法：$line"
            [[ "$(realpath -m "$extra" 2>/dev/null)" == "$extra" ]] || die "Manifest symlink 目标未规范化：$line"
            [[ "$(realpath -m "$(dirname "$path")" 2>/dev/null)/$(basename "$path")" == "$path" ]] || die "Manifest symlink 链接路径未规范化：$line"
            if [[ "${MV_NOFS:-0}" != "1" && ( -e "$path" || -L "$path" ) ]]; then
                [[ -L "$path" ]] || die "Manifest symlink 锚点不是符号链接：$path"
                [[ "$(readlink "$path" 2>/dev/null || true)" == "$extra" ]] || die "Manifest symlink 实际目标与记录不一致：$path"
            fi
            ;;
        systemd-unit)
            [[ -z "$extra" && "$path" =~ ^[A-Za-z0-9_.@-]+\.service$ ]] || die "Manifest systemd-unit 名称非法：$line"
            if [[ "$scope_label" == "manifest" ]]; then
                [[ -n "${MANIFEST_ALLOW_UNITS[$path]:-}" ]] || die "Manifest systemd-unit 不在内置白名单：$path"
            else
                [[ -n "${RES_ALLOW_UNITS[$path]:-}" ]] || die "Manifest systemd-unit 不在资源声明放行集：$path"
            fi
            ;;
        user|group)
            [[ -z "$extra" && "$path" =~ ^[a-z_][a-z0-9_-]*[$]?$ ]] || die "Manifest $type 名称非法：$line"
            if [[ "$scope_label" == "manifest" ]]; then
                if [[ "$type" == "user" ]]; then
                    [[ -n "${MANIFEST_ALLOW_USERS[$path]:-}" ]] || die "Manifest user 不在内置白名单：$path"
                else
                    [[ -n "${MANIFEST_ALLOW_GROUPS[$path]:-}" ]] || die "Manifest group 不在内置白名单：$path"
                fi
            else
                if [[ "$type" == "user" ]]; then
                    [[ -n "${RES_ALLOW_USERS[$path]:-}" ]] || die "Manifest user 不在资源声明放行集：$path"
                else
                    [[ -n "${RES_ALLOW_GROUPS[$path]:-}" ]] || die "Manifest group 不在资源声明放行集：$path"
                fi
            fi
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
}

# 卸载前全量校验入口：文件/根目录检查 + 逐行记录 + 根记录计数 + 本模块锚点登记
manifest_validate_for_exporter_uninstall() {
    local mf="$P1_MANIFEST"
    local line type path extra rest
    local line_count=0 root_count=0 path_real parent_real
    local expected_unit expected_anchor mf_parent_real uid_mode rc=0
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
    MV_ROOT_REAL="$(realpath -e "$P1_ROOT" 2>/dev/null)" || die "无法解析安装根目录：$P1_ROOT"
    [[ "$MV_ROOT_REAL" == "$P1_ROOT" ]] || die "安装根目录不是规范化路径：$P1_ROOT（realpath=$MV_ROOT_REAL）"
    mf_parent_real="$(realpath -e "$(dirname "$mf")" 2>/dev/null)" || die "无法解析 Manifest 所在目录：$(dirname "$mf")"
    [[ "$mf_parent_real" == "$MV_ROOT_REAL/"* ]] || die "Manifest 所在目录越出安装根目录：$mf"
    say "  [校验] 根目录规范化与 Manifest 归属检查通过"

    expected_unit="$P1_SYSTEMD_DIR/$SERVICE_NAME.service"
    expected_anchor="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"

    # 3) 放行集：显式设作用域（空串会被校验器拒绝，不依赖默认值）
    MV_SCOPE="manifest"
    MV_NOFS=0
    if manifest_allowlists_load; then rc=0; else rc=$?; fi
    [[ "$rc" -eq 0 ]] || die "Manifest 放行集未载入（registry rc=$rc）" "检查注册表与 module.conf"

    # 4) 逐行校验所有记录（全局混合清单）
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

        if [[ "$type" == "dir" && "$path" == "$P1_ROOT" ]]; then
            root_count=$((root_count + 1))
        fi
        # 单行形态是 A14 判据的机械前提：不得拆行、不得改 return
        if manifest_validate_record "$type" "$path" "$extra"; then :; else die "Manifest 记录非法：$line" "见上一条 [失败] 原因"; fi
        if [[ "$type" == "symlink" && "$path" == "$expected_anchor" && "$extra" != "$expected_unit" ]]; then
            die "本模块 systemd 锚点必须指向 $expected_unit：$line"
        fi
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

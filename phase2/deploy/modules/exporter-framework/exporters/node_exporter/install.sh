# shellcheck shell=bash
# Node Exporter 专属逻辑（无凭据；由 install-exporter.sh source 后调用）
#   - 归属四要素（D-10）
#   - 账户身份硬判定（D-12 / D-17 / D-19）
#   - textfile 目录三态 + 安装回滚登记（D-03 / F-4）
#   - 锁内安装守卫（F-2）与锁内卸载守卫（F-3）

_NODE_ID_WHY=""

# ---------- （1）归属四要素 ----------

_node_owner_is() {  # <path> <期望 uid:gid>
    local own
    own="$(linux_fs_owner "$1" 2>/dev/null)" || return 1
    [[ "$own" == "$2" ]]
}

_node_mode_is() {   # <path> <期望八进制，无前导 0>
    local m
    m="$(linux_fs_mode "$1" 2>/dev/null)" || return 1
    [[ "$m" == "$2" ]]
}

_node_group_gid() { # 0 + stdout gid；解析失败 1
    local g=""
    g="$(getent group "$SERVICE_GROUP" 2>/dev/null | awk -F: 'NR==1{print $3}')" || return 1
    [[ -n "$g" ]] || return 1
    printf '%s\n' "$g"
}

# A-13：目录身份（device:inode）。不放进 fs 适配层：该层是 M2-3 冻结的 5 函数集
# （filesystem.sh:20-63，mode/owner/chmod/chown/install_file），扩集属改冻结契约。
_node_dev_ino() { # <path> → stdout dev:ino；失败输出空串（调用方按「无身份」处理）
    local out=""
    out="$(stat -c '%d:%i' -- "$1" 2>/dev/null)" || return 0
    out="${out%%$'\n'*}"
    [[ "$out" =~ ^[0-9]+:[0-9]+$ ]] || return 0
    printf '%s\n' "$out"
}

_node_unit_is_ours() {   # 类型 + 非链接 + 0:0 + 标记
    local f="$P1_SYSTEMD_DIR/$SERVICE_NAME.service"
    [[ -f "$f" && ! -L "$f" ]] || return 1
    _node_owner_is "$f" 0:0 || return 1
    grep -qx '# managed-by=phase2-exporter-node_exporter' "$f" 2>/dev/null
}

# D-20：进程凭据钉死 —— 三条指令各只出现一次、取值正确、无 drop-in 覆盖。
#
# A-19（唯一性）：`grep -qx` 只证明「这一行存在」。systemd 对同名指令的合并规则不统一 ——
#   `User=`/`Group=` 是标量（后出现的覆盖先出现的），`SupplementaryGroups=` 是列表（重复赋值
#   **累加**）。于是「空值行 + 补一行 `SupplementaryGroups=docker`」能让服务真带着该组运行，
#   而只看「存在即通过」的旧判定会判合规。这是 D-20 唯一能被「一行增量」击穿的点。
#
# A-20（drop-in）：`<unit>.d/*.conf` 由 systemd 在主 unit 之后合并，含凭据指令即可绕过三行钉死，
#   而主 unit 一个字节都不用改。本模块从不创建 drop-in，故出现即判异常。
#   边界：drop-in 里的 `ExecStart=` 不改凭据，不在本判定面（二进制与参数完整性属 M3-4 供应链）。
#
# A-21（R-06/R-07/R-08/R-09）：上面两条的判定面本身有两个缺陷，全部按 fail-closed 收口 ——
#   ① 语法：systemd 249 的 parse_line 会对「第一个 = 之前的键名」和「= 之后的值」各做一次
#      strstrip，故 `User =root` 与 `User=root` 等价；只认「名称紧跟等号」会漏判。这里改为
#      按行解析出键名与取值（含注释行排除），不再用字面 grep 计数。
#   ② 位置/形态：drop-in 不只来自 $P1_SYSTEMD_UNIT_DIR（文档明载 /etc 优先于 /run 优先于
#      /usr/lib，且「这些目录下的 drop-in 优先于任何位置的 unit 文件」），还有类型级
#      `service.d/`（对全部 service 生效）。故扫描面按 systemd 单元搜索路径展开；
#      符号链接目录/文件、非普通文件、读取失败一律判「无法判定」→ 拒绝，不当作「没有 drop-in」。
#   ③ 来源：drop-in 的属主非 root、或组/其他可写，等于「别人能在本次判定之后再改它」，
#      同样按「无法判定」拒绝（`_node_dropin_untrusted`）。
_node_cred_key() {   # <行> → stdout 归一化后的凭据指令名；非凭据指令/注释/无等号 → 1
    local line="$1" key=""
    line="${line#"${line%%[![:space:]]*}"}"        # 掐掉行首空白
    [[ -n "$line" ]] || return 1
    case "$line" in '#'*|';'*) return 1 ;; esac    # 注释行不是有效配置
    [[ "$line" == *=* ]] || return 1
    key="${line%%=*}"                              # 第一个 = 之前是键名
    key="${key%"${key##*[![:space:]]}"}"           # 掐掉键名尾部空白（strstrip 等价）
    case "$key" in
        User|Group|SupplementaryGroups) printf '%s\n' "$key"; return 0 ;;
    esac
    return 1
}

_node_cred_value() { # <行> → stdout 去掉首尾空白的取值
    local v="${1#*=}"
    v="${v#"${v%%[![:space:]]*}"}"
    v="${v%"${v##*[![:space:]]}"}"
    printf '%s\n' "$v"
}

_node_dropin_bases() {  # stdout：参与凭据 drop-in 扫描的 unit 目录（保序、去重）
    local anchor="$P1_SYSTEMD_UNIT_DIR" prefix="" b
    case "$anchor" in
        */etc/systemd/system) prefix="${anchor%/etc/systemd/system}" ;;
    esac
    printf '%s\n' "$anchor"
    for b in "${prefix}/etc/systemd/system.control" "${prefix}/run/systemd/system" \
             "${prefix}/run/systemd/system.control" "${prefix}/usr/local/lib/systemd/system" \
             "${prefix}/usr/lib/systemd/system"; do
        if [[ "$b" == "$anchor" ]]; then continue; fi
        printf '%s\n' "$b"
    done
}

_NODE_DROPIN_HITS=""
_NODE_DROPIN_WHY=""
_node_dropin_untrusted() {  # <path> → stdout 原因 + rc=0 表示「不可信」；rc=1 表示可信
    local own="" m=""
    own="$(linux_fs_owner "$1" 2>/dev/null || true)"
    [[ "$own" == "0:0" ]] || { printf '属主不是 root（%s）\n' "${own:-不可解析}"; return 0; }
    m="$(linux_fs_mode "$1" 2>/dev/null || true)"
    [[ "$m" =~ ^[0-7]{3,4}$ ]] || { printf '权限不可解析（%s）\n' "${m:-空}"; return 0; }
    if (( (8#$m & 8#022) != 0 )); then
        printf '组/其他可写（%s）\n' "$m"; return 0
    fi
    return 1
}

_node_cred_dropin_hits() {   # 结果写 _NODE_DROPIN_HITS / _NODE_DROPIN_WHY；0=命中 1=无 2=无法判定
    local base d f hits="" files=() rc=0 why=""
    _NODE_DROPIN_HITS=""
    _NODE_DROPIN_WHY=""
    while IFS= read -r base; do
        for d in "$base/$SERVICE_NAME.service.d" "$base/service.d"; do
            [[ -e "$d" || -L "$d" ]] || continue          # 不存在 = 正常（本模块从不建 drop-in）
            if [[ -L "$d" || ! -d "$d" ]]; then
                _NODE_DROPIN_WHY="drop-in 目录不是普通目录：$d"; return 2
            fi
            if [[ ! -r "$d" || ! -x "$d" ]]; then
                _NODE_DROPIN_WHY="drop-in 目录不可读：$d"; return 2
            fi
            # 目录不可信 = 任何人都能在本次判定之后再放一个 drop-in（时点问题，见 §9-22）
            if why="$(_node_dropin_untrusted "$d")"; then
                _NODE_DROPIN_WHY="drop-in 目录不可信（${why//$'\n'/ }）：$d"; return 2
            fi
            files=()
            for f in "$d"/*; do
                [[ -e "$f" || -L "$f" ]] || continue
                [[ "${f##*.}" == "conf" ]] || continue
                files+=("$f")
            done
            [[ ${#files[@]} -gt 0 ]] || continue
            for f in "${files[@]}"; do
                if [[ -L "$f" || ! -f "$f" ]]; then
                    _NODE_DROPIN_WHY="drop-in 不是普通文件（无法判定内容）：$f"; return 2
                fi
                if why="$(_node_dropin_untrusted "$f")"; then
                    _NODE_DROPIN_WHY="drop-in 文件不可信（${why//$'\n'/ }）：$f"; return 2
                fi
                rc=0
                grep -qE '^[[:space:]]*(User|Group|SupplementaryGroups)[[:space:]]*=' "$f" 2>/dev/null || rc=$?
                case "$rc" in
                    0) hits="$hits $f" ;;
                    1) : ;;
                    *) _NODE_DROPIN_WHY="drop-in 读取失败：$f"; return 2 ;;
                esac
            done
        done
    done < <(_node_dropin_bases)
    [[ -n "$hits" ]] || return 1
    _NODE_DROPIN_HITS="${hits# }"
    return 0
}

_node_unit_pins_ok() {
    local f="$P1_SYSTEMD_DIR/$SERVICE_NAME.service" line key val
    local n_u=0 n_g=0 n_s=0 v_u="" v_g="" v_s="" drc=0
    _NODE_PINS_WHY=""
    [[ -f "$f" && ! -L "$f" ]] || { _NODE_PINS_WHY="unit 不是普通文件"; return 1; }
    [[ -r "$f" ]] || { _NODE_PINS_WHY="unit 不可读"; return 1; }
    while IFS= read -r line || [[ -n "$line" ]]; do
        key="$(_node_cred_key "$line")" || continue
        val="$(_node_cred_value "$line")"
        case "$key" in
            User)                n_u=$((n_u + 1)); v_u="$val" ;;
            Group)               n_g=$((n_g + 1)); v_g="$val" ;;
            SupplementaryGroups) n_s=$((n_s + 1)); v_s="$val" ;;
        esac
    done < "$f"
    [[ "$n_u" -ge 1 ]] || { _NODE_PINS_WHY="缺少 User=$SERVICE_USER"; return 1; }
    [[ "$n_g" -ge 1 ]] || { _NODE_PINS_WHY="缺少 Group=$SERVICE_GROUP"; return 1; }
    [[ "$n_s" -ge 1 ]] || { _NODE_PINS_WHY="缺少空值 SupplementaryGroups="; return 1; }
    if [[ "$n_u" != "1" || "$n_g" != "1" || "$n_s" != "1" ]]; then
        _NODE_PINS_WHY="凭据指令重复定义（User=$n_u Group=$n_g SupplementaryGroups=$n_s；systemd 按后者覆盖或累加合并）"
        return 1
    fi
    [[ "$v_u" == "$SERVICE_USER" ]] \
        || { _NODE_PINS_WHY="User= 取值不是 $SERVICE_USER（实际「$v_u」）"; return 1; }
    [[ "$v_g" == "$SERVICE_GROUP" ]] \
        || { _NODE_PINS_WHY="Group= 取值不是 $SERVICE_GROUP（实际「$v_g」）"; return 1; }
    [[ -z "$v_s" ]] \
        || { _NODE_PINS_WHY="SupplementaryGroups= 必须为空值（实际「$v_s」）"; return 1; }
    _node_cred_dropin_hits || drc=$?
    case "$drc" in
        0) _NODE_PINS_WHY="drop-in 覆盖凭据指令：$_NODE_DROPIN_HITS"; return 1 ;;
        1) : ;;
        *) _NODE_PINS_WHY="drop-in 无法判定（${_NODE_DROPIN_WHY:-原因未知}）"; return 1 ;;
    esac
    return 0
}

_node_config_is_ours() {
    [[ -f "$CONFIG_FILE" && ! -L "$CONFIG_FILE" ]] || return 1
    _node_owner_is "$CONFIG_FILE" 0:0 || return 1
    grep -qx 'NODE_EXPORTER_MANAGED_BY="phase2-exporter-node_exporter"' "$CONFIG_FILE" 2>/dev/null
}

_node_bin_is_ours() {
    local f="$P1_RUNTIME/$EXPORTER_BIN"
    [[ -f "$f" && ! -L "$f" ]] || return 1
    _node_owner_is "$f" 0:0 || return 1
    manifest_has "file|$f|"
}

_node_anchor_is_ours() {
    local anchor="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"
    linux_path_is_symlink "$anchor" || return 1
    [[ "$(linux_path_readlink "$anchor" 2>/dev/null || true)" == "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" ]]
}

# 0 = 每类现存产物都属于本模块（或不存在）；1 = 存在外来产物
_node_foreign_hits() {
    local unit="$P1_SYSTEMD_DIR/$SERVICE_NAME.service"
    local anchor="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"
    local bin="$P1_RUNTIME/$EXPORTER_BIN" hits=""
    if [[ -e "$unit" || -L "$unit" ]]; then _node_unit_is_ours || hits="$hits unit"; fi
    if [[ -e "$anchor" || -L "$anchor" ]]; then _node_anchor_is_ours || hits="$hits anchor"; fi
    if [[ -e "$bin" || -L "$bin" ]]; then _node_bin_is_ours || hits="$hits binary"; fi
    if [[ -e "$CONFIG_FILE" || -L "$CONFIG_FILE" ]]; then _node_config_is_ours || hits="$hits config"; fi
    if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        _node_unit_is_ours || hits="$hits active"
    fi
    [[ -z "$hits" ]] && return 0
    say "  [拦截] 存在非本模块管理（或来源不明）的 node_exporter 产物：$hits"
    return 1
}

_node_refuse_if_foreign() {
    _node_foreign_hits && return 0
    die "目标主机已存在非本模块管理的 node_exporter（来源很可能是 phase1 或其他工具）" \
        "ls -ld $P1_SYSTEMD_DIR/$SERVICE_NAME.service $P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service $P1_RUNTIME/$EXPORTER_BIN $CONFIG_FILE" \
        "M3-2 v1 不支持接管：改用干净主机，或先人工确认并清理上述产物"
}

# ---------- （2）账户身份硬判定 ----------

# 三个判定各自在入口重置 _NODE_ID_WHY。无软放行：任一不符即中止（D-19）。
_node_identity_account_ok() {
    local line uid gid want_gid
    _NODE_ID_WHY=""
    line="$(getent passwd "$SERVICE_USER" 2>/dev/null)" || line=""
    if [[ -z "$line" ]]; then _NODE_ID_WHY="无法读取账户记录（getent passwd 无输出）"; return 1; fi
    uid="$(awk -F: 'NR==1{print $3}' <<< "$line")"
    gid="$(awk -F: 'NR==1{print $4}' <<< "$line")"
    [[ "$uid" =~ ^[0-9]+$ ]] || { _NODE_ID_WHY="UID 不可解析（$uid）"; return 1; }
    [[ "$gid" =~ ^[0-9]+$ ]] || { _NODE_ID_WHY="GID 不可解析（$gid）"; return 1; }
    [[ "$uid" -ne 0 ]] || { _NODE_ID_WHY="账户 UID=0（systemd 会以 root 运行）"; return 1; }
    [[ "$gid" -ne 0 ]] || { _NODE_ID_WHY="账户主组 GID=0"; return 1; }
    want_gid="$(_node_group_gid || true)"
    [[ -n "$want_gid" ]] || { _NODE_ID_WHY="无法解析系统组 $SERVICE_GROUP 的 GID"; return 1; }
    [[ "$want_gid" -ne 0 ]] || { _NODE_ID_WHY="系统组 $SERVICE_GROUP 的 GID=0"; return 1; }
    # D-19：主组必须等于 $SERVICE_GROUP —— 自建与既有账户同一口径，不软放行。
    [[ "$gid" == "$want_gid" ]] \
        || { _NODE_ID_WHY="主组不符（$gid ≠ $want_gid）；执行 usermod -g $SERVICE_GROUP $SERVICE_USER 后重试"; return 1; }
    return 0
}

_node_identity_shell_ok() {
    local line sh
    _NODE_ID_WHY=""
    line="$(getent passwd "$SERVICE_USER" 2>/dev/null)" || line=""
    [[ -n "$line" ]] || { _NODE_ID_WHY="无法读取账户记录"; return 1; }
    sh="$(awk -F: 'NR==1{print $7}' <<< "$line")"
    # A-10：只认系统发布路径上的 nologin/false。后缀匹配（*/nologin|*/false）会把
    # /tmp/fake-nologin 之类自定义路径放行——用「文件名像」代替「确实是禁止登录的 shell」。
    case "$sh" in
        /usr/sbin/nologin|/sbin/nologin|/usr/bin/nologin|/bin/nologin|/usr/bin/false|/bin/false) ;;
        *)
            _NODE_ID_WHY="登录 shell 非 nologin/false（$sh；仅接受 /usr/sbin/nologin、/sbin/nologin、/usr/bin/nologin、/bin/nologin、/bin/false、/usr/bin/false）"
            return 1
            ;;
    esac
    # A-12：白名单只保证「路径是系统 nologin/false」，未证明文件本身可用。
    # 文件缺失时登录同样不可能（fail-closed），故不据此拒绝；但「存在却不可执行」
    # 是真异常（被替换或被 strip 掉执行位），必须提示。不引入 -x 强拒绝：在
    # 白名单路径内篡改需要 root，做符号/内容指纹属 M3-4 供应链范围。
    if [[ -e "$sh" && ! -x "$sh" ]]; then
        warn "服务账户 $SERVICE_USER 的登录 shell 存在但不可执行：$sh（不改判定；建议 usermod -s /usr/sbin/nologin 修正）"
    fi
    return 0
}

# D-17：附加组必须为空 —— id -G 恰一个 GID 且等于 passwd 主组。
# 不以「GID≠0」代替「无特权」：docker/sudo/adm 等组 GID 非 0 但等价高权。
_node_identity_groups_ok() {
    local line want_gid out
    local -a seen=()
    _NODE_ID_WHY=""
    line="$(getent passwd "$SERVICE_USER" 2>/dev/null)" || line=""
    [[ -n "$line" ]] || { _NODE_ID_WHY="无法读取账户记录"; return 1; }
    want_gid="$(awk -F: 'NR==1{print $4}' <<< "$line")"
    out="$(id -G "$SERVICE_USER" 2>/dev/null)" || { _NODE_ID_WHY="无法读取附加组（id -G 失败）"; return 1; }
    [[ -n "$out" ]] || { _NODE_ID_WHY="id -G 输出为空，不当作「无附加组」"; return 1; }
    read -r -a seen <<< "$out"
    if [[ "${#seen[@]}" -ne 1 || "${seen[0]}" != "$want_gid" ]]; then
        _NODE_ID_WHY="存在附加组（id -G = $out，主组 $want_gid）；附加组必须为空，请用 gpasswd -d 移除后重试"
        return 1
    fi
    return 0
}

# die 级：任一判定失败即中止（无软放行）
_node_identity_guard() {
    _NODE_ID_WHY=""
    _node_identity_account_ok || die "服务账户身份不合规：$SERVICE_USER（$_NODE_ID_WHY）" \
        "getent passwd $SERVICE_USER; getent group $SERVICE_GROUP" "改用非 root UID/GID 的账户，或人工修正后重试"
    _node_identity_shell_ok || die "服务账户身份不合规：$SERVICE_USER（$_NODE_ID_WHY）" \
        "getent passwd $SERVICE_USER" "执行 usermod -s /usr/sbin/nologin $SERVICE_USER 后重试"
    _node_identity_groups_ok || die "服务账户身份不合规：$SERVICE_USER（$_NODE_ID_WHY）" \
        "id -G $SERVICE_USER" "移出全部附加组（含 docker/sudo/adm）后重试"
    say "  [校验] 服务账户身份合规：$SERVICE_USER（UID≠0、主组 $SERVICE_GROUP、shell=nologin、无附加组）"
}

# ---------- （3）textfile 目录三态 ----------

# 已存在时的只读判定，供守卫与 verify 共用；只 die，不写入
_node_check_textfile_dir_state() {
    local d="$P1_TEXTFILE" gid
    linux_path_is_symlink "$d" && die "textfile 路径是符号链接，拒绝处理：$d" "ls -ld $d" "改用实体目录后重试"
    [[ -d "$d" ]] || die "textfile 路径存在但不是目录：$d" "ls -ld $d"
    gid="$(_node_group_gid || true)"
    if [[ -z "$gid" ]]; then
        # 组尚不存在是锁内守卫的正常时序（守卫早于 exporter_ensure_user_group），
        # 此时无法判定既有目录属主 ⇒ fail-closed 拒绝，但文案必须说「无法校验」而不是
        # 「属性不符」，否则运维会照着文不对题的提示去改属主（实施期实测 A-5）。
        die "既有 textfile 目录的属主无法校验：系统组 $SERVICE_GROUP 不存在或查询失败（$d）" \
            "getent group $SERVICE_GROUP; echo rc=\$?" "先创建该组或移出既有 textfile 目录后重试（本模块不改写既有目录）"
    fi
    _node_owner_is "$d" "0:$gid" \
        || die "textfile 目录属主不符（实际 $(linux_fs_owner "$d" 2>/dev/null || echo '?')，期望 0:$gid）" \
               "stat -c '%u:%g %a' $d" "人工修正属主/权限后重试（本模块不改既有目录）"
    _node_mode_is "$d" 755 \
        || die "textfile 目录权限不符（实际 $(linux_fs_mode "$d" 2>/dev/null || echo '?')，期望 755）" \
               "stat -c '%u:%g %a' $d" "人工修正后重试"
    say "  [校验] textfile 目录合规：$d（0:$gid 755）"
}

_node_ensure_textfile_dir() {
    local d="$P1_TEXTFILE" root_real gid
    root_real="$(linux_path_realpath_existing "$P1_ROOT")" \
        || die "安装根目录无法解析：$P1_ROOT" "ls -ld $P1_ROOT"
    if [[ -e "$d" || -L "$d" ]]; then
        # 叶子名固定为 textfile（paths.sh:30）；-e 语义不能换成 -m（path.sh:31 冻结）
        [[ "$(linux_path_realpath_existing "$d" 2>/dev/null)" == "$root_real/textfile" ]] \
            || die "textfile 目录解析越界：$d" "readlink -f $d"
        _node_check_textfile_dir_state
        return 0
    fi
    gid="$(_node_group_gid || true)"
    [[ -n "$gid" ]] || die "无法解析系统组 gid：$SERVICE_GROUP" "getent group $SERVICE_GROUP"
    say "  [配置] 创建 textfile 目录：$d（0:$gid 0755）"
    mkdir -- "$d" || die "创建 textfile 目录失败：$d" "ls -ld $P1_ROOT"   # 不用 -p：父目录必须已存在
    # F-4：mkdir 之后立刻登记到回滚清单。此后任一步失败，exporter_rollback 会 rmdir 这个空目录；
    # 不能依赖 manifest 记录——manifest_add 恒返回 0（manifest.sh:21-29），且回滚是用备份覆盖 manifest。
    # A-13：登记项带 device:inode，回滚前复核同一性，避免「路径被换成另一个空目录」时误删。
    MODULE_CREATED_DIRS+=("$d|$(_node_dev_ino "$d")")
    linux_fs_chmod 755 "$d" || die "设置 textfile 目录权限失败：$d（已登记回滚，将删除空目录）"
    linux_fs_chown "0:$gid" "$d" || die "设置 textfile 目录属主失败：$d（已登记回滚，将删除空目录）"
    _node_check_textfile_dir_state          # 创建后复核 owner/group/mode + 非链接
    manifest_add dir "$d"
}

# A-11：既有 secrets 目录的只读复核（不创建、不修正）。$CONFIG_FILE 就在该目录内
# （node_exporter/module.conf:11 → $P1_SECRETS/node_exporter.env），目录若可被非 root
# 写入，则配置文件可被「删除后重建」，600 只保护内容不保护目录项。
# 判据刻意不用「不宽于 700」：既有部署存在 750 root:worker（redis/install.sh:78-79），
# 组可读/可进入但不可写 → 不构成替换能力，只需拒绝组/其他可写位。
# A-16：把只读判定拆成「返回原因串」的纯函数，安装守卫（die）与 verify 的
# module_security_extra（warn + 计数）共用同一判据，避免两处口径漂移。
# 返回 0 = 合规（含目录不存在，由 module_write_config 新建 700），stdout 为空；
# 返回 1 = 不合规，stdout 为原因（不带路径，调用方补）。
_node_secrets_dir_problem() {
    local d="$P1_SECRETS" m="" own="" bits=""
    [[ -e "$d" || -L "$d" ]] || return 0
    if linux_path_is_symlink "$d"; then printf '%s\n' "secrets 路径是符号链接"; return 1; fi
    if [[ ! -d "$d" ]]; then printf '%s\n' "secrets 路径存在但不是目录"; return 1; fi
    own="$(linux_fs_owner "$d" 2>/dev/null)" || { printf '%s\n' "无法读取 secrets 目录属主（fail-closed）"; return 1; }
    if [[ "$own" != 0:* ]]; then printf 'secrets 目录属主不是 root（实际 %s）\n' "$own"; return 1; fi
    m="$(linux_fs_mode "$d" 2>/dev/null)" || { printf '%s\n' "无法读取 secrets 目录权限（fail-closed）"; return 1; }
    bits=$(( 8#$m & 8#022 ))
    if [[ "$bits" -ne 0 ]]; then
        printf 'secrets 目录权限过宽（实际 %s，组/其他可写；该目录存放 unit 环境文件，可写即可替换）\n' "$m"
        return 1
    fi
    return 0
}

_node_check_secrets_dir_state() {
    local d="$P1_SECRETS" why=""
    if why="$(_node_secrets_dir_problem)"; then
        [[ -e "$d" || -L "$d" ]] && say "  [校验] secrets 目录合规：$d"
        return 0
    fi
    die "$why：$d" "stat -c '%u:%g %a' $d" "把该目录交还 root 管理（或 chmod g-w,o-w）后重试（本模块不改写既有目录）"
}

# ---------- （4）契约函数 ----------

module_prompts() {
    TEXTFILE_DIR="${P1_TEXTFILE}"
    say "  [配置] Node Exporter 无凭据，无需交互输入"
    say "  [配置] textfile 目录：$TEXTFILE_DIR（unit 追加 --collector.textfile.directory=$TEXTFILE_DIR）"
    say "  [配置] 监听：${LISTEN_ADDR}:${LISTEN_PORT}（仅本机；远端采集由 9443 网关承担，见 D-16）"
    _node_refuse_if_foreign
    if [[ "${P1_DRY_RUN:-0}" != "1" && -n "${EXPORTER_OFFLINE_BIN:-}" && -z "${EXPORTER_BIN_SHA_EXPECTED:-}" ]]; then
        die "离线安装必须提供 --bin-sha256（M3-2 供应链要求）" \
            "sha256sum $EXPORTER_OFFLINE_BIN" "重跑并附 --bin-sha256 <sha256>"
    fi
    return 0
}

module_write_config() {
    _node_identity_guard
    _node_ensure_textfile_dir

    if [[ ! -d "$P1_SECRETS" ]]; then
        say "  [配置] 创建 secrets 目录：$P1_SECRETS"
        mkdir -p "$P1_SECRETS" || die "创建 secrets 目录失败：$P1_SECRETS" "ls -ld $P1_ROOT"
        # A-17：mkdir 成功即算「本次创建」，标志必须先于权限设置落定。原顺序在设置
        # 失败时 die，而回滚读到的 SECRETS_DIR_CREATED 仍未设置，于是把本次新建的
        # 空目录留在目标机上。回滚只 rmdir 空目录，提前置标志不会误删既有目录。
        SECRETS_DIR_CREATED=1
        linux_fs_chmod 700 "$P1_SECRETS" || die "设置 secrets 目录权限 700 失败：$P1_SECRETS" "ls -ld $P1_SECRETS"
        say "  [配置] 已设置 secrets 目录权限 700：$P1_SECRETS"
    else
        say "  [配置] 沿用已有 secrets 目录：$P1_SECRETS（不修改权限/属主）"
        SECRETS_DIR_CREATED=0
    fi

    local tmp_cfg
    say "  [配置] 渲染 Node Exporter 配置：$CONFIG_FILE（模板：$MODULE_DIR/$ENV_TEMPLATE）"
    tmp_cfg="$(mktemp "${CONFIG_FILE}.tmp.XXXXXX")" || die "创建临时配置失败：$CONFIG_FILE" "ls -ld $P1_SECRETS"
    say "  [配置] 临时配置文件：$tmp_cfg（umask 077）"
    if ! ( umask 077; module_render_config "$tmp_cfg" ); then
        say "  [配置] 渲染失败，清理临时文件：$tmp_cfg"
        rm -f "$tmp_cfg" 2>/dev/null || true
        die "渲染 Node Exporter 配置失败：$CONFIG_FILE" "检查模板 $MODULE_DIR/$ENV_TEMPLATE"
    fi
    if ! linux_fs_chmod 600 "$tmp_cfg"; then
        say "  [配置] 设置权限 600 失败，清理临时文件：$tmp_cfg"
        rm -f "$tmp_cfg" 2>/dev/null || true
        die "设置配置权限失败：$tmp_cfg"
    fi
    say "  [配置] 临时配置权限已设为 600，原子替换到：$CONFIG_FILE"
    if ! mv -f "$tmp_cfg" "$CONFIG_FILE"; then
        say "  [配置] 原子替换失败，清理临时文件：$tmp_cfg"
        rm -f "$tmp_cfg" 2>/dev/null || true
        die "写入配置失败：$CONFIG_FILE"
    fi
    manifest_add file "$CONFIG_FILE"
    say "  [记录] manifest 登记文件：$CONFIG_FILE"
    ok "已写入配置（600）：$CONFIG_FILE"
}

module_render_config() {
    local out="$1"
    say "  [渲染] 配置模板：$MODULE_DIR/$ENV_TEMPLATE → $out"
    render_tpl "$MODULE_DIR/$ENV_TEMPLATE" "$out"
}

module_render_unit() {
    local out="$1"
    say "  [渲染] unit 模板：$MODULE_DIR/$UNIT_TEMPLATE → $out（User=$SERVICE_USER，监听 ${LISTEN_ADDR}:${LISTEN_PORT}）"
    render_tpl "$MODULE_DIR/$UNIT_TEMPLATE" "$out" \
        "EXPORTER_BIN=$P1_RUNTIME/$EXPORTER_BIN" \
        "SERVICE_USER=$SERVICE_USER" \
        "SERVICE_GROUP=$SERVICE_GROUP" \
        "ENV_FILE=$CONFIG_FILE" \
        "LISTEN_ADDR=$LISTEN_ADDR" \
        "LISTEN_PORT=$LISTEN_PORT" \
        "TEXTFILE_DIR=$TEXTFILE_DIR"
}

# D-07/F-2：锁内最终守卫（框架在 p1_lock 之后、任何受管写入之前调用）
module_pre_install_guard() {
    local rc=0
    say "  [安装] 锁内最终守卫：复核产物归属、账户身份与 textfile 目录"
    _node_refuse_if_foreign
    # 账户此刻可能还不存在（由 exporter_ensure_user_group 创建），只在已存在时预检
    linux_identity_user_exists "$SERVICE_USER" || rc=$?
    case "$rc" in
        0) _node_identity_guard ;;
        1) say "  [校验] 系统用户尚不存在，将由框架创建（属性由 useradd 入参保证）" ;;
        *) die "无法判定系统用户是否存在：$SERVICE_USER（查询返回 $rc）" "id $SERVICE_USER; echo rc=\$?" ;;
    esac
    if [[ -e "$P1_TEXTFILE" || -L "$P1_TEXTFILE" ]]; then
        _node_check_textfile_dir_state
    fi
    # A-11：既有 secrets 目录（$CONFIG_FILE 的父目录）只读复核
    _node_check_secrets_dir_state
}

# F-3：锁内最终守卫（卸载侧；只判归属，不判硬化位，D-14）
module_pre_uninstall_guard() {
    local unit="$P1_SYSTEMD_DIR/$SERVICE_NAME.service"
    local anchor="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"
    local bin="$P1_RUNTIME/$EXPORTER_BIN"
    say "  [卸载] 复核即将停用/删除的产物仍属本模块（只判归属，不判权限位）"
    if manifest_has "systemd-unit|$SERVICE_NAME.service|" && { [[ -e "$unit" ]] || [[ -L "$unit" ]]; }; then
        _node_unit_is_ours || die "即将停用的 $unit 不含本模块标记，疑似被替换或来自 phase1，拒绝卸载" \
            "grep -n 'managed-by' $unit" "确认来源后人工清理，或改用干净主机"
    fi
    if manifest_has "file|$unit|" && { [[ -e "$unit" ]] || [[ -L "$unit" ]]; }; then
        _node_unit_is_ours || die "即将删除的 unit 不属于本模块：$unit" "ls -l $unit"
    fi
    if manifest_has "file|$bin|" && { [[ -e "$bin" ]] || [[ -L "$bin" ]]; }; then
        _node_bin_is_ours || die "即将删除的二进制不属于本模块（属主或被替换）：$bin" "ls -l $bin"
    fi
    if manifest_has "file|$CONFIG_FILE|" && { [[ -e "$CONFIG_FILE" ]] || [[ -L "$CONFIG_FILE" ]]; }; then
        _node_config_is_ours || die "即将删除的配置不属于本模块：$CONFIG_FILE" "ls -l $CONFIG_FILE"
    fi
    if manifest_has "symlink|$anchor|$unit"; then
        _node_anchor_is_ours || die "锚点未指向本模块 unit，拒绝卸载：$anchor" "ls -l $anchor"
    fi
}

# shellcheck shell=bash
# 所有 Exporter 共用的安装前检查（纯 Bash + 系统工具，不依赖语言运行时）

exporter_preflight() {
    say "  [预检查] 检查运行环境（权限/命令/架构/路径/冲突）"
    if [[ "${P1_DRY_RUN:-0}" == "1" ]]; then
        say "  [预检查] DRY-RUN：跳过 root 检查"
    else
        need_root
    fi

    # 离线 --bin 与在线模式都只要求这些基础命令；
    # tar/gzip/GNU tar 仅在真正走在线下载时由 adapters/archive.sh 校验。
    say "  [预检查] 检查基础命令：curl sha256sum systemctl ss getent"
    need_cmd curl sha256sum systemctl ss getent

    local arch
    arch="$(uname -m)"
    case "$arch" in
        x86_64) EXPORTER_ARCH="amd64" ;;
        aarch64|arm64) EXPORTER_ARCH="arm64" ;;
        *) die "不支持的架构：$arch" "uname -m" "当前仅支持 amd64/arm64" ;;
    esac
    say "  [预检查] 架构：$arch → $EXPORTER_ARCH"

    [[ -n "${MODULE_ID:-}" && -n "${EXPORTER_BIN:-}" ]] || die "Exporter 模块缺少 MODULE_ID/EXPORTER_BIN" "检查 exporters/<组件>/module.conf"
    [[ "${LISTEN_ADDR:-}" == "127.0.0.1" ]] || die "Exporter 只允许监听 127.0.0.1（当前：${LISTEN_ADDR:-空}）" "检查模块配置" "安全要求：不得监听 0.0.0.0/内网地址"
    validate_port "${LISTEN_PORT:-}" || die "Exporter 监听端口非法：${LISTEN_PORT:-空}" "检查模块配置"

    local unit="$P1_SYSTEMD_DIR/$SERVICE_NAME.service"
    local anchor="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"
    local managed=0

    # 受管目录/目标文件不能是符号链接（含悬空链接）；锚点单独按符号链接规则校验
    say "  [预检查] 检查受管目录与目标路径不能是符号链接（含悬空链接）"
    local d p
    for d in "$P1_ROOT" "$P1_ETC" "$P1_RUNTIME" "$P1_SECRETS" "$P1_SYSTEMD_DIR" "$P1_SYSTEMD_UNIT_DIR" "$P1_STATE" "$P1_LOGS" "$P1_BACKUPS" "$P1_RUN"; do
        if [[ -L "$d" ]]; then
            die "受管目录不能是符号链接（含悬空链接）：$d" "ls -ld $d" "移出符号链接后重试"
        fi
    done
    for p in "$unit" "$P1_RUNTIME/$EXPORTER_BIN" "$CONFIG_FILE"; do
        if [[ -L "$p" ]]; then
            die "受管目标路径不能是符号链接（含悬空链接）：$p" "ls -ld $p" "移出符号链接后重试"
        fi
    done

    # 判断是否本工具已管理：manifest 同时登记 systemd-unit 与文件/锚点之一
    if manifest_has "systemd-unit|$SERVICE_NAME.service|" && {
        manifest_has "file|$unit|" ||
        manifest_has "symlink|$anchor|$unit" ||
        manifest_has "file|$P1_RUNTIME/$EXPORTER_BIN|"
    }; then
        managed=1
    fi

    say "  [预检查] 检查非受管同名服务/产物/锚点冲突"
    # 非受管同名产物/服务：fail-closed 拒绝覆盖（-L 覆盖悬空符号链接）
    if [[ -e "$anchor" || -L "$anchor" || -e "$unit" || -L "$unit" ||
        -e "$P1_RUNTIME/$EXPORTER_BIN" || -L "$P1_RUNTIME/$EXPORTER_BIN" ||
        -e "$CONFIG_FILE" || -L "$CONFIG_FILE" ]] ||
        exporter_systemd_is_active "$SERVICE_NAME"; then
        if [[ $managed -eq 0 ]]; then
            die "检测到同名 Exporter 产物/服务（$SERVICE_NAME）但不在本工具 manifest 中，拒绝覆盖/停用" \
                "ls -l $unit $anchor $P1_RUNTIME/$EXPORTER_BIN $CONFIG_FILE 2>/dev/null; systemctl status $SERVICE_NAME --no-pager" \
                "如为其他工具/人工部署，请先改名/移出或人工确认后再安装；本工具不覆盖非受管服务"
        fi
    fi

    if [[ $managed -eq 0 ]]; then
        local frag=""
        if linux_systemd_available; then
            frag="$(linux_systemd_fragment_path "$SERVICE_NAME.service" 2>/dev/null || true)"
            if [[ -n "$frag" ]] || exporter_systemd_is_enabled "$SERVICE_NAME.service"; then
                die "检测到系统已存在同名单元/已启用服务：$SERVICE_NAME.service（FragmentPath=${frag:-未知}），且不在本工具 manifest 中，拒绝覆盖/停用" \
                    "systemctl status $SERVICE_NAME --no-pager; systemctl show -p FragmentPath $SERVICE_NAME.service" \
                    "如为其他工具/人工部署，请先改名/移出或人工确认后再安装"
            fi
        fi
        local vf
        for vf in /lib/systemd/system/"$SERVICE_NAME.service" /usr/lib/systemd/system/"$SERVICE_NAME.service" /usr/local/lib/systemd/system/"$SERVICE_NAME.service"; do
            if [[ -e "$vf" ]]; then
                die "检测到系统 vendor 目录已有同名 unit 文件：$vf（非本工具管理），拒绝覆盖/停用" \
                    "ls -l $vf" "如为其他工具/人工部署，请先改名/移出或人工确认后再安装"
            fi
        done
    fi

    # 锚点必须在受信主体控制的目录链与条目上（M2-3 批 4，§0.8 第 1、1-b 条）
    exporter_check_anchor_trust "$anchor"

    # 锚点必须是本工具 unit 的符号链接
    say "  [预检查] 检查 systemd 锚点：$anchor（期望指向 $unit）"
    if [[ -e "$anchor" || -L "$anchor" ]] && { ! linux_path_is_symlink "$anchor" || [[ "$(linux_path_readlink "$anchor" 2>/dev/null || true)" != "$unit" ]]; }; then
        die "systemd 锚点 $anchor 已存在且不是指向 $unit 的符号链接，拒绝覆盖" "ls -l $anchor" "移出/修正该文件后重试"
    fi
    say "  [预检查] systemd 锚点检查通过"

    # 端口占用检查（已存在的本工具服务允许占用）
    say "  [预检查] 检查端口占用：$LISTEN_PORT"
    if command -v ss >/dev/null 2>&1; then
        if exporter_systemd_is_active "$SERVICE_NAME"; then
            say "  [预检查] 本工具服务已运行，允许继续使用端口：$LISTEN_PORT"
        elif ss -lntp 2>/dev/null | grep -Eq "[:.]${LISTEN_PORT}[[:space:]]"; then
            die "端口 ${LISTEN_PORT} 已被占用（非本服务 ${SERVICE_NAME}）" "ss -lntp | grep ${LISTEN_PORT}" "释放端口或修改模块配置后重试"
        else
            say "  [预检查] 端口未被占用：$LISTEN_PORT"
        fi
    else
        skip "未找到 ss，跳过端口占用检查：$LISTEN_PORT"
    fi

    info "预检查通过：arch=${EXPORTER_ARCH} 监听=${LISTEN_ADDR}:${LISTEN_PORT} 服务=${SERVICE_NAME}"
}

exporter_ensure_user_group() {
    USER_CREATED=0; GROUP_CREATED=0
    USER_EXISTED=0; GROUP_EXISTED=0
    # 三态判定：0=存在；1=确定不存在；其它=查不出（NSS/sssd 异常等）。
    # 查不出时必须停下：盲目 useradd/groupadd 会在本地 /etc/passwd 里造出与
    # 目录服务同名的第二个身份（uid 不同），造成属主/权限/审计分叉。
    local rc=0
    linux_identity_group_exists "$SERVICE_GROUP" || rc=$?
    case "$rc" in
        0) GROUP_EXISTED=1 ;;
        1) : ;;
        *) die "无法判定系统组是否存在：$SERVICE_GROUP（查询返回 $rc）" \
               "getent group $SERVICE_GROUP; echo rc=\$?" \
               "先修复账号查询（/etc/nsswitch.conf、sssd 或 winbind 状态）后重试" ;;
    esac
    rc=0
    linux_identity_user_exists "$SERVICE_USER" || rc=$?
    case "$rc" in
        0) USER_EXISTED=1 ;;
        1) : ;;
        *) die "无法判定系统用户是否存在：$SERVICE_USER（查询返回 $rc）" \
               "id $SERVICE_USER; echo rc=\$?" \
               "先修复账号查询（/etc/nsswitch.conf、sssd 或 winbind 状态）后重试" ;;
    esac

    if [[ $GROUP_EXISTED -eq 0 ]]; then
        say "  [执行] 创建系统组：$SERVICE_GROUP"
        linux_identity_create_group "$SERVICE_GROUP" || die "创建系统组失败：$SERVICE_GROUP" "getent group $SERVICE_GROUP"
        GROUP_CREATED=1
        manifest_add group "$SERVICE_GROUP"
        say "  [记录] manifest 登记 group：$SERVICE_GROUP"
    else
        say "  [说明] 沿用已有系统组：$SERVICE_GROUP"
    fi
    if [[ $USER_EXISTED -eq 0 ]]; then
        say "  [执行] 创建系统用户：$SERVICE_USER（nologin，主组 $SERVICE_GROUP）"
        linux_identity_create_system_user "$SERVICE_USER" "$SERVICE_GROUP" /usr/sbin/nologin || die "创建系统用户失败：$SERVICE_USER" "id $SERVICE_USER"
        USER_CREATED=1
        manifest_add user "$SERVICE_USER"
        say "  [记录] manifest 登记 user：$SERVICE_USER"
    else
        say "  [说明] 沿用已有系统用户：$SERVICE_USER"
    fi
    ok "系统用户/组就绪：$SERVICE_USER:$SERVICE_GROUP"
}

# ---------------------------------------------------------------------------
# systemd 锚点信任门（M2-3 批 4；实施设计 §0.8 第 1、1-b、1-c 条）
#   目录链门 + 条目属主门 = 入口门（die 级，安装/卸载各调 1 次）
#   ensure 后复核 = 返回码级（函数内禁止 die，供回滚点接管）
# 三道门必须同时成立，才能说「窗口内能替换锚点的只有 root 等价主体」；
# 任一条缺失都不足以得出该结论（sticky 位本身不构成该结论，§0.8 第 4 条）。
# ---------------------------------------------------------------------------

# 第 1 条：锚点目录及其全部祖先逐级上溯到 /，每级都要求
#   属主 ∈ {0, 当前 EUID}，且 （group/other 无写位 或 该级带 sticky 位）。
# stat 失败一律拒绝（fail-closed，不得当成「不存在」跳过）。
exporter_check_anchor_dir_trust() {
    local dir="${1:-${P1_SYSTEMD_UNIT_DIR:-}}" cur="" o="" m="" uid=""
    if [[ -z "$dir" ]]; then
        die "锚点目录未定义（P1_SYSTEMD_UNIT_DIR 为空）" "检查 paths.sh 与环境变量" "确认 systemd 单元目录后重试"
    fi
    if [[ ! -d "$dir" ]]; then
        # 防御性分支：正常入口不可达（install-exporter.sh 的 validate_override_dir
        # 已在参数阶段要求目录存在且为真实目录，见实施设计 §0.8 第 1 条 P3-1）。
        say "  [预检查] 锚点目录不存在，跳过权限校验：$dir"
        return 0
    fi
    cur="$dir"
    while :; do
        o="$(linux_fs_owner "$cur")" || die "锚点目录属主不可读（fail-closed）：$cur" "ls -ld $cur" "在受信主体下检查该目录权限/ACL 后重试"
        m="$(linux_fs_mode "$cur")" || die "锚点目录权限不可读（fail-closed）：$cur" "ls -ld $cur" "在受信主体下检查该目录权限/ACL 后重试"
        uid="${o%%:*}"
        if [[ "$uid" != "0" && "$uid" != "${EUID:-0}" ]] || { (( (8#$m & 8#022) != 0 )) && (( (8#$m & 8#1000) == 0 )); }; then
            die "systemd 锚点目录链可被非 root 写入：$cur（属主 ${o}，权限 ${m}）" "ls -ld $cur" "在受信主体下执行 chown root:root $cur && chmod 755 $cur 后重试"
        fi
        say "  [预检查] 锚点目录链层级可信：$cur（属主 ${o}，权限 ${m}）"
        [[ "$cur" == "/" ]] && break
        cur="$(dirname -- "$cur")"
    done
    return 0
}

# 第 1-b 条：锚点条目本身的属主门（前置语义：不存在 = 跳过，用于写入之前）。
# 不得用于写入后复核——「不存在」在前置是正常态，在复核必须是失败（见下个函数）。
exporter_check_anchor_entry_trust() {
    local anchor="${1:-}" o="" uid=""
    if [[ -z "$anchor" ]]; then
        die "锚点路径未定义" "检查 P1_SYSTEMD_UNIT_DIR/SERVICE_NAME" "确认锚点路径后重试"
    fi
    if [[ ! -e "$anchor" && ! -L "$anchor" ]]; then
        say "  [预检查] 锚点尚不存在：$anchor"
        return 0
    fi
    o="$(linux_fs_owner "$anchor")" || die "无法读取锚点属主（fail-closed）：$anchor" "ls -l $anchor" "人工确认该条目来源；不要用 chown 放行"
    uid="${o%%:*}"
    if [[ "$uid" != "0" && "$uid" != "${EUID:-0}" ]]; then
        die "systemd 锚点已存在但属主不可信：$anchor（属主 ${o}，当前 EUID ${EUID:-0}）" "ls -l $anchor" "人工确认该链接来源：确认是遗留误建后删除并重装；不要用 chown 改属主来放行"
    fi
    say "  [预检查] 锚点条目属主可信：$anchor（属主 ${o}）"
    return 0
}

# 第 1-c 条：ensure 之后的复核。语义 = 「必须存在且仍是期望链接」，
# 与 1-b 的前置语义相反，因此必须是独立函数、独立返回码：
#   返回 0 ⇒ 锚点当前存在、是符号链接、目标等于期望值、属主 ∈ {0, EUID}。
#   任一不符 → 1，原因只写 stderr；函数内禁止 die/exit（否则回滚点无法接管），
#   禁止 chown 修正，禁止删除该条目。
exporter_check_anchor_entry_trust_after_ensure() {
    local anchor="${1:-}" expected="${2:-}" o="" uid="" actual=""
    if ! linux_path_is_symlink "$anchor"; then
        warn "systemd 锚点复核失败：锚点不存在或不是符号链接：$anchor"
        return 1
    fi
    actual="$(linux_path_readlink "$anchor" 2>/dev/null)" || actual=""
    if [[ -z "$actual" || "$actual" != "$expected" ]]; then
        warn "systemd 锚点复核失败：锚点目标不符（期望 ${expected:-空}，实际 ${actual:-读不到}）：$anchor"
        return 1
    fi
    o="$(linux_fs_owner "$anchor" 2>/dev/null)" || {
        warn "systemd 锚点复核失败：无法读取锚点属主：$anchor"
        return 1
    }
    uid="${o%%:*}"
    if [[ "$uid" != "0" && "$uid" != "${EUID:-0}" ]]; then
        warn "systemd 锚点复核失败：锚点属主不可信（${o}，当前 EUID ${EUID:-0}）：$anchor"
        return 1
    fi
    say "  [预检查] 锚点复核通过：$anchor → $expected（属主 ${o}）"
    return 0
}

# 入口门组合：先目录链门，再锚点条目门（链门失败时不必再 stat 条目）。
# 安装 preflight 与卸载入口各只调 1 次，禁止内联展开。
exporter_check_anchor_trust() {
    local anchor="${1:-}"
    exporter_check_anchor_dir_trust "${P1_SYSTEMD_UNIT_DIR:-}" || return 1
    exporter_check_anchor_entry_trust "$anchor" || return 1
    return 0
}

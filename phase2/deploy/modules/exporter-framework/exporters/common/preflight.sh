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
        systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        if [[ $managed -eq 0 ]]; then
            die "检测到同名 Exporter 产物/服务（$SERVICE_NAME）但不在本工具 manifest 中，拒绝覆盖/停用" \
                "ls -l $unit $anchor $P1_RUNTIME/$EXPORTER_BIN $CONFIG_FILE 2>/dev/null; systemctl status $SERVICE_NAME --no-pager" \
                "如为其他工具/人工部署，请先改名/移出或人工确认后再安装；本工具不覆盖非受管服务"
        fi
    fi

    if [[ $managed -eq 0 ]]; then
        local frag=""
        if command -v systemctl >/dev/null 2>&1; then
            frag="$(systemctl show -p FragmentPath --value "$SERVICE_NAME.service" 2>/dev/null || true)"
            if [[ -n "$frag" ]] || systemctl is-enabled --quiet "$SERVICE_NAME.service" 2>/dev/null; then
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

    # 锚点必须是本工具 unit 的符号链接
    say "  [预检查] 检查 systemd 锚点：$anchor（期望指向 $unit）"
    if [[ -e "$anchor" || -L "$anchor" ]] && { [[ ! -L "$anchor" ]] || [[ "$(readlink "$anchor" 2>/dev/null || true)" != "$unit" ]]; }; then
        die "systemd 锚点 $anchor 已存在且不是指向 $unit 的符号链接，拒绝覆盖" "ls -l $anchor" "移出/修正该文件后重试"
    fi
    say "  [预检查] systemd 锚点检查通过"

    # 端口占用检查（已存在的本工具服务允许占用）
    say "  [预检查] 检查端口占用：$LISTEN_PORT"
    if command -v ss >/dev/null 2>&1; then
        if systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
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
    if id "$SERVICE_USER" >/dev/null 2>&1; then USER_EXISTED=1; fi
    if getent group "$SERVICE_GROUP" >/dev/null 2>&1; then GROUP_EXISTED=1; fi

    if [[ $GROUP_EXISTED -eq 0 ]]; then
        say "  [执行] 创建系统组：$SERVICE_GROUP"
        groupadd "$SERVICE_GROUP" || die "创建系统组失败：$SERVICE_GROUP" "getent group $SERVICE_GROUP"
        GROUP_CREATED=1
        manifest_add group "$SERVICE_GROUP"
        say "  [记录] manifest 登记 group：$SERVICE_GROUP"
    else
        say "  [说明] 沿用已有系统组：$SERVICE_GROUP"
    fi
    if [[ $USER_EXISTED -eq 0 ]]; then
        say "  [执行] 创建系统用户：$SERVICE_USER（nologin，主组 $SERVICE_GROUP）"
        useradd --no-create-home --shell /usr/sbin/nologin --gid "$SERVICE_GROUP" "$SERVICE_USER" || die "创建系统用户失败：$SERVICE_USER" "id $SERVICE_USER"
        USER_CREATED=1
        manifest_add user "$SERVICE_USER"
        say "  [记录] manifest 登记 user：$SERVICE_USER"
    else
        say "  [说明] 沿用已有系统用户：$SERVICE_USER"
    fi
    ok "系统用户/组就绪：$SERVICE_USER:$SERVICE_GROUP"
}

# shellcheck shell=bash
# 所有 Exporter 共用的安装前检查

exporter_preflight() {
    [[ "${P1_DRY_RUN:-0}" == "1" ]] || need_root
    if [[ -n "${EXPORTER_OFFLINE_BIN:-}" ]]; then
        need_cmd curl sha256sum systemctl ss getent
    else
        need_cmd curl sha256sum python3 systemctl ss getent
    fi
    local arch
    arch="$(uname -m)"
    case "$arch" in
        x86_64) EXPORTER_ARCH="amd64" ;;
        aarch64|arm64) EXPORTER_ARCH="arm64" ;;
        *) die "不支持的架构：$arch" "uname -m" "当前仅支持 amd64/arm64" ;;
    esac
    [[ -n "${MODULE_ID:-}" && -n "${EXPORTER_BIN:-}" ]] || die "Exporter 模块缺少 MODULE_ID/EXPORTER_BIN" "检查 exporters/<组件>/module.conf"
    [[ "${LISTEN_ADDR:-}" == "127.0.0.1" ]] || die "Exporter 只允许监听 127.0.0.1（当前：${LISTEN_ADDR:-空}）" "检查模块配置" "安全要求：不得监听 0.0.0.0/内网地址"
    validate_port "${LISTEN_PORT:-}" || die "Exporter 监听端口非法：${LISTEN_PORT:-空}" "检查模块配置"
    local unit="$P1_SYSTEMD_DIR/$SERVICE_NAME.service" anchor="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"
    local managed=0
    if manifest_has "systemd-unit|$SERVICE_NAME.service|" && { manifest_has "file|$unit|" || manifest_has "symlink|$anchor|$unit" || manifest_has "file|$P1_RUNTIME/$EXPORTER_BIN|"; }; then
        managed=1
    fi
    if [[ -e "$anchor" || -L "$anchor" || -e "$unit" || -e "$P1_RUNTIME/$EXPORTER_BIN" || -e "$CONFIG_FILE" ]] || systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        if [[ $managed -eq 0 ]]; then
            die "检测到同名 Exporter 产物/服务（$SERVICE_NAME）但不在本工具 manifest 中，拒绝覆盖/停用" "ls -l $unit $anchor $P1_RUNTIME/$EXPORTER_BIN $CONFIG_FILE 2>/dev/null; systemctl status $SERVICE_NAME --no-pager" "如为其他工具/人工部署，请先改名/移出或人工确认后再安装；本工具不覆盖非受管服务"
        fi
    fi
    if [[ $managed -eq 0 ]]; then
        local frag=""
        if command -v systemctl >/dev/null 2>&1; then
            frag="$(systemctl show -p FragmentPath --value "$SERVICE_NAME.service" 2>/dev/null || true)"
            if [[ -n "$frag" ]] || systemctl is-enabled --quiet "$SERVICE_NAME.service" 2>/dev/null; then
                die "检测到系统已存在同名单元/已启用服务：$SERVICE_NAME.service（FragmentPath=${frag:-未知}），且不在本工具 manifest 中，拒绝覆盖/停用" "systemctl status $SERVICE_NAME --no-pager; systemctl show -p FragmentPath $SERVICE_NAME.service" "如为其他工具/人工部署，请先改名/移出或人工确认后再安装"
            fi
        fi
        local vf
        for vf in /lib/systemd/system/"$SERVICE_NAME.service" /usr/lib/systemd/system/"$SERVICE_NAME.service" /usr/local/lib/systemd/system/"$SERVICE_NAME.service"; do
            if [[ -e "$vf" ]]; then
                die "检测到系统 vendor 目录已有同名 unit 文件：$vf（非本工具管理），拒绝覆盖/停用" "ls -l $vf" "如为其他工具/人工部署，请先改名/移出或人工确认后再安装"
            fi
        done
    fi
    if [[ -e "$anchor" || -L "$anchor" ]] && { [[ ! -L "$anchor" ]] || [[ "$(readlink "$anchor" 2>/dev/null || true)" != "$unit" ]]; }; then
        die "systemd 锚点 $anchor 已存在且不是指向 $unit 的符号链接，拒绝覆盖" "ls -l $anchor" "移出/修正该文件后重试"
    fi
    if command -v ss >/dev/null 2>&1; then
        if systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
            : # 已存在的本工具服务可占用端口，后续走备份/重装流程
        elif ss -lntp 2>/dev/null | grep -Eq "[:.]${LISTEN_PORT}[[:space:]]"; then
            die "端口 ${LISTEN_PORT} 已被占用（非本服务 ${SERVICE_NAME}）" "ss -lntp | grep ${LISTEN_PORT}" "释放端口或修改模块配置后重试"
        fi
    fi
    info "预检查通过：arch=${EXPORTER_ARCH} 监听=${LISTEN_ADDR}:${LISTEN_PORT} 服务=${SERVICE_NAME}"
}

exporter_ensure_user_group() {
    USER_CREATED=0; GROUP_CREATED=0
    USER_EXISTED=0; GROUP_EXISTED=0
    if id "$SERVICE_USER" >/dev/null 2>&1; then USER_EXISTED=1; fi
    if getent group "$SERVICE_GROUP" >/dev/null 2>&1; then GROUP_EXISTED=1; fi
    if [[ $GROUP_EXISTED -eq 0 ]]; then
        groupadd "$SERVICE_GROUP" 2>/dev/null || die "创建系统组失败：$SERVICE_GROUP" "getent group $SERVICE_GROUP"
        GROUP_CREATED=1
        manifest_add group "$SERVICE_GROUP"
    fi
    if [[ $USER_EXISTED -eq 0 ]]; then
        useradd --no-create-home --shell /usr/sbin/nologin --gid "$SERVICE_GROUP" "$SERVICE_USER" || die "创建系统用户失败：$SERVICE_USER" "id $SERVICE_USER"
        USER_CREATED=1
        manifest_add user "$SERVICE_USER"
    fi
    ok "系统用户/组就绪：$SERVICE_USER:$SERVICE_GROUP"
}

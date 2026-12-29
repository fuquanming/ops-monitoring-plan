# shellcheck shell=bash
# 所有 Exporter 共用：备份、失败回滚（只操作本工具管理的产物；所有关键动作打印路径/结果）

exporter_backup_init() {
    say "  [备份] 准备备份现有产物"
    mkdir -p "$P1_BACKUPS" || die "创建备份目录失败：$P1_BACKUPS" "ls -ld $P1_ROOT"
    linux_fs_chmod 700 "$P1_BACKUPS" 2>/dev/null || warn "设置备份目录权限 700 失败（继续）：$P1_BACKUPS"
    BK_EXPORTER="$(mktemp -d "$P1_BACKUPS/exporter-${MODULE_ID}-$(date +%Y%m%d-%H%M%S).XXXXXX")" || die "创建 Exporter 备份目录失败" "ls -ld $P1_BACKUPS"
    say "  [备份] 备份目录：$BK_EXPORTER"
    BIN_EXISTED=0; CONFIG_EXISTED=0; UNIT_EXISTED=0; SYMLINK_EXISTED=0; ANCHOR_TYPE="none"; MANIFEST_EXISTED=0; SERVICE_WAS_ACTIVE=0; SERVICE_WAS_ENABLED=0
    local anchor="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"

    if [[ -f "$P1_RUNTIME/$EXPORTER_BIN" ]]; then
        BIN_EXISTED=1
        say "  [备份] 旧二进制：$P1_RUNTIME/$EXPORTER_BIN → $BK_EXPORTER/$EXPORTER_BIN"
        cp -a "$P1_RUNTIME/$EXPORTER_BIN" "$BK_EXPORTER/$EXPORTER_BIN" || die "备份旧二进制失败" "ls -ld $BK_EXPORTER"
    fi
    if [[ -f "$CONFIG_FILE" ]]; then
        CONFIG_EXISTED=1
        say "  [备份] 旧配置：$CONFIG_FILE → $BK_EXPORTER/config"
        cp -a "$CONFIG_FILE" "$BK_EXPORTER/config" || die "备份旧配置失败" "ls -ld $BK_EXPORTER"
    fi
    if [[ -f "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" ]]; then
        UNIT_EXISTED=1
        say "  [备份] 旧 unit：$P1_SYSTEMD_DIR/$SERVICE_NAME.service → $BK_EXPORTER/unit.service"
        cp -a "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" "$BK_EXPORTER/unit.service" || die "备份旧 unit 失败" "ls -ld $BK_EXPORTER"
    fi
    if [[ -L "$anchor" ]]; then
        SYMLINK_EXISTED=1; ANCHOR_TYPE="symlink"
        say "  [备份] 旧 systemd 锚点（符号链接）：$anchor → $(readlink "$anchor" 2>/dev/null || true)"
        if readlink "$anchor" > "$BK_EXPORTER/symlink.target" 2>/dev/null; then
            say "  [备份] 已记录旧锚点目标：$BK_EXPORTER/symlink.target"
        else
            warn "记录旧 systemd 锚点目标失败（回滚将使用默认目标）：$anchor"
        fi
    elif [[ -f "$anchor" ]]; then
        ANCHOR_TYPE="file"
        say "  [备份] 旧 systemd 锚点（普通文件）：$anchor → $BK_EXPORTER/anchor.file"
        cp -a "$anchor" "$BK_EXPORTER/anchor.file" || die "备份旧 systemd 锚点文件失败" "ls -ld $BK_EXPORTER"
    fi
    if [[ -f "$P1_MANIFEST" ]]; then
        MANIFEST_EXISTED=1
        say "  [备份] 旧 manifest：$P1_MANIFEST → $BK_EXPORTER/manifest.list"
        cp -a "$P1_MANIFEST" "$BK_EXPORTER/manifest.list" || die "备份 manifest 失败" "ls -ld $P1_STATE"
    fi
    if command -v systemctl >/dev/null 2>&1; then
        if exporter_systemd_is_active "$SERVICE_NAME"; then SERVICE_WAS_ACTIVE=1; fi
        if exporter_systemd_is_enabled "$SERVICE_NAME"; then SERVICE_WAS_ENABLED=1; fi
    fi
    say "  [备份] 原服务状态：active=$SERVICE_WAS_ACTIVE enabled=$SERVICE_WAS_ENABLED"
    ok "已备份到：$BK_EXPORTER（原服务运行状态：active=$SERVICE_WAS_ACTIVE enabled=$SERVICE_WAS_ENABLED）"
}

exporter_rollback() {
    local errs="" anchor="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"
    say "  [回滚] 开始回滚本次安装产物（备份：${BK_EXPORTER:-无}）"

    if command -v systemctl >/dev/null 2>&1; then
        say "  [回滚] 停止/禁用本次服务：$SERVICE_NAME"
        if linux_systemd_disable_now "$SERVICE_NAME"; then
            say "  [回滚] 已停止/禁用本次服务：$SERVICE_NAME"
        else
            warn "回滚：停止/禁用服务失败（继续回滚）：$SERVICE_NAME"
        fi
    fi

    say "  [回滚] 删除本次新建二进制：$P1_RUNTIME/$EXPORTER_BIN"
    rm -f "$P1_RUNTIME/$EXPORTER_BIN" 2>/dev/null || errs="$errs rm-bin"
    say "  [回滚] 删除本次新建配置：$CONFIG_FILE"
    rm -f "$CONFIG_FILE" 2>/dev/null || errs="$errs rm-config"
    say "  [回滚] 删除本次新建 unit：$P1_SYSTEMD_DIR/$SERVICE_NAME.service"
    rm -f "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" 2>/dev/null || errs="$errs rm-unit"
    say "  [回滚] 删除本次新建锚点：$anchor"
    rm -f "$anchor" 2>/dev/null || errs="$errs rm-anchor"

    if [[ "${BIN_EXISTED:-0}" -eq 1 && -f "$BK_EXPORTER/$EXPORTER_BIN" ]]; then
        say "  [回滚] 恢复旧二进制：$BK_EXPORTER/$EXPORTER_BIN → $P1_RUNTIME/$EXPORTER_BIN"
        linux_fs_install_file 0755 "$BK_EXPORTER/$EXPORTER_BIN" "$P1_RUNTIME/$EXPORTER_BIN" 2>/dev/null || errs="$errs restore-bin"
    fi
    if [[ "${CONFIG_EXISTED:-0}" -eq 1 && -f "$BK_EXPORTER/config" ]]; then
        say "  [回滚] 恢复旧配置：$BK_EXPORTER/config → $CONFIG_FILE"
        linux_fs_install_file 600 "$BK_EXPORTER/config" "$CONFIG_FILE" 2>/dev/null || errs="$errs restore-config"
    fi
    if [[ "${UNIT_EXISTED:-0}" -eq 1 && -f "$BK_EXPORTER/unit.service" ]]; then
        say "  [回滚] 恢复旧 unit：$BK_EXPORTER/unit.service → $P1_SYSTEMD_DIR/$SERVICE_NAME.service"
        linux_fs_install_file 644 "$BK_EXPORTER/unit.service" "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" 2>/dev/null || errs="$errs restore-unit"
    fi
    if [[ "${ANCHOR_TYPE:-none}" == "symlink" ]]; then
        say "  [回滚] 恢复旧 systemd 锚点符号链接：$anchor"
        mkdir -p "$P1_SYSTEMD_UNIT_DIR" 2>/dev/null || true
        ln -sfn "$(cat "$BK_EXPORTER/symlink.target" 2>/dev/null || echo "$P1_SYSTEMD_DIR/$SERVICE_NAME.service")" "$anchor" 2>/dev/null || errs="$errs restore-symlink"
    elif [[ "${ANCHOR_TYPE:-none}" == "file" ]]; then
        say "  [回滚] 恢复旧 systemd 锚点文件：$anchor"
        mkdir -p "$P1_SYSTEMD_UNIT_DIR" 2>/dev/null || true
        linux_fs_install_file 644 "$BK_EXPORTER/anchor.file" "$anchor" 2>/dev/null || errs="$errs restore-anchor-file"
    fi
    if [[ "${MANIFEST_EXISTED:-0}" -eq 1 && -f "$BK_EXPORTER/manifest.list" ]]; then
        say "  [回滚] 恢复旧 manifest：$BK_EXPORTER/manifest.list → $P1_MANIFEST"
        cp -a "$BK_EXPORTER/manifest.list" "$P1_MANIFEST" 2>/dev/null || errs="$errs restore-manifest"
    elif [[ "${MANIFEST_EXISTED:-0}" -eq 0 ]]; then
        say "  [回滚] 删除本次新建 manifest：$P1_MANIFEST"
        rm -f "$P1_MANIFEST" 2>/dev/null || true
    fi
    if [[ "${SECRETS_DIR_CREATED:-0}" -eq 1 ]]; then
        say "  [回滚] 删除本次新建的 secrets 目录（仅空目录）：$P1_SECRETS"
        if rmdir "$P1_SECRETS" 2>/dev/null; then
            say "  [回滚] 已删除空 secrets 目录：$P1_SECRETS"
        else
            say "  [回滚] secrets 目录非空或删除失败，保留：$P1_SECRETS"
        fi
    fi
    if [[ "${USER_CREATED:-0}" -eq 1 && "${USER_EXISTED:-0}" -eq 0 ]] && linux_identity_user_exists "$SERVICE_USER"; then
        say "  [回滚] 删除本次新建系统用户：$SERVICE_USER"
        linux_identity_delete_user "$SERVICE_USER" >/dev/null 2>&1 || errs="$errs userdel"
    fi
    if [[ "${GROUP_CREATED:-0}" -eq 1 && "${GROUP_EXISTED:-0}" -eq 0 ]] && linux_identity_group_exists "$SERVICE_GROUP"; then
        say "  [回滚] 删除本次新建系统组：$SERVICE_GROUP"
        linux_identity_delete_group "$SERVICE_GROUP" >/dev/null 2>&1 || errs="$errs groupdel"
    fi
    if command -v systemctl >/dev/null 2>&1; then
        say "  [回滚] systemctl daemon-reload"
        linux_systemd_daemon_reload >/dev/null 2>&1 || errs="$errs daemon-reload"
        if [[ "${SERVICE_WAS_ACTIVE:-0}" -eq 1 && -f "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" ]]; then
            say "  [回滚] 恢复原服务 active 状态：$SERVICE_NAME（enable + restart）"
            linux_systemd_enable "$SERVICE_NAME" >/dev/null 2>&1 || errs="$errs enable-old"
            linux_systemd_restart "$SERVICE_NAME" >/dev/null 2>&1 || errs="$errs restart-old"
            exporter_systemd_is_active "$SERVICE_NAME" || errs="$errs old-service-not-active"
        elif [[ "${SERVICE_WAS_ENABLED:-0}" -eq 1 && -f "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" ]]; then
            say "  [回滚] 恢复原服务 enabled 状态：$SERVICE_NAME"
            linux_systemd_enable "$SERVICE_NAME" >/dev/null 2>&1 || errs="$errs enable-old"
        fi
    fi
    if [[ -n "$errs" ]]; then
        warn "回滚存在失败项：${errs}；备份保留：$BK_EXPORTER"
        return 1
    fi
    ok "已回滚到安装前状态（备份保留：$BK_EXPORTER）"
    return 0
}

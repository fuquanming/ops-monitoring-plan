# shellcheck shell=bash
# 所有 Exporter 共用：备份、失败回滚（只操作本工具管理的产物）

exporter_backup_init() {
    mkdir -p "$P1_BACKUPS" || die "创建备份目录失败：$P1_BACKUPS" "ls -ld $P1_ROOT"
    chmod 700 "$P1_BACKUPS" 2>/dev/null || true
    BK_EXPORTER="$(mktemp -d "$P1_BACKUPS/exporter-${MODULE_ID}-$(date +%Y%m%d-%H%M%S).XXXXXX")" || die "创建 Exporter 备份目录失败" "ls -ld $P1_BACKUPS"
    BIN_EXISTED=0; CONFIG_EXISTED=0; UNIT_EXISTED=0; SYMLINK_EXISTED=0; ANCHOR_TYPE="none"; MANIFEST_EXISTED=0; SERVICE_WAS_ACTIVE=0; SERVICE_WAS_ENABLED=0
    local anchor="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"
    [[ -f "$P1_RUNTIME/$EXPORTER_BIN" ]] && { BIN_EXISTED=1; cp -a "$P1_RUNTIME/$EXPORTER_BIN" "$BK_EXPORTER/$EXPORTER_BIN" || die "备份旧二进制失败" "ls -ld $BK_EXPORTER"; }
    [[ -f "$CONFIG_FILE" ]] && { CONFIG_EXISTED=1; cp -a "$CONFIG_FILE" "$BK_EXPORTER/config" || die "备份旧配置失败" "ls -ld $BK_EXPORTER"; }
    [[ -f "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" ]] && { UNIT_EXISTED=1; cp -a "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" "$BK_EXPORTER/unit.service" || die "备份旧 unit 失败" "ls -ld $BK_EXPORTER"; }
    if [[ -L "$anchor" ]]; then
        SYMLINK_EXISTED=1; ANCHOR_TYPE="symlink"; readlink "$anchor" > "$BK_EXPORTER/symlink.target" || true
    elif [[ -f "$anchor" ]]; then
        ANCHOR_TYPE="file"; cp -a "$anchor" "$BK_EXPORTER/anchor.file" || die "备份旧 systemd 锚点文件失败" "ls -ld $BK_EXPORTER"
    fi
    if [[ -f "$P1_MANIFEST" ]]; then MANIFEST_EXISTED=1; cp -a "$P1_MANIFEST" "$BK_EXPORTER/manifest.list" || die "备份 manifest 失败" "ls -ld $P1_STATE"; fi
    if command -v systemctl >/dev/null 2>&1; then
        if systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then SERVICE_WAS_ACTIVE=1; fi
        if systemctl is-enabled --quiet "$SERVICE_NAME" 2>/dev/null; then SERVICE_WAS_ENABLED=1; fi
    fi
    ok "已备份到：$BK_EXPORTER（原服务运行状态：active=$SERVICE_WAS_ACTIVE enabled=$SERVICE_WAS_ENABLED）"
}

exporter_rollback() {
    local errs="" anchor="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"
    if command -v systemctl >/dev/null 2>&1; then
        systemctl disable --now "$SERVICE_NAME" >/dev/null 2>&1 || true
    fi
    rm -f "$P1_RUNTIME/$EXPORTER_BIN" 2>/dev/null || errs="$errs rm-bin"
    rm -f "$CONFIG_FILE" 2>/dev/null || errs="$errs rm-config"
    rm -f "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" 2>/dev/null || errs="$errs rm-unit"
    rm -f "$anchor" 2>/dev/null || errs="$errs rm-anchor"
    if [[ "${BIN_EXISTED:-0}" -eq 1 && -f "$BK_EXPORTER/$EXPORTER_BIN" ]]; then install -m 0755 "$BK_EXPORTER/$EXPORTER_BIN" "$P1_RUNTIME/$EXPORTER_BIN" 2>/dev/null || errs="$errs restore-bin"; fi
    if [[ "${CONFIG_EXISTED:-0}" -eq 1 && -f "$BK_EXPORTER/config" ]]; then install -m 600 "$BK_EXPORTER/config" "$CONFIG_FILE" 2>/dev/null || errs="$errs restore-config"; fi
    if [[ "${UNIT_EXISTED:-0}" -eq 1 && -f "$BK_EXPORTER/unit.service" ]]; then install -m 644 "$BK_EXPORTER/unit.service" "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" 2>/dev/null || errs="$errs restore-unit"; fi
    if [[ "${ANCHOR_TYPE:-none}" == "symlink" ]]; then
        mkdir -p "$P1_SYSTEMD_UNIT_DIR" 2>/dev/null || true
        ln -sfn "$(cat "$BK_EXPORTER/symlink.target" 2>/dev/null || echo "$P1_SYSTEMD_DIR/$SERVICE_NAME.service")" "$anchor" 2>/dev/null || errs="$errs restore-symlink"
    elif [[ "${ANCHOR_TYPE:-none}" == "file" ]]; then
        mkdir -p "$P1_SYSTEMD_UNIT_DIR" 2>/dev/null || true
        install -m 644 "$BK_EXPORTER/anchor.file" "$anchor" 2>/dev/null || errs="$errs restore-anchor-file"
    fi
    if [[ "${MANIFEST_EXISTED:-0}" -eq 1 && -f "$BK_EXPORTER/manifest.list" ]]; then
        cp -a "$BK_EXPORTER/manifest.list" "$P1_MANIFEST" 2>/dev/null || errs="$errs restore-manifest"
    elif [[ "${MANIFEST_EXISTED:-0}" -eq 0 ]]; then
        rm -f "$P1_MANIFEST" 2>/dev/null || true
    fi
    if [[ "${SECRETS_DIR_CREATED:-0}" -eq 1 ]]; then rmdir "$P1_SECRETS" 2>/dev/null || true; fi
    if [[ "${USER_CREATED:-0}" -eq 1 && "${USER_EXISTED:-0}" -eq 0 ]] && id "$SERVICE_USER" >/dev/null 2>&1; then
        userdel "$SERVICE_USER" >/dev/null 2>&1 || errs="$errs userdel"
    fi
    if [[ "${GROUP_CREATED:-0}" -eq 1 && "${GROUP_EXISTED:-0}" -eq 0 ]] && getent group "$SERVICE_GROUP" >/dev/null 2>&1; then
        groupdel "$SERVICE_GROUP" >/dev/null 2>&1 || errs="$errs groupdel"
    fi
    if command -v systemctl >/dev/null 2>&1; then
        systemctl daemon-reload >/dev/null 2>&1 || errs="$errs daemon-reload"
        if [[ "${SERVICE_WAS_ACTIVE:-0}" -eq 1 && -f "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" ]]; then
            systemctl enable "$SERVICE_NAME" >/dev/null 2>&1 || errs="$errs enable-old"
            systemctl restart "$SERVICE_NAME" >/dev/null 2>&1 || errs="$errs restart-old"
            systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null || errs="$errs old-service-not-active"
        elif [[ "${SERVICE_WAS_ENABLED:-0}" -eq 1 && -f "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" ]]; then
            systemctl enable "$SERVICE_NAME" >/dev/null 2>&1 || errs="$errs enable-old"
        fi
    fi
    if [[ -n "$errs" ]]; then
        warn "回滚存在失败项：${errs}；备份保留：$BK_EXPORTER"
        return 1
    fi
    ok "已回滚到安装前状态（备份保留：$BK_EXPORTER）"
    return 0
}

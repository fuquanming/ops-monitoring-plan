# shellcheck shell=bash
# systemd 安装/启动（全部锚点与 node_exporter 一致；每步打印动作与结果）

exporter_install_systemd() {
    local unit="$P1_SYSTEMD_DIR/$SERVICE_NAME.service"
    local anchor="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"

    say "  [systemd] 创建/确认 systemd 目录：$P1_SYSTEMD_DIR"
    mkdir -p "$P1_SYSTEMD_DIR" || die "创建 systemd 目录失败：$P1_SYSTEMD_DIR" "ls -ld $P1_ETC"
    say "  [systemd] 渲染 unit 文件：$unit（模板：$MODULE_DIR/$UNIT_TEMPLATE）"
    module_render_unit "$unit" || die "渲染 unit 失败：$unit" "检查模板与模块配置"
    linux_fs_chmod 644 "$unit" || die "设置 unit 权限 644 失败：$unit" "ls -l $unit"
    say "  [systemd] 设置 unit 权限 644：$unit"
    manifest_add file "$unit"
    say "  [记录] manifest 登记文件：$unit"
    say "  [systemd] 创建/确认服务锚点符号链接：$anchor → $unit"
    linux_path_symlink_ensure "$anchor" "$unit" || die "创建 systemd 符号链接失败（已存在且指向他处时拒绝覆盖）：$anchor → $unit" "ls -l $anchor $unit"
    exporter_check_anchor_entry_trust_after_ensure "$anchor" "$unit" || die "systemd 锚点复核失败：$anchor（原因见上一条 stderr）" "ls -l $anchor" "确认锚点来源后重装；不要用 chown 放行"
    manifest_add symlink "$anchor" "$unit"
    say "  [记录] manifest 登记 symlink：$anchor → $unit"
    manifest_add systemd-unit "$SERVICE_NAME.service"
    say "  [记录] manifest 登记 systemd-unit：$SERVICE_NAME.service"
    say "  [systemd] 执行：systemctl daemon-reload"
    linux_systemd_daemon_reload || die "systemctl daemon-reload 失败" "systemctl status $SERVICE_NAME"
    say "  [systemd] 执行：systemctl enable $SERVICE_NAME"
    linux_systemd_enable "$SERVICE_NAME" || die "systemctl enable $SERVICE_NAME 失败" "systemctl status $SERVICE_NAME"
    say "  [systemd] 执行：systemctl restart $SERVICE_NAME"
    linux_systemd_restart "$SERVICE_NAME" || die "启动 $SERVICE_NAME 失败" "systemctl status $SERVICE_NAME --no-pager -l; journalctl -u $SERVICE_NAME -n 30"
    sleep 1
    say "  [systemd] 等待 1 秒后进入服务校验：$SERVICE_NAME"
    ok "systemd 服务已启动：$SERVICE_NAME"
}

# ---------------------------------------------------------------------------
# 调用方谓词（M2-3 批 1 新增；Adapter 保留白名单，策略在调用方）
# 形态由设计稿 §0.6 Q5 冻结：
#   - is_active：rc=2（无法判定）按「非 active」处理
#   - is_enabled：rc=2 原样上报，不折叠成 1；enabled/static 视为「已启用」
# 真值表由 R-33 驱动；Linux 实测见 M2-3-B0-开工前置证据记录.md §2.5/§2.6
# P2-4（G4 审计裁定）：enabled-runtime / linked 同属「已启用」，一并计入，
#   否则这两态下 SERVICE_WAS_ENABLED=0，回滚不恢复原启用态。
# ---------------------------------------------------------------------------
exporter_systemd_is_active() {
    local s
    s="$(linux_systemd_is_active "${1:-}" 2>/dev/null)" || return 1
    [[ "$s" == "active" ]]
}

exporter_systemd_is_enabled() {
    local s
    s="$(linux_systemd_is_enabled "${1:-}" 2>/dev/null)" || return 2
    [[ "$s" == "enabled" || "$s" == "enabled-runtime" || "$s" == "linked" || "$s" == "static" ]]
}

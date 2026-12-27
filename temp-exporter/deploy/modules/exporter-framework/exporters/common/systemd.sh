# shellcheck shell=bash
# systemd 安装/启动（全部锚点与 node_exporter 一致）

exporter_install_systemd() {
    mkdir -p "$P1_SYSTEMD_DIR" || die "创建 systemd 目录失败：$P1_SYSTEMD_DIR" "ls -ld $P1_ETC"
    local unit="$P1_SYSTEMD_DIR/$SERVICE_NAME.service"
    module_render_unit "$unit" || die "渲染 unit 失败：$unit" "检查模板与模块配置"
    chmod 644 "$unit"
    manifest_add file "$unit"
    ln -sfn "$unit" "$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service" || die "创建 systemd 符号链接失败" "ls -ld $P1_SYSTEMD_UNIT_DIR"
    manifest_add symlink "$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service" "$unit"
    manifest_add systemd-unit "$SERVICE_NAME.service"
    systemctl daemon-reload || die "systemctl daemon-reload 失败" "systemctl status $SERVICE_NAME"
    systemctl enable "$SERVICE_NAME" >/dev/null 2>&1 || die "systemctl enable $SERVICE_NAME 失败" "systemctl status $SERVICE_NAME"
    systemctl restart "$SERVICE_NAME" || die "启动 $SERVICE_NAME 失败" "systemctl status $SERVICE_NAME --no-pager -l; journalctl -u $SERVICE_NAME -n 30"
    sleep 1
    ok "systemd 服务已启动：$SERVICE_NAME"
}

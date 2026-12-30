# shellcheck shell=bash
# 安全审计（安装后/verify 共用）

exporter_security_audit() {
    local fail=0 mode unit anchor owner f
    unit="$P1_SYSTEMD_DIR/$SERVICE_NAME.service"
    anchor="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"
    say "  [审计] 开始安全审计：二进制/配置/unit/锚点/用户/服务/监听/本机 metrics"
    say "  [审计] 检查二进制与配置：$P1_RUNTIME/$EXPORTER_BIN、$CONFIG_FILE"
    if [[ ! -f "$P1_RUNTIME/$EXPORTER_BIN" ]]; then warn "安全审计：二进制不存在：$P1_RUNTIME/$EXPORTER_BIN"; fail=$((fail+1)); fi
    if [[ ! -f "$CONFIG_FILE" ]]; then warn "安全审计：配置文件不存在：$CONFIG_FILE"; fail=$((fail+1)); else
        mode="$(linux_fs_mode "$CONFIG_FILE" 2>/dev/null)" || mode='?'
        say "  [审计] 配置权限：$mode（期望 600）"
        [[ "$mode" == "600" ]] || { warn "安全审计：配置权限不是 600（$mode）：$CONFIG_FILE"; fail=$((fail+1)); }
    fi
    for f in "$P1_RUNTIME/$EXPORTER_BIN" "$CONFIG_FILE" "$unit"; do
        [[ -f "$f" ]] || continue
        owner="$(linux_fs_owner "$f" 2>/dev/null)" || owner="unknown"
        say "  [审计] 属主检查：$f → $owner（期望 0:0）"
        [[ "$owner" == "0:0" ]] || { warn "安全审计：属主不是 0:0（$owner）：$f"; fail=$((fail+1)); }
    done
    say "  [审计] 检查 unit 加固与 ExecStart 凭据关键字：$unit"
    if [[ ! -f "$unit" ]]; then warn "安全审计：systemd unit 不存在：$unit"; fail=$((fail+1)); else
        if grep -qiE 'PASSWORD|TOKEN|SECRET' <<< "$(grep -E '^ExecStart=' "$unit" || true)"; then
            warn "安全审计：unit ExecStart 含凭据关键字"; fail=$((fail+1))
        fi
        for h in 'NoNewPrivileges=true' 'ProtectSystem=full' 'ProtectHome=true' 'PrivateTmp=true'; do
            grep -qxF "$h" "$unit" || { warn "安全审计：unit 加固项缺失（$h）：$unit"; fail=$((fail+1)); }
        done
    fi
    say "  [审计] 检查 systemd 锚点：$anchor"
    if ! linux_path_is_symlink "$anchor"; then
        warn "安全审计：systemd 锚点不是符号链接：$anchor"; fail=$((fail+1))
    elif [[ "$(linux_path_readlink "$anchor" 2>/dev/null || true)" != "$unit" ]]; then
        warn "安全审计：systemd 锚点未指向 $unit（实际：$(linux_path_readlink "$anchor" 2>/dev/null || echo '?')）"; fail=$((fail+1))
    else
        say "  [审计] 锚点指向正确：$anchor → $unit"
    fi
    local rc_id=0
    linux_identity_user_exists "$SERVICE_USER" || rc_id=$?
    case "$rc_id" in
        0) say "  [审计] 系统用户存在：$SERVICE_USER" ;;
        1) warn "安全审计：系统用户不存在：$SERVICE_USER"; fail=$((fail+1)) ;;
        *) warn "安全审计：无法判定系统用户是否存在：$SERVICE_USER（查询返回 $rc_id）"; fail=$((fail+1)) ;;
    esac
    say "  [审计] 检查服务运行状态：$SERVICE_NAME"
    if command -v systemctl >/dev/null 2>&1 && ! exporter_systemd_is_active "$SERVICE_NAME"; then warn "安全审计：服务未运行：$SERVICE_NAME"; fail=$((fail+1)); fi
    if command -v ss >/dev/null 2>&1; then
        local listens bad
        say "  [审计] 检查监听地址（期望仅 127.0.0.1:$LISTEN_PORT）"
        listens="$(ss -lntp 2>/dev/null | grep -E "[:.]${LISTEN_PORT}[[:space:]]" || true)"
        if [[ -z "$listens" ]]; then warn "安全审计：未发现 ${LISTEN_PORT} 监听"; fail=$((fail+1)); fi
        bad="$(grep -vE "127\.0\.0\.1:${LISTEN_PORT}([[:space:]]|$)" <<< "$listens" || true)"
        if [[ -n "$bad" ]]; then warn "安全审计：Exporter 未仅监听 127.0.0.1:${LISTEN_PORT}：$(tr '\n' ' ' <<< "$bad")"; fail=$((fail+1)); fi
    fi
    local code
    say "  [审计] 请求本机 metrics：http://${LISTEN_ADDR}:${LISTEN_PORT}/metrics"
    code="$(curl --noproxy '*' -sS -m 5 -o /dev/null -w '%{http_code}' "http://${LISTEN_ADDR}:${LISTEN_PORT}/metrics" 2>/dev/null || echo 000)"
    say "  [审计] 本机 /metrics HTTP 状态：$code（期望 200）"
    if [[ "$code" != "200" ]]; then warn "安全审计：本机 http://${LISTEN_ADDR}:${LISTEN_PORT}/metrics 返回 ${code:-000}（期望 200）"; fail=$((fail+1)); fi
    if declare -F module_security_extra >/dev/null 2>&1; then
        say "  [审计] 执行模块安全扩展检查：module_security_extra"
        if ! module_security_extra; then fail=$((fail+1)); fi
    else
        say "  [审计] 模块未提供 module_security_extra（可选，跳过）"
    fi
    if [[ $fail -gt 0 ]]; then
        die "安全审计未通过（失败项：$fail）" "检查 $CONFIG_FILE / $unit / systemctl status $SERVICE_NAME / ss -lntp | grep $LISTEN_PORT" "修复后重跑 install-exporter.sh verify $MODULE_ID"
    fi
    ok "安全审计通过：仅监听 ${LISTEN_ADDR}:${LISTEN_PORT}、配置 600/0:0、unit 四项加固、锚点指向正确、本机 /metrics 200"
}

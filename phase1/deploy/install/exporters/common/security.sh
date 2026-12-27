# shellcheck shell=bash
# 安全审计（安装后/verify 共用）

exporter_security_audit() {
    local fail=0 mode unit anchor owner f
    unit="$P1_SYSTEMD_DIR/$SERVICE_NAME.service"
    anchor="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"
    if [[ ! -f "$P1_RUNTIME/$EXPORTER_BIN" ]]; then warn "安全审计：二进制不存在：$P1_RUNTIME/$EXPORTER_BIN"; fail=$((fail+1)); fi
    if [[ ! -f "$CONFIG_FILE" ]]; then warn "安全审计：配置文件不存在：$CONFIG_FILE"; fail=$((fail+1)); else
        mode="$(stat -c '%a' "$CONFIG_FILE" 2>/dev/null || echo '?')"
        [[ "$mode" == "600" ]] || { warn "安全审计：配置权限不是 600（$mode）：$CONFIG_FILE"; fail=$((fail+1)); }
    fi
    for f in "$P1_RUNTIME/$EXPORTER_BIN" "$CONFIG_FILE" "$unit"; do
        [[ -f "$f" ]] || continue
        owner="$(stat -c '%U:%G' "$f" 2>/dev/null || echo 'unknown')"
        [[ "$owner" == "root:root" ]] || { warn "安全审计：属主不是 root:root（$owner）：$f"; fail=$((fail+1)); }
    done
    if [[ ! -f "$unit" ]]; then warn "安全审计：systemd unit 不存在：$unit"; fail=$((fail+1)); else
        if grep -qiE 'PASSWORD|TOKEN|SECRET' <<< "$(grep -E '^ExecStart=' "$unit" || true)"; then
            warn "安全审计：unit ExecStart 含凭据关键字"; fail=$((fail+1))
        fi
        for h in 'NoNewPrivileges=true' 'ProtectSystem=full' 'ProtectHome=true' 'PrivateTmp=true'; do
            grep -qxF "$h" "$unit" || { warn "安全审计：unit 加固项缺失（$h）：$unit"; fail=$((fail+1)); }
        done
    fi
    if [[ ! -L "$anchor" ]]; then
        warn "安全审计：systemd 锚点不是符号链接：$anchor"; fail=$((fail+1))
    elif [[ "$(readlink "$anchor" 2>/dev/null || true)" != "$unit" ]]; then
        warn "安全审计：systemd 锚点未指向 $unit（实际：$(readlink "$anchor" 2>/dev/null || echo '?')）"; fail=$((fail+1))
    fi
    if ! id "$SERVICE_USER" >/dev/null 2>&1; then warn "安全审计：系统用户不存在：$SERVICE_USER"; fail=$((fail+1)); fi
    if command -v systemctl >/dev/null 2>&1 && ! systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then warn "安全审计：服务未运行：$SERVICE_NAME"; fail=$((fail+1)); fi
    if command -v ss >/dev/null 2>&1; then
        local listens bad
        listens="$(ss -lntp 2>/dev/null | grep -E "[:.]${LISTEN_PORT}[[:space:]]" || true)"
        if [[ -z "$listens" ]]; then warn "安全审计：未发现 ${LISTEN_PORT} 监听"; fail=$((fail+1)); fi
        bad="$(grep -vE "127\.0\.0\.1:${LISTEN_PORT}([[:space:]]|$)" <<< "$listens" || true)"
        if [[ -n "$bad" ]]; then warn "安全审计：Exporter 未仅监听 127.0.0.1:${LISTEN_PORT}：$(tr '\n' ' ' <<< "$bad")"; fail=$((fail+1)); fi
    fi
    local code
    code="$(curl --noproxy '*' -sS -m 5 -o /dev/null -w '%{http_code}' "http://${LISTEN_ADDR}:${LISTEN_PORT}/metrics" 2>/dev/null || echo 000)"
    if [[ "$code" != "200" ]]; then warn "安全审计：本机 http://${LISTEN_ADDR}:${LISTEN_PORT}/metrics 返回 ${code:-000}（期望 200）"; fail=$((fail+1)); fi
    if declare -F module_security_extra >/dev/null 2>&1; then
        if ! module_security_extra; then fail=$((fail+1)); fi
    fi
    if [[ $fail -gt 0 ]]; then
        die "安全审计未通过（失败项：$fail）" "检查 $CONFIG_FILE / $unit / systemctl status $SERVICE_NAME / ss -lntp | grep $LISTEN_PORT" "修复后重跑 install-exporter.sh verify $MODULE_ID"
    fi
    ok "安全审计通过：仅监听 ${LISTEN_ADDR}:${LISTEN_PORT}、配置 600/root:root、unit 四项加固、锚点指向正确、本机 /metrics 200"
}

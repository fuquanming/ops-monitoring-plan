# shellcheck shell=bash
# Node 专属 verify 扩展（基础检查/安全审计由 install-exporter.sh 执行；只读）

module_verify_extra() {
    local body ver tf
    say "  [校验] 请求指标：http://${LISTEN_ADDR}:${LISTEN_PORT}/metrics"
    body="$(curl --noproxy '*' -sS -m 5 "http://${LISTEN_ADDR}:${LISTEN_PORT}/metrics" 2>/dev/null || true)"
    grep -qE '^node_exporter_build_info\{' <<< "$body" \
        || die "指标未包含 node_exporter_build_info" "curl -s http://${LISTEN_ADDR}:${LISTEN_PORT}/metrics | head" "确认二进制来源后重试"
    # 必须用 [{,]version=" 锚定标签边界：直接匹配 version=" 会被同一行的 goversion="go1.xx"
    # 抢先命中（节点指标里 goversion 排在 version 之前），导致版本比对恒失败。
    ver="$(awk '$1 ~ /^node_exporter_build_info\{/ { if (match($0, /[{,]version="[^"]*"/)) { s=substr($0, RSTART, RLENGTH); sub(/^[{,]version="/, "", s); sub(/"$/, "", s); print s; exit } }' <<< "$body")"
    say "  [校验] 指标 version=${ver:-空}（声明 ${EXPORTER_VERSION}）"
    [[ "$ver" == "$EXPORTER_VERSION" ]] \
        || die "二进制版本与模块声明不一致：实际=${ver:-空} 声明=${EXPORTER_VERSION}" \
               "curl -s http://${LISTEN_ADDR}:${LISTEN_PORT}/metrics | grep node_exporter_build_info" \
               "更换匹配版本 --bin，或同步 module.conf"
    tf="$(awk '$1 ~ /^node_scrape_collector_success\{/ && /collector="textfile"/ { print $2; exit }' <<< "$body")"
    say "  [校验] textfile collector 成功标记=${tf:-空}"
    [[ "$tf" == "1" ]] || die "textfile collector 未成功（值=${tf:-空}）" "ls -ld $P1_TEXTFILE; journalctl -u $SERVICE_NAME -n 50" "修正目录属主/权限后重试"
    _node_check_textfile_dir_state
    ok "Node Exporter 指标正常：version=$ver，textfile collector OK"
}

# 由 exporter_security_audit 在安装末尾与 verify 中调用；返回非零计一次失败
module_security_extra() {
    local unit="$P1_SYSTEMD_DIR/$SERVICE_NAME.service" rc=0
    _node_foreign_hits || rc=1                          # 归属复检（含幂等路径）
    _node_mode_is "$P1_RUNTIME/$EXPORTER_BIN" 755 \
        || { warn "安全审计：二进制权限不是 755（$(linux_fs_mode "$P1_RUNTIME/$EXPORTER_BIN" 2>/dev/null || echo '?')）"; rc=1; }
    _node_mode_is "$unit" 644 \
        || { warn "安全审计：unit 权限不是 644（$(linux_fs_mode "$unit" 2>/dev/null || echo '?')）"; rc=1; }
    # config 600 已由 security.sh:11-15 覆盖，不重复断言
    _node_unit_pins_ok \
        || { warn "安全审计：unit 未钉死 User=/Group=/SupplementaryGroups=（D-20）"; rc=1; }
    _NODE_ID_WHY=""
    _node_identity_account_ok || { warn "安全审计：账户身份不合规（$_NODE_ID_WHY）"; rc=1; }
    _node_identity_shell_ok   || { warn "安全审计：账户身份不合规（$_NODE_ID_WHY）"; rc=1; }
    _node_identity_groups_ok  || { warn "安全审计：账户身份不合规（$_NODE_ID_WHY）"; rc=1; }
    return "$rc"
}

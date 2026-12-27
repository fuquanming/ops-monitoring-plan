# shellcheck shell=bash
# Redis 专属 verify 扩展（公共安全审计/基础检查由 install-exporter.sh 执行）

module_verify_extra() {
    local body val
    body="$(curl --noproxy '*' -sS -m 5 "http://${LISTEN_ADDR}:${LISTEN_PORT}/metrics" 2>/dev/null || true)"
    if ! grep -q '^redis_up' <<< "$body"; then
        die "Redis Exporter 指标未包含 redis_up（可能版本不兼容/Exporter 异常）" "curl -s http://${LISTEN_ADDR}:${LISTEN_PORT}/metrics | head; journalctl -u $SERVICE_NAME -n 50" "确认 redis_exporter 版本/指标后重试"
    fi
    val="$(awk '$1=="redis_up"{print $2; exit}' <<< "$body")"
    if [[ "$val" != "1" ]]; then
        die "Redis 连通性检查失败：redis_up=${val:-空}（请检查 Redis 地址/端口/密码配置；Exporter 已监听但连不上 Redis）" "journalctl -u $SERVICE_NAME -n 50; grep -v REDIS_PASSWORD $CONFIG_FILE 2>/dev/null" "确认 Redis 地址/端口/密码后重跑 install/verify"
    fi
    ok "Redis Exporter 指标正常：redis_up=1"
}

module_security_extra() {
    local secret="${REDIS_PASSWORD:-}"
    [[ -n "$secret" ]] || return 0
    local f
    for f in "${P1_LOG_FILE:-}" "${P1_EVIDENCE_FILE:-}" "${P1_AUDIT_LOG:-}"; do
        [[ -n "$f" && -f "$f" ]] || continue
        if grep -Fq -- "$secret" "$f" 2>/dev/null; then
            die "安全审计：日志/证据中发现 Redis 密码明文：$f" "检查安装/审计输出脱敏逻辑" "清理泄露日志并修复后重试"
        fi
    done
    return 0
}

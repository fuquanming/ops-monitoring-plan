# shellcheck shell=bash
# =============================================================================
# Linux 适配层：下载源连通性探测（纯 Bash + curl，不依赖额外语言运行时）
# 说明：
#   - 只做无副作用只读探测，不下载大文件、不写文件、不带凭据；
#   - 先 HEAD；某些站点拒绝 HEAD（403/405/501）时用 Range GET 兜底；
#   - 探测失败只能说明“目标下载源不可达”，不能说明整个外网不可用。
# =============================================================================

# 探测下载源是否可达。
# 参数：$1 下载 URL
# 返回：0=可达；1=不可达；详细原因写入全局 NETWORK_PROBE_DETAIL
network_probe_info() {
    printf '  [探测] %s\n' "$*"
}

adapter_probe_download_source() {
    local url="${1:-}"
    local http_code=""
    local started_at ended_at

    NETWORK_PROBE_DETAIL=""
    NETWORK_PROBE_ELAPSED="0"
    started_at="$(date +%s 2>/dev/null || echo 0)"

    if [[ -z "$url" ]]; then
        NETWORK_PROBE_DETAIL="未配置下载 URL"
        return 1
    fi

    network_probe_info "目标下载源：$url"
    network_probe_info "尝试 HEAD（连接 3s / 总 5s）"
    # 1) 首选 HEAD（跟随重定向，短超时）
    if curl --noproxy '*' -fsSIL --connect-timeout 3 --max-time 5 "$url" >/dev/null 2>&1; then
        ended_at="$(date +%s 2>/dev/null || echo 0)"
        NETWORK_PROBE_ELAPSED=$((ended_at - started_at))
        NETWORK_PROBE_DETAIL="HEAD 可达（耗时 ${NETWORK_PROBE_ELAPSED}s）"
        network_probe_info "HEAD 可达（耗时 ${NETWORK_PROBE_ELAPSED}s）"
        return 0
    fi

    network_probe_info "HEAD 失败，改用 Range GET 0-0 兜底"
    # 2) HEAD 失败时用 Range GET 兜底（只取 0-0 字节）
    http_code="$(curl --noproxy '*' -sS -L -r 0-0 \
        --connect-timeout 3 --max-time 5 \
        -o /dev/null -w '%{http_code}' "$url" 2>/dev/null || true)"

    ended_at="$(date +%s 2>/dev/null || echo 0)"
    NETWORK_PROBE_ELAPSED=$((ended_at - started_at))

    if [[ "$http_code" =~ ^[23][0-9][0-9]$ ]]; then
        NETWORK_PROBE_DETAIL="Range GET 可达（HTTP $http_code，耗时 ${NETWORK_PROBE_ELAPSED}s）"
        network_probe_info "Range GET 可达（HTTP $http_code，耗时 ${NETWORK_PROBE_ELAPSED}s）"
        return 0
    fi

    NETWORK_PROBE_DETAIL="HEAD/Range GET 均不可达（HTTP ${http_code:-000}，耗时 ${NETWORK_PROBE_ELAPSED}s）"
    network_probe_info "不可达：$NETWORK_PROBE_DETAIL"
    return 1
}

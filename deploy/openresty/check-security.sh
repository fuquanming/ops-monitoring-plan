#!/usr/bin/env bash
# =============================================================================
# OpenResty 监控入口安全检测（只读；阶段一）
# 用法（在能访问目标 9443 的机器执行，建议 SERVER3）：
#   bash check-security.sh --host 192.168.1.2 --port 9443 \
#     --ca /etc/monitoring-tls/ca.crt \
#     --client-cert /opt/monitoring/tls/prometheus.crt \
#     --client-key /opt/monitoring/tls/prometheus.key \
#     --expect-path /metrics/node --server3-ip 192.168.1.3 \
#     [--connect-ip 127.0.0.1] [--ui-url http://192.168.1.3:9091] [--probe-url http://192.168.1.3:9091/_probe/prometheus]
#   --connect-ip：curl/openssl 的 TCP 连接目标改走该地址（如 SERVER3 网关 --host 172.31.240.1 --connect-ip 127.0.0.1，
#                 避开 Docker 的 MASQUERADE；Host/证书校验仍按 --host）
# 检查：本地 openresty -t（若存在）、服务端证书有效期、正确证书访问 200、
#       无证书/错证书被拒、错误路径/非 GET 被拒、可选 UI 401/探活 200。
# =============================================================================
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common/lib.sh
source "$SCRIPT_DIR/../common/lib.sh"

HOST=""
PORT="9443"
CA=""
CLIENT_CERT=""
CLIENT_KEY=""
EXPECT_PATH="/metrics/node"
SERVER3_IP=""
UI_URL=""
PROBE_URL=""
CONNECT_IP=""
WARN_DAYS=30
PASS=0
FAIL=0
WARN=0
TMP_DIR="$(mktemp -d /tmp/or-check.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

ok()   { printf '\033[32m[PASS]\033[0m %s\n' "$*"; PASS=$((PASS+1)); }
bad()  { printf '\033[31m[FAIL]\033[0m %s\n' "$*"; FAIL=$((FAIL+1)); }
warn() { printf '\033[33m[WARN]\033[0m %s\n' "$*"; WARN=$((WARN+1)); }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --host) HOST="${2:-}"; shift 2 ;;
        --port) PORT="${2:-}"; shift 2 ;;
        --ca) CA="${2:-}"; shift 2 ;;
        --client-cert) CLIENT_CERT="${2:-}"; shift 2 ;;
        --client-key) CLIENT_KEY="${2:-}"; shift 2 ;;
        --expect-path) EXPECT_PATH="${2:-}"; shift 2 ;;
        --server3-ip) SERVER3_IP="${2:-}"; shift 2 ;;
        --connect-ip) CONNECT_IP="${2:-}"; shift 2 ;;
        --ui-url) UI_URL="${2:-}"; shift 2 ;;
        --probe-url) PROBE_URL="${2:-}"; shift 2 ;;
        --warn-days) WARN_DAYS="${2:-}"; shift 2 ;;
        -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
        *) die "未知参数：$1" ;;
    esac
done

[[ -n "$HOST" && -n "$CA" && -n "$CLIENT_CERT" && -n "$CLIENT_KEY" ]] || die "缺少 --host/--ca/--client-cert/--client-key"
valid_ipv4() {
    local ip="$1" a b c d oct
    [[ "$ip" =~ ^(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$ ]] || return 1
    IFS=. read -r a b c d <<< "$ip"
    for oct in "$a" "$b" "$c" "$d"; do (( 10#$oct <= 255 )) || return 1; done
    return 0
}
if [[ -n "$CONNECT_IP" ]]; then
    valid_ipv4 "$CONNECT_IP" || die "非法 --connect-ip（需为 IPv4）：$CONNECT_IP"
fi
for f in "$CA" "$CLIENT_CERT" "$CLIENT_KEY"; do
    [[ -r "$f" ]] || die "文件不可读：$f"
done
require_cmd_hint curl "curl 是系统基础工具，请先由运维/用户安装（本脚本不会自动安装软件）。"
require_cmd_hint openssl "openssl 是系统基础工具，请先由运维/用户安装（本脚本不会自动安装软件）。"

echo "=============================================================="
echo " OpenResty 安全检测  $(date '+%F %T')  目标 $HOST:$PORT${CONNECT_IP:+（TCP 连接走 $CONNECT_IP:$PORT）}"
echo "=============================================================="

# 1) 本地 openresty -t（若在本机执行且存在命令）
if command -v openresty >/dev/null 2>&1; then
    OR_T_OUT="$(mktemp "$TMP_DIR/openresty-t.XXXXXX")"
    if openresty -t >"$OR_T_OUT" 2>&1; then
        ok "openresty -t 通过（$(openresty -v 2>&1 | head -1)）"
    else
        bad "openresty -t 失败：$(tail -1 "$OR_T_OUT" 2>/dev/null || true)"
    fi
else
    warn "本机无 openresty 命令，跳过 openresty -t（可在目标机执行）"
fi

BASE="https://${HOST}:${PORT}"
# --connect-ip 非空时：只改 TCP 连接目标（Host 头与证书校验仍按 --host），用于 SERVER3 经 127.0.0.1 回环访问网关
CURL_CONNECT=()
if [[ -n "$CONNECT_IP" ]]; then
    CURL_CONNECT=(--connect-to "${HOST}:${PORT}:${CONNECT_IP}:${PORT}")
fi
CURL_TLS=(--noproxy '*' ${CURL_CONNECT[@]+"${CURL_CONNECT[@]}"} --cacert "$CA" --cert "$CLIENT_CERT" --key "$CLIENT_KEY" -sS -m 10)

# 2) 服务端证书有效期
end_date="$(openssl s_client -connect "${CONNECT_IP:-$HOST}:${PORT}" -servername "$HOST" -showcerts </dev/null 2>/dev/null \
    | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2- || true)"
if [[ -n "$end_date" ]]; then
    end_epoch="$(date -u -d "$end_date" +%s 2>/dev/null || echo 0)"
    now="$(date -u +%s)"
    days=$(( (end_epoch - now) / 86400 ))
    if (( days > 0 )); then
        if (( days < WARN_DAYS )); then
            warn "服务端证书剩余 ${days} 天（< ${WARN_DAYS} 天，需换证）"
        else
            ok "服务端证书有效，剩余 ${days} 天"
        fi
    else
        bad "服务端证书已过期或无法解析（$end_date）"
    fi
else
    bad "无法读取服务端证书（TLS 握手失败或端口不可达）"
fi

# 3) 正确客户端证书访问授权路径
code="$(curl "${CURL_TLS[@]}" -o "$TMP_DIR/ok.out" -w '%{http_code}' "${BASE}${EXPECT_PATH}" 2>/dev/null || echo 000)"
if [[ "$code" == "200" ]]; then
    ok "正确证书访问 ${EXPECT_PATH} → 200"
else
    bad "正确证书访问 ${EXPECT_PATH} 返回 $code（预期 200）"
fi

# 4) 无客户端证书必须被拒
code="$(curl --noproxy '*' ${CURL_CONNECT[@]+"${CURL_CONNECT[@]}"} --cacert "$CA" -sS -m 10 -o /dev/null -w '%{http_code}' "${BASE}${EXPECT_PATH}" 2>/dev/null || echo 000)"
if [[ "$code" == "200" ]]; then
    bad "无客户端证书访问竟返回 200"
else
    ok "无客户端证书被拒（code=$code）"
fi

# 5) 自签错误客户端证书必须被拒
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$TMP_DIR/wrong.key" -out "$TMP_DIR/wrong.crt" \
    -days 1 -subj "/CN=prometheus" >/dev/null 2>&1 || true
if [[ -f "$TMP_DIR/wrong.crt" && -f "$TMP_DIR/wrong.key" ]]; then
    code="$(curl --noproxy '*' ${CURL_CONNECT[@]+"${CURL_CONNECT[@]}"} --cacert "$CA" --cert "$TMP_DIR/wrong.crt" --key "$TMP_DIR/wrong.key" -sS -m 10 \
        -o /dev/null -w '%{http_code}' "${BASE}${EXPECT_PATH}" 2>/dev/null || echo 000)"
    if [[ "$code" == "200" ]]; then
        bad "错误 CA 签发的客户端证书竟返回 200"
    else
        ok "错误客户端证书被拒（code=$code）"
    fi
fi

# 6) 未授权路径必须不是 200
code="$(curl "${CURL_TLS[@]}" -o /dev/null -w '%{http_code}' "${BASE}/__not_allowed__" 2>/dev/null || echo 000)"
if [[ "$code" == "200" ]]; then
    bad "未授权路径 /__not_allowed__ 返回 200"
else
    ok "未授权路径被拒（code=$code）"
fi

# 7) 非 GET 方法必须被拒
code="$(curl "${CURL_TLS[@]}" -o /dev/null -w '%{http_code}' -X POST "${BASE}${EXPECT_PATH}" 2>/dev/null || echo 000)"
if [[ "$code" == "200" ]]; then
    bad "POST 返回 200（应只允许 GET）"
else
    ok "非 GET 方法被拒（code=$code）"
fi

# 可选：SERVER3 UI 无认证应 401
if [[ -n "$UI_URL" ]]; then
    code="$(curl --noproxy '*' -sS -m 8 -o /dev/null -w '%{http_code}' "${UI_URL%/}/grafana/" 2>/dev/null || echo 000)"
    if [[ "$code" == "401" ]]; then
        ok "UI 入口无认证返回 401"
    else
        bad "UI 入口无认证返回 $code（预期 401）"
    fi
fi

# 可选：探活路径应 200
if [[ -n "$PROBE_URL" ]]; then
    code="$(curl --noproxy '*' -sS -m 8 -o /dev/null -w '%{http_code}' "$PROBE_URL" 2>/dev/null || echo 000)"
    if [[ "$code" == "200" ]]; then
        ok "探活接口返回 200（$PROBE_URL）"
    else
        bad "探活接口返回 $code（预期 200；403 不能当健康）"
    fi
fi

echo
printf ' PASS=%d  FAIL=%d  WARN=%d\n' "$PASS" "$FAIL" "$WARN"
[[ $FAIL -eq 0 ]] && exit 0 || exit 1

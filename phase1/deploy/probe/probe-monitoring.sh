#!/usr/bin/env bash
# 外部探活（SERVER2 运行，由 cron 每 2 分钟调用；只读检测，不依赖安装包、不依赖 python3）
# 配置：/opt/monitoring/secrets/probe-dingtalk（第 1 行 webhook URL，第 2 行加签 secret，可空）
# 端点：https://<SERVER3_IP>:9091/_probe/{prometheus,alertmanager,grafana}；只有 200 算健康
set -uo pipefail
ROOT="${P1_ROOT:-/opt/monitoring}"
CFG="${PROBE_CONFIG:-$ROOT/secrets/probe-dingtalk}"
# 未显式传 SERVER3_IP/MONITOR_UI_PORT 时从已安装配置推导（不写死默认 IP）
SERVER3_IP="${SERVER3_IP:-}"
if [[ -z "$SERVER3_IP" && -f "$ROOT/etc/inventory/hosts.tsv" ]]; then
  SERVER3_IP="$(awk -F'\t' '!/^#/ && $2=="monitor" && $7=="true"{print $3; exit}' "$ROOT/etc/inventory/hosts.tsv" 2>/dev/null || true)"
fi
if [[ -z "$SERVER3_IP" && -f "$ROOT/etc/env/prod.env" ]]; then
  SERVER3_IP="$(grep -E '^SERVER3_IP=' "$ROOT/etc/env/prod.env" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '\r')"
fi
if [[ -z "$SERVER3_IP" ]]; then echo "[$(date '+%F %T')] WARN 未找到监控主机 IP（请检查 $ROOT/etc/inventory/hosts.tsv 或设置 SERVER3_IP）" >&2; exit 1; fi
UI_PORT="${MONITOR_UI_PORT:-}"
if [[ -z "$UI_PORT" && -f "$ROOT/etc/env/prod.env" ]]; then
  UI_PORT="$(grep -E '^MONITOR_UI_PORT=' "$ROOT/etc/env/prod.env" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '\r')"
fi
UI_PORT="${UI_PORT:-9091}"
CA_FILE="${PROBE_CA:-$ROOT/tls/ca.crt}"
MODE="${1:-run}"
if [[ "$MODE" == "--dry-run" ]]; then
  echo "probe dry-run：将检测 https://${SERVER3_IP}:${UI_PORT}/_probe/{prometheus,alertmanager,grafana}（配置：${CFG}；CA：${CA_FILE}）"
  exit 0
fi
[[ -r "$CA_FILE" ]] || echo "[$(date '+%F %T')] WARN 缺少 CA 证书：$CA_FILE（HTTPS 校验会失败）" >&2
fail=0; msg=""
for ep in prometheus alertmanager grafana; do
  code="$(curl --noproxy '*' -s --cacert "$CA_FILE" -o /dev/null -m 8 -w '%{http_code}' "https://${SERVER3_IP}:${UI_PORT}/_probe/${ep}" 2>/dev/null || true)"
  code="${code:-000}"
  if [[ "$code" != "200" ]]; then
    fail=1; msg="${msg}${ep}=${code} "
    echo "[$(date '+%F %T')] FAIL ${ep} => ${code}（期望 200）"
  else
    echo "[$(date '+%F %T')] OK   ${ep} => 200"
  fi
done
if [[ $fail -eq 0 ]]; then exit 0; fi
# 发送钉钉告警：webhook/secret 只在 shell 变量与 600 临时配置文件中，不出现在命令行 argv
warn() { echo "[$(date '+%F %T')] WARN $*" >&2; }
if [[ ! -r "$CFG" ]]; then warn "缺少探活钉钉配置：$CFG（无法发送告警）"; exit 1; fi
for c in curl sha256sum od openssl sed tr mktemp; do
  command -v "$c" >/dev/null 2>&1 || { warn "缺少命令 $c，无法发送钉钉告警"; exit 1; }
done
webhook="$(sed -n '1p' "$CFG" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
secret="$(sed -n '2p' "$CFG" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
[[ -n "$webhook" ]] || { warn "钉钉 webhook 为空，无法发送告警"; exit 1; }
case "$webhook" in
  http://*|https://*) ;;
  *) warn "钉钉 webhook 必须以 http:// 或 https:// 开头"; exit 1 ;;
esac
if [[ "$webhook" == *[[:space:]\"\\]* ]]; then warn "钉钉 webhook 含非法字符（空白/引号/反斜杠）"; exit 1; fi
ts="$(( $(date +%s) * 1000 ))"
sign=""
if [[ -n "$secret" ]]; then
  # 纯 shell + coreutils/openssl 实现 HMAC-SHA256（不把 secret 放进 argv，不依赖 python3）
  keyhex="$(printf '%s' "$secret" | od -An -v -tx1 | tr -d ' \n\r\t')"
  if [[ ${#keyhex} -gt 128 ]]; then
    keyhex="$(printf '%s' "$secret" | sha256sum | awk '{print $1}')"
  fi
  if [[ ${#keyhex} -lt 128 ]]; then
    keyhex="${keyhex}$(printf '%0*d' $((128 - ${#keyhex})) 0)"
  fi
  ipadhex=""; opadhex=""
  for ((i=0; i<128; i+=2)); do
    b=$((16#${keyhex:i:2}))
    ipadhex+="$(printf '%02x' $((b ^ 54)))"
    opadhex+="$(printf '%02x' $((b ^ 92)))"
  done
  hex_fmt() { local h="$1" f="" i; for ((i=0; i<${#h}; i+=2)); do f+="\\x${h:i:2}"; done; printf '%s' "$f"; }
  innerhex="$({ printf '%b' "$(hex_fmt "$ipadhex")"; printf '%s\n%s' "$ts" "$secret"; } | sha256sum | awk '{print $1}')"
  finalhex="$({ printf '%b' "$(hex_fmt "$opadhex")"; printf '%b' "$(hex_fmt "$innerhex")"; } | sha256sum | awk '{print $1}')"
  sign_b64="$(printf '%b' "$(hex_fmt "$finalhex")" | openssl base64 -A)" || { warn "生成钉钉签名失败"; exit 1; }
  sign="$(printf '%s' "$sign_b64" | sed 's/+/%2B/g; s|/|%2F|g; s/=/%3D/g')"
fi
url="$webhook"
if [[ -n "$sign" ]]; then
  case "$url" in *\?*) sep='&' ;; *) sep='?' ;; esac
  url="${url}${sep}timestamp=${ts}&sign=${sign}"
fi
TD="$(mktemp -d /tmp/phase1-probe.XXXXXX)" || { warn "创建临时目录失败"; exit 1; }
trap 'rm -rf "$TD"' EXIT
msg_esc="$(printf '%s' "$msg" | sed 's/\\/\\\\/g; s/"/\\"/g')"
body="{\"msgtype\":\"text\",\"text\":{\"content\":\"[监控探活失败] $(date '+%Y-%m-%d %H:%M:%S') 端点异常：${msg_esc}（期望 200；403 不算成功）\"}}"
( umask 077; printf '%s' "$body" > "$TD/body.json"; printf 'url = "%s"\n' "$url" > "$TD/curl.cfg" ) || { warn "写入临时文件失败"; exit 1; }
http_code="$(curl --config "$TD/curl.cfg" -sS -m 10 -H 'Content-Type: application/json' --data-binary "@$TD/body.json" -o "$TD/resp" -w '%{http_code}' 2>"$TD/err" || true)"
if [[ "$http_code" != "200" ]] || ! grep -q '"errcode":0' "$TD/resp" 2>/dev/null; then
  warn "钉钉告警发送失败：HTTP ${http_code:-000} $(head -c 200 "$TD/resp" 2>/dev/null | tr '\n' ' ')"
  exit 1
fi
echo "[$(date '+%F %T')] OK   钉钉告警已发送"
exit 1

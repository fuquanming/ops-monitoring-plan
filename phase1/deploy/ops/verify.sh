#!/usr/bin/env bash
# 一键体检：检查必须文件/锚点/服务/安全基线，输出 [PASS]/[FAIL] 与证据；有 FAIL 退出码 1
set -uo pipefail
_root_pre=""
for ((i=1;i<=$#;i++)); do a="${!i}"; if [[ "$a" == "--root" ]]; then j=$((i+1)); _root_pre="${!j:-}"; fi; done
[[ -n "$_root_pre" ]] && export P1_ROOT="$_root_pre"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export P1_PACKAGE_DIR="${P1_PACKAGE_DIR:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
source "$SCRIPT_DIR/../common/paths.sh"
source "$SCRIPT_DIR/../common/lib.sh"
source "$SCRIPT_DIR/../common/evidence.sh"
ROLE_HINT=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --root) [[ $# -ge 2 && -n "$2" ]] || die "参数 --root 缺少取值"; P1_ROOT="$2"; shift 2 ;;
    --role) [[ $# -ge 2 && -n "$2" ]] || die "参数 --role 缺少取值"; ROLE_HINT="$2"; shift 2 ;;
    -h|--help) awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done
[[ -n "$_root_pre" ]] && P1_ROOT="$_root_pre"
P1_ROOT="$(normalize_root "$P1_ROOT")" || die "--root 非法或危险（需绝对路径、至少两级、不能是 /、/opt、/etc、/tmp 等系统/共享目录、不能含 .. 或特殊字符/符号链接）：${P1_ROOT:-空}" "检查 --root 参数"
export P1_ROOT
source "$SCRIPT_DIR/../common/paths.sh"
P1_DRY_RUN="${P1_DRY_RUN:-0}"
# 证据文件：父进程传了就用父进程的；dry-run 不落盘；否则用 mktemp 随机名（根存在写 logs/，否则写 /tmp）
if [[ "${P1_DRY_RUN:-0}" == "1" ]]; then
  P1_EVIDENCE_FILE=""
elif [[ -z "${P1_EVIDENCE_FILE:-}" ]]; then
  if [[ -d "$P1_ROOT" ]]; then
    mkdir -p "$P1_LOGS" 2>/dev/null && chmod 700 "$P1_LOGS" 2>/dev/null || true
    P1_EVIDENCE_FILE="$(mktemp "$P1_LOGS/verify-evidence-XXXXXX.txt" 2>/dev/null || true)"
  else
    P1_EVIDENCE_FILE="$(mktemp /tmp/phase1-verify-evidence.XXXXXX 2>/dev/null || true)"
  fi
  if [[ -n "$P1_EVIDENCE_FILE" ]]; then
    chmod 600 "$P1_EVIDENCE_FILE" 2>/dev/null || true
    printf 'time=%s host=%s root=%s action=verify\n' "$(date '+%F %T')" "$(hostname)" "$P1_ROOT" >> "$P1_EVIDENCE_FILE" 2>/dev/null || true
  fi
fi
export P1_EVIDENCE_FILE
# 读取 env（用 read_env_val，避免 load-config 的 die 退出脚本）
envv() { read_env_val "$1" "$P1_ENV_FILE" 2>/dev/null || true; }
MONITOR_HTTPS_PORT="$(envv MONITOR_HTTPS_PORT)"; MONITOR_HTTPS_PORT="${MONITOR_HTTPS_PORT:-9443}"
MONITOR_UI_PORT="$(envv MONITOR_UI_PORT)"; MONITOR_UI_PORT="${MONITOR_UI_PORT:-9091}"
NODE_EXPORTER_PORT="$(envv NODE_EXPORTER_PORT)"; NODE_EXPORTER_PORT="${NODE_EXPORTER_PORT:-9100}"
UI_PROXY_HOST="$(envv UI_PROXY_HOST)"; UI_PROXY_HOST="${UI_PROXY_HOST:-server1}"
PROBE_HOST="$(envv PROBE_HOST)"; PROBE_HOST="${PROBE_HOST:-server2}"
[[ "$PROBE_HOST" == "none" || "$PROBE_HOST" == "disabled" ]] && PROBE_HOST=""
SERVER1_IP="$(envv SERVER1_IP)"
SERVER2_IP="$(envv SERVER2_IP)"
SERVER3_IP="$(envv SERVER3_IP)"
# 主机 IP 以 hosts.tsv 为准（与 load-config.sh 保持一致），不再使用写死的默认 IP
_hosts_file=""
for _hf in "$P1_INV_DIR/hosts.tsv" "$P1_CA/inventory/hosts.tsv"; do
  if [[ -f "$_hf" ]]; then _hosts_file="$_hf"; break; fi
done
if [[ -n "$_hosts_file" ]]; then
  while IFS=$'\t' read -r _n _r _ip _gw _cn _san _en _rest || [[ -n "${_n:-}" ]]; do
    [[ -z "${_n:-}" || "$_n" == \#* || "${_en:-}" != "true" ]] && continue
    [[ "$_r" == "monitor" ]] && SERVER3_IP="$_ip"
    [[ "$_n" == "$UI_PROXY_HOST" ]] && SERVER1_IP="$_ip"
    [[ -n "$PROBE_HOST" && "$_n" == "$PROBE_HOST" ]] && SERVER2_IP="$_ip"
  done < "$_hosts_file"
fi
DOCKER_GW_IP="$(envv DOCKER_GW_IP)"; DOCKER_GW_IP="${DOCKER_GW_IP:-172.31.240.1}"
DOCKER_NETWORK_SUBNET="$(envv DOCKER_NETWORK_SUBNET)"; DOCKER_NETWORK_SUBNET="${DOCKER_NETWORK_SUBNET:-172.31.240.0/24}"
OPENRESTY_CONF_DIR="$(envv OPENRESTY_CONF_DIR)"; [[ -n "$OPENRESTY_CONF_DIR" ]] && export OPENRESTY_CONF_DIR
PASS=0; FAIL=0
if [[ -z "$ROLE_HINT" ]]; then
  if [[ -f "$P1_COMPOSE_FILE" ]]; then ROLE_HINT="monitor"
  elif [[ -f "$P1_CA/ca.crt" && ! -f "$P1_TLS/server.crt" ]]; then ROLE_HINT="ca"
  else ROLE_HINT="host"; fi
fi
chk() {
  local item="$1" want="$2" got="$3" ev="${4:-}"
  if [[ "$want" == "$got" ]]; then
    PASS=$((PASS+1)); printf '  [PASS] %-36s 期望=%s 实际=%s\n' "$item" "$want" "$got"; evidence_ok "$item=$got"
  else
    FAIL=$((FAIL+1)); printf '  [FAIL] %-36s 期望=%s 实际=%s\n' "$item" "$want" "$got"
    [[ -n "$ev" ]] && printf '         查哪里：%s\n' "$ev"
    evidence_fail "$item want=$want got=$got" "$ev"
  fi
}
chk_file() { local f="$1" label="${2:-$1}"; if [[ -f "$f" && ! -L "$f" ]]; then chk "$label" exists exists "ls -l $f"; else chk "$label" exists missing "ls -l $f"; fi; }
chk_mode() { local f="$1" want="$2" label="${3:-$1}"; chk "$label 权限" "$want" "$(stat -c '%a' "$f" 2>/dev/null || echo missing)" "stat -c '%a' $f"; }
chk_link() { local l="$1" t="$2" label="${3:-$l}"; if [[ -L "$l" && "$(readlink -f "$l" 2>/dev/null || true)" == "$(readlink -f "$t" 2>/dev/null || true)" ]]; then chk "$label" "$t" "$(readlink "$l")"; else chk "$label" "$t" "$([[ -e "$l" || -L "$l" ]] && echo "$(readlink "$l" 2>/dev/null || echo not-link)" || echo missing)" "ls -l $l"; fi; }
say "=============================================================="
say " 阶段一监控体检  主机=$(hostname)  角色=$ROLE_HINT  根=$P1_ROOT"
say "=============================================================="
if [[ "$ROLE_HINT" == "ca" ]]; then
  step "CA 检查"
  chk_file "$P1_CA/ca.crt"; chk_file "$P1_CA/ca.key"
  chk_mode "$P1_CA/ca.key" 600; chk_mode "$P1_CA/ca.crt" 644
  if openssl x509 -in "$P1_CA/ca.crt" -noout -enddate >/dev/null 2>&1; then chk "CA 证书可读" ok ok "openssl x509 -in $P1_CA/ca.crt -noout -enddate"; else chk "CA 证书可读" ok unreadable "openssl x509 -in $P1_CA/ca.crt -noout -enddate"; fi
else
  step "必须文件、权限与锚点"
  chk_file "$P1_RUNTIME/node_exporter"
  chk_file "$P1_LIBEXEC/cert-expiry-textfile.sh"; chk_mode "$P1_LIBEXEC/cert-expiry-textfile.sh" 700
  chk "libexec 目录权限" 700 "$(stat -c '%a' "$P1_LIBEXEC" 2>/dev/null || echo missing)"
  chk_file "$P1_OR_DIR/monitoring-9443.conf"
  chk_file "$P1_TLS/ca.crt"; chk_file "$P1_TLS/server.crt"; chk_file "$P1_TLS/server.key"; chk_mode "$P1_TLS/server.key" 600
  chk_file "$P1_ENV_FILE"; chk_mode "$P1_ENV_FILE" 600
  for f in hosts.tsv jvm.tsv middleware.tsv services.tsv; do chk_file "$P1_INV_DIR/$f"; done
  chk_file "$P1_MANIFEST"
  chk_file "$P1_SYSTEMD_DIR/node_exporter.service"
  chk_link "$P1_SYSTEMD_UNIT_DIR/node_exporter.service" "$P1_SYSTEMD_DIR/node_exporter.service" "systemd 锚点"
  chk_file "$P1_CRON_DIR/monitoring-cert-expiry"
  chk_link "$P1_CRON_SYSTEM_DIR/monitoring-cert-expiry" "$P1_CRON_DIR/monitoring-cert-expiry" "cron 锚点(证书)"
  chk "系统用户 node_exporter" exists "$(id node_exporter >/dev/null 2>&1 && echo exists || echo missing)" "id node_exporter"
  chk "系统组 node_exporter" exists "$(getent group node_exporter >/dev/null 2>&1 && echo exists || echo missing)" "getent group node_exporter"
  chk "textfile 目录属主" root:node_exporter "$(stat -c '%U:%G' "$P1_TEXTFILE" 2>/dev/null || echo missing)" "ls -ld $P1_TEXTFILE"
  chk "node_exporter 服务" active "$(systemctl is-active node_exporter 2>/dev/null || echo unknown)" "systemctl status node_exporter --no-pager -l"
  code="$(curl --noproxy '*' -s -m 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:${NODE_EXPORTER_PORT}/metrics" 2>/dev/null || true)"
  chk "node_exporter ${NODE_EXPORTER_PORT}" 200 "${code:-000}" "curl -s http://127.0.0.1:${NODE_EXPORTER_PORT}/metrics"
  chk_file "$P1_TEXTFILE/tls_cert_expiry.prom"
  step "OpenResty 9443 网关"
  if command -v openresty >/dev/null 2>&1; then
    openresty -t >/dev/null 2>&1 && chk "openresty -t" 0 0 "openresty -t" || chk "openresty -t" 0 nonzero "openresty -t"
  else chk "openresty 命令" exists missing "which openresty"; fi
  # 多网卡：用全部本地 IPv4 与 hosts.tsv 匹配
  local_ips="$(ip -4 -o addr show scope global 2>/dev/null | awk '{split($4,a,"/"); print a[1]}' || true)"
  hn=""; hr=""; hip=""; hport="$MONITOR_HTTPS_PORT"; hsan="$DOCKER_GW_IP"
  while IFS=$'\t' read -r n r ip gw cn san en _ || [[ -n "${n:-}" ]]; do
    [[ -z "${n:-}" || "$n" == \#* || "${en:-}" != "true" ]] && continue
    if grep -qxF "$ip" <<< "$local_ips"; then hn="$n"; hr="$r"; hip="$ip"; hport="$gw"; hsan="$san"; break; fi
  done < "$P1_INV_DIR/hosts.tsv"
  if [[ -z "$hn" ]]; then
    chk "本机在 hosts.tsv 中" exists missing "本机 IP：$(echo $local_ips)；cat $P1_INV_DIR/hosts.tsv"
    bind_ip="$hip"
  else
    bind_ip="$hip"; [[ "$hr" == "monitor" ]] && bind_ip="$DOCKER_GW_IP"
    ok "本机主机：$hn（role=$hr，入口 ${bind_ip}:${hport}）"
    ssout="$(ss -lntp 2>/dev/null || true)"
    grep -qF "${bind_ip}:${hport}" <<< "$ssout" && chk "9443 监听入口IP" exists exists "ss -lntp | grep ${hport}" || chk "9443 监听入口IP(${bind_ip}:${hport})" exists missing "ss -lntp | grep ${hport}"
    grep -qF "127.0.0.1:${hport}" <<< "$ssout" && chk "9443 监听回环" exists exists "ss -lntp | grep ${hport}" || chk "9443 监听回环(127.0.0.1:${hport})" exists missing "ss -lntp | grep ${hport}"
    if [[ "$hr" == "monitor" ]]; then
      code="$(curl -sS -m 5 --noproxy '*' --connect-to "${bind_ip}:${hport}:127.0.0.1:${hport}" --cacert "$P1_TLS/ca.crt" --cert "$P1_TLS/prometheus.crt" --key "$P1_TLS/prometheus.key" -o /dev/null -w '%{http_code}' "https://${bind_ip}:${hport}/metrics/node" 2>/dev/null || true)"
      chk "9443 回环 mTLS(/metrics/node)" 200 "${code:-000}" "tail -n 20 $P1_LOGS/openresty/monitoring-9443-error.log"
    else
      code="$(curl -sS -m 5 --noproxy '*' --connect-to "${bind_ip}:${hport}:127.0.0.1:${hport}" --cacert "$P1_TLS/ca.crt" -o /dev/null -w '%{http_code}' "https://${bind_ip}:${hport}/metrics/node" 2>/dev/null || true)"
      chk "9443 无证书应被拒(400)" 400 "${code:-000}" "tail -n 20 $P1_LOGS/openresty/monitoring-9443-error.log"
    fi
  fi
  # 探活主机检查（默认 server2）
  if [[ "$hn" == "$PROBE_HOST" ]]; then
    step "外部探活（$PROBE_HOST）"
    chk_file "$P1_LIBEXEC/probe-monitoring.sh"; chk_mode "$P1_LIBEXEC/probe-monitoring.sh" 700
    chk_file "$P1_SECRETS/probe-dingtalk"; chk_mode "$P1_SECRETS/probe-dingtalk" 600
    chk_file "$P1_CRON_DIR/monitoring-probe"
    chk_link "$P1_CRON_SYSTEM_DIR/monitoring-probe" "$P1_CRON_DIR/monitoring-probe" "cron 锚点(探活)"
  fi
  if [[ "$hr" == "monitor" ]]; then
    step "监控主机（9091 / 容器 / 安全基线 / nat）"
    chk_file "$P1_SECRETS/htpasswd"; chk_mode "$P1_SECRETS/htpasswd" 640
    chk_file "$P1_SECRETS/grafana_admin_password"; chk_mode "$P1_SECRETS/grafana_admin_password" 600
    chk_file "$P1_SECRETS/dingtalk/config.yml"; chk_mode "$P1_SECRETS/dingtalk/config.yml" 440
    chk_file "$P1_TLS/prometheus.crt"; chk_file "$P1_TLS/prometheus.key"; chk_mode "$P1_TLS/prometheus.key" 600
    # 最小证书目录（Prometheus 与 Blackbox）：仅 ca.crt/prometheus.crt/prometheus.key，不得包含 OpenResty server.key
    chk_min_tls_dir() {
      local dir="$1" label="$2" f extra
      if [[ -L "$dir" ]]; then chk "$label 最小证书目录非符号链接" regular symlink "ls -ld $dir"; else chk "$label 最小证书目录非符号链接" regular regular "ls -ld $dir"; fi
      chk "$label 最小证书目录权限" 700 "$(stat -c '%a' "$dir" 2>/dev/null || echo missing)" "stat -c '%a' $dir"
      for f in ca.crt prometheus.crt prometheus.key; do
        chk_file "$dir/$f" "$label 最小证书 $f"
        if [[ "$f" == "prometheus.key" ]]; then chk_mode "$dir/$f" 600 "$label 最小证书 $f"; else chk_mode "$dir/$f" 644 "$label 最小证书 $f"; fi
      done
      extra="$(find "$dir" -mindepth 1 -maxdepth 1 ! -name 'ca.crt' ! -name 'prometheus.crt' ! -name 'prometheus.key' -print 2>/dev/null | tr '\n' ' ' || true)"
      chk "$label 最小证书目录无额外条目" empty "$([[ -z "$extra" ]] && echo empty || echo "unexpected: $extra")" "ls -la $dir"
    }
    chk_min_tls_dir "$P1_BLACKBOX_TLS" "Blackbox"
    chk_min_tls_dir "$P1_PROM_TLS" "Prometheus"
    if [[ -f "$P1_COMPOSE_FILE" ]] && grep -qF '../../etc/blackbox/tls:/etc/blackbox_exporter/tls:ro' "$P1_COMPOSE_FILE" && ! grep -qF '../../tls:/etc/blackbox_exporter/tls' "$P1_COMPOSE_FILE"; then
      chk "compose blackbox 最小证书挂载" ok ok "grep -n 'blackbox' $P1_COMPOSE_FILE"
    else
      chk "compose blackbox 最小证书挂载" ok missing "grep -n 'blackbox' $P1_COMPOSE_FILE"
    fi
    if [[ -f "$P1_COMPOSE_FILE" ]] && grep -qF '../../etc/prometheus/tls:/etc/prometheus-tls:ro' "$P1_COMPOSE_FILE" && ! grep -qF '../../tls:/etc/prometheus-tls' "$P1_COMPOSE_FILE"; then
      chk "compose prometheus 最小证书挂载" ok ok "grep -n 'prometheus:' $P1_COMPOSE_FILE"
    else
      chk "compose prometheus 最小证书挂载" ok missing "grep -n 'prometheus:' $P1_COMPOSE_FILE"
    fi
    if command -v docker >/dev/null 2>&1; then
      if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'blackbox'; then
        bm="$(docker inspect -f '{{range .Mounts}}{{.Source}} -> {{.Destination}}{{"\n"}}{{end}}' blackbox 2>/dev/null || true)"
        if grep -qF "$P1_BLACKBOX_TLS -> /etc/blackbox_exporter/tls" <<< "$bm" && ! grep -qF "$P1_TLS ->" <<< "$bm"; then
          chk "blackbox 运行挂载为最小证书目录" ok ok "docker inspect blackbox"
        else
          chk "blackbox 运行挂载为最小证书目录" ok "not-ok" "docker inspect -f '{{range .Mounts}}{{.Source}} -> {{.Destination}}{{\"\\n\"}}{{end}}' blackbox"
        fi
      fi
      if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'prometheus'; then
        pm="$(docker inspect -f '{{range .Mounts}}{{.Source}} -> {{.Destination}}{{"\n"}}{{end}}' prometheus 2>/dev/null || true)"
        if grep -qF "$P1_PROM_TLS -> /etc/prometheus-tls" <<< "$pm" && ! grep -qF "$P1_TLS ->" <<< "$pm"; then
          chk "prometheus 运行挂载为最小证书目录" ok ok "docker inspect prometheus"
        else
          chk "prometheus 运行挂载为最小证书目录" ok "not-ok" "docker inspect -f '{{range .Mounts}}{{.Source}} -> {{.Destination}}{{\"\\n\"}}{{end}}' prometheus"
        fi
      fi
    fi
    chk_file "$P1_OR_DIR/monitoring-s3-ui-9091.conf"
    conf_dir="$(detect_conf_dir || true)"; [[ -n "$conf_dir" ]] && chk_link "$conf_dir/monitoring-s3-ui-9091.conf" "$P1_OR_DIR/monitoring-s3-ui-9091.conf" "9091 符号链接" || chk "OpenResty conf.d" exists missing "ls -ld $P1_OPENRESTY_CONF_DIR_DEFAULT"
    grep -qF "${SERVER3_IP}:${MONITOR_UI_PORT}" <<< "$(ss -lntp 2>/dev/null || true)" && chk "9091 监听" exists exists "ss -lntp | grep ${MONITOR_UI_PORT}" || chk "9091 监听(${SERVER3_IP}:${MONITOR_UI_PORT})" exists missing "ss -lntp | grep ${MONITOR_UI_PORT}"
    code="$(curl --noproxy '*' -s -m 5 --cacert "$P1_TLS/ca.crt" -o /dev/null -w '%{http_code}' "https://${SERVER3_IP}:${MONITOR_UI_PORT}/grafana/" 2>/dev/null || true)"
    chk "9091 HTTPS 无认证 401" 401 "${code:-000}" "tail -n 20 $P1_LOGS/openresty/monitoring-ui-9091-error.log"
    if command -v docker >/dev/null 2>&1 && [[ -f "$P1_COMPOSE_FILE" ]]; then
      running="$(cd "$P1_COMPOSE_DIR" && docker compose -f "$P1_COMPOSE_FILE" ps --format '{{.State}}' 2>/dev/null | grep -c '^running$' || true)"
      expected="$(grep -cE '^[[:space:]]*image:' "$P1_COMPOSE_FILE" || true)"
      chk "监控容器运行数" "$expected" "$running" "cd $P1_COMPOSE_DIR && docker compose -f $P1_COMPOSE_FILE ps"
    else chk "docker/compose" exists missing "which docker"; fi
    am_links="$(curl --noproxy '*' -fsS -m 5 http://127.0.0.1:9090/api/v1/alertmanagers 2>/dev/null || true)"
    if grep -q 'alertmanager:9093' <<< "$am_links"; then chk "Prometheus→Alertmanager" "alertmanager:9093" "alertmanager:9093" "curl -s http://127.0.0.1:9090/api/v1/alertmanagers"
    else chk "Prometheus→Alertmanager" "alertmanager:9093" "未配置/未发现" "curl -s http://127.0.0.1:9090/api/v1/alertmanagers；检查 /opt/monitoring/etc/prometheus/prometheus.yml 是否有 alerting 段"; fi
    flags="$(curl --noproxy '*' -fsS -m 5 http://127.0.0.1:9090/api/v1/status/flags 2>/dev/null || true)"
    if [[ -n "$flags" ]] && grep -q '"web.enable-admin-api":"false"' <<< "$flags" && grep -q '"web.enable-lifecycle":"false"' <<< "$flags"; then
      chk "Prometheus 安全基线" "admin/lifecycle=false" "admin/lifecycle=false" "curl -s http://127.0.0.1:9090/api/v1/status/flags"
    else chk "Prometheus 安全基线" "admin/lifecycle=false" "不满足/读不到" "curl -s http://127.0.0.1:9090/api/v1/status/flags"; fi
    chk_file "$P1_SYSTEMD_DIR/monitoring-nat-exclude.service"
    chk_link "$P1_SYSTEMD_UNIT_DIR/monitoring-nat-exclude.service" "$P1_SYSTEMD_DIR/monitoring-nat-exclude.service" "nat systemd 锚点"
    chk "nat 排除服务" active "$(systemctl is-active monitoring-nat-exclude.service 2>/dev/null || echo unknown)" "systemctl status monitoring-nat-exclude --no-pager -l"
    if command -v iptables >/dev/null 2>&1; then
      first="$(iptables -w -t nat -S POSTROUTING 2>/dev/null | awk '!/^-P /{print; exit}' || true)"
      if [[ "$first" == *"-s ${DOCKER_NETWORK_SUBNET} -d ${DOCKER_NETWORK_SUBNET} -j ACCEPT"* ]]; then chk "nat 排除规则(最前)" present present "iptables -t nat -S POSTROUTING | head -5"
      else chk "nat 排除规则(最前)" "present(-s/-d ${DOCKER_NETWORK_SUBNET} -j ACCEPT)" "missing/不在最前" "iptables -t nat -S POSTROUTING | head -5; systemctl status monitoring-nat-exclude"; fi
    fi
    badjson=0
    for jf in "$P1_PROM_TARGETS"/*.json; do
      [[ -f "$jf" ]] || continue
      if command -v jq >/dev/null 2>&1; then
        jq empty "$jf" >/dev/null 2>&1 || badjson=1
      else
        # 无 jq 时做基础结构校验（targets 由 render-config 用 awk 确定性生成）：首字符 [，末字符 ]，包含 targets 字段
        first="$(tr -d '[:space:]' < "$jf" | head -c1)"
        last="$(tr -d '[:space:]' < "$jf" | tail -c1)"
        [[ "$first" == "[" && "$last" == "]" ]] || badjson=1
        grep -q '"targets"' "$jf" || badjson=1
      fi
    done
    chk "targets JSON 合法" 0 "$badjson" "for f in $P1_PROM_TARGETS/*.json; do jq empty \$f; done"
    # Prometheus 规则加载范围：alerts.yml + 受管/非受管 rules 的全部 group 必须已加载
    chk_file "$P1_PROM_DIR/alerts.yml"
    chk_file "$P1_STATE/prometheus-rules-managed.list"
    chk_file "$P1_PROM_DIR/rules/jvm.yml"
    chk_file "$P1_PROM_DIR/rules/middleware.yml"
    if [[ -f "$P1_STATE/prometheus-rules-managed.list" ]]; then
      while IFS=$'\t' read -r mbn mhash; do
        [[ -n "${mbn:-}" && "$mbn" != \#* ]] || continue
        chk_file "$P1_PROM_DIR/rules/$mbn" "受管规则 $mbn"
      done < "$P1_STATE/prometheus-rules-managed.list"
    fi
    rule_files_expected=()
    [[ -f "$P1_PROM_DIR/alerts.yml" ]] && rule_files_expected+=("$P1_PROM_DIR/alerts.yml")
    if [[ -d "$P1_PROM_DIR/rules" ]]; then
      while IFS= read -r rf; do [[ -n "$rf" ]] && rule_files_expected+=("$rf"); done < <(find "$P1_PROM_DIR/rules" -maxdepth 1 -type f -name '*.yml' -print | sort)
    fi
    expected_groups=""
    if [[ ${#rule_files_expected[@]} -gt 0 ]]; then
      expected_groups="$(awk '
        /^[[:space:]]*-[[:space:]]*name:[[:space:]]*/ {
          line=$0
          sub(/^[[:space:]]*-[[:space:]]*name:[[:space:]]*/, "", line)
          sub(/[[:space:]]*#.*/, "", line)
          gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
          gsub(/^["\047]|["\047]$/, "", line)
          if (line != "") print line
        }' "${rule_files_expected[@]}" 2>/dev/null | sort -u)"
    fi
    expected_group_cnt="$(printf '%s\n' "$expected_groups" | grep -c . || true)"
    rules_api="$(curl --noproxy '*' -fsS -m 5 http://127.0.0.1:9090/api/v1/rules 2>/dev/null || true)"
    compact_rules="$(printf '%s' "$rules_api" | tr -d '[:space:]')"
    loaded_group_cnt=0; missing_groups=""
    while IFS= read -r g; do
      [[ -n "$g" ]] || continue
      if [[ -n "$compact_rules" ]] && grep -Fq "\"name\":\"${g}\"" <<< "$compact_rules"; then
        loaded_group_cnt=$((loaded_group_cnt+1))
      else
        missing_groups="${missing_groups:+$missing_groups,}$g"
      fi
    done <<< "$expected_groups"
    chk "Prometheus 规则组加载" "$expected_group_cnt" "$loaded_group_cnt" "curl -s http://127.0.0.1:9090/api/v1/rules；缺失: ${missing_groups:-无}"
    missing_rule_files=""
    if [[ -f "$P1_PROM_DIR/prometheus.yml" ]]; then
      for rf in "${rule_files_expected[@]}"; do
        bn="$(basename "$rf")"
        if [[ "$rf" == "$P1_PROM_DIR/alerts.yml" ]]; then
          grep -qF '/etc/prometheus/alerts.yml' "$P1_PROM_DIR/prometheus.yml" || missing_rule_files="$missing_rule_files alerts.yml"
        else
          grep -qF "/etc/prometheus/rules/$bn" "$P1_PROM_DIR/prometheus.yml" || missing_rule_files="$missing_rule_files $bn"
        fi
      done
    else
      missing_rule_files=" prometheus.yml"
    fi
    chk "rule_files 配置完整" ok "$([[ -z "$missing_rule_files" ]] && echo ok || echo "missing:$missing_rule_files")" "grep -n -A20 '^rule_files:' $P1_PROM_DIR/prometheus.yml"
    # 反向检查：prometheus.yml 中声明的每个 rule_files 路径必须真实存在
    missing_declared=""
    if [[ -f "$P1_PROM_DIR/prometheus.yml" ]]; then
      declared_rule_files="$(awk '
        /^rule_files:[[:space:]]*$/ { f=1; next }
        f && /^[[:space:]]*-[[:space:]]*/ { line=$0; sub(/^[[:space:]]*-[[:space:]]*/, "", line); sub(/[[:space:]]*#.*/, "", line); gsub(/^[[:space:]]+|[[:space:]]+$/, "", line); if (line != "") print line; next }
        f && /^[^[:space:]]/ { f=0 }
      ' "$P1_PROM_DIR/prometheus.yml" 2>/dev/null || true)"
      while IFS= read -r rp; do
        [[ -n "$rp" ]] || continue
        case "$rp" in
          /etc/prometheus/*) hp="$P1_PROM_DIR/${rp#/etc/prometheus/}" ;;
          *) hp="$rp" ;;
        esac
        [[ -f "$hp" ]] || missing_declared="$missing_declared $rp"
      done <<< "$declared_rule_files"
    fi
    chk "rule_files 声明文件存在" ok "$([[ -z "$missing_declared" ]] && echo ok || echo "missing:$missing_declared")" "grep -n -A20 '^rule_files:' $P1_PROM_DIR/prometheus.yml"
    # 所有启用主机的 node target 必须 UP（安装监控主机时业务机可能尚未安装，P1_SKIP_TARGET_UP=1 跳过；独立 verify 严格校验）
    if [[ "${P1_SKIP_TARGET_UP:-0}" != "1" ]]; then
      expected_hosts="$(awk -F'\t' '!/^#/ && $7=="true"{print $1}' "$P1_INV_DIR/hosts.tsv" 2>/dev/null | sort -u || true)"
      expected_node="$(printf '%s\n' "$expected_hosts" | grep -c . || true)"
      up_node=0; down_hosts=""
      for _try in 1 2 3 4 5 6; do
        up_node=0; down_hosts=""
        while IFS= read -r h; do
          [[ -n "$h" ]] || continue
          qout="$(curl --noproxy '*' -fsS -m 5 -G 'http://127.0.0.1:9090/api/v1/query' --data-urlencode "query=up{job=\"node\",host=\"$h\"}" 2>/dev/null || true)"
          if grep -Eq '"value"[[:space:]]*:[[:space:]]*\[[0-9.eE+-]+,[[:space:]]*"1"\]' <<< "$qout"; then
            up_node=$((up_node+1))
          else
            down_hosts="${down_hosts:+$down_hosts,}$h"
          fi
        done <<< "$expected_hosts"
        [[ "$up_node" == "$expected_node" ]] && break
        sleep 5
      done
      if [[ "$up_node" == "$expected_node" ]]; then
        chk "node targets UP" "$expected_node" "$up_node" "curl -sG http://127.0.0.1:9090/api/v1/query --data-urlencode 'query=up{job=\"node\"}'"
      else
        chk "node targets UP（down: ${down_hosts:-未知/API 无响应}）" "$expected_node" "${up_node:-0}" "monitoring-ctl.sh status；curl -s http://127.0.0.1:9090/api/v1/targets"
      fi
    fi
    # 阶段二 JVM：存在启用 JVM 行时检查 jvm 与 jvm-health targets UP（安装阶段 P1_SKIP_TARGET_UP=1 跳过）
    jvm_apps="$(awk -F'\t' '!/^#/ && NF>=6 && $6=="true"{print $1}' "$P1_INV_DIR/jvm.tsv" 2>/dev/null || true)"
    jvm_cnt="$(printf '%s\n' "$jvm_apps" | grep -c . || true)"
    if [[ "$jvm_cnt" -gt 0 ]]; then
      chk_file "$P1_PROM_TARGETS/jvm.json"
      chk_file "$P1_PROM_TARGETS/jvm-health.json"
      if [[ "${P1_SKIP_TARGET_UP:-0}" != "1" ]]; then
        up_jvm=0; down_jvm=""
        for _try in 1 2 3 4 5 6; do
          up_jvm=0; down_jvm=""
          while IFS= read -r app; do
            [[ -n "$app" ]] || continue
            qout="$(curl --noproxy '*' -fsS -m 5 -G 'http://127.0.0.1:9090/api/v1/query' --data-urlencode "query=up{job=\"jvm\",app=\"$app\"}" 2>/dev/null || true)"
            if grep -Eq '"value"[[:space:]]*:[[:space:]]*\[[0-9.eE+-]+,[[:space:]]*"1"\]' <<< "$qout"; then
              up_jvm=$((up_jvm+1))
            else
              down_jvm="${down_jvm:+$down_jvm,}$app"
            fi
          done <<< "$jvm_apps"
          [[ "$up_jvm" == "$jvm_cnt" ]] && break
          sleep 5
        done
        if [[ "$up_jvm" == "$jvm_cnt" ]]; then
          chk "jvm targets UP" "$jvm_cnt" "$up_jvm" "curl -sG http://127.0.0.1:9090/api/v1/query --data-urlencode 'query=up{job=\"jvm\"}'"
        else
          chk "jvm targets UP（down: ${down_jvm:-未知}）" "$jvm_cnt" "${up_jvm:-0}" "monitoring-ctl.sh status；curl -s http://127.0.0.1:9090/api/v1/targets"
        fi
        up_health=0; down_health=""
        for _try in 1 2 3 4 5 6; do
          up_health=0; down_health=""
          while IFS= read -r app; do
            [[ -n "$app" ]] || continue
            qout="$(curl --noproxy '*' -fsS -m 5 -G 'http://127.0.0.1:9090/api/v1/query' --data-urlencode "query=probe_success{job=\"jvm-health\",app=\"$app\"}" 2>/dev/null || true)"
            if grep -Eq '"value"[[:space:]]*:[[:space:]]*\[[0-9.eE+-]+,[[:space:]]*"1"\]' <<< "$qout"; then
              up_health=$((up_health+1))
            else
              down_health="${down_health:+$down_health,}$app"
            fi
          done <<< "$jvm_apps"
          [[ "$up_health" == "$jvm_cnt" ]] && break
          sleep 5
        done
        if [[ "$up_health" == "$jvm_cnt" ]]; then
          chk "jvm-health targets UP" "$jvm_cnt" "$up_health" "curl -sG http://127.0.0.1:9090/api/v1/query --data-urlencode 'query=probe_success{job=\"jvm-health\"}'"
        else
          chk "jvm-health targets UP（down: ${down_health:-未知}）" "$jvm_cnt" "${up_health:-0}" "curl -s http://127.0.0.1:9090/api/v1/targets；docker logs --tail 30 blackbox"
        fi
      fi
    else
      for _tf in jvm.json jvm-health.json; do
        if [[ -f "$P1_PROM_TARGETS/$_tf" ]] && grep -q '"app"' "$P1_PROM_TARGETS/$_tf" 2>/dev/null; then
          chk "无启用 JVM 时 $_tf 为空" empty nonempty "cat $P1_PROM_TARGETS/$_tf；检查 jvm.tsv 与 apply"
        fi
      done
    fi
    # 阶段三 中间件：启用行与 targets 数量/UP 检查（无启用行时检查 targets 为空）
    mw_rows="$(awk -F'\t' '!/^#/ && NF>=7 {sub(/\r$/,""); if($7=="true") print $1}' "$P1_INV_DIR/middleware.tsv" 2>/dev/null || true)"
    mw_cnt="$(printf '%s\n' "$mw_rows" | grep -c . || true)"
    if [[ "$mw_cnt" -gt 0 ]]; then
      chk_file "$P1_PROM_TARGETS/middleware.json"
      mw_t_names="$(grep -o '"name":"[^"]*"' "$P1_PROM_TARGETS/middleware.json" 2>/dev/null | sed 's/.*:"//; s/"$//' | sort -u || true)"
      mw_rows_sorted="$(printf '%s\n' "$mw_rows" | grep . | sort -u || true)"
      if [[ "$mw_t_names" == "$mw_rows_sorted" ]]; then
        chk "middleware targets 数量/名称与启用行一致" ok ok "cat $P1_PROM_TARGETS/middleware.json"
      else
        chk "middleware targets 数量/名称与启用行一致" ok "mismatch" "cat $P1_PROM_TARGETS/middleware.json; awk -F'\\t' '!/^#/ && \$7==\"true\"{print \$1}' $P1_INV_DIR/middleware.tsv"
      fi
      mw_health_rows="$(awk -F'\t' '!/^#/ && NF>=9 {sub(/\r$/,""); if($7=="true" && $9!="") print $1}' "$P1_INV_DIR/middleware.tsv" 2>/dev/null || true)"
      mw_health_cnt="$(printf '%s\n' "$mw_health_rows" | grep -c . || true)"
      if [[ "$mw_health_cnt" -gt 0 ]]; then
        chk_file "$P1_PROM_TARGETS/middleware-health.json"
        mw_h_t_names="$(grep -o '"name":"[^"]*"' "$P1_PROM_TARGETS/middleware-health.json" 2>/dev/null | sed 's/.*:"//; s/"$//' | sort -u || true)"
        mw_h_rows_sorted="$(printf '%s\n' "$mw_health_rows" | grep . | sort -u || true)"
        if [[ "$mw_h_t_names" == "$mw_h_rows_sorted" ]]; then
          chk "middleware-health targets 数量/名称与启用 health 行一致" ok ok "cat $P1_PROM_TARGETS/middleware-health.json"
        else
          chk "middleware-health targets 数量/名称与启用 health 行一致" ok "mismatch" "cat $P1_PROM_TARGETS/middleware-health.json; awk -F'\\t' '!/^#/ && \$9!=\"\"{print \$1}' $P1_INV_DIR/middleware.tsv"
        fi
      else
        if [[ -f "$P1_PROM_TARGETS/middleware-health.json" ]] && grep -q '"name"' "$P1_PROM_TARGETS/middleware-health.json" 2>/dev/null; then
          chk "无启用 health 行时 middleware-health.json 为空" empty nonempty "cat $P1_PROM_TARGETS/middleware-health.json"
        else
          chk "无启用 health 行时 middleware-health.json 为空" empty empty "cat $P1_PROM_TARGETS/middleware-health.json"
        fi
      fi
      if [[ "${P1_SKIP_TARGET_UP:-0}" != "1" ]]; then
        up_mw=0; down_mw=""
        for _try in 1 2 3 4 5 6; do
          up_mw=0; down_mw=""
          while IFS= read -r mname; do
            [[ -n "$mname" ]] || continue
            qout="$(curl --noproxy '*' -fsS -m 5 -G 'http://127.0.0.1:9090/api/v1/query' --data-urlencode "query=up{job=\"middleware\",name=\"$mname\"}" 2>/dev/null || true)"
            if grep -Eq '"value"[[:space:]]*:[[:space:]]*\[[0-9.eE+-]+,[[:space:]]*"1"\]' <<< "$qout"; then
              up_mw=$((up_mw+1))
            else
              down_mw="${down_mw:+$down_mw,}$mname"
            fi
          done <<< "$mw_rows"
          [[ "$up_mw" == "$mw_cnt" ]] && break
          sleep 5
        done
        if [[ "$up_mw" == "$mw_cnt" ]]; then
          chk "middleware targets UP" "$mw_cnt" "$up_mw" "curl -sG http://127.0.0.1:9090/api/v1/query --data-urlencode 'query=up{job=\"middleware\"}'"
        else
          chk "middleware targets UP（down: ${down_mw:-未知}）" "$mw_cnt" "${up_mw:-0}" "monitoring-ctl.sh status；curl -s http://127.0.0.1:9090/api/v1/targets"
        fi
        if [[ "$mw_health_cnt" -gt 0 ]]; then
          up_mwh=0; down_mwh=""
          for _try in 1 2 3 4 5 6; do
            up_mwh=0; down_mwh=""
            while IFS= read -r mname; do
              [[ -n "$mname" ]] || continue
              qout="$(curl --noproxy '*' -fsS -m 5 -G 'http://127.0.0.1:9090/api/v1/query' --data-urlencode "query=probe_success{job=\"middleware-health\",name=\"$mname\"}" 2>/dev/null || true)"
              if grep -Eq '"value"[[:space:]]*:[[:space:]]*\[[0-9.eE+-]+,[[:space:]]*"1"\]' <<< "$qout"; then
                up_mwh=$((up_mwh+1))
              else
                down_mwh="${down_mwh:+$down_mwh,}$mname"
              fi
            done <<< "$mw_health_rows"
            [[ "$up_mwh" == "$mw_health_cnt" ]] && break
            sleep 5
          done
          if [[ "$up_mwh" == "$mw_health_cnt" ]]; then
            chk "middleware-health targets UP" "$mw_health_cnt" "$up_mwh" "curl -sG http://127.0.0.1:9090/api/v1/query --data-urlencode 'query=probe_success{job=\"middleware-health\"}'"
          else
            chk "middleware-health targets UP（down: ${down_mwh:-未知}）" "$mw_health_cnt" "${up_mwh:-0}" "curl -s http://127.0.0.1:9090/api/v1/targets；docker logs --tail 30 blackbox"
          fi
        fi
      fi
    else
      for _tf in middleware.json middleware-health.json; do
        if [[ -f "$P1_PROM_TARGETS/$_tf" ]] && grep -q '"name"' "$P1_PROM_TARGETS/$_tf" 2>/dev/null; then
          chk "无启用中间件时 $_tf 为空" empty nonempty "cat $P1_PROM_TARGETS/$_tf；检查 middleware.tsv 与 apply"
        fi
      done
    fi
  fi
fi
say ""
say "=============================================================="
say " 体检结果：PASS=$PASS  FAIL=$FAIL"
say " 证据文件：${P1_EVIDENCE_FILE:-无}"
say "=============================================================="
if [[ $FAIL -gt 0 ]]; then say "有 $FAIL 项未通过：按上面每项的“查哪里”命令排查；修复后重跑本体检。"; exit 1; fi
say "全部通过。"
exit 0

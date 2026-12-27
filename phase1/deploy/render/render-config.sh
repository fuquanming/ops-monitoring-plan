#!/usr/bin/env bash
# 从 inventory（主机/JVM/中间件/探测目标）渲染配置：
#   - Prometheus：prometheus.yml + targets/*.json（file_sd：改 targets 无需重启）+ alerts.yml
#   - OpenResty：某台主机的 routes/*.conf（JVM/中间件固定路径）
# 用法：render-config.sh [--apply] [--host <name>] [--skip-routes] [--root <dir>] [--inventory-dir <dir>]
#   不带 --apply：只渲染到临时目录并校验（dry-run，不改任何文件）
set -euo pipefail
_root_pre=""
for ((i=1;i<=$#;i++)); do a="${!i}"; if [[ "$a" == "--root" ]]; then j=$((i+1)); _root_pre="${!j:-}"; fi; done
[[ -n "$_root_pre" ]] && export P1_ROOT="$_root_pre"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export P1_PACKAGE_DIR="${P1_PACKAGE_DIR:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
source "$SCRIPT_DIR/../common/paths.sh"
source "$SCRIPT_DIR/../common/lib.sh"
source "$SCRIPT_DIR/../common/manifest.sh"
source "$SCRIPT_DIR/../common/evidence.sh"
APPLY=0; TARGET_HOST=""; INV_DIR=""; SKIP_ROUTES=0
need_val() { [[ $# -ge 2 && -n "${2:-}" ]] || die "参数 $1 缺少取值（--help 查看用法）"; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --apply) APPLY=1; shift ;;
    --host) need_val "$1" "${2:-}"; TARGET_HOST="$2"; shift 2 ;;
    --skip-routes) SKIP_ROUTES=1; shift ;;
    --dry-run) APPLY=0; shift ;;
    --root) need_val "$1" "${2:-}"; P1_ROOT="$2"; shift 2 ;;
    --inventory-dir) need_val "$1" "${2:-}"; INV_DIR="$2"; shift 2 ;;
    -h|--help) awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done
[[ -n "$_root_pre" ]] && P1_ROOT="$_root_pre"
P1_ROOT="$(normalize_root "$P1_ROOT")" || die "--root 非法或危险（需绝对路径、至少两级、不能是 /、/opt、/etc、/tmp 等系统/共享目录、不能含 .. 或特殊字符/符号链接）：${P1_ROOT:-空}" "检查 --root 参数"
export P1_ROOT
source "$SCRIPT_DIR/../common/paths.sh"
P1_DRY_RUN=$((1 - APPLY)); export P1_DRY_RUN
INV_DIR="${INV_DIR:-$P1_INV_DIR}"
P1_ENV_SRC="${P1_ENV_FILE:-}"
if [[ -z "$P1_ENV_SRC" || ! -f "$P1_ENV_SRC" ]]; then
  for _envf in "$INV_DIR/prod.env" "$P1_PKG_INVENTORY/prod.env" "$P1_PKG_INVENTORY/prod.env.example"; do
    if [[ -f "$_envf" ]]; then P1_ENV_SRC="$_envf"; break; fi
  done
fi
export P1_ENV_SRC
source "$SCRIPT_DIR/../common/load-config.sh"
for f in hosts.tsv jvm.tsv middleware.tsv services.tsv; do
  [[ -f "$INV_DIR/$f" ]] || die "缺少清单文件：$INV_DIR/$f" "ls -l $INV_DIR" "从安装包复制 inventory 示例或由 install.sh 安装后重试"
done
# 识别本机在 hosts.tsv 中的主机名/角色；识别到时做主机边界校验（识别不到时保留手工/测试场景）
LOCAL_HOST=""; LOCAL_ROLE=""
local_ips="$(ip -4 -o addr show scope global 2>/dev/null | awk '{split($4,a,"/"); print a[1]}' || true)"
if [[ -n "$local_ips" ]]; then
  while IFS=$'\t' read -r _n _r _ip _gw _cn _san _en _rest || [[ -n "${_n:-}" ]]; do
    [[ -z "${_n:-}" || "$_n" == \#* || "${_en:-}" != "true" ]] && continue
    if grep -qxF "$_ip" <<< "$local_ips"; then LOCAL_HOST="$_n"; LOCAL_ROLE="$_r"; break; fi
  done < "$INV_DIR/hosts.tsv"
fi
if [[ -z "$LOCAL_HOST" && -f "$P1_VERSION_FILE" ]]; then
  _vh="$(sed -nE 's/.*"host"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' "$P1_VERSION_FILE" | head -1)"
  _vr="$(sed -nE 's/.*"role"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' "$P1_VERSION_FILE" | head -1)"
  if [[ -n "$_vh" && -n "$_vr" ]]; then
    while IFS=$'\t' read -r _n _r _ip _gw _cn _san _en _rest || [[ -n "${_n:-}" ]]; do
      [[ -z "${_n:-}" || "$_n" == \#* || "${_en:-}" != "true" ]] && continue
      if [[ "$_n" == "$_vh" && "$_r" == "$_vr" ]]; then LOCAL_HOST="$_n"; LOCAL_ROLE="$_r"; break; fi
    done < "$INV_DIR/hosts.tsv"
  fi
fi
if [[ -z "$LOCAL_HOST" && "$APPLY" -eq 1 && -z "$TARGET_HOST" && -z "${P1_ALLOW_UNKNOWN_HOST:-}" ]]; then
  die "无法识别本机主机名（本机 IP 未匹配 hosts.tsv 且 version.json 无有效 host/role 记录），拒绝写入 Prometheus 配置" "ip -4 -o addr show; cat $INV_DIR/hosts.tsv; cat $P1_VERSION_FILE" "确认本机 IP/主机名与 hosts.tsv 一致；安装/离线测试如确需可显式设置 P1_ALLOW_UNKNOWN_HOST=1"
fi
if [[ -n "$TARGET_HOST" && -n "$LOCAL_HOST" && "$TARGET_HOST" != "$LOCAL_HOST" ]]; then
  die "只能在目标主机上渲染 --host $TARGET_HOST（本机识别为 $LOCAL_HOST）" "ip -4 -o addr show; cat $INV_DIR/hosts.tsv" "到 $TARGET_HOST 上执行 apply --host $TARGET_HOST；监控主机用无 --host 的 apply 更新 targets"
fi
if [[ -z "$TARGET_HOST" && -n "$LOCAL_HOST" && "$LOCAL_ROLE" != "monitor" ]]; then
  die "本机 $LOCAL_HOST 不是监控主机（role=$LOCAL_ROLE），不能写入 Prometheus 配置" "cat $INV_DIR/hosts.tsv" "本机只渲染自身路由：apply --host $LOCAL_HOST；Prometheus 配置请在监控主机执行"
fi
T="$(mktemp -d /tmp/phase1-render.XXXXXX)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/targets" "$T/routes"

# ---------- 1) 校验清单并生成 file_sd JSON（纯 awk，不依赖 python3） ----------
say "  [执行] 校验清单并生成 Prometheus targets（file_sd JSON）"
cat > "$T/inv.awk" <<'AWK'
function err(where, msg) {
  print "[清单错误] " where " " msg > "/dev/stderr"
  exit 1
}
function ok_ip(v,   a, n, i) {
  if (v !~ /^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$/) return 0
  n = split(v, a, ".")
  for (i = 1; i <= 4; i++) if (a[i] + 0 > 255) return 0
  return 1
}
function ok_port(v) {
  return (v ~ /^[0-9]+$/ && length(v) <= 5 && v + 0 >= 1 && v + 0 <= 65535)
}
function is_jvm_allowed_key(k) {
  return (k == "env" || k == "tier" || k == "team")
}
function is_mw_allowed_key(k) {
  return (k == "component" || k == "env" || k == "tier" || k == "team")
}
function build_labels(base_spec, s, where, kind,   bn, bp, i, eq, k, v, parts, n, ek, ev, eord, ne, out, bseen, has_env, has_component, j) {
  bn = split(base_spec, bp, "|")
  ne = 0
  has_env = 0
  has_component = 0
  if (s != "" && s != "-") {
    n = split(s, parts, ";")
    for (i = 1; i <= n; i++) {
      if (parts[i] == "") continue
      eq = index(parts[i], "=")
      if (eq == 0) err(where, "labels 格式应为 k=v;k2=v2：" s)
      k = substr(parts[i], 1, eq - 1)
      v = substr(parts[i], eq + 1)
      if (k !~ /^[A-Za-z_][A-Za-z0-9_]*$/) err(where, "label 名非法：" k)
      if (v !~ /^[A-Za-z0-9_.:/-]*$/) err(where, "label 值含非法字符：" v)
      if (v == "") err(where, "label 值不能为空（可选标签请省略该键）：" k)
      if (k ~ /^__/) err(where, "label 不允许以 __ 开头：" k)
      for (j = 1; j <= bn; j++) {
        if (index(bp[j], ":") > 0 && substr(bp[j], 1, index(bp[j], ":") - 1) == k) err(where, "labels 不允许覆盖系统保留标签：" k)
      }
      if (k in ev) err(where, "label 重复：" k)
      if (kind == "jvm") {
        if (!is_jvm_allowed_key(k)) err(where, "JVM labels 仅允许 env/tier/team：" k)
        if (k == "env") {
          if (v != "dev" && v != "test" && v != "prod") err(where, "env 允许值仅 dev/test/prod：" v)
          has_env = 1
        } else if (k == "tier") {
          if (v != "gateway" && v != "backend" && v != "batch" && v != "other") err(where, "tier 允许值仅 gateway/backend/batch/other：" v)
        } else if (k == "team") {
          if (length(v) < 2 || length(v) > 32 || v !~ /^[a-z][a-z0-9_-]*$/) err(where, "team 格式非法（需匹配 ^[a-z][a-z0-9_-]{1,31}$）：" v)
        }
      } else if (kind == "middleware") {
        if (!is_mw_allowed_key(k)) err(where, "middleware labels 仅允许 component/env/tier/team：" k)
        if (k == "component") {
          if (v !~ /^[a-z][a-z0-9_-]{1,31}$/) err(where, "component 格式非法（需匹配 ^[a-z][a-z0-9_-]{1,31}$）：" v)
          has_component = 1
        } else if (k == "env") {
          if (v != "dev" && v != "test" && v != "prod") err(where, "env 允许值仅 dev/test/prod：" v)
          has_env = 1
        } else if (k == "tier") {
          if (v != "gateway" && v != "backend" && v != "batch" && v != "other") err(where, "tier 允许值仅 gateway/backend/batch/other：" v)
        } else if (k == "team") {
          if (length(v) < 2 || length(v) > 32 || v !~ /^[a-z][a-z0-9_-]*$/) err(where, "team 格式非法（需匹配 ^[a-z][a-z0-9_-]{1,31}$）：" v)
        }
      }
      eord[++ne] = k
      ev[k] = v
    }
  }
  if (kind == "jvm" && !has_env) err(where, "缺少必填标签 env（允许值：dev/test/prod）")
  if (kind == "middleware" && !has_env) err(where, "缺少必填标签 env（允许值：dev/test/prod）")
  if (kind == "middleware" && !has_component) err(where, "缺少必填标签 component（^[a-z][a-z0-9_-]{1,31}$）")
  out = ""
  for (i = 1; i <= bn; i++) {
    eq = index(bp[i], ":")
    k = substr(bp[i], 1, eq - 1)
    v = substr(bp[i], eq + 1)
    out = out (out == "" ? "" : ",") "\"" k "\":\"" v "\""
    bseen[k] = 1
  }
  for (i = 1; i <= ne; i++) {
    k = eord[i]
    if (k in bseen) continue
    out = out (out == "" ? "" : ",") "\"" k "\":\"" ev[k] "\""
  }
  return out
}
function target_of(h) {
  return ((HOST_ROLE[h] == "monitor") ? HOST_SAN[h] : HOST_IP[h]) ":" HOST_PORT[h]
}
function write_json(path, cnt, tarr, larr,   i) {
  printf "[\n" > path
  for (i = 1; i <= cnt; i++) {
    printf "  {\n    \"targets\": [\"%s\"],\n    \"labels\": {%s}\n  }%s\n", tarr[i], larr[i], (i < cnt ? "," : "") > path
  }
  printf "]\n" > path
  close(path)
}
{
  fname = FILENAME
  sub(/^.*\//, "", fname)
  sub(/\r$/, "")
  if ($0 ~ /^[[:space:]]*$/ || $0 ~ /^[[:space:]]*#/) next
  if (fname != "hosts.tsv" && !hosts_checked) {
    if (mon != 1) err("hosts.tsv", "必须恰好有 1 个启用的 monitor 主机（当前 " mon "）")
    hosts_checked = 1
  }
  if (fname == "hosts.tsv") {
    if (NF < 7) err("hosts.tsv:" FNR, "需要 7 列（name role ip gateway_port cert_cn san_ip enabled），实际 " NF " 列")
    name = $1; role = $2; ip = $3; gw = $4; cn = $5; san = $6; en = $7
    if (name !~ /^[A-Za-z0-9_-]+$/) err("hosts.tsv:" FNR, "name 非法（字母/数字/下划线/短横线）：" name)
    if (role != "host" && role != "monitor") err("hosts.tsv:" FNR, "role 只能是 host|monitor：" role)
    if (en != "true" && en != "false") err("hosts.tsv:" FNR, "enabled 只能是 true|false：" en)
    if (!ok_ip(ip)) err("hosts.tsv:" FNR, "ip 非法：" ip)
    if (!ok_ip(san)) err("hosts.tsv:" FNR, "san_ip 非法：" san)
    if (!ok_port(gw)) err("hosts.tsv:" FNR, "gateway_port 非法：" gw)
    if (cn !~ /^[A-Za-z0-9_-]+$/) err("hosts.tsv:" FNR, "cert_cn 非法（字母/数字/下划线/短横线）：" cn)
    if (name in HOST_EN) err("hosts.tsv:" FNR, "主机名重复：" name)
    HOST_ROLE[name] = role; HOST_IP[name] = ip; HOST_PORT[name] = gw; HOST_SAN[name] = san; HOST_EN[name] = en
    n_hosts++
    if (en == "true") {
      if (role == "monitor") mon++
      n_node++
      node_t[n_node] = target_of(name)
      node_l[n_node] = "\"host\":\"" name "\",\"role\":\"" role "\""
    }
    next
  }
  if (fname == "jvm.tsv") {
    if (NF < 6) err("jvm.tsv:" FNR, "需要至少 6 列（app host admin_port route_path labels enabled [upstream_host]）")
    app = $1; host = $2; port = $3; route = $4; labels = $5; en = $6
    if (en != "true" && en != "false") err("jvm.tsv:" FNR, "enabled 非法：" en)
    uphost = (NF >= 7 && $7 != "") ? $7 : "127.0.0.1"
    if (!ok_ip(uphost)) err("jvm.tsv:" FNR, "upstream_host 非法（需 IPv4，默认 127.0.0.1）：" uphost)
    if (en != "true") next
    if (app !~ /^[A-Za-z0-9_-]+$/) err("jvm.tsv:" FNR, "app 非法：" app)
    if (app in seen_app) err("jvm.tsv:" FNR, "app 重复：" app)
    seen_app[app] = 1
    if (!(host in HOST_EN) || HOST_EN[host] != "true") err("jvm.tsv:" FNR, "主机不存在或未启用：" host)
    if (!ok_port(port)) err("jvm.tsv:" FNR, "admin_port 非法：" port)
    if (route !~ /^\/[A-Za-z0-9_.\/-]+$/ || index(route, "..") > 0) err("jvm.tsv:" FNR, "route_path 非法：" route)
    if (route == "/metrics/node" || route ~ /^\/health\/(jvm|mw)\//) err("jvm.tsv:" FNR, "route_path 与固定路由冲突（禁止 /metrics/node、/health/jvm/*、/health/mw/*）：" route)
    if (route in seen_route) err("jvm.tsv:" FNR, "route_path 重复：" route)
    seen_route[route] = 1
    hroute = "/health/jvm/" app
    if (hroute in seen_route) err("jvm.tsv:" FNR, "自动健康路由与已有路由冲突：" hroute)
    seen_route[hroute] = 1
    lab = build_labels("app:" app "|host:" host "|__metrics_path__:" route, labels, "jvm.tsv:" FNR, "jvm")
    hlab = build_labels("app:" app "|host:" host, labels, "jvm.tsv:" FNR, "jvm")
    n_jvm++
    jvm_t[n_jvm] = target_of(host)
    jvm_l[n_jvm] = lab
    n_jvmh++
    jvmh_t[n_jvmh] = "https://" target_of(host) "/health/jvm/" app
    jvmh_l[n_jvmh] = hlab
    next
  }
  if (fname == "middleware.tsv") {
    if (NF < 7) err("middleware.tsv:" FNR, "需要至少 7 列（name host port route_path upstream_path labels enabled [upstream_host] [health_path]）")
    name = $1; host = $2; port = $3; route = $4; upath = $5; labels = $6; en = $7
    if (en != "true" && en != "false") err("middleware.tsv:" FNR, "enabled 非法：" en)
    uphost = (NF >= 8 && $8 != "") ? $8 : "127.0.0.1"
    healthpath = (NF >= 9) ? $9 : ""
    if (!ok_ip(uphost)) err("middleware.tsv:" FNR, "upstream_host 非法（需 IPv4，默认 127.0.0.1）：" uphost)
    if (en != "true") next
    if (name !~ /^[A-Za-z0-9_-]+$/) err("middleware.tsv:" FNR, "name 非法：" name)
    if (name in seen_mw) err("middleware.tsv:" FNR, "name 重复：" name)
    seen_mw[name] = 1
    if (!(host in HOST_EN) || HOST_EN[host] != "true") err("middleware.tsv:" FNR, "主机不存在或未启用：" host)
    if (!ok_port(port)) err("middleware.tsv:" FNR, "port 非法：" port)
    if (route !~ /^\/[A-Za-z0-9_.\/-]+$/ || index(route, "..") > 0) err("middleware.tsv:" FNR, "route_path 非法：" route)
    if (route == "/metrics/node" || route ~ /^\/health\/(jvm|mw)\//) err("middleware.tsv:" FNR, "route_path 与固定/自动路由冲突（禁止 /metrics/node、/health/jvm/*、/health/mw/*）：" route)
    if (route in seen_route) err("middleware.tsv:" FNR, "route_path 重复：" route)
    seen_route[route] = 1
    if (upath !~ /^\/[A-Za-z0-9_.\/-]+$/ || index(upath, "..") > 0) err("middleware.tsv:" FNR, "upstream_path 非法（需 / 开头且仅字母数字_./-）：" upath)
    if (healthpath != "" && (healthpath !~ /^\/[A-Za-z0-9_.\/-]+$/ || index(healthpath, "..") > 0)) err("middleware.tsv:" FNR, "health_path 非法（需 / 开头且仅字母数字_./-）：" healthpath)
    if (healthpath != "") {
      hroute = "/health/mw/" name
      if (hroute in seen_route) err("middleware.tsv:" FNR, "健康路由重复：" hroute)
      seen_route[hroute] = 1
    }
    lab = build_labels("name:" name "|host:" host "|__metrics_path__:" route, labels, "middleware.tsv:" FNR, "middleware")
    n_mw++
    mw_t[n_mw] = target_of(host)
    mw_l[n_mw] = lab
    if (healthpath != "") {
      hlab = build_labels("name:" name "|host:" host, labels, "middleware.tsv:" FNR, "middleware")
      n_mwh++
      mwh_t[n_mwh] = "https://" target_of(host) "/health/mw/" name
      mwh_l[n_mwh] = hlab
    }
    next
  }
  if (fname == "services.tsv") {
    if (NF < 5) err("services.tsv:" FNR, "需要 5 列（job name target host enabled）")
    job = $1; name = $2; tgt = $3; host = $4; en = $5
    if (en != "true" && en != "false") err("services.tsv:" FNR, "enabled 非法：" en)
    if (en != "true") next
    if (job != "blackbox-tcp" && job != "blackbox-http" && job != "blackbox-cert") err("services.tsv:" FNR, "job 只能是 blackbox-tcp|blackbox-http|blackbox-cert：" job)
    if (name !~ /^[A-Za-z0-9_-]+$/) err("services.tsv:" FNR, "name 非法：" name)
    if (host != "" && (!(host in HOST_EN) || HOST_EN[host] != "true")) err("services.tsv:" FNR, "host 不存在或未启用：" host)
    if (job == "blackbox-tcp") {
      if (tgt !~ /^[A-Za-z0-9_.:-]+:[0-9]+$/ || !ok_port(substr(tgt, index(tgt, ":") + 1))) err("services.tsv:" FNR, "tcp 目标应为 host:port：" tgt)
    } else {
      if (tgt !~ /^https?:\/\/[A-Za-z0-9._~:\/?#@!$&'()*+,;=%-]+$/) err("services.tsv:" FNR, "http/cert 目标需 http(s):// 开头且无空白/引号/反斜杠：" tgt)
    }
    lab = "\"name\":\"" name "\",\"host\":\"" host "\""
    if (job == "blackbox-tcp") { n_tcp++; tcp_t[n_tcp] = tgt; tcp_l[n_tcp] = lab }
    else if (job == "blackbox-http") { n_http++; http_t[n_http] = tgt; http_l[n_http] = lab }
    else { n_cert++; cert_t[n_cert] = tgt; cert_l[n_cert] = lab }
    next
  }
}
END {
  if (mon != 1) err("hosts.tsv", "必须恰好有 1 个启用的 monitor 主机（当前 " mon "）")
  write_json(OUTDIR "/node.json", n_node, node_t, node_l)
  write_json(OUTDIR "/jvm.json", n_jvm, jvm_t, jvm_l)
  write_json(OUTDIR "/jvm-health.json", n_jvmh, jvmh_t, jvmh_l)
  write_json(OUTDIR "/middleware.json", n_mw, mw_t, mw_l)
  write_json(OUTDIR "/middleware-health.json", n_mwh, mwh_t, mwh_l)
  write_json(OUTDIR "/blackbox-tcp.json", n_tcp, tcp_t, tcp_l)
  write_json(OUTDIR "/blackbox-http.json", n_http, http_t, http_l)
  write_json(OUTDIR "/blackbox-cert.json", n_cert, cert_t, cert_l)
  printf "  targets: node=%d jvm=%d jvm-health=%d middleware=%d middleware-health=%d blackbox=blackbox-tcp=%d,blackbox-http=%d,blackbox-cert=%d（主机 %d）\n", n_node, n_jvm, n_jvmh, n_mw, n_mwh, n_tcp, n_http, n_cert, n_hosts
}
AWK
if ! awk -v OUTDIR="$T/targets" -f "$T/inv.awk" "$INV_DIR/hosts.tsv" "$INV_DIR/jvm.tsv" "$INV_DIR/middleware.tsv" "$INV_DIR/services.tsv"; then
  die "清单校验或 targets 生成失败（见上面 [清单错误] 文件:行号）" "按 [清单错误] 指出的文件与行号修改 $INV_DIR/*.tsv 后重跑" "不要手工改 targets/*.json"
fi

# ---------- 2) 生成 OpenResty 模块路由（按主机） ----------
ROUTE_HOST=""
if [[ $SKIP_ROUTES -eq 0 ]]; then
  if [[ -n "$TARGET_HOST" ]]; then ROUTE_HOST="$TARGET_HOST"; else ROUTE_HOST="$(awk -F'\t' '!/^#/ && $2=="monitor" && $7=="true"{print $1; exit}' "$INV_DIR/hosts.tsv")"; fi
  awk -F'\t' -v n="$ROUTE_HOST" '!/^#/ && $1==n && $7=="true"{f=1} END{exit !f}' "$INV_DIR/hosts.tsv" \
    || die "--host 不存在或未启用：$ROUTE_HOST（$INV_DIR/hosts.tsv）" "cat $INV_DIR/hosts.tsv" "检查主机名拼写或 enabled 是否为 true"
  n_routes=0
  while IFS=$'\t' read -r app port route uphost; do
    [[ -n "${app:-}" ]] || continue
    render_tpl "$P1_PKG_TEMPLATES/route-jvm.conf.tpl" "$T/routes/jvm-${app}.conf" \
      "APP=$app" "HOST_NAME=$ROUTE_HOST" "ROUTE_PATH=$route" "ADMIN_PORT=$port" "UPSTREAM_HOST=$uphost" "CLIENT_CN=$PROMETHEUS_CLIENT_CN" \
      || die "生成路由失败：jvm-${app}.conf" "检查 inventory 与模板 $P1_PKG_TEMPLATES/route-jvm.conf.tpl"
    n_routes=$((n_routes+1))
  done < <(awk -F'\t' -v h="$ROUTE_HOST" '!/^#/ && NF>=6 && $2==h && $6=="true"{u=(NF>=7 && $7!="")?$7:"127.0.0.1"; print $1"\t"$3"\t"$4"\t"u}' "$INV_DIR/jvm.tsv")
  while IFS=$'\t' read -r name port route upath uphost; do
    [[ -n "${name:-}" ]] || continue
    healthpath="$(awk -F'\t' -v n="$name" -v h="$ROUTE_HOST" '!/^#/ && $1==n && $2==h && $7=="true" && NF>=9 {sub(/\r$/,"",$9); print $9; exit}' "$INV_DIR/middleware.tsv")"
    render_tpl "$P1_PKG_TEMPLATES/route-middleware.conf.tpl" "$T/routes/middleware-${name}.conf" \
      "NAME=$name" "HOST_NAME=$ROUTE_HOST" "ROUTE_PATH=$route" "PORT=$port" "UPSTREAM_PATH=$upath" "UPSTREAM_HOST=$uphost" "CLIENT_CN=$PROMETHEUS_CLIENT_CN" \
      || die "生成路由失败：middleware-${name}.conf" "检查 inventory 与模板 $P1_PKG_TEMPLATES/route-middleware.conf.tpl"
    if [[ -n "${healthpath:-}" ]]; then
      render_tpl "$P1_PKG_TEMPLATES/route-middleware-health.conf.tpl" "$T/routes/.middleware-${name}.health.conf" \
        "NAME=$name" "HOST_NAME=$ROUTE_HOST" "HEALTH_ROUTE=/health/mw/${name}" "PORT=$port" "HEALTH_PATH=$healthpath" "UPSTREAM_HOST=$uphost" "CLIENT_CN=$PROMETHEUS_CLIENT_CN" \
        || die "生成健康路由失败：middleware-${name}.health.conf" "检查 inventory 与模板 $P1_PKG_TEMPLATES/route-middleware-health.conf.tpl"
      cat "$T/routes/.middleware-${name}.health.conf" >> "$T/routes/middleware-${name}.conf" || die "合并健康路由失败：middleware-${name}.conf"
      rm -f "$T/routes/.middleware-${name}.health.conf"
    fi
    n_routes=$((n_routes+1))
  done < <(awk -F'\t' -v h="$ROUTE_HOST" '!/^#/ && NF>=7 && $2==h && $7=="true"{u=(NF>=8 && $8!="")?$8:"127.0.0.1"; print $1"\t"$3"\t"$4"\t"$5"\t"u}' "$INV_DIR/middleware.tsv")
  say "  routes($ROUTE_HOST): $n_routes 条"
fi

# ---------- 3) Prometheus 主配置/告警/规则 + promtool 校验 ----------
if [[ -z "$TARGET_HOST" ]]; then
  # ---- 3.0) 规则 staging、归属识别与同名冲突检查（不写宿主机任何文件） ----
  PKG_RULES_DIR="$P1_PKG_MONITOR/rules"
  RULES_STATE_FILE="$P1_STATE/prometheus-rules-managed.list"
  is_valid_rule_basename() { [[ "$1" =~ ^[A-Za-z0-9_.][A-Za-z0-9_.-]*\.yml$ ]]; }
  [[ -d "$PKG_RULES_DIR" ]] || die "缺少规则目录：$PKG_RULES_DIR（安装包 deploy/monitor/rules/*.yml）" "ls -ld $PKG_RULES_DIR" "从安装包重新上传 deploy/monitor/rules 后重试"
  pkg_rules=()
  while IFS= read -r rf; do
    [[ -n "$rf" ]] || continue
    bn="$(basename "$rf")"
    is_valid_rule_basename "$bn" || die "规则文件名非法（仅允许 [A-Za-z0-9_.-]+.yml）：$rf" "ls -l $rf" "修正安装包 deploy/monitor/rules 文件名后重试"
    pkg_rules+=("$rf")
  done < <(find "$PKG_RULES_DIR" -maxdepth 1 -type f -name '*.yml' -print | sort)
  [[ ${#pkg_rules[@]} -gt 0 ]] || die "规则目录为空：$PKG_RULES_DIR" "ls -la $PKG_RULES_DIR" "确认安装包包含 deploy/monitor/rules/jvm.yml"
  mkdir -p "$T/rules" "$T/pcheck/rules"
  : > "$T/pkg-rule-names"
  for rf in "${pkg_rules[@]}"; do
    bn="$(basename "$rf")"
    cp -a "$rf" "$T/rules/$bn" || die "复制规则到 staging 失败：$rf" "ls -l $rf; df -h /tmp"
    printf '%s\n' "$bn" >> "$T/pkg-rule-names"
  done
  : > "$T/managed-old.names"
  : > "$T/managed-old.hashes"
  if [[ -f "$RULES_STATE_FILE" ]]; then
    while IFS=$'\t' read -r obn oh; do
      [[ -n "${obn:-}" && "$obn" != \#* ]] || continue
      is_valid_rule_basename "$obn" || die "受管规则状态清单含非法文件名：$obn（$RULES_STATE_FILE）" "cat $RULES_STATE_FILE" "修复状态清单或从备份恢复后重试"
      printf '%s\n' "$obn" >> "$T/managed-old.names"
      printf '%s\t%s\n' "$obn" "${oh:-}" >> "$T/managed-old.hashes"
    done < "$RULES_STATE_FILE"
    sort -u -o "$T/managed-old.names" "$T/managed-old.names" || die "整理受管规则状态清单失败：$RULES_STATE_FILE" "ls -l $RULES_STATE_FILE; df -h /tmp"
  fi
  unmanaged_rules=()
  if [[ -d "$P1_PROM_DIR/rules" ]]; then
    while IFS= read -r ef; do
      [[ -n "$ef" ]] || continue
      bn="$(basename "$ef")"
      is_valid_rule_basename "$bn" || die "非受管规则文件名非法（仅允许 [A-Za-z0-9_.-]+.yml）：$ef" "ls -l $ef" "备份/改名该人工规则文件后重试（未修改任何文件）"
      if ! grep -qxF -- "$bn" "$T/managed-old.names"; then unmanaged_rules+=("$bn"); fi
    done < <(find "$P1_PROM_DIR/rules" -maxdepth 1 -type f -name '*.yml' -print | sort)
  fi
  # 受管规则被手工修改提示（状态清单哈希 vs 当前文件哈希）
  for rf in "${pkg_rules[@]}"; do
    bn="$(basename "$rf")"
    if grep -qxF -- "$bn" "$T/managed-old.names"; then
      oldh="$(awk -F'\t' -v n="$bn" '$1==n{print $2; exit}' "$T/managed-old.hashes")"
      curh="$(sha256sum "$P1_PROM_DIR/rules/$bn" 2>/dev/null | awk '{print $1}' || true)"
      if [[ -n "$oldh" && -n "$curh" && "$oldh" != "$curh" ]]; then
        warn "受管规则文件被手工修改，将按安装包覆盖（apply 前会备份）：$bn"
        evidence_add "rules:managed-drift" "$bn old=$oldh cur=$curh" || true
      fi
    fi
  done
  # 同名冲突 fail-closed：在写任何配置/状态文件前中止
  for rf in "${pkg_rules[@]}"; do
    bn="$(basename "$rf")"
    if [[ -f "$P1_PROM_DIR/rules/$bn" ]] && ! grep -qxF -- "$bn" "$T/managed-old.names"; then
      {
        printf '  包内受管规则：%s\n' "$rf"
        printf '  宿主机非受管同名文件：%s\n' "$P1_PROM_DIR/rules/$bn"
        diff -u "$P1_PROM_DIR/rules/$bn" "$rf" 2>/dev/null | head -40 || true
      } >&2
      die "规则文件名冲突：$bn 是宿主机非受管规则文件（未修改任何文件）" "ls -l $P1_PROM_DIR/rules/$bn; diff -u $P1_PROM_DIR/rules/$bn $rf" "备份/移出或改名该人工规则，或人工确认纳入安装包管理后重试"
    fi
  done
  # rule_files 列表：staging 受管 + 现有非受管（显式、排序去重）
  rule_names=()
  while IFS= read -r bn; do [[ -n "$bn" ]] && rule_names+=("$bn"); done < <( { printf '%s\n' "${pkg_rules[@]##*/}"; if [[ ${#unmanaged_rules[@]} -gt 0 ]]; then printf '%s\n' "${unmanaged_rules[@]}"; fi; } | awk 'NF && !seen[$0]++' | sort )
  rules_block=""
  for bn in "${rule_names[@]}"; do
    rules_block="${rules_block}  - /etc/prometheus/rules/${bn}"$'\n'
  done
  # pcheck 规则目录：staging 受管 + 现有非受管
  cp -a "$T/rules/." "$T/pcheck/rules/" 2>/dev/null || true
  if [[ ${#unmanaged_rules[@]} -gt 0 ]]; then
    for bn in "${unmanaged_rules[@]}"; do
      cp -a "$P1_PROM_DIR/rules/$bn" "$T/pcheck/rules/$bn" || die "复制非受管规则到校验目录失败：$bn" "ls -l $P1_PROM_DIR/rules/$bn; df -h /tmp"
    done
  fi
  # 状态清单期望内容（basename<TAB>sha256）
  : > "$T/rules-state.desired"
  for rf in "${pkg_rules[@]}"; do
    bn="$(basename "$rf")"
    printf '%s\t%s\n' "$bn" "$(sha256sum "$rf" | awk '{print $1}')" >> "$T/rules-state.desired"
  done
  say "  rules: managed=${#pkg_rules[@]} unmanaged=${#unmanaged_rules[@]}（rule_files: ${rule_names[*]}）"
  if [[ ${#unmanaged_rules[@]} -gt 0 ]]; then
    unmanaged_desc=""
    for bn in "${unmanaged_rules[@]}"; do
      uh="$(sha256sum "$P1_PROM_DIR/rules/$bn" | awk '{print $1}')"
      unmanaged_desc="${unmanaged_desc}${bn}(${uh}) "
    done
    say "  rules: unmanaged 保留（不删不改）：${unmanaged_desc}"
    evidence_add "rules:unmanaged" "$unmanaged_desc" || true
  fi

  render_tpl "$P1_PKG_TEMPLATES/prometheus.yml.tpl" "$T/prometheus.yml" "RULES_FILES=$rules_block" \
    || die "渲染 prometheus.yml 失败" "检查模板 $P1_PKG_TEMPLATES/prometheus.yml.tpl"
  cp -a "$P1_PKG_MONITOR/alerts.yml" "$T/alerts.yml" || die "读取 alerts.yml 失败"
  mkdir -p "$T/pcheck/targets"
  cp -a "$T/targets/." "$T/pcheck/targets/"
  cp -a "$T/alerts.yml" "$T/pcheck/alerts.yml"
  cp -a "$T/prometheus.yml" "$T/pcheck/prometheus.yml" || die "准备 promtool 校验目录失败" "ls -ld $T/pcheck"
  # 期望加载的规则组（alerts.yml + 受管/非受管 rules），用于热加载/重启后验证
  expected_groups="$(awk '
    /^[[:space:]]*-[[:space:]]*name:[[:space:]]*/ {
      line=$0
      sub(/^[[:space:]]*-[[:space:]]*name:[[:space:]]*/, "", line)
      sub(/[[:space:]]*#.*/, "", line)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
      gsub(/^["\047]|["\047]$/, "", line)
      if (line != "") print line
    }' "$T/pcheck/alerts.yml" "$T/pcheck/rules"/*.yml 2>/dev/null | sort -u)"
  expected_names="$(awk '
    /^[[:space:]]*-[[:space:]]*name:[[:space:]]*/ {
      line=$0
      sub(/^[[:space:]]*-[[:space:]]*name:[[:space:]]*/, "", line)
      sub(/[[:space:]]*#.*/, "", line)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
      gsub(/^["\047]|["\047]$/, "", line)
      if (line != "") print line
    }
    /^[[:space:]]*-[[:space:]]*(alert|record):[[:space:]]*/ {
      line=$0
      sub(/^[[:space:]]*-[[:space:]]*(alert|record):[[:space:]]*/, "", line)
      sub(/[[:space:]]*#.*/, "", line)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
      gsub(/^["\047]|["\047]$/, "", line)
      if (line != "") print line
    }' "$T/pcheck/alerts.yml" "$T/pcheck/rules"/*.yml 2>/dev/null | sort -u)"
  # promtool check config 会校验 tls_config 引用的证书文件是否存在：确定校验方式后再准备 TLS 校验文件
  validated=0
  can_host_promtool=0; can_docker_promtool=0
  command -v promtool >/dev/null 2>&1 && can_host_promtool=1
  if [[ $can_host_promtool -eq 0 ]] && command -v docker >/dev/null 2>&1 && docker image inspect prom/prometheus:v2.53.1 >/dev/null 2>&1; then can_docker_promtool=1; fi
  if [[ $can_host_promtool -eq 1 || $can_docker_promtool -eq 1 ]]; then
    mkdir -p "$T/pcheck/tls"
    for tf in ca.crt prometheus.crt prometheus.key; do
      [[ -f "$P1_TLS/$tf" ]] || die "缺少 Prometheus TLS 文件：$P1_TLS/$tf，无法完成 promtool 校验" "ls -l $P1_TLS" "先执行证书部署（install.sh 或 deploy/install/install-certs.sh --role monitor --name <监控主机名>）"
      cp -a "$P1_TLS/$tf" "$T/pcheck/tls/$tf" || die "复制 TLS 校验文件失败：$tf" "ls -ld $T/pcheck/tls; df -h /tmp"
    done
  fi
  # 宿主机 promtool：把 /etc/prometheus/ 与 /etc/prometheus-tls/ 都替换到临时校验目录
  sed -e "s|/etc/prometheus-tls/|$T/pcheck/tls/|g" -e "s|/etc/prometheus/|$T/pcheck/|g" "$T/prometheus.yml" > "$T/pcheck/prometheus-host.yml"
  # 容器内校验：不使用宿主机 bind mount；pcheck 内容复制到容器已有目录 /etc/prometheus，
  # TLS 文件位于 /etc/prometheus/tls/，因此容器配置只把 /etc/prometheus-tls/ 改为 /etc/prometheus/tls/
  sed "s|/etc/prometheus-tls/|/etc/prometheus/tls/|g" "$T/prometheus.yml" > "$T/pcheck/prometheus-container.yml"
  if [[ $can_host_promtool -eq 1 ]]; then
    if ! promtool check config "$T/pcheck/prometheus-host.yml" >/dev/null 2>&1; then
      promtool check config "$T/pcheck/prometheus-host.yml" 2>&1 | tail -20 || true
      die "promtool 校验 prometheus.yml 失败" "promtool check config $T/pcheck/prometheus-host.yml"
    fi
    validated=1
  elif [[ $can_docker_promtool -eq 1 ]]; then
    if ! cid="$(docker create --user 0:0 --entrypoint promtool prom/prometheus:v2.53.1 check config /etc/prometheus/prometheus-container.yml 2>"$T/prom-create.err")"; then
      cat "$T/prom-create.err" >&2 || true
      die "创建 promtool 校验容器失败" "docker image inspect prom/prometheus:v2.53.1; docker info" "确认 Docker 正常且镜像存在后重跑"
    fi
    if ! docker cp "$T/pcheck/." "$cid:/etc/prometheus" >/dev/null 2>"$T/prom-cp.err"; then
      cat "$T/prom-cp.err" >&2 || true
      docker rm -f "$cid" >/dev/null 2>&1 || true
      die "复制校验文件到 promtool 容器失败" "docker cp $T/pcheck/. $cid:/etc/prometheus" "确认 Docker 可写容器文件系统后重跑"
    fi
    set +e
    prom_out="$(docker start -a "$cid" 2>&1)"; prom_rc=$?
    set -e
    docker rm -f "$cid" >/dev/null 2>&1 || true
    if [[ $prom_rc -ne 0 ]]; then
      printf '%s\n' "$prom_out" | tail -20 >&2
      die "容器内 promtool 校验 prometheus.yml 失败" "查看上面 promtool 输出；检查 $P1_PROM_DIR 下的 alerts.yml/rules/targets 与模板" "修复后重跑 apply/install"
    fi
    validated=1
  fi
  if [[ $validated -eq 0 ]]; then
    die "缺少 promtool 且本地无 prom/prometheus:v2.53.1 镜像：无法完成配置/规则校验（拒绝写入）" "command -v promtool; docker image inspect prom/prometheus:v2.53.1" "先安装 promtool 或预拉取/加载 prom/prometheus:v2.53.1 镜像后重跑（install-monitor-stack 会自动预拉取）"
  fi
fi

if [[ "$APPLY" -eq 0 ]]; then
  say ""
  say "  [DRY-RUN] 将写入以下内容（未改动任何文件）："
  [[ -z "$TARGET_HOST" ]] && say "    Prometheus：$P1_PROM_DIR/{prometheus.yml,alerts.yml,targets/*.json,rules/*.yml}（targets 变更无需重启 Prometheus；规则变更 SIGHUP 热加载）"
  [[ $SKIP_ROUTES -eq 0 ]] && say "    OpenResty 路由：$P1_ROUTES_DIR/*.conf（主机：${ROUTE_HOST}），校验 openresty -t 后 reload"
  say "  如需生效：sudo bash $P1_PKG_DIR/deploy/render/render-config.sh --apply --root \"$P1_ROOT\" --inventory-dir \"$INV_DIR\"${TARGET_HOST:+ --host $TARGET_HOST}"
  exit 0
fi

need_root
changed_notes=()
# ---------- 4) 应用 OpenResty 路由 ----------
if [[ $SKIP_ROUTES -eq 0 && -n "$ROUTE_HOST" ]]; then
  if ! diff -rq "$P1_ROUTES_DIR" "$T/routes" >/dev/null 2>&1; then
    mkdir -p "$P1_BACKUPS" "$P1_ROUTES_DIR" || die "创建备份/路由目录失败：$P1_BACKUPS / $P1_ROUTES_DIR" "ls -ld $P1_ROOT"
    chmod 700 "$P1_BACKUPS" 2>/dev/null || true
    BK_R="$(mktemp -d "$P1_BACKUPS/routes-$(date +%Y%m%d-%H%M%S).XXXXXX")" || die "创建路由备份目录失败" "ls -ld $P1_BACKUPS"
    if [[ -d "$P1_ROUTES_DIR" ]] && ! cp -a "$P1_ROUTES_DIR/." "$BK_R/" 2>/dev/null; then
      die "备份现有路由失败：$P1_ROUTES_DIR → $BK_R（未修改任何路由）" "ls -ld $P1_BACKUPS $P1_ROUTES_DIR"
    fi
    restore_routes() { rm -f "$P1_ROUTES_DIR"/jvm-*.conf "$P1_ROUTES_DIR"/middleware-*.conf; cp -a "$BK_R/." "$P1_ROUTES_DIR/" 2>/dev/null || warn "路由回滚复制失败，备份目录保留：$BK_R"; }
    rm -f "$P1_ROUTES_DIR"/jvm-*.conf "$P1_ROUTES_DIR"/middleware-*.conf
    if ! cp -a "$T/routes/." "$P1_ROUTES_DIR/" 2>/dev/null; then
      restore_routes; die "写入路由失败：$P1_ROUTES_DIR（已回滚）" "ls -ld $P1_ROUTES_DIR; df -h $P1_ROOT"
    fi
    manifest_add dir "$P1_ROUTES_DIR"
    if command -v openresty >/dev/null 2>&1; then
      if ! openresty -t >/dev/null 2>&1; then openresty -t 2>&1 | tail -20 || true; restore_routes; die "openresty -t 失败（新路由未生效，已回滚）" "openresty -t" "检查 $P1_ROUTES_DIR 与 inventory route_path"; fi
      reload_openresty || { restore_routes; die "OpenResty reload 失败（已回滚路由）" "systemctl status openresty" "修复后重跑 apply"; }
      changed_notes+=("OpenResty 路由已更新并 reload（主机 $ROUTE_HOST）")
    else
      changed_notes+=("OpenResty 路由已更新（本机无 openresty，未 reload）")
    fi
    audit_log "render-routes($ROUTE_HOST)" "ok"
  else
    changed_notes+=("OpenResty 路由无变化（主机 $ROUTE_HOST）")
  fi
fi

# ---------- 5) 应用 Prometheus 配置/targets/rules（原子替换；失败回滚） ----------
if [[ -z "$TARGET_HOST" ]]; then
  mkdir -p "$P1_PROM_DIR" "$P1_PROM_TARGETS" "$P1_BACKUPS" "$P1_STATE" || die "创建 Prometheus 目录失败：$P1_PROM_DIR" "ls -ld $P1_ROOT"
  chmod 700 "$P1_BACKUPS" "$P1_STATE" 2>/dev/null || true
  rules_dir_existed=0; state_file_existed=0; manifest_existed=0
  [[ -d "$P1_PROM_DIR/rules" ]] && rules_dir_existed=1
  [[ -f "$RULES_STATE_FILE" ]] && state_file_existed=1
  [[ -f "$P1_MANIFEST" ]] && manifest_existed=1
  BK_P="$(mktemp -d "$P1_BACKUPS/prom-$(date +%Y%m%d-%H%M%S).XXXXXX")" || die "创建 Prometheus 备份目录失败" "ls -ld $P1_BACKUPS"
  mkdir -p "$BK_P/targets" "$BK_P/rules" || die "创建备份子目录失败：$BK_P" "ls -ld $BK_P"
  if [[ -f "$P1_PROM_DIR/prometheus.yml" ]] && ! cp -a "$P1_PROM_DIR/prometheus.yml" "$BK_P/" 2>/dev/null; then die "备份 prometheus.yml 失败（未修改任何配置）" "ls -ld $P1_BACKUPS $P1_PROM_DIR"; fi
  if [[ -f "$P1_PROM_DIR/alerts.yml" ]] && ! cp -a "$P1_PROM_DIR/alerts.yml" "$BK_P/" 2>/dev/null; then die "备份 alerts.yml 失败（未修改任何配置）" "ls -ld $P1_BACKUPS $P1_PROM_DIR"; fi
  if [[ -d "$P1_PROM_TARGETS" ]] && ! cp -a "$P1_PROM_TARGETS/." "$BK_P/targets/" 2>/dev/null; then die "备份 targets 失败（未修改任何配置）" "ls -ld $P1_BACKUPS $P1_PROM_TARGETS"; fi
  if [[ $rules_dir_existed -eq 1 ]] && ! cp -a "$P1_PROM_DIR/rules/." "$BK_P/rules/" 2>/dev/null; then die "备份 rules 失败（未修改任何配置）" "ls -ld $P1_BACKUPS $P1_PROM_DIR/rules"; fi
  if [[ $state_file_existed -eq 1 ]] && ! cp -a "$RULES_STATE_FILE" "$BK_P/prometheus-rules-managed.list" 2>/dev/null; then die "备份受管规则状态清单失败（未修改任何配置）" "ls -ld $P1_BACKUPS $RULES_STATE_FILE"; fi
  if [[ $manifest_existed -eq 1 ]] && ! cp -a "$P1_MANIFEST" "$BK_P/manifest.list" 2>/dev/null; then die "备份 manifest 失败（未修改任何配置）" "ls -ld $P1_BACKUPS $P1_MANIFEST"; fi
  restore_prom() {
    local restore_errs="" bn obn tmpf
    rm -f "$P1_PROM_TARGETS"/*.json 2>/dev/null || true
    cp -a "$BK_P/targets/." "$P1_PROM_TARGETS/" 2>/dev/null || restore_errs="$restore_errs targets"
    if [[ -f "$BK_P/prometheus.yml" ]]; then cp -a "$BK_P/prometheus.yml" "$P1_PROM_DIR/prometheus.yml" 2>/dev/null || restore_errs="$restore_errs prometheus.yml"; else rm -f "$P1_PROM_DIR/prometheus.yml" 2>/dev/null || restore_errs="$restore_errs rm-prometheus.yml"; fi
    if [[ -f "$BK_P/alerts.yml" ]]; then cp -a "$BK_P/alerts.yml" "$P1_PROM_DIR/alerts.yml" 2>/dev/null || restore_errs="$restore_errs alerts.yml"; else rm -f "$P1_PROM_DIR/alerts.yml" 2>/dev/null || restore_errs="$restore_errs rm-alerts.yml"; fi
    mkdir -p "$P1_PROM_DIR/rules" 2>/dev/null || restore_errs="$restore_errs mkdir-rules"
    if [[ "${rules_dir_existed:-0}" -eq 1 ]]; then
      # 只恢复受管文件；非受管规则不删除、不覆盖
      for rf in "${pkg_rules[@]}"; do
        bn="$(basename "$rf")"
        if [[ -f "$BK_P/rules/$bn" ]]; then
          tmpf="$(mktemp "$P1_PROM_DIR/rules/.${bn}.restore.XXXXXX" 2>/dev/null)" || { restore_errs="$restore_errs $bn"; continue; }
          if ! { cat "$BK_P/rules/$bn" > "$tmpf" && chmod 644 "$tmpf" && mv -f "$tmpf" "$P1_PROM_DIR/rules/$bn"; }; then rm -f "$tmpf"; restore_errs="$restore_errs $bn"; fi
        else
          rm -f "$P1_PROM_DIR/rules/$bn" 2>/dev/null || restore_errs="$restore_errs rm-$bn"
        fi
      done
      while IFS= read -r obn; do
        [[ -n "$obn" ]] || continue
        [[ -f "$BK_P/rules/$obn" ]] || continue
        tmpf="$(mktemp "$P1_PROM_DIR/rules/.${obn}.restore.XXXXXX" 2>/dev/null)" || { restore_errs="$restore_errs $obn"; continue; }
        if ! { cat "$BK_P/rules/$obn" > "$tmpf" && chmod 644 "$tmpf" && mv -f "$tmpf" "$P1_PROM_DIR/rules/$obn"; }; then rm -f "$tmpf"; restore_errs="$restore_errs $obn"; fi
      done < "$T/managed-old.names"
    else
      for rf in "${pkg_rules[@]}"; do
        bn="$(basename "$rf")"
        rm -f "$P1_PROM_DIR/rules/$bn" 2>/dev/null || restore_errs="$restore_errs rm-$bn"
      done
      while IFS= read -r obn; do
        [[ -n "$obn" ]] || continue
        rm -f "$P1_PROM_DIR/rules/$obn" 2>/dev/null || restore_errs="$restore_errs rm-$obn"
      done < "$T/managed-old.names"
      rmdir "$P1_PROM_DIR/rules" 2>/dev/null || true
    fi
    if [[ "${state_file_existed:-0}" -eq 1 ]]; then
      if [[ -f "$BK_P/prometheus-rules-managed.list" ]]; then
        tmpf="$(mktemp "$P1_STATE/.rules-state.restore.XXXXXX" 2>/dev/null)" || restore_errs="$restore_errs state"
        if [[ -n "${tmpf:-}" ]]; then
          if ! { cat "$BK_P/prometheus-rules-managed.list" > "$tmpf" && chmod 600 "$tmpf" && mv -f "$tmpf" "$RULES_STATE_FILE"; }; then rm -f "$tmpf"; restore_errs="$restore_errs state"; fi
        fi
      else
        restore_errs="$restore_errs state-backup-missing"
      fi
    else
      rm -f "$RULES_STATE_FILE" 2>/dev/null || restore_errs="$restore_errs rm-state"
    fi
    if [[ "${manifest_existed:-0}" -eq 1 ]]; then
      if [[ -f "$BK_P/manifest.list" ]]; then
        cp -a "$BK_P/manifest.list" "$P1_MANIFEST" 2>/dev/null || restore_errs="$restore_errs manifest"
      else
        restore_errs="$restore_errs manifest-backup-missing"
      fi
    else
      rm -f "$P1_MANIFEST" 2>/dev/null || true
    fi
    if [[ -n "$restore_errs" ]]; then
      die "回滚不完整（失败项：${restore_errs}）；备份目录保留：$BK_P" "ls -l $BK_P" "请手工从 $BK_P 恢复后重跑 apply"
    fi
  }
  # 规则变更检测：受管文件内容/集合/状态清单
  rules_changed=0
  for rf in "${pkg_rules[@]}"; do
    bn="$(basename "$rf")"
    if [[ ! -f "$P1_PROM_DIR/rules/$bn" ]] || ! cmp -s "$rf" "$P1_PROM_DIR/rules/$bn"; then rules_changed=1; fi
  done
  while IFS= read -r obn; do
    [[ -n "$obn" ]] || continue
    if ! grep -qxF -- "$obn" "$T/pkg-rule-names"; then rules_changed=1; fi
  done < "$T/managed-old.names"
  if ! cmp -s "$T/rules-state.desired" "$RULES_STATE_FILE" 2>/dev/null; then rules_changed=1; fi
  # 非受管规则内容由人工维护，无法用受管状态清单比对；存在时保守触发一次 SIGHUP 以加载其内容变化
  if [[ ${#unmanaged_rules[@]} -gt 0 ]]; then rules_changed=1; fi
  main_changed=0
  if ! cmp -s "$T/prometheus.yml" "$P1_PROM_DIR/prometheus.yml" 2>/dev/null; then main_changed=1; fi
  if ! cmp -s "$T/alerts.yml" "$P1_PROM_DIR/alerts.yml" 2>/dev/null; then main_changed=1; fi
  if [[ $rules_changed -eq 1 ]]; then main_changed=1; fi
  # targets 原子写：同目录临时文件 → mv；失败回滚
  for f in "$T/targets"/*.json; do
    b="$(basename "$f")"
    tmpf="$(mktemp "$P1_PROM_TARGETS/.${b}.XXXXXX")" || { restore_prom; die "创建临时文件失败：$P1_PROM_TARGETS（已回滚）" "ls -ld $P1_PROM_TARGETS"; }
    if ! { cat "$f" > "$tmpf" && chmod 644 "$tmpf" && mv -f "$tmpf" "$P1_PROM_TARGETS/$b"; }; then
      rm -f "$tmpf"; restore_prom; die "写入 target 文件失败：$b（已回滚）" "ls -ld $P1_PROM_TARGETS; df -h $P1_ROOT"
    fi
    manifest_add dir "$P1_PROM_TARGETS"; manifest_add file "$P1_PROM_TARGETS/$b"
  done
  if ! install -m 644 "$T/prometheus.yml" "$P1_PROM_DIR/prometheus.yml"; then restore_prom; die "写入 prometheus.yml 失败（已回滚）" "ls -ld $P1_PROM_DIR; df -h $P1_ROOT"; fi
  if ! install -m 644 "$T/alerts.yml" "$P1_PROM_DIR/alerts.yml"; then restore_prom; die "写入 alerts.yml 失败（已回滚）" "ls -ld $P1_PROM_DIR; df -h $P1_ROOT"; fi
  manifest_add dir "$P1_PROM_DIR"; manifest_add file "$P1_PROM_DIR/prometheus.yml"; manifest_add file "$P1_PROM_DIR/alerts.yml"
  # 规则写入（只动受管文件；非受管保留不删不改）
  mkdir -p "$P1_PROM_DIR/rules" || { restore_prom; die "创建 rules 目录失败（已回滚）" "ls -ld $P1_PROM_DIR; df -h $P1_ROOT"; }
  manifest_add dir "$P1_PROM_DIR/rules"
  while IFS= read -r obn; do
    [[ -n "$obn" ]] || continue
    if ! grep -qxF -- "$obn" "$T/pkg-rule-names" && [[ -f "$P1_PROM_DIR/rules/$obn" ]]; then
      rm -f "$P1_PROM_DIR/rules/$obn" || { restore_prom; die "删除已移除的受管规则失败：$obn（已回滚）" "ls -l $P1_PROM_DIR/rules/$obn"; }
      manifest_remove "file|$P1_PROM_DIR/rules/$obn|" || warn "移除 manifest 中已删除规则记录失败：$obn"
    fi
  done < "$T/managed-old.names"
  for rf in "${pkg_rules[@]}"; do
    bn="$(basename "$rf")"
    tmpf="$(mktemp "$P1_PROM_DIR/rules/.${bn}.XXXXXX")" || { restore_prom; die "创建规则临时文件失败：$P1_PROM_DIR/rules（已回滚）" "ls -ld $P1_PROM_DIR/rules; df -h $P1_ROOT"; }
    if ! { cat "$rf" > "$tmpf" && chmod 644 "$tmpf" && mv -f "$tmpf" "$P1_PROM_DIR/rules/$bn"; }; then
      rm -f "$tmpf"; restore_prom; die "写入规则文件失败：$bn（已回滚）" "ls -ld $P1_PROM_DIR/rules; df -h $P1_ROOT"
    fi
    manifest_add file "$P1_PROM_DIR/rules/$bn"
  done
  stmp="$(mktemp "$P1_STATE/.rules-managed.XXXXXX")" || { restore_prom; die "创建规则状态清单临时文件失败（已回滚）" "ls -ld $P1_STATE; df -h $P1_ROOT"; }
  if ! { cat "$T/rules-state.desired" > "$stmp" && chmod 600 "$stmp" && mv -f "$stmp" "$RULES_STATE_FILE"; }; then
    rm -f "$stmp"; restore_prom; die "写入受管规则状态清单失败（已回滚）" "ls -ld $P1_STATE; df -h $P1_ROOT"
  fi
  manifest_add file "$RULES_STATE_FILE"
  # 热加载/验证辅助函数
  prom_rules_api_ok() {
    local api compact nm
    api="$(curl --noproxy '*' -fsS -m 5 http://127.0.0.1:9090/api/v1/rules 2>/dev/null || true)"
    [[ -n "$api" ]] || return 1
    compact="$(printf '%s' "$api" | tr -d '[:space:]')"
    while IFS= read -r nm; do
      [[ -n "$nm" ]] || continue
      grep -Fq "\"name\":\"${nm}\"" <<< "$compact" || return 1
    done <<< "$expected_names"
    return 0
  }
  wait_prom_api_only() {
    local i
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
      if prom_rules_api_ok; then return 0; fi
      sleep 1
    done
    return 1
  }
  wait_prom_reload() {
    local before_lines="$1" new_logs i
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
      sleep 1
      new_logs="$(docker logs prometheus 2>&1 | tail -n +$((before_lines + 1)) || true)"
      if grep -qE 'Error loading config|Error reloading config|error loading config' <<< "$new_logs"; then return 1; fi
      if grep -qE 'Completed loading of configuration file' <<< "$new_logs" && prom_rules_api_ok; then
        return 0
      fi
    done
    return 1
  }
  wait_prom_reload_log() {
    local before_lines="$1" new_logs i
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
      sleep 1
      new_logs="$(docker logs prometheus 2>&1 | tail -n +$((before_lines + 1)) || true)"
      if grep -qE 'Error loading config|Error reloading config|error loading config' <<< "$new_logs"; then return 1; fi
      if grep -qE 'Completed loading of configuration file' <<< "$new_logs"; then return 0; fi
    done
    return 1
  }
  if [[ $main_changed -eq 1 ]]; then
    if command -v docker >/dev/null 2>&1 && [[ -f "$P1_COMPOSE_FILE" ]] && docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'prometheus'; then
      reload_ok=0
      before_lines="$(docker logs prometheus 2>&1 | wc -l | tr -d '[:space:]' || echo 0)"
      [[ "$before_lines" =~ ^[0-9]+$ ]] || before_lines=0
      if docker kill -s HUP prometheus >/dev/null 2>&1 && wait_prom_reload "$before_lines"; then
        reload_ok=1
        changed_notes+=("Prometheus 配置/告警/规则有变化，已 SIGHUP 热加载并验证")
      else
        if ( cd "$P1_COMPOSE_DIR" && docker compose -f "$P1_COMPOSE_FILE" restart prometheus >/dev/null 2>&1 ) && wait_prom_api_only; then
          reload_ok=1
          changed_notes+=("Prometheus 热加载未通过，已重启使配置/规则生效")
        fi
      fi
      if [[ $reload_ok -ne 1 ]]; then
        restore_prom
        if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'prometheus'; then
          old_before="$(docker logs prometheus 2>&1 | wc -l | tr -d '[:space:]' || echo 0)"
          [[ "$old_before" =~ ^[0-9]+$ ]] || old_before=0
          if docker kill -s HUP prometheus >/dev/null 2>&1 && wait_prom_reload_log "$old_before"; then
            die "Prometheus 配置/规则加载失败（已回滚配置、规则与 targets，旧配置已重新加载）" "docker logs --tail 50 prometheus; curl -s http://127.0.0.1:9090/api/v1/rules" "查看日志后重跑 apply"
          else
            die "Prometheus 配置/规则加载失败；文件已恢复但旧配置重新加载未验证成功，请立即手工检查" "docker logs --tail 50 prometheus; curl -s http://127.0.0.1:9090/api/v1/rules; ls -l $BK_P" "手工确认旧配置加载后重跑"
          fi
        else
          die "Prometheus 配置/规则加载失败（已回滚配置、规则与 targets；容器未运行，启动后生效）" "docker logs --tail 50 prometheus" "启动容器后确认规则加载"
        fi
      fi
    else
      changed_notes+=("Prometheus 配置/告警/规则已更新（容器尚未运行，将由 docker compose up -d 生效）")
    fi
  else
    changed_notes+=("Prometheus 配置/告警/规则无变化；targets 已原子更新（file_sd，30 秒内自动生效，无需重启）")
  fi
  audit_log "render-apply" "ok"
fi
say ""
ok "apply 完成："
for n in "${changed_notes[@]}"; do say "  - $n"; done
say "  验证：sudo bash $P1_PKG_DIR/deploy/ops/verify.sh --root $P1_ROOT（或 monitoring-ctl.sh status）"

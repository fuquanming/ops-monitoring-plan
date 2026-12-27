#!/usr/bin/env bash
# 证书：CA 签发（role=ca）或本机部署（role=host|monitor --name <name>）
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../common/paths.sh"
source "$SCRIPT_DIR/../common/lib.sh"
source "$SCRIPT_DIR/../common/manifest.sh"
source "$SCRIPT_DIR/../common/load-config.sh"
ROLE_ARG=""; HOST_NAME=""; BUNDLE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --role) ROLE_ARG="${2:-}"; shift 2 ;;
    --name) HOST_NAME="${2:-}"; shift 2 ;;
    --bundle) BUNDLE="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,3p' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done

if [[ "$ROLE_ARG" == "ca" ]]; then
  need_cmd openssl tar; need_root
  step "生成内部 CA（$P1_CA）"
  if [[ ! -f "$P1_CA/ca.crt" || ! -f "$P1_CA/ca.key" ]]; then
    if [[ "$P1_DRY_RUN" == "1" ]]; then plan "创建 CA：$P1_CA/ca.crt + ca.key"; else bash "$P1_PKG_CERTS/init-ca.sh" || die "生成 CA 失败"; manifest_add file "$P1_CA/ca.crt"; manifest_add file "$P1_CA/ca.key"; manifest_add dir "$P1_CA"; fi
  else
    ok "CA 已存在，沿用：$P1_CA/ca.crt"
  fi
  if [[ "$P1_DRY_RUN" == "1" ]]; then
    awk -F'\t' '!/^#/ && NF>=7 && $7=="true"{print "  签发 " $1 " (" $2 ") CN=" $5 " SAN=" $6}' "$HOSTS_TSV"
    plan "签发 Prometheus 客户端证书（CN=$PROMETHEUS_CLIENT_CN）并生成 $P1_CA_OUT/bundles/phase1-certs-<name>.tar.gz"
    exit 0
  fi
  BUNDLE_DIR="$P1_CA_OUT/bundles"
  install -d -m 700 "$P1_CA_OUT" "$BUNDLE_DIR"
  manifest_add dir "$P1_CA_OUT"; manifest_add dir "$BUNDLE_DIR"
  monitor_name=""
  while IFS=$'\t' read -r name role ip gwport cn san_ip enabled _rest || [[ -n "${name:-}" ]]; do
    [[ -z "${name:-}" || "$name" == \#* ]] && continue
    [[ "${enabled:-}" == "true" ]] || continue
    [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] || die "hosts.tsv 中主机名非法（字母/数字/下划线/短横线）：$name" "$HOSTS_TSV"
    [[ "${cn:-$name}" =~ ^[A-Za-z0-9_-]+$ ]] || die "hosts.tsv 中 $name 的 cert_cn 非法：${cn:-}" "$HOSTS_TSV"
    validate_ipv4 "$ip" || die "hosts.tsv 中 $name 的 ip 非法：$ip" "$HOSTS_TSV"
    validate_ipv4 "$san_ip" || die "hosts.tsv 中 $name 的 san_ip 非法：$san_ip" "$HOSTS_TSV"
    out="$P1_CA_OUT/$name"; rm -rf "$out"
    san_args=(--san-ip "$san_ip")
    [[ "$ip" != "$san_ip" ]] && san_args+=(--san-ip "$ip")
    bash "$P1_PKG_CERTS/issue-server.sh" --name "$name" --cn "${cn:-$name}" "${san_args[@]}" --out-dir "$out" \
      || die "签发 $name 服务端证书失败" "查看 $P1_CA 权限"
    install -m 644 "$P1_CA/ca.crt" "$out/ca.crt"
    install -m 644 "$out/${name}.crt" "$out/server.crt"
    install -m 600 "$out/${name}.key" "$out/server.key"
    if [[ "$role" == "monitor" ]]; then
      monitor_name="$name"
      bash "$P1_PKG_CERTS/issue-client.sh" --name "$PROMETHEUS_CLIENT_CN" --cn "$PROMETHEUS_CLIENT_CN" --out-dir "$out/prometheus" \
        || die "签发 Prometheus 客户端证书失败"
      install -m 644 "$out/prometheus/${PROMETHEUS_CLIENT_CN}.crt" "$out/prometheus.crt"
      install -m 600 "$out/prometheus/${PROMETHEUS_CLIENT_CN}.key" "$out/prometheus.key"
    fi
    rm -f "$out/${name}.crt" "$out/${name}.key"; rm -rf "$out/prometheus"
    bundle="$BUNDLE_DIR/phase1-certs-${name}.tar.gz"
    ( umask 077; tar czf "$bundle" -C "$out" . ) || die "打包 $name 证书失败" "ls -ld $BUNDLE_DIR"
    chmod 600 "$bundle"; manifest_add file "$bundle"
    san_desc="$san_ip"; [[ "$ip" != "$san_ip" ]] && san_desc="$san_ip,$ip"
    ok "已生成 $bundle（CN=${cn:-$name} SAN=$san_desc）"
  done < "$HOSTS_TSV"
  [[ -n "$monitor_name" ]] || die "hosts.tsv 中没有 role=monitor 的主机，无法生成 Prometheus 客户端证书" "$HOSTS_TSV"
  say ""
  say "下一步：把证书包复制到对应主机 /root/（例）："
  while IFS=$'\t' read -r name role ip gwport cn san_ip enabled _rest || [[ -n "${name:-}" ]]; do
    [[ -z "${name:-}" || "$name" == \#* ]] && continue
    [[ "${enabled:-}" == "true" ]] || continue
    say "  scp $BUNDLE_DIR/phase1-certs-${name}.tar.gz root@${ip}:/root/"
  done < "$HOSTS_TSV"
  if confirm "现在由脚本用 scp 自动复制到各主机？" y; then
    command -v scp >/dev/null 2>&1 || die "缺少 scp，无法自动复制证书包" "which scp" "安装 openssh-client 或手工执行上面的 scp 命令"
    while IFS=$'\t' read -r name role ip gwport cn san_ip enabled _rest || [[ -n "${name:-}" ]]; do
      [[ -z "${name:-}" || "$name" == \#* ]] && continue
      [[ "${enabled:-}" == "true" ]] || continue
      say "  [执行] scp $BUNDLE_DIR/phase1-certs-${name}.tar.gz root@${ip}:/root/"
      scp "$BUNDLE_DIR/phase1-certs-${name}.tar.gz" "root@${ip}:/root/" || die "scp 到 $name（$ip）失败" "检查 ssh 连通性与 root 登录" "手工执行上面的 scp 命令"
    done < "$HOSTS_TSV"
    ok "证书包已复制到各主机 /root/"
  fi
  audit_log "certs-issue" "ok"
  exit 0
fi

# 部署本机证书
[[ -n "$HOST_NAME" ]] || die "部署证书需要 --name <主机名>" "查看 $HOSTS_TSV"
row="$(awk -F'\t' -v n="$HOST_NAME" '!/^#/ && $1==n{print; exit}' "$HOSTS_TSV")"
[[ -n "$row" ]] || die "hosts.tsv 中找不到主机：$HOST_NAME" "$HOSTS_TSV"
IFS=$'\t' read -r h_name h_role h_ip h_port h_cn h_san h_en _ <<< "$row"
[[ "$h_en" == "true" ]] || die "主机 $HOST_NAME 在 hosts.tsv 中未启用（enabled=$h_en）" "$HOSTS_TSV"
if [[ "$ROLE_ARG" == "monitor" ]]; then expected_sans=("$DOCKER_GW_IP" "$h_ip"); expected_san="$DOCKER_GW_IP,$h_ip"; else expected_sans=("$h_ip"); expected_san="$h_ip"; fi
bundle="${BUNDLE:-/root/phase1-certs-${HOST_NAME}.tar.gz}"
step "部署本机证书（$HOST_NAME，SAN=$expected_san）"
if [[ "$P1_DRY_RUN" == "1" ]]; then plan "读取 $bundle → 校验 CN/SAN/CA → 安装到 $P1_TLS"; exit 0; fi
need_cmd openssl tar; need_root
[[ -e "$bundle" ]] || die "找不到证书包：$bundle" "ls -l /root/phase1-certs-*.tar.gz" "在证书机运行 install.sh --role ca，把 $P1_CA_OUT/bundles/phase1-certs-${HOST_NAME}.tar.gz 复制到本机 /root/（或用 --bundle <路径> 指定）"
[[ -f "$bundle" && ! -L "$bundle" ]] || die "证书包必须是普通文件（不能是符号链接）：$bundle" "ls -l $bundle"
owner="$(stat -c '%u' "$bundle" 2>/dev/null || true)"
[[ "$owner" == "0" ]] || die "证书包属主必须是 root（当前 uid=${owner:-未知}）：$bundle" "ls -l $bundle" "请由 root 重新复制证书包"
mode="$(stat -c '%a' "$bundle" 2>/dev/null || true)"
if [[ "$mode" != "600" ]]; then chmod 600 "$bundle" || die "chmod 600 $bundle 失败"; warn "证书包权限原为 $mode，已收紧为 600"; fi
T="$(mktemp -d /tmp/phase1-certs-extract.XXXXXX)"; trap 'rm -rf "$T"' EXIT
tar xzf "$bundle" -C "$T" || die "解压证书包失败：$bundle" "tar tzf $bundle"
for f in ca.crt server.crt server.key; do [[ -f "$T/$f" ]] || die "证书包缺少 $f：$bundle" "tar tzf $bundle"; done
subj="$(openssl x509 -in "$T/server.crt" -noout -subject -nameopt RFC2253 2>/dev/null || true)"
subj="${subj#subject=}"
[[ "$subj" == "CN=${h_cn}" ]] || die "服务端证书 CN 不是 ${h_cn}（实际：${subj:-无法读取}）" "openssl x509 -in <证书包>/server.crt -noout -subject -nameopt RFC2253" "回证书机按 hosts.tsv 重签"
san="$(openssl x509 -in "$T/server.crt" -noout -ext subjectAltName 2>/dev/null || true)"
for es in "${expected_sans[@]}"; do
  san_re="${es//./[.]}"
  grep -Eq "IP Address:${san_re}([^0-9]|\$)" <<< "$san" || die "服务端证书 SAN 不含 IP ${es}（实际：$(tr '\n' ' ' <<< "$san")）" "openssl x509 -in <证书包>/server.crt -noout -ext subjectAltName" "回证书机按 hosts.tsv 重签"
done
openssl verify -CAfile "$T/ca.crt" "$T/server.crt" >/dev/null 2>&1 || die "服务端证书校验失败（不是 ca.crt 签发）" "openssl verify -CAfile $T/ca.crt $T/server.crt"
if [[ "$ROLE_ARG" == "monitor" ]]; then
  for f in prometheus.crt prometheus.key; do [[ -f "$T/$f" ]] || die "证书包缺少 $f：$bundle" "tar tzf $bundle"; done
  psubj="$(openssl x509 -in "$T/prometheus.crt" -noout -subject -nameopt RFC2253 2>/dev/null || true)"
  psubj="${psubj#subject=}"
  [[ "$psubj" == "CN=${PROMETHEUS_CLIENT_CN}" ]] || die "客户端证书 CN 不是 ${PROMETHEUS_CLIENT_CN}（实际：${psubj:-无法读取}）" "openssl x509 -in <证书包>/prometheus.crt -noout -subject -nameopt RFC2253"
  openssl verify -CAfile "$T/ca.crt" "$T/prometheus.crt" >/dev/null 2>&1 || die "客户端证书校验失败（不是 ca.crt 签发）" "openssl verify"
fi
install -d -m 750 "$P1_TLS"
install -m 644 "$T/ca.crt" "$P1_TLS/ca.crt"
install -m 644 "$T/server.crt" "$P1_TLS/server.crt"
install -m 600 "$T/server.key" "$P1_TLS/server.key"
manifest_add dir "$P1_TLS"; manifest_add file "$P1_TLS/ca.crt"; manifest_add file "$P1_TLS/server.crt"; manifest_add file "$P1_TLS/server.key"
ok "服务端证书已安装到 $P1_TLS"
if [[ "$ROLE_ARG" == "monitor" ]]; then
  install -m 644 "$T/prometheus.crt" "$P1_TLS/prometheus.crt"
  install -m 600 "$T/prometheus.key" "$P1_TLS/prometheus.key"
  manifest_add file "$P1_TLS/prometheus.crt"; manifest_add file "$P1_TLS/prometheus.key"
  ok "Prometheus 客户端证书已安装到 $P1_TLS"
fi
audit_log "certs-deploy($HOST_NAME)" "ok"

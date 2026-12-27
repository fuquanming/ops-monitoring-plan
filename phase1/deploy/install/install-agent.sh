#!/usr/bin/env bash
# 安装 node_exporter（到 $P1_ROOT/runtime）+ systemd 锚点 + 证书到期 cron（libexec 只读运行脚本）
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../common/paths.sh"
source "$SCRIPT_DIR/../common/lib.sh"
source "$SCRIPT_DIR/../common/manifest.sh"
source "$SCRIPT_DIR/../common/load-config.sh"
HOST_NAME=""; NODE_BIN=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --name) HOST_NAME="${2:-}"; shift 2 ;;
    --node-exporter-bin) NODE_BIN="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,3p' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done
[[ -n "$HOST_NAME" ]] || die "缺少 --name <主机名>" "查看 $HOSTS_TSV"
VER="1.8.2"
step "安装 node_exporter（$P1_RUNTIME/node_exporter，只绑 127.0.0.1:${NODE_EXPORTER_PORT}）"
if [[ "$P1_DRY_RUN" == "1" ]]; then
  plan "准备 $P1_RUNTIME/node_exporter、系统用户 node_exporter、systemd 锚点、证书到期 cron（$P1_LIBEXEC/cert-expiry-textfile.sh）"
  exit 0
fi
need_cmd openssl tar systemctl ss ip curl; need_root
mkdir -p "$P1_RUNTIME" "$P1_LIBEXEC" "$P1_SYSTEMD_DIR" "$P1_CRON_DIR" "$P1_TEXTFILE"
chmod 755 "$P1_RUNTIME" 2>/dev/null || true; chmod 700 "$P1_LIBEXEC" 2>/dev/null || true
# 1) node_exporter 二进制
if [[ -x "$P1_RUNTIME/node_exporter" ]]; then
  ok "已存在 $P1_RUNTIME/node_exporter（跳过下载）"
elif [[ -n "$NODE_BIN" ]]; then
  [[ -f "$NODE_BIN" ]] || die "--node-exporter-bin 不存在：$NODE_BIN" "ls -l $NODE_BIN"
  install -m 0755 "$NODE_BIN" "$P1_RUNTIME/node_exporter" || die "安装 node_exporter 失败"
  ok "已从本地文件安装 node_exporter"
else
  need_cmd curl sha256sum
  arch="$(uname -m)"; case "$arch" in x86_64) ARCH=amd64 ;; aarch64|arm64) ARCH=arm64 ;; *) die "不支持的架构：$arch" "uname -m" ;; esac
  DL="$(mktemp -d /tmp/phase1-ne-dl.XXXXXX)"; trap 'rm -rf "$DL"' EXIT
  url="https://github.com/prometheus/node_exporter/releases/download/v${VER}/node_exporter-${VER}.linux-${ARCH}.tar.gz"
  sums="https://github.com/prometheus/node_exporter/releases/download/v${VER}/sha256sums.txt"
  say "  [执行] 下载 node_exporter v${VER}（$ARCH）"
  curl -fsSL -o "$DL/ne.tar.gz" "$url" || die "下载 node_exporter 失败（可能无外网）：$url" "curl -I $url" "离线：把二进制复制到服务器后运行 install.sh --node-exporter-bin <路径>"
  curl -fsSL -o "$DL/sums.txt" "$sums" || die "下载 sha256sums.txt 失败：$sums" "curl -I $sums"
  want="$(grep -E "^[a-f0-9]+  node_exporter-${VER}\.linux-${ARCH}\.tar\.gz$" "$DL/sums.txt" | awk '{print $1}' | head -1 || true)"
  got="$(sha256sum "$DL/ne.tar.gz" | awk '{print $1}')"
  [[ -n "$want" && "$want" == "$got" ]] || die "node_exporter SHA256 校验失败（期望 ${want:-无} 实际 $got）" "sha256sum $DL/ne.tar.gz" "确认网络可信后重试，或用 --node-exporter-bin 离线安装"
  tar xzf "$DL/ne.tar.gz" -C "$DL" || die "解压 node_exporter 失败"
  install -m 0755 "$DL/node_exporter-${VER}.linux-${ARCH}/node_exporter" "$P1_RUNTIME/node_exporter" || die "安装 node_exporter 失败"
  ok "已安装 node_exporter v${VER}（SHA256 校验通过）"
fi
manifest_add file "$P1_RUNTIME/node_exporter"
# 2) 系统用户 + textfile 目录
group_pre=0
getent group node_exporter >/dev/null 2>&1 && group_pre=1
if ! id node_exporter >/dev/null 2>&1; then
  useradd --no-create-home --shell /usr/sbin/nologin node_exporter || die "创建系统用户 node_exporter 失败" "id node_exporter"
  manifest_add user node_exporter
fi
if ! getent group node_exporter >/dev/null 2>&1; then
  groupadd node_exporter 2>/dev/null || die "创建系统组 node_exporter 失败" "getent group node_exporter"
fi
if [[ $group_pre -eq 0 ]]; then manifest_add group node_exporter; fi
# textfile 目录必须 root 所有，node_exporter 只读：避免 root 的证书到期脚本在可被 node_exporter 写入的目录里创建临时文件
chown root:node_exporter "$P1_TEXTFILE" || die "设置 $P1_TEXTFILE 属主失败"
chmod 755 "$P1_TEXTFILE"
manifest_add dir "$P1_TEXTFILE"
# 3) systemd unit（文件在根目录，系统里是符号链接）
unit="$P1_SYSTEMD_DIR/node_exporter.service"
render_tpl "$P1_PKG_TEMPLATES/node_exporter.service.tpl" "$unit" \
  "NODE_EXPORTER_BIN=$P1_RUNTIME/node_exporter" "NODE_EXPORTER_PORT=$NODE_EXPORTER_PORT" "TEXTFILE_DIR=$P1_TEXTFILE" \
  || die "渲染 node_exporter.service 失败" "检查模板 $P1_PKG_TEMPLATES/node_exporter.service.tpl"
chmod 644 "$unit"
manifest_add file "$unit"
ln -sfn "$unit" "$P1_SYSTEMD_UNIT_DIR/node_exporter.service" || die "创建 systemd 符号链接失败" "ls -ld $P1_SYSTEMD_UNIT_DIR"
manifest_add symlink "$P1_SYSTEMD_UNIT_DIR/node_exporter.service" "$unit"
manifest_add systemd-unit node_exporter.service
systemctl daemon-reload || die "systemctl daemon-reload 失败"
systemctl enable node_exporter >/dev/null 2>&1 || die "systemctl enable node_exporter 失败" "systemctl status node_exporter"
systemctl restart node_exporter || die "启动 node_exporter 失败" "systemctl status node_exporter --no-pager -l; journalctl -u node_exporter -n 30"
sleep 1
code="$(curl --noproxy '*' -s -m 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:${NODE_EXPORTER_PORT}/metrics" || true)"
[[ "$code" == "200" ]] || die "node_exporter 本机自测失败：http://127.0.0.1:${NODE_EXPORTER_PORT}/metrics 返回 ${code:-000}（期望 200）" "systemctl status node_exporter; ss -lntp | grep ${NODE_EXPORTER_PORT}" "查看 journalctl -u node_exporter -n 50"
ok "node_exporter 运行中（127.0.0.1:${NODE_EXPORTER_PORT} 返回 200）"
# 4) 证书到期脚本（libexec 只读运行时）+ cron 锚点
install -m 0700 "$P1_PKG_CERTS/cert-expiry-textfile.sh" "$P1_LIBEXEC/cert-expiry-textfile.sh" || die "安装证书到期脚本失败"
manifest_add file "$P1_LIBEXEC/cert-expiry-textfile.sh"
cron="$P1_CRON_DIR/monitoring-cert-expiry"
extra=""; [[ "$P1_ROLE" == "monitor" ]] && extra=" --extra-dir $P1_TLS"
printf '0 3 * * * root /bin/bash %s --host %s --tls-dir %s%s --out %s\n' "$P1_LIBEXEC/cert-expiry-textfile.sh" "$HOST_NAME" "$P1_TLS" "$extra" "$P1_TEXTFILE/tls_cert_expiry.prom" > "$cron"
chmod 644 "$cron"; manifest_add file "$cron"
ln -sfn "$cron" "$P1_CRON_SYSTEM_DIR/monitoring-cert-expiry" || die "创建 cron 符号链接失败" "ls -ld $P1_CRON_SYSTEM_DIR"
manifest_add symlink "$P1_CRON_SYSTEM_DIR/monitoring-cert-expiry" "$cron"
manifest_add cron monitoring-cert-expiry
/bin/bash "$P1_LIBEXEC/cert-expiry-textfile.sh" --host "$HOST_NAME" --tls-dir "$P1_TLS" $extra --out "$P1_TEXTFILE/tls_cert_expiry.prom" \
  || die "证书到期指标脚本首次执行失败" "ls -l $P1_TLS; ls -l $P1_TEXTFILE" "检查证书是否已安装（install-certs 先执行）"
chmod 644 "$P1_TEXTFILE/tls_cert_expiry.prom" 2>/dev/null || true
manifest_add file "$P1_TEXTFILE/tls_cert_expiry.prom"
ok "证书到期 cron 已就绪（/etc/cron.d/monitoring-cert-expiry）"
audit_log "agent-install($HOST_NAME)" "ok"

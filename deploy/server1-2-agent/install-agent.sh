#!/usr/bin/env bash
# =============================================================================
# SERVER1 (192.168.1.2) / SERVER2 (192.168.1.1) / SERVER3 被采集端安装（阶段一）
# =============================================================================
# 用法（需 root）：
#   sudo bash install-agent.sh --dry-run                    # 只检查
#   sudo bash install-agent.sh                              # 安装（默认绑 127.0.0.1）
#   sudo bash install-agent.sh --cleanup-old-ufw            # 清理旧版 9100 放行规则
#   sudo bash install-agent.sh --bind-address 127.0.0.1     # 指定监听（默认 127.0.0.1）
#   sudo bash install-agent.sh --port 9100 --version 1.8.2
# 阶段一变更（2026-12-20）：
#   - node_exporter 只绑 127.0.0.1:9100（不再绑内网 IP），由本机 OpenResty 9443 代理 /metrics/node
#   - 不再为 9100 添加 ufw 入站放行；ufw 只放行 SERVER3 → 9443（由 install-host-gateway.sh --apply-ufw 可选添加）
#   - 不执行 ufw enable/disable/reset/default，不修改原系统防火墙功能
#   - 旧版留下的 9100 ufw 放行规则可用 --cleanup-old-ufw 精确清理（只删旧清单记录的 9100 规则）
#   - node_exporter 由本脚本自动下载安装；OpenResty/Docker/系统工具需由运维/用户预装（脚本会提示）
# 做 4 件事：安装 node_exporter → systemd(本机回环) → 可选清理旧 ufw → 本机自测
# =============================================================================
set -euo pipefail

SERVER3_IP="192.168.1.3"
PORT="9100"
BIND_ADDR="127.0.0.1"
VER="1.8.2"
DRY_RUN=0
UFW_STATE="/etc/monitoring-agent-ufw.conf"
IFACE=""
LOCAL_IP_OVERRIDE=""
SKIP_CHECKSUM=0
ALLOW_CIDRS=()
CLEANUP_OLD_UFW=0

c_ok()   { printf '\033[32m[ OK ]\033[0m %s\n' "$*"; }
c_skip() { printf '\033[36m[SKIP]\033[0m %s\n' "$*"; }
c_warn() { printf '\033[33m[WARN]\033[0m %s\n' "$*"; }
c_plan() { printf '\033[35m[PLAN]\033[0m %s\n' "$*"; }
c_err()  { printf '\033[31m[ERR ]\033[0m %s\n' "$*" >&2; }
die()    { c_err "$*"; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --server3-ip) SERVER3_IP="${2:-}"; shift 2 ;;
    --port)       PORT="${2:-}"; shift 2 ;;
    --bind-address) BIND_ADDR="${2:-}"; shift 2 ;;
    --version)    VER="${2:-}"; shift 2 ;;
    --iface)      IFACE="${2:-}"; shift 2 ;;
    --local-ip)   LOCAL_IP_OVERRIDE="${2:-}"; shift 2 ;;
    --allow-cidr) ALLOW_CIDRS+=("${2:-}"); shift 2 ;;
    --enable-ufw) die "阶段一不修改原系统 ufw 开关/默认策略，已拒绝 --enable-ufw；请由运维用 --cleanup-old-ufw 清理旧 9100 规则，或由 OpenResty 脚本的可选 --apply-ufw 追加监控专用放行" ;;
    --cleanup-old-ufw) CLEANUP_OLD_UFW=1; shift ;;
    --skip-checksum) SKIP_CHECKSUM=1; shift ;;
    --dry-run)    DRY_RUN=1; shift ;;
    -h|--help)    awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0"; exit 0 ;;
    *) die "未知参数：$1（-h 看帮助）" ;;
  esac
done

[[ $EUID -eq 0 ]] || die "需要 root（sudo bash install-agent.sh）"
[[ "$PORT" =~ ^[0-9]{1,5}$ && "$PORT" -ge 1 && "$PORT" -le 65535 ]] || die "端口非法：$PORT"
[[ "$BIND_ADDR" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ || "$BIND_ADDR" == "localhost" ]] || die "非法绑定地址：$BIND_ADDR"

# ---------------------------------------------------------------------------
# 获取内网 IP
# ---------------------------------------------------------------------------
# 为什么不用 `hostname -I | awk '{print $1}'`：
#   装了 docker 的机器常把 172.17.0.1(docker0) 排在第一位，导致 node_exporter
#   绑到 docker0 上 —— 表现为「本机 curl 通、SERVER3 抓不到」，极难排查。
# 策略：① 显式 --local-ip 最高优先 ② 指定网卡 ③ 排除 docker/br-/veth 后取私网段
# ---------------------------------------------------------------------------
get_lan_ip() {
  local iface="${1:-}" ip=""

  if [[ -n "$iface" ]]; then
    ip=$(ip -4 addr show "$iface" 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1)
    if [[ -n "$ip" ]]; then
      echo "$ip"
      return
    fi
    c_warn "网卡 $iface 上没有 IPv4 地址，改为自动探测"
  fi

  ip=$(ip -4 addr show scope global 2>/dev/null \
        | grep -vE 'docker|br-|veth|virbr' \
        | awk '/inet /{print $2}' \
        | cut -d/ -f1 \
        | grep -E '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[0-1])\.)' \
        | head -n 1)

  echo "$ip"
}

if [[ -n "${LOCAL_IP_OVERRIDE:-}" ]]; then
  LOCAL_IP="$LOCAL_IP_OVERRIDE"
  IP_SRC="命令行 --local-ip"
else
  LOCAL_IP="$(get_lan_ip "${IFACE:-}")"
  IP_SRC="${IFACE:+网卡 $IFACE}${IFACE:-自动探测}"
fi

if [[ -z "$LOCAL_IP" ]]; then
  LOCAL_IP="$BIND_ADDR"
  c_warn "未探测到内网 IP；阶段一 node_exporter 只绑 $BIND_ADDR，仍可继续"
fi

case "$(uname -m)" in
  x86_64)  ARCH="amd64" ;;
  aarch64) ARCH="arm64" ;;
  *) die "不支持的架构：$(uname -m)" ;;
esac

echo "=============================================================="
echo " 被采集端安装"
echo " 本机   : $(hostname) / $LOCAL_IP"
echo " 监听   : ${BIND_ADDR}:${PORT}（阶段一：仅本机回环，由本机 OpenResty 代理）"
echo " 架构   : $ARCH   node_exporter: v$VER"
echo " 模式   : $( [[ $DRY_RUN -eq 1 ]] && echo '干跑（不改动）' || echo '实际执行' )"
echo "=============================================================="

# ----------------------------- 1. 检查 --------------------------------------
echo
echo "--- 1/5 环境检查 ---"
# 只自动安装 node_exporter；系统工具/OpenResty 等需由运维/用户预装
for _c in curl tar sha256sum systemctl ip ss; do
  if ! command -v "$_c" >/dev/null 2>&1; then
    die "缺少系统命令：$_c（node_exporter 的下载/安装依赖它）。请先由运维/用户安装该基础系统工具；本脚本只自动安装 node_exporter，不自动安装系统工具。"
  fi
done
c_ok "基础系统工具齐全（curl/tar/sha256sum/systemctl/ip/ss）"
if ! command -v openresty >/dev/null 2>&1; then
  c_warn "未检测到宿主机 OpenResty：node_exporter 可先安装（只绑 ${BIND_ADDR}:${PORT}），但后续 9443 入口需要用户/运维先预装 OpenResty（本脚本不自动安装 OpenResty）"
fi
if ss -lntp 2>/dev/null | grep -q ":${PORT} "; then
  c_warn "端口 $PORT 已被占用："
  ss -lntp | grep ":${PORT} " | sed 's/^/         /'
  c_warn "若已装过 node_exporter，本次将跳过安装只校正配置"
fi
c_ok "本机 IP $LOCAL_IP"

# ----------------------------- 2. 安装 --------------------------------------
echo
echo "--- 2/5 安装 node_exporter ---"
if [[ -x /usr/local/bin/node_exporter ]]; then
  c_skip "已存在 /usr/local/bin/node_exporter（$(/usr/local/bin/node_exporter --version 2>&1 | head -1)）"
else
  if [[ $DRY_RUN -eq 1 ]]; then
    c_plan "下载 node_exporter v${VER} (${ARCH}) 并安装到 /usr/local/bin"
  else
    DL_DIR="$(mktemp -d /tmp/node_exporter-dl.XXXXXX)"
    trap 'rm -rf "${DL_DIR:-}"' EXIT
    cd "$DL_DIR"
    URL="https://github.com/prometheus/node_exporter/releases/download/v${VER}/node_exporter-${VER}.linux-${ARCH}.tar.gz"
    SUMS_URL="https://github.com/prometheus/node_exporter/releases/download/v${VER}/sha256sums.txt"
    if curl -fsSL -o ne.tar.gz "$URL"; then
      # T-05：完整性校验，防止下载被截断或中间人替换
      if [[ $SKIP_CHECKSUM -eq 1 ]]; then
        c_warn "已指定 --skip-checksum，跳过 SHA256 校验（请自行确认下载来源可信）"
      else
        if ! curl -fsSL -o ne.sha256 "$SUMS_URL"; then
          rm -f ne.tar.gz
          die "无法下载 sha256sums.txt（$SUMS_URL），无法做完整性校验。请检查网络后重试；如确认风险并要跳过校验，请显式加 --skip-checksum。"
        fi
        # 用锚定正则，避免把 ...tar.gz.sbom 之类的同名条目也匹配进来
        WANT="$(grep -E "^[a-f0-9]+  node_exporter-${VER}\.linux-${ARCH}\.tar\.gz$" ne.sha256 | awk '{print $1}' | head -1 || true)"
        GOT="$(sha256sum ne.tar.gz | awk '{print $1}')"
        if [[ -z "$WANT" ]]; then
          rm -f ne.tar.gz ne.sha256
          die "sha256sums.txt 中未找到本平台条目（node_exporter-${VER}.linux-${ARCH}.tar.gz），无法校验完整性，中止安装。"
        fi
        if [[ "$WANT" != "$GOT" ]]; then
          c_err "SHA256 不匹配 —— 下载文件可能被篡改或损坏"
          c_err "  期望: $WANT"
          c_err "  实际: $GOT"
          rm -f ne.tar.gz ne.sha256
          die "校验失败，中止安装（确认网络可信后可加 --skip-checksum）"
        fi
        c_ok "SHA256 校验通过：$GOT"
        rm -f ne.sha256
      fi

      tar xf ne.tar.gz || die "解压 node_exporter 压缩包失败：ne.tar.gz"
      install -m 0755 "node_exporter-${VER}.linux-${ARCH}/node_exporter" /usr/local/bin/node_exporter \
          || die "安装 /usr/local/bin/node_exporter 失败"
      rm -rf ne.tar.gz "node_exporter-${VER}.linux-${ARCH}"
      c_ok "已安装 v$VER"
    else
      c_err "下载失败（可能无外网）。离线方案："
      echo "         1) 任意能上网的机器下载 $URL"
      echo "         2) 解压后把 node_exporter 传到本机 /usr/local/bin/ 并 chmod 755"
      die "中止"
    fi
  fi
fi

# ----------------------------- 3. systemd -----------------------------------
echo
echo "--- 3/5 systemd 服务（绑定 $BIND_ADDR:$PORT）---"
UNIT=/etc/systemd/system/node_exporter.service
if [[ $DRY_RUN -eq 1 ]]; then
  c_plan "写入 $UNIT 并 systemctl enable --now node_exporter"
else
  id node_exporter &>/dev/null || useradd --no-create-home --shell /usr/sbin/nologin node_exporter \
      || die "创建 node_exporter 系统用户失败"

  # T-04：textfile collector 目录（xxl-job 指标等由脚本写入这里）
  install -d -o node_exporter -g node_exporter -m 755 /var/lib/node_exporter/textfile \
      || die "创建 /var/lib/node_exporter/textfile 目录失败"

  cat > "$UNIT" <<EOF
[Unit]
Description=Node Exporter
After=network-online.target
Wants=network-online.target

[Service]
User=node_exporter
Group=node_exporter
Type=simple
# 阶段一：只绑本机回环（127.0.0.1），由本机 OpenResty 9443 mTLS 代理 /metrics/node
ExecStart=/usr/local/bin/node_exporter --web.listen-address=${BIND_ADDR}:${PORT} --collector.textfile.directory=/var/lib/node_exporter/textfile
Restart=always
RestartSec=5
NoNewPrivileges=true
ProtectSystem=full
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload || die "systemctl daemon-reload 失败"
  systemctl enable node_exporter || die "systemctl enable node_exporter 失败"
  systemctl restart node_exporter || die "systemctl restart node_exporter 失败"
  sleep 2
  if systemctl is-active --quiet node_exporter; then
    c_ok "node_exporter 运行中"
  else
    die "启动失败，查看：journalctl -u node_exporter -n 30"
  fi
fi

# ----------------------------- 4. 防火墙 ------------------------------------
echo
echo "--- 4/5 防火墙（阶段一：${BIND_ADDR}:${PORT} 只本机监听，不修改原系统防火墙功能）---"
if [[ $CLEANUP_OLD_UFW -eq 1 ]]; then
  if [[ -f "$UFW_STATE" ]]; then
    if ! command -v ufw >/dev/null 2>&1; then
      die "发现旧版规则清单 $UFW_STATE，但未安装 ufw，无法清理旧 ${PORT} 规则。请先安装 ufw 后重试，或手工核对清单处理。"
    fi
    if [[ $DRY_RUN -eq 1 ]]; then
      c_plan "按 $UFW_STATE 清理旧版 9100 规则（仅删清单中记录的 9100 规则，不改 ufw 开关/默认策略/其他规则）"
    else
      skipped=0
      while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        # 只允许删除旧版监控脚本记录的 9100 规则格式，防止误删原系统其他规则
        if [[ ! "$line" =~ ^(allow|deny)\ proto\ tcp\ from\ [^[:space:]]+\ to\ any\ port\ ${PORT}$ ]]; then
          c_warn "跳过不符合旧版监控规则格式的清单行（不改动原系统规则）：$line"
          skipped=$((skipped + 1))
          continue
        fi
        # shellcheck disable=SC2086
        out="$(ufw --force delete $line 2>&1 || true)"
        if grep -qiE 'Could not delete|not found|non-existent' <<< "$out"; then
          c_warn "旧规则已不存在（无需删除）：$line"
        elif grep -qiE 'ERROR|Invalid|Bad' <<< "$out"; then
          die "删除旧监控 ufw 规则失败：$line；输出：$out（规则清单保留：$UFW_STATE）"
        else
          c_ok "已删除旧监控 ufw 规则：$line"
        fi
      done < "$UFW_STATE"
      if [[ $skipped -gt 0 ]]; then
        c_warn "有 $skipped 行不符合旧版规则格式，已保留清单 $UFW_STATE 供人工核对（未删除）"
      else
        rm -f "$UFW_STATE"
        c_ok "已删除旧规则清单：$UFW_STATE"
      fi
    fi
  else
    c_skip "未找到旧规则清单 $UFW_STATE，无需清理"
  fi
else
  if [[ -f "$UFW_STATE" ]]; then
    c_warn "发现旧版规则清单 $UFW_STATE（可能包含 9100 放行）；如需清理请重跑并加 --cleanup-old-ufw"
  fi
  c_skip "阶段一 node_exporter 仅监听 ${BIND_ADDR}:${PORT}，无需 9100 入站放行；不修改原系统防火墙"
  c_plan "9443 入口防火墙由 deploy/openresty/install-host-gateway.sh --apply-ufw 可选追加（只允许 SERVER3，并记录供卸载删除）"
fi

# ----------------------------- 5. 自测 --------------------------------------
echo
echo "--- 5/5 自测 ---"
if [[ $DRY_RUN -eq 1 ]]; then
  c_plan "本机 curl --noproxy '*' http://${BIND_ADDR}:${PORT}/metrics 应返回 200"
else
  code=$(curl --noproxy '*' -s -o /dev/null -w '%{http_code}' "http://${BIND_ADDR}:${PORT}/metrics" || true)
  if [[ "$code" == "200" ]]; then
    c_ok "本机自测通过（200）"
  else
    c_err "本机自测失败：http://${BIND_ADDR}:${PORT}/metrics 返回 $code（预期 200）"
    die "检查：systemctl status node_exporter；journalctl -u node_exporter -n 50"
  fi
  echo
  echo " 下一步到 SERVER3 验证（需本机 OpenResty 9443 与 mTLS 已部署）："
  echo "   经 OpenResty: https://<本机IP>:9443/metrics/node（Prometheus 带客户端证书抓取）"
  echo "   然后在 Prometheus 的 /targets 页面确认 host 为 $(hostname) 的节点是 UP"
fi

echo
c_ok "完成"

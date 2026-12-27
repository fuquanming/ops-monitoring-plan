#!/usr/bin/env bash
# =============================================================================
# 阶段一监控（新版）· 唯一安装入口（管理脚本只在安装包里，服务器不保留管理脚本）
# 用法：
#   sudo bash install.sh                      # 自动识别角色并安装（推荐）
#   sudo bash install.sh --role ca            # 证书机：生成 CA + 为 hosts.tsv 各主机签证书
#   sudo bash install.sh --role host --name server1
#   sudo bash install.sh --role monitor --name server3
#   sudo bash install.sh --clean              # 清理上传安装包与临时文件，只留必须文件
#   sudo bash install.sh --clean-only         # 先检查必须文件，再清理
#   sudo bash install.sh --dry-run            # 只显示计划，不改任何文件
#   选项：--root <dir>（默认 /opt/monitoring） --apply-ufw --no-ufw --node-exporter-bin <path>
#         --yes --no-clean --remove-package-dir
# =============================================================================
set -euo pipefail
_root_pre=""
for ((i=1;i<=$#;i++)); do a="${!i}"; if [[ "$a" == "--root" ]]; then j=$((i+1)); _root_pre="${!j:-}"; fi; done
[[ -n "$_root_pre" ]] && export P1_ROOT="$_root_pre"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export P1_PACKAGE_DIR="$SCRIPT_DIR"
source "$SCRIPT_DIR/deploy/common/paths.sh"
source "$SCRIPT_DIR/deploy/common/lib.sh"
source "$SCRIPT_DIR/deploy/common/manifest.sh"
source "$SCRIPT_DIR/deploy/common/evidence.sh"
P1_ACTION="install"
ROLE_ARG=""; HOST_NAME=""; APPLY_UFW=0; NO_UFW=0; NODE_BIN=""; NO_CLEAN=0; CLEAN_ONLY=0; DO_CLEAN=0; REMOVE_PKG=0
need_val() { [[ $# -ge 2 && -n "${2:-}" ]] || die "参数 $1 缺少取值（--help 查看用法）"; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --role) need_val "$1" "${2:-}"; ROLE_ARG="$2"; shift 2 ;;
    --name) need_val "$1" "${2:-}"; HOST_NAME="$2"; shift 2 ;;
    --root) need_val "$1" "${2:-}"; P1_ROOT="$2"; shift 2 ;;
    --dry-run) P1_DRY_RUN=1; shift ;;
    --yes|-y) P1_YES=1; shift ;;
    --apply-ufw) APPLY_UFW=1; shift ;;
    --no-ufw) NO_UFW=1; shift ;;
    --node-exporter-bin) need_val "$1" "${2:-}"; NODE_BIN="$2"; shift 2 ;;
    --clean) DO_CLEAN=1; shift ;;
    --clean-only) CLEAN_ONLY=1; shift ;;
    --remove-package-dir) REMOVE_PKG=1; shift ;;
    --no-clean) NO_CLEAN=1; shift ;;
    -h|--help) awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0"; exit 0 ;;
    *) die "未知参数：$1（--help 查看用法）" ;;
  esac
done
[[ -n "$_root_pre" ]] && P1_ROOT="$_root_pre"
P1_ROOT="$(normalize_root "$P1_ROOT")" || die "--root 非法或危险（需绝对路径、至少两级、不能是 /、/opt、/etc、/tmp 等系统/共享目录、不能含 .. 或特殊字符/符号链接）：${P1_ROOT:-空}" "检查 --root 参数"
export P1_ROOT P1_DRY_RUN P1_YES P1_ACTION
source "$SCRIPT_DIR/deploy/common/paths.sh"

# ---- 清理模式 ----
if [[ $DO_CLEAN -eq 1 || $CLEAN_ONLY -eq 1 ]]; then
  if [[ "$P1_DRY_RUN" != "1" ]]; then need_root; p1_init_files; p1_lock; fi
  export P1_DRY_RUN P1_YES P1_LOG_FILE P1_EVIDENCE_FILE
  if [[ $CLEAN_ONLY -eq 1 ]]; then
    say "先检查必须文件是否齐全（再清理）…"
    P1_SKIP_TARGET_UP=1 bash "$SCRIPT_DIR/deploy/ops/verify.sh" --root "$P1_ROOT" || die "必须文件不齐全（见上面 [FAIL]），未执行清理" "按每项“查哪里”排查；缺文件请重新上传安装包运行 install.sh"
    say ""
  fi
  clean_extra=()
  [[ $REMOVE_PKG -eq 1 ]] && clean_extra+=(--remove-package-dir)
  bash "$SCRIPT_DIR/deploy/install/clean.sh" "${clean_extra[@]}" || die "清理失败" "查看上面输出"
  exit 0
fi

# ---- 安装模式 ----
source "$SCRIPT_DIR/deploy/common/load-config.sh"
if [[ "$P1_DRY_RUN" != "1" ]]; then need_root; fi
if [[ -z "$ROLE_ARG" ]]; then
  local_ips="$(ip -4 -o addr show scope global 2>/dev/null | awk '{split($4,a,"/"); print a[1]}' || true)"
  while IFS=$'\t' read -r n r ip gw cn san en _ || [[ -n "${n:-}" ]]; do
    [[ -z "${n:-}" || "$n" == \#* || "${en:-}" != "true" ]] && continue
    if grep -qxF "$ip" <<< "$local_ips"; then ROLE_ARG="$r"; HOST_NAME="$n"; break; fi
  done < "$HOSTS_TSV"
  if [[ -z "$ROLE_ARG" ]]; then
    if [[ "$P1_YES" == "1" ]]; then die "无法自动识别本机角色（本机 IP：$(echo $local_ips)），请用 --role ca|host|monitor [--name <名>]" "cat $HOSTS_TSV"; fi
    say "无法根据本机 IP 自动识别角色（本机 IP：$(echo $local_ips)）。请选择："
    say "  1) 证书机（CA）"; say "  2) 被监控主机（host）"; say "  3) 监控主机（monitor）"
    read -r -p "请输入 1/2/3: " ch
    case "$ch" in
      1) ROLE_ARG="ca" ;;
      2) ROLE_ARG="host"; read -r -p "  主机名（与 hosts.tsv 一致，如 server1）: " HOST_NAME ;;
      3) ROLE_ARG="monitor"; read -r -p "  主机名（与 hosts.tsv 一致，如 server3）: " HOST_NAME ;;
      *) die "无效选择：$ch" ;;
    esac
  fi
fi
case "$ROLE_ARG" in ca|host|monitor) ;; *) die "--role 只能是 ca | host | monitor：$ROLE_ARG" ;; esac
if [[ "$ROLE_ARG" != "ca" ]]; then
  [[ -n "$HOST_NAME" ]] || die "需要 --name <主机名>（或本机 IP 与 hosts.tsv 匹配时自动识别）" "查看 $HOSTS_TSV"
  [[ "$HOST_NAME" =~ ^[A-Za-z0-9_-]+$ ]] || die "主机名非法（只允许字母/数字/下划线/短横线）：$HOST_NAME" "$HOSTS_TSV"
  awk -F'\t' -v n="$HOST_NAME" '!/^#/ && $1==n{found=1} END{exit !found}' "$HOSTS_TSV" || die "hosts.tsv 中找不到主机：$HOST_NAME（$HOSTS_TSV）" "$HOSTS_TSV" "动态新增主机后请先把监控主机的 etc/inventory 同步到证书机/新主机（见 docs/04）"
fi
P1_ROLE="$ROLE_ARG"; P1_HOST_NAME="$HOST_NAME"; export P1_ROLE P1_HOST_NAME
title "阶段一监控（新版）安装：角色=${ROLE_ARG}$([[ -n "$HOST_NAME" ]] && echo " 主机=${HOST_NAME}") 根=${P1_ROOT}"
if [[ "$P1_DRY_RUN" == "1" ]]; then
  say "  [DRY-RUN] 只显示计划，不修改任何文件；配置来源：$P1_ENV_SRC"
  say "  配置：SERVER1=$SERVER1_IP SERVER2=$SERVER2_IP SERVER3=$SERVER3_IP DOCKER_GW=$DOCKER_GW_IP SUBNET=$DOCKER_NETWORK_SUBNET"
  if [[ "$ROLE_ARG" == "ca" ]]; then
    say "  计划：生成 CA（$P1_CA）；按 $HOSTS_TSV 为各主机签发服务端证书；为 monitor 主机签发 Prometheus 客户端证书（CN=$PROMETHEUS_CLIENT_CN）；输出 $P1_CA_OUT/bundles/phase1-certs-<name>.tar.gz"
  else
    say "  计划步骤："
    say "   1) 安装证书 → $P1_TLS"
    say "   2) 安装 node_exporter → $P1_RUNTIME/node_exporter + systemd 锚点 + 证书到期 cron"
    if [[ "$ROLE_ARG" == "monitor" ]]; then
      say "   3) 部署监控栈（compose/Prometheus/Grafana/...）→ 创建 Docker 网络 monitoring"
      say "   4) 渲染 9443 网关 → $P1_OR_DIR/monitoring-9443.conf + conf.d 符号链接 + nat 排除 systemd 单元"
      say "   5) 生成监控主机自身模块路由（routes/*.conf）"
      say "   6) 安装 9091 HTTPS 页面入口（htpasswd + OpenResty 配置）"
    else
      say "   3) 渲染 9443 网关 → $P1_OR_DIR/monitoring-9443.conf + conf.d 符号链接"
      say "   4) 生成本机模块路由（routes/*.conf，按 inventory）"
    fi
    [[ -n "${PROBE_HOST:-}" && "$HOST_NAME" == "$PROBE_HOST" ]] && say "   +) 安装外部探活（libexec + secrets + cron）"
    say "   +) ufw 放行（询问/--apply-ufw，失败不静默）→ verify 体检 → 询问清理上传安装包"
  fi
  exit 0
fi
# 旧版/旧布局残留检查（只报告，不静默、不自动删）
old_found=()
for old in /etc/monitoring-tls /etc/monitoring-openresty /etc/monitoring-phase1 "$P1_ROOT/nginx" "$P1_ROOT/.env" "$P1_ROOT/docker-compose.yml" /var/lib/node_exporter /var/log/openresty /var/backups/monitoring-phase1 /usr/local/bin/node_exporter /usr/local/sbin/probe-monitoring.sh /etc/monitoring-probe; do
  [[ -e "$old" ]] && old_found+=("$old")
done
if [[ ${#old_found[@]} -gt 0 && ! -f "$P1_MANIFEST" ]]; then
  printf '  [检测到旧版/非本版残留]\n'
  for o in "${old_found[@]}"; do printf '    - %s\n' "$o"; done
  die "检测到旧版安装残留（旧版与新版本不能同机混装）" "ls -ld ${old_found[*]}" "请先用旧版 uninstall.sh 卸载并清理上述目录后再装新版"
fi
p1_init_files; p1_lock
export P1_LOG_FILE P1_EVIDENCE_FILE
audit_log "install-start($ROLE_ARG${HOST_NAME:+/$HOST_NAME})" "start"
# 目录 + inventory + env
if [[ "$ROLE_ARG" == "ca" ]]; then
  mkdir -p "$P1_ROOT" "$P1_CA" "$P1_CA/inventory" "$P1_ENV_DIR" "$P1_LOGS" "$P1_STATE" "$P1_BACKUPS" "$P1_RUN"
  chmod 700 "$P1_CA" "$P1_CA/inventory" "$P1_LOGS" "$P1_STATE" "$P1_BACKUPS" "$P1_RUN" 2>/dev/null || true
  manifest_add dir "$P1_ROOT"; manifest_add dir "$P1_CA"; manifest_add dir "$P1_CA/inventory"; manifest_add dir "$P1_ENV_DIR"
  manifest_add dir "$P1_LOGS"; manifest_add dir "$P1_STATE"; manifest_add dir "$P1_BACKUPS"; manifest_add dir "$P1_RUN"
  for f in hosts.tsv jvm.tsv middleware.tsv services.tsv; do
    src="$P1_PKG_INVENTORY/$f"; [[ -f "$src" ]] || src="$P1_PKG_INVENTORY/$f.example"
    if [[ ! -f "$P1_CA/inventory/$f" ]]; then install -m 644 "$src" "$P1_CA/inventory/$f" || die "复制 inventory 失败：$f"; manifest_add file "$P1_CA/inventory/$f"; fi
  done
  # 证书机环境文件（可选，仅用于 --role ca 时保留配置）
  if [[ ! -f "$P1_ENV_FILE" ]]; then
    src="$P1_PKG_INVENTORY/prod.env"; [[ -f "$src" ]] || src="$P1_PKG_INVENTORY/prod.env.example"
    install -m 600 "$src" "$P1_ENV_FILE" || die "写入环境配置失败：$P1_ENV_FILE"; manifest_add file "$P1_ENV_FILE"
  fi
else
  for d in "$P1_ROOT" "$P1_RUNTIME" "$P1_LIBEXEC" "$P1_ETC" "$P1_ENV_DIR" "$P1_INV_DIR" "$P1_OR_DIR" "$P1_ROUTES_DIR" "$P1_SYSTEMD_DIR" "$P1_CRON_DIR" "$P1_COMPOSE_DIR" "$P1_PROM_DIR" "$P1_PROM_TARGETS" "$P1_ALERTMANAGER_DIR" "$P1_BLACKBOX_DIR" "$P1_GRAFANA_DIR" "$P1_TLS" "$P1_SECRETS" "$P1_STATE" "$P1_TEXTFILE" "$P1_LOGS" "$P1_BACKUPS" "$P1_DATA" "$P1_RUN"; do
    mkdir -p "$d"; manifest_add dir "$d"
  done
  chmod 755 "$P1_ROOT" "$P1_ETC" 2>/dev/null || true
  chmod 700 "$P1_STATE" "$P1_LOGS" "$P1_BACKUPS" "$P1_RUN" 2>/dev/null || true
  for f in hosts.tsv jvm.tsv middleware.tsv services.tsv; do
    src="$P1_PKG_INVENTORY/$f"; [[ -f "$src" ]] || src="$P1_PKG_INVENTORY/$f.example"
    if [[ ! -f "$P1_INV_DIR/$f" ]]; then install -m 644 "$src" "$P1_INV_DIR/$f" || die "复制 inventory 失败：$f"; manifest_add file "$P1_INV_DIR/$f"; fi
  done
  if [[ -f "$P1_ENV_FILE" ]]; then ok "沿用已有环境配置：$P1_ENV_FILE"; else
    src="$P1_PKG_INVENTORY/prod.env"; [[ -f "$src" ]] || src="$P1_PKG_INVENTORY/prod.env.example"
    install -m 600 "$src" "$P1_ENV_FILE" || die "写入环境配置失败：$P1_ENV_FILE"
    manifest_add file "$P1_ENV_FILE"; ok "已写入环境配置：$P1_ENV_FILE（600）"
  fi
  P1_ENV_SRC="$P1_ENV_FILE"; export P1_ENV_SRC; source "$SCRIPT_DIR/deploy/common/load-config.sh"
fi
manifest_init
# version.json 必须在首次 render-config 之前写入：render-config 在本机 IP 未匹配 hosts.tsv 时用 version.json 的 host/role 做边界校验
printf '{"version":"phase1-new-1.0","role":"%s","host":"%s","root":"%s","installed_at":"%s"}\n' "$ROLE_ARG" "$HOST_NAME" "$P1_ROOT" "$(date '+%F %T')" > "$P1_VERSION_FILE"
chmod 600 "$P1_VERSION_FILE"; manifest_add file "$P1_VERSION_FILE"
# PROBE_HOST 由 load-config.sh 从 prod.env 解析（none/disabled 时为空，不安装探活）
# ---- 按角色执行 ----
if [[ "$ROLE_ARG" == "ca" ]]; then
  bash "$SCRIPT_DIR/deploy/install/install-certs.sh" --role ca || die "证书签发失败" "查看上面输出"
else
  bash "$SCRIPT_DIR/deploy/install/install-certs.sh" --role "$ROLE_ARG" --name "$HOST_NAME" || die "证书部署失败" "查看上面输出"
  bash "$SCRIPT_DIR/deploy/install/install-agent.sh" --name "$HOST_NAME" ${NODE_BIN:+--node-exporter-bin "$NODE_BIN"} || die "node_exporter/证书到期安装失败" "查看上面输出"
  if [[ "$ROLE_ARG" == "monitor" ]]; then
    # 先起监控栈（创建 Docker 网络与 172.31.240.1 网关地址），再装 9443 网关，避免绑定未存在的 IP
    bash "$SCRIPT_DIR/deploy/install/install-monitor-stack.sh" || die "监控栈安装失败" "查看上面输出"
    bash "$SCRIPT_DIR/deploy/install/install-gateway.sh" --role monitor --name "$HOST_NAME" || die "9443 网关安装失败" "查看上面输出"
    # 网关已 include routes/*.conf，现在生成监控主机自身模块路由并校验
    bash "$SCRIPT_DIR/deploy/render/render-config.sh" --apply --host "$HOST_NAME" --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR" || die "生成监控主机模块路由失败" "查看上面输出"
    bash "$SCRIPT_DIR/deploy/install/install-ui.sh" || die "9091 页面入口安装失败" "查看上面输出"
  else
    bash "$SCRIPT_DIR/deploy/install/install-gateway.sh" --role "$ROLE_ARG" --name "$HOST_NAME" || die "9443 网关安装失败" "查看上面输出"
    bash "$SCRIPT_DIR/deploy/render/render-config.sh" --apply --host "$HOST_NAME" --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR" || die "生成本机模块路由失败" "查看上面输出"
  fi
  if [[ -n "${PROBE_HOST:-}" && "$HOST_NAME" == "$PROBE_HOST" ]]; then
    bash "$SCRIPT_DIR/deploy/install/install-probe.sh" --name "$HOST_NAME" || die "外部探活安装失败" "查看上面输出"
  fi
  # ufw（可选，非静默；--yes 时只有显式 --apply-ufw 才添加，避免无 ufw 环境自动化中断）
  ufw_rules=()
  if [[ "$ROLE_ARG" == "monitor" ]]; then
    ufw_rules=("allow from ${SERVER1_IP} to any port ${MONITOR_UI_PORT} proto tcp")
    [[ -n "${PROBE_HOST:-}" && -n "${SERVER2_IP:-}" ]] && ufw_rules+=("allow from ${SERVER2_IP} to any port ${MONITOR_UI_PORT} proto tcp")
    ufw_rules+=("allow from ${DOCKER_NETWORK_SUBNET} to any port ${MONITOR_HTTPS_PORT} proto tcp")
  else
    hport="$(awk -F'\t' -v n="$HOST_NAME" '!/^#/ && $1==n{print $4; exit}' "$P1_INV_DIR/hosts.tsv")"
    validate_port "${hport:-}" || die "hosts.tsv 中 $HOST_NAME 的 gateway_port 非法：${hport:-空}" "$P1_INV_DIR/hosts.tsv"
    ufw_rules=("allow from ${SERVER3_IP} to any port ${hport} proto tcp")
  fi
  do_ufw=0
  if [[ $NO_UFW -eq 1 ]]; then do_ufw=0; info "按 --no-ufw 跳过 ufw 放行规则"
  elif [[ $APPLY_UFW -eq 1 ]]; then do_ufw=1
  elif [[ "$P1_YES" == "1" ]]; then do_ufw=0; info "非交互模式（--yes）未加 --apply-ufw：跳过 ufw（如需自动放行请加 --apply-ufw）"
  elif confirm "是否添加监控专用 ufw 放行规则（只新增 allow，不改默认策略/开关）？" y; then do_ufw=1; fi
  if [[ $do_ufw -eq 1 ]]; then
    command -v ufw >/dev/null 2>&1 || die "未安装 ufw，无法自动添加放行规则" "which ufw" "安装并启用 ufw 后重跑，或加 --no-ufw / 手工放行"
    ufw status 2>/dev/null | grep -q '^Status: active' || die "ufw 未启用（inactive）：本脚本不会修改 ufw 开关/默认策略" "ufw status" "先确认防火墙状态，或改为 --no-ufw 按文档手工放行"
    for rule in "${ufw_rules[@]}"; do
      [[ "$rule" =~ ^allow\ from\ [^[:space:]]+\ to\ any\ port\ [0-9]{1,5}\ proto\ tcp$ ]] || die "内部错误：ufw 规则格式非法：$rule"
      read -r -a rule_arr <<< "$rule"
      set +e; out="$(ufw "${rule_arr[@]}" 2>&1)"; rc=$?; set -e
      if [[ $rc -eq 0 ]] && ! grep -qiE 'ERROR|Invalid|Bad' <<< "$out"; then
        if grep -qi 'Skipping adding existing rule' <<< "$out"; then say "  [跳过] ufw 规则已存在：$rule"
        else say "  [新增] ufw 规则：$rule"; printf '%s\n' "$rule" >> "$P1_UFW_STATE"; manifest_add ufw "$rule"; fi
      else die "ufw 添加规则失败：$rule；输出：$out" "ufw status numbered" "检查 ufw 状态"; fi
    done
    chmod 600 "$P1_UFW_STATE" 2>/dev/null || true; manifest_add file "$P1_UFW_STATE"
  fi
fi
# 自检
step "自检（verify.sh）"
P1_SKIP_TARGET_UP=1 bash "$SCRIPT_DIR/deploy/ops/verify.sh" --root "$P1_ROOT" --role "$ROLE_ARG" || die "安装后自检未通过（见上面 [FAIL] 项与证据文件）" "查看 $P1_EVIDENCE_FILE 与每项“查哪里”" "修复后重新运行 install.sh（已存在项会沿用）"
ok "自检通过"
# 清理
if [[ $NO_CLEAN -eq 0 ]]; then
  if confirm "是否清理上传的安装包与临时文件，只保留必须文件？（推荐 Y）" y; then
    clean_extra=(); [[ $REMOVE_PKG -eq 1 ]] && clean_extra+=(--remove-package-dir)
    bash "$SCRIPT_DIR/deploy/install/clean.sh" "${clean_extra[@]}" || die "清理失败" "查看上面输出"
  else
    info "未清理安装包与临时文件；以后可运行：sudo bash $SCRIPT_DIR/install.sh --clean"
  fi
fi
audit_log "install-done($ROLE_ARG${HOST_NAME:+/$HOST_NAME})" "ok"
say ""
ok "安装完成（角色=${ROLE_ARG}$([[ -n "$HOST_NAME" ]] && echo " 主机=${HOST_NAME}")）"
if [[ "$ROLE_ARG" == "ca" ]]; then
  say "下一步：按上面提示把 $P1_CA_OUT/bundles/phase1-certs-<主机名>.tar.gz 复制到各主机 /root/，再到各主机上传安装包运行 sudo bash install.sh"
elif [[ "$ROLE_ARG" == "monitor" ]]; then
  say "下一步：到 SERVER1、SERVER2 执行安装；三台装完后在监控主机上传安装包运行 sudo bash monitoring-ctl.sh verify 复查"
  say "页面入口：https://${SERVER1_IP}:8443/monitoring/（SERVER1 8443 为手工配置）；9091 本机：https://${SERVER3_IP}:${MONITOR_UI_PORT}/grafana/（用户名 ops，密码=安装时设置的口令）"
else
  say "下一步：三台都装完后到监控主机复查（verify）；服务器上未保留管理脚本，后续操作请上传安装包执行"
fi
say "日志：$P1_LOG_FILE"; say "证据：$P1_EVIDENCE_FILE"

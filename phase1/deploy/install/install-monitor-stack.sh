#!/usr/bin/env bash
# 监控主机：部署监控栈配置、secrets、渲染 Prometheus/路由、启动容器并自检
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../common/paths.sh"
source "$SCRIPT_DIR/../common/lib.sh"
source "$SCRIPT_DIR/../common/manifest.sh"
source "$SCRIPT_DIR/../common/load-config.sh"
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) sed -n '2,3p' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done
step "部署监控栈（compose/prometheus/alertmanager/blackbox/grafana/dingtalk）"
if [[ "$P1_DRY_RUN" == "1" ]]; then
  plan "复制监控栈配置到 $P1_ETC，生成 secrets，渲染 prometheus.yml/targets/路由，docker compose up -d 并自检"
  exit 0
fi
need_cmd docker openssl curl; need_root
docker compose version >/dev/null 2>&1 || die "需要 Docker Compose v2（docker compose）" "docker compose version" "请升级 Docker/Compose 后重跑"
# 1) 复制静态配置
mkdir -p "$P1_PROM_DIR" "$P1_PROM_TARGETS" "$P1_ALERTMANAGER_DIR" "$P1_BLACKBOX_DIR" "$P1_GRAFANA_DIR" "$P1_COMPOSE_DIR" "$P1_DATA" "$P1_BACKUPS"
bb_was_running=0
if command -v docker >/dev/null 2>&1 && docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'blackbox'; then bb_was_running=1; fi
bb_cfg_before="$(sha256sum "$P1_BLACKBOX_DIR/blackbox.yml" 2>/dev/null | awk '{print $1}' || true)"
bb_cert_before="none"
if [[ -d "$P1_BLACKBOX_TLS" ]]; then
  bb_cert_before="$(sha256sum "$P1_BLACKBOX_TLS/ca.crt" "$P1_BLACKBOX_TLS/prometheus.crt" "$P1_BLACKBOX_TLS/prometheus.key" 2>/dev/null | awk '{print $1}' | tr '\n' ' ' || true)"
fi
install -m 644 "$P1_PKG_MONITOR/alerts.yml" "$P1_PROM_DIR/alerts.yml" || die "复制 alerts.yml 失败"
install -m 644 "$P1_PKG_MONITOR/alertmanager.yml" "$P1_ALERTMANAGER_DIR/alertmanager.yml" || die "复制 alertmanager.yml 失败"
install -m 644 "$P1_PKG_MONITOR/blackbox.yml" "$P1_BLACKBOX_DIR/blackbox.yml" || die "复制 blackbox.yml 失败"
# Blackbox/Prometheus 最小证书目录：仅 ca.crt / prometheus.crt / prometheus.key（不挂载整个 tls，避免暴露 OpenResty server.key）
for tf in ca.crt prometheus.crt prometheus.key; do
  [[ -f "$P1_TLS/$tf" ]] || die "缺少 Prometheus/Blackbox 所需证书文件：$P1_TLS/$tf" "ls -l $P1_TLS" "先部署监控主机证书（install-certs.sh --role monitor --name <主机名>）后重试"
done
sync_minimal_tls_dir() {
  local dest="$1" label="$2" unexpected
  if [[ -L "$dest" ]]; then die "$label 最小证书目录不能是符号链接：$dest" "ls -ld $dest" "移出符号链接后重跑 refresh"; fi
  if [[ -e "$dest" && ! -d "$dest" ]]; then die "$label 最小证书目录不是目录：$dest" "ls -ld $dest" "移出该文件后重跑 refresh"; fi
  if [[ ! -d "$dest" ]]; then install -d -m 700 "$dest" || die "创建 $label 最小证书目录失败：$dest" "ls -ld $(dirname "$dest")"; fi
  chmod 700 "$dest" || die "设置 $label 最小证书目录权限失败：$dest" "ls -ld $dest"
  unexpected="$(find "$dest" -mindepth 1 -maxdepth 1 ! -name 'ca.crt' ! -name 'prometheus.crt' ! -name 'prometheus.key' -print 2>/dev/null || true)"
  if [[ -n "$unexpected" ]]; then
    die "$label 最小证书目录包含非允许条目（仅允许 ca.crt/prometheus.crt/prometheus.key）：$(printf '%s' "$unexpected" | tr '\n' ' ')" "ls -la $dest" "备份/移出非允许文件后重跑 refresh（不会自动删除）"
  fi
  install -m 644 "$P1_TLS/ca.crt" "$dest/ca.crt" || die "复制 ca.crt 到 $label 最小证书目录失败"
  install -m 644 "$P1_TLS/prometheus.crt" "$dest/prometheus.crt" || die "复制 prometheus.crt 到 $label 最小证书目录失败"
  install -m 600 "$P1_TLS/prometheus.key" "$dest/prometheus.key" || die "复制 prometheus.key 到 $label 最小证书目录失败"
}
sync_minimal_tls_dir "$P1_BLACKBOX_TLS" "Blackbox"
sync_minimal_tls_dir "$P1_PROM_TLS" "Prometheus"
bb_cfg_after="$(sha256sum "$P1_BLACKBOX_DIR/blackbox.yml" 2>/dev/null | awk '{print $1}' || true)"
bb_cert_after="$(sha256sum "$P1_BLACKBOX_TLS/ca.crt" "$P1_BLACKBOX_TLS/prometheus.crt" "$P1_BLACKBOX_TLS/prometheus.key" 2>/dev/null | awk '{print $1}' | tr '\n' ' ' || true)"
bb_cfg_changed=0; [[ "$bb_cfg_before" != "$bb_cfg_after" ]] && bb_cfg_changed=1
bb_cert_changed=0; [[ "$bb_cert_before" != "$bb_cert_after" ]] && bb_cert_changed=1
mkdir -p "$P1_GRAFANA_DIR/provisioning" "$P1_GRAFANA_DIR/dashboards"
cp -a "$P1_PKG_MONITOR/grafana/provisioning/." "$P1_GRAFANA_DIR/provisioning/" || die "复制 grafana provisioning 失败"
cp -a "$P1_PKG_MONITOR/grafana/dashboards/." "$P1_GRAFANA_DIR/dashboards/" || die "复制 grafana dashboards 失败"
install -m 644 "$P1_PKG_MONITOR/docker-compose.yml" "$P1_COMPOSE_FILE" || die "复制 docker-compose.yml 失败"
for d in "$P1_PROM_DIR" "$P1_PROM_TARGETS" "$P1_PROM_TLS" "$P1_ALERTMANAGER_DIR" "$P1_BLACKBOX_DIR" "$P1_BLACKBOX_TLS" "$P1_GRAFANA_DIR" "$P1_COMPOSE_DIR" "$P1_DATA"; do manifest_add dir "$d"; done
for f in "$P1_PROM_DIR/alerts.yml" "$P1_PROM_TLS/ca.crt" "$P1_PROM_TLS/prometheus.crt" "$P1_PROM_TLS/prometheus.key" "$P1_ALERTMANAGER_DIR/alertmanager.yml" "$P1_BLACKBOX_DIR/blackbox.yml" "$P1_BLACKBOX_TLS/ca.crt" "$P1_BLACKBOX_TLS/prometheus.crt" "$P1_BLACKBOX_TLS/prometheus.key" "$P1_COMPOSE_FILE"; do manifest_add file "$f"; done
# compose .env（非敏感：基址与网络参数）
cat > "$P1_COMPOSE_DIR/.env" <<ENV
MONITOR_BASE_URL=${MONITOR_BASE_URL}
DOCKER_NETWORK_NAME=${DOCKER_NETWORK_NAME}
DOCKER_NETWORK_SUBNET=${DOCKER_NETWORK_SUBNET}
DOCKER_GW_IP=${DOCKER_GW_IP}
ENV
chmod 600 "$P1_COMPOSE_DIR/.env"; manifest_add file "$P1_COMPOSE_DIR/.env"
# 2) secrets：Grafana 管理员口令
mkdir -p "$P1_SECRETS"; chmod 750 "$P1_SECRETS"
gp="$P1_SECRETS/grafana_admin_password"
if [[ -f "$gp" ]]; then ok "沿用已有 Grafana 管理员口令：$gp"; else
  if [[ "$P1_YES" == "1" ]]; then gpass="$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-12)"; warn "非交互模式：已生成随机 Grafana 管理员口令（admin）：${gpass}  —— 请记录"; else
    while true; do read -rsp "  请设置 Grafana 管理员口令（admin，至少 8 位）: " gpass; echo; [[ ${#gpass} -ge 8 ]] && break; warn "至少 8 位"; done
  fi
  ( umask 077; printf '%s' "$gpass" > "$gp" ) || die "写入 $gp 失败"; chmod 600 "$gp"; unset gpass
  ok "已生成 $gp（600）"
fi
manifest_add file "$gp"
# 3) secrets：钉钉 webhook（允许留空=占位符，会明确警告）
dk_dir="$P1_SECRETS/dingtalk"; dk="$dk_dir/config.yml"
mkdir -p "$dk_dir"; chmod 755 "$dk_dir"
if [[ -f "$dk" ]]; then ok "沿用已有钉钉配置：$dk"; else
  w1=""; w2=""; s1=""; s2=""
  if [[ "$P1_YES" != "1" ]]; then
    read -r -p "  钉钉普通告警 webhook URL（可留空，留空则告警不会发送）: " w1 || true
    read -r -p "  钉钉 P0 告警 webhook URL（留空则与普通共用）: " w2 || true
    [[ -n "$w2" ]] || w2="$w1"
    read -rsp "  普通机器人加签 secret（可留空，输入不回显）: " s1 || true; echo
    read -rsp "  P0 机器人加签 secret（可留空，输入不回显）: " s2 || true; echo
  fi
  [[ -n "$w1" ]] || { w1="https://oapi.dingtalk.com/robot/send?access_token=PLACEHOLDER"; warn "未填写钉钉 webhook：使用占位地址，告警不会真正发送；可编辑 $dk 后执行 docker compose restart webhook-dingtalk"; }
  [[ -n "$w2" ]] || w2="$w1"
  tmp="$(mktemp /tmp/phase1-dk.XXXXXX)"
  # 用 shell 字面量替换（不经 sed/awk/argv，避免 & | \ 破坏 URL 或被 ps 看到凭据）
  render_tpl "$P1_PKG_MONITOR/dingtalk-config.yml.tpl" "$tmp" \
    "DEFAULT=$w1" "DEFAULT_SECRET=$s1" "P0=$w2" "P0_SECRET=$s2" \
    || { rm -f "$tmp"; die "渲染钉钉配置失败" "检查模板 $P1_PKG_MONITOR/dingtalk-config.yml.tpl"; }
  unset w1 w2 s1 s2
  if grep -q '@@[A-Z_]*@@' "$tmp"; then rm -f "$tmp"; die "渲染钉钉配置失败（仍有占位符）"; fi
  install -m 440 -o root -g 65534 "$tmp" "$dk" || { rm -f "$tmp"; die "写入 $dk 失败" "ls -ld $dk_dir"; }
  rm -f "$tmp"
  ok "已生成 $dk（440 root:65534）"
fi
manifest_add dir "$dk_dir"; manifest_add file "$dk"
# 4) 数据目录
for d in prometheus grafana alertmanager; do mkdir -p "$P1_DATA/$d"; manifest_add dir "$P1_DATA/$d"; done
# 5) 渲染 Prometheus 配置/targets + 监控主机自身路由
# 先用 promtool 强制校验配置/规则：首次安装时 compose up 尚未拉取镜像，这里先确保 prom/prometheus 镜像存在
if command -v docker >/dev/null 2>&1 && ! docker image inspect prom/prometheus:v2.53.1 >/dev/null 2>&1; then
  say "  [执行] 预拉取 Prometheus 镜像（用于 promtool 校验配置/规则）"
  if ! ( cd "$P1_COMPOSE_DIR" && docker compose -f "$P1_COMPOSE_FILE" pull prometheus ); then
    die "无法获取 prom/prometheus:v2.53.1 镜像（无法完成规则校验，未写入配置）" "cd $P1_COMPOSE_DIR && docker compose -f $P1_COMPOSE_FILE pull prometheus" "检查网络或先 docker load 离线镜像后重跑"
  fi
fi
bash "$P1_PKG_DIR/deploy/render/render-config.sh" --apply --skip-routes --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR" || die "渲染监控配置失败" "查看上面报错（inventory 或模板）"
# 6) 校验 compose 与网络
( cd "$P1_COMPOSE_DIR" && docker compose -f "$P1_COMPOSE_FILE" config -q ) || die "docker compose 配置校验失败" "cd $P1_COMPOSE_DIR && docker compose -f $P1_COMPOSE_FILE config"
net_existed=0
if docker network inspect "$DOCKER_NETWORK_NAME" >/dev/null 2>&1; then
  net_existed=1
  gw="$(docker network inspect "$DOCKER_NETWORK_NAME" --format '{{range .IPAM.Config}}{{.Gateway}}{{end}}' 2>/dev/null || true)"
  sub="$(docker network inspect "$DOCKER_NETWORK_NAME" --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}' 2>/dev/null || true)"
  [[ "$gw" == "$DOCKER_GW_IP" && "$sub" == "$DOCKER_NETWORK_SUBNET" ]] || die "已有 Docker 网络 $DOCKER_NETWORK_NAME 的子网/网关与配置不一致（实际 ${sub:-?}/${gw:-?}，期望 ${DOCKER_NETWORK_SUBNET}/${DOCKER_GW_IP}）" "docker network inspect $DOCKER_NETWORK_NAME" "修改 prod.env 的 DOCKER_GW_IP/DOCKER_NETWORK_SUBNET 或清理旧网络后重试"
fi
compose_images=()
while IFS= read -r img; do
  [[ -n "$img" ]] && compose_images+=("$img")
done < <(grep -E '^[[:space:]]*image:[[:space:]]*' "$P1_COMPOSE_FILE" | sed -E 's/^[[:space:]]*image:[[:space:]]*//; s/[[:space:]]*$//' | grep -v '^\$' | sort -u)
say "  [执行] docker compose up -d"
if ! ( cd "$P1_COMPOSE_DIR" && docker compose -f "$P1_COMPOSE_FILE" up -d ); then
  # 失败时把已拉取的镜像/已创建的网络记入清单，避免后续卸载漏清
  for img in "${compose_images[@]}"; do
    if docker image inspect "$img" >/dev/null 2>&1; then manifest_add docker-image "$img"; fi
  done
  if [[ $net_existed -eq 0 ]] && docker network inspect "$DOCKER_NETWORK_NAME" >/dev/null 2>&1; then manifest_add docker-network "$DOCKER_NETWORK_NAME" created; fi
  die "docker compose up -d 失败（已把已拉取镜像/已创建网络记入清单）" "cd $P1_COMPOSE_DIR && docker compose -f $P1_COMPOSE_FILE logs --tail=50" "查看容器日志（可能镜像拉取失败/端口占用）"
fi
if [[ $net_existed -eq 0 ]]; then manifest_add docker-network "$DOCKER_NETWORK_NAME" created; fi
for img in "${compose_images[@]}"; do manifest_add docker-image "$img"; done
# blackbox 配置/最小证书变化且容器原本运行：docker compose up -d 不会因 bind mount 内容变化重建容器，需重启使其生效
if [[ $bb_was_running -eq 1 && ( $bb_cfg_changed -eq 1 || $bb_cert_changed -eq 1 ) ]]; then
  say "  [执行] blackbox 配置或证书有变化，重启 blackbox 容器"
  if ! ( cd "$P1_COMPOSE_DIR" && docker compose -f "$P1_COMPOSE_FILE" restart blackbox >/dev/null 2>&1 ); then
    die "blackbox 重启失败（配置/证书已写入但未生效）" "cd $P1_COMPOSE_DIR && docker compose -f $P1_COMPOSE_FILE logs --tail=50 blackbox" "修复后重跑 refresh 或 docker compose restart blackbox"
  fi
fi
# 7) 自检：容器全部 running + 安全基线 flags
sleep 3
ps_out="$(cd "$P1_COMPOSE_DIR" && docker compose -f "$P1_COMPOSE_FILE" ps --format '{{.Name}} {{.State}}' 2>/dev/null || true)"
running="$(awk '$2=="running"{c++} END{print c+0}' <<< "$ps_out")"
expected="$(grep -cE '^[[:space:]]*image:' "$P1_COMPOSE_FILE" || true)"
[[ "$running" == "$expected" ]] || die "监控容器未全部运行（$running/$expected）" "cd $P1_COMPOSE_DIR && docker compose -f $P1_COMPOSE_FILE ps; docker compose -f $P1_COMPOSE_FILE logs --tail=50" "查看未运行容器日志后重跑"
ok "监控容器全部运行（$running/$expected）"
# 容器内 promtool 复验 Prometheus 配置（首次安装时 render 可能尚未拉取镜像）
if ( cd "$P1_COMPOSE_DIR" && docker compose -f "$P1_COMPOSE_FILE" exec -T prometheus promtool check config /etc/prometheus/prometheus.yml ) >/dev/null 2>&1; then
  ok "容器内 promtool 校验 prometheus.yml 通过"
else
  ( cd "$P1_COMPOSE_DIR" && docker compose -f "$P1_COMPOSE_FILE" logs --tail=30 prometheus ) 2>&1 | tail -30 || true
  die "容器内 promtool 校验 prometheus.yml 失败" "cd $P1_COMPOSE_DIR && docker compose -f $P1_COMPOSE_FILE logs --tail=50 prometheus" "检查 /opt/monitoring/etc/prometheus 配置后重跑"
fi
flags="$(curl --noproxy '*' -fsS -m 5 http://127.0.0.1:9090/api/v1/status/flags 2>/dev/null || true)"
[[ -n "$flags" ]] || die "读不到 Prometheus /api/v1/status/flags" "curl -s http://127.0.0.1:9090/api/v1/status/flags; docker logs --tail 30 prometheus" "检查 Prometheus 是否启动成功"
grep -q '"web.enable-admin-api":"false"' <<< "$flags" && grep -q '"web.enable-lifecycle":"false"' <<< "$flags" \
  || die "Prometheus 安全基线未满足：admin-api 或 lifecycle 不是 false" "curl -s http://127.0.0.1:9090/api/v1/status/flags | grep -o '\"web.enable-[a-z-]*\":\"[a-z]*\"'" "检查 compose command 不要传这两个参数（不传即默认 false）"
ok "Prometheus 安全基线通过（admin-api=false，lifecycle=false）"
audit_log "monitor-stack-install" "ok"

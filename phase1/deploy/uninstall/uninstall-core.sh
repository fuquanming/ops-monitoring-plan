#!/usr/bin/env bash
# 卸载核心：按 state/manifest.list 精确删除安装产生的全部文件/链接/规则/用户/容器/网络/镜像
# 默认全清（含 data/backups/镜像/日志/用户/配置）；保留用 --keep-data / --keep-backups / --keep-certs
# CA：证书机额外询问是否删除 CA（默认不删；--purge-ca 才删）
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
KEEP_DATA=0; KEEP_BACKUPS=0; KEEP_CERTS=0; PURGE_CA=0
need_val() { [[ $# -ge 2 && -n "${2:-}" ]] || die "参数 $1 缺少取值（--help 查看用法）"; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --root) need_val "$1" "${2:-}"; P1_ROOT="$2"; shift 2 ;;
    --dry-run) P1_DRY_RUN=1; shift ;;
    --yes|-y) P1_YES=1; shift ;;
    --keep-data) KEEP_DATA=1; shift ;;
    --keep-backups) KEEP_BACKUPS=1; shift ;;
    --keep-certs) KEEP_CERTS=1; shift ;;
    --purge-ca) PURGE_CA=1; shift ;;
    -h|--help) awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done
[[ -n "$_root_pre" ]] && P1_ROOT="$_root_pre"
P1_ROOT="$(normalize_root "$P1_ROOT")" || die "--root 非法或危险（需绝对路径、至少两级、不能是 /、/opt、/etc、/tmp 等系统/共享目录、不能含 .. 或特殊字符/符号链接）：${P1_ROOT:-空}" "检查 --root 参数"
export P1_ROOT P1_DRY_RUN P1_YES
source "$SCRIPT_DIR/../common/paths.sh"
[[ "$P1_DRY_RUN" == "1" ]] || need_root
P1_ACTION="uninstall"
if [[ "$P1_DRY_RUN" == "1" ]]; then
  P1_LOG_FILE=""; P1_EVIDENCE_FILE=""
  export P1_LOG_FILE P1_EVIDENCE_FILE
else
  # 卸载日志/证据写到 /tmp（根目录会被整体删除）；用 mktemp 随机名（600），避免固定名符号链接攻击
  P1_LOG_FILE="$(mktemp /tmp/phase1-uninstall-log.XXXXXX)" || die "创建卸载日志失败" "df -h /tmp"
  P1_EVIDENCE_FILE="$(mktemp /tmp/phase1-uninstall-evidence.XXXXXX)" || die "创建卸载证据文件失败" "df -h /tmp"
  chmod 600 "$P1_LOG_FILE" "$P1_EVIDENCE_FILE" 2>/dev/null || true
  export P1_LOG_FILE P1_EVIDENCE_FILE
  printf 'time=%s host=%s root=%s action=uninstall\n' "$(date '+%F %T')" "$(hostname)" "$P1_ROOT" >> "$P1_EVIDENCE_FILE"
fi
ROLE_GUESS="unknown"
if [[ -f "$P1_COMPOSE_FILE" ]]; then ROLE_GUESS="monitor"; elif [[ -f "$P1_CA/ca.crt" && ! -f "$P1_TLS/server.crt" ]]; then ROLE_GUESS="ca"; elif [[ -d "$P1_ROOT" ]]; then ROLE_GUESS="host"; fi
P1_ROLE="$ROLE_GUESS"; export P1_ROLE
[[ "$P1_DRY_RUN" == "1" ]] || p1_lock
if [[ ! -d "$P1_ROOT" ]]; then
  die "未发现安装目录 $P1_ROOT（未安装或已卸载）" "ls -ld $P1_ROOT" "如安装在其它目录请加 --root <目录>"
fi
if [[ ! -f "$P1_MANIFEST" ]]; then
  die "缺少安装清单 $P1_MANIFEST，拒绝盲目删除" "ls -l $P1_ROOT/state" "请确认 $P1_ROOT 是阶段一新版安装根；如清单丢失，按 docs/03 手工清理并核对残留"
fi
if [[ ! -s "$P1_MANIFEST" ]]; then
  die "安装清单为空：$P1_MANIFEST，拒绝盲目删除" "ls -l $P1_ROOT/state" "清单可能被截断/损坏；按 docs/03 手工核对清理"
fi
UNINSTALL_DONE=0
TMP_MANIFEST=""; TMP_UFW=""; TMP_NAT=""; TMP_RULES_STATE=""
RULES_STATE_READ="$P1_STATE/prometheus-rules-managed.list"
cleanup_tmp() {
  if [[ ${UNINSTALL_DONE:-0} -eq 1 ]]; then
    if [[ -n "${TMP_MANIFEST:-}" ]]; then rm -f -- "$TMP_MANIFEST"; fi
    if [[ -n "${TMP_UFW:-}" ]]; then rm -f -- "$TMP_UFW"; fi
    if [[ -n "${TMP_NAT:-}" ]]; then rm -f -- "$TMP_NAT"; fi
    if [[ -n "${TMP_RULES_STATE:-}" ]]; then rm -f -- "$TMP_RULES_STATE"; fi
  else
    if [[ -n "${TMP_UFW:-}" ]]; then rm -f -- "$TMP_UFW" 2>/dev/null || true; fi
    if [[ -n "${TMP_NAT:-}" ]]; then rm -f -- "$TMP_NAT" 2>/dev/null || true; fi
    if [[ -n "${TMP_RULES_STATE:-}" ]]; then rm -f -- "$TMP_RULES_STATE" 2>/dev/null || true; fi
    if [[ -n "${TMP_MANIFEST:-}" && -f "${TMP_MANIFEST:-}" ]]; then
      printf '  [说明] 清单副本保留（便于排查/重试）：%s\n' "$TMP_MANIFEST" >&2
    fi
  fi
}
trap cleanup_tmp EXIT
if [[ "$P1_DRY_RUN" != "1" ]]; then
  # 清单复制到 /tmp，避免根目录删除后残留检查读不到
  TMP_MANIFEST="$(mktemp /tmp/phase1-manifest.XXXXXX)" || die "创建清单副本失败" "df -h /tmp"
  cp -a "$P1_MANIFEST" "$TMP_MANIFEST" || die "复制清单失败：$P1_MANIFEST" "ls -l $P1_MANIFEST; df -h /tmp"
  if [[ -f "$P1_UFW_STATE" ]]; then TMP_UFW="$(mktemp /tmp/phase1-ufw.XXXXXX)" || die "创建 ufw 副本失败" "df -h /tmp"; cp -a "$P1_UFW_STATE" "$TMP_UFW" || die "复制 ufw 记录失败"; fi
  if [[ -f "$P1_NAT_STATE" ]]; then TMP_NAT="$(mktemp /tmp/phase1-nat.XXXXXX)" || die "创建 nat 副本失败" "df -h /tmp"; cp -a "$P1_NAT_STATE" "$TMP_NAT" || die "复制 nat 记录失败"; fi
  # 受管规则状态清单也先复制到 /tmp：后续文件阶段会删除原状态文件，需保留副本识别受管/非受管规则
  if [[ -f "$RULES_STATE_READ" ]]; then
    TMP_RULES_STATE="$(mktemp /tmp/phase1-rules-state.XXXXXX)" || die "创建规则状态清单副本失败" "df -h /tmp"
    cp -a "$RULES_STATE_READ" "$TMP_RULES_STATE" || die "复制规则状态清单失败：$RULES_STATE_READ" "ls -l $RULES_STATE_READ; df -h /tmp"
    RULES_STATE_READ="$TMP_RULES_STATE"
  fi
  P1_MANIFEST="$TMP_MANIFEST"
  [[ -n "$TMP_UFW" ]] && P1_UFW_STATE="$TMP_UFW"
  [[ -n "$TMP_NAT" ]] && P1_NAT_STATE="$TMP_NAT"
fi
is_allowed_user_group() {
  local v="$1" mf su sg
  [[ "$v" == "node_exporter" ]] && return 0
  for mf in "$P1_PKG_DIR/deploy/install/exporters"/*/module.conf; do
    [[ -f "$mf" ]] || continue
    su="$(awk -F= '/^SERVICE_USER=/{gsub(/[" ]/,"",$2); print $2; exit}' "$mf" 2>/dev/null || true)"
    sg="$(awk -F= '/^SERVICE_GROUP=/{gsub(/[" ]/,"",$2); print $2; exit}' "$mf" 2>/dev/null || true)"
    [[ -n "$su" && "$v" == "$su" ]] && return 0
    [[ -n "$sg" && "$v" == "$sg" ]] && return 0
  done
  return 1
}
is_allowed_systemd_unit() {
  local u="$1" mf sn
  case "$u" in node_exporter.service|monitoring-nat-exclude.service) return 0 ;; esac
  for mf in "$P1_PKG_DIR/deploy/install/exporters"/*/module.conf; do
    [[ -f "$mf" ]] || continue
    sn="$(awk -F= '/^SERVICE_NAME=/{gsub(/[" ]/,"",$2); print $2; exit}' "$mf" 2>/dev/null || true)"
    [[ -n "$sn" && "$u" == "${sn}.service" ]] && return 0
  done
  return 1
}
# 清单完整性/边界校验：拒绝空/截断/越界路径，防篡改清单删除安装根之外文件
manifest_has_root=0
while IFS= read -r line || [[ -n "$line" ]]; do
  [[ -n "$line" ]] || continue
  IFS='|' read -r mtype mpath mextra <<< "$line"
  case "$mtype" in
    file|dir)
      [[ "$mpath" == "$P1_ROOT" || "$mpath" == "$P1_ROOT/"* ]] || die "安装清单路径越界（$mtype）：$mpath" "cat $P1_MANIFEST" "拒绝卸载；请核对清单或按 docs/03 手工清理"
      [[ "$mpath" != *".."* ]] || die "安装清单路径包含 ..（$mtype）：$mpath" "cat $P1_MANIFEST" "拒绝卸载"
      [[ "$mtype" == "dir" && "$mpath" == "$P1_ROOT" ]] && manifest_has_root=1
      ;;
    symlink)
      [[ "$mextra" == "$P1_ROOT/"* && "$mextra" != *".."* ]] || die "安装清单 symlink 目标越界：$mpath → $mextra" "cat $P1_MANIFEST" "拒绝卸载"
      ;;
    user|group)
      is_allowed_user_group "$mpath" || die "安装清单包含非本版/非本工具用户或组记录：$mpath" "cat $P1_MANIFEST" "拒绝卸载"
      ;;
    ufw|iptables|docker-image|docker-network|cron) ;;
    systemd-unit)
      is_allowed_systemd_unit "$mpath" || die "安装清单包含非本版/非本工具 systemd 单元：$mpath" "cat $P1_MANIFEST" "拒绝卸载"
      ;;
    *) die "安装清单格式非法（未知类型 $mtype）：$line" "cat $P1_MANIFEST" "拒绝卸载；如清单损坏按 docs/03 手工清理" ;;
  esac
done < "$P1_MANIFEST"
[[ $manifest_has_root -eq 1 ]] || die "安装清单缺少根目录记录（可能被截断/损坏），拒绝卸载" "head -5 $P1_MANIFEST" "如确认清单损坏，按 docs/03 手工清理并核对残留"

say "=============================================================="
say " 阶段一监控卸载（新版）  主机=$(hostname)  根=$P1_ROOT  角色≈$ROLE_GUESS"
say " 模式：$( [[ $P1_DRY_RUN -eq 1 ]] && echo '干跑（不改动）' || echo '实际执行' )"
say " 保留：data=$( [[ $KEEP_DATA -eq 1 ]] && echo 保留 || echo 删除 )  backups=$( [[ $KEEP_BACKUPS -eq 1 ]] && echo 保留 || echo 删除 )  certs=$( [[ $KEEP_CERTS -eq 1 ]] && echo 保留 || echo 删除 )"
say "=============================================================="
# CA 询问（证书机；dry-run 不询问，只打印计划）
if [[ -f "$P1_CA/ca.crt" || -f "$P1_CA/ca.key" ]]; then
  if [[ $PURGE_CA -eq 0 ]]; then
    if [[ "$P1_DRY_RUN" == "1" ]]; then
      plan "检测到 CA：$P1_CA（默认保留；加 --purge-ca 才删除）"
    elif [[ "$P1_YES" == "1" ]]; then
      info "非交互模式：默认保留 CA（$P1_CA）；如需删除请加 --purge-ca"
    else
      if confirm "检测到 CA（$P1_CA，含私钥）：是否同时删除 CA 私钥与证书？" n; then PURGE_CA=1; else info "保留 CA：$P1_CA（以后续签还要用）"; fi
    fi
  fi
fi
if [[ "$P1_DRY_RUN" != "1" && "$P1_YES" != "1" ]]; then
  confirm "确认卸载 $P1_ROOT 下的阶段一监控组件？" n || die "已取消，未做任何改动"
fi
PLAN_ONLY() { [[ "$P1_DRY_RUN" == "1" ]]; }
RM() { local p="$1"; if [[ -e "$p" || -L "$p" ]]; then if PLAN_ONLY; then plan "删除 $p"; else rm -rf -- "$p" || die "删除失败：$p" "ls -ld $p"; say "  [删除] $p"; fi; fi; }

# ---------- 1) 监控栈容器/镜像/网络 ----------
step "1/8 停止并删除监控栈容器/镜像/网络"
has_docker_entries=0
if manifest_entries docker-image | grep -q . || manifest_entries_extra docker-network | grep -q '|created$'; then has_docker_entries=1; fi
if [[ -f "$P1_COMPOSE_FILE" ]] && command -v docker >/dev/null 2>&1; then
  if PLAN_ONLY; then plan "docker compose -f $P1_COMPOSE_FILE down --remove-orphans"; else
    ( cd "$P1_COMPOSE_DIR" && docker compose -f "$P1_COMPOSE_FILE" down --remove-orphans ) || die "docker compose down 失败" "cd $P1_COMPOSE_DIR && docker compose -f $P1_COMPOSE_FILE ps" "手工处理残留容器后重试"
    ok "容器已停止并删除"
  fi
else
  if [[ $has_docker_entries -eq 1 ]]; then
    warn "存在 Docker 镜像/网络记录但未找到 docker（或缺少 compose 文件），无法清理，将在残留检查中计入"
  else
    info "未发现 compose 文件或 docker，跳过容器清理"
  fi
fi
while IFS= read -r img; do
  [[ -n "$img" ]] || continue
  if command -v docker >/dev/null 2>&1 && docker image inspect "$img" >/dev/null 2>&1; then
    if docker ps -a --format '{{.Image}}' 2>/dev/null | grep -Fxq "$img"; then
      warn "镜像仍被其它容器使用，保留：$img"
    elif PLAN_ONLY; then plan "docker rmi $img"; else docker rmi "$img" >/dev/null 2>&1 && say "  [删除] 镜像 $img" || warn "镜像删除失败（可能被引用），保留：$img"; fi
  fi
done < <(manifest_entries docker-image)
while IFS= read -r line; do
  [[ -n "$line" ]] || continue
  net="${line%%|*}"; extra="${line#*|}"; [[ "$extra" == "created" ]] || continue
  if command -v docker >/dev/null 2>&1 && docker network inspect "$net" >/dev/null 2>&1; then
    if PLAN_ONLY; then plan "docker network rm $net"; else docker network rm "$net" >/dev/null 2>&1 && say "  [删除] 网络 $net" || warn "网络删除失败（可能仍有容器使用），保留：$net"; fi
  fi
done < <(manifest_entries_extra docker-network)

# ---------- 2) systemd 单元与锚点 ----------
step "2/8 停止并删除 systemd 单元与锚点"
SYSTEMD_FAIL=0; OPENRESTY_RELOAD_FAIL=0
while IFS= read -r u; do
  [[ -n "$u" ]] || continue
  if PLAN_ONLY; then plan "systemctl disable --now $u"; continue; fi
  if command -v systemctl >/dev/null 2>&1; then
    if ! systemctl disable --now "$u" >/dev/null 2>&1; then warn "systemctl disable --now $u 失败（将在残留检查中复核）"; SYSTEMD_FAIL=1; fi
  else
    warn "未找到 systemctl，无法停用 $u"; SYSTEMD_FAIL=1
  fi
done < <(manifest_entries systemd-unit)
while IFS='|' read -r link target; do
  [[ -n "${link:-}" ]] || continue
  case "$link" in
    /etc/systemd/system/*)
      is_allowed_systemd_unit "$(basename "$link")" || { warn "跳过不在受控单元集合的 systemd 符号链接记录：$link"; continue; }
      ;;
    /etc/cron.d/monitoring-*|*/conf.d/monitoring-9443.conf|*/conf.d/monitoring-s3-ui-9091.conf) ;;
    *) warn "跳过不在受控锚点目录的符号链接记录：$link"; continue ;;
  esac
  if [[ -L "$link" ]]; then RM "$link"; fi
done < <(manifest_entries_extra symlink)
if [[ "$P1_DRY_RUN" != "1" ]] && command -v systemctl >/dev/null 2>&1; then
  systemctl daemon-reload >/dev/null 2>&1 || { warn "systemctl daemon-reload 失败"; SYSTEMD_FAIL=1; }
fi
if command -v openresty >/dev/null 2>&1; then
  if PLAN_ONLY; then plan "openresty -t && reload（移除监控配置后）"; else
    if openresty -t >/dev/null 2>&1; then
      if reload_openresty; then ok "OpenResty 已 reload（监控入口配置已移除）"; else warn "OpenResty reload 失败：请手工 systemctl reload openresty 或 openresty -s reload"; OPENRESTY_RELOAD_FAIL=1; fi
    else
      warn "openresty -t 未通过（可能原系统其它配置问题）：请手工检查后 reload"; OPENRESTY_RELOAD_FAIL=1
    fi
  fi
fi

# ---------- 3) 用户/组（仅删除 manifest 记录的） ----------
step "3/8 删除 manifest 记录的系统用户/组"
while IFS= read -r u; do
  [[ -n "$u" ]] || continue
  if id "$u" >/dev/null 2>&1; then
    if PLAN_ONLY; then plan "userdel $u"; else userdel "$u" >/dev/null 2>&1 && say "  [删除] 用户 $u" || warn "userdel $u 失败（可能有进程在用），保留"; fi
  fi
done < <(manifest_entries user)
while IFS= read -r g; do
  [[ -n "$g" ]] || continue
  if getent group "$g" >/dev/null 2>&1; then
    if PLAN_ONLY; then plan "groupdel $g"; else groupdel "$g" >/dev/null 2>&1 && say "  [删除] 组 $g" || warn "groupdel $g 失败，保留"; fi
  fi
done < <(manifest_entries group)

# ---------- 4) ufw 规则（逐行读取，避免空格分词） ----------
step "4/8 删除阶段一记录的 ufw 规则"
ufw_rules=()
while IFS= read -r r; do [[ -n "$r" ]] && ufw_rules+=("$r"); done < <(manifest_entries ufw)
if [[ -n "${TMP_UFW:-}" ]]; then while IFS= read -r r || [[ -n "$r" ]]; do [[ -n "$r" && "$r" != \#* ]] && ufw_rules+=("$r"); done < "$TMP_UFW"; fi
UFW_SKIPPED=0
if [[ ${#ufw_rules[@]} -gt 0 ]]; then
  if ! command -v ufw >/dev/null 2>&1; then
    die "存在 ufw 规则记录但未安装 ufw，无法删除" "cat $P1_UFW_STATE" "恢复 ufw 命令后重试，或确认后手工删除规则"
  fi
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    if [[ ! "$line" =~ ^allow\ from\ [^[:space:]]+\ to\ any\ port\ [0-9]{1,5}\ proto\ tcp$ ]]; then
      warn "跳过不符合阶段一格式的 ufw 记录：$line"; UFW_SKIPPED=$((UFW_SKIPPED+1)); continue
    fi
    read -r -a uarr <<< "$line"
    if PLAN_ONLY; then plan "ufw --force delete $line"; else
      set +e; out="$(ufw --force delete "${uarr[@]}" 2>&1)"; rc=$?; set -e
      if grep -qiE 'Could not delete|not found|non-existent' <<< "$out"; then say "  [跳过] 规则已不存在：$line"
      elif [[ $rc -ne 0 ]] || grep -qiE 'ERROR|Invalid|Bad' <<< "$out"; then die "删除 ufw 规则失败：$line；输出：$out" "ufw status numbered" "手工删除后重试"
      else say "  [删除] ufw 规则：$line"; fi
    fi
  done < <(printf '%s\n' "${ufw_rules[@]}" | sort -u)
else
  info "无 ufw 规则记录"
fi

# ---------- 5) iptables nat 规则 ----------
step "5/8 删除阶段一添加的 nat POSTROUTING 排除规则"
nat_specs=()
while IFS= read -r r; do [[ -n "$r" ]] && nat_specs+=("$r"); done < <(manifest_entries iptables)
if [[ -n "${TMP_NAT:-}" ]]; then
  while IFS= read -r r || [[ -n "$r" ]]; do
    [[ -n "$r" && "$r" != \#* ]] || continue
    if [[ "$r" =~ ^nat\ POSTROUTING\ -s\ ([^[:space:]]+)\ -d\ ([^[:space:]]+)\ -j\ ACCEPT$ ]]; then
      nat_specs+=("$r")
    elif [[ "$r" =~ ^([0-9.]+/[0-9]{1,2})$ ]]; then
      nat_specs+=("nat POSTROUTING -s ${BASH_REMATCH[1]} -d ${BASH_REMATCH[1]} -j ACCEPT")
    else
      warn "跳过不符合阶段一格式的 nat 记录：$r"
    fi
  done < "$TMP_NAT"
fi
NAT_UNVERIFIED=0
if [[ ${#nat_specs[@]} -gt 0 ]]; then
  if ! command -v iptables >/dev/null 2>&1; then
    warn "存在 nat 规则记录但未找到 iptables，无法删除；将计入残留"
    NAT_UNVERIFIED=1
  else
    while IFS= read -r spec; do
      [[ -n "$spec" ]] || continue
      if [[ ! "$spec" =~ ^nat\ POSTROUTING\ -s\ ([^[:space:]]+)\ -d\ ([^[:space:]]+)\ -j\ ACCEPT$ ]]; then
        warn "跳过不符合阶段一格式的 nat 记录：$spec"; continue
      fi
      s="${BASH_REMATCH[1]}"; d="${BASH_REMATCH[2]}"
      if PLAN_ONLY; then plan "iptables -w -t nat -D POSTROUTING -s $s -d $d -j ACCEPT（循环删除）"; else
        removed=0
        while true; do
          out="$(iptables -w -t nat -D POSTROUTING -s "$s" -d "$d" -j ACCEPT 2>&1)" && { removed=$((removed+1)); continue; }
          if grep -qiE 'Bad rule|does a matching rule exist' <<< "$out"; then break; fi
          die "删除 nat 规则失败：-s $s -d $d -j ACCEPT；输出：${out:-无}" "iptables -t nat -S POSTROUTING" "人工检查后删除"
        done
        if [[ $removed -gt 0 ]]; then say "  [删除] nat 规则 ${removed} 条：-s $s -d $d -j ACCEPT"; else say "  [跳过] nat 规则已不存在：-s $s -d $d -j ACCEPT"; fi
      fi
    done < <(printf '%s\n' "${nat_specs[@]}" | sort -u)
  fi
else
  info "无 nat 规则记录"
fi

# ---------- 6) 清单文件/目录（保护非受管规则文件及父目录） ----------
# 识别非受管规则文件：状态清单中记录的为受管；其余 rules/*.yml 为人工非受管，绝不删除
managed_rule_names=""
if [[ -f "$RULES_STATE_READ" ]]; then
  managed_rule_names="$(awk -F'\t' '!/^#/ && $1 != "" {print $1}' "$RULES_STATE_READ" 2>/dev/null || true)"
fi
PRESERVED_RULE_FILES=()
PRESERVED_RULE_HASHES=()
if [[ -d "$P1_PROM_DIR/rules" ]]; then
  while IFS= read -r rf; do
    [[ -n "$rf" ]] || continue
    bn="$(basename "$rf")"
    if [[ -z "$managed_rule_names" ]] || ! grep -qxF -- "$bn" <<< "$managed_rule_names"; then
      PRESERVED_RULE_FILES+=("$rf")
      PRESERVED_RULE_HASHES+=("$(sha256sum "$rf" 2>/dev/null | awk '{print $1}' || true)")
    fi
  done < <(find "$P1_PROM_DIR/rules" -maxdepth 1 -type f -name '*.yml' -print | sort)
fi
is_preserved_path() {
  local p="$1" rf
  [[ ${#PRESERVED_RULE_FILES[@]} -gt 0 ]] || return 1
  for rf in "${PRESERVED_RULE_FILES[@]}"; do
    if [[ "$p" == "$rf" || "$rf" == "$p"/* ]]; then return 0; fi
  done
  return 1
}
step "6/8 按清单删除 $P1_ROOT 下的文件与目录"
if [[ ${#PRESERVED_RULE_FILES[@]} -gt 0 ]]; then
  say "  [人工保留] 检测到非受管规则文件（不会删除）："
  for rf in "${PRESERVED_RULE_FILES[@]}"; do say "    - $rf"; done
fi
while IFS= read -r f; do
  [[ -n "$f" ]] || continue
  case "$f" in
    "$P1_ROOT/tls"|"$P1_ROOT/tls"/*) [[ $KEEP_CERTS -eq 1 ]] && continue ;;
    "$P1_ROOT/backups"|"$P1_ROOT/backups"/*) [[ $KEEP_BACKUPS -eq 1 ]] && continue ;;
    "$P1_ROOT/data"|"$P1_ROOT/data"/*) [[ $KEEP_DATA -eq 1 ]] && continue ;;
    "$P1_ROOT/ca"|"$P1_ROOT/ca"/*) [[ $PURGE_CA -eq 1 ]] || continue ;;
  esac
  if is_preserved_path "$f"; then say "  [保留] 非受管规则文件：$f"; continue; fi
  [[ -e "$f" || -L "$f" ]] && RM "$f"
done < <(manifest_entries file | sort -r)
# 按清单删除目录（$P1_ROOT 本身与 state 最后处理，避免清单先丢失导致失败后无法重试）
while IFS= read -r d; do
  [[ -n "$d" && "$d" != "$P1_ROOT" && "$d" != "$P1_ROOT/state" ]] || continue
  case "$d" in
    "$P1_ROOT/tls"|"$P1_ROOT/tls"/*) [[ $KEEP_CERTS -eq 1 ]] && continue ;;
    "$P1_ROOT/backups"|"$P1_ROOT/backups"/*) [[ $KEEP_BACKUPS -eq 1 ]] && continue ;;
    "$P1_ROOT/data"|"$P1_ROOT/data"/*) [[ $KEEP_DATA -eq 1 ]] && continue ;;
    "$P1_ROOT/ca"|"$P1_ROOT/ca"/*) [[ $PURGE_CA -eq 1 ]] || continue ;;
  esac
  if is_preserved_path "$d"; then
    if PLAN_ONLY; then
      plan "保留目录（含非受管规则文件，不递归删除）：$d"
    else
      say "  [保留] 目录含非受管规则文件，不递归删除：$d"
      rmdir "$d" 2>/dev/null || true
    fi
    continue
  fi
  [[ -e "$d" || -L "$d" ]] && RM "$d"
done < <(manifest_entries dir | sort -r)
if [[ -d "$P1_ROOT/state" ]]; then RM "$P1_ROOT/state"; fi
if [[ "$P1_DRY_RUN" != "1" ]]; then rmdir "$P1_ROOT" 2>/dev/null || true; fi
UNINSTALL_DONE=1

# ---------- 7) /tmp 临时文件 ----------
step "7/8 清理 /tmp 临时文件"
shopt -s nullglob
for p in /root/phase1-certs-*.tar.gz /tmp/phase1-certs-*.tar.gz /tmp/phase1-certs-extract.* /tmp/phase1-ne-dl.* /tmp/phase1-render.* /tmp/phase1-gw.* /tmp/phase1-ui.* /tmp/phase1-dk.* /tmp/phase1-issue.* /tmp/phase1-exporter-* /tmp/phase1-mwadd.* /tmp/phase1-jvmadd.* /tmp/phase1-merge.* /tmp/phase1-view.* /tmp/phase1-view-apply.*; do
  [[ "$p" == "$P1_PKG_DIR" ]] && continue
  RM "$p"
done
shopt -u nullglob

# ---------- 8) 残留检查（基于 /tmp 清单副本，根目录删除后仍可检查） ----------
step "8/8 残留检查"
residual=0; warn_legacy=0; kept_note=0
is_kept_dir_path() {
  local p="$1"
  case "$p" in
    "$P1_ROOT/tls"|"$P1_ROOT/tls"/*) [[ $KEEP_CERTS -eq 1 ]] && return 0 ;;
    "$P1_ROOT/backups"|"$P1_ROOT/backups"/*) [[ $KEEP_BACKUPS -eq 1 ]] && return 0 ;;
    "$P1_ROOT/data"|"$P1_ROOT/data"/*) [[ $KEEP_DATA -eq 1 ]] && return 0 ;;
    "$P1_ROOT/ca"|"$P1_ROOT/ca"/*) [[ $PURGE_CA -eq 0 ]] && return 0 ;;
  esac
  return 1
}
if [[ "$P1_DRY_RUN" != "1" ]]; then
  # 根目录：逐项允许“--keep-* 目录”或“非受管规则文件及其祖先目录”；其它任何残留都报告
  if [[ -e "$P1_ROOT" ]]; then
    while IFS= read -r e; do
      [[ -n "$e" ]] || continue
      if is_kept_dir_path "$e"; then kept_note=1; continue; fi
      if is_preserved_path "$e"; then continue; fi
      printf '  [残留] 未预期文件/目录仍存在：%s\n' "$e"; residual=$((residual+1))
    done < <(find "$P1_ROOT" -mindepth 1 2>/dev/null)
    if [[ $kept_note -eq 0 && ${#PRESERVED_RULE_FILES[@]} -eq 0 ]]; then
      printf '  [残留] 安装根目录仍存在（且无保留项）：%s\n' "$P1_ROOT"; residual=$((residual+1))
    fi
  fi
  # 人工保留的非受管规则文件必须仍存在且哈希未变
  if [[ ${#PRESERVED_RULE_FILES[@]} -gt 0 ]]; then
    for _i in "${!PRESERVED_RULE_FILES[@]}"; do
      _pf="${PRESERVED_RULE_FILES[$_i]}"
      _ph="${PRESERVED_RULE_HASHES[$_i]:-}"
      _now="$(sha256sum "$_pf" 2>/dev/null | awk '{print $1}' || true)"
      if [[ ! -f "$_pf" ]]; then
        printf '  [残留] 人工保留的非受管规则文件丢失：%s\n' "$_pf"; residual=$((residual+1))
      elif [[ -n "$_ph" && "$_now" != "$_ph" ]]; then
        printf '  [残留] 人工保留的非受管规则文件内容变化：%s\n' "$_pf"; residual=$((residual+1))
      fi
    done
  fi
  # 符号链接
  while IFS='|' read -r link target; do
    [[ -n "${link:-}" ]] || continue
    if [[ -e "$link" || -L "$link" ]]; then printf '  [残留] 符号链接：%s\n' "$link"; residual=$((residual+1)); fi
  done < <(manifest_entries_extra symlink)
  # 用户/组
  while IFS= read -r _u; do
    [[ -n "$_u" ]] || continue
    if id "$_u" >/dev/null 2>&1; then printf '  [残留] 用户 %s\n' "$_u"; residual=$((residual+1)); fi
  done < <(manifest_entries user)
  while IFS= read -r _g; do
    [[ -n "$_g" ]] || continue
    if getent group "$_g" >/dev/null 2>&1; then printf '  [残留] 组 %s\n' "$_g"; residual=$((residual+1)); fi
  done < <(manifest_entries group)
  # ufw 规则
  if [[ ${#ufw_rules[@]} -gt 0 ]]; then
    if ! command -v ufw >/dev/null 2>&1; then
      printf '  [残留] 存在 ufw 规则记录但未找到 ufw，无法验证\n'; residual=$((residual+1))
    elif ! ufw_out="$(ufw show added 2>&1)"; then
      printf '  [残留] ufw 规则无法验证（ufw 执行失败）：%s\n' "$(tr '\n' ' ' <<< "$ufw_out" | cut -c1-160)"; residual=$((residual+1))
    else
      while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        if grep -qF -- "ufw $line" <<< "$ufw_out"; then printf '  [残留] ufw 规则：%s\n' "$line"; residual=$((residual+1)); fi
      done < <(printf '%s\n' "${ufw_rules[@]}" | sort -u)
    fi
  fi
  # nat 规则
  if [[ ${#nat_specs[@]} -gt 0 ]]; then
    if [[ $NAT_UNVERIFIED -eq 1 ]] || ! command -v iptables >/dev/null 2>&1; then
      printf '  [残留] 存在 nat 规则记录但缺少 iptables，无法验证/删除\n'; residual=$((residual+1))
    elif ! nat_out="$(iptables -w -t nat -S POSTROUTING 2>&1)"; then
      printf '  [残留] nat 规则无法验证（iptables 执行失败）：%s\n' "$(tr '\n' ' ' <<< "$nat_out" | cut -c1-160)"; residual=$((residual+1))
    else
      while IFS= read -r spec; do
        [[ "$spec" =~ ^nat\ POSTROUTING\ -s\ ([^[:space:]]+)\ -d\ ([^[:space:]]+)\ -j\ ACCEPT$ ]] || continue
        s="${BASH_REMATCH[1]}"; d="${BASH_REMATCH[2]}"
        if grep -qF -- "-s $s -d $d -j ACCEPT" <<< "$nat_out"; then printf '  [残留] nat 规则：-s %s -d %s -j ACCEPT\n' "$s" "$d"; residual=$((residual+1)); fi
      done < <(printf '%s\n' "${nat_specs[@]}" | sort -u)
    fi
  fi
  # Docker 镜像/网络
  if [[ $has_docker_entries -eq 1 ]]; then
    if ! command -v docker >/dev/null 2>&1; then
      printf '  [残留] 存在 Docker 镜像/网络记录但未找到 docker，无法验证/清理\n'; residual=$((residual+1))
    elif ! docker info >/dev/null 2>&1; then
      printf '  [残留] Docker daemon 不可用，无法验证镜像/网络残留\n'; residual=$((residual+1))
    else
      while IFS= read -r img; do
        [[ -n "$img" ]] || continue
        if docker image inspect "$img" >/dev/null 2>&1; then printf '  [残留] 镜像仍存在：%s（可能被其它容器使用）\n' "$img"; residual=$((residual+1)); fi
      done < <(manifest_entries docker-image)
      while IFS= read -r line; do
        net="${line%%|*}"; extra="${line#*|}"; [[ "$extra" == "created" ]] || continue
        if docker network inspect "$net" >/dev/null 2>&1; then printf '  [残留] Docker 网络仍存在：%s\n' "$net"; residual=$((residual+1)); fi
      done < <(manifest_entries_extra docker-network)
    fi
  fi
  # systemd 单元链接/服务
  while IFS= read -r u; do
    [[ -n "$u" ]] || continue
    if [[ -e "$P1_SYSTEMD_UNIT_DIR/$u" || -L "$P1_SYSTEMD_UNIT_DIR/$u" ]]; then printf '  [残留] systemd 单元：%s\n' "$P1_SYSTEMD_UNIT_DIR/$u"; residual=$((residual+1)); fi
    if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet "$u" 2>/dev/null; then printf '  [残留] systemd 服务仍在运行：%s\n' "$u"; residual=$((residual+1)); fi
  done < <(manifest_entries systemd-unit)
  if [[ ${SYSTEMD_FAIL:-0} -ne 0 ]]; then printf '  [残留] systemd 停用/重载过程中有失败项（见上面 [注意]）\n'; residual=$((residual+1)); fi
  if [[ ${OPENRESTY_RELOAD_FAIL:-0} -ne 0 ]]; then printf '  [残留] OpenResty 未成功 reload（旧配置可能仍在内存中）\n'; residual=$((residual+1)); fi
  # 旧版/非本版路径只提示，不自动删
  for old in /etc/monitoring-tls /etc/monitoring-openresty /etc/monitoring-phase1 /var/lib/node_exporter /var/log/openresty /var/backups/monitoring-phase1 /usr/local/bin/node_exporter /usr/local/sbin/probe-monitoring.sh /etc/monitoring-probe; do
    [[ -e "$old" ]] && { printf '  [提示] 检测到非本版/旧版残留（未自动删）：%s\n' "$old"; warn_legacy=$((warn_legacy+1)); }
  done
fi
say ""
say "=============================================================="
if [[ "$P1_DRY_RUN" == "1" ]]; then
  say " DRY-RUN 完成：未修改任何文件/容器/规则"
  [[ ${#PRESERVED_RULE_FILES[@]} -gt 0 ]] && say " 计划人工保留非受管规则文件 ${#PRESERVED_RULE_FILES[@]} 个（不删除）"
else
  if [[ ${#PRESERVED_RULE_FILES[@]} -gt 0 ]]; then
    say " 卸载完成：受管残留 $residual 项；人工保留非受管规则文件 ${#PRESERVED_RULE_FILES[@]} 个（未删除，需人工处置）$( [[ $warn_legacy -gt 0 ]] && echo "；旧版/非本版提示 $warn_legacy 项" )"
    say " 人工保留的非受管规则文件（未删除，请人工处置）："
    for rf in "${PRESERVED_RULE_FILES[@]}"; do say "  - $rf"; done
  else
    say " 卸载完成：本版残留 $residual 项$( [[ $warn_legacy -gt 0 ]] && echo "；旧版/非本版提示 $warn_legacy 项" )"
  fi
  [[ $KEEP_DATA -eq 1 ]] && say " 已保留数据：$P1_ROOT/data"
  [[ $KEEP_BACKUPS -eq 1 ]] && say " 已保留备份：$P1_ROOT/backups"
  [[ $KEEP_CERTS -eq 1 ]] && say " 已保留证书：$P1_ROOT/tls"
  [[ $PURGE_CA -eq 0 && -d "$P1_CA" ]] && say " 已保留 CA：$P1_CA"
  say " 日志/证据（/tmp，卸载后保留）：$P1_LOG_FILE ; $P1_EVIDENCE_FILE"
fi
say "=============================================================="
if [[ $residual -eq 0 ]]; then
  if [[ ${#PRESERVED_RULE_FILES[@]} -gt 0 ]]; then
    audit_log "uninstall" "ok-preserved-rules=${#PRESERVED_RULE_FILES[@]}"
  else
    audit_log "uninstall" "ok"
  fi
else
  audit_log "uninstall" "residual=$residual"
  exit 1
fi

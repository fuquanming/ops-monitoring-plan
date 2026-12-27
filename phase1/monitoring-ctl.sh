#!/usr/bin/env bash
# =============================================================================
# 阶段一监控（新版）· 日常一键操作（只在安装包里运行；服务器上不保留本脚本）
# 用法：
#   sudo bash monitoring-ctl.sh verify                 # 一键体检
#   sudo bash monitoring-ctl.sh status                 # 状态摘要
#   sudo bash monitoring-ctl.sh apply [--host <名>]    # 渲染并生效（改 inventory 后执行）
#   sudo bash monitoring-ctl.sh render [--host <名>]   # 只预览（dry-run）
#   sudo bash monitoring-ctl.sh host-add               # 交互添加主机
#   sudo bash monitoring-ctl.sh host-offline [主机名]  # 下线主机（仅监控主机可执行；从列表选择/联动禁用清单）
#   sudo bash monitoring-ctl.sh item-offline [类型] [名称] # 下线单个 JVM/中间件/探测项（仅监控主机可执行）
#   sudo bash monitoring-ctl.sh local-status           # 本机只读状态：是否启用/是否正在被抓取
#   sudo bash monitoring-ctl.sh host-ip-set <名> <新IP># 修改主机 IP（同步 hosts.tsv 与旧 prod.env 的 SERVER*_IP）
#   sudo bash monitoring-ctl.sh inventory-export <类型> <名称>  # 导出单行 patch（手动传输；不联网）
#   sudo bash monitoring-ctl.sh inventory-merge <类型> <patch文件> [--replace] # 监控主机按主键合并单行
#   sudo bash monitoring-ctl.sh inventory-export-view <主机名> [--out 文件] # 监控主机导出某主机视图
#   sudo bash monitoring-ctl.sh inventory-apply-view <view文件> # 目标主机应用本机视图（监控主机禁用）
#   sudo bash monitoring-ctl.sh inventory-push ...      # 已禁用（禁止主机间 SSH/SCP 与整文件覆盖）
#   sudo bash monitoring-ctl.sh refresh                # 按当前配置重渲染本机网关/路由/9091/探活/ufw
#   sudo bash monitoring-ctl.sh jvm-add                # 交互添加 JVM 应用
#   sudo bash monitoring-ctl.sh middleware-add         # 交互添加中间件
#   sudo bash monitoring-ctl.sh nat-ensure             # 修复 nat 排除规则（监控主机）
#   sudo bash monitoring-ctl.sh backup                 # 配置备份
#   sudo bash monitoring-ctl.sh clean                  # 清理安装临时文件
#   全局选项：--root <dir> --dry-run --yes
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
P1_ACTION="ctl"; P1_ROLE=""; P1_HOST_NAME=""
CMD="${1:-}"; [[ $# -gt 0 ]] && shift || true
ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --root) [[ $# -ge 2 && -n "$2" ]] || die "参数 --root 缺少取值"; P1_ROOT="$2"; shift 2 ;;
    --dry-run) P1_DRY_RUN=1; shift ;;
    --yes|-y) P1_YES=1; shift ;;
    --host) [[ $# -ge 2 && -n "$2" ]] || die "参数 --host 缺少取值"; ARGS+=(--host "$2"); shift 2 ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
[[ -n "$_root_pre" ]] && P1_ROOT="$_root_pre"
P1_ROOT="$(normalize_root "$P1_ROOT")" || die "--root 非法或危险（需绝对路径、至少两级、不能是 /、/opt、/etc、/tmp 等系统/共享目录、不能含 .. 或特殊字符/符号链接）：${P1_ROOT:-空}" "检查 --root 参数"
export P1_ROOT P1_DRY_RUN P1_YES P1_ACTION P1_ROLE P1_HOST_NAME
source "$SCRIPT_DIR/deploy/common/paths.sh"
if [[ -f "$P1_ENV_FILE" ]]; then P1_ENV_SRC="$P1_ENV_FILE"; export P1_ENV_SRC; source "$SCRIPT_DIR/deploy/common/load-config.sh"; fi
usage() { awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0"; exit 0; }
need_installed() { [[ -d "$P1_ROOT" && -f "$P1_MANIFEST" ]] || die "未发现已安装的新版阶段一（$P1_MANIFEST）" "ls -l $P1_MANIFEST" "请先上传安装包运行 sudo bash install.sh"; }
local_host_name() {
  local ips n r ip gw cn san en _
  ips="$(ip -4 -o addr show scope global 2>/dev/null | awk '{split($4,a,"/"); print a[1]}' || true)"
  if [[ -f "$P1_INV_DIR/hosts.tsv" && -n "$ips" ]]; then
    while IFS=$'\t' read -r n r ip gw cn san en _ || [[ -n "${n:-}" ]]; do
      [[ -z "${n:-}" || "$n" == \#* || "${en:-}" != "true" ]] && continue
      if grep -qxF "$ip" <<< "$ips"; then printf '%s\n' "$n"; return 0; fi
    done < "$P1_INV_DIR/hosts.tsv"
  fi
  if [[ -f "$P1_VERSION_FILE" ]]; then
    local vh
    vh="$(sed -nE 's/.*"host"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' "$P1_VERSION_FILE" | head -1)"
    if [[ -n "$vh" ]]; then printf '%s\n' "$vh"; return 0; fi
  fi
  return 1
}
monitor_host_name() { awk -F'\t' '!/^#/ && $2=="monitor" && $7=="true"{print $1; exit}' "$P1_INV_DIR/hosts.tsv"; }
init_ctx() {
  P1_ROLE="${P1_ROLE:-$( [[ -f "$P1_MANIFEST" ]] && (grep -q '^docker-image|' "$P1_MANIFEST" && echo monitor || echo host) )}"
  P1_HOST_NAME="$(local_host_name || true)"; export P1_ROLE P1_HOST_NAME
}
apply_tsv() { # apply_tsv 描述 命令...（dry-run 不执行）
  local desc="$1"; shift
  if [[ "$P1_DRY_RUN" == "1" ]]; then plan "$desc"; return 0; fi
  "$@"
}
tsv_upsert() { # tsv_upsert <file> <第一列键> <新行>：同目录临时文件 + 原子替换，保留权限并修正末尾换行
  local file="$1" key="$2" newline="$3" tmp
  [[ -f "$file" ]] || die "清单不存在：$file" "ls -l $P1_INV_DIR"
  tmp="$(mktemp "$(dirname "$file")/.tsv.XXXXXX")" || die "创建临时文件失败：$(dirname "$file")" "ls -ld $(dirname "$file")"
  chmod --reference="$file" "$tmp" 2>/dev/null || chmod 644 "$tmp"
  awk -F'\t' -v n="$key" '/^#/ || $1 != n {print $0}' "$file" > "$tmp" || { rm -f "$tmp"; die "生成新清单失败：$file" "df -h $(dirname "$file")"; }
  printf '%s\n' "$newline" >> "$tmp" || { rm -f "$tmp"; die "写入新清单失败：$file" "df -h $(dirname "$file")"; }
  mv -f "$tmp" "$file" || { rm -f "$tmp"; die "替换清单失败：$file" "ls -ld $(dirname "$file")"; }
}
sync_legacy_env_ip() { # sync_legacy_env_ip <hostname> <role> <newip>：若旧 prod.env 仍有 SERVER*_IP 行则同步，避免与 hosts.tsv 不一致
  local hn="$1" role="$2" ip="$3" uih ph tmp
  [[ -f "$P1_ENV_FILE" ]] || return 0
  grep -qE '^SERVER[123]_IP=' "$P1_ENV_FILE" || return 0
  uih="${UI_PROXY_HOST:-server1}"; ph="${PROBE_HOST:-server2}"
  backup_file "$P1_ENV_FILE" pre-ip-sync >/dev/null || die "备份 prod.env 失败" "ls -ld $P1_BACKUPS"
  tmp="$(mktemp "$P1_ENV_DIR/.prod.env.XXXXXX")" || die "创建临时 env 失败：$P1_ENV_DIR" "ls -ld $P1_ENV_DIR"
  chmod 600 "$tmp"
  awk -v hn="$hn" -v ip="$ip" -v role="$role" -v uih="$uih" -v ph="$ph" 'BEGIN{OFS="="}
    /^SERVER1_IP=/ && hn==uih {print "SERVER1_IP", ip; next}
    /^SERVER2_IP=/ && hn==ph {print "SERVER2_IP", ip; next}
    /^SERVER3_IP=/ && role=="monitor" {print "SERVER3_IP", ip; next}
    {print}
  ' "$P1_ENV_FILE" > "$tmp" || { rm -f "$tmp"; die "生成新 prod.env 失败：$P1_ENV_FILE"; }
  mv -f "$tmp" "$P1_ENV_FILE" || { rm -f "$tmp"; die "替换 prod.env 失败：$P1_ENV_FILE" "ls -ld $P1_ENV_DIR"; }
}
tsv_set_field() { # tsv_set_field <file> <键列号> <键> <目标列号> <新值> [附加匹配列号 附加匹配值]
  local file="$1" kc="$2" key="$3" col="$4" val="$5" mc="${6:-0}" mv="${7:-}" tmp
  [[ -f "$file" ]] || die "清单不存在：$file" "ls -l $P1_INV_DIR"
  tmp="$(mktemp "$(dirname "$file")/.tsv.XXXXXX")" || die "创建临时文件失败：$(dirname "$file")" "ls -ld $(dirname "$file")"
  chmod --reference="$file" "$tmp" 2>/dev/null || chmod 644 "$tmp"
  awk -F'\t' -v kc="$kc" -v n="$key" -v c="$col" -v v="$val" -v mc="$mc" -v mv="$mv" 'BEGIN{OFS="\t"}
    /^#/ {print $0; next}
    $kc != n || (mc > 0 && $mc != mv) {print $0; next}
    {$c = v; print}
  ' "$file" > "$tmp" || { rm -f "$tmp"; die "生成新清单失败：$file" "df -h $(dirname "$file")"; }
  mv -f "$tmp" "$file" || { rm -f "$tmp"; die "替换清单失败：$file" "ls -ld $(dirname "$file")"; }
}
tsv_disable_services_for_host() { # 按 host 列（第 4 列）禁用 services.tsv 中该主机的启用探测行（保留原行）
  local file="$1" host="$2" tmp
  [[ -f "$file" ]] || return 0
  tmp="$(mktemp "$(dirname "$file")/.tsv.XXXXXX")" || die "创建临时文件失败：$(dirname "$file")" "ls -ld $(dirname "$file")"
  chmod --reference="$file" "$tmp" 2>/dev/null || chmod 644 "$tmp"
  awk -F'\t' -v h="$host" 'BEGIN{OFS="\t"}
    /^#/ {print $0; next}
    $4 == h && $5 == "true" {$5 = "false"}
    {print}
  ' "$file" > "$tmp" || { rm -f "$tmp"; die "生成新清单失败：$file" "df -h $(dirname "$file")"; }
  mv -f "$tmp" "$file" || { rm -f "$tmp"; die "替换清单失败：$file" "ls -ld $(dirname "$file")"; }
}
tsv_disable_line() { # tsv_disable_line <file> <行号> <enabled列号> <期望整行内容>：按物理行号原子禁用，行内容变化则拒绝
  local file="$1" ln="$2" col="$3" expected="$4" tmp
  [[ -f "$file" ]] || die "清单不存在：$file" "ls -l $P1_INV_DIR"
  tmp="$(mktemp "$(dirname "$file")/.tsv.XXXXXX")" || die "创建临时文件失败：$(dirname "$file")" "ls -ld $(dirname "$file")"
  chmod --reference="$file" "$tmp" 2>/dev/null || chmod 644 "$tmp"
  if ! awk -F'\t' -v ln="$ln" -v c="$col" -v want="$expected" 'BEGIN{OFS="\t"}
    NR == ln {
      if ($0 != want) { print "清单第 " ln " 行内容已变化，拒绝修改" > "/dev/stderr"; exit 2 }
      $c = "false"
    }
    {print}
  ' "$file" > "$tmp"; then
    rm -f "$tmp"
    die "禁用第 $ln 行失败：行内容在选择后发生变化（未修改任何文件）" "$file"
  fi
  mv -f "$tmp" "$file" || { rm -f "$tmp"; die "替换清单失败：$file" "ls -ld $(dirname "$file")"; }
}

case "$CMD" in
  ""|-h|--help|help) usage ;;
  verify)
    need_installed; P1_ACTION="verify"; export P1_ACTION
    if [[ "$P1_DRY_RUN" != "1" ]]; then p1_init_files; export P1_LOG_FILE P1_EVIDENCE_FILE; fi
    bash "$SCRIPT_DIR/deploy/ops/verify.sh" --root "$P1_ROOT" || exit 1
    ;;
  status)
    need_installed; init_ctx
    lh="$(local_host_name || true)"; mh="$(monitor_host_name || true)"
    say "根目录：$P1_ROOT    本机主机名（hosts.tsv）：${lh:-未知}    监控主机：${mh:-未知}"
    say "监听端口："; ss -lntp 2>/dev/null | grep -E ":(${MONITOR_HTTPS_PORT:-9443}|${MONITOR_UI_PORT:-9091}|${NODE_EXPORTER_PORT:-9100})\b" | sed 's/^/  /' || true
    if command -v docker >/dev/null 2>&1 && [[ -f "$P1_COMPOSE_FILE" ]]; then
      say "监控容器："; ( cd "$P1_COMPOSE_DIR" && docker compose -f "$P1_COMPOSE_FILE" ps --format '  {{.Name}}  {{.State}}' 2>/dev/null || true )
      say "抓取目标状态（up 值）："
      out="$(curl --noproxy '*' -sG -m 5 http://127.0.0.1:9090/api/v1/query --data-urlencode 'query=up' 2>/dev/null || true)"
      if [[ -n "$out" ]]; then
        printf '%s\n' "$out" | sed 's/},{/}\n{/g' | while IFS= read -r obj; do
          job="$(sed -n 's/.*"job":"\([^"]*\)".*/\1/p' <<< "$obj")"
          host="$(sed -n 's/.*"host":"\([^"]*\)".*/\1/p' <<< "$obj")"
          inst="$(sed -n 's/.*"instance":"\([^"]*\)".*/\1/p' <<< "$obj")"
          val="$(sed -n 's/.*"value":\[[^,]*,"\([^"]*\)".*/\1/p' <<< "$obj")"
          [[ -n "$val" ]] || continue
          printf '  %-16s %s => %s\n' "${job:-?}" "${host:-$inst}" "$val"
        done
      fi
    fi
    command -v iptables >/dev/null 2>&1 && say "nat POSTROUTING 首条：$(iptables -w -t nat -S POSTROUTING 2>/dev/null | awk '!/^-P /{print; exit}')"
    say "最近审计："; tail -n 5 "$P1_AUDIT_LOG" 2>/dev/null | sed 's/^/  /' || tail -n 5 /run/phase1/audit.log 2>/dev/null | sed 's/^/  /' || true
    ;;
  local-status)
    need_installed; init_ctx
    lh="$(local_host_name || true)"; mh="$(monitor_host_name || true)"
    say "本机主机名（hosts.tsv）：${lh:-未知}    角色：${P1_ROLE:-未知}    监控主机：${mh:-未知}"
    if [[ -n "$lh" ]]; then
      row="$(awk -F'\t' -v n="$lh" '!/^#/ && $1==n{print; exit}' "$P1_INV_DIR/hosts.tsv")"
      if [[ -n "$row" ]]; then
        IFS=$'\t' read -r _n _r _ip _gw _cn _san _en _ <<< "$row"
        say "本地 inventory 状态：enabled=$_en（本机副本；监控主机最新状态以监控主机 inventory 为准）"
        jc="$(awk -F'\t' -v h="$lh" '!/^#/ && $2==h && $6=="true"{c++} END{print c+0}' "$P1_INV_DIR/jvm.tsv" 2>/dev/null || echo 0)"
        mc="$(awk -F'\t' -v h="$lh" '!/^#/ && $2==h && $7=="true"{c++} END{print c+0}' "$P1_INV_DIR/middleware.tsv" 2>/dev/null || echo 0)"
        sc="$(awk -F'\t' -v h="$lh" '!/^#/ && $4==h && $5=="true"{c++} END{print c+0}' "$P1_INV_DIR/services.tsv" 2>/dev/null || echo 0)"
        say "本地清单中关联启用项：jvm=$jc middleware=$mc services=$sc"
      else
        say "本地 inventory 状态：本机 $lh 不在 hosts.tsv 中"
      fi
    fi
    if command -v systemctl >/dev/null 2>&1; then
      svc_state="$(systemctl is-active node_exporter 2>/dev/null || true)"
      say "node_exporter 服务：${svc_state:-unknown}"
    else
      say "node_exporter 服务：unknown（未找到 systemctl）"
    fi
    code="$(curl --noproxy '*' -s -m 3 -o /dev/null -w '%{http_code}' "http://127.0.0.1:${NODE_EXPORTER_PORT:-9100}/metrics" 2>/dev/null || true)"
    say "node_exporter 9100 自测：${code:-000}"
    if ss -lntp 2>/dev/null | grep -q ":${MONITOR_HTTPS_PORT:-9443}\b"; then say "9443 网关监听：是"; else say "9443 网关监听：否"; fi
    alog="$P1_LOGS/openresty/monitoring-9443-access.log"
    if [[ -f "$alog" ]]; then
      last_line="$(grep -E '"GET /metrics/node HTTP/[0-9.]+" 200 ' "$alog" 2>/dev/null | tail -1 || true)"
      if [[ -n "$last_line" ]]; then
        ts_str="$(sed -nE 's/^[^[]*\[([^]]+)\].*/\1/p' <<< "$last_line")"
        ts_epoch=""
        if [[ -n "$ts_str" ]]; then
          ts_norm="$(sed -E 's|^([0-9]{2})/([A-Za-z]{3})/([0-9]{4}):|\1 \2 \3 |' <<< "$ts_str")"
          ts_epoch="$(LC_ALL=C date -d "$ts_norm" +%s 2>/dev/null || LC_ALL=C date -d "$ts_str" +%s 2>/dev/null || true)"
        fi
        if [[ -n "$ts_epoch" ]]; then
          age=$(( $(date +%s) - ts_epoch ))
          if [[ "$age" -lt 0 ]]; then
            say "最近一次 /metrics/node 抓取记录时间：$ts_str（时间晚于当前系统时间，请检查时钟）"
            say "结论：无法判断当前是否被监控（时间异常）"
          else
            say "最近一次 /metrics/node 抓取：$ts_str（约 ${age} 秒前）"
            if [[ "$age" -le 90 ]]; then say "结论：最近 90 秒有 Prometheus 抓取（当前处于被监控状态）"; else say "结论：最近 90 秒无 /metrics/node 抓取（当前未被监控，或监控主机不可达）"; fi
          fi
        else
          say "最近一次 /metrics/node 抓取记录：$last_line"
        fi
      else
        say "尚未发现 /metrics/node 抓取记录（可能尚未被监控或访问日志已轮转）"
      fi
    else
      say "未发现 9443 访问日志：$alog（可能未安装网关或日志路径不同）"
    fi
    ;;
  render)
    need_installed
    bash "$SCRIPT_DIR/deploy/render/render-config.sh" --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR" "${ARGS[@]}" \
      || die "render 失败（见上面报错）" "查看上面报错" "按报错修改 inventory 后重跑"
    ;;
  apply)
    need_installed; P1_ACTION="apply"; export P1_ACTION
    lh="$(local_host_name || true)"; mh="$(monitor_host_name || true)"
    req_host=""; apply_args=("${ARGS[@]}")
    for ((i=0;i<${#ARGS[@]};i++)); do
      if [[ "${ARGS[$i]}" == "--host" ]]; then req_host="${ARGS[$((i+1))]:-}"; fi
    done
    if [[ -z "$req_host" ]]; then
      if [[ -z "$lh" ]]; then
        die "无法识别本机在 hosts.tsv 中的主机名（本机 IP 未匹配且 version.json 无 host 记录）" "ip -4 -o addr show; cat $P1_INV_DIR/hosts.tsv; cat $P1_VERSION_FILE" "请显式指定 --host <本机主机名>（需与 hosts.tsv 一致）"
      elif [[ "$lh" == "$mh" ]]; then
        : # 监控主机：渲染监控主机路由 + Prometheus 配置/targets
      else
        say "  [说明] 本机 $lh 不是监控主机（monitor=$mh）：只渲染本机路由（自动加 --host $lh）"
        apply_args+=(--host "$lh")
      fi
    else
      if [[ -z "$lh" ]]; then
        die "无法识别本机主机名，拒绝执行 apply --host $req_host" "ip -4 -o addr show; cat $P1_INV_DIR/hosts.tsv" "确认本机 IP 与 hosts.tsv 一致后重试"
      fi
      if [[ "$req_host" != "$lh" ]]; then
        die "--host $req_host 与本机识别主机 $lh 不一致：只能在目标主机执行本机路由渲染" "ip -4 -o addr show; cat $P1_INV_DIR/hosts.tsv" "到 $req_host 上执行 apply --host $req_host；监控主机执行无 --host 的 apply 更新 targets"
      fi
    fi
    rc_args=(--root "$P1_ROOT" --inventory-dir "$P1_INV_DIR")
    if [[ "$P1_DRY_RUN" == "1" ]]; then
      say "  [DRY-RUN] 只预览（不写入/不重启/reload）："
      bash "$SCRIPT_DIR/deploy/render/render-config.sh" --dry-run "${rc_args[@]}" "${apply_args[@]}" || die "render 预览失败" "查看上面报错"
      exit 0
    fi
    p1_init_files; p1_lock; export P1_LOG_FILE P1_EVIDENCE_FILE
    bash "$SCRIPT_DIR/deploy/render/render-config.sh" --apply "${rc_args[@]}" "${apply_args[@]}" \
      || die "apply 失败（见上面报错；失败已自动回滚）" "查看 $P1_EVIDENCE_FILE" "按报错修改 inventory 后重跑 apply"
    ;;
  host-add)
    need_installed
    step "添加/修改监控主机（写入 $P1_INV_DIR/hosts.tsv）"
    read -r -p "  主机名（英文数字下划线短横线，如 server4）: " name; [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] || die "主机名非法：$name"
    read -r -p "  角色 host|monitor（只能有一个 monitor；新增被监控机填 host）: " role
    [[ "$role" == "host" || "$role" == "monitor" ]] || die "角色只能是 host 或 monitor"
    if [[ "$role" == "monitor" ]] && awk -F'\t' -v n="$name" '!/^#/ && $2=="monitor" && $7=="true" && $1!=n{f=1} END{exit !f}' "$P1_INV_DIR/hosts.tsv"; then
      die "已存在启用的 monitor 主机（$(monitor_host_name)），不能新增第二个" "$P1_INV_DIR/hosts.tsv"
    fi
    read -r -p "  主机 IP（如 192.168.1.4）: " ip; validate_ipv4 "$ip" || die "IP 非法：$ip"
    read -r -p "  9443 网关端口 [9443]: " gw; gw="${gw:-9443}"; validate_port "$gw" || die "端口非法：$gw"
    read -r -p "  证书 CN [$name]: " cn; cn="${cn:-$name}"; [[ "$cn" =~ ^[A-Za-z0-9_-]+$ ]] || die "CN 非法：$cn"
    if [[ "$role" == "monitor" ]]; then
      [[ -n "${DOCKER_GW_IP:-}" ]] || die "未读取到 DOCKER_GW_IP，无法设置 monitor 的 SAN 默认值" "cat $P1_ENV_FILE"
      san_default="$DOCKER_GW_IP"
    else
      san_default="$ip"
    fi
    read -r -p "  证书 SAN IP [$san_default]: " san; san="${san:-$san_default}"; validate_ipv4 "$san" || die "SAN IP 非法：$san"
    if [[ "$role" == "monitor" && "$san" != "$DOCKER_GW_IP" ]]; then
      die "monitor 主机 SAN 必须是 DOCKER_GW_IP（$DOCKER_GW_IP），当前：$san" "cat $P1_ENV_FILE"
    fi
    newline="$(printf '%s\t%s\t%s\t%s\t%s\t%s\ttrue' "$name" "$role" "$ip" "$gw" "$cn" "$san")"
    if [[ "$P1_DRY_RUN" == "1" ]]; then say "  [DRY-RUN] 将写入 $P1_INV_DIR/hosts.tsv：$newline"; exit 0; fi
    if awk -F'\t' -v n="$name" '!/^#/ && $1==n{f=1} END{exit !f}' "$P1_INV_DIR/hosts.tsv"; then
      confirm "主机 $name 已存在，是否替换该行？" n || die "已取消"
    fi
    p1_init_files; p1_lock; export P1_LOG_FILE P1_EVIDENCE_FILE
    backup_file "$P1_INV_DIR/hosts.tsv" pre-host-add >/dev/null || die "备份 hosts.tsv 失败" "ls -ld $P1_BACKUPS"
    tsv_upsert "$P1_INV_DIR/hosts.tsv" "$name" "$newline"
    sync_legacy_env_ip "$name" "$role" "$ip"
    ok "已写入 $P1_INV_DIR/hosts.tsv：$name $role $ip:$gw"
    audit_log "host-add($name)" "ok"
    say "下一步："
    say "  1) 把 $P1_INV_DIR/hosts.tsv 复制到证书机 $P1_CA/inventory/（或安装包 deploy/inventory/），证书机执行 sudo bash install.sh --role ca"
    say "  2) 把 inventory 同步到新主机安装包 deploy/inventory/，新主机执行 sudo bash install.sh --role $role --name $name"
    say "  3) 监控主机执行 sudo bash monitoring-ctl.sh apply（更新抓取名单，无需重启 Prometheus）"
    ;;
  jvm-add)
    need_installed
    step "添加/修改 JVM 应用（写入 $P1_INV_DIR/jvm.tsv）"
    read -r -p "  应用名（如 order）: " app; [[ "$app" =~ ^[A-Za-z0-9_-]+$ ]] || die "应用名非法：$app"
    read -r -p "  所在主机（hosts.tsv 的 name，如 server1）: " host
    awk -F'\t' -v n="$host" '!/^#/ && $1==n && $7=="true"{f=1} END{exit !f}' "$P1_INV_DIR/hosts.tsv" || die "主机不存在或未启用：$host" "$P1_INV_DIR/hosts.tsv"
    read -r -p "  应用管理/指标端口（如 18081）: " port; validate_port "$port" || die "端口非法：$port"
    read -r -p "  上游地址 [127.0.0.1]（应用绑定 127.0.0.1 填 127.0.0.1；绑定内网 IP 填如 192.168.1.2）: " uphost; uphost="${uphost:-127.0.0.1}"; validate_ipv4 "$uphost" || die "上游地址非法（需 IPv4）：$uphost"
    read -r -p "  固定路径 [/$([ -n "$app" ] && echo "metrics/jvm/$app")]: " route; route="${route:-/metrics/jvm/$app}"
    [[ "$route" =~ ^/[A-Za-z0-9_./-]+$ && "$route" != *".."* ]] || die "路径非法：$route"
    [[ "$route" != "/metrics/node" && "$route" != /health/jvm/* && "$route" != /health/mw/* ]] || die "固定路径与系统固定路由冲突（禁止 /metrics/node、/health/jvm/*、/health/mw/*）：$route"
    read -r -p "  环境 env（dev|test|prod，必填）: " envv
    [[ "$envv" == "dev" || "$envv" == "test" || "$envv" == "prod" ]] || die "env 非法（只能是 dev|test|prod）：$envv"
    read -r -p "  层级 tier（gateway|backend|batch|other，可留空）: " tier
    if [[ -n "$tier" && "$tier" != "gateway" && "$tier" != "backend" && "$tier" != "batch" && "$tier" != "other" ]]; then die "tier 非法（只能是 gateway|backend|batch|other 或留空）：$tier"; fi
    read -r -p "  责任团队 team（可选，小写字母开头，2-32 位 [a-z0-9_-]）: " team
    if [[ -n "$team" && ! "$team" =~ ^[a-z][a-z0-9_-]{1,31}$ ]]; then die "team 格式非法（需匹配 ^[a-z][a-z0-9_-]{1,31}$）：$team"; fi
    labels="env=$envv"
    [[ -n "$tier" ]] && labels="$labels;tier=$tier"
    [[ -n "$team" ]] && labels="$labels;team=$team"
    newline="$(printf '%s\t%s\t%s\t%s\t%s\ttrue\t%s' "$app" "$host" "$port" "$route" "$labels" "$uphost")"
    if [[ "$P1_DRY_RUN" == "1" ]]; then say "  [DRY-RUN] 将写入 $P1_INV_DIR/jvm.tsv：$newline"; exit 0; fi
    if awk -F'\t' -v n="$app" '!/^#/ && $1==n{f=1} END{exit !f}' "$P1_INV_DIR/jvm.tsv"; then
      confirm "应用 $app 已存在，是否替换该行？" n || die "已取消"
    fi
    # 候选清单完整预校验（跨行重复/路由冲突等）：临时副本 dry-run，通过后才写 jvm.tsv
    tmpinv="$(mktemp -d /tmp/phase1-jvmadd.XXXXXX)" || die "创建临时校验目录失败" "df -h /tmp"
    for _f in hosts.tsv jvm.tsv middleware.tsv services.tsv; do
      cp -a "$P1_INV_DIR/$_f" "$tmpinv/$_f" || { rm -rf "$tmpinv"; die "准备校验目录失败：$_f" "ls -l $P1_INV_DIR/$_f; df -h /tmp"; }
    done
    tsv_upsert "$tmpinv/jvm.tsv" "$app" "$newline"
    lh_pre="$(local_host_name || true)"; mh_pre="$(monitor_host_name || true)"
    dry_args=(--dry-run --root "$P1_ROOT" --inventory-dir "$tmpinv")
    if [[ -n "$lh_pre" && "$lh_pre" != "$mh_pre" ]]; then dry_args+=(--host "$lh_pre"); fi
    if ! dry_out="$(bash "$SCRIPT_DIR/deploy/render/render-config.sh" "${dry_args[@]}" 2>&1)"; then
      rm -rf "$tmpinv"
      printf '%s\n' "$dry_out" | tail -20 >&2
      die "候选清单校验失败（未修改 $P1_INV_DIR/jvm.tsv）：$app" "按上面清单/规则报错修正后重试" "未写入任何文件"
    fi
    rm -rf "$tmpinv"
    p1_init_files; p1_lock; export P1_LOG_FILE P1_EVIDENCE_FILE
    bk="$(backup_file "$P1_INV_DIR/jvm.tsv" pre-jvm-add)" || die "备份 jvm.tsv 失败" "ls -ld $P1_BACKUPS"
    tsv_upsert "$P1_INV_DIR/jvm.tsv" "$app" "$newline"
    ok "已写入 $P1_INV_DIR/jvm.tsv：$app @ $host:$port $route（上游 $uphost）"
    audit_log "jvm-add($app)" "ok"
    jvm_add_apply_fail() {
      local why="${1:-apply-failed}"
      if [[ -n "${bk:-}" && -f "$bk" ]]; then
        if cp -a "$bk" "$P1_INV_DIR/jvm.tsv" 2>/dev/null && cmp -s "$bk" "$P1_INV_DIR/jvm.tsv"; then
          audit_log "jvm-add($app)" "failed-restored($why)" 1
          die "jvm-add apply 失败（$why）：已恢复 $P1_INV_DIR/jvm.tsv 备份 $bk" "查看上面输出与 $P1_EVIDENCE_FILE" "修复后重跑"
        fi
        warn "恢复 jvm.tsv 失败或与备份不一致，请手工从 $bk 恢复"
      fi
      die "jvm-add apply 失败（$why）：无法恢复 jvm.tsv（备份：${bk:-无}）" "ls -l $P1_INV_DIR/jvm.tsv $bk" "手工检查"
    }
    lh="$(local_host_name || true)"; mh="$(monitor_host_name || true)"
    if [[ "$lh" == "$host" ]]; then
      if [[ -n "$lh" && "$lh" == "$mh" ]]; then
        if confirm "本机就是 $host 且为监控主机，现在渲染路由并更新 Prometheus targets？" y; then P1_ACTION="apply"; export P1_ACTION; p1_init_files; p1_lock; bash "$SCRIPT_DIR/deploy/render/render-config.sh" --apply --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR" || jvm_add_apply_fail "apply-failed"; fi
      else
        if confirm "本机就是 $host，现在生成路由并 reload OpenResty？" y; then P1_ACTION="apply"; export P1_ACTION; p1_init_files; p1_lock; bash "$SCRIPT_DIR/deploy/render/render-config.sh" --apply --host "$host" --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR" || jvm_add_apply_fail "apply-failed"; fi
        say "注意：inventory 是每台机器本地文件，监控主机还看不到新应用；请在本机执行同步："
        say "  1) 导出单行 patch：sudo bash $P1_PKG_DIR/monitoring-ctl.sh inventory-export <jvm|middleware> <名称> > /tmp/patch-<名称>.tsv"
        say "  2) 经堡垒机/运维平台传到监控主机后执行：sudo bash $P1_PKG_DIR/monitoring-ctl.sh inventory-merge <jvm|middleware> /tmp/patch-<名称>.tsv"
        say "  3) 监控主机合并后自动 apply 更新 targets"
      fi
    else
      say "下一步：监控主机导出该主机视图：sudo bash $P1_PKG_DIR/monitoring-ctl.sh inventory-export-view $host --out /tmp/inventory-view-$host.tar.gz"
      say "经堡垒机/运维平台传到 $host 后执行：sudo bash $P1_PKG_DIR/monitoring-ctl.sh inventory-apply-view /tmp/inventory-view-$host.tar.gz"
      say "再到 $host 执行：sudo bash $P1_PKG_DIR/monitoring-ctl.sh apply --host $host"
      if [[ -n "$lh" && "$lh" == "$mh" ]]; then
        if confirm "本机是监控主机，现在更新 Prometheus targets？" y; then P1_ACTION="apply"; export P1_ACTION; p1_init_files; p1_lock; bash "$SCRIPT_DIR/deploy/render/render-config.sh" --apply --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR" || jvm_add_apply_fail "apply-failed"; fi
      elif [[ "$lh" != "$mh" ]]; then
        say "并在监控主机上传安装包执行：sudo bash monitoring-ctl.sh apply（更新 Prometheus targets）"
      fi
    fi
    ;;
  middleware-add)
    need_installed
    step "添加/修改中间件（写入 $P1_INV_DIR/middleware.tsv）"
    say "请选择中间件类型："
    say "  1) JVM 类（默认 Prometheus + Health，如 Nacos、xxl-job）"
    say "  2) Prometheus 类（已有指标端点，如 RabbitMQ）"
    say "  3) Exporter 类（需独立 exporter，如 Redis）"
    say "  4) 其他预留（自定义组件，手填参数）"
    say "  0) 退出"
    read -r -p "  选择 [1-4/0]: " mw_kind || die "读取输入失败"
    case "$mw_kind" in
      0|q|Q|"") die "已取消" ;;
      1|2|3|4) ;;
      *) die "无效选择：$mw_kind（只能 1/2/3/4/0）" ;;
    esac
    comp=""; default_port=""; default_upath=""; default_health=""; default_uphost="127.0.0.1"
    case "$mw_kind" in
      1)
        read -r -p "  JVM 类组件（nacos / xxl-job / 其他）: " comp || die "读取输入失败"
        comp="$(printf '%s' "$comp" | tr 'A-Z' 'a-z')"
        [[ "$comp" =~ ^[a-z][a-z0-9_-]{1,31}$ ]] || die "component 非法（需匹配 ^[a-z][a-z0-9_-]{1,31}$）：$comp"
        case "$comp" in
          nacos) default_port="8848"; default_upath="/nacos/actuator/prometheus"; default_health="/nacos/actuator/health"; default_uphost="" ;;
          xxl-job) default_port=""; default_upath=""; default_health=""; default_uphost="" ;;
        esac
        ;;
      2)
        read -r -p "  Prometheus 类组件（如 rabbitmq / nacos / 其他）: " comp || die "读取输入失败"
        comp="$(printf '%s' "$comp" | tr 'A-Z' 'a-z')"
        [[ "$comp" =~ ^[a-z][a-z0-9_-]{1,31}$ ]] || die "component 非法（需匹配 ^[a-z][a-z0-9_-]{1,31}$）：$comp"
        case "$comp" in
          rabbitmq)
            say "  [提示] RabbitMQ 监控需确认："
            say "    1) rabbitmq_prometheus 插件已启用（当前已检测到 4.0.5 启用）"
            say "    2) 容器内 15692 监听，且只让本机 OpenResty/所选上游地址访问"
            say "       推荐 Docker 映射：127.0.0.1:15692:15692（不要 0.0.0.0 对外）"
            say "    3) 不修改 RabbitMQ 原有 5672/15672 配置、不重启中间件"
            confirm "是否已确认/继续？" y || die "已取消（未写入任何文件）；请先确认 RabbitMQ 15692 安全映射" "检查 rabbitmq-plugins list -e / 容器 15692 监听/映射"
            default_port="15692"; default_upath="/metrics"; default_health=""; default_uphost="127.0.0.1"
            ;;
          nacos)
            default_port="8848"; default_upath="/nacos/actuator/prometheus"; default_health="/nacos/actuator/health"; default_uphost=""
            ;;
          *)
            default_uphost=""
            ;;
        esac
        ;;
      3)
        read -r -p "  Exporter 类组件（如 redis）: " comp || die "读取输入失败"
        comp="$(printf '%s' "$comp" | tr 'A-Z' 'a-z')"
        [[ "$comp" =~ ^[a-z][a-z0-9_-]{1,31}$ ]] || die "component 非法（需匹配 ^[a-z][a-z0-9_-]{1,31}$）：$comp"
        mf="$SCRIPT_DIR/deploy/install/exporters/$comp/module.conf"
        exporter_install_requested=0; exporter_installed=0
        if [[ -f "$mf" ]]; then
          say "  检测到内置 Exporter 模块：$comp"
          ebin="$(awk -F= '/^EXPORTER_BIN=/{gsub(/[" ]|#.*$/,"",$2); print $2; exit}' "$mf" 2>/dev/null || true)"
          ever="$(awk -F= '/^EXPORTER_VERSION=/{gsub(/[" ]|#.*$/,"",$2); print $2; exit}' "$mf" 2>/dev/null || true)"
          eport="$(awk -F= '/^LISTEN_PORT=/{gsub(/[" ]|#.*$/,"",$2); print $2; exit}' "$mf" 2>/dev/null || true)"
          say "    版本：${ever:-待确认}；安装到 $P1_RUNTIME/${ebin:-<exporter>}；配置 $P1_SECRETS/${comp}_exporter.env（600）；只监听 127.0.0.1:${eport:-<port>}；失败自动回滚；不修改中间件配置"
          if [[ "$P1_DRY_RUN" == "1" ]]; then
            say "  [DRY-RUN] 校验通过后将调用 install-exporter.sh install $comp --root $P1_ROOT（不实际安装）"
          else
            if confirm "参数校验通过后是否安装/校验 $comp Exporter（独立脚本 install-exporter.sh）？" y; then
              exporter_install_requested=1
            fi
          fi
          mport="$(awk -F= '/^LISTEN_PORT=/{gsub(/[" ]|#.*$/,"",$2); print $2; exit}' "$mf" 2>/dev/null || true)"
          default_port="${mport:-9121}"; default_upath="/metrics"; default_health=""; default_uphost="127.0.0.1"
        else
          say "  未找到内置 Exporter 安装模块：$comp（可先手工部署只监听 127.0.0.1 的 exporter，继续手填参数）"
          default_uphost=""
        fi
        ;;
      4)
        read -r -p "  自定义组件名（^[a-z][a-z0-9_-]{1,31}$）: " comp || die "读取输入失败"
        comp="$(printf '%s' "$comp" | tr 'A-Z' 'a-z')"
        [[ "$comp" =~ ^[a-z][a-z0-9_-]{1,31}$ ]] || die "component 非法（需匹配 ^[a-z][a-z0-9_-]{1,31}$）：$comp"
        default_uphost=""
        ;;
    esac
    read -r -p "  名称 name [$comp]: " name || die "读取输入失败"; name="${name:-$comp}"
    [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] || die "名称非法：$name"
    read -r -p "  所在主机 host（hosts.tsv 的 name）: " host || die "读取输入失败"
    awk -F'\t' -v n="$host" '!/^#/ && $1==n && $7=="true"{f=1} END{exit !f}' "$P1_INV_DIR/hosts.tsv" || die "主机不存在或未启用：$host" "$P1_INV_DIR/hosts.tsv"
    read -r -p "  环境 env（dev|test|prod，必填）: " envv || die "读取输入失败"
    [[ "$envv" == "dev" || "$envv" == "test" || "$envv" == "prod" ]] || die "env 非法（只能是 dev|test|prod）：$envv"
    read -r -p "  层级 tier（gateway|backend|batch|other，可留空）: " tier || true
    if [[ -n "$tier" && "$tier" != "gateway" && "$tier" != "backend" && "$tier" != "batch" && "$tier" != "other" ]]; then die "tier 非法（只能是 gateway|backend|batch|other 或留空）：$tier"; fi
    read -r -p "  团队 team（可选，小写字母开头 2-32 位）: " team || true
    if [[ -n "$team" && ! "$team" =~ ^[a-z][a-z0-9_-]{1,31}$ ]]; then die "team 格式非法（需匹配 ^[a-z][a-z0-9_-]{1,31}$）：$team"; fi
    read -r -p "  端口 port [${default_port}]: " port || die "读取输入失败"; port="${port:-$default_port}"
    validate_port "$port" || die "端口非法：$port"
    if [[ -n "$default_uphost" ]]; then
      read -r -p "  上游地址 upstream_host：1) 127.0.0.1 2) 内网 IP [1]: " upchoice || true; upchoice="${upchoice:-1}"
    else
      read -r -p "  上游地址 upstream_host：1) 127.0.0.1 2) 内网 IP : " upchoice || die "读取输入失败"
    fi
    case "$upchoice" in
      1) uphost="127.0.0.1" ;;
      2) read -r -p "  请输入上游内网 IP: " uphost || die "读取输入失败"; validate_ipv4 "$uphost" || die "上游地址非法（需 IPv4）：$uphost" ;;
      *) if validate_ipv4 "$upchoice" 2>/dev/null; then uphost="$upchoice"; else die "上游地址选择非法：$upchoice（只能 1/2 或直接输入 IPv4）"; fi ;;
    esac
    read -r -p "  固定路径 route_path [/metrics/mw/$comp]: " route || true; route="${route:-/metrics/mw/$comp}"
    [[ "$route" =~ ^/[A-Za-z0-9_./-]+$ && "$route" != *".."* ]] || die "路径非法：$route"
    [[ "$route" != "/metrics/node" && "$route" != /health/jvm/* && "$route" != /health/mw/* ]] || die "固定路径与系统固定/自动路由冲突（禁止 /metrics/node、/health/jvm/*、/health/mw/*）：$route"
    read -r -p "  上游指标路径 upstream_path [${default_upath:-/metrics}]: " upath || true; upath="${upath:-${default_upath:-/metrics}}"; [[ "$upath" == /* ]] || upath="/$upath"
    [[ "$upath" =~ ^/[A-Za-z0-9_./-]+$ && "$upath" != *".."* ]] || die "上游指标路径非法（需 / 开头且仅字母数字_./-）：$upath"
    read -r -p "  健康路径 health_path（可留空；如 /nacos/actuator/health）[${default_health:-空}]: " healthpath || true; healthpath="${healthpath:-$default_health}"
    if [[ -n "$healthpath" ]]; then
      [[ "$healthpath" == /* ]] || healthpath="/$healthpath"
      [[ "$healthpath" =~ ^/[A-Za-z0-9_./-]+$ && "$healthpath" != *".."* ]] || die "健康路径非法（需 / 开头且仅字母数字_./-）：$healthpath"
    fi
    labels="component=$comp;env=$envv"
    [[ -n "$tier" ]] && labels="$labels;tier=$tier"
    [[ -n "$team" ]] && labels="$labels;team=$team"
    if [[ -n "$healthpath" ]]; then
      newline="$(printf '%s\t%s\t%s\t%s\t%s\t%s\ttrue\t%s\t%s' "$name" "$host" "$port" "$route" "$upath" "$labels" "$uphost" "$healthpath")"
    else
      newline="$(printf '%s\t%s\t%s\t%s\t%s\t%s\ttrue\t%s' "$name" "$host" "$port" "$route" "$upath" "$labels" "$uphost")"
    fi
    if [[ "$P1_DRY_RUN" == "1" ]]; then say "  [DRY-RUN] 将写入 $P1_INV_DIR/middleware.tsv：$newline"; exit 0; fi
    if awk -F'\t' -v n="$name" '!/^#/ && $1==n{f=1} END{exit !f}' "$P1_INV_DIR/middleware.tsv"; then
      confirm "中间件 $name 已存在，是否替换该行？" n || die "已取消"
    fi
    # 复用 jvm-add：候选 inventory 临时副本 dry-run 预校验，通过后才写正式 middleware.tsv
    tmpinv="$(mktemp -d /tmp/phase1-mwadd.XXXXXX)" || die "创建临时校验目录失败" "df -h /tmp"
    for _f in hosts.tsv jvm.tsv middleware.tsv services.tsv; do
      cp -a "$P1_INV_DIR/$_f" "$tmpinv/$_f" || { rm -rf "$tmpinv"; die "准备校验目录失败：$_f" "ls -l $P1_INV_DIR/$_f; df -h /tmp"; }
    done
    tsv_upsert "$tmpinv/middleware.tsv" "$name" "$newline"
    lh_pre="$(local_host_name || true)"; mh_pre="$(monitor_host_name || true)"
    dry_args=(--dry-run --root "$P1_ROOT" --inventory-dir "$tmpinv")
    if [[ -n "$lh_pre" && "$lh_pre" != "$mh_pre" ]]; then dry_args+=(--host "$lh_pre"); fi
    if ! dry_out="$(bash "$SCRIPT_DIR/deploy/render/render-config.sh" "${dry_args[@]}" 2>&1)"; then
      rm -rf "$tmpinv"
      printf '%s\n' "$dry_out" | tail -20 >&2
      die "候选清单校验失败（未修改 $P1_INV_DIR/middleware.tsv）：$name" "按上面清单/规则报错修正后重试" "未写入任何文件"
    fi
    rm -rf "$tmpinv"
    # 先完成候选清单预校验，再安装 Exporter（避免字段/冲突校验失败却留下已安装 Exporter）
    if [[ "${exporter_install_requested:-0}" -eq 1 ]]; then
      bash "$SCRIPT_DIR/deploy/install/install-exporter.sh" install "$comp" --root "$P1_ROOT" || die "Exporter 安装失败/已回滚（未写入 $P1_INV_DIR/middleware.tsv）" "bash $SCRIPT_DIR/deploy/install/install-exporter.sh verify $comp" "修复后重跑 middleware-add"
      exporter_installed=1
    fi
    p1_init_files; p1_lock; export P1_LOG_FILE P1_EVIDENCE_FILE
    bk="$(backup_file "$P1_INV_DIR/middleware.tsv" pre-mw-add)" || die "备份 middleware.tsv 失败" "ls -ld $P1_BACKUPS"
    tsv_upsert "$P1_INV_DIR/middleware.tsv" "$name" "$newline"
    ok "已写入 $P1_INV_DIR/middleware.tsv：$name @ $host:$port $route（上游 $uphost；health ${healthpath:-无}）"
    audit_log "middleware-add($name)" "ok"
    mw_add_apply_fail() {
      local why="${1:-apply-failed}" extra=""
      [[ "${exporter_installed:-0}" -eq 1 ]] && extra="；Exporter 已安装，可执行 install-exporter.sh uninstall $comp 清理"
      if [[ -n "${bk:-}" && -f "$bk" ]]; then
        if cp -a "$bk" "$P1_INV_DIR/middleware.tsv" 2>/dev/null && cmp -s "$bk" "$P1_INV_DIR/middleware.tsv"; then
          audit_log "middleware-add($name)" "failed-restored($why)" 1
          die "middleware-add apply 失败（$why）：已恢复 $P1_INV_DIR/middleware.tsv 备份 $bk$extra" "查看上面输出与 $P1_EVIDENCE_FILE" "修复后重跑"
        fi
        warn "恢复 middleware.tsv 失败或与备份不一致，请手工从 $bk 恢复"
      fi
      die "middleware-add apply 失败（$why）：无法恢复 middleware.tsv（备份：${bk:-无}）$extra" "ls -l $P1_INV_DIR/middleware.tsv $bk" "手工检查"
    }
    lh="$(local_host_name || true)"; mh="$(monitor_host_name || true)"
    if [[ "$lh" == "$host" ]]; then
      if [[ -n "$lh" && "$lh" == "$mh" ]]; then
        if confirm "本机就是 $host 且为监控主机，现在渲染路由并更新 Prometheus targets？" y; then P1_ACTION="apply"; export P1_ACTION; p1_init_files; p1_lock; bash "$SCRIPT_DIR/deploy/render/render-config.sh" --apply --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR" || mw_add_apply_fail "apply-failed"; fi
      else
        if confirm "本机就是 $host，现在生成路由并 reload OpenResty？" y; then P1_ACTION="apply"; export P1_ACTION; p1_init_files; p1_lock; bash "$SCRIPT_DIR/deploy/render/render-config.sh" --apply --host "$host" --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR" || mw_add_apply_fail "apply-failed"; fi
        say "注意：inventory 是每台机器本地文件，监控主机还看不到新应用；请在本机执行同步："
        say "  1) 导出单行 patch：sudo bash $P1_PKG_DIR/monitoring-ctl.sh inventory-export middleware <名称> > /tmp/patch-<名称>.tsv"
        say "  2) 经堡垒机/运维平台传到监控主机后执行：sudo bash $P1_PKG_DIR/monitoring-ctl.sh inventory-merge middleware /tmp/patch-<名称>.tsv"
        say "  3) 监控主机合并后自动 apply 更新 targets"
      fi
    else
      say "下一步：监控主机导出该主机视图：sudo bash $P1_PKG_DIR/monitoring-ctl.sh inventory-export-view $host --out /tmp/inventory-view-$host.tar.gz"
      say "经堡垒机/运维平台传到 $host 后执行：sudo bash $P1_PKG_DIR/monitoring-ctl.sh inventory-apply-view /tmp/inventory-view-$host.tar.gz"
      say "再到 $host 执行：sudo bash $P1_PKG_DIR/monitoring-ctl.sh apply --host $host"
      if [[ -n "$lh" && "$lh" == "$mh" ]]; then
        if confirm "本机是监控主机，现在更新 Prometheus targets？" y; then P1_ACTION="apply"; export P1_ACTION; p1_init_files; p1_lock; bash "$SCRIPT_DIR/deploy/render/render-config.sh" --apply --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR" || mw_add_apply_fail "apply-failed"; fi
      elif [[ "$lh" != "$mh" ]]; then
        say "并在监控主机上传安装包执行：sudo bash monitoring-ctl.sh apply（更新 Prometheus targets）"
      fi
    fi
    ;;
  item-offline)
    need_installed
    if [[ ! -f "$P1_ENV_FILE" ]]; then
      P1_ROLE="unknown"; P1_HOST_NAME=""; export P1_ROLE P1_HOST_NAME
      audit_log "item-offline" "denied-env-missing" 1
      die "缺少环境配置：$P1_ENV_FILE（无法下线）" "ls -l $P1_ENV_FILE"
    fi
    lh="$(local_host_name || true)"
    if [[ -z "$lh" ]]; then
      P1_HOST_NAME=""; P1_ROLE="unknown"; export P1_ROLE P1_HOST_NAME
      audit_log "item-offline" "denied-local-host-missing" 1
      die "无法识别本机主机名，拒绝 item-offline（只能在监控主机执行）" "ip -4 -o addr show; cat $P1_INV_DIR/hosts.tsv; cat $P1_VERSION_FILE"
    fi
    P1_HOST_NAME="$lh"; export P1_HOST_NAME
    installed_role=""
    if [[ -f "$P1_VERSION_FILE" ]]; then
      installed_role="$(sed -nE 's/.*"role"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' "$P1_VERSION_FILE" | head -1)"
    fi
    if [[ "$installed_role" != "monitor" || ! -f "$P1_COMPOSE_FILE" ]]; then
      P1_ROLE="${installed_role:-unknown}"; export P1_ROLE
      audit_log "item-offline" "denied-installed-role($lh:${installed_role:-unknown})" 1
      die "item-offline 只能在监控主机（role=monitor）上执行；本机 $lh 安装角色=${installed_role:-未知} 或缺少监控栈（$P1_COMPOSE_FILE），非监控主机禁止调用（脚本位于安装包 monitoring-ctl.sh）" "cat $P1_VERSION_FILE; ls -l $P1_COMPOSE_FILE; cat $P1_INV_DIR/hosts.tsv" "请到监控主机上传安装包执行"
    fi
    selfrow="$(awk -F'\t' -v n="$lh" '!/^#/ && $1==n && $7=="true"{print; exit}' "$P1_INV_DIR/hosts.tsv")"
    if [[ -z "$selfrow" ]]; then
      P1_ROLE="unknown"; export P1_ROLE
      audit_log "item-offline" "denied-local-host-missing($lh)" 1
      die "本机 $lh 不在 hosts.tsv 启用列表，拒绝 item-offline（只能在监控主机执行）" "$P1_INV_DIR/hosts.tsv"
    fi
    IFS=$'\t' read -r _sn selfrole _sip _sgw _scn _ssan _sen _ <<< "$selfrow"
    P1_ROLE="$selfrole"; export P1_ROLE
    if [[ "$selfrole" != "monitor" ]]; then
      audit_log "item-offline" "denied-non-monitor($lh:$selfrole)" 1
      die "item-offline 只能在监控主机（role=monitor）上执行；本机 $lh 角色=$selfrole，非监控主机禁止调用（脚本位于安装包 monitoring-ctl.sh）" "cat $P1_INV_DIR/hosts.tsv" "请到监控主机上传安装包执行"
    fi
    itype=""; iname=""
    for a in "${ARGS[@]}"; do
      if [[ "$a" == -* ]]; then
        audit_log "item-offline" "denied-bad-args($a)" 1
        die "item-offline 不支持参数：$a（支持 --dry-run/--yes 全局选项）" "monitoring-ctl.sh --help"
      fi
      if [[ -z "$itype" ]]; then itype="$a"
      elif [[ -z "$iname" ]]; then iname="$a"
      else audit_log "item-offline" "denied-extra-arg($a)" 1; die "多余参数：$a（用法：item-offline [jvm|middleware|service] [名称]）"; fi
    done
    if [[ -n "$itype" ]]; then
      case "$itype" in
        jvm|middleware|service) ;;
        services) itype="service" ;;
        *) audit_log "item-offline" "denied-invalid-type($itype)" 1; die "类型只能是 jvm | middleware | service：$itype" "例：monitoring-ctl.sh item-offline jvm gateway" ;;
      esac
    fi
    if [[ -z "$itype" ]]; then
      if [[ "$P1_YES" == "1" ]]; then
        audit_log "item-offline" "denied-missing-type-noninteractive" 1
        die "非交互模式（--yes）必须显式指定类型和名称：monitoring-ctl.sh item-offline <jvm|middleware|service> <名称> --yes"
      fi
      say "请选择要下线的对象类型："
      say "  1) JVM 应用（jvm.tsv）"
      say "  2) 中间件（middleware.tsv）"
      say "  3) blackbox 探测（services.tsv）"
      say "  q) 取消"
      if ! read -r -p "  输入编号: " tsel; then audit_log "item-offline" "cancelled-eof"; die "已取消"; fi
      case "$tsel" in 1) itype="jvm" ;; 2) itype="middleware" ;; 3) itype="service" ;; q|Q|"") audit_log "item-offline" "cancelled"; die "已取消" ;; *) audit_log "item-offline" "denied-invalid-type($tsel)"; die "无效选择：$tsel" ;; esac
    fi
    case "$itype" in
      jvm) ifile="$P1_INV_DIR/jvm.tsv"; ecol=6 ;;
      middleware) ifile="$P1_INV_DIR/middleware.tsv"; ecol=7 ;;
      service) ifile="$P1_INV_DIR/services.tsv"; ecol=5 ;;
    esac
    item_lines=(); item_names=(); item_hosts=(); item_desc=()
    while IFS=$'\t' read -r ln f1 f2 f3 f4 f5 f6 f7; do
      [[ -n "${ln:-}" ]] || continue
      case "$itype" in
        jvm)
          item_lines+=("$ln"); item_names+=("$f1"); item_hosts+=("$f2")
          item_desc+=("$(printf '%s  host=%s  port=%s  route=%s  upstream=%s' "$f1" "$f2" "$f3" "$f4" "${f5:-127.0.0.1}")")
          ;;
        middleware)
          item_lines+=("$ln"); item_names+=("$f1"); item_hosts+=("$f2")
          item_desc+=("$(printf '%s  host=%s  port=%s  route=%s  upstream_path=%s  upstream=%s' "$f1" "$f2" "$f3" "$f4" "$f5" "${f6:-127.0.0.1}")")
          ;;
        service)
          item_lines+=("$ln"); item_names+=("$f1"); item_hosts+=("$f4")
          item_desc+=("$(printf '%s  job=%s  target=%s  host=%s' "$f1" "$f2" "$f3" "${f4:-无}")")
          ;;
      esac
    done < <(case "$itype" in
      jvm) awk -F'\t' '!/^#/ && $6=="true"{print NR"\t"$1"\t"$2"\t"$3"\t"$4"\t"$7}' "$ifile" ;;
      middleware) awk -F'\t' '!/^#/ && $7=="true"{print NR"\t"$1"\t"$2"\t"$3"\t"$4"\t"$5"\t"$8}' "$ifile" ;;
      service) awk -F'\t' '!/^#/ && $5=="true"{print NR"\t"$2"\t"$1"\t"$3"\t"$4}' "$ifile" ;;
    esac)
    if [[ ${#item_lines[@]} -eq 0 ]]; then
      audit_log "item-offline($itype)" "denied-no-enabled-items" 1
      die "$itype 清单中没有启用项可下线" "$ifile"
    fi
    sel_idx=""
    if [[ -n "$iname" ]]; then
      matches=()
      for i in "${!item_names[@]}"; do [[ "${item_names[$i]}" == "$iname" ]] && matches+=("$i"); done
      [[ ${#matches[@]} -gt 0 ]] || { audit_log "item-offline($itype:$iname)" "denied-item-missing"; die "$itype 清单中找不到启用项：$iname" "$ifile"; }
      [[ ${#matches[@]} -eq 1 ]] || { audit_log "item-offline($itype:$iname)" "denied-item-duplicate"; die "$itype 清单中存在多个同名启用项：$iname（请手工处理或使用交互编号）" "$ifile"; }
      sel_idx="${matches[0]}"
    else
      if [[ "$P1_YES" == "1" ]]; then
        audit_log "item-offline($itype)" "denied-missing-name-noninteractive" 1
        die "非交互模式（--yes）必须显式指定名称：monitoring-ctl.sh item-offline $itype <名称> --yes"
      fi
      say "请选择要下线的 $itype 项："
      for i in "${!item_lines[@]}"; do say "  $((i+1))) ${item_desc[$i]}"; done
      say "  q) 取消"
      if ! read -r -p "  输入编号或名称: " sel; then audit_log "item-offline($itype)" "cancelled-eof"; die "已取消"; fi
      case "$sel" in q|Q|"") audit_log "item-offline($itype)" "cancelled"; die "已取消" ;; esac
      if [[ "$sel" =~ ^[0-9]+$ ]] && (( sel >= 1 && sel <= ${#item_lines[@]} )); then
        sel_idx=$((sel-1))
      else
        matches=()
        for i in "${!item_names[@]}"; do [[ "${item_names[$i]}" == "$sel" ]] && matches+=("$i"); done
        [[ ${#matches[@]} -gt 0 ]] || { audit_log "item-offline($itype:$sel)" "denied-item-missing"; die "$itype 清单中找不到启用项：$sel" "$ifile"; }
        [[ ${#matches[@]} -eq 1 ]] || { audit_log "item-offline($itype:$sel)" "denied-item-duplicate"; die "$itype 清单中存在多个同名启用项：$sel" "$ifile"; }
        sel_idx="${matches[0]}"
      fi
    fi
    iline="${item_lines[$sel_idx]}"; iname="${item_names[$sel_idx]}"; ihost="${item_hosts[$sel_idx]}"
    [[ "$iname" =~ ^[A-Za-z0-9_-]+$ ]] || die "下线项名称非法（需匹配 ^[A-Za-z0-9_-]+$）：$iname" "检查清单第一列名称" "修正清单后重试"
    if [[ -n "${ihost:-}" && ! "$ihost" =~ ^[A-Za-z0-9_-]+$ ]]; then die "下线项主机名非法：$ihost" "检查清单 host 列" "修正清单后重试"; fi
    expected_row="$(awk -F'\t' -v ln="$iline" 'NR==ln{print; exit}' "$ifile")"
    [[ -n "$expected_row" ]] || { audit_log "item-offline($itype:$iname)" "failed-row-missing"; die "无法读取 $ifile 第 $iline 行（文件已变化）" "$ifile"; }
    say ""
    say "  即将下线：类型=$itype 名称=$iname 所在主机=${ihost:-无}"
    say "  1) 备份 $ifile"
    say "  2) 将该行（第 $iline 行）enabled -> false（不影响同主机其他项）"
    say "  3) 在监控主机执行 render-config --apply 更新 targets（file_sd 30 秒生效）"
    if [[ "$itype" != "service" && -n "$ihost" && "$ihost" != "$lh" ]]; then
      say "  4) 目标主机 $ihost 的路由清理：先同步 inventory 到 $ihost，再到 $ihost 执行 apply --host $ihost"
    fi
    if [[ "$P1_DRY_RUN" == "1" ]]; then
      say "  [DRY-RUN] 不修改任何文件（非监控主机安全拒绝除外）；如确认执行请去掉 --dry-run 后重跑"
      exit 0
    fi
    if [[ "$P1_YES" != "1" ]]; then
      confirm "确认下线 $itype 项 $iname？" n || { audit_log "item-offline($itype:$iname)" "cancelled"; die "已取消"; }
    fi
    if [[ "$P1_DRY_RUN" != "1" && ${EUID:-$(id -u)} -ne 0 ]]; then
      audit_log "item-offline($itype:$iname)" "denied-need-root" 1
      need_root
    fi
    P1_ACTION="item-offline"; export P1_ACTION
    p1_lock
    p1_init_files; export P1_LOG_FILE P1_EVIDENCE_FILE
    audit_log "item-offline($itype:$iname)" "start"
    evidence_add "item-offline:start" "type=$itype name=$iname host=${ihost:-none} line=$iline local_host=$lh"
    log_info "item-offline 开始：$itype/$iname（line=$iline）"
    # 锁定后重新确认行内容仍是启用状态，避免选择后文件被改
    row_now="$(awk -F'\t' -v ln="$iline" 'NR==ln{print; exit}' "$ifile")"
    if [[ "$row_now" != "$expected_row" ]]; then
      audit_log "item-offline($itype:$iname)" "failed-changed-before-write"
      die "清单在确认后发生变化：第 $iline 行内容已变，已中止（未修改）" "$ifile"
    fi
    if ! mkdir -p "$P1_BACKUPS" 2>/dev/null; then audit_log "item-offline($itype:$iname)" "failed-backup-mkdir"; die "创建备份目录失败：$P1_BACKUPS" "ls -ld $P1_BACKUPS; df -h $P1_ROOT"; fi
    chmod 700 "$P1_BACKUPS" 2>/dev/null || true
    if ! bkdir="$(mktemp -d "$P1_BACKUPS/pre-item-offline-$itype-$iname-XXXXXX" 2>/dev/null)"; then
      audit_log "item-offline($itype:$iname)" "failed-backup-mkdir"
      die "创建下线备份目录失败：$P1_BACKUPS" "ls -ld $P1_BACKUPS; df -h $P1_ROOT"
    fi
    chmod 700 "$bkdir" 2>/dev/null || true
    if ! cp -a "$ifile" "$bkdir/$(basename "$ifile")" 2>/dev/null || ! cmp -s "$ifile" "$bkdir/$(basename "$ifile")"; then
      audit_log "item-offline($itype:$iname)" "failed-backup($ifile)"
      die "备份 $ifile 失败：$bkdir" "ls -ld $bkdir; df -h $P1_ROOT"
    fi
    evidence_add "item-offline:backup" "$bkdir"
    evidence_add_file "item-offline:before $(basename "$ifile")" "$ifile"
    evidence_add "item-offline:hash-before" "$(sha256sum "$ifile" 2>/dev/null || true)"
    log_ok "已备份 $ifile 到 $bkdir"
    item_rollback_needed=0; ITEM_ROLLBACK_OK=0
    item_rollback_restore() {
      local why="${1:-unknown}" ok=1 rr=0
      warn "正在回滚 $(basename "$ifile")（$why）：$bkdir"
      if ! cp -a "$bkdir/$(basename "$ifile")" "$ifile" 2>/dev/null || ! cmp -s "$bkdir/$(basename "$ifile")" "$ifile"; then ok=0; warn "恢复 $(basename "$ifile") 失败或与备份不一致"; fi
      if bash "$SCRIPT_DIR/deploy/render/render-config.sh" --apply --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR" >/dev/null 2>&1; then rr=1; else warn "回滚后重新渲染 targets 失败"; fi
      if [[ $ok -eq 1 && $rr -eq 1 ]]; then
        ITEM_ROLLBACK_OK=1
        audit_log "item-offline($itype:$iname)" "failed-restored($why)"
        evidence_add "item-offline:rollback" "restored=$why backup=$bkdir"
      elif [[ $ok -eq 1 && $rr -eq 0 ]]; then
        ITEM_ROLLBACK_OK=2
        audit_log "item-offline($itype:$iname)" "failed-restored-render-failed($why)" 1
        evidence_add "item-offline:rollback" "restored=$why render_failed=1 backup=$bkdir"
        warn "清单已恢复备份，但重新渲染 targets 失败（请修复 render-config 报错后重跑 apply）"
      else
        ITEM_ROLLBACK_OK=0
        audit_log "item-offline($itype:$iname)" "failed-rollback-incomplete($why:files_ok=$ok,render_ok=$rr)" 1
        evidence_fail "item-offline:rollback-incomplete" "why=$why files_ok=$ok render_ok=$rr backup=$bkdir"
        warn "回滚不完整：请手工从 $bkdir 恢复 $(basename "$ifile") 并执行 apply"
      fi
      return 0
    }
    trap 'if [[ ${item_rollback_needed:-0} -eq 1 ]]; then item_rollback_restore "unexpected-exit"; fi' EXIT
    trap 'item_rollback_needed=1; exit 130' INT
    trap 'item_rollback_needed=1; exit 143' TERM
    item_rollback_needed=1
    tsv_disable_line "$ifile" "$iline" "$ecol" "$expected_row"
    evidence_add_file "item-offline:after $(basename "$ifile")" "$ifile"
    evidence_add "item-offline:hash-after" "$(sha256sum "$ifile" 2>/dev/null || true)"
    set +e
    run_ev "item-offline render-config --apply" bash "$SCRIPT_DIR/deploy/render/render-config.sh" --apply --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR"
    item_apply_rc=$?
    set -e
    if [[ $item_apply_rc -ne 0 ]]; then
      item_rollback_restore "apply-failed"; item_rollback_needed=0; trap - EXIT INT TERM
      if [[ $ITEM_ROLLBACK_OK -eq 1 ]]; then die "下线失败：渲染/应用 targets 失败（$(basename "$ifile") 已恢复备份 $bkdir）" "查看上面输出与 $P1_EVIDENCE_FILE" "修复后重跑";
      elif [[ $ITEM_ROLLBACK_OK -eq 2 ]]; then die "下线失败：清单已恢复备份，但重新渲染 targets 失败（请修复 render-config 报错后重跑 apply）" "查看上面输出与 $P1_EVIDENCE_FILE; ls -l $bkdir" "修复后重跑";
      else die "下线失败且回滚不完整：请手工从备份 $bkdir 恢复 $(basename "$ifile") 并执行 apply" "查看上面输出与 $P1_EVIDENCE_FILE; ls -l $bkdir" "修复后重跑"; fi
    fi
    if [[ "$itype" == "jvm" ]] && { grep -Fq "\"app\":\"$iname\"" "$P1_PROM_TARGETS/jvm.json" 2>/dev/null || grep -Fq "\"app\":\"$iname\"" "$P1_PROM_TARGETS/jvm-health.json" 2>/dev/null; }; then
      item_rollback_restore "verify-target-still-present"; item_rollback_needed=0; trap - EXIT INT TERM
      if [[ $ITEM_ROLLBACK_OK -eq 1 ]]; then die "下线校验失败：jvm.json/jvm-health.json 仍包含 $iname（已恢复备份 $bkdir）" "cat $P1_PROM_TARGETS/jvm.json $P1_PROM_TARGETS/jvm-health.json" "检查 render-config 输出";
      elif [[ $ITEM_ROLLBACK_OK -eq 2 ]]; then die "下线校验失败：清单已恢复备份，但重新渲染 targets 失败（请修复 render-config 报错后重跑 apply）" "cat $P1_PROM_TARGETS/jvm.json $P1_PROM_TARGETS/jvm-health.json; ls -l $bkdir" "检查 render-config 输出";
      else die "下线校验失败且回滚不完整：请手工从备份 $bkdir 恢复 $(basename "$ifile") 并执行 apply" "ls -l $bkdir" "检查 render-config 输出"; fi
    fi
    if [[ "$itype" == "middleware" ]] && { grep -Fq "\"name\":\"$iname\"" "$P1_PROM_TARGETS/middleware.json" 2>/dev/null || grep -Fq "\"name\":\"$iname\"" "$P1_PROM_TARGETS/middleware-health.json" 2>/dev/null; }; then
      item_rollback_restore "verify-target-still-present"; item_rollback_needed=0; trap - EXIT INT TERM
      if [[ $ITEM_ROLLBACK_OK -eq 1 ]]; then die "下线校验失败：middleware.json/middleware-health.json 仍包含 $iname（已恢复备份 $bkdir）" "cat $P1_PROM_TARGETS/middleware.json $P1_PROM_TARGETS/middleware-health.json" "检查 render-config 输出";
      elif [[ $ITEM_ROLLBACK_OK -eq 2 ]]; then die "下线校验失败：清单已恢复备份，但重新渲染 targets 失败（请修复 render-config 报错后重跑 apply）" "cat $P1_PROM_TARGETS/middleware.json $P1_PROM_TARGETS/middleware-health.json; ls -l $bkdir" "检查 render-config 输出";
      else die "下线校验失败且回滚不完整：请手工从备份 $bkdir 恢复 $(basename "$ifile") 并执行 apply" "ls -l $bkdir" "检查 render-config 输出"; fi
    fi
    item_rollback_needed=0; trap - EXIT INT TERM
    evidence_add "item-offline:result" "type=$itype name=$iname disabled; backup=$bkdir; $(basename "$ifile") sha256=$(sha256sum "$ifile" 2>/dev/null | awk '{print $1}' || true)"
    evidence_ok "item-offline($itype:$iname) 完成，备份：$bkdir"
    log_ok "item-offline($itype:$iname) 完成，备份：$bkdir"
    audit_log "item-offline($itype:$iname)" "ok"
    ok "$itype 项 $iname 已下线（targets 30 秒内移除；备份：$bkdir）"
    if [[ "$itype" != "service" && -n "$ihost" && "$ihost" != "$lh" ]]; then
      say "下一步：目标主机 $ihost 的路由清理（监控主机不会远程改它）："
      say "  1) 监控主机导出该主机视图：sudo bash $P1_PKG_DIR/monitoring-ctl.sh inventory-export-view $ihost --out /tmp/inventory-view-$ihost.tar.gz"
      say "  2) 经堡垒机/运维平台传到 $ihost，执行：sudo bash $P1_PKG_DIR/monitoring-ctl.sh inventory-apply-view /tmp/inventory-view-$ihost.tar.gz"
      say "  3) 在 $ihost 执行：sudo bash $P1_PKG_DIR/monitoring-ctl.sh apply --host $ihost"
    elif [[ "$itype" == "service" ]]; then
      say "下一步：监控主机 apply 已生效；如需恢复，把 $(basename "$ifile") 对应行 enabled 改回 true 后重新 apply"
    fi
    ;;
  host-offline)
    need_installed
    if [[ ! -f "$P1_ENV_FILE" ]]; then
      P1_ROLE="unknown"; P1_HOST_NAME=""; export P1_ROLE P1_HOST_NAME
      audit_log "host-offline" "denied-env-missing" 1
      die "缺少环境配置：$P1_ENV_FILE（无法下线）" "ls -l $P1_ENV_FILE"
    fi
    lh="$(local_host_name || true)"
    if [[ -z "$lh" ]]; then
      P1_HOST_NAME=""; P1_ROLE="unknown"; export P1_ROLE P1_HOST_NAME
      audit_log "host-offline" "denied-local-host-missing" 1
      die "无法识别本机主机名，拒绝 host-offline（只能在监控主机执行）" "ip -4 -o addr show; cat $P1_INV_DIR/hosts.tsv; cat $P1_VERSION_FILE"
    fi
    P1_HOST_NAME="$lh"; export P1_HOST_NAME
    installed_role=""
    if [[ -f "$P1_VERSION_FILE" ]]; then
      installed_role="$(sed -nE 's/.*"role"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' "$P1_VERSION_FILE" | head -1)"
    fi
    if [[ "$installed_role" != "monitor" || ! -f "$P1_COMPOSE_FILE" ]]; then
      P1_ROLE="${installed_role:-unknown}"; export P1_ROLE
      audit_log "host-offline" "denied-installed-role($lh:${installed_role:-unknown})" 1
      die "host-offline 只能在监控主机（role=monitor）上执行；本机 $lh 安装角色=${installed_role:-未知} 或缺少监控栈（$P1_COMPOSE_FILE），非监控主机禁止调用（脚本位于安装包 monitoring-ctl.sh）" "cat $P1_VERSION_FILE; ls -l $P1_COMPOSE_FILE; cat $P1_INV_DIR/hosts.tsv" "请到监控主机上传安装包执行；本机可执行 inventory-export 导出单行 patch 或 inventory-apply-view 应用监控主机下发的本机视图"
    fi
    selfrow="$(awk -F'\t' -v n="$lh" '!/^#/ && $1==n && $7=="true"{print; exit}' "$P1_INV_DIR/hosts.tsv")"
    if [[ -z "$selfrow" ]]; then
      P1_ROLE="unknown"; export P1_ROLE
      audit_log "host-offline" "denied-local-host-missing($lh)" 1
      die "本机 $lh 不在 hosts.tsv 启用列表，拒绝 host-offline（只能在监控主机执行）" "$P1_INV_DIR/hosts.tsv" "只能在 role=monitor 的监控主机上调用本命令"
    fi
    IFS=$'\t' read -r _sn selfrole _sip _sgw _scn _ssan _sen _ <<< "$selfrow"
    P1_ROLE="$selfrole"; export P1_ROLE
    if [[ "$selfrole" != "monitor" ]]; then
      audit_log "host-offline" "denied-non-monitor($lh:$selfrole)" 1
      die "host-offline 只能在监控主机（role=monitor）上执行；本机 $lh 角色=$selfrole，非监控主机禁止调用（脚本位于安装包 monitoring-ctl.sh）" "cat $P1_INV_DIR/hosts.tsv" "请到监控主机上传安装包执行；本机可执行 inventory-export 导出单行 patch 或 inventory-apply-view 应用监控主机下发的本机视图"
    fi
    host_names=(); host_desc=()
    while IFS=$'\t' read -r n r ip gw cn san en _ || [[ -n "${n:-}" ]]; do
      [[ -z "${n:-}" || "$n" == \#* || "${en:-}" != "true" ]] && continue
      jc="$(awk -F'\t' -v h="$n" '!/^#/ && $2==h && $6=="true"{c++} END{print c+0}' "$P1_INV_DIR/jvm.tsv")"
      mc="$(awk -F'\t' -v h="$n" '!/^#/ && $2==h && $7=="true"{c++} END{print c+0}' "$P1_INV_DIR/middleware.tsv")"
      sc="$(awk -F'\t' -v h="$n" '!/^#/ && $4==h && $5=="true"{c++} END{print c+0}' "$P1_INV_DIR/services.tsv")"
      tags=""
      [[ "$r" == "monitor" ]] && tags+=" [监控主机-不可直接下线]"
      [[ "$n" == "${UI_PROXY_HOST:-}" ]] && tags+=" [UI_PROXY_HOST]"
      [[ -n "${PROBE_HOST:-}" && "$n" == "$PROBE_HOST" ]] && tags+=" [PROBE_HOST]"
      host_names+=("$n")
      host_desc+=("$(printf '%s  role=%s  ip=%s  jvm=%s middleware=%s services=%s%s' "$n" "$r" "$ip" "$jc" "$mc" "$sc" "$tags")")
    done < "$P1_INV_DIR/hosts.tsv"
    if [[ ${#host_names[@]} -eq 0 ]]; then
      audit_log "host-offline" "denied-no-enabled-hosts" 1
      die "hosts.tsv 中没有启用的主机" "$P1_INV_DIR/hosts.tsv"
    fi
    target=""
    for a in "${ARGS[@]}"; do
      if [[ "$a" == -* ]]; then
        audit_log "host-offline" "denied-bad-args($a)" 1
        die "host-offline 不支持参数：$a（支持 --dry-run/--yes 全局选项）" "monitoring-ctl.sh --help"
      fi
      if [[ -n "$target" ]]; then
        audit_log "host-offline($target)" "denied-extra-arg($a)" 1
        die "多余参数：$a（只能指定一个主机名）"
      fi
      target="$a"
    done
    if [[ -z "$target" ]]; then
      if [[ "$P1_YES" == "1" ]]; then
        audit_log "host-offline" "denied-missing-target-noninteractive" 1
        die "非交互模式（--yes）必须显式指定主机名：monitoring-ctl.sh host-offline <主机名> --yes" "可用主机：${host_names[*]}"
      fi
      say "请选择要下线的主机："
      for i in "${!host_names[@]}"; do say "  $((i+1))) ${host_desc[$i]}"; done
      say "  q) 取消"
      if ! read -r -p "  输入编号或主机名: " sel; then
        audit_log "host-offline" "cancelled-eof"
        die "已取消"
      fi
      case "$sel" in q|Q|"") audit_log "host-offline" "cancelled"; die "已取消" ;; esac
      if [[ "$sel" =~ ^[0-9]+$ ]] && (( sel >= 1 && sel <= ${#host_names[@]} )); then
        target="${host_names[$((sel-1))]}"
      else
        target="$sel"
      fi
    fi
    [[ "$target" =~ ^[A-Za-z0-9_-]+$ ]] || { audit_log "host-offline" "denied-invalid-target($target)"; die "主机名非法：$target"; }
    trow="$(awk -F'\t' -v n="$target" '!/^#/ && $1==n{print; exit}' "$P1_INV_DIR/hosts.tsv")"
    [[ -n "$trow" ]] || { audit_log "host-offline($target)" "denied-target-missing"; die "hosts.tsv 中找不到主机：$target" "$P1_INV_DIR/hosts.tsv"; }
    IFS=$'\t' read -r tname trole tip tgw tcn tsan ten _ <<< "$trow"
    [[ "$ten" == "true" ]] || { audit_log "host-offline($target)" "denied-already-disabled"; die "主机 $target 已经处于下线状态（enabled=$ten）" "$P1_INV_DIR/hosts.tsv"; }
    [[ "$trole" != "monitor" ]] || { audit_log "host-offline($target)" "denied-monitor-host"; die "不能直接下线监控主机 $target：请先按 docs/04 3.5 迁移监控主机，再下线旧监控主机" "cat $P1_INV_DIR/hosts.tsv"; }
    if [[ "$target" == "${UI_PROXY_HOST:-}" ]]; then
      audit_log "host-offline($target)" "denied-ui-proxy-host"
      die "主机 $target 是 UI_PROXY_HOST（页面反代来源/8443 入口）：请先迁移 8443 手工反代，把 prod.env 的 UI_PROXY_HOST 改为其他启用主机（并更新 MONITOR_BASE_URL）后重跑" "grep -n '^UI_PROXY_HOST=\\|^MONITOR_BASE_URL=' $P1_ENV_FILE"
    fi
    if [[ -n "${PROBE_HOST:-}" && "$target" == "$PROBE_HOST" ]]; then
      audit_log "host-offline($target)" "denied-probe-host"
      die "主机 $target 是 PROBE_HOST（外部探活主机）：请先把 prod.env 的 PROBE_HOST 改为其他启用主机或 none，并在新探活主机/监控主机 refresh 后重跑" "grep -n '^PROBE_HOST=' $P1_ENV_FILE"
    fi
    jvm_n="$(awk -F'\t' -v h="$target" '!/^#/ && $2==h && $6=="true"{c++} END{print c+0}' "$P1_INV_DIR/jvm.tsv")"
    mw_n="$(awk -F'\t' -v h="$target" '!/^#/ && $2==h && $7=="true"{c++} END{print c+0}' "$P1_INV_DIR/middleware.tsv")"
    svc_n="$(awk -F'\t' -v h="$target" '!/^#/ && $4==h && $5=="true"{c++} END{print c+0}' "$P1_INV_DIR/services.tsv")"
    jvm_rows="$(awk -F'\t' -v h="$target" '!/^#/ && $2==h && $6=="true"{printf "%s ", $1}' "$P1_INV_DIR/jvm.tsv")"
    mw_rows="$(awk -F'\t' -v h="$target" '!/^#/ && $2==h && $7=="true"{printf "%s ", $1}' "$P1_INV_DIR/middleware.tsv")"
    svc_rows="$(awk -F'\t' -v h="$target" '!/^#/ && $4==h && $5=="true"{printf "%s ", $2}' "$P1_INV_DIR/services.tsv")"
    svc_ip_warn="$(awk -F'\t' -v ip="$tip" 'BEGIN{gsub(/\./, "[.]", ip); re="(^|[^0-9])" ip "([^0-9]|$)"} !/^#/ && $5=="true" && $4=="" && $3 ~ re {printf "services.tsv:%d %s (%s host为空)\n", FNR, $2, $3}' "$P1_INV_DIR/services.tsv")"
    say ""
    say "  即将下线主机：$tname（role=$trole，ip=$tip）"
    say "  1) hosts.tsv：$tname enabled -> false"
    say "  2) jvm.tsv 禁用 $jvm_n 行：${jvm_rows:-无}"
    say "  3) middleware.tsv 禁用 $mw_n 行：${mw_rows:-无}"
    say "  4) services.tsv 禁用 $svc_n 行：${svc_rows:-无}"
    if [[ -n "$svc_ip_warn" ]]; then
      warn "以下 services.tsv 行 host 为空但 target 含本机 IP $tip，未自动禁用，请人工确认："
      while IFS= read -r line; do [[ -n "$line" ]] && warn "  $line"; done <<< "$svc_ip_warn"
    fi
    say "  5) 在监控主机执行 render-config --apply 更新 targets（file_sd 30 秒生效；无需重启 Prometheus）"
    if [[ "$P1_DRY_RUN" == "1" ]]; then
      say "  [DRY-RUN] 不修改任何文件（非监控主机安全拒绝除外）；如确认执行请去掉 --dry-run 后重跑"
      exit 0
    fi
    if [[ -n "$svc_ip_warn" && "$P1_YES" == "1" ]]; then
      audit_log "host-offline($target)" "denied-manual-confirm-required"
      die "存在 host 为空但 target 含 $tip 的 services.tsv 探测项；请先人工确认/修改 services.tsv 后交互执行（不要用 --yes）" "grep -n '$tip' $P1_INV_DIR/services.tsv"
    fi
    if [[ "$P1_YES" != "1" ]]; then
      confirm "确认下线 $target？" n || { audit_log "host-offline($target)" "cancelled"; die "已取消"; }
    fi
    if [[ "$P1_DRY_RUN" != "1" && ${EUID:-$(id -u)} -ne 0 ]]; then
      audit_log "host-offline($target)" "denied-need-root" 1
      need_root
    fi
    P1_ACTION="host-offline"; export P1_ACTION
    p1_lock
    p1_init_files; export P1_LOG_FILE P1_EVIDENCE_FILE
    audit_log "host-offline($target)" "start"
    evidence_add "host-offline:start" "target=$target role=$trole ip=$tip local_host=$lh"
    log_info "host-offline 开始：$target（$trole，$tip）"
    if ! mkdir -p "$P1_BACKUPS" 2>/dev/null; then
      audit_log "host-offline($target)" "failed-backup-mkdir"
      die "创建备份目录失败：$P1_BACKUPS" "ls -ld $P1_BACKUPS; df -h $P1_ROOT"
    fi
    chmod 700 "$P1_BACKUPS" 2>/dev/null || true
    if ! bkdir="$(mktemp -d "$P1_BACKUPS/pre-offline-$target-XXXXXX" 2>/dev/null)"; then
      audit_log "host-offline($target)" "failed-backup-mkdir"
      die "创建下线备份目录失败：$P1_BACKUPS" "ls -ld $P1_BACKUPS; df -h $P1_ROOT"
    fi
    chmod 700 "$bkdir" 2>/dev/null || true
    for f in hosts.tsv jvm.tsv middleware.tsv services.tsv; do
      if ! cp -a "$P1_INV_DIR/$f" "$bkdir/$f" 2>/dev/null || ! cmp -s "$P1_INV_DIR/$f" "$bkdir/$f"; then
        audit_log "host-offline($target)" "failed-backup($f)"
        die "备份 $f 失败：$bkdir" "ls -ld $bkdir; df -h $P1_ROOT"
      fi
    done
    evidence_add "host-offline:backup" "$bkdir"
    for f in hosts.tsv jvm.tsv middleware.tsv services.tsv; do
      evidence_add_file "host-offline:inventory-before $f" "$P1_INV_DIR/$f"
    done
    evidence_add "host-offline:inventory-hashes-before" "$(cd "$P1_INV_DIR" && sha256sum hosts.tsv jvm.tsv middleware.tsv services.tsv 2>/dev/null || true)"
    log_ok "已备份 inventory 到 $bkdir"
    offline_rollback_needed=0; OFFLINE_ROLLBACK_OK=0
    offline_rollback_restore() {
      local why="${1:-unknown}" ok=1 rr=0 f
      warn "正在回滚 inventory（$why）：$bkdir"
      for f in hosts.tsv jvm.tsv middleware.tsv services.tsv; do
        if ! cp -a "$bkdir/$f" "$P1_INV_DIR/$f" 2>/dev/null || ! cmp -s "$bkdir/$f" "$P1_INV_DIR/$f"; then
          ok=0; warn "恢复 $f 失败或与备份不一致"
        fi
      done
      if bash "$SCRIPT_DIR/deploy/render/render-config.sh" --apply --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR" >/dev/null 2>&1; then rr=1; else warn "回滚后重新渲染 targets 失败"; fi
      if [[ $ok -eq 1 && $rr -eq 1 ]]; then
        OFFLINE_ROLLBACK_OK=1
        audit_log "host-offline($target)" "failed-restored($why)"
        evidence_add "host-offline:rollback" "restored=$why backup=$bkdir"
      elif [[ $ok -eq 1 && $rr -eq 0 ]]; then
        OFFLINE_ROLLBACK_OK=2
        audit_log "host-offline($target)" "failed-restored-render-failed($why)" 1
        evidence_add "host-offline:rollback" "restored=$why render_failed=1 backup=$bkdir"
        warn "inventory 已恢复备份，但重新渲染 targets 失败（请修复 render-config 报错后重跑 apply）"
      else
        OFFLINE_ROLLBACK_OK=0
        audit_log "host-offline($target)" "failed-rollback-incomplete($why:files_ok=$ok,render_ok=$rr)" 1
        evidence_fail "host-offline:rollback-incomplete" "why=$why files_ok=$ok render_ok=$rr backup=$bkdir"
        warn "回滚不完整：请手工从 $bkdir 恢复 inventory 并执行 apply"
      fi
      return 0
    }
    trap 'if [[ ${offline_rollback_needed:-0} -eq 1 ]]; then offline_rollback_restore "unexpected-exit"; fi' EXIT
    trap 'offline_rollback_needed=1; exit 130' INT
    trap 'offline_rollback_needed=1; exit 143' TERM
    offline_rollback_needed=1
    tsv_set_field "$P1_INV_DIR/hosts.tsv" 1 "$target" 7 false
    while IFS= read -r app; do [[ -n "$app" ]] && tsv_set_field "$P1_INV_DIR/jvm.tsv" 1 "$app" 6 false 2 "$target"; done < <(awk -F'\t' -v h="$target" '!/^#/ && $2==h && $6=="true"{print $1}' "$P1_INV_DIR/jvm.tsv")
    while IFS= read -r name; do [[ -n "$name" ]] && tsv_set_field "$P1_INV_DIR/middleware.tsv" 1 "$name" 7 false 2 "$target"; done < <(awk -F'\t' -v h="$target" '!/^#/ && $2==h && $7=="true"{print $1}' "$P1_INV_DIR/middleware.tsv")
    tsv_disable_services_for_host "$P1_INV_DIR/services.tsv" "$target"
    for f in hosts.tsv jvm.tsv middleware.tsv services.tsv; do
      evidence_add_file "host-offline:inventory-after $f" "$P1_INV_DIR/$f"
    done
    evidence_add "host-offline:inventory-hashes-after" "$(cd "$P1_INV_DIR" && sha256sum hosts.tsv jvm.tsv middleware.tsv services.tsv 2>/dev/null || true)"
    set +e
    run_ev "host-offline render-config --apply" bash "$SCRIPT_DIR/deploy/render/render-config.sh" --apply --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR"
    host_apply_rc=$?
    set -e
    if [[ $host_apply_rc -ne 0 ]]; then
      offline_rollback_restore "apply-failed"; offline_rollback_needed=0; trap - EXIT INT TERM
      if [[ $OFFLINE_ROLLBACK_OK -eq 1 ]]; then
        die "下线失败：渲染/应用 targets 失败（inventory 已恢复备份 $bkdir）" "查看上面输出与 $P1_EVIDENCE_FILE" "修复后重跑"
      elif [[ $OFFLINE_ROLLBACK_OK -eq 2 ]]; then
        die "下线失败：inventory 已恢复备份，但重新渲染 targets 失败（请修复 render-config 报错后重跑 apply）" "查看上面输出与 $P1_EVIDENCE_FILE; ls -l $bkdir" "修复后重跑"
      else
        die "下线失败且回滚不完整：请手工从备份 $bkdir 恢复 inventory 并执行 apply" "查看上面输出与 $P1_EVIDENCE_FILE; ls -l $bkdir" "修复后重跑"
      fi
    fi
    if grep -Fq "\"$tip:$tgw\"" "$P1_PROM_TARGETS/node.json" 2>/dev/null; then
      offline_rollback_restore "verify-targets-still-present"; offline_rollback_needed=0; trap - EXIT INT TERM
      if [[ $OFFLINE_ROLLBACK_OK -eq 1 ]]; then
        die "下线校验失败：node.json 仍包含 $tip:$tgw（inventory 已恢复备份 $bkdir）" "cat $P1_PROM_TARGETS/node.json" "检查 render-config 输出"
      elif [[ $OFFLINE_ROLLBACK_OK -eq 2 ]]; then
        die "下线校验失败：inventory 已恢复备份，但重新渲染 targets 失败（请修复 render-config 报错后重跑 apply）" "cat $P1_PROM_TARGETS/node.json; ls -l $bkdir" "检查 render-config 输出"
      else
        die "下线校验失败且回滚不完整：请手工从备份 $bkdir 恢复 inventory 并执行 apply" "cat $P1_PROM_TARGETS/node.json; ls -l $bkdir" "检查 render-config 输出"
      fi
    fi
    offline_rollback_needed=0; trap - EXIT INT TERM
    evidence_add_file "host-offline:targets-node" "$P1_PROM_TARGETS/node.json"
    evidence_add "host-offline:result" "target=$target disabled; backup=$bkdir; node.json sha256=$(sha256sum "$P1_PROM_TARGETS/node.json" 2>/dev/null | awk '{print $1}' || true)"
    evidence_ok "host-offline($target) 完成，备份：$bkdir"
    log_ok "host-offline($target) 完成，备份：$bkdir"
    audit_log "host-offline($target)" "ok"
    ok "主机 $target 已逻辑下线（targets 30 秒内移除，相关告警随后恢复）"
    say "下一步："
    say "  1) 若该主机仍在线只是临时下线：无需在 $target 操作；恢复时把 hosts.tsv 及 jvm/middleware/services 对应行 enabled 改回 true 后，在监控主机执行 apply"
    say "  2) 若永久退服：把安装包上传到 $target，执行 sudo bash uninstall.sh --dry-run 后再 sudo bash uninstall.sh（服务器上不保留 uninstall.sh）"
    say "  3) 若目标主机仍在线并需要更新其本地视图：监控主机执行 inventory-export-view $target --out /tmp/inventory-view-$target.tar.gz，经堡垒机传到 $target 后执行 inventory-apply-view /tmp/inventory-view-$target.tar.gz"
    say "  4) 清理证书机 /opt/monitoring/ca/inventory/hosts.tsv 与上传包 deploy/inventory/ 中的 $target 行，避免后续重签；备份在 $bkdir"
    ;;
  inventory-export)
    need_installed
    [[ ${#ARGS[@]} -eq 2 ]] || die "用法：monitoring-ctl.sh inventory-export <jvm|middleware|service> <名称>" "例：inventory-export jvm gateway > /tmp/patch-jvm-gateway.tsv"
    etype="${ARGS[0]}"; ename="${ARGS[1]}"
    case "$etype" in jvm|middleware|service) ;; services) etype="service" ;; *) die "类型只能是 jvm | middleware | service：$etype";; esac
    [[ "$ename" =~ ^[A-Za-z0-9_-]+$ ]] || die "名称非法：$ename"
    case "$etype" in
      jvm) efile="$P1_INV_DIR/jvm.tsv"; keycol=1 ;;
      middleware) efile="$P1_INV_DIR/middleware.tsv"; keycol=1 ;;
      service) efile="$P1_INV_DIR/services.tsv"; keycol=2 ;;
    esac
    [[ -f "$efile" ]] || die "清单不存在：$efile" "ls -l $P1_INV_DIR"
    matches="$(awk -F'\t' -v kc="$keycol" -v n="$ename" '!/^#/ && $kc==n{print $0}' "$efile")"
    [[ -n "$matches" ]] || die "$etype 清单中找不到：$ename" "$efile"
    cnt="$(printf '%s\n' "$matches" | grep -c . || true)"
    [[ "$cnt" -eq 1 ]] || die "$etype 清单中存在多个同名行（$cnt 条）：$ename，请先在本地整理为唯一行" "$efile"
    printf '%s\n' "$matches"
    ;;
  inventory-merge)
    need_installed
    if [[ ! -f "$P1_ENV_FILE" ]]; then P1_ROLE="unknown"; P1_HOST_NAME=""; export P1_ROLE P1_HOST_NAME; audit_log "inventory-merge" "denied-env-missing" 1; die "缺少环境配置：$P1_ENV_FILE"; fi
    lh="$(local_host_name || true)"
    if [[ -z "$lh" ]]; then P1_ROLE="unknown"; P1_HOST_NAME=""; export P1_ROLE P1_HOST_NAME; audit_log "inventory-merge" "denied-local-host-missing" 1; die "无法识别本机主机名，拒绝 inventory-merge（只能在监控主机执行）" "ip -4 -o addr show; cat $P1_INV_DIR/hosts.tsv"; fi
    P1_HOST_NAME="$lh"; export P1_HOST_NAME
    installed_role=""; [[ -f "$P1_VERSION_FILE" ]] && installed_role="$(sed -nE 's/.*"role"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' "$P1_VERSION_FILE" | head -1)"
    if [[ "$installed_role" != "monitor" || ! -f "$P1_COMPOSE_FILE" ]]; then
      P1_ROLE="${installed_role:-unknown}"; export P1_ROLE
      audit_log "inventory-merge" "denied-installed-role($lh:${installed_role:-unknown})" 1
      die "inventory-merge 只能在监控主机（role=monitor）上执行；本机 $lh 安装角色=${installed_role:-未知}，非监控主机禁止调用" "cat $P1_VERSION_FILE; ls -l $P1_COMPOSE_FILE"
    fi
    selfrow="$(awk -F'\t' -v n="$lh" '!/^#/ && $1==n && $7=="true"{print; exit}' "$P1_INV_DIR/hosts.tsv")"
    if [[ -z "$selfrow" ]]; then P1_ROLE="unknown"; export P1_ROLE; audit_log "inventory-merge" "denied-local-host-missing($lh)" 1; die "本机 $lh 不在 hosts.tsv 启用列表，拒绝 inventory-merge" "$P1_INV_DIR/hosts.tsv"; fi
    IFS=$'\t' read -r _sn selfrole _sip _sgw _scn _ssan _sen _ <<< "$selfrow"
    P1_ROLE="$selfrole"; export P1_ROLE
    if [[ "$selfrole" != "monitor" ]]; then audit_log "inventory-merge" "denied-non-monitor($lh:$selfrole)" 1; die "inventory-merge 只能在监控主机（role=monitor）上执行；本机 $lh 角色=$selfrole" "cat $P1_INV_DIR/hosts.tsv"; fi
    mtype=""; mfile=""; mreplace=0
    for a in "${ARGS[@]}"; do
      case "$a" in
        --replace) mreplace=1 ;;
        -*) audit_log "inventory-merge" "denied-bad-args($a)" 1; die "inventory-merge 不支持参数：$a" "用法：inventory-merge <jvm|middleware|service> <patch文件> [--replace]" ;;
        *) if [[ -z "$mtype" ]]; then mtype="$a"; elif [[ -z "$mfile" ]]; then mfile="$a"; else audit_log "inventory-merge" "denied-extra-arg($a)" 1; die "多余参数：$a"; fi ;;
      esac
    done
    [[ -n "$mtype" && -n "$mfile" ]] || die "用法：monitoring-ctl.sh inventory-merge <jvm|middleware|service> <patch文件> [--replace]"
    case "$mtype" in jvm|middleware|service) ;; services) mtype="service" ;; *) audit_log "inventory-merge" "denied-invalid-type($mtype)" 1; die "类型只能是 jvm | middleware | service：$mtype";; esac
    [[ -f "$mfile" && ! -L "$mfile" ]] || die "patch 文件必须是普通文件（不能是符号链接）：$mfile" "ls -l $mfile"
    mapfile -t _prows < <(sed 's/\r$//' "$mfile" | awk '!/^#/ && $0 !~ /^[[:space:]]*$/ {print}')
    [[ ${#_prows[@]} -eq 1 ]] || die "patch 文件必须恰好包含 1 行数据（当前 ${#_prows[@]} 行）：$mfile" "inventory-export <类型> <名称> > patch.tsv"
    prow="${_prows[0]}"
    case "$mtype" in
      jvm) efile="$P1_INV_DIR/jvm.tsv"; pkey="$(awk -F'\t' '{print $1}' <<< "$prow")"; phost="$(awk -F'\t' '{print $2}' <<< "$prow")"; pjob="" ;;
      middleware) efile="$P1_INV_DIR/middleware.tsv"; pkey="$(awk -F'\t' '{print $1}' <<< "$prow")"; phost="$(awk -F'\t' '{print $2}' <<< "$prow")"; pjob="" ;;
      service) efile="$P1_INV_DIR/services.tsv"; pkey="$(awk -F'\t' '{print $2}' <<< "$prow")"; phost="$(awk -F'\t' '{print $4}' <<< "$prow")"; pjob="$(awk -F'\t' '{print $1}' <<< "$prow")" ;;
    esac
    [[ "$pkey" =~ ^[A-Za-z0-9_-]+$ ]] || die "patch 主键非法：$pkey" "$mfile"
    if [[ "$mtype" == "service" ]]; then
      existing="$(awk -F'\t' -v j="$pjob" -v n="$pkey" '!/^#/ && $1==j && $2==n{print $0}' "$efile")"
    else
      existing="$(awk -F'\t' -v n="$pkey" '!/^#/ && $1==n{print $0}' "$efile")"
    fi
    if [[ -n "$existing" && "$existing" == "$prow" ]]; then
      info "patch 与监控主机现有行完全一致（$mtype/$pkey），无需修改"
      exit 0
    fi
    if [[ -n "$existing" && "$mreplace" -ne 1 ]]; then
      audit_log "inventory-merge($mtype:$pkey)" "denied-conflict"
      printf '  现有行：%s\n  patch 行：%s\n' "$existing" "$prow" >&2
      die "$mtype/$pkey 在监控主机已存在且内容不同；确认覆盖请加 --replace" "$efile"
    fi
    merge_tmp="$(mktemp -d /tmp/phase1-merge.XXXXXX)" || die "创建临时目录失败" "df -h /tmp"
    trap 'rm -rf "$merge_tmp"' EXIT
    for f in hosts.tsv jvm.tsv middleware.tsv services.tsv; do cp -a "$P1_INV_DIR/$f" "$merge_tmp/$f" || die "准备合并临时目录失败：$f"; done
    mfile_tmp="$merge_tmp/$(basename "$efile")"
    tmpf="$(mktemp "$merge_tmp/.merged.XXXXXX")" || die "创建临时文件失败" "df -h /tmp"
    if [[ "$mtype" == "service" ]]; then
      awk -F'\t' -v j="$pjob" -v n="$pkey" -v prow="$prow" 'BEGIN{OFS="\t"} /^#/ {print $0; next} $1==j && $2==n {next} {print $0} END{print prow}' "$mfile_tmp" > "$tmpf" || die "生成合并清单失败"
    else
      awk -F'\t' -v n="$pkey" -v prow="$prow" 'BEGIN{OFS="\t"} /^#/ {print $0; next} $1==n {next} {print $0} END{print prow}' "$mfile_tmp" > "$tmpf" || die "生成合并清单失败"
    fi
    mv -f "$tmpf" "$mfile_tmp" || die "生成合并清单失败" "df -h $merge_tmp"
    if ! merge_out="$(bash "$SCRIPT_DIR/deploy/render/render-config.sh" --dry-run --root "$P1_ROOT" --inventory-dir "$merge_tmp" 2>&1)"; then
      printf '%s\n' "$merge_out" | tail -20 >&2
      audit_log "inventory-merge($mtype:$pkey)" "denied-invalid-patch"
      die "patch 校验失败（未修改监控主机 inventory）：$mtype/$pkey" "按上面清单校验报错修正 patch" "重新导出/编辑 patch 后重试"
    fi
    if [[ "$P1_DRY_RUN" == "1" ]]; then
      say "  [DRY-RUN] 将在监控主机合并 $mtype/$pkey（$([[ -n "$existing" ]] && echo 替换 || echo 新增)）；不修改任何文件"
      exit 0
    fi
    if [[ "$P1_YES" != "1" ]]; then
      confirm "确认将 $mtype/$pkey 合并到监控主机 inventory？" n || { audit_log "inventory-merge($mtype:$pkey)" "cancelled"; die "已取消"; }
    fi
    if [[ ${EUID:-$(id -u)} -ne 0 ]]; then audit_log "inventory-merge($mtype:$pkey)" "denied-need-root" 1; need_root; fi
    P1_ACTION="inventory-merge"; export P1_ACTION
    p1_lock
    p1_init_files; export P1_LOG_FILE P1_EVIDENCE_FILE
    audit_log "inventory-merge($mtype:$pkey)" "start"
    evidence_add "inventory-merge:start" "type=$mtype key=$pkey host=${phost:-none} replace=$mreplace patch_file=$mfile"
    if ! mkdir -p "$P1_BACKUPS" 2>/dev/null; then audit_log "inventory-merge($mtype:$pkey)" "failed-backup-mkdir"; die "创建备份目录失败：$P1_BACKUPS"; fi
    chmod 700 "$P1_BACKUPS" 2>/dev/null || true
    if ! bkdir="$(mktemp -d "$P1_BACKUPS/pre-inventory-merge-$mtype-$pkey-XXXXXX" 2>/dev/null)"; then audit_log "inventory-merge($mtype:$pkey)" "failed-backup-mkdir"; die "创建备份目录失败：$P1_BACKUPS"; fi
    chmod 700 "$bkdir" 2>/dev/null || true
    if ! cp -a "$efile" "$bkdir/$(basename "$efile")" 2>/dev/null || ! cmp -s "$efile" "$bkdir/$(basename "$efile")"; then audit_log "inventory-merge($mtype:$pkey)" "failed-backup"; die "备份 $(basename "$efile") 失败：$bkdir"; fi
    evidence_add_file "inventory-merge:before $(basename "$efile")" "$efile"
    evidence_add "inventory-merge:patch" "$prow"
    merge_rollback_needed=0; MERGE_ROLLBACK_OK=0
    merge_rollback_restore() {
      local why="${1:-unknown}" ok=1 rr=0
      warn "正在回滚 $(basename "$efile")（$why）：$bkdir"
      if ! cp -a "$bkdir/$(basename "$efile")" "$efile" 2>/dev/null || ! cmp -s "$bkdir/$(basename "$efile")" "$efile"; then ok=0; warn "恢复 $(basename "$efile") 失败或与备份不一致"; fi
      if bash "$SCRIPT_DIR/deploy/render/render-config.sh" --apply --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR" >/dev/null 2>&1; then rr=1; else warn "回滚后重新渲染 targets 失败"; fi
      if [[ $ok -eq 1 && $rr -eq 1 ]]; then
        MERGE_ROLLBACK_OK=1; audit_log "inventory-merge($mtype:$pkey)" "failed-restored($why)"; evidence_add "inventory-merge:rollback" "restored=$why backup=$bkdir"
      elif [[ $ok -eq 1 && $rr -eq 0 ]]; then
        MERGE_ROLLBACK_OK=2; audit_log "inventory-merge($mtype:$pkey)" "failed-restored-render-failed($why)" 1; evidence_add "inventory-merge:rollback" "restored=$why render_failed=1 backup=$bkdir"; warn "清单已恢复备份，但重新渲染 targets 失败（请修复 render-config 报错后重跑 apply）"
      else
        MERGE_ROLLBACK_OK=0; audit_log "inventory-merge($mtype:$pkey)" "failed-rollback-incomplete($why:files_ok=$ok,render_ok=$rr)" 1; evidence_fail "inventory-merge:rollback-incomplete" "why=$why files_ok=$ok render_ok=$rr backup=$bkdir"; warn "回滚不完整：请手工从 $bkdir 恢复 $(basename "$efile") 并执行 apply"
      fi
      return 0
    }
    trap 'if [[ ${merge_rollback_needed:-0} -eq 1 ]]; then merge_rollback_restore "unexpected-exit"; fi; rm -rf "${merge_tmp:-}"' EXIT
    trap 'merge_rollback_needed=1; exit 130' INT
    trap 'merge_rollback_needed=1; exit 143' TERM
    merge_rollback_needed=1
    real_tmp="$(mktemp "$(dirname "$efile")/.tsv.XXXXXX")" || die "创建临时文件失败：$(dirname "$efile")"
    chmod --reference="$efile" "$real_tmp" 2>/dev/null || chmod 644 "$real_tmp"
    cp -a "$mfile_tmp" "$real_tmp" || { rm -f "$real_tmp"; die "写入合并清单失败"; }
    mv -f "$real_tmp" "$efile" || { rm -f "$real_tmp"; die "替换清单失败：$efile"; }
    evidence_add_file "inventory-merge:after $(basename "$efile")" "$efile"
    set +e
    run_ev "inventory-merge render-config --apply" bash "$SCRIPT_DIR/deploy/render/render-config.sh" --apply --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR"
    merge_apply_rc=$?
    set -e
    if [[ $merge_apply_rc -ne 0 ]]; then
      merge_rollback_restore "apply-failed"; merge_rollback_needed=0; trap 'rm -rf "${merge_tmp:-}"' EXIT
      if [[ $MERGE_ROLLBACK_OK -eq 1 ]]; then die "合并失败：渲染/应用 targets 失败（inventory 已恢复备份 $bkdir）" "查看上面输出与 $P1_EVIDENCE_FILE" "修复后重跑";
      elif [[ $MERGE_ROLLBACK_OK -eq 2 ]]; then die "合并失败：inventory 已恢复备份，但重新渲染 targets 失败（请修复 render-config 报错后重跑 apply）" "查看上面输出与 $P1_EVIDENCE_FILE; ls -l $bkdir" "修复后重跑";
      else die "合并失败且回滚不完整：请手工从备份 $bkdir 恢复 inventory 并执行 apply" "查看上面输出与 $P1_EVIDENCE_FILE; ls -l $bkdir" "修复后重跑"; fi
    fi
    merge_rollback_needed=0; trap 'rm -rf "${merge_tmp:-}"' EXIT
    evidence_add "inventory-merge:result" "type=$mtype key=$pkey host=${phost:-none} backup=$bkdir"
    evidence_ok "inventory-merge($mtype:$pkey) 完成，备份：$bkdir"
    log_ok "inventory-merge($mtype:$pkey) 完成，备份：$bkdir"
    audit_log "inventory-merge($mtype:$pkey)" "ok"
    ok "已将 $mtype/$pkey 合并到监控主机 inventory（$([[ -n "$existing" ]] && echo 替换 || echo 新增)；targets 30 秒内生效）"
    if [[ "$mtype" != "service" && -n "$phost" && "$phost" != "$lh" ]]; then
      say "下一步：目标主机 $phost 的路由同步（手动方案，不经 SSH）："
      say "  1) 监控主机导出该主机视图：sudo bash $P1_PKG_DIR/monitoring-ctl.sh inventory-export-view $phost --out /tmp/inventory-view-$phost.tar.gz"
      say "  2) 经堡垒机/运维平台把文件传到 $phost，执行：sudo bash $P1_PKG_DIR/monitoring-ctl.sh inventory-apply-view /tmp/inventory-view-$phost.tar.gz"
      say "  3) 在 $phost 执行：sudo bash $P1_PKG_DIR/monitoring-ctl.sh apply --host $phost"
    fi
    ;;
  inventory-export-view)
    need_installed
    if [[ ! -f "$P1_ENV_FILE" ]]; then P1_ROLE="unknown"; P1_HOST_NAME=""; export P1_ROLE P1_HOST_NAME; audit_log "inventory-export-view" "denied-env-missing" 1; die "缺少环境配置：$P1_ENV_FILE"; fi
    lh="$(local_host_name || true)"
    if [[ -z "$lh" ]]; then P1_ROLE="unknown"; P1_HOST_NAME=""; export P1_ROLE P1_HOST_NAME; audit_log "inventory-export-view" "denied-local-host-missing" 1; die "无法识别本机主机名，拒绝 inventory-export-view（只能在监控主机执行）"; fi
    P1_HOST_NAME="$lh"; export P1_HOST_NAME
    installed_role=""; [[ -f "$P1_VERSION_FILE" ]] && installed_role="$(sed -nE 's/.*"role"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' "$P1_VERSION_FILE" | head -1)"
    if [[ "$installed_role" != "monitor" || ! -f "$P1_COMPOSE_FILE" ]]; then P1_ROLE="${installed_role:-unknown}"; export P1_ROLE; audit_log "inventory-export-view" "denied-installed-role($lh:${installed_role:-unknown})" 1; die "inventory-export-view 只能在监控主机（role=monitor）上执行"; fi
    selfrow="$(awk -F'\t' -v n="$lh" '!/^#/ && $1==n && $7=="true"{print; exit}' "$P1_INV_DIR/hosts.tsv")"
    [[ -n "$selfrow" ]] || { P1_ROLE="unknown"; export P1_ROLE; audit_log "inventory-export-view" "denied-local-host-missing($lh)" 1; die "本机 $lh 不在 hosts.tsv 启用列表"; }
    IFS=$'\t' read -r _sn selfrole _sip _sgw _scn _ssan _sen _ <<< "$selfrow"
    P1_ROLE="$selfrole"; export P1_ROLE
    if [[ "$selfrole" != "monitor" ]]; then audit_log "inventory-export-view" "denied-non-monitor($lh:$selfrole)" 1; die "inventory-export-view 只能在监控主机（role=monitor）上执行"; fi
    vhost=""; vout=""
    i=0
    while [[ $i -lt ${#ARGS[@]} ]]; do
      a="${ARGS[$i]}"
      case "$a" in
        --out) i=$((i+1)); [[ $i -lt ${#ARGS[@]} ]] || die "--out 缺少取值"; vout="${ARGS[$i]}" ;;
        -*) audit_log "inventory-export-view" "denied-bad-args($a)" 1; die "inventory-export-view 不支持参数：$a";;
        *) if [[ -z "$vhost" ]]; then vhost="$a"; else die "多余参数：$a"; fi ;;
      esac
      i=$((i+1))
    done
    [[ -n "$vhost" && "$vhost" =~ ^[A-Za-z0-9_-]+$ ]] || die "用法：monitoring-ctl.sh inventory-export-view <主机名> [--out <文件>]"
    vrow="$(awk -F'\t' -v n="$vhost" '!/^#/ && $1==n{print; exit}' "$P1_INV_DIR/hosts.tsv")"
    [[ -n "$vrow" ]] || die "hosts.tsv 中找不到主机：$vhost" "$P1_INV_DIR/hosts.tsv"
    [[ -n "$vout" ]] || vout="/tmp/inventory-view-$vhost.tar.gz"
    outdir="$(dirname "$vout")"
    [[ -d "$outdir" ]] || die "输出目录不存在：$outdir" "mkdir -p $outdir"
    if [[ "$P1_DRY_RUN" == "1" ]]; then
      plan "导出 $vhost 的本机视图到 $vout（hosts/jvm/middleware/services 仅保留该主机行 + view-meta.txt）"
      exit 0
    fi
    viewtmp="$(mktemp -d /tmp/phase1-view.XXXXXX)" || die "创建临时目录失败" "df -h /tmp"
    trap 'rm -rf "$viewtmp"' EXIT
    for spec in "hosts.tsv:1" "jvm.tsv:2" "middleware.tsv:2" "services.tsv:4"; do
      vf="${spec%%:*}"; vc="${spec##*:}"
      awk -F'\t' -v c="$vc" -v h="$vhost" 'BEGIN{OFS="\t"} /^#/ || $0=="" {print $0; next} $c==h {print $0}' "$P1_INV_DIR/$vf" > "$viewtmp/$vf" || die "生成视图文件失败：$vf"
    done
    vcount="$(awk '!/^#/ && $0!=""{c++} END{print c+0}' "$viewtmp/hosts.tsv")"
    [[ "$vcount" -eq 1 ]] || die "生成 $vhost 视图失败：hosts.tsv 中匹配到 $vcount 行" "$P1_INV_DIR/hosts.tsv"
    {
      printf 'host=%s\n' "$vhost"
      printf 'source_monitor=%s\n' "$lh"
      printf 'generated_at=%s\n' "$(date '+%F %T')"
      for vf in hosts.tsv jvm.tsv middleware.tsv services.tsv; do
        printf '%s sha256=%s\n' "$vf" "$(sha256sum "$viewtmp/$vf" | awk '{print $1}')"
      done
    } > "$viewtmp/view-meta.txt"
    vtmp="$(mktemp "$outdir/.inventory-view.XXXXXX")" || die "创建临时输出文件失败：$outdir" "df -h $outdir"
    if ! ( umask 077; tar czf "$vtmp" -C "$viewtmp" . ); then rm -f "$vtmp"; die "打包视图失败：$vout"; fi
    chmod 600 "$vtmp" 2>/dev/null || true
    mv -f "$vtmp" "$vout" || { rm -f "$vtmp"; die "写入视图文件失败：$vout"; }
    audit_log "inventory-export-view($vhost)" "ok"
    ok "已导出 $vhost 的本机视图：$vout（600；请通过堡垒机/运维平台传输）"
    ;;
  inventory-apply-view)
    need_installed
    lh="$(local_host_name || true)"
    [[ -n "$lh" ]] || { P1_ROLE="unknown"; P1_HOST_NAME=""; export P1_ROLE P1_HOST_NAME; audit_log "inventory-apply-view" "denied-local-host-missing" 1; die "无法识别本机主机名，拒绝 inventory-apply-view"; }
    P1_HOST_NAME="$lh"; export P1_HOST_NAME
    installed_role=""; [[ -f "$P1_VERSION_FILE" ]] && installed_role="$(sed -nE 's/.*"role"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' "$P1_VERSION_FILE" | head -1)"
    if [[ "$installed_role" == "monitor" || -f "$P1_COMPOSE_FILE" ]]; then
      P1_ROLE="${installed_role:-monitor}"; export P1_ROLE
      audit_log "inventory-apply-view" "denied-monitor-host($lh)" 1
      die "监控主机不能应用 host view（会覆盖全局 inventory）；监控主机请用 inventory-merge 单行合并" "cat $P1_VERSION_FILE; ls -l $P1_COMPOSE_FILE"
    fi
    P1_ROLE="${installed_role:-host}"; export P1_ROLE
    [[ ${#ARGS[@]} -eq 1 ]] || die "用法：monitoring-ctl.sh inventory-apply-view <view.tar.gz>" "例：inventory-apply-view /tmp/inventory-view-server1.tar.gz"
    vfile="${ARGS[0]}"
    [[ "$vfile" != -* ]] || die "inventory-apply-view 不支持参数：$vfile"
    [[ -f "$vfile" && ! -L "$vfile" ]] || die "view 文件必须是普通文件（不能是符号链接）：$vfile" "ls -l $vfile"
    vowner="$(stat -c '%u' "$vfile" 2>/dev/null || true)"
    [[ "$vowner" == "0" ]] || die "view 文件属主必须是 root（当前 uid=${vowner:-未知}）：$vfile" "ls -l $vfile" "请由 root 通过堡垒机/运维平台复制后再执行"
    if tar tzf "$vfile" 2>/dev/null | grep -Eq '(^/|(^|/)\.\.(/|$))'; then die "view 包包含非法路径（绝对路径或 ..）：$vfile" "tar tzf $vfile"; fi
    if tar tvzf "$vfile" 2>/dev/null | grep -q '^l'; then die "view 包不允许包含符号链接：$vfile" "tar tvzf $vfile"; fi
    extmp="$(mktemp -d /tmp/phase1-view-apply.XXXXXX)" || die "创建临时目录失败" "df -h /tmp"
    trap 'rm -rf "$extmp"' EXIT
    tar xzf "$vfile" -C "$extmp" || die "解压 view 包失败：$vfile" "tar tzf $vfile"
    for vf in hosts.tsv jvm.tsv middleware.tsv services.tsv; do [[ -f "$extmp/$vf" && ! -L "$extmp/$vf" ]] || die "view 包缺少 $vf 或为符号链接：$vfile" "tar tvzf $vfile"; done
    if [[ -f "$extmp/view-meta.txt" ]]; then
      vmeta_host="$(sed -n 's/^host=//p' "$extmp/view-meta.txt" | head -1)"
      [[ -z "$vmeta_host" || "$vmeta_host" == "$lh" ]] || die "view 包属于主机 $vmeta_host，与本机 $lh 不匹配" "cat $extmp/view-meta.txt"
    fi
    hcount="$(awk -F'\t' -v h="$lh" '!/^#/ && $0!=""{c++; if ($1!=h) bad=1} END{if (bad) exit 2; print c+0}' "$extmp/hosts.tsv")" || die "view hosts.tsv 含非本机 $lh 行或格式非法" "$extmp/hosts.tsv"
    [[ "$hcount" -eq 1 ]] || die "view hosts.tsv 必须恰好包含本机 $lh 一行（当前 $hcount 行）" "$extmp/hosts.tsv"
    for spec in "jvm.tsv:2" "middleware.tsv:2" "services.tsv:4"; do
      vf="${spec%%:*}"; vc="${spec##*:}"
      if ! awk -F'\t' -v c="$vc" -v h="$lh" '!/^#/ && $0!="" && $c!=h{bad=1} END{exit (bad?2:0)}' "$extmp/$vf"; then
        die "view $vf 包含非本机 $lh 的行，拒绝应用（host view 只能包含本机行）" "$extmp/$vf"
      fi
    done
    vrow_new="$(awk -F'\t' '!/^#/ && $0!=""{print; exit}' "$extmp/hosts.tsv")"
    IFS=$'\t' read -r _vn _vr _vip _vgw _vcn _vsan _ven _ <<< "$vrow_new"
    if [[ "$P1_DRY_RUN" == "1" ]]; then
      say "  [DRY-RUN] 将应用主机 $lh 的 host view（enabled=$_ven）：备份当前 inventory 后替换本机视图；不修改任何文件"
      exit 0
    fi
    if [[ "$P1_YES" != "1" ]]; then
      confirm "确认将主机 $lh 的 host view 应用到本机 inventory（当前 enabled=$_ven）？" n || { audit_log "inventory-apply-view($lh)" "cancelled"; die "已取消"; }
    fi
    if [[ ${EUID:-$(id -u)} -ne 0 ]]; then audit_log "inventory-apply-view($lh)" "denied-need-root" 1; need_root; fi
    P1_ACTION="inventory-apply-view"; export P1_ACTION
    p1_lock
    p1_init_files; export P1_LOG_FILE P1_EVIDENCE_FILE
    audit_log "inventory-apply-view($lh)" "start"
    evidence_add "inventory-apply-view:start" "host=$lh enabled=$_ven source_view=$vfile"
    if ! mkdir -p "$P1_BACKUPS" 2>/dev/null; then audit_log "inventory-apply-view($lh)" "failed-backup-mkdir"; die "创建备份目录失败：$P1_BACKUPS"; fi
    chmod 700 "$P1_BACKUPS" 2>/dev/null || true
    if ! bkdir="$(mktemp -d "$P1_BACKUPS/pre-inventory-view-$lh-XXXXXX" 2>/dev/null)"; then audit_log "inventory-apply-view($lh)" "failed-backup-mkdir"; die "创建备份目录失败：$P1_BACKUPS"; fi
    chmod 700 "$bkdir" 2>/dev/null || true
    for vf in hosts.tsv jvm.tsv middleware.tsv services.tsv; do
      if ! cp -a "$P1_INV_DIR/$vf" "$bkdir/$vf" 2>/dev/null || ! cmp -s "$P1_INV_DIR/$vf" "$bkdir/$vf"; then audit_log "inventory-apply-view($lh)" "failed-backup($vf)"; die "备份 $vf 失败：$bkdir"; fi
      evidence_add_file "inventory-apply-view:before $vf" "$P1_INV_DIR/$vf"
    done
    view_rollback_needed=0; VIEW_ROLLBACK_OK=0
    view_rollback_restore() {
      local why="${1:-unknown}" ok=1
      warn "正在回滚本机 inventory 视图（$why）：$bkdir"
      for vf in hosts.tsv jvm.tsv middleware.tsv services.tsv; do
        if ! cp -a "$bkdir/$vf" "$P1_INV_DIR/$vf" 2>/dev/null || ! cmp -s "$bkdir/$vf" "$P1_INV_DIR/$vf"; then ok=0; warn "恢复 $vf 失败或与备份不一致"; fi
      done
      if [[ $ok -eq 1 ]]; then VIEW_ROLLBACK_OK=1; audit_log "inventory-apply-view($lh)" "failed-restored($why)"; evidence_add "inventory-apply-view:rollback" "restored=$why backup=$bkdir"; else VIEW_ROLLBACK_OK=0; audit_log "inventory-apply-view($lh)" "failed-rollback-incomplete($why)" 1; evidence_fail "inventory-apply-view:rollback-incomplete" "why=$why backup=$bkdir"; warn "回滚不完整：请手工从 $bkdir 恢复 inventory"; fi
      return 0
    }
    trap 'if [[ ${view_rollback_needed:-0} -eq 1 ]]; then view_rollback_restore "unexpected-exit"; fi; rm -rf "${extmp:-}"' EXIT
    trap 'view_rollback_needed=1; exit 130' INT
    trap 'view_rollback_needed=1; exit 143' TERM
    view_rollback_needed=1
    for vf in hosts.tsv jvm.tsv middleware.tsv services.tsv; do
      tmpf="$(mktemp "$P1_INV_DIR/.view.XXXXXX")" || { view_rollback_restore "tmp-failed"; view_rollback_needed=0; die "创建临时文件失败：$P1_INV_DIR"; }
      chmod 644 "$tmpf" 2>/dev/null || true
      if ! cp -a "$extmp/$vf" "$tmpf" 2>/dev/null || ! mv -f "$tmpf" "$P1_INV_DIR/$vf" 2>/dev/null; then
        rm -f "$tmpf"
        view_rollback_restore "write-failed($vf)"; view_rollback_needed=0
        if [[ $VIEW_ROLLBACK_OK -eq 1 ]]; then die "应用 host view 失败（$vf），已恢复原 inventory 备份 $bkdir" "ls -ld $P1_INV_DIR"; else die "应用 host view 失败且回滚不完整：请手工从 $bkdir 恢复" "ls -l $bkdir"; fi
      fi
      evidence_add_file "inventory-apply-view:after $vf" "$P1_INV_DIR/$vf"
    done
    view_rollback_needed=0; trap 'rm -rf "${extmp:-}"' EXIT
    evidence_add "inventory-apply-view:result" "host=$lh enabled=$_ven backup=$bkdir"
    evidence_ok "inventory-apply-view($lh) 完成，enabled=$_ven，备份：$bkdir"
    log_ok "inventory-apply-view($lh) 完成，enabled=$_ven，备份：$bkdir"
    audit_log "inventory-apply-view($lh)" "ok"
    ok "已应用主机 $lh 的 host view（enabled=$_ven；备份：$bkdir）"
    if [[ "$_ven" == "true" ]]; then
      say "下一步：在本机执行 sudo bash $P1_PKG_DIR/monitoring-ctl.sh apply --host $lh 刷新本机路由"
    else
      say "提示：本机视图为 enabled=false（已逻辑下线）：无需/不能执行 apply --host；如需恢复请由监控主机重新导出并下发视图"
    fi
    ;;
  inventory-push)
    need_installed
    lh="$(local_host_name || true)"; P1_HOST_NAME="$lh"
    installed_role=""; [[ -f "$P1_VERSION_FILE" ]] && installed_role="$(sed -nE 's/.*"role"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' "$P1_VERSION_FILE" | head -1)"
    P1_ROLE="${installed_role:-unknown}"; export P1_ROLE P1_HOST_NAME
    audit_log "inventory-push" "disabled-no-ssh-overwrite" 1
    die "inventory-push 已禁用：不允许主机间直连 SSH/SCP，也不允许整文件覆盖监控主机 inventory（会丢失其他主机/其他项配置）" "本命令的远程备份/ssh/scp 逻辑已移除" "手动方案：目标主机 inventory-export <jvm|middleware|service> <名称> 导出单行 patch → 经堡垒机/运维平台传到监控主机 → 监控主机 inventory-merge <类型> <patch文件>；监控主机 inventory-export-view <主机> --out <文件> → 目标主机 inventory-apply-view <文件>"
    ;;
  host-ip-set)
    need_installed
    [[ ${#ARGS[@]} -eq 2 ]] || die "用法：monitoring-ctl.sh host-ip-set <主机名> <新IP>" "例：monitoring-ctl.sh host-ip-set server1 192.168.1.12" "主机名需与 hosts.tsv 一致"
    hname="${ARGS[0]}"; newip="${ARGS[1]}"
    [[ "$hname" =~ ^[A-Za-z0-9_-]+$ ]] || die "主机名非法：$hname"
    validate_ipv4 "$newip" || die "IP 非法：$newip"
    row="$(awk -F'\t' -v n="$hname" '!/^#/ && $1==n{print; exit}' "$P1_INV_DIR/hosts.tsv")"
    [[ -n "$row" ]] || die "hosts.tsv 中找不到主机：$hname" "$P1_INV_DIR/hosts.tsv"
    IFS=$'\t' read -r name role oldip gw cn oldsan en _ <<< "$row"
    [[ "$en" == "true" ]] || die "主机 $hname 未启用（enabled=$en）" "$P1_INV_DIR/hosts.tsv"
    [[ "$oldip" == "$newip" ]] && { info "主机 $hname 的 IP 已经是 $newip，无需修改"; exit 0; }
    if awk -F'\t' -v n="$hname" -v ip="$newip" '!/^#/ && $1!=n && $7=="true" && $3==ip{f=1} END{exit !f}' "$P1_INV_DIR/hosts.tsv"; then
      die "新 IP $newip 已被 hosts.tsv 中其他启用主机占用" "$P1_INV_DIR/hosts.tsv"
    fi
    newsan="$oldsan"; [[ "$role" == "host" && "$oldsan" == "$oldip" ]] && newsan="$newip"
    newline="$(printf '%s\t%s\t%s\t%s\t%s\t%s\t%s' "$name" "$role" "$newip" "$gw" "$cn" "$newsan" "$en")"
    if [[ "$P1_DRY_RUN" == "1" ]]; then
      say "  [DRY-RUN] hosts.tsv：$hname ip $oldip -> $newip，san_ip $oldsan -> $newsan"
      say "  [DRY-RUN] 若 prod.env 仍有 SERVER*_IP 旧行会同步更新；之后需重签证书并在各机 refresh"
      exit 0
    fi
    p1_init_files; p1_lock; export P1_LOG_FILE P1_EVIDENCE_FILE
    backup_file "$P1_INV_DIR/hosts.tsv" pre-ip-set >/dev/null || die "备份 hosts.tsv 失败" "ls -ld $P1_BACKUPS"
    tsv_upsert "$P1_INV_DIR/hosts.tsv" "$hname" "$newline"
    sync_legacy_env_ip "$hname" "$role" "$newip"
    audit_log "host-ip-set($hname->$newip)" "ok"
    ok "已更新主机 $hname：ip $oldip -> $newip，san_ip $oldsan -> $newsan"
    say "下一步（换 IP/换机器按顺序）："
    say "  1) 把更新后的 hosts.tsv 同步到：证书机 /opt/monitoring/ca/inventory/hosts.tsv、改 IP 主机 /opt/monitoring/etc/inventory/hosts.tsv（或在该机也执行本命令）、上传包 deploy/inventory/；证书机执行：sudo bash install.sh --role ca"
    say "  2) 把新证书包复制到各相关主机 /root/；改 IP 的主机执行：sudo bash install.sh --role $role --name $name"
    say "  3) 监控主机执行：sudo bash monitoring-ctl.sh refresh；其他业务/中间件主机也执行 refresh（刷新网关 allow 来源/ufw/路由）"
    say "  4) 同步 SERVER1 8443 手工反代目标 IP，最后监控主机 monitoring-ctl.sh verify"
    ;;
  refresh)
    need_installed; P1_ACTION="refresh"; export P1_ACTION
    [[ -f "$P1_ENV_FILE" ]] || die "缺少环境配置：$P1_ENV_FILE（无法 refresh）" "ls -l $P1_ENV_FILE"
    lh="$(local_host_name || true)"; mh="$(monitor_host_name || true)"
    [[ -n "$lh" ]] || die "无法识别本机主机名（hosts.tsv IP 与 version.json 均未匹配）" "ip -4 -o addr show; cat $P1_INV_DIR/hosts.tsv" "先修正 hosts.tsv 或确认本机 IP"
    row="$(awk -F'\t' -v n="$lh" '!/^#/ && $1==n && $7=="true"{print; exit}' "$P1_INV_DIR/hosts.tsv")"
    [[ -n "$row" ]] || die "hosts.tsv 中找不到启用的本机 $lh" "$P1_INV_DIR/hosts.tsv"
    IFS=$'\t' read -r name role hip gw cn san en _ <<< "$row"
    hport="$gw"
    P1_ROLE="$role"; P1_HOST_NAME="$lh"; export P1_ROLE P1_HOST_NAME
    [[ -f "$P1_TLS/server.crt" ]] || die "缺少本机证书：$P1_TLS/server.crt" "ls -l $P1_TLS"
    expected_sans=(); [[ "$role" == "monitor" ]] && expected_sans+=("$DOCKER_GW_IP"); expected_sans+=("$hip")
    cert_san="$(openssl x509 -in "$P1_TLS/server.crt" -noout -ext subjectAltName 2>/dev/null || true)"
    for es in "${expected_sans[@]}"; do
      es_re="${es//./[.]}"
      grep -Eq "IP Address:${es_re}([^0-9]|$)" <<< "$cert_san" || die "本机证书 SAN 不含 IP $es（换 IP 后需先在证书机重签并重新部署证书）" "openssl x509 -in $P1_TLS/server.crt -noout -ext subjectAltName" "证书机 install.sh --role ca → 复制证书包到本机 /root/ → install.sh --role $role --name $lh"
    done
    if [[ "$P1_DRY_RUN" == "1" ]]; then
      plan "refresh $lh（role=$role）：重渲染 9443 网关/路由/Prometheus targets/9091/探活 cron/ufw 规则（不修改任何文件）"
      exit 0
    fi
    need_root; p1_init_files; p1_lock; export P1_LOG_FILE P1_EVIDENCE_FILE
    if [[ "$role" == "monitor" ]]; then
      bash "$SCRIPT_DIR/deploy/install/install-monitor-stack.sh" || die "刷新监控栈失败" "查看上面输出"
      bash "$SCRIPT_DIR/deploy/install/install-gateway.sh" --role monitor --name "$lh" || die "刷新 9443 网关失败" "查看上面输出"
      bash "$SCRIPT_DIR/deploy/render/render-config.sh" --apply --host "$lh" --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR" || die "刷新监控主机路由失败" "查看上面输出"
      bash "$SCRIPT_DIR/deploy/install/install-ui.sh" || die "刷新 9091 入口失败" "查看上面输出"
    else
      bash "$SCRIPT_DIR/deploy/install/install-gateway.sh" --role host --name "$lh" || die "刷新 9443 网关失败" "查看上面输出"
      bash "$SCRIPT_DIR/deploy/render/render-config.sh" --apply --host "$lh" --root "$P1_ROOT" --inventory-dir "$P1_INV_DIR" || die "刷新本机路由失败" "查看上面输出"
    fi
    if [[ -n "${PROBE_HOST:-}" && "$lh" == "$PROBE_HOST" ]]; then
      bash "$SCRIPT_DIR/deploy/install/install-probe.sh" --name "$lh" || die "刷新探活 cron 失败" "查看上面输出"
    fi
    # ufw：按当前配置增删阶段一规则（ufw 未安装/未启用时跳过并明确提示）
    desired_ufw=()
    if [[ "$role" == "monitor" ]]; then
      [[ -n "${SERVER1_IP:-}" ]] && desired_ufw+=("allow from ${SERVER1_IP} to any port ${MONITOR_UI_PORT} proto tcp")
      [[ -n "${PROBE_HOST:-}" && -n "${SERVER2_IP:-}" ]] && desired_ufw+=("allow from ${SERVER2_IP} to any port ${MONITOR_UI_PORT} proto tcp")
      desired_ufw+=("allow from ${DOCKER_NETWORK_SUBNET} to any port ${MONITOR_HTTPS_PORT} proto tcp")
    else
      [[ -n "${SERVER3_IP:-}" ]] && desired_ufw+=("allow from ${SERVER3_IP} to any port ${hport} proto tcp")
    fi
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q '^Status: active'; then
      recorded_ufw=()
      while IFS= read -r r; do [[ -n "$r" ]] && recorded_ufw+=("$r"); done < <(manifest_entries ufw)
      if [[ -f "$P1_UFW_STATE" ]]; then
        while IFS= read -r r || [[ -n "$r" ]]; do [[ -n "$r" && "$r" != \#* ]] && recorded_ufw+=("$r"); done < "$P1_UFW_STATE"
      fi
      # 删除不再需要的旧规则
      while IFS= read -r r; do
        [[ -n "$r" ]] || continue
        want=0; for d in "${desired_ufw[@]}"; do [[ "$r" == "$d" ]] && want=1; done
        [[ $want -eq 1 ]] && continue
        if [[ "$r" =~ ^allow\ from\ [^[:space:]]+\ to\ any\ port\ [0-9]{1,5}\ proto\ tcp$ ]]; then
          read -r -a arr <<< "$r"
          set +e; out="$(ufw --force delete "${arr[@]}" 2>&1)"; rc=$?; set -e
          if grep -qiE 'Could not delete|not found|non-existent' <<< "$out"; then :; else
            if [[ $rc -eq 0 ]]; then say "  [删除] 旧 ufw 规则：$r"; else warn "删除旧 ufw 规则失败：$r；输出：$out"; fi
          fi
          manifest_remove "ufw|$r|"
          if [[ -f "$P1_UFW_STATE" ]]; then
            tmp_ufw="$(mktemp "$P1_STATE/.ufw.XXXXXX")" || die "创建临时 ufw 记录失败" "ls -ld $P1_STATE"
            chmod 600 "$tmp_ufw"
            awk -v r="$r" '$0 != r' "$P1_UFW_STATE" > "$tmp_ufw" || { rm -f "$tmp_ufw"; die "生成新 ufw 记录失败" "ls -l $P1_UFW_STATE"; }
            mv -f "$tmp_ufw" "$P1_UFW_STATE" || { rm -f "$tmp_ufw"; die "替换 ufw 记录失败" "ls -l $P1_UFW_STATE"; }
          fi
        fi
      done < <(printf '%s\n' "${recorded_ufw[@]:-}" | sort -u)
      # 添加缺少的新规则
      for rule in "${desired_ufw[@]}"; do
        [[ "$rule" =~ ^allow\ from\ [^[:space:]]+\ to\ any\ port\ [0-9]{1,5}\ proto\ tcp$ ]] || die "内部错误：ufw 规则格式非法：$rule"
        if ufw show added 2>/dev/null | grep -qF -- "ufw $rule"; then continue; fi
        read -r -a arr <<< "$rule"
        set +e; out="$(ufw "${arr[@]}" 2>&1)"; rc=$?; set -e
        if [[ $rc -eq 0 ]] && ! grep -qiE 'ERROR|Invalid|Bad' <<< "$out"; then
          if grep -qi 'Skipping adding existing rule' <<< "$out"; then say "  [跳过] ufw 规则已存在：$rule"
          else say "  [新增] ufw 规则：$rule"; printf '%s\n' "$rule" >> "$P1_UFW_STATE"; manifest_add ufw "$rule"; fi
        else die "ufw 添加规则失败：$rule；输出：$out" "ufw status numbered" "检查 ufw 状态"; fi
      done
      chmod 600 "$P1_UFW_STATE" 2>/dev/null || true; manifest_add file "$P1_UFW_STATE"
    else
      info "未检测到已启用的 ufw：跳过防火墙自动更新（如使用 ufw/iptables，请按 docs/05 手工核对）"
    fi
    audit_log "refresh($lh)" "ok"
    ok "refresh 完成（$lh，role=$role）"
    say "提示：如同时改了监控主机 IP/证书，请确认对端主机也已 refresh 且证书已重签；最后运行 monitoring-ctl.sh verify"
    ;;
  nat-ensure)
    need_installed
    [[ -f "$P1_NAT_STATE" ]] || die "未找到 nat 记录：$P1_NAT_STATE（本机不是监控主机？）" "ls -l $P1_NAT_STATE"
    line="$(head -1 "$P1_NAT_STATE")"
    if [[ "$line" =~ ^nat\ POSTROUTING\ -s\ ([^[:space:]]+)\ -d\ ([^[:space:]]+)\ -j\ ACCEPT$ ]]; then subnet="${BASH_REMATCH[1]}"
    elif [[ "$line" =~ ^([0-9.]+/[0-9]{1,2})$ ]]; then subnet="$line"
    else die "nat 记录格式非法：$line" "cat $P1_NAT_STATE"; fi
    if [[ "$P1_DRY_RUN" == "1" ]]; then plan "iptables -w -t nat 删除旧规则并插入最前：-s $subnet -d $subnet -j ACCEPT"; exit 0; fi
    need_root; p1_init_files; p1_lock; export P1_LOG_FILE P1_EVIDENCE_FILE
    command -v iptables >/dev/null 2>&1 || die "缺少 iptables" "which iptables"
    while iptables -w -t nat -D POSTROUTING -s "$subnet" -d "$subnet" -j ACCEPT 2>/dev/null; do :; done
    iptables -w -t nat -I POSTROUTING 1 -s "$subnet" -d "$subnet" -j ACCEPT || die "添加 nat 规则失败" "iptables -t nat -S POSTROUTING"
    ok "nat 排除规则已置顶：-s $subnet -d $subnet -j ACCEPT"
    audit_log "nat-ensure" "ok"
    ;;
  backup)
    need_installed
    if [[ "$P1_DRY_RUN" == "1" ]]; then plan "备份配置到 $P1_BACKUPS/conf-<时间>.tar.gz"; exit 0; fi
    need_root; P1_ACTION="backup"; export P1_ACTION; p1_init_files; p1_lock; export P1_LOG_FILE P1_EVIDENCE_FILE
    bash "$SCRIPT_DIR/deploy/ops/backup.sh" --root "$P1_ROOT"
    ;;
  clean)
    if [[ "$P1_DRY_RUN" != "1" ]]; then need_root; p1_init_files; p1_lock; export P1_LOG_FILE P1_EVIDENCE_FILE; fi
    export P1_DRY_RUN P1_YES
    bash "$SCRIPT_DIR/deploy/install/clean.sh" --root "$P1_ROOT" "${ARGS[@]}"
    ;;
  *) die "未知子命令：$CMD（--help 查看用法）" ;;
esac

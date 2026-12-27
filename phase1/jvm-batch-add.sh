#!/usr/bin/env bash
# =============================================================================
# 批量新增 JVM 应用（写入执行器；复用原 monitoring-ctl.sh jvm-add）
#
# 定位：读取 SpringBoot 配置目录 + 变量配置文件，解析出 jvm-add 所需参数，
#       逐条调用「sudo bash monitoring-ctl.sh jvm-add」真正写入 jvm.tsv。
#       不重复造写入逻辑：候选清单预校验、备份、tsv_upsert、apply 失败回滚
#       全部复用原 jvm-add；本脚本只做解析、幂等判断、逐条调度与结果汇总。
#       不修改 monitoring-ctl.sh 源码。
#
# 对应关系（对照 monitoring-ctl.sh 的 jvm-add 交互输入，8 项）：
#   app      <- spring.application.name
#   host     <- --host 变量（如 server1，表示 hosts.tsv 中的主机名，见下）
#   port     <- management.server.port（管理/指标端口；缺省回退 server.port）
#   uphost   <- server.address 解析 ${VAR} 后的 IPv4；缺省 127.0.0.1
#   route    <- /metrics/jvm/<app>
#   env      <- --env（dev|test|prod）
#   tier     <- --tier（可选）
#   team     <- --team（可选）
#
# 关于「server1 变量表示什么服务器」：
#   server1 不是 IP，而是部署/纳管主机的逻辑主机名，对应 hosts.tsv 第 1 列 name。
#   本仓库默认拓扑中 server1=UI_PROXY_HOST（页面反代/8443 入口主机，role=host，
#   IP=192.168.1.2），见 deploy/inventory/hosts.tsv.example:5 与
#   deploy/inventory/prod.env.example:9。jvm-add 用它校验「主机是否存在且启用」
#   （monitoring-ctl.sh:315-316），并决定本机路由生成在哪台机器、Prometheus
#   target 的 host 标签与抓取 IP。批量脚本用 --host 指定这一变量值。
#
# 用法：
#   sudo bash jvm-batch-add.sh --yml-dir <SpringBoot配置目录> [--vars-file <变量文件>] \
#        [--host server1] [--env prod] [--tier backend] [--team <team>] \
#        [--ctl <monitoring-ctl.sh路径>] [--root <安装根>] [--dry-run] [--emit <输出脚本>]
#   sudo bash jvm-batch-add.sh --yml-dir test-spring-config --vars-file test-spring-config/variables.env
#   sudo bash jvm-batch-add.sh --yml-dir test-spring-config --vars-file test-spring-config/variables.env --dry-run
#
# 选项：
#   --yml-dir <dir>      必填，SpringBoot yml/yaml 配置目录（递归扫描 *.yml *.yaml）
#   --vars-file <file>   可选，变量定义文件（KEY=VALUE，用于解析 yml 中的 ${VAR}）
#   --host <name>        目标主机名（hosts.tsv 的 name），默认 server1
#   --env <dev|test|prod>环境标签，默认 prod
#   --tier <...>         可选层级标签 gateway|backend|batch|other
#   --team <...>         可选责任团队（^[a-z][a-z0-9_-]{1,31}$）
#   --ctl <path>         monitoring-ctl.sh 路径（默认与脚本同目录）
#   --root <dir>         透传给 monitoring-ctl.sh 的 --root
#   --dry-run            只预览将调用的命令，不执行 jvm-add、不写任何文件
#   --emit <file>        把将执行的命令写成一个可执行脚本（默认模式仍会执行；配合 --dry-run 只导出不执行）
#   -h|--help            显示本说明
#
# 执行语义（保证正确）：
#   - 每条 jvm-add 通过 stdin 顺序喂入 8 个交互值，并带 --yes 跳过 confirm
#     （--yes 下「应用已存在是否替换」默认 n 会拒绝，因此不会静默覆盖已有应用；
#      需更新已有应用请单独手工执行 jvm-add）。
#   - 逐条串行调用，任何一条失败即停止并给出原因；已写入的条目保留（jvm-add 单条自带备份/回滚）。
#   - 复用原 jvm-add 的全部校验（字段/路由冲突/候选清单预校验）、备份、审计与 apply 回滚。
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_CTL="$SCRIPT_DIR/monitoring-ctl.sh"

YML_DIR=""; VARS_FILE=""; HOST="server1"; ENVV="prod"; TIER=""; TEAM=""
CTL="$DEFAULT_CTL"; P1_ROOT_OPT=""; EMIT=""; DRY_RUN=0

die() { # die <原因> [查哪里] [修复建议]
    printf '\n[失败] %s\n' "${1:-未知错误}" >&2
    [[ -n "${2:-}" ]] && printf '       查哪里：%s\n' "$2" >&2
    [[ -n "${3:-}" ]] && printf '       修复建议：%s\n' "$3" >&2
    exit 1
}
say() { printf '%s\n' "$*"; }
ok()  { printf '  [成功] %s\n' "$*"; }
warn() { printf '  [注意] %s\n' "$*" >&2; }

usage() { awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0"; exit 0; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --yml-dir)   [[ $# -ge 2 ]] || die "--yml-dir 缺少取值"; YML_DIR="$2"; shift 2 ;;
    --vars-file) [[ $# -ge 2 ]] || die "--vars-file 缺少取值"; VARS_FILE="$2"; shift 2 ;;
    --host)      [[ $# -ge 2 ]] || die "--host 缺少取值"; HOST="$2"; shift 2 ;;
    --env)       [[ $# -ge 2 ]] || die "--env 缺少取值"; ENVV="$2"; shift 2 ;;
    --tier)      [[ $# -ge 2 ]] || die "--tier 缺少取值"; TIER="$2"; shift 2 ;;
    --team)      [[ $# -ge 2 ]] || die "--team 缺少取值"; TEAM="$2"; shift 2 ;;
    --ctl)       [[ $# -ge 2 ]] || die "--ctl 缺少取值"; CTL="$2"; shift 2 ;;
    --root)      [[ $# -ge 2 ]] || die "--root 缺少取值"; P1_ROOT_OPT="$2"; shift 2 ;;
    --emit)      [[ $# -ge 2 ]] || die "--emit 缺少取值"; EMIT="$2"; shift 2 ;;
    --dry-run)   DRY_RUN=1; shift ;;
    -h|--help|help) usage ;;
    *) die "未知参数：$1（--help 查看用法）" ;;
  esac
done

[[ -n "$YML_DIR" && -d "$YML_DIR" ]] || die "缺少有效的 --yml-dir 目录：$YML_DIR"
[[ "$HOST" =~ ^[A-Za-z0-9_-]+$ ]] || die "主机名非法（需匹配 ^[A-Za-z0-9_-]+$）：$HOST"
[[ "$ENVV" == "dev" || "$ENVV" == "test" || "$ENVV" == "prod" ]] || die "env 非法（只能是 dev|test|prod）：$ENVV"
if [[ -n "$TIER" && "$TIER" != "gateway" && "$TIER" != "backend" && "$TIER" != "batch" && "$TIER" != "other" ]]; then
  die "tier 非法（只能是 gateway|backend|batch|other）：$TIER"
fi
if [[ -n "$TEAM" && ! "$TEAM" =~ ^[a-z][a-z0-9_-]{1,31}$ ]]; then
  die "team 格式非法（需匹配 ^[a-z][a-z0-9_-]{1,31}$）：$TEAM"
fi
[[ -n "$VARS_FILE" && -f "$VARS_FILE" ]] || { [[ -z "$VARS_FILE" ]] || die "变量配置文件不存在：$VARS_FILE"; }

# ---------------------------------------------------------------------------
# 1) 载入变量配置文件（KEY=VALUE，供解析 yml 中的 ${VAR}）
#    复用 monitoring-ctl.sh 的 read_env_val 思路：不 source，避免代码执行
# ---------------------------------------------------------------------------
declare -A VARS=()
if [[ -n "$VARS_FILE" ]]; then
  while IFS= read -r raw || [[ -n "${raw:-}" ]]; do
    line="${raw%$'\r'}"
    [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
    line="${line#export }"
    [[ "$line" == *=* ]] || continue
    k="${line%%=*}"; v="${line#*=}"
    k="$(printf '%s' "$k" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
    v="$(printf '%s' "$v" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
    v="${v%\"}"; v="${v#\"}"; v="${v%\'}"; v="${v#\'}"
    [[ "$k" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    VARS["$k"]="$v"
  done < "$VARS_FILE"
fi

# 解析单个字符串中的 ${VAR} / ${VAR:-default} / ${VAR-default}
resolve_vars() {
  local s="$1" name def val ref
  while [[ "$s" =~ \$\{([A-Za-z_][A-Za-z0-9_]*)(:-|:-)?([^}]*)\} ]]; do
    name="${BASH_REMATCH[1]}"
    def="${BASH_REMATCH[3]}"
    if [[ -n "${VARS[$name]+x}" ]]; then val="${VARS[$name]}"
    elif [[ -n "$def" ]]; then val="$def"
    else return 1; fi
    ref="\${${name}${BASH_REMATCH[2]:-}${def}}"
    s="${s//"$ref"/$val}"
  done
  [[ "$s" != *'${'* ]] || return 1
  printf '%s' "$s"
}

validate_ipv4() {
  local ip="$1" a b c d o
  [[ "$ip" =~ ^(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$ ]] || return 1
  IFS=. read -r a b c d <<< "$ip"
  for o in "$a" "$b" "$c" "$d"; do (( 10#$o <= 255 )) || return 1; done
}
validate_port() { local p="$1"; [[ "$p" =~ ^[0-9]{1,5}$ ]] && (( 10#$p >= 1 && 10#$p <= 65535 )); }

# ---------------------------------------------------------------------------
# 2) 解析单个 SpringBoot yml/yaml：按缩进栈构造 key 路径，抽取 4 个关键字段
#    输出：app|mgmt_port|server_port|server_address（非空白分隔符，保留空字段）
# ---------------------------------------------------------------------------
parse_spring_yml() {
  awk '
    function trim(s){ gsub(/^[ \t]+|[ \t]+$/,"",s); return s }
    function unquote(s){ gsub(/^["\x27]|["\x27]$/,"",s); return s }
    {
      sub(/\r$/,"")
      line=$0
      if (line ~ /^[[:space:]]*#/ || line ~ /^[[:space:]]*$/) next
      match(line, /^[[:space:]]*/); cur=RLENGTH
      rest=substr(line, cur+1)
      if (rest ~ /^-([[:space:]]|$)/) next
      # 去行内注释（仅在空白后出现的 #）
      sub(/[[:space:]]+#.*$/,"",rest)
      pos=index(rest, ":"); if (pos==0) next
      key=trim(substr(rest,1,pos-1)); val=trim(substr(rest,pos+1))
      if (key=="") next
      while (depth>0 && ind[depth] >= cur) depth--
      depth++; ind[depth]=cur; name[depth]=key
      path=""
      for (i=1;i<=depth;i++) path = (i==1 ? name[i] : path "." name[i])
      if (val!="") {
        val=unquote(val)
        if (path=="spring.application.name") APP=val
        else if (path=="management.server.port") MGMT=val
        else if (path=="server.port") SPORT=val
        else if (path=="server.address") ADDR=val
      }
    }
    END { printf "%s|%s|%s|%s\n", APP, MGMT, SPORT, ADDR }
  ' "$1"
}

# ---------------------------------------------------------------------------
# 3) 遍历目录所有 yml/yaml，生成评估表 + jvm-add 调用命令
# ---------------------------------------------------------------------------
if [[ "$DRY_RUN" == "1" ]]; then say "=== 批量新增 JVM 应用 · 只读预览（DRY-RUN）==="; else say "=== 批量新增 JVM 应用 · 执行写入（复用原 jvm-add）==="; fi
say "目标主机 host = $HOST（hosts.tsv 的 name；默认拓扑中 server1=UI_PROXY_HOST，192.168.1.2）"
say "配置目录     = $YML_DIR"
if [[ -n "$VARS_FILE" ]]; then say "变量文件     = $VARS_FILE"; else say "变量文件     = （无，yml 中的变量占位符将按缺省/告警处理）"; fi
say "monitoring-ctl = $CTL"
say ""

# 校验主机是否在 hosts.tsv（只读检查，若可读到的话）
HOSTS_TSV=""
for _c in "$P1_ROOT_OPT/etc/inventory/hosts.tsv" "$SCRIPT_DIR/deploy/inventory/hosts.tsv" "$SCRIPT_DIR/deploy/inventory/hosts.tsv.example"; do
  [[ -f "$_c" ]] && { HOSTS_TSV="$_c"; break; }
done
if [[ -n "$HOSTS_TSV" ]]; then
  hrow="$(awk -F'\t' -v n="$HOST" '!/^#/ && $1==n{print; exit}' "$HOSTS_TSV")"
  if [[ -n "$hrow" ]]; then
    IFS=$'\t' read -r _hn _hr _hip _hgw _hcn _hsan _hen _ <<< "$hrow"
    say "hosts.tsv 校验：$HOST  role=$_hr  ip=$_hip  enabled=$_hen  （来源 $HOSTS_TSV）"
    [[ "$_hen" == "true" ]] || warn "主机 $HOST 在 hosts.tsv 中未启用（enabled=$_hen），jvm-add 会拒绝"
  else
    warn "hosts.tsv 中找不到主机 $HOST（$HOSTS_TSV）；jvm-add 会拒绝，请确认 --host"
  fi
fi
say ""

mapfile -t YML_FILES < <(find "$YML_DIR" -type f \( -name '*.yml' -o -name '*.yaml' \) | sort)
(( ${#YML_FILES[@]} > 0 )) || die "目录下未找到 *.yml / *.yaml 文件：$YML_DIR"

[[ -f "$CTL" ]] || die "找不到 monitoring-ctl.sh：$CTL（用 --ctl 指定路径）"

declare -a APPS=(); declare -a CMDS=(); declare -a ERRS=()
declare -A SEEN_APP=()
say "解析结果（app / host / port / upstream / route / labels）："
printf '  %-20s %-10s %-8s %-16s %-28s %s\n' "APP" "HOST" "PORT" "UPSTREAM" "ROUTE" "LABELS"
for f in "${YML_FILES[@]}"; do
  IFS='|' read -r app mgmt sport addr < <(parse_spring_yml "$f")
  [[ -n "$app" ]] || { ERRS+=("$f: 缺少 spring.application.name，跳过"); continue; }
  [[ "$app" =~ ^[A-Za-z0-9_-]+$ ]] || { ERRS+=("$f: app 非法（需匹配 ^[A-Za-z0-9_-]+$）：$app"); continue; }
  if [[ -n "${SEEN_APP[$app]+x}" ]]; then
    ERRS+=("$f: app 重复：$app（与 ${SEEN_APP[$app]} 冲突），跳过")
    continue
  fi
  port="$mgmt"; [[ -n "$port" ]] || { warn "$(basename "$f"): 无 management.server.port，回退 server.port=$sport"; port="$sport"; }
  validate_port "$port" || { ERRS+=("$f: 端口非法或缺失（port=$port）"); continue; }
  uphost="127.0.0.1"
  if [[ -n "$addr" ]]; then
    if resolved="$(resolve_vars "$addr")" && validate_ipv4 "$resolved"; then
      uphost="$resolved"
    else
      ERRS+=("$f: server.address=$addr 无法解析为 IPv4（检查 --vars-file），跳过")
      continue
    fi
  fi
  route="/metrics/jvm/$app"
  labels="env=$ENVV"; [[ -n "$TIER" ]] && labels="$labels;tier=$TIER"; [[ -n "$TEAM" ]] && labels="$labels;team=$TEAM"
  SEEN_APP["$app"]="$(basename "$f")"
  printf '  %-20s %-10s %-8s %-16s %-28s %s\n' "$app" "$HOST" "$port" "$uphost" "$route" "$labels"
  APPS+=("$app")
  # 通过 stdin 顺序喂给 jvm-add 的 8 个 read；--yes 处理 confirm（已存在替换默认 n，不静默覆盖）
  # monitoring-ctl.sh 把第 1 个参数当作子命令（CMD="${1:-}"），全局选项须放在子命令之后
  cmd="printf '%s\\n' '$app' '$HOST' '$port' '$uphost' '$route' '$ENVV' '$TIER' '$TEAM' | sudo bash '$CTL' jvm-add ${P1_ROOT_OPT:+--root '$P1_ROOT_OPT' }--yes"
  CMDS+=("$cmd")
done

say ""
if (( ${#ERRS[@]} > 0 )); then
  warn "以下文件未通过校验（不会调用 jvm-add）："
  for e in "${ERRS[@]}"; do warn "  - $e"; done
  say ""
fi

if (( ${#CMDS[@]} == 0 )); then
  die "没有可执行的 jvm-add 命令"
fi

# --emit：导出批量命令脚本（--dry-run 时仅导出不执行）
if [[ -n "$EMIT" ]]; then
  {
    printf '#!/usr/bin/env bash\n# 由 jvm-batch-add.sh 生成（批量调用原 monitoring-ctl.sh jvm-add；执行前请人工审阅）\nset -euo pipefail\n'
    for c in "${CMDS[@]}"; do printf '%s\n' "$c"; done
  } > "$EMIT"
  chmod 755 "$EMIT"
  say "已写出批量命令脚本：$EMIT"
fi

# --dry-run：只预览将调用的命令，不执行 jvm-add
if [[ "$DRY_RUN" == "1" ]]; then
  say "将调用的 jvm-add 批量命令（共 ${#CMDS[@]} 条；DRY-RUN，未执行、未写任何文件）："
  for c in "${CMDS[@]}"; do say "  $c"; done
  say ""
  say "去掉 --dry-run 即可逐条执行并写入 jvm.tsv（复用原 jvm-add 的校验/备份/回滚）。"
  exit 0
fi

# 逐条执行：复用原 monitoring-ctl.sh jvm-add 完成写入；任何一条失败即停止并给出原因
say "开始逐条执行 jvm-add（共 ${#CMDS[@]} 条；复用原脚本写入 jvm.tsv）："
ok_cnt=0
for i in "${!CMDS[@]}"; do
  say "  [$((i+1))/${#CMDS[@]}] 执行 jvm-add：${APPS[$i]}"
  if ! out="$(eval "${CMDS[$i]}" 2>&1)"; then
    printf '%s\n' "$out" | sed 's/^/         /'
    die "第 $((i+1)) 条 jvm-add 失败（app=${APPS[$i]}）：已停止，前 $ok_cnt 条已写入" "查看上面 jvm-add 报错" "修正该配置后重跑（已存在的 app 会被 --yes 拒绝覆盖，可单独手工 jvm-add 处理）"
  fi
  printf '%s\n' "$out" | grep -E '\[成功\]|\[DRY-RUN\]|下一步|注意：|export|inventory-' | sed 's/^/         /' || true
  ok_cnt=$((ok_cnt+1))
done
say ""
ok "批量 jvm-add 完成：成功 $ok_cnt / ${#CMDS[@]} 条"
say "说明：jvm-add 只写本机 jvm.tsv；非监控主机需按提示 export 单行 patch → 传监控主机 inventory-merge 才会更新 Prometheus targets。"
if [[ -n "$EMIT" ]]; then say "      批量命令脚本已导出到 $EMIT（未随本次执行，仅供审阅/重放）。"; fi

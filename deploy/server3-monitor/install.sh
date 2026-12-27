#!/usr/bin/env bash
# =============================================================================
# SERVER3 (192.168.1.3) 一键部署监控栈
# =============================================================================
# 用法（在 server3-monitor 目录下执行，需 root）：
#   sudo bash install.sh --dry-run          # 只检查，不改动
#   sudo bash install.sh                    # 装到 /opt/monitoring 并启动
#   sudo bash install.sh --target /opt/mon  # 自定义目录
#   sudo bash install.sh --in-place         # 不拷贝，直接在当前目录运行
#
# 它会做 7 件事：
#   1. 前置检查（docker/compose/端口/占位符/.env）
#   2. 拷贝配置到目标目录（默认 /opt/monitoring）
#   3. 首次运行时从 .env.example 生成 .env（600）
#   4. 生成监控入口 Basic Auth 的 .htpasswd（路径 nginx/.htpasswd，阶段一由宿主 OpenResty 使用）
#   5. 创建 data 目录
#   6. docker compose up -d
#   7. 验证（target 数量、admin API 关闭、反代 401）
# =============================================================================
set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET="/opt/monitoring"
DRY_RUN=0
IN_PLACE=0
HTPASSWD_USER="${HTPASSWD_USER:-ops}"

# SERVER3 的配置 IP：优先取 deploy/inventory/prod.env 的 SERVER3_IP，缺省 192.168.1.3
SERVER3_IP="${SERVER3_IP:-}"
if [[ -z "$SERVER3_IP" ]]; then
  _envf="$SRC_DIR/../inventory/prod.env"
  if [[ -f "$_envf" ]]; then
    SERVER3_IP="$(grep -E '^SERVER3_IP=' "$_envf" | head -1 | cut -d= -f2- || true)"
  fi
fi
SERVER3_IP="${SERVER3_IP:-192.168.1.3}"

c_ok()   { printf '\033[32m[ OK ]\033[0m %s\n' "$*"; }
c_skip() { printf '\033[36m[SKIP]\033[0m %s\n' "$*"; }
c_warn() { printf '\033[33m[WARN]\033[0m %s\n' "$*"; }
c_plan() { printf '\033[35m[PLAN]\033[0m %s\n' "$*"; }
c_err()  { printf '\033[31m[ERR ]\033[0m %s\n' "$*" >&2; }
die()    { c_err "$*"; exit 1; }

# 从 .env 安全取值（不 source，避免 URL 里的 & 被 shell 解释；去掉 Windows CRLF 的 \r）
get_env() {
  local key="$1" file="$2"
  [[ -f "$file" ]] || return 0
  grep -E "^${key}=" "$file" 2>/dev/null | head -1 | cut -d= -f2- | tr -d '\r' || true
}

# 从 webhook URL 中拆出 secret 参数（兼容旧写法 ?...&secret=SECxxx）：
# 输出两行：第一行 url，第二行 secret（不用 | 作分隔符，避免 URL 里出现 | 时被截断）
split_webhook_secret() {
  local u="$1" s=""
  if [[ "$u" =~ [?\&]secret=([^&]*) ]]; then
    s="${BASH_REMATCH[1]}"
    u="$(printf '%s' "$u" | sed -E 's/[?&]secret=[^&]*//g')"
    if [[ "$u" != *"?"* && "$u" == *"&"* ]]; then u="${u/\&/?}"; fi
    u="${u%&}"; u="${u%\?}"
  fi
  printf '%s\n%s\n' "$u" "$s"
}

# 校验钉钉 webhook URL（禁止空格/引号/|/反引号/$ 等字符，且必须带 access_token）
DINGTALK_URL_RE='^https://[A-Za-z0-9.-]+(/[A-Za-z0-9._~/-]*)?\?[A-Za-z0-9._~=&%-]+$'
validate_dingtalk_url() {
  local name="$1" u="$2"
  [[ "$u" =~ $DINGTALK_URL_RE ]] || \
    die "$name 格式不对（应为 https://...?access_token=... 的钉钉 webhook URL，且不能含空格/引号/|/反引号/\$）：请检查 .env 后重跑。"
  [[ "$u" == *access_token=* ]] || die "$name 缺少 access_token 参数：请检查 .env 后重跑。"
}

# 渲染钉钉配置：值通过 ENVIRON 传给 awk，避免 webhook/secret 出现在 sed 等进程 argv 里
render_dingtalk_config() {
  local tpl="$1" def="$2" def_secret="$3" p0="$4" p0_secret="$5"
  D_URL="$def" D_SEC="$def_secret" P_URL="$p0" P_SEC="$p0_secret" awk '
    function rep(s, from, to,   out, i) {
      out = ""
      while ((i = index(s, from)) > 0) {
        out = out substr(s, 1, i - 1) to
        s = substr(s, i + length(from))
      }
      return out s
    }
    {
      l = $0
      l = rep(l, "@DEFAULT@", ENVIRON["D_URL"])
      l = rep(l, "@P0@", ENVIRON["P_URL"])
      l = rep(l, "@DEFAULT_SECRET@", ENVIRON["D_SEC"])
      l = rep(l, "@P0_SECRET@", ENVIRON["P_SEC"])
      print l
    }' "$tpl"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target)   TARGET="${2:-}"; shift 2 ;;
    --in-place) IN_PLACE=1; TARGET="$SRC_DIR"; shift ;;
    --dry-run)  DRY_RUN=1; shift ;;
    -h|--help)  awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0"; exit 0 ;;
    *) die "未知参数：$1（-h 看帮助）" ;;
  esac
done

[[ $EUID -eq 0 ]] || die "需要 root 执行（sudo bash install.sh）"

echo "=============================================================="
echo " SERVER3 监控栈部署"
echo " 源目录 : $SRC_DIR"
echo " 目标   : $TARGET"
echo " 模式   : $( [[ $DRY_RUN -eq 1 ]] && echo '干跑（不改动）' || echo '实际执行' )"
echo "=============================================================="

# ----------------------------- 1. 前置检查 ----------------------------------
check() {
  echo
  echo "--- 1/7 前置检查 ---"

  command -v docker >/dev/null 2>&1 && c_ok "docker: $(docker --version)" \
    || die "未安装 docker。Docker 需由运维/用户先安装（本脚本只部署监控栈，不会自动安装 Docker）。"
  docker compose version >/dev/null 2>&1 && c_ok "compose: $(docker compose version --short)" \
    || die "未安装 docker compose 插件。请由运维/用户先安装 Docker Compose v2（本脚本不会自动安装）。"
  for _c in ss curl openssl; do
    command -v "$_c" >/dev/null 2>&1 || die "缺少系统命令：$_c。请先由运维/用户安装该基础系统工具（本脚本不会自动安装系统工具）。"
  done
  c_ok "基础系统工具齐全（ss/curl/openssl）"

  # 防火墙（ufw 只读检查；本脚本不修改 ufw 任何规则/开关）
  if command -v ufw >/dev/null 2>&1 && ufw status 2>&1 | grep -q '^Status: active'; then
    c_ok "ufw 已启用（active）；本脚本只读取状态，不修改原系统 ufw"
    c_warn "阶段一 9091 由宿主机 OpenResty 监听（非 Docker 发布端口）；9091 入口会在后续安装步骤（install-s3-ui.sh）中由 OpenResty 接管，无需手工操作"
  fi
  # OpenResty 需用户预装；install.sh 只装监控栈，不会安装 OpenResty
  if command -v openresty >/dev/null 2>&1; then
    c_ok "openresty 已安装：$(openresty -v 2>&1 | head -1)"
  else
    c_warn "未检测到宿主机 OpenResty：基础监控栈可继续，但 9091/9443 入口需要用户/运维先安装 OpenResty（本脚本不会自动安装 OpenResty）"
  fi

  # 本机 IP 是否就是 SERVER3（检查本机所有 IPv4，而不是只看 hostname -I 的第一个；
  # 云主机常有公网 IP + 内网 IP，第一个往往是公网 IP，不能据此判断）
  local local_ips=""
  if command -v ip >/dev/null 2>&1; then
    local_ips="$(ip -4 -o addr show scope global 2>/dev/null | awk '{ split($4, a, "/"); print a[1] }' | tr '\n' ' ')"
  fi
  if [[ -z "$local_ips" ]]; then
    local_ips="$(hostname -I 2>/dev/null || true)"
  fi
  c_ok "本机 IP: ${local_ips:-未知}"
  if [[ " $local_ips " == *" $SERVER3_IP "* ]]; then
    c_ok "本机包含 SERVER3 配置 IP：$SERVER3_IP"
  else
    c_warn "本机 IP 列表中没有 SERVER3 配置 IP（$SERVER3_IP）；若这台就是 SERVER3 请核对 prod.env 的 SERVER3_IP 与网卡，否则请确认是否在正确的机器上"
  fi

  # 端口占用（基础栈只把 9090/9093/3000/9115/8060 发布到 127.0.0.1；9091 由宿主 OpenResty 使用）
  # 只统计真正会冲突的监听地址：例如 192.168.1.3:18080（Jenkins JVM）与 127.0.0.1 上发布的端口不冲突
  local busy=""
  busy=$(ss -lntp 2>/dev/null | awk '
    NR > 1 && $1 == "LISTEN" {
      addr = $4
      port = addr; sub(/^.*:/, "", port)
      host = addr; sub(/:[^:]*$/, "", host)
      if (port ~ /^(9090|9093|3000|9115|8060)$/) {
        if (host == "127.0.0.1" || host == "0.0.0.0" || host == "[::]" || host == "*" || host == "[::ffff:127.0.0.1]") {
          print $0
        }
      } else if (port == "9091") {
        # 旧 nginx 容器经 docker-proxy 监听在通配地址；宿主机 OpenResty 只绑 SERVER3_IP，不在此列
        if (host == "0.0.0.0" || host == "[::]" || host == "*") {
          print $0
        }
      }
    }' || true)
  if [[ -n "$busy" ]]; then
    c_warn "以下端口已被占用（只列出与基础监控栈实际会冲突的监听；若是旧版监控残留请先卸载）："
    echo "$busy" | sed 's/^/         /'
  else
    c_ok "监控端口全部空闲"
  fi

  # 时间同步
  if timedatectl 2>/dev/null | grep -q 'System clock synchronized: yes'; then
    c_ok "时间已同步"
  else
    c_warn "时间未同步（跨机告警关联会失效）：apt install -y chrony && systemctl enable --now chrony"
  fi

  # 占位符是否替换（只看非注释行；注释里出现占位符字样不算）
  if awk '!/^[[:space:]]*#/ && /<RDS_HOST>|<RDS_PORT>/ { found=1; exit } END { exit !found }' "$SRC_DIR/prometheus/prometheus.yml"; then
    c_err "prometheus.yml 里的 RDS 地址占位符还没替换（<RDS_HOST>:<RDS_PORT>）"
    echo "         推荐：回到仓库目录执行 sudo bash install.sh（向导会询问并替换 RDS 地址）"
    echo "         或手工：sed -i 's|<RDS_HOST>:<RDS_PORT>|真实RDS地址:3306|' $SRC_DIR/prometheus/prometheus.yml"
    die "占位符未替换，中止"
  else
    c_ok "RDS 地址已替换"
  fi

  if awk '!/^[[:space:]]*#/ && index($0, "https://example.com") { found=1; exit } END { exit !found }' "$SRC_DIR/prometheus/prometheus.yml"; then
    c_warn "证书探测仍是 https://example.com（不影响启动，但会产生一条假告警）"
    echo "         建议：sed -i 's|https://example.com|https://你的域名|' $SRC_DIR/prometheus/prometheus.yml"
  fi

  # Prometheus mTLS 客户端证书（阶段一 node 采集 job 需要；由仓库根目录 install.sh 的证书步骤安装到 /opt/monitoring/tls）
  if [[ ! -f "$TARGET/tls/prometheus.crt" || ! -f "$TARGET/tls/prometheus.key" || ! -f "$TARGET/tls/ca.crt" ]]; then
    c_warn "未检测到 Prometheus 客户端证书（$TARGET/tls/prometheus.crt/.key、ca.crt）：node 采集 job 会 TLS 失败；请先运行仓库根目录 install.sh 安装证书（或手工把证书放入该目录后重跑）"
  fi

  # compose 语法
  local cfg_out
  cfg_out="$(mktemp /tmp/compose-config.XXXXXX)"
  if ! ( cd "$SRC_DIR" && docker compose config >"$cfg_out" 2>&1 ); then
    cat "$cfg_out" >&2
    rm -f "$cfg_out"
    die "docker-compose.yml 语法有误（错误见上），先修再装"
  fi
  rm -f "$cfg_out"
  c_ok "docker-compose.yml 语法正确"
}

# ----------------------------- 2. 拷贝 --------------------------------------
copy_files() {
  echo
  echo "--- 2/7 拷贝配置到 $TARGET ---"

  if [[ $IN_PLACE -eq 1 ]]; then
    c_skip "原地模式，不拷贝"
  else
    if [[ $DRY_RUN -eq 1 ]]; then
      c_plan "mkdir -p $TARGET && rsync -a（排除 .env/data/secrets/dingtalk/config.yml/nginx/.htpasswd）$SRC_DIR/ $TARGET/"
    else
      mkdir -p "$TARGET"
      # 父目录归 root:root 755：非 root（含 uid 65534）不能在 $TARGET 内重命名/替换 dingtalk 目录
      chown root:root "$TARGET" || die "chown root:root $TARGET 失败"
      chmod 755 "$TARGET" || die "chmod 755 $TARGET 失败"
      # 已存在的 .env 不覆盖（避免冲掉已填凭据）
      # 注意：不能 rm $TARGET/.env —— SRC 目录本身没有 .env，
      # cp 不会覆盖已填好的凭据，删掉反而会丢失用户刚填的值
      # 运行时生成的凭据文件（.env、dingtalk/config.yml*、secrets/、nginx/.htpasswd）一律不参与同步，
      # 避免仓库目录里残留的本地/旧凭据覆盖线上配置
      if command -v rsync >/dev/null 2>&1; then
        rsync -a --exclude '.env' --exclude 'data' --exclude 'secrets' \
          --exclude 'dingtalk/config.yml' --exclude 'dingtalk/config.yml.bak*' \
          --exclude 'dingtalk/.config.yml.*' --exclude 'nginx/.htpasswd' \
          --exclude 'tls' --exclude '*.key' "$SRC_DIR/" "$TARGET/" \
          || die "复制配置到 $TARGET 失败（rsync 报错见上）"
      else
        c_warn "未安装 rsync，改用 cp -r 复制（保留已有 .env 与运行时凭据文件）"
        local _it _base _f
        shopt -s nullglob dotglob
        for _it in "$SRC_DIR"/*; do
          _base="$(basename "$_it")"
          case "$_base" in
            .env|data|secrets|tls|*.key) continue ;;
            dingtalk)
              mkdir -p "$TARGET/dingtalk"
              for _f in "$_it"/*.tpl; do
                if [[ -e "$_f" ]]; then cp -a "$_f" "$TARGET/dingtalk/"; fi
              done
              continue ;;
            nginx)
              mkdir -p "$TARGET/nginx"
              for _f in "$_it"/*; do
                if [[ ! -e "$_f" && ! -L "$_f" ]]; then continue; fi
                if [[ "$(basename "$_f")" == ".htpasswd" ]]; then continue; fi
                cp -a "$_f" "$TARGET/nginx/"
              done
              continue ;;
          esac
          cp -r "$_it" "$TARGET"/ || { shopt -u nullglob dotglob; die "复制 $_base 到 $TARGET 失败（cp 报错见上）"; }
        done
        shopt -u nullglob dotglob
      fi
      c_ok "配置已拷贝（.env 与运行时凭据文件保留原样）"
    fi
  fi
}

# ----------------------------- 3. .env --------------------------------------
setup_env() {
  echo
  echo "--- 3/7 凭据文件 ---"

  local envf="$TARGET/.env"
  if [[ -f "$envf" ]]; then
    c_ok ".env 已存在，保留不覆盖"
    # 必填项为空则直接中止（不静默继续到启动阶段再失败）
    for k in GRAFANA_ADMIN_PASSWORD DINGTALK_WEBHOOK_DEFAULT DINGTALK_WEBHOOK_P0; do
      if grep -qE "^${k}=\s*$" "$envf"; then
        if [[ $DRY_RUN -eq 1 ]]; then
          c_warn "（干跑）.env 中 $k 为空，真正执行时会中止并提示先填写"
        else
          die ".env 中 $k 仍为空。请编辑 $envf 填写后重新运行本脚本。"
        fi
      fi
    done
  else
    if [[ $DRY_RUN -eq 1 ]]; then
      c_plan "从 .env.example 生成 $TARGET/.env（600），核对 MONITOR_BASE_URL 并填写 3 个必填凭据（+2 个可选加签 secret）"
    else
      ( umask 077; cp "$TARGET/.env.example" "$envf" ) || die "生成 $envf 失败"
      chmod 600 "$envf"
      c_warn "已生成 $envf，请填写后重新执行："
      echo "         GRAFANA_ADMIN_PASSWORD / DINGTALK_WEBHOOK_DEFAULT / DINGTALK_WEBHOOK_P0"
      echo "         编辑：vi $envf"
      die "请先填好 .env 再运行"
    fi
  fi
  if [[ $DRY_RUN -eq 0 && -f "$envf" ]]; then
    chmod 600 "$envf" || die "chmod 600 $envf 失败"
  fi

  # ---- 由 .env 生成 webhook-dingtalk 配置（凭据不经过命令行 argv）----
  local def p0 def_secret p0_secret tpl out _arr=()
  def="$(get_env DINGTALK_WEBHOOK_DEFAULT "$envf")"
  p0="$(get_env DINGTALK_WEBHOOK_P0 "$envf")"
  def_secret="$(get_env DINGTALK_SECRET_DEFAULT "$envf")"
  p0_secret="$(get_env DINGTALK_SECRET_P0 "$envf")"
  # 兼容旧写法：URL 里带 &secret=SECxxx 时自动拆出到 secret 字段（v2.1.0 只认 secret 字段）
  if [[ -n "$def" ]]; then
    mapfile -t _arr < <(split_webhook_secret "$def")
    def="${_arr[0]:-}"
    if [[ -n "${_arr[1]:-}" && -z "$def_secret" ]]; then def_secret="${_arr[1]}"; fi
  fi
  if [[ -n "$p0" ]]; then
    mapfile -t _arr < <(split_webhook_secret "$p0")
    p0="${_arr[0]:-}"
    if [[ -n "${_arr[1]:-}" && -z "$p0_secret" ]]; then p0_secret="${_arr[1]}"; fi
  fi
  tpl="$TARGET/dingtalk/config.yml.tpl"
  out="$TARGET/dingtalk/config.yml"

  if [[ -z "$def" || -z "$p0" ]]; then
    if [[ $DRY_RUN -eq 1 ]]; then
      c_plan "（干跑）.env 的钉钉 webhook 为空；真正执行时会中止并提示先填写"
    else
      die "钉钉 webhook 未填写（.env 的 DINGTALK_WEBHOOK_DEFAULT / DINGTALK_WEBHOOK_P0），无法生成 $out。请编辑 $envf 后重新运行本脚本。"
    fi
  else
    validate_dingtalk_url DINGTALK_WEBHOOK_DEFAULT "$def"
    validate_dingtalk_url DINGTALK_WEBHOOK_P0 "$p0"
    if [[ -n "$def_secret" && ! "$def_secret" =~ ^[A-Za-z0-9_-]+$ ]]; then
      die "DINGTALK_SECRET_DEFAULT 含非法字符（只允许字母/数字/_/-）：请检查 $envf 后重跑。"
    fi
    if [[ -n "$p0_secret" && ! "$p0_secret" =~ ^[A-Za-z0-9_-]+$ ]]; then
      die "DINGTALK_SECRET_P0 含非法字符（只允许字母/数字/_/-）：请检查 $envf 后重跑。"
    fi
    if [[ -z "$def_secret" || -z "$p0_secret" ]]; then
      c_warn "钉钉加签 secret 未设置（DINGTALK_SECRET_DEFAULT / DINGTALK_SECRET_P0 为空）：不启用加签；若机器人安全设置勾了「加签」，钉钉会拒收（errcode 310000）"
    fi
    local need_gen=0 regen_note="" _bk="" _tmp=""
    if [[ ! -f "$out" ]]; then
      need_gen=1
    elif awk '!/^[[:space:]]*#/ && ($0 ~ /dingtalk\.(title|content)/ || $0 ~ /url:[[:space:]]*.*[?&]secret=/) { found=1; exit } END { exit !found }' "$out"; then
      need_gen=1
      regen_note="旧版钉钉配置（不存在的模板名或 URL 内嵌 secret）已备份后重新生成"
    fi
    if [[ $DRY_RUN -eq 1 ]]; then
      if [[ $need_gen -eq 1 ]]; then
        c_plan "由模板生成 $out（440，属主 root:65534）"
      else
        c_skip "dingtalk/config.yml 已存在，保留（会校正属主 root:65534、权限 440）"
      fi
    elif [[ $need_gen -eq 0 ]]; then
      # webhook-dingtalk 容器以 nobody(65534:65534) 运行（见 docker-compose.yml user: "65534:65534"）：
      # 已有配置也必须校正属主/权限，否则容器读不到（root:root 600 → permission denied）。
      # 目标：属主 root(0)、属组 65534、权限 440 —— 容器（gid 65534）只读可读；宿主 uid 65534 不是属主，
      # 无法 chmod 或改写该凭据文件（若用 65534:65534 400，属主可自行 chmod u+w 再写，故不采用）。
      if [[ -L "$TARGET/dingtalk" ]]; then die "$TARGET/dingtalk 不能是符号链接，请人工检查后重跑"; fi
      if [[ ! -d "$TARGET/dingtalk" ]]; then die "$TARGET/dingtalk 不是目录，请人工检查后重跑"; fi
      if [[ -L "$out" ]]; then die "$out 不能是符号链接，请人工检查后重跑"; fi
      if [[ ! -f "$out" ]]; then die "$out 不是普通文件，请人工检查后重跑"; fi
      # 目录归 root:root 755：非 root（含 uid 65534）不能在目录内替换/重命名 config.yml
      chown root:root "$TARGET/dingtalk" || die "chown root:root $TARGET/dingtalk 失败"
      chmod 755 "$TARGET/dingtalk" || die "chmod 755 $TARGET/dingtalk 失败"
      chmod 440 "$out" || die "chmod 440 $out 失败"
      chown 0:65534 "$out" || die "chown 0:65534 $out 失败（webhook-dingtalk 将无法读取配置）"
      c_skip "dingtalk/config.yml 已存在，保留（改 webhook/secret 需删掉它重跑）；已校正属主 0:65534、权限 440"
    else
      if [[ -L "$TARGET/dingtalk" ]]; then die "$TARGET/dingtalk 不能是符号链接，请人工检查后重跑"; fi
      if [[ -e "$TARGET/dingtalk" && ! -d "$TARGET/dingtalk" ]]; then die "$TARGET/dingtalk 不是目录，请人工检查后重跑"; fi
      mkdir -p "$TARGET/dingtalk"
      chown root:root "$TARGET/dingtalk" || die "chown root:root $TARGET/dingtalk 失败"
      chmod 755 "$TARGET/dingtalk" || die "chmod 755 $TARGET/dingtalk 失败"
      if [[ -L "$out" ]]; then die "$out 不能是符号链接，请人工检查后重跑"; fi
      if [[ -e "$out" && ! -f "$out" ]]; then die "$out 不是普通文件，请人工检查后重跑"; fi
      if [[ -f "$out" ]]; then
        _bk="$out.bak-$(date +%Y%m%d-%H%M%S)"
        if [[ -e "$_bk" || -L "$_bk" ]]; then die "备份目标已存在或为符号链接：$_bk"; fi
        ( umask 077; cp "$out" "$_bk" ) || die "备份旧 $out 失败"
        chmod 600 "$_bk" || die "设置备份权限失败：$_bk"
      fi
      # 原子替换：先写同目录临时文件并设好 440/root:65534，再 mv 覆盖（避免半写/权限窗口/跟随符号链接）
      # 先清掉上次异常中断可能残留的临时文件（仅匹配本脚本的 .config.yml.XXXXXX 前缀）
      rm -f -- "$TARGET/dingtalk"/.config.yml.* 2>/dev/null || true
      _tmp="$(mktemp "$TARGET/dingtalk/.config.yml.XXXXXX")" || die "创建临时文件失败"
      if ! ( umask 077; render_dingtalk_config "$tpl" "$def" "$def_secret" "$p0" "$p0_secret" > "$_tmp" ); then
        rm -f "$_tmp"; die "生成 $out 失败"
      fi
      chmod 440 "$_tmp" || { rm -f "$_tmp"; die "chmod 440 临时配置失败"; }
      chown 0:65534 "$_tmp" || { rm -f "$_tmp"; die "chown 0:65534 失败（webhook-dingtalk 将无法读取配置）"; }
      mv -f "$_tmp" "$out" || { rm -f "$_tmp"; die "写入 $out 失败"; }
      # 旧配置备份只保留最近 3 份，避免旧凭据长期堆积；现存备份统一收紧为 root 600（拒绝符号链接）
      for _old in "$out".bak-*; do
        if [[ -f "$_old" && ! -L "$_old" ]]; then chmod 600 "$_old" || true; fi
      done
      ls -1t "$out".bak-* 2>/dev/null | tail -n +4 | while IFS= read -r _old; do rm -f -- "$_old"; done || true
      c_ok "已生成 dingtalk/config.yml（440，属主 root:65534，凭据不经 sed 等命令行参数）${regen_note:+；$regen_note}"
      # 已存在容器时重启 webhook-dingtalk，确保新配置被加载（compose up -d 对 spec 未变的容器不会重启）
      if command -v docker >/dev/null 2>&1 && grep -qx 'webhook-dingtalk' <(docker ps -a --format '{{.Names}}' 2>/dev/null); then
        if ( cd "$TARGET" && docker compose restart webhook-dingtalk >/dev/null 2>&1 ); then
          c_ok "已重启 webhook-dingtalk 使新配置生效"
        else
          c_warn "webhook-dingtalk 重启失败，请手工执行：cd $TARGET && docker compose restart webhook-dingtalk"
        fi
      fi
    fi
  fi

  # ---- 由 .env 生成 Grafana 口令的 secrets 文件 ----
  # 目的：让口令不出现在 environment（docker inspect 可见），只以文件挂载进容器
  local gp secdir secfile
  gp="$(get_env GRAFANA_ADMIN_PASSWORD "$envf")"
  secdir="$TARGET/secrets"
  secfile="$secdir/grafana_admin_password"

  if [[ -z "$gp" ]]; then
    if [[ $DRY_RUN -eq 1 ]]; then
      c_plan "（干跑）.env 的 GRAFANA_ADMIN_PASSWORD 为空；真正执行时会中止并提示先填写"
    else
      die "GRAFANA_ADMIN_PASSWORD 未填写，无法生成 $secfile。请编辑 $envf 后重新运行本脚本。"
    fi
  elif [[ $DRY_RUN -eq 1 ]]; then
    c_plan "生成 $secfile（600）"
  else
    mkdir -p "$secdir"
    chmod 700 "$secdir"
    ( umask 077; printf '%s' "$gp" > "$secfile" ) || die "生成 $secfile 失败"     # 不加换行，Grafana 会原样当口令
    chmod 600 "$secfile"
    c_ok "已生成 secrets/grafana_admin_password（600，不入 environment）"
  fi
}

# ----------------------------- 4. htpasswd ----------------------------------
setup_htpasswd() {
  echo
  echo "--- 4/7 入口认证（Basic Auth 口令文件，阶段一由宿主 OpenResty 使用）---"

  local f="$TARGET/nginx/.htpasswd"
  if [[ -f "$f" ]]; then
    c_ok ".htpasswd 已存在，保留不覆盖"
    return 0
  fi
  if [[ $DRY_RUN -eq 1 ]]; then
    c_plan "交互输入口令，生成 $f（用户 $HTPASSWD_USER）"
    return 0
  fi

  command -v openssl >/dev/null 2>&1 || die "缺少 openssl（系统基础工具）：请先由运维/用户安装，如 apt install -y openssl；本脚本不会自动安装系统工具"
  local pass pass2 hash
  read -rsp "请设置监控入口口令（用户 ${HTPASSWD_USER}）: " pass; echo
  read -rsp "再输入一次确认: " pass2; echo
  [[ "$pass" == "$pass2" ]] || die "两次输入不一致"
  [[ ${#pass} -ge 8 ]] || die "口令至少 8 位"

  mkdir -p "$(dirname "$f")"
  hash="$(printf '%s\n' "$pass" | openssl passwd -apr1 -stdin)" || die "生成口令哈希失败（openssl passwd）"
  ( umask 077; printf '%s:%s\n' "$HTPASSWD_USER" "$hash" > "$f" ) || die "写入 $f 失败"
  chmod 640 "$f"
  c_ok "已生成 $f"
}

# ----------------------------- 5. 数据目录 ----------------------------------
setup_dirs() {
  echo
  echo "--- 5/7 数据目录 ---"
  for d in data/prometheus data/grafana data/alertmanager; do
    if [[ -d "$TARGET/$d" ]]; then
      c_skip "已存在：$d"
    elif [[ $DRY_RUN -eq 1 ]]; then
      c_plan "mkdir -p $TARGET/$d"
    else
      mkdir -p "$TARGET/$d"
      c_ok "创建 $d"
    fi
  done
}

# ----------------------------- 6. 启动 --------------------------------------
start() {
  echo
  echo "--- 6/7 启动 ---"
  if [[ $DRY_RUN -eq 1 ]]; then
    c_plan "cd $TARGET && docker compose up -d"
    return 0
  fi
  cd "$TARGET"
  if ! docker compose up -d; then
    c_err "若上面出现 'manifest unknown' / 'not found'：说明 docker-compose.yml 里某个镜像版本 tag 不存在，请核对镜像 tag 后重跑本脚本。"
    c_err "若上面出现网络超时/连接失败：请检查服务器到镜像仓库的网络（或配置镜像加速）后重跑本脚本。"
    die "docker compose up -d 失败（见上面输出）"
  fi
  echo
  sleep 5
  docker compose ps
}

# ----------------------------- 7. 验证 --------------------------------------
verify() {
  echo
  echo "--- 7/7 验证 ---"
  if [[ $DRY_RUN -eq 1 ]]; then
    c_plan "验证 targets 数量 / admin API 与 lifecycle 关闭 / webhook-dingtalk 运行 / 反代 401"
    return 0
  fi

  # 等 Prometheus 就绪
  local i=0
  until curl --noproxy '*' -sf -m 3 http://127.0.0.1:9090/-/ready >/dev/null 2>&1; do
    i=$((i+1)); [[ $i -gt 30 ]] && { c_err "Prometheus 30 秒未就绪，看日志：cd $TARGET && docker compose logs --tail=50 prometheus"; return 1; }
    sleep 1
  done
  c_ok "Prometheus 已就绪"

  local up total
  up=$(curl --noproxy '*' -s -m 5 http://127.0.0.1:9090/api/v1/targets | grep -o '"health":"up"' | wc -l || true)
  total=$(curl --noproxy '*' -s -m 5 http://127.0.0.1:9090/api/v1/targets | grep -o '"health":"' | wc -l || true)
  echo "         target: ${up}/${total} up（未替换 RDS 或探测机未装时会有 down，属正常）"

  local flags admin lifecycle
  flags="$(curl --noproxy '*' -fsS -m 5 http://127.0.0.1:9090/api/v1/status/flags 2>/dev/null || true)"
  if [[ -z "$flags" ]]; then
    die "无法读取 /api/v1/status/flags（Prometheus 未就绪或接口异常）。请查看：cd $TARGET && docker compose logs --tail=50 prometheus"
  fi
  admin="$(printf '%s' "$flags" | grep -o '"web.enable-admin-api":"[a-z]*"' | cut -d'"' -f4 || true)"
  lifecycle="$(printf '%s' "$flags" | grep -o '"web.enable-lifecycle":"[a-z]*"' | cut -d'"' -f4 || true)"
  if [[ "$admin" == "false" && "$lifecycle" == "false" ]]; then
    c_ok "admin API 与 lifecycle 均已关闭（安全基线 #1）"
  else
    die "安全基线未满足（web.enable-admin-api=${admin:-未知}，web.enable-lifecycle=${lifecycle:-未知}；要求均为 false）。请检查 docker-compose.yml：这两个布尔参数不要传 =false，也不要传裸参数（裸参数=开启），不传即默认 false；改完执行 cd $TARGET && docker compose up -d 后重跑本脚本。"
  fi

  # webhook-dingtalk 必须真正运行（配置属主/权限不对会 permission denied 循环重启）
  local wh="" j=0
  while true; do
    wh="$(cd "$TARGET" && docker compose ps --format '{{.Name}} {{.State}}' 2>/dev/null | awk '$1=="webhook-dingtalk"{print $2}' || true)"
    [[ "$wh" == "running" ]] && break
    j=$((j+1)); [[ $j -gt 15 ]] && break
    sleep 1
  done
  if [[ "$wh" == "running" ]]; then
    c_ok "webhook-dingtalk 运行中"
  else
    die "webhook-dingtalk 未运行（状态=${wh:-未知}）。查看日志：cd $TARGET && docker compose logs --tail=50 webhook-dingtalk；常见原因：/opt/monitoring/dingtalk/config.yml 属主/权限应为 root:65534（0:65534）、440（本脚本已自动校正）"
  fi

  local code
  code=$(curl --noproxy '*' -s -m 5 -o /dev/null -w '%{http_code}' "http://${SERVER3_IP}:9091/grafana/" || true)
  if [[ "$code" == "401" ]]; then
    c_ok "反代认证生效（401）"
  else
    c_warn "9091 入口当前返回 $code（预期 401）：基础安装阶段还没装宿主机 OpenResty 的 9091 入口，属正常；请继续执行 install.sh 的后续步骤。"
  fi

  echo
  c_ok "部署完成。入口：http://${SERVER3_IP}:9091/  （用户 $HTPASSWD_USER；阶段一由宿主机 OpenResty 提供）"
}

main() {
  check
  copy_files
  setup_env
  setup_htpasswd
  setup_dirs
  start
  verify
  echo
  echo "阶段一下一步："
  echo "  1) 按 docs/03 签发并部署证书；执行 deploy/openresty/install-s3-ui.sh 与 install-host-gateway.sh（SERVER3）"
  echo "  2) 到 SERVER1 / SERVER2 执行 deploy/server1-2-agent/install-agent.sh（绑定 127.0.0.1）及 OpenResty 9443 安装"
  echo "  3) 按 docs/07 验收（完整说明见 docs/00~07）"
}

main

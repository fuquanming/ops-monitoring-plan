#!/usr/bin/env bash
# =============================================================================
# 监控系统（阶段一）· 傻瓜式安装向导（唯一安装入口）
# =============================================================================
# 用法（需要 root，在终端里交互运行）：
#   sudo bash install.sh                  # 交互式向导（推荐）
#   sudo bash install.sh --role ca        # 直接指定角色：ca | server1 | server2 | server3
#
# 这个脚本只做一件事：把阶段一监控安装到当前这台机器上。
#   - 每一步都会先用白话说明要做什么，再执行，并打印结果；
#   - 缺少条件 / 失败 会立刻停下并告诉你怎么办，绝不静默跳过或悄悄继续；
#   - 不会卸载、不会改业务、不会执行 ufw enable/disable/reset/default。
# =============================================================================
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_EXAMPLE="$REPO_DIR/deploy/inventory/prod.env.example"
ENV_FILE="$REPO_DIR/deploy/inventory/prod.env"
CERTS_OUT="$REPO_DIR/out/phase1-certs"
CA_DIR="/root/monitoring-ca"
ROLE=""
APPLY_UFW=0
CONF_DIR=""
PROM_TLS_DIR="${PROMETHEUS_TLS_DIR:-/opt/monitoring/tls}"
TMPD=""
PHASE1_STATE_DIR="/etc/monitoring-phase1"
CREATED_LIST="$PHASE1_STATE_DIR/created-by-phase1.list"

# 记录"由阶段一创建"的文件（卸载时只清理这些，不会误删原有组件）
record_created() {
    local p="$1"
    mkdir -p "$PHASE1_STATE_DIR"
    chmod 700 "$PHASE1_STATE_DIR"
    if [[ ! -f "$CREATED_LIST" ]]; then
        : > "$CREATED_LIST"
        chmod 600 "$CREATED_LIST"
    fi
    if ! grep -qxF "$p" "$CREATED_LIST"; then
        printf '%s\n' "$p" >> "$CREATED_LIST"
    fi
}

# 安全写入 KEY=VALUE 到 .env（值可含 & / ? 等特殊字符，不经过 sed）
set_env_value() {
    local f="$1" k="$2" v="$3" tmp
    tmp="$(umask 077; mktemp "$(dirname "$f")/.env.tmp.XXXXXX")"
    K="$k" V="$v" awk 'BEGIN{k=ENVIRON["K"]; v=ENVIRON["V"]} index($0, k"=")==1 {print k"="v; hit=1; next} {print} END{if(!hit) print k"="v}' "$f" > "$tmp" \
        || { rm -f "$tmp"; die "写入 $f 失败（awk 报错）"; }
    mv "$tmp" "$f"
    chmod 600 "$f"
}

# ---------------------------------------------------------------------------
# 输出小工具（白话风格）
# ---------------------------------------------------------------------------
say()   { printf '%s\n' "$*"; }
title() { printf '\n==============================================================\n %s\n==============================================================\n' "$*"; }
step()  { printf '\n--- %s ---\n' "$*"; }
ok()    { printf '  [成功] %s\n' "$*"; }
info()  { printf '  [说明] %s\n' "$*"; }
warn()  { printf '  [注意] %s\n' "$*"; }
die()   { printf '\n[失败] %s\n' "$*" >&2; exit 1; }

confirm() { # confirm "问题" [默认值 y|n]
    local prompt="$1" def="${2:-y}" ans=""
    while true; do
        if [[ "$def" == "y" ]]; then
            if ! read -r -p "  $prompt [Y/n]: " ans; then return 1; fi
            ans="${ans:-y}"
        else
            if ! read -r -p "  $prompt [y/N]: " ans; then return 1; fi
            ans="${ans:-n}"
        fi
        case "$ans" in
            y|Y|yes|YES|是) return 0 ;;
            n|N|no|NO|否)   return 1 ;;
            *) printf '  请输入 y 或 n。\n' ;;
        esac
    done
}

usage() {
    cat <<'EOF'
监控系统（阶段一）· 傻瓜式安装向导（唯一安装入口）

用法（需要 root，在终端里交互运行）：
  sudo bash install.sh                  # 交互式向导（推荐）
  sudo bash install.sh --role ca        # 直接指定角色：ca | server1 | server2 | server3
  sudo bash install.sh --help           # 显示本帮助

说明：
  - 在证书机上运行：选“证书机”，生成内部 CA 和证书包；
  - 在 SERVER3 / SERVER1 / SERVER2 上分别运行：脚本会自动识别本机，按步骤安装；
  - 每一步都会先说明再执行；失败会停下并告诉你怎么办，不会静默跳过。
EOF
    exit 0
}

# ---------------------------------------------------------------------------
# 参数解析
# ---------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
    case "$1" in
        --role)
            [[ $# -ge 2 ]] || die "--role 缺少取值（ca | server1 | server2 | server3）"
            ROLE="$2"
            shift 2
            ;;
        -h|--help)
            usage
            ;;
        *)
            die "未知参数：$1（用 --help 查看用法）"
            ;;
    esac
done
case "$ROLE" in
    ""|ca|server1|server2|server3) ;;
    *) die "--role 只能是 ca | server1 | server2 | server3" ;;
esac

# ---------------------------------------------------------------------------
# 准备配置文件 prod.env
# ---------------------------------------------------------------------------
prepare_env_file() {
    if [[ ! -f "$ENV_FILE" ]]; then
        title "首次运行：生成配置文件"
        say "没有找到 $ENV_FILE，将根据模板生成，并问你三台服务器的 IP（直接回车用默认值）。"
        cp "$ENV_EXAMPLE" "$ENV_FILE"
        chmod 600 "$ENV_FILE"
        local pair k rest def label val
        for pair in \
            "SERVER1_IP:192.168.1.2:SERVER1（业务机）" \
            "SERVER2_IP:192.168.1.1:SERVER2（中间件机）" \
            "SERVER3_IP:192.168.1.3:SERVER3（监控主机）"; do
            k="${pair%%:*}"
            rest="${pair#*:}"
            def="${rest%%:*}"
            label="${rest#*:}"
            while true; do
                read -r -p "  $label IP [默认 $def]: " val || true
                val="${val:-$def}"
                if [[ "$val" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
                    break
                fi
                say "  IP 格式不对，请重新输入（例如 192.168.1.2）。"
            done
            sed -i "s/^${k}=.*/${k}=${val}/" "$ENV_FILE"
        done
        ok "已生成 $ENV_FILE"
    fi

    set -a
    # shellcheck disable=SC1090
    source "$ENV_FILE"
    set +a
    PROM_TLS_DIR="${PROMETHEUS_TLS_DIR:-/opt/monitoring/tls}"
    local v
    for v in SERVER1_IP SERVER2_IP SERVER3_IP DOCKER_GW_IP DOCKER_NETWORK_SUBNET \
             MONITOR_HTTPS_PORT MONITOR_UI_PORT NODE_EXPORTER_PORT TLS_DIR; do
        [[ -n "${!v:-}" ]] || die "$ENV_FILE 缺少配置项 $v，请补全后重跑。"
    done
    say ""
    say "当前配置（$ENV_FILE）："
    say "  SERVER1（业务机）    = $SERVER1_IP"
    say "  SERVER2（中间件机）  = $SERVER2_IP"
    say "  SERVER3（监控主机）  = $SERVER3_IP"
    say "  Docker 网关（S3）    = $DOCKER_GW_IP"
    if [[ "$SERVER1_IP" != "192.168.1.2" || "$SERVER2_IP" != "192.168.1.1" \
          || "$SERVER3_IP" != "192.168.1.3" || "$DOCKER_GW_IP" != "172.31.240.1" ]]; then
        say ""
        say "【注意】你使用了与默认值（192.168.1.2 / 192.168.1.1 / 192.168.1.3 / 172.31.240.1）不同的 IP："
        say "  - SERVER3 安装时，prometheus.yml 的采集目标与 SERVER2 探活地址会按本配置自动改写；"
        say "  - 基础监控栈的 IP 校验也会读取本配置的 SERVER3_IP；如仍有提示请按 docs/01、docs/05 核对。"
        if ! confirm "确认按以上 IP 继续？" n; then
            die "请先核对 IP（或按 docs/01 同步修改仓库配置）后重新运行本脚本。"
        fi
    fi
    if ! confirm "以上配置正确吗？" y; then
        die "请编辑 $ENV_FILE 修改配置后重新运行本脚本。"
    fi
}

# ---------------------------------------------------------------------------
# 本机 IP / 角色
# ---------------------------------------------------------------------------
detect_role_from_ip() {
    local out ip
    out="$(ip -4 -o addr show scope global)" || die "读取本机 IP 失败（请检查 iproute2 是否安装）。"
    while IFS= read -r ip; do
        [[ -z "$ip" ]] && continue
        if [[ "$ip" == "$SERVER1_IP" ]]; then printf 'server1\n'; return 0; fi
        if [[ "$ip" == "$SERVER2_IP" ]]; then printf 'server2\n'; return 0; fi
        if [[ "$ip" == "$SERVER3_IP" ]]; then printf 'server3\n'; return 0; fi
    done < <(awk '$2 !~ /^(docker|br-|veth|virbr)/ { split($4, a, "/"); print a[1] }' <<< "$out")
    return 1
}

choose_role() {
    local detected=""
    if detected="$(detect_role_from_ip)"; then
        say ""
        say "检测到本机 IP 匹配 $detected。"
        if confirm "按 $detected 安装？" y; then
            ROLE="$detected"
            return 0
        fi
    else
        say ""
        say "没有检测到本机 IP 属于 SERVER1/2/3（可能在证书机上，或者 IP 与配置不一致）。"
    fi
    local c=""
    while true; do
        say ""
        say "请选择这台机器要做什么："
        say "  1) 证书签发机（CA，只生成证书，不装监控）"
        say "  2) SERVER1（业务机，$SERVER1_IP）"
        say "  3) SERVER2（中间件机，$SERVER2_IP）"
        say "  4) SERVER3（监控主机，$SERVER3_IP）"
        say "  0) 退出"
        read -r -p "  请输入编号: " c || true
        case "$c" in
            1) ROLE="ca"; return 0 ;;
            2) ROLE="server1"; return 0 ;;
            3) ROLE="server2"; return 0 ;;
            4) ROLE="server3"; return 0 ;;
            0) die "已退出，未做任何改动。" ;;
            *) say "  编号不对，请重新输入。" ;;
        esac
    done
}

# ---------------------------------------------------------------------------
# 证书安装（server1/2/3 通用）
# ---------------------------------------------------------------------------
install_certs() {
    local role="$1" ip="$2"
    local tls_dir="${TLS_DIR:-/etc/monitoring-tls}"
    local need_prom=0
    if [[ "$role" == "server3" ]]; then need_prom=1; fi
    local prom_cn="${PROMETHEUS_CLIENT_CN:-prometheus}"

    local all_present=1
    if [[ ! -f "$tls_dir/ca.crt" || ! -f "$tls_dir/server.crt" || ! -f "$tls_dir/server.key" ]]; then
        all_present=0
    fi
    if [[ $need_prom -eq 1 ]]; then
        if [[ ! -f "$PROM_TLS_DIR/ca.crt" || ! -f "$PROM_TLS_DIR/prometheus.crt" || ! -f "$PROM_TLS_DIR/prometheus.key" ]]; then
            all_present=0
        fi
    fi
    if [[ $all_present -eq 1 ]]; then
        say "检测到本机已经安装过证书：$tls_dir"
        if confirm "保留现有证书，跳过证书安装？" y; then
            ok "沿用现有证书"
            return 0
        fi
        say "将用证书包覆盖现有证书。"
    fi

    local tmpd="" src="" bundle="/tmp/phase1-certs-$role.tar.gz"
    if [[ -e "$bundle" ]]; then
        if [[ -L "$bundle" ]]; then
            die "证书包不能是符号链接：$bundle。请由 root 重新复制证书包。"
        fi
        if [[ ! -f "$bundle" ]]; then
            die "证书包不是普通文件：$bundle"
        fi
        local owner mode
        owner="$(stat -c '%u' "$bundle" 2>/dev/null || true)"
        if [[ "$owner" != "0" ]]; then
            die "证书包属主不是 root（uid=${owner:-未知}）：$bundle。请由 root 重新复制证书包后重跑。"
        fi
        mode="$(stat -c '%a' "$bundle" 2>/dev/null || true)"
        if [[ "$mode" != "600" ]]; then
            warn "证书包权限是 $mode（建议 600），已自动收紧为 600：$bundle"
            chmod 600 "$bundle" || die "chmod 600 $bundle 失败"
        fi
        tmpd="$(mktemp -d /tmp/phase1-certs-extract.XXXXXX)"
        TMPD="$tmpd"
        tar xzf "$bundle" -C "$tmpd" || die "解压证书包失败：$bundle"
        src="$tmpd"
    elif [[ -d "$CERTS_OUT/$role" && -f "$CERTS_OUT/$role/server.crt" ]]; then
        src="$CERTS_OUT/$role"
    else
        die "未找到本机证书包。请先在证书机上运行 sudo bash install.sh（选 1 证书机），按提示把 /tmp/phase1-certs-$role.tar.gz 复制到本机 /tmp/ 后重跑本脚本。"
    fi

    local subj san
    subj="$(openssl x509 -in "$src/server.crt" -noout -subject -nameopt RFC2253 2>/dev/null || true)"
    if [[ "$subj" != *"CN=$role"* ]]; then
        die "证书 CN 不是 $role（实际：${subj:-无法读取}）。证书包可能放错了机器，请回证书机核对。"
    fi
    san="$(openssl x509 -in "$src/server.crt" -noout -text 2>/dev/null || true)"
    if [[ "$san" != *"IP Address:$ip"* ]]; then
        die "证书里没有 IP $ip（$role 需要的 SAN IP）。请回证书机重新签发并复制对应证书包。"
    fi
    if ! openssl verify -CAfile "$src/ca.crt" "$src/server.crt" >/dev/null 2>&1; then
        die "证书校验失败：server.crt 不是 ca.crt 签发的。请回证书机重新生成。"
    fi
    if [[ $need_prom -eq 1 ]]; then
        if [[ ! -f "$src/prometheus.crt" || ! -f "$src/prometheus.key" ]]; then
            die "SERVER3 的证书包里缺少 prometheus.crt / prometheus.key。请回证书机重新生成并复制。"
        fi
        local psubj
        psubj="$(openssl x509 -in "$src/prometheus.crt" -noout -subject -nameopt RFC2253 2>/dev/null || true)"
        if [[ "$psubj" != *"CN=$prom_cn"* ]]; then
            die "客户端证书 CN 不是 $prom_cn（实际：${psubj:-无法读取}）。"
        fi
        if ! openssl verify -CAfile "$src/ca.crt" "$src/prometheus.crt" >/dev/null 2>&1; then
            die "客户端证书校验失败：prometheus.crt 不是 ca.crt 签发的。"
        fi
    fi

    install -d -m 750 "$tls_dir"
    install -m 644 "$src/ca.crt" "$tls_dir/ca.crt"
    install -m 644 "$src/server.crt" "$tls_dir/server.crt"
    install -m 600 "$src/server.key" "$tls_dir/server.key"
    ok "服务端证书已安装到 $tls_dir"

    if [[ $need_prom -eq 1 ]]; then
        install -d -m 750 "$PROM_TLS_DIR"
        install -m 644 "$src/ca.crt" "$PROM_TLS_DIR/ca.crt"
        install -m 644 "$src/prometheus.crt" "$PROM_TLS_DIR/prometheus.crt"
        install -m 600 "$src/prometheus.key" "$PROM_TLS_DIR/prometheus.key"
        ok "Prometheus 客户端证书已安装到 $PROM_TLS_DIR"
    fi
    if [[ -n "$tmpd" ]]; then rm -rf "$tmpd"; TMPD=""; fi
}

# ---------------------------------------------------------------------------
# OpenResty 配置目录
# ---------------------------------------------------------------------------
detect_conf_dir() {
    local d prefix
    for d in /usr/local/openresty/nginx/conf/conf.d /etc/openresty/conf.d; do
        if [[ -d "$d" ]]; then printf '%s\n' "$d"; return 0; fi
    done
    prefix="$(openresty -V 2>&1 | tr ' ' '\n' | sed -n 's/^--prefix=//p' | head -1 || true)"
    if [[ -n "$prefix" && -d "$prefix/conf/conf.d" ]]; then
        printf '%s\n' "$prefix/conf/conf.d"
        return 0
    fi
    return 1
}

ensure_conf_dir() {
    if [[ -n "${CONF_DIR:-}" ]]; then return 0; fi
    CONF_DIR="$(detect_conf_dir || true)"
    if [[ -z "$CONF_DIR" ]]; then
        say "没有自动找到 OpenResty 的 conf.d 配置目录。"
    fi
    while true; do
        while [[ -z "$CONF_DIR" || ! -d "$CONF_DIR" ]]; do
            read -r -p "  请输入 OpenResty 配置目录（例如 /usr/local/openresty/nginx/conf/conf.d）: " CONF_DIR || true
            if [[ -z "$CONF_DIR" || ! -d "$CONF_DIR" ]]; then
                say "  目录不存在：${CONF_DIR:-空}，请重新输入。"
                CONF_DIR=""
            fi
        done
        local real_conf
        real_conf="$(readlink -f "$CONF_DIR" 2>/dev/null || echo "$CONF_DIR")"
        say "将使用 OpenResty 配置目录：$CONF_DIR"
        if [[ "$real_conf" != "$CONF_DIR" ]]; then
            info "该目录真实路径：$real_conf（符号链接别名；安装/卸载都按真实路径去重，不会重复处理）"
        fi
        if confirm "这个目录对吗？" y; then
            return 0
        fi
        CONF_DIR=""
    done
}

# ---------------------------------------------------------------------------
# 防火墙（只新增监控专用 allow，并记录；不启用/不重置 ufw）
# ---------------------------------------------------------------------------
print_manual_ufw_rules() {
    local role="$1"
    say "请由运维手工添加以下监控专用放行规则（只新增 allow，不改 ufw 开关/默认策略/原有规则）："
    case "$role" in
        server1|server2)
            say "  ufw allow from $SERVER3_IP to any port $MONITOR_HTTPS_PORT proto tcp"
            ;;
        server3)
            say "  ufw allow from $SERVER1_IP to any port $MONITOR_UI_PORT proto tcp"
            say "  ufw allow from $SERVER2_IP to any port $MONITOR_UI_PORT proto tcp"
            say "  ufw allow from $DOCKER_NETWORK_SUBNET to any port $MONITOR_HTTPS_PORT proto tcp"
            ;;
    esac
}

ask_ufw() {
    local role="$1"
    say ""
    say "防火墙说明：阶段一需要放行监控端口（只新增监控专用 allow 规则，不改 ufw 开关、默认策略和原有规则）。"
    if confirm "是否让脚本自动添加监控专用防火墙规则？" y; then
        local active=0
        if command -v ufw >/dev/null 2>&1; then
            if ufw status 2>&1 | grep -q '^Status: active'; then active=1; fi
        fi
        if [[ $active -eq 1 ]]; then
            APPLY_UFW=1
            ok "将自动添加监控专用 ufw 规则（会记录，卸载时自动删除）"
        else
            say "检测到 ufw 未安装或未启用：本脚本不会安装/启用 ufw。"
            if ! confirm "改为不自动添加防火墙规则，稍后由运维按 docs/02 手工放行？" y; then
                die "已取消。请先确认防火墙状态后重跑。"
            fi
            APPLY_UFW=0
            print_manual_ufw_rules "$role"
        fi
    else
        APPLY_UFW=0
        print_manual_ufw_rules "$role"
    fi
}

# ---------------------------------------------------------------------------
# 证书到期定时任务
# ---------------------------------------------------------------------------
install_cert_cron() {
    local role="$1"
    local cron_file="/etc/cron.d/monitoring-cert-expiry"
    local script="$REPO_DIR/deploy/certs/cert-expiry-textfile.sh"
    local out="${CERT_EXPIRY_TEXTFILE:-/var/lib/node_exporter/textfile/tls_cert_expiry.prom}"
    local tls_dir="${TLS_DIR:-/etc/monitoring-tls}"
    local extra=""
    if [[ "$role" == "server3" ]]; then extra=" --extra-dir $PROM_TLS_DIR"; fi
    local line="0 3 * * * root /bin/bash $script --host $role --tls-dir $tls_dir${extra} --out $out"

    if [[ -f "$cron_file" ]]; then
        local cur
        cur="$(cat "$cron_file")"
        if [[ "$cur" == "$line" ]]; then
            info "证书到期定时任务已存在且一致：$cron_file"
        else
            say "已存在的 $cron_file 内容不同："
            say "  现有：$cur"
            say "  期望：$line"
            confirm "覆盖为期望内容？" y || die "已取消。请手工核对 $cron_file 后重跑。"
            printf '%s\n' "$line" > "$cron_file"
            chmod 644 "$cron_file"
            ok "已更新 $cron_file"
        fi
    else
        printf '%s\n' "$line" > "$cron_file"
        chmod 644 "$cron_file"
        ok "已写入 $cron_file"
    fi

    say "立即执行一次证书到期指标脚本……"
    # shellcheck disable=SC2086
    /bin/bash "$script" --host "$role" --tls-dir "$tls_dir" $extra --out "$out" \
        || die "证书到期指标脚本执行失败（见上面输出）。"
    ok "证书到期指标已生成：$out"
}

# ---------------------------------------------------------------------------
# 角色：证书签发机（CA）
# ---------------------------------------------------------------------------
role_ca() {
    title "证书签发机（CA）：生成内部 CA 与证书"
    step "1/4 检查工具"
    command -v openssl >/dev/null 2>&1 || die "缺少 openssl。请先安装 openssl 后重跑。"
    ok "openssl 可用：$(openssl version)"

    step "2/4 准备内部 CA"
    if [[ -f "$CA_DIR/ca.key" && -f "$CA_DIR/ca.crt" ]]; then
        info "检测到已有内部 CA：$CA_DIR（不会覆盖）"
        confirm "继续使用这个 CA 签发证书？" y || die "已取消。如需重建 CA，请先手工备份并移走 $CA_DIR 后重跑。"
    elif [[ -e "$CA_DIR/ca.key" || -e "$CA_DIR/ca.crt" ]]; then
        die "$CA_DIR 下只有部分 CA 文件（ca.key / ca.crt 不成对）。请人工检查后重跑。"
    else
        say "将在 $CA_DIR 生成内部 CA。CA 私钥只保存在这台证书机上，不要复制到任何服务器。"
        confirm "现在生成内部 CA？" y || die "已取消。"
        bash "$REPO_DIR/deploy/certs/init-ca.sh" --ca-dir "$CA_DIR" --cn monitoring-ca \
            || die "生成内部 CA 失败（见上面输出）。"
        ok "内部 CA 已生成：$CA_DIR"
    fi

    step "3/4 签发证书"
    if [[ -d "$CERTS_OUT" ]] && [[ -n "$(ls -A "$CERTS_OUT" 2>/dev/null || true)" ]]; then
        say "证书输出目录已有文件：$CERTS_OUT"
        if ! confirm "删除旧输出并重新生成？" n; then
            die "已取消。请先手工移走 $CERTS_OUT 后重跑。"
        fi
        rm -rf "$CERTS_OUT"
    fi
    mkdir -p "$CERTS_OUT"
    bash "$REPO_DIR/deploy/certs/issue-server.sh" --ca-dir "$CA_DIR" --name server1 --cn server1 \
        --san-ip "$SERVER1_IP" --out-dir "$CERTS_OUT/server1" || die "签发 SERVER1 证书失败（见上面输出）。"
    bash "$REPO_DIR/deploy/certs/issue-server.sh" --ca-dir "$CA_DIR" --name server2 --cn server2 \
        --san-ip "$SERVER2_IP" --out-dir "$CERTS_OUT/server2" || die "签发 SERVER2 证书失败（见上面输出）。"
    bash "$REPO_DIR/deploy/certs/issue-server.sh" --ca-dir "$CA_DIR" --name server3 --cn server3 \
        --san-ip "$DOCKER_GW_IP" --out-dir "$CERTS_OUT/server3" || die "签发 SERVER3 证书失败（见上面输出）。"
    bash "$REPO_DIR/deploy/certs/issue-client.sh" --ca-dir "$CA_DIR" --name prometheus --cn prometheus \
        --out-dir "$CERTS_OUT/prometheus" || die "签发 Prometheus 客户端证书失败（见上面输出）。"

    cp -a "$CA_DIR/ca.crt" "$CERTS_OUT/server1/ca.crt"
    cp -a "$CA_DIR/ca.crt" "$CERTS_OUT/server2/ca.crt"
    cp -a "$CA_DIR/ca.crt" "$CERTS_OUT/server3/ca.crt"
    cp -a "$CERTS_OUT/prometheus/prometheus.crt" "$CERTS_OUT/server3/prometheus.crt"
    cp -a "$CERTS_OUT/prometheus/prometheus.key" "$CERTS_OUT/server3/prometheus.key"
    chmod 600 "$CERTS_OUT"/*/server.key "$CERTS_OUT/server3/prometheus.key"
    tar czf "$CERTS_OUT/phase1-certs-server1.tar.gz" -C "$CERTS_OUT/server1" .
    tar czf "$CERTS_OUT/phase1-certs-server2.tar.gz" -C "$CERTS_OUT/server2" .
    tar czf "$CERTS_OUT/phase1-certs-server3.tar.gz" -C "$CERTS_OUT/server3" .
    chmod 600 "$CERTS_OUT"/phase1-certs-server*.tar.gz
    ok "证书已生成到 $CERTS_OUT"

    step "4/4 复制证书到三台服务器"
    say "每台服务器需要自己的证书包，复制到对应服务器的 /tmp/ 下："
    say "  scp $CERTS_OUT/phase1-certs-server1.tar.gz root@$SERVER1_IP:/tmp/"
    say "  scp $CERTS_OUT/phase1-certs-server2.tar.gz root@$SERVER2_IP:/tmp/"
    say "  scp $CERTS_OUT/phase1-certs-server3.tar.gz root@$SERVER3_IP:/tmp/"
    if confirm "现在由脚本自动复制？（会提示输入各服务器 root 密码）" y; then
        scp "$CERTS_OUT/phase1-certs-server1.tar.gz" "root@$SERVER1_IP:/tmp/" \
            || die "复制到 SERVER1（$SERVER1_IP）失败。请手工执行上面的 scp 命令。"
        ok "已复制到 SERVER1"
        scp "$CERTS_OUT/phase1-certs-server2.tar.gz" "root@$SERVER2_IP:/tmp/" \
            || die "复制到 SERVER2（$SERVER2_IP）失败。请手工执行上面的 scp 命令。"
        ok "已复制到 SERVER2"
        scp "$CERTS_OUT/phase1-certs-server3.tar.gz" "root@$SERVER3_IP:/tmp/" \
            || die "复制到 SERVER3（$SERVER3_IP）失败。请手工执行上面的 scp 命令。"
        ok "已复制到 SERVER3"
    else
        say "请手工执行上面的 3 条 scp 命令，复制完再继续。"
    fi

    say ""
    ok "证书机的工作完成了。"
    say "下一步，按顺序到三台服务器上执行（每台都要先有整个 ops-monitoring-plan 文件夹）："
    say "  1) SERVER3（$SERVER3_IP）"
    say "  2) SERVER1（$SERVER1_IP）"
    say "  3) SERVER2（$SERVER2_IP）"
    say "命令都是： cd $REPO_DIR && sudo bash install.sh"
}

# ---------------------------------------------------------------------------
# 角色：SERVER2 外部探活脚本
# ---------------------------------------------------------------------------
install_probe_server2() {
    local dt="/etc/monitoring-probe/dingtalk"
    if [[ -f "$dt" ]]; then
        info "检测到已有钉钉配置：$dt"
    else
        say "SERVER2 外部探活需要钉钉机器人配置文件：$dt（权限 600，两行：webhook URL、加签 secret）"
        confirm "现在创建它吗？" y || die "请先创建 $dt 后重跑本脚本。"
        local webhook="" secret=""
        while true; do
            if ! read -rs -p "  钉钉 webhook（第一行，输入不回显）: " webhook; then
                die "无法读取输入（请在交互终端运行本脚本）。"
            fi
            printf '\n'
            if [[ -n "$webhook" ]]; then break; fi
            say "  webhook 不能为空，请重新输入。"
        done
        if ! read -rs -p "  钉钉加签 secret（第二行，不启用加签直接回车，输入不回显）: " secret; then
            die "无法读取输入（请在交互终端运行本脚本）。"
        fi
        printf '\n'
        install -d -m 700 /etc/monitoring-probe
        ( umask 077; printf '%s\n%s\n' "$webhook" "$secret" > "$dt" )
        chmod 600 "$dt"
        record_created "$dt"
        ok "已创建 $dt"
    fi

    if [[ -f /usr/local/sbin/probe-monitoring.sh ]]; then
        if cmp -s "$REPO_DIR/deploy/server2-external-probe/probe-monitoring.sh" /usr/local/sbin/probe-monitoring.sh; then
            info "探活脚本已是最新：/usr/local/sbin/probe-monitoring.sh"
        else
            local bk_dir="/var/backups/monitoring-phase1"
            local bk="$bk_dir/probe-monitoring.sh.before-phase1-$(date +%F-%H%M%S)"
            install -d -m 700 "$bk_dir"
            cp -a /usr/local/sbin/probe-monitoring.sh "$bk" || die "备份旧探活脚本失败：$bk"
            info "已备份原有探活脚本到：$bk（卸载时不会自动删除原有脚本）"
            install -m 755 "$REPO_DIR/deploy/server2-external-probe/probe-monitoring.sh" \
                /usr/local/sbin/probe-monitoring.sh || die "更新探活脚本失败。"
            ok "探活脚本已更新：/usr/local/sbin/probe-monitoring.sh"
        fi
    else
        install -m 755 "$REPO_DIR/deploy/server2-external-probe/probe-monitoring.sh" \
            /usr/local/sbin/probe-monitoring.sh || die "安装探活脚本失败。"
        record_created /usr/local/sbin/probe-monitoring.sh
        ok "探活脚本已安装：/usr/local/sbin/probe-monitoring.sh"
    fi

    local cron_paths=() p
    for p in /etc/crontab /etc/cron.d /var/spool/cron; do
        if [[ -e "$p" ]]; then cron_paths+=("$p"); fi
    done
    local existing=""
    if [[ ${#cron_paths[@]} -gt 0 ]]; then
        existing="$(grep -R "probe-monitoring" "${cron_paths[@]}" || true)"
    fi
    if [[ -n "$existing" ]]; then
        say "检测到已有探活 cron："
        printf '%s\n' "$existing" | sed 's/^/    /'
        if [[ "$existing" != *"/usr/local/sbin/probe-monitoring.sh"* ]]; then
            say "注意：现有 cron 调用的路径不是 /usr/local/sbin/probe-monitoring.sh，请核对是否需要修改。"
            confirm "继续（保留现有 cron 不改）？" n || die "请先把 cron 路径改为 /usr/local/sbin/probe-monitoring.sh 后重跑。"
        fi
    else
        say "没有检测到探活 cron。"
        if confirm "创建 /etc/cron.d/monitoring-probe（每 2 分钟运行一次探活）？" y; then
            printf '*/2 * * * * root SERVER3_IP=%s /usr/local/sbin/probe-monitoring.sh\n' "$SERVER3_IP" > /etc/cron.d/monitoring-probe
            chmod 644 /etc/cron.d/monitoring-probe
            record_created /etc/cron.d/monitoring-probe
            ok "已创建 /etc/cron.d/monitoring-probe"
        else
            die "没有探活 cron 外部探活就不会运行。请手工配置后重跑。"
        fi
    fi
}

# ---------------------------------------------------------------------------
# 自检：SERVER1 / SERVER2
# ---------------------------------------------------------------------------
self_check_server12() {
    local role="$1" ip="$2"
    local fail=0 code t_out t_out2
    say "开始本机自检……"
    code="$(curl --noproxy '*' -s -m 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:${NODE_EXPORTER_PORT}/metrics" || true)"
    if [[ "$code" == "200" ]]; then
        ok "node_exporter 本机 9100 正常（200）"
    else
        say "  [未通过] node_exporter 返回 $code（预期 200）"
        fail=1
    fi
    if ss -lntp | grep -qF "${ip}:${MONITOR_HTTPS_PORT}"; then
        ok "OpenResty 已监听 ${ip}:${MONITOR_HTTPS_PORT}"
    else
        say "  [未通过] 没有监听到 ${ip}:${MONITOR_HTTPS_PORT}"
        fail=1
    fi
    t_out="$(mktemp /tmp/phase1-selfcheck-openresty.XXXXXX)"
    if openresty -t >"$t_out" 2>&1; then
        ok "openresty -t 通过"
    else
        cat "$t_out" >&2
        say "  [未通过] openresty -t 失败"
        fail=1
    fi
    rm -f "$t_out"
    t_out2="$(mktemp /tmp/phase1-selfcheck-openrestyT.XXXXXX)"
    if openresty -T >"$t_out2" 2>&1 \
        && grep -q 'monitoring-9443\.conf' "$t_out2"; then
        ok "配置已被 OpenResty 加载"
    else
        say "  [未通过] OpenResty 没有加载 monitoring-9443.conf"
        fail=1
    fi
    rm -f "$t_out2"
    if [[ "$role" == "server2" ]]; then
        if SERVER3_IP="$SERVER3_IP" bash /usr/local/sbin/probe-monitoring.sh --dry-run; then
            ok "外部探活自检通过（3/3 正常）"
        else
            say "  [未通过] 外部探活自检失败"
            fail=1
        fi
    fi
    if [[ $fail -ne 0 ]]; then
        die "本机自检未通过，请按上面提示处理后重新运行 sudo bash install.sh。"
    fi
}

# 判断本机是否已经安装过阶段一（用于"再次运行 install.sh = 只做自检"）
already_installed() {
    local role="$1" tls_dir="${TLS_DIR:-/etc/monitoring-tls}"
    local ui_htpasswd="${UI_HTPASSWD:-/etc/monitoring-openresty/htpasswd}"
    case "$role" in
        server1)
            [[ -f "$tls_dir/server.crt" && -f "$tls_dir/server.key" && -f "$tls_dir/ca.crt" \
               && -f /etc/systemd/system/node_exporter.service \
               && -f /etc/cron.d/monitoring-cert-expiry ]]
            ;;
        server2)
            [[ -f "$tls_dir/server.crt" && -f "$tls_dir/server.key" && -f "$tls_dir/ca.crt" \
               && -f /etc/systemd/system/node_exporter.service \
               && -f /etc/cron.d/monitoring-cert-expiry \
               && -f /usr/local/sbin/probe-monitoring.sh ]]
            ;;
        server3)
            [[ -f "$tls_dir/server.crt" && -f "$tls_dir/server.key" && -f "$tls_dir/ca.crt" \
               && -f "$PROM_TLS_DIR/prometheus.crt" \
               && -f /opt/monitoring/.env \
               && -f "$ui_htpasswd" \
               && -f /etc/systemd/system/node_exporter.service \
               && -f /etc/cron.d/monitoring-cert-expiry \
               && base_stack_running ]]
            ;;
    esac
}

# 基础监控栈配置存在且全部服务容器都在运行（只看 State=running，不判 health；无 profile 服务）
base_stack_running() {
    local expected running
    [[ -f /opt/monitoring/docker-compose.yml ]] || return 1
    expected="$(docker compose -f /opt/monitoring/docker-compose.yml config --services 2>/dev/null | wc -l | tr -d ' ' || true)"
    running="$(docker compose -f /opt/monitoring/docker-compose.yml ps --format '{{.Name}} {{.State}}' 2>/dev/null | awk '$2=="running"{c++} END{print c+0}' || true)"
    [[ "$expected" =~ ^[0-9]+$ && "$expected" -gt 0 && "$running" == "$expected" ]]
}

# 确保 /opt/monitoring/dingtalk/config.yml 可被 webhook-dingtalk（gid 65534）读取、且宿主 uid 65534 不能改写：
# 属主 root(0)、属组 65534、权限 440。返回 1 表示缺失/异常（符号链接、非普通文件、校正失败），调用方应重跑基础安装或人工处理。
ensure_dingtalk_config_perm() {
    local f="/opt/monitoring/dingtalk/config.yml" owner mode d_owner d_mode p_owner p_mode
    if [[ -L /opt/monitoring ]]; then
        say "  [注意] /opt/monitoring 是符号链接，无法安全校正配置目录，请人工检查"
        return 1
    fi
    if [[ -d /opt/monitoring ]]; then
        p_owner="$(stat -c '%u:%g' /opt/monitoring 2>/dev/null || true)"
        p_mode="$(stat -c '%a' /opt/monitoring 2>/dev/null || true)"
        if [[ "$p_owner" != "0:0" || "$p_mode" != "755" ]]; then
            chown root:root /opt/monitoring || return 1
            chmod 755 /opt/monitoring || return 1
            say "已校正 /opt/monitoring 目录属主/权限：${p_owner:-未知} ${p_mode:-未知} → 0:0 755"
        fi
    fi
    if [[ -L /opt/monitoring/dingtalk ]]; then
        say "  [注意] /opt/monitoring/dingtalk 是符号链接，无法安全校正 config.yml，请人工检查"
        return 1
    fi
    if [[ -d /opt/monitoring/dingtalk ]]; then
        d_owner="$(stat -c '%u:%g' /opt/monitoring/dingtalk 2>/dev/null || true)"
        d_mode="$(stat -c '%a' /opt/monitoring/dingtalk 2>/dev/null || true)"
        if [[ "$d_owner" != "0:0" || "$d_mode" != "755" ]]; then
            chown root:root /opt/monitoring/dingtalk || return 1
            chmod 755 /opt/monitoring/dingtalk || return 1
            say "已校正 /opt/monitoring/dingtalk 目录属主/权限：${d_owner:-未知} ${d_mode:-未知} → 0:0 755"
        fi
    fi
    if [[ ! -e "$f" && ! -L "$f" ]]; then
        say "  [注意] 缺少 $f（webhook-dingtalk 需要它），将重新运行基础安装脚本生成"
        return 1
    fi
    if [[ -L "$f" || ! -f "$f" ]]; then
        say "  [注意] $f 不是普通文件（符号链接或目录），请人工检查"
        return 1
    fi
    owner="$(stat -c '%u:%g' "$f" 2>/dev/null || true)"
    mode="$(stat -c '%a' "$f" 2>/dev/null || true)"
    if [[ "$owner" == "0:65534" && "$mode" == "440" ]]; then
        return 0
    fi
    chmod 440 "$f" || return 1
    chown 0:65534 "$f" || return 1
    say "已校正 $f 属主/权限：${owner:-未知} ${mode:-未知} → 0:65534 440"
    return 0
}

# ---------------------------------------------------------------------------
# 角色：SERVER1 / SERVER2
# ---------------------------------------------------------------------------
role_server12() {
    local role="$1" ip="$2"
    local total=6
    if [[ "$role" == "server2" ]]; then total=7; fi
    title "安装阶段一监控 · $role（$ip）"

    if already_installed "$role"; then
        say "检测到本机已经安装过阶段一监控。"
        if confirm "只做自检（不改动任何配置）？" y; then
            self_check_server12 "$role" "$ip"
            ok "$role 自检通过。"
            return 0
        fi
        say "将重新执行安装步骤（每一步都会再问你）。"
    fi

    step "1/$total 检查环境"
    local c
    for c in curl openssl tar systemctl ss ip sha256sum; do
        command -v "$c" >/dev/null 2>&1 || die "缺少系统命令 $c。请先让运维安装后再重跑本脚本。"
    done
    if ! command -v openresty >/dev/null 2>&1; then
        die "未检测到宿主机 OpenResty。请先让运维安装固定版本 OpenResty（不是 Docker 版），确认 openresty -t 通过后重跑。"
    fi
    ok "OpenResty 已安装：$(openresty -v 2>&1 | head -1)"
    local local_ips=""
    if ! local_ips="$(ip -4 -o addr show scope global | awk '{ split($4, a, "/"); print a[1] }' | tr '\n' ' ')"; then
        die "读取本机 IP 失败（ip 命令报错）。"
    fi
    if [[ " $local_ips " != *" $ip "* ]]; then
        say "本机 IP 列表：${local_ips:-无}"
        if ! confirm "配置里 $role 的 IP 是 $ip，本机没有这个 IP。仍要继续吗？" n; then
            die "已取消。请检查是否在正确的机器上，或修改 prod.env 后重跑。"
        fi
    fi

    step "2/$total 安装证书"
    install_certs "$role" "$ip"

    step "3/$total 安装 node_exporter（只监听本机 127.0.0.1:9100）"
    confirm "现在安装/校正 node_exporter？" y || die "已取消。"
    bash "$REPO_DIR/deploy/server1-2-agent/install-agent.sh" --bind-address 127.0.0.1 --cleanup-old-ufw \
        || die "node_exporter 安装失败（见上面输出）。"

    step "4/$total 安装 OpenResty ${MONITOR_HTTPS_PORT} 监控入口"
    ensure_conf_dir
    ask_ufw "$role"
    local -a gw_args=(--env-file "$ENV_FILE" --role "$role" --bind-ip "$ip" --conf-dir "$CONF_DIR")
    if [[ $APPLY_UFW -eq 1 ]]; then gw_args+=(--apply-ufw); fi
    confirm "现在安装 ${MONITOR_HTTPS_PORT} 监控入口（${ip}:${MONITOR_HTTPS_PORT}）？" y || die "已取消。"
    bash "$REPO_DIR/deploy/openresty/install-host-gateway.sh" "${gw_args[@]}" \
        || die "${MONITOR_HTTPS_PORT} 入口安装失败（见上面输出）。"

    step "5/$total 安装证书到期定时任务"
    install_cert_cron "$role"

    if [[ "$role" == "server2" ]]; then
        step "6/$total 安装外部探活脚本（SERVER2 专用）"
        install_probe_server2
    fi

    step "$total/$total 本机自检"
    self_check_server12 "$role" "$ip"
    ok "$role 安装完成。"
    if [[ "$role" == "server1" ]]; then
        say "下一步：到 SERVER2（$SERVER2_IP）执行：cd $REPO_DIR && sudo bash install.sh"
    else
        say "下一步：三台都装完后，回到 SERVER3 再运行一次 sudo bash install.sh 做最终自检。"
    fi
}

# ---------------------------------------------------------------------------
# 自检：SERVER3
# ---------------------------------------------------------------------------
prom_count_up() {
    local q="$1" out cnt
    out="$(curl --noproxy '*' -sG -m 5 'http://127.0.0.1:9090/api/v1/query' --data-urlencode "query=$q" || true)"
    cnt="$(grep -o '"value":\[[^]]*,"1"\]' <<< "$out" | wc -l || true)"
    printf '%s\n' "$(printf '%s' "$cnt" | tr -d ' ')"
}

self_check_server3() {
    local strict_node="${1:-0}"
    local fail=0 code t_out i
    say "开始 SERVER3 本机自检……"

    code="$(curl --noproxy '*' -s -m 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:${NODE_EXPORTER_PORT}/metrics" || true)"
    if [[ "$code" == "200" ]]; then
        ok "node_exporter 本机 9100 正常（200）"
    else
        say "  [未通过] node_exporter 返回 $code（预期 200）"
        fail=1
    fi

    code="$(curl --noproxy '*' -s -m 5 -o /dev/null -w '%{http_code}' "http://${SERVER3_IP}:${MONITOR_UI_PORT}/grafana/" || true)"
    if [[ "$code" == "401" ]]; then
        ok "管理入口 ${MONITOR_UI_PORT} 正常（未登录返回 401）"
    else
        say "  [未通过] 管理入口返回 $code（预期 401）"
        fail=1
    fi

    t_out="$(mktemp /tmp/phase1-selfcheck-openresty.XXXXXX)"
    if openresty -t >"$t_out" 2>&1; then
        ok "openresty -t 通过"
    else
        cat "$t_out" >&2
        say "  [未通过] openresty -t 失败"
        fail=1
    fi
    rm -f "$t_out"

    local ps_out="" running="" expected=""
    if ! ps_out="$(cd /opt/monitoring && docker compose ps --format '{{.Name}} {{.State}}')"; then
        say "  [未通过] 无法读取监控容器状态（docker compose ps 失败）"
        fail=1
    else
        running="$(awk '$2=="running"{c++} END{print c+0}' <<< "$ps_out")"
        if ! expected="$(cd /opt/monitoring && docker compose config --services | wc -l | tr -d ' ')"; then
            say "  [未通过] 无法读取 docker-compose.yml 的服务列表"
            fail=1
            expected=0
        fi
        if [[ "$expected" -gt 0 && "$running" == "$expected" ]]; then
            ok "监控容器全部运行中（$running/$expected）"
        else
            say "  [未通过] 监控容器运行数量 $running/$expected（执行 docker compose -f /opt/monitoring/docker-compose.yml ps 查看）"
            fail=1
        fi
    fi

    # 等 Prometheus 就绪（最多 30 秒）再查目标状态，避免刚启动就误判
    for i in $(seq 1 30); do
        if curl --noproxy '*' -sf -m 3 http://127.0.0.1:9090/-/ready >/dev/null 2>&1; then break; fi
        sleep 1
    done

    # 安全基线：admin API 与 lifecycle 均须关闭；dingtalk/config.yml 属主/权限须正确（webhook-dingtalk 以 gid 65534 运行）
    local flags_out="" admin_flag="" lc_flag="" dt_owner="" dt_mode=""
    flags_out="$(curl --noproxy '*' -fsS -m 5 http://127.0.0.1:9090/api/v1/status/flags 2>/dev/null || true)"
    if [[ -z "$flags_out" ]]; then
        say "  [未通过] 读不到 /api/v1/status/flags（无法确认 admin API/lifecycle 已关闭）"
        fail=1
    else
        admin_flag="$(printf '%s' "$flags_out" | grep -o '"web.enable-admin-api":"[a-z]*"' | cut -d'"' -f4 || true)"
        lc_flag="$(printf '%s' "$flags_out" | grep -o '"web.enable-lifecycle":"[a-z]*"' | cut -d'"' -f4 || true)"
        if [[ "$admin_flag" == "false" && "$lc_flag" == "false" ]]; then
            ok "admin API 与 lifecycle 均已关闭"
        else
            say "  [未通过] 安全基线未满足（web.enable-admin-api=${admin_flag:-未知}，web.enable-lifecycle=${lc_flag:-未知}，要求均为 false）"
            fail=1
        fi
    fi
    if [[ -f /opt/monitoring/dingtalk/config.yml && ! -L /opt/monitoring/dingtalk/config.yml ]]; then
        dt_owner="$(stat -c '%u:%g' /opt/monitoring/dingtalk/config.yml 2>/dev/null || true)"
        dt_mode="$(stat -c '%a' /opt/monitoring/dingtalk/config.yml 2>/dev/null || true)"
        if [[ "$dt_owner" == "0:65534" && "$dt_mode" == "440" ]]; then
            ok "dingtalk/config.yml 属主/权限正确（0:65534 440）"
        else
            say "  [未通过] dingtalk/config.yml 属主/权限异常：${dt_owner:-未知} ${dt_mode:-未知}（期望 0:65534 440）"
            fail=1
        fi
    else
        say "  [未通过] /opt/monitoring/dingtalk/config.yml 不存在或不是普通文件（webhook-dingtalk 无法启动）"
        fail=1
    fi
    local dt_dir_owner="" dt_dir_mode="" mon_dir_owner="" mon_dir_mode=""
    if [[ -d /opt/monitoring && ! -L /opt/monitoring ]]; then
        mon_dir_owner="$(stat -c '%u:%g' /opt/monitoring 2>/dev/null || true)"
        mon_dir_mode="$(stat -c '%a' /opt/monitoring 2>/dev/null || true)"
        if [[ "$mon_dir_owner" == "0:0" && "$mon_dir_mode" == "755" ]]; then
            ok "监控目录属主/权限正确（0:0 755）"
        else
            say "  [未通过] 监控目录属主/权限异常：${mon_dir_owner:-未知} ${mon_dir_mode:-未知}（期望 0:0 755）"
            fail=1
        fi
    else
        say "  [未通过] /opt/monitoring 不存在或不是目录/是符号链接"
        fail=1
    fi
    if [[ -d /opt/monitoring/dingtalk && ! -L /opt/monitoring/dingtalk ]]; then
        dt_dir_owner="$(stat -c '%u:%g' /opt/monitoring/dingtalk 2>/dev/null || true)"
        dt_dir_mode="$(stat -c '%a' /opt/monitoring/dingtalk 2>/dev/null || true)"
        if [[ "$dt_dir_owner" == "0:0" && "$dt_dir_mode" == "755" ]]; then
            ok "dingtalk 目录属主/权限正确（0:0 755）"
        else
            say "  [未通过] dingtalk 目录属主/权限异常：${dt_dir_owner:-未知} ${dt_dir_mode:-未知}（期望 0:0 755）"
            fail=1
        fi
    else
        say "  [未通过] /opt/monitoring/dingtalk 不存在或不是目录/是符号链接"
        fail=1
    fi

    local self_up="" node_up=""
    for i in $(seq 1 20); do
        self_up="$(prom_count_up 'up{job=~"prometheus|alertmanager|grafana|cadvisor"}')"
        if [[ "$self_up" == "4" ]]; then break; fi
        sleep 1
    done
    if [[ "$self_up" == "4" ]]; then
        ok "监控自身 4 个组件全部 UP"
    else
        say "  [未通过] 监控自身 UP 数量：$self_up/4（检查 Prometheus /targets）"
        fail=1
    fi
    if [[ "$strict_node" == "1" ]]; then
        for i in $(seq 1 20); do
            node_up="$(prom_count_up 'up{job="node"}')"
            if [[ "$node_up" == "3" ]]; then break; fi
            sleep 1
        done
        if [[ "$node_up" == "3" ]]; then
            ok "三台主机 node 指标全部 UP（3/3）"
        else
            say "  [未通过] 三台主机 node 指标当前 UP：$node_up/3（SERVER1/SERVER2 是否还没装好？全部装完后再复查）"
            fail=1
        fi
    else
        node_up="$(prom_count_up 'up{job="node"}')"
        if [[ "$node_up" == "3" ]]; then
            ok "三台主机 node 指标全部 UP（3/3）"
        else
            info "三台主机 node 指标当前 UP：$node_up/3（如果 SERVER1/SERVER2 还没装，这是正常的；都装完后重新运行本脚本复查）"
        fi
    fi

    # 网关可用性判定（两条路径）：
    # 1) 本机回环探测（首选）：curl --connect-to 只把 TCP 目标改为 127.0.0.1:<port>（模板已监听 127.0.0.1 且 allow 127.0.0.1），
    #    Host 头与证书校验仍按 <DOCKER_GW_IP>:<port>（IP 字面量不发 SNI）。源地址 127.0.0.1 不经过 Docker 的 MASQUERADE 规则
    #    （宿主机直连 DOCKER_GW_IP 会因出接口 lo 命中 `! -o br-xxx -j MASQUERADE` 被 SNAT 成 eth0 公网 IP → deny all 403）。
    # 2) 权威兜底：Prometheus 容器（在网关 allow 网段内，如 172.31.240.3）抓取 DOCKER_GW_IP:<port> 的 target 是否 UP。
    local gw_target prom_up="0" errf errmsg="" loop_listen=0 diag_hint="" conf_dir conf_file
    conf_dir="${CONF_DIR:-${OPENRESTY_CONF_DIR:-/usr/local/openresty/nginx/conf/conf.d}}"
    conf_file="${conf_dir}/monitoring-9443.conf"
    gw_target="${DOCKER_GW_IP}:${MONITOR_HTTPS_PORT}"
    for i in $(seq 1 20); do
        prom_up="$(prom_count_up "up{job=\"node\",instance=\"${gw_target}\"}")"
        if [[ "$prom_up" == "1" ]]; then break; fi
        sleep 1
    done

    errf="$(mktemp /tmp/phase1-mtls.XXXXXX 2>/dev/null || true)"
    if [[ -z "$errf" ]]; then errf="/dev/null"; fi
    code="$(curl -sS -m 10 --noproxy '*' \
        --connect-to "${gw_target}:127.0.0.1:${MONITOR_HTTPS_PORT}" \
        --cacert "${TLS_DIR:-/etc/monitoring-tls}/ca.crt" \
        --cert "$PROM_TLS_DIR/prometheus.crt" --key "$PROM_TLS_DIR/prometheus.key" \
        -o /dev/null -w '%{http_code}' "https://${gw_target}/metrics/node" 2>"$errf" || true)"
    code="${code:-000}"
    errmsg="$(head -n 2 "$errf" 2>/dev/null | tr '\n' ' ' | sed 's/[[:space:]]\{1,\}/ /g; s/ $//' || true)"
    if [[ "$errf" != "/dev/null" ]]; then rm -f "$errf"; fi
    if grep -qF "127.0.0.1:${MONITOR_HTTPS_PORT}" < <(ss -lntp 2>/dev/null || true); then loop_listen=1; fi

    if [[ "$code" != "200" ]]; then
        if [[ $loop_listen -eq 0 ]]; then
            diag_hint="未监听 127.0.0.1:${MONITOR_HTTPS_PORT}：网关配置未按新模板重渲染；处理：运行 cd \"${REPO_DIR}\" && sudo bash \"${REPO_DIR}/deploy/openresty/install-host-gateway.sh\" --env-file \"${ENV_FILE}\" --role server3 --bind-ip \"${DOCKER_GW_IP}\" --conf-dir \"${conf_dir}\" 后重试"
        elif [[ "$errmsg" == *connect-to* || "$errmsg" == *unknown*option* ]]; then
            diag_hint="curl 版本过低（需 >=7.49 才支持 --connect-to）：curl --version"
        elif [[ "$errmsg" == *certificate* || "$errmsg" == *SSL* || "$errmsg" == *TLS* ]]; then
            diag_hint="TLS/证书校验失败：检查 ${TLS_DIR:-/etc/monitoring-tls}/ca.crt 与 ${PROM_TLS_DIR}/prometheus.crt（服务端证书 SAN 应为 ${DOCKER_GW_IP}）"
        elif [[ -n "$errmsg" ]]; then
            diag_hint="curl 错误：${errmsg}"
        fi
    fi

    if [[ "$code" == "200" ]]; then
        if [[ "$prom_up" == "1" ]]; then
            ok "SERVER3 本机 ${MONITOR_HTTPS_PORT} mTLS 指标网关正常（回环探测 200；Prometheus 抓取 UP）"
        else
            ok "SERVER3 本机 ${MONITOR_HTTPS_PORT} mTLS 指标网关正常（回环探测 200；Prometheus target 尚未 UP，稍后复查 /targets）"
        fi
    elif [[ "$prom_up" == "1" ]]; then
        if [[ "$strict_node" == "1" ]]; then
            say "  [未通过] SERVER3 ${MONITOR_HTTPS_PORT} 回环探测返回 $code（预期 200；Prometheus 抓取虽 UP）"
            if [[ -n "$diag_hint" ]]; then say "         原因：$diag_hint"; fi
            say "         配置：${conf_file}；日志：/var/log/openresty/monitoring-9443-error.log"
            fail=1
        else
            ok "SERVER3 ${MONITOR_HTTPS_PORT} mTLS 指标网关正常（Prometheus 抓取 UP：${gw_target}）"
            say "  [注意] 本机回环探测返回 $code（预期 200）${diag_hint:+：$diag_hint}"
            say "         排查：ss -lntp | grep ${MONITOR_HTTPS_PORT}；grep -nE 'listen|allow 127' ${conf_file}；tail -n 20 /var/log/openresty/monitoring-9443-error.log"
        fi
    else
        say "  [未通过] SERVER3 ${MONITOR_HTTPS_PORT} mTLS 网关校验失败：回环探测返回 $code（预期 200），Prometheus target ${gw_target} 未 UP（prom_up=${prom_up}）"
        if [[ -n "$diag_hint" ]]; then say "         原因：$diag_hint"; fi
        say "         排查：① ss -lntp | grep ${MONITOR_HTTPS_PORT}（应有 127.0.0.1:${MONITOR_HTTPS_PORT} 与 ${DOCKER_GW_IP}:${MONITOR_HTTPS_PORT}）② grep -nE 'listen|allow 127|ssl_verify_client|CN=' ${conf_file} ③ tail -n 20 /var/log/openresty/monitoring-9443-error.log ④ curl --noproxy '*' -sG http://127.0.0.1:9090/api/v1/query --data-urlencode 'query=up{job=\"node\"}'"
        fail=1
    fi

    if [[ $fail -ne 0 ]]; then
        die "SERVER3 本机自检未通过，请按上面提示处理后重新运行 sudo bash install.sh。"
    fi
}

# 从现有 prometheus.yml 里提取某个 job 的第一个 target（给占位符提供默认值）
extract_prom_target() {
    local f="$1" job="$2"
    [[ -f "$f" ]] || return 0
    grep -A6 -E "job_name:[[:space:]]*${job}[[:space:]]*$" "$f" \
        | grep -m1 -E 'targets:' | grep -oE "'[^']+'" | head -1 | tr -d "'" || true
}

# 处理仓库 prometheus.yml 里的模板占位符（RDS 地址 / 对外域名），避免把占位符覆盖到生产配置
resolve_prometheus_placeholders() {
    local f="$REPO_DIR/deploy/server3-monitor/prometheus/prometheus.yml"
    local live="/opt/monitoring/prometheus/prometheus.yml"
    local bak=""

    if awk '!/^[[:space:]]*#/ && /<RDS_HOST>|<RDS_PORT>/ { found=1; exit } END { exit !found }' "$f"; then
        say "检测到 prometheus.yml 里的 RDS 探测地址还是占位符（<RDS_HOST>:<RDS_PORT>，旧版数据库探测，阶段一保留不改）。"
        local def_rds="" rds=""
        def_rds="$(extract_prom_target "$live" blackbox-rds || true)"
        if [[ -n "$def_rds" && "$def_rds" != *'<RDS_HOST>'* ]]; then
            say "检测到本机现有配置里的 RDS 地址：$def_rds"
        fi
        while true; do
            if [[ -n "$def_rds" && "$def_rds" != *'<RDS_HOST>'* ]]; then
                read -r -p "  请输入 RDS 地址（host:port，直接回车沿用 $def_rds）: " rds || true
                rds="${rds:-$def_rds}"
            else
                read -r -p "  请输入 RDS 地址（host:port，例如 10.0.0.5:3306）: " rds || true
            fi
            if [[ -z "$rds" ]]; then
                die "未填写 RDS 地址：基础监控栈安装/配置覆盖会因占位符未替换而中止。请确认 RDS 地址后重跑，或手工编辑 $f 后重跑。"
            fi
            if [[ "$rds" =~ ^[A-Za-z0-9._-]+:[0-9]{1,5}$ ]]; then break; fi
            say "  格式不对，请按 host:port 输入（例如 10.0.0.5:3306）。"
        done
        local rds_host="${rds%:*}" rds_port="${rds##*:}"
        bak="$f.bak-$(date +%Y%m%d-%H%M%S)"
        cp -a "$f" "$bak" || die "备份 $f 失败"
        sed -i -e "s|<RDS_HOST>:<RDS_PORT>|${rds}|g" \
            -e "s|<RDS_HOST>|${rds_host}|g" \
            -e "s|<RDS_PORT>|${rds_port}|g" "$f" || die "写入 RDS 地址失败：$f"
        ok "已把 RDS 地址写入 $f（原文件已备份为 $bak）"
    fi

    if awk '!/^[[:space:]]*#/ && index($0, "https://example.com") { found=1; exit } END { exit !found }' "$f"; then
        say "检测到 prometheus.yml 里的证书探测目标还是示例 https://example.com（旧版对外域名探测，阶段一保留不改）。"
        local def_dom="" dom=""
        def_dom="$(extract_prom_target "$live" blackbox-cert || true)"
        if [[ -n "$def_dom" && "$def_dom" != *example.com* ]]; then
            say "检测到本机现有配置里的对外域名：$def_dom"
        fi
        while true; do
            if [[ -n "$def_dom" && "$def_dom" != *example.com* ]]; then
                read -r -p "  请输入对外域名（https:// 开头，直接回车沿用 $def_dom）: " dom || true
                dom="${dom:-$def_dom}"
            else
                read -r -p "  请输入对外域名（https:// 开头，例如 https://www.example.com；留空跳过）: " dom || true
            fi
            if [[ -z "$dom" ]]; then
                if confirm "留空将保留 https://example.com（不影响启动，但会产生一条假告警）。确认跳过？" n; then
                    break
                fi
                continue
            fi
            if [[ "$dom" =~ ^https?://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~/-]*)?$ ]]; then break; fi
            say "  域名格式不对，请以 http:// 或 https:// 开头，只含字母/数字/点/横线/斜杠（例如 https://www.example.com）。"
        done
        if [[ -n "$dom" ]]; then
            if [[ -z "$bak" ]]; then
                bak="$f.bak-$(date +%Y%m%d-%H%M%S)"
                cp -a "$f" "$bak" || die "备份 $f 失败"
            fi
            sed -i "s|https://example\.com|${dom}|g" "$f" || die "写入对外域名失败：$f"
            ok "已把对外域名写入 $f（原文件已备份为 $bak）"
        fi
    fi

    if awk '!/^[[:space:]]*#/ && /<RDS_HOST>|<RDS_PORT>/ { found=1; exit } END { exit !found }' "$f"; then
        die "$f 里仍有未替换的 RDS 占位符（非注释行），已中止，避免把无效配置带进基础安装。请手工检查该文件后重跑。"
    fi
}

# 首次基础安装前，交互收集 /opt/monitoring/.env 里的三项必填凭据 + 两个可选加签 secret 并写入
DINGTALK_URL_RE='^https://[A-Za-z0-9.-]+(/[A-Za-z0-9._~/-]*)?\?[A-Za-z0-9._~=&%-]+$'
ensure_base_env_credentials() {
    local envf="/opt/monitoring/.env"
    mkdir -p /opt/monitoring
    if [[ ! -f "$envf" ]]; then
        ( umask 077; cp "$REPO_DIR/deploy/server3-monitor/.env.example" "$envf" ) || die "生成 $envf 失败"
        chmod 600 "$envf"
        info "已生成基础配置文件：$envf"
    fi
    local k v
    for k in GRAFANA_ADMIN_PASSWORD DINGTALK_WEBHOOK_DEFAULT DINGTALK_WEBHOOK_P0; do
        v="$(grep -E "^${k}=" "$envf" | head -1 | cut -d= -f2- | tr -d '\r' || true)"
        if [[ -n "$v" ]]; then
            info "$envf 里 $k 已填写，保留。"
            continue
        fi
        say "首次安装基础监控栈需要填写 $k："
        case "$k" in
            GRAFANA_ADMIN_PASSWORD)
                while true; do
                    if ! read -rs -p "  请设置 Grafana 管理员密码（至少 8 位，输入不回显）: " v; then
                        die "无法读取输入（请在交互终端运行本脚本）。"
                    fi
                    printf '\n'
                    if [[ ${#v} -ge 8 ]]; then break; fi
                    say "  密码至少 8 位，请重新输入。"
                done
                ;;
            DINGTALK_WEBHOOK_DEFAULT)
                while true; do
                    if ! read -rs -p "  请输入钉钉默认机器人 webhook（整行 URL，输入不回显）: " v; then
                        die "无法读取输入（请在交互终端运行本脚本）。"
                    fi
                    printf '\n'
                    if [[ -z "$v" ]]; then
                        say "  webhook 不能为空，请重新输入。"
                        continue
                    fi
                    if [[ "$v" =~ $DINGTALK_URL_RE && "$v" == *access_token=* ]]; then
                        break
                    fi
                    say "  格式不对（应为 https://oapi.dingtalk.com/robot/send?access_token=... 这类钉钉 webhook URL），请重新输入。"
                done
                ;;
            DINGTALK_WEBHOOK_P0)
                while true; do
                    if ! read -rs -p "  请输入钉钉 P0 机器人 webhook（整行 URL，输入不回显）: " v; then
                        die "无法读取输入（请在交互终端运行本脚本）。"
                    fi
                    printf '\n'
                    if [[ -z "$v" ]]; then
                        say "  webhook 不能为空，请重新输入。"
                        continue
                    fi
                    if [[ "$v" =~ $DINGTALK_URL_RE && "$v" == *access_token=* ]]; then
                        break
                    fi
                    say "  格式不对（应为 https://oapi.dingtalk.com/robot/send?access_token=... 这类钉钉 webhook URL），请重新输入。"
                done
                ;;
        esac
        set_env_value "$envf" "$k" "$v"
        ok "已写入 $envf 的 $k"
    done
    # 可选：钉钉加签 secret（值为空时提示；直接回车留空；若 webhook URL 里已带 &secret=SEC... 也直接回车，安装时会自动拆出）
    for k in DINGTALK_SECRET_DEFAULT DINGTALK_SECRET_P0; do
        v="$(grep -E "^${k}=" "$envf" | head -1 | cut -d= -f2- | tr -d '\r' || true)"
        if [[ -n "$v" ]]; then
            info "$envf 里 $k 已填写，保留。"
            continue
        fi
        say "可选：$k（钉钉加签密钥，SEC 开头；不启用加签直接回车；若 webhook URL 里已带 &secret=SEC... 也直接回车）"
        if ! read -rs -p "  请输入 $k（输入不回显，可留空）: " v; then
            die "无法读取输入（请在交互终端运行本脚本）。"
        fi
        printf '\n'
        if [[ -n "$v" && ! "$v" =~ ^[A-Za-z0-9_-]+$ ]]; then
            die "$k 含非法字符（只允许字母/数字/_/-）：请检查后重跑。"
        fi
        set_env_value "$envf" "$k" "$v"
        ok "已写入 $envf 的 $k${v:+（已设置）}"
    done
}

# ---------------------------------------------------------------------------
# 角色：SERVER3
# ---------------------------------------------------------------------------
role_server3() {
    local ip="$SERVER3_IP" total=11
    title "安装阶段一监控 · SERVER3 监控主机（$ip）"

    if already_installed server3; then
        say "检测到本机已经安装过阶段一监控。"
        # 先幂等校正 dingtalk/config.yml（webhook-dingtalk 以 gid 65534 运行，需 0:65534 440）；
        # 缺失/异常时不允许只做自检，直接进入安装步骤重跑基础安装来生成/校正。
        if ! ensure_dingtalk_config_perm; then
            say "检测到 /opt/monitoring/dingtalk/config.yml 缺失或异常，不能只做自检；将进入安装步骤重新运行基础安装校正（每一步仍会询问）。"
        elif confirm "只做自检（不改动任何配置）？" y; then
            self_check_server3 1
            ok "SERVER3 自检通过。"
            return 0
        fi
        say "将重新执行安装步骤（每一步都会再问你）。"
    fi

    step "1/$total 检查环境"
    local c
    for c in curl openssl tar systemctl ss ip sha256sum docker; do
        command -v "$c" >/dev/null 2>&1 || die "缺少系统命令 $c。请先让运维安装后再重跑本脚本。"
    done
    if ! docker compose version >/dev/null 2>&1; then
        die "未检测到 Docker Compose 插件（docker compose）。请先安装 Docker + Compose 后重跑。"
    fi
    if ! docker info >/dev/null 2>&1; then
        die "Docker 服务未运行（docker info 失败）。请先启动 Docker 服务后重跑本脚本。"
    fi
    if ! command -v openresty >/dev/null 2>&1; then
        die "未检测到宿主机 OpenResty。请先让运维安装固定版本 OpenResty（不是 Docker 版），确认 openresty -t 通过后重跑。"
    fi
    ok "Docker / Compose / OpenResty 可用"
    local local_ips=""
    if ! local_ips="$(ip -4 -o addr show scope global | awk '{ split($4, a, "/"); print a[1] }' | tr '\n' ' ')"; then
        die "读取本机 IP 失败（ip 命令报错）。"
    fi
    if [[ " $local_ips " != *" $ip "* ]]; then
        say "本机 IP 列表：${local_ips:-无}"
        if ! confirm "配置里 SERVER3 的 IP 是 $ip，本机没有这个 IP。仍要继续吗？" n; then
            die "已取消。请检查是否在正确的机器上，或修改 prod.env 后重跑。"
        fi
    fi

    step "2/$total 安装证书"
    # SERVER3 的证书 SAN 是 Docker 网关 IP（Prometheus 采集地址是 https://<DOCKER_GW_IP>:9443）
    install_certs server3 "$DOCKER_GW_IP"

    step "3/$total 准备监控配置与基础监控栈"
    resolve_prometheus_placeholders
    if [[ -f /opt/monitoring/.env && -f /opt/monitoring/nginx/.htpasswd ]]; then
        if base_stack_running; then
            info "检测到已有基础监控栈（/opt/monitoring）且容器全部运行中，跳过基础安装。"
            # 跳过基础安装时也要幂等校正 dingtalk/config.yml 属主/权限（webhook-dingtalk 以 gid 65534 运行，需 0:65534 440）
            if ! ensure_dingtalk_config_perm; then
                say "检测到 /opt/monitoring/dingtalk/config.yml 属主/权限异常或为符号链接，将重新运行基础安装脚本校正。"
                ensure_base_env_credentials
                confirm "现在重新运行基础安装？" y || die "已取消。请先处理钉钉配置后重跑本脚本。"
                if ! bash "$REPO_DIR/deploy/server3-monitor/install.sh"; then
                    die "基础监控栈安装未完成（见上面输出）。按提示处理后重新运行本脚本即可。"
                fi
            fi
            # 旧版 dingtalk/config.yml 使用不存在的模板名或 URL 内嵌 secret：告警会发送失败，需重新生成
            if [[ -f /opt/monitoring/dingtalk/config.yml ]] \
                && awk '!/^[[:space:]]*#/ && ($0 ~ /dingtalk\.(title|content)/ || $0 ~ /url:[[:space:]]*.*[?&]secret=/) { found=1; exit } END { exit !found }' /opt/monitoring/dingtalk/config.yml; then
                say "检测到旧版钉钉配置（模板名 dingtalk.title/content 在 v2.1.0 不存在，或 secret 写在 URL 里），告警会发送失败。"
                say "将重新运行基础安装脚本以重新生成 dingtalk/config.yml（不会覆盖已有 .env/口令）。"
                ensure_base_env_credentials
                confirm "现在重新运行基础安装？" y || die "已取消。请先处理钉钉配置后重跑本脚本。"
                if ! bash "$REPO_DIR/deploy/server3-monitor/install.sh"; then
                    die "基础监控栈安装未完成（见上面输出）。按提示处理后重新运行本脚本即可。"
                fi
            fi
        else
            say "检测到 /opt/monitoring 配置文件存在，但监控容器没有全部运行（可能上次安装中断/容器未启动）。"
            say "将重新运行基础监控栈安装脚本，同步配置并启动容器。"
            ensure_base_env_credentials
            confirm "现在重新运行基础安装？" y || die "已取消。请先处理基础监控栈后重跑本脚本。"
            if ! bash "$REPO_DIR/deploy/server3-monitor/install.sh"; then
                die "基础监控栈安装未完成（见上面输出）。按提示处理后重新运行本脚本即可。"
            fi
            if ! base_stack_running; then
                die "基础安装结束后监控容器仍未全部运行，请按上面输出排查后重跑本脚本。"
            fi
        fi
    else
        say "未检测到完整的基础监控栈（缺少 /opt/monitoring/.env 或 nginx/.htpasswd），需要先运行基础安装脚本。"
        ensure_base_env_credentials
        say "将运行基础监控栈安装脚本 deploy/server3-monitor/install.sh（会提示设置监控入口登录密码）。"
        confirm "现在运行基础安装？" y || die "已取消。"
        if ! bash "$REPO_DIR/deploy/server3-monitor/install.sh"; then
            die "基础监控栈安装未完成（见上面输出）。按提示处理后重新运行本脚本即可。"
        fi
        if [[ ! -f /opt/monitoring/.env || ! -f /opt/monitoring/nginx/.htpasswd ]]; then
            die "基础安装结束后仍缺少 /opt/monitoring/.env 或 nginx/.htpasswd，请检查上面的输出。"
        fi
        if ! base_stack_running; then
            die "基础安装结束后监控容器未全部运行，请按上面输出排查后重跑本脚本。"
        fi
    fi

    step "4/$total 备份现有监控配置"
    local ts backup items=() it
    ts="$(date +%F-%H%M%S)"
    backup="/root/monitoring-config-before-phase1-${ts}.tar.gz"
    for it in .env docker-compose.yml prometheus alertmanager blackbox nginx dingtalk secrets grafana; do
        if [[ -e "/opt/monitoring/$it" ]]; then items+=("$it"); fi
    done
    if [[ ${#items[@]} -eq 0 ]]; then
        info "没有可备份的现有配置，跳过备份。"
    else
        confirm "现在备份 /opt/monitoring 配置到 $backup ？" y || die "已取消。"
        if ! ( umask 077; tar czf "$backup" -C /opt/monitoring "${items[@]}" ); then
            die "备份失败：$backup（请检查磁盘空间后重跑）。"
        fi
        chmod 600 "$backup"
        ok "已备份：$backup"
    fi

    step "5/$total 替换 9091 管理入口（宿主机 OpenResty 替代原 nginx）"
    ensure_conf_dir
    ask_ufw server3
    local -a ui_args=(--env-file "$ENV_FILE" --conf-dir "$CONF_DIR")
    if [[ $APPLY_UFW -eq 1 ]]; then ui_args+=(--apply-ufw); fi
    confirm "现在替换 9091 管理入口？" y || die "已取消。"
    bash "$REPO_DIR/deploy/openresty/install-s3-ui.sh" "${ui_args[@]}" \
        || die "9091 管理入口安装失败（见上面输出）。"

    step "6/$total 更新监控栈配置"
    local prom_src="$REPO_DIR/deploy/server3-monitor/prometheus/prometheus.yml"
    if awk '!/^[[:space:]]*#/ && /<RDS_HOST>|<RDS_PORT>/ { found=1; exit } END { exit !found }' "$prom_src"; then
        die "prometheus.yml 里的 RDS 占位符仍未替换，拒绝覆盖到 /opt/monitoring（避免覆盖成无效配置）。请先处理占位符后重跑。"
    fi
    say "将用仓库里的阶段一配置覆盖 /opt/monitoring 下 3 个文件（prometheus.yml 的采集目标按 prod.env 的 IP 渲染）："
    say "  docker-compose.yml"
    say "  prometheus/prometheus.yml"
    say "  prometheus/alerts.yml"
    confirm "确认覆盖？" y || die "已取消。"
    install -m 644 "$REPO_DIR/deploy/server3-monitor/docker-compose.yml" /opt/monitoring/docker-compose.yml \
        || die "复制 docker-compose.yml 失败。"
    local prom_tmp
    prom_tmp="$(mktemp /tmp/phase1-prometheus.XXXXXX)"
    # 先替换成占位符再替换为目标 IP，避免两个 IP 互相覆盖（如 SERVER1/SERVER2 互换）
    sed -e "s/192\.168\.1\.2/__PHASE1_S1__/g" \
        -e "s/192\.168\.1\.1/__PHASE1_S2__/g" \
        -e "s/172\.31\.240\.1/__PHASE1_GW__/g" \
        -e "s/__PHASE1_S1__/${SERVER1_IP}/g" \
        -e "s/__PHASE1_S2__/${SERVER2_IP}/g" \
        -e "s/__PHASE1_GW__/${DOCKER_GW_IP}/g" \
        "$prom_src" > "$prom_tmp" || { rm -f "$prom_tmp"; die "渲染 prometheus.yml 失败。"; }
    install -m 644 "$prom_tmp" /opt/monitoring/prometheus/prometheus.yml \
        || { rm -f "$prom_tmp"; die "复制 prometheus.yml 失败。"; }
    rm -f "$prom_tmp"
    install -m 644 "$REPO_DIR/deploy/server3-monitor/prometheus/alerts.yml" /opt/monitoring/prometheus/alerts.yml \
        || die "复制 alerts.yml 失败。"
    ok "监控栈配置已更新"

    local base_url="https://${SERVER1_IP}:8443/monitoring" envf="/opt/monitoring/.env"
    local old_line=""
    old_line="$(grep -E '^MONITOR_BASE_URL=' "$envf" | head -1 || true)"
    if [[ "$old_line" == "MONITOR_BASE_URL=$base_url" ]]; then
        info "MONITOR_BASE_URL 已经是：$base_url"
    else
        say "将把 $envf 中的：${old_line:-（没有这一项）}"
        say "改为：MONITOR_BASE_URL=$base_url"
        confirm "确认修改 MONITOR_BASE_URL？" y || die "已取消。"
        if [[ -n "$old_line" ]]; then
            sed -i "s|^MONITOR_BASE_URL=.*|MONITOR_BASE_URL=${base_url}|" "$envf"
        else
            printf '\nMONITOR_BASE_URL=%s\n' "$base_url" >> "$envf"
        fi
        ok "已设置 MONITOR_BASE_URL=$base_url"
    fi
    chmod 600 "$envf"

    step "7/$total 重建监控网络并启动容器"
    say "将停止监控容器并重建 monitoring 网络（约 10~30 秒中断）。"
    confirm "现在重建网络并启动？" y || die "已取消。"
    ( cd /opt/monitoring && docker compose down ) || die "docker compose down 失败（见上面输出）。"
    if docker network inspect monitoring >/dev/null 2>&1; then
        say "发现旧网络 monitoring，正在删除……"
        docker network rm monitoring || die "删除 monitoring 网络失败（可能有其他容器还连着它，请先处理后再重跑）。"
    else
        info "旧网络 monitoring 不存在（已被 compose down 清理）。"
    fi
    ( cd /opt/monitoring && docker compose up -d ) || die "docker compose up -d 失败（见上面输出）。"
    local gw=""
    gw="$(docker network inspect monitoring --format '{{(index .IPAM.Config 0).Gateway}}' 2>/dev/null || true)"
    if [[ "$gw" != "$DOCKER_GW_IP" ]]; then
        die "监控网络网关是 '${gw:-未知}'，与配置里的 DOCKER_GW_IP=$DOCKER_GW_IP 不一致。请同步修改 deploy/server3-monitor/docker-compose.yml 的 ipam subnet/gateway 与 prod.env 的 DOCKER_GW_IP（并同步 SERVER3 证书 SAN 与 prometheus.yml）后重跑。"
    fi
    ok "监控网络网关正确：$gw"

    step "8/$total 安装 SERVER3 本机 ${MONITOR_HTTPS_PORT} 指标网关"
    local -a s3gw_args=(--env-file "$ENV_FILE" --role server3 --bind-ip "$DOCKER_GW_IP" --conf-dir "$CONF_DIR")
    if [[ $APPLY_UFW -eq 1 ]]; then s3gw_args+=(--apply-ufw); fi
    confirm "现在安装 SERVER3 ${MONITOR_HTTPS_PORT} 指标网关（对外绑 $DOCKER_GW_IP，另监听 127.0.0.1 回环自检）？" y || die "已取消。"
    bash "$REPO_DIR/deploy/openresty/install-host-gateway.sh" "${s3gw_args[@]}" \
        || die "SERVER3 ${MONITOR_HTTPS_PORT} 网关安装失败（见上面输出）。"

    step "9/$total 安装 node_exporter（只监听 127.0.0.1:9100）"
    confirm "现在安装/校正 node_exporter？" y || die "已取消。"
    bash "$REPO_DIR/deploy/server1-2-agent/install-agent.sh" --bind-address 127.0.0.1 --cleanup-old-ufw \
        || die "node_exporter 安装失败（见上面输出）。"

    step "10/$total 安装证书到期定时任务"
    install_cert_cron server3

    step "11/$total 本机自检"
    self_check_server3
    ok "SERVER3 安装完成。"
    say "下一步：按顺序到 SERVER1、SERVER2 执行：cd $REPO_DIR && sudo bash install.sh"
    say "三台都装完后，回到 SERVER3 再运行一次 sudo bash install.sh 做最终自检。"
}

# ---------------------------------------------------------------------------
# 入口
# ---------------------------------------------------------------------------
main() {
    trap 'if [[ -n "${TMPD:-}" && -d "${TMPD:-}" ]]; then rm -rf "$TMPD"; fi' EXIT
    if [[ ! -t 0 ]]; then
        die "请在终端里交互运行本脚本（不要用管道或重定向输入）。"
    fi
    if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
        die "需要 root 权限。请用：sudo bash install.sh"
    fi

    title "监控系统（阶段一）· 傻瓜式安装向导"
    say "这个向导只做一件事：把阶段一监控安装到当前这台机器上。"
    say "每一步都会先说明再执行；遇到问题会停下来告诉你怎么处理，不会悄悄跳过。"

    local f
    for f in \
        deploy/common/lib.sh \
        deploy/certs/init-ca.sh \
        deploy/certs/issue-server.sh \
        deploy/certs/issue-client.sh \
        deploy/certs/cert-expiry-textfile.sh \
        deploy/openresty/install-host-gateway.sh \
        deploy/openresty/install-s3-ui.sh \
        deploy/server1-2-agent/install-agent.sh \
        deploy/server2-external-probe/probe-monitoring.sh \
        deploy/server3-monitor/install.sh \
        deploy/uninstall/uninstall-phase1.sh; do
        [[ -f "$REPO_DIR/$f" ]] || die "仓库文件不完整，缺少：$f。请把整个 ops-monitoring-plan 文件夹完整复制到本机后再运行。"
    done

    prepare_env_file

    if [[ -z "$ROLE" ]]; then
        choose_role
    fi

    case "$ROLE" in
        ca)      role_ca ;;
        server1) role_server12 server1 "$SERVER1_IP" ;;
        server2) role_server12 server2 "$SERVER2_IP" ;;
        server3) role_server3 ;;
    esac

    printf '\n==============================================================\n 全部完成\n==============================================================\n'
}

main "$@"

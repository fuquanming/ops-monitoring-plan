# shellcheck shell=bash
# Redis 专属交互与配置（由 install-exporter.sh source 后调用）

module_prompts() {
    local choice addr port pass esc
    say "  Redis 连接地址（Exporter 连接 Redis 使用，不改 Redis 配置）："
    say "    1) 127.0.0.1（Redis 在本机）"
    say "    2) 内网 IP（Redis 在其他主机/绑定内网地址）"
    read -r -p "  请选择 [1]: " choice || die "读取输入失败"
    choice="${choice:-1}"
    case "$choice" in
        1) addr="127.0.0.1" ;;
        2) read -r -p "  请输入 Redis 内网 IP: " addr || die "读取输入失败"; validate_ipv4 "$addr" || die "Redis 地址非法（需 IPv4）：$addr" ;;
        *) die "无效选择：$choice（只能 1 或 2）" ;;
    esac
    read -r -p "  Redis 端口 [16379]: " port || die "读取输入失败"
    port="${port:-16379}"
    validate_port "$port" || die "Redis 端口非法：$port"
    if [[ "${P1_DRY_RUN:-0}" == "1" ]]; then
        pass="(dry-run-placeholder)"
        say "  [DRY-RUN] 跳过 Redis 密码输入（仅计划，不写配置）"
    else
        IFS= read -r -s -p "  Redis 密码（隐藏输入，仅写入 600 配置；不会显示/记录）: " pass || die "读取密码失败"
        say ""
        [[ -n "$pass" ]] || die "Redis 密码不能为空"
    fi
    REDIS_ADDR="$addr"
    REDIS_PORT="$port"
    REDIS_PASSWORD="$pass"
    esc="$(printf '%s' "$REDIS_PASSWORD" | sed 's/\\/\\\\/g; s/"/\\"/g')"
    REDIS_PASSWORD_ESC="$esc"
}

module_write_config() {
    if [[ ! -d "$P1_SECRETS" ]]; then
        install -d -m 700 "$P1_SECRETS" || die "创建 secrets 目录失败：$P1_SECRETS" "ls -ld $P1_ROOT"
        SECRETS_DIR_CREATED=1
    else
        SECRETS_DIR_CREATED=0   # 既有目录（如监控主机 750 root:worker）不改权限/属主，避免破坏 9091 Basic Auth
    fi
    module_render_config "$CONFIG_FILE" || die "渲染 Redis Exporter 配置失败：$CONFIG_FILE" "检查模板 $MODULE_DIR/$ENV_TEMPLATE"
    chmod 600 "$CONFIG_FILE" || die "设置配置权限失败：$CONFIG_FILE"
    manifest_add file "$CONFIG_FILE"
    ok "已写入配置（600）：$CONFIG_FILE"
}

module_render_config() {
    local out="$1"
    render_tpl "$MODULE_DIR/$ENV_TEMPLATE" "$out" \
        "REDIS_PASSWORD=$REDIS_PASSWORD_ESC" \
        "REDIS_ADDR=$REDIS_ADDR" \
        "REDIS_PORT=$REDIS_PORT"
}

module_render_unit() {
    local out="$1"
    render_tpl "$MODULE_DIR/$UNIT_TEMPLATE" "$out" \
        "EXPORTER_BIN=$P1_RUNTIME/$EXPORTER_BIN" \
        "SERVICE_USER=$SERVICE_USER" \
        "SERVICE_GROUP=$SERVICE_GROUP" \
        "ENV_FILE=$CONFIG_FILE" \
        "REDIS_ADDR=$REDIS_ADDR" \
        "REDIS_PORT=$REDIS_PORT" \
        "LISTEN_ADDR=$LISTEN_ADDR" \
        "LISTEN_PORT=$LISTEN_PORT"
}

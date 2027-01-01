# shellcheck shell=bash
# Redis 专属交互与配置（由 install-exporter.sh source 后调用；所有步骤打印，密码永不打印）

module_prompts() {
    local choice addr port pass esc

    # 非交互模式（--yes）：不等待任何输入；连接参数由环境变量提供（默认 127.0.0.1:16379）
    if [[ "${P1_YES:-0}" == "1" ]]; then
        say "  [配置] 非交互模式（--yes）：从环境变量读取 Redis 连接参数（密码不打印）"
        addr="${EXPORTER_REDIS_ADDR:-127.0.0.1}"
        port="${EXPORTER_REDIS_PORT:-16379}"
        validate_ipv4 "$addr" || die "EXPORTER_REDIS_ADDR 非法（需 IPv4）：$addr"
        validate_port "$port" || die "EXPORTER_REDIS_PORT 非法：$port"
        if [[ "${P1_DRY_RUN:-0}" == "1" ]]; then
            pass="(dry-run-placeholder)"
            unset EXPORTER_REDIS_PASSWORD
            say "  [DRY-RUN] 非交互模式：跳过 Redis 密码读取"
        else
            pass="${EXPORTER_REDIS_PASSWORD:-}"
            [[ -n "$pass" ]] || die "--yes 非交互模式需要环境变量 EXPORTER_REDIS_PASSWORD（不会写入命令行/日志）" "示例：EXPORTER_REDIS_PASSWORD='***' bash deploy/install-exporter.sh install redis --yes --bin <路径>"
            if [[ "$pass" == *[$'\001'-$'\037'$'\177']* ]]; then
                die "EXPORTER_REDIS_PASSWORD 不能包含换行/制表等控制字符"
            fi
            unset EXPORTER_REDIS_PASSWORD
            say "  [配置] 已读取 Redis 密码（来源：环境变量 EXPORTER_REDIS_PASSWORD，不显示）"
        fi
        REDIS_ADDR="$addr"
        REDIS_PORT="$port"
        REDIS_PASSWORD="$pass"
        esc="$(printf '%s' "$REDIS_PASSWORD" | sed 's/\\/\\\\/g; s/"/\\"/g')"
        REDIS_PASSWORD_ESC="$esc"
        say "  [配置] Redis 连接参数：地址=$REDIS_ADDR 端口=$REDIS_PORT（不改 Redis 自身配置）"
        return 0
    fi

    say "  Redis 连接地址（Exporter 连接 Redis 使用，不改 Redis 配置）："
    say "    1) 127.0.0.1（Redis 在本机）"
    say "    2) 内网 IP（Redis 在其他主机/绑定内网地址）"
    read -r -p "  请选择 [1]: " choice || die "读取输入失败"
    choice="${choice:-1}"
    case "$choice" in
        1) addr="127.0.0.1"; say "  [配置] 已选择：本机 127.0.0.1" ;;
        2) read -r -p "  请输入 Redis 内网 IP: " addr || die "读取输入失败"; validate_ipv4 "$addr" || die "Redis 地址非法（需 IPv4）：$addr"; say "  [配置] 已输入 Redis 地址：$addr" ;;
        *) die "无效选择：$choice（只能 1 或 2）" ;;
    esac
    read -r -p "  Redis 端口 [16379]: " port || die "读取输入失败"
    port="${port:-16379}"
    validate_port "$port" || die "Redis 端口非法：$port"
    say "  [配置] Redis 端口：$port"
    if [[ "${P1_DRY_RUN:-0}" == "1" ]]; then
        pass="(dry-run-placeholder)"
        say "  [DRY-RUN] 跳过 Redis 密码输入（仅计划，不写配置）"
    else
        IFS= read -r -s -p "  Redis 密码（隐藏输入，仅写入 600 配置；不会显示/记录）: " pass || die "读取密码失败"
        say ""
        [[ -n "$pass" ]] || die "Redis 密码不能为空"
        if [[ "$pass" == *[$'\001'-$'\037'$'\177']* ]]; then
            die "Redis 密码不能包含换行/制表等控制字符"
        fi
        say "  [配置] 已读取 Redis 密码（隐藏输入，不显示）"
    fi
    REDIS_ADDR="$addr"
    REDIS_PORT="$port"
    REDIS_PASSWORD="$pass"
    esc="$(printf '%s' "$REDIS_PASSWORD" | sed 's/\\/\\\\/g; s/"/\\"/g')"
    REDIS_PASSWORD_ESC="$esc"
    say "  [配置] Redis 连接参数：地址=$REDIS_ADDR 端口=$REDIS_PORT"
}

module_write_config() {
    if [[ ! -d "$P1_SECRETS" ]]; then
        say "  [配置] 创建 secrets 目录：$P1_SECRETS"
        mkdir -p "$P1_SECRETS" || die "创建 secrets 目录失败：$P1_SECRETS" "ls -ld $P1_ROOT"
        # A-17（与 node_exporter 同一口径）：标志先于权限设置，否则设置失败时回滚
        # 不知道这个空目录是本次创建的，会残留在目标机上。
        SECRETS_DIR_CREATED=1
        linux_fs_chmod 700 "$P1_SECRETS" || die "设置 secrets 目录权限 700 失败：$P1_SECRETS" "ls -ld $P1_SECRETS"
        say "  [配置] 已设置 secrets 目录权限 700：$P1_SECRETS"
    else
        say "  [配置] 沿用已有 secrets 目录：$P1_SECRETS（不修改权限/属主，避免影响既有 Basic Auth）"
        SECRETS_DIR_CREATED=0   # 既有目录（如监控主机 750 root:worker）不改权限/属主，避免破坏 9091 Basic Auth
    fi

    # 先用 077 umask 写入 mktemp 生成的 600 临时文件，再原子替换；避免短暂权限窗口/可预测文件名
    local tmp_cfg
    say "  [配置] 渲染 Redis Exporter 配置：$CONFIG_FILE（模板：$MODULE_DIR/$ENV_TEMPLATE；密码不打印）"
    tmp_cfg="$(mktemp "${CONFIG_FILE}.tmp.XXXXXX")" || die "创建临时配置失败：$CONFIG_FILE" "ls -ld $P1_SECRETS"
    say "  [配置] 临时配置文件：$tmp_cfg（umask 077）"
    if ! ( umask 077; module_render_config "$tmp_cfg" ); then
        say "  [配置] 渲染失败，清理临时文件：$tmp_cfg"
        rm -f "$tmp_cfg" 2>/dev/null || true
        die "渲染 Redis Exporter 配置失败：$CONFIG_FILE" "检查模板 $MODULE_DIR/$ENV_TEMPLATE"
    fi
    if ! linux_fs_chmod 600 "$tmp_cfg"; then
        say "  [配置] 设置权限 600 失败，清理临时文件：$tmp_cfg"
        rm -f "$tmp_cfg" 2>/dev/null || true
        die "设置配置权限失败：$tmp_cfg"
    fi
    say "  [配置] 临时配置权限已设为 600，原子替换到：$CONFIG_FILE"
    if ! mv -f "$tmp_cfg" "$CONFIG_FILE"; then
        say "  [配置] 原子替换失败，清理临时文件：$tmp_cfg"
        rm -f "$tmp_cfg" 2>/dev/null || true
        die "写入配置失败：$CONFIG_FILE"
    fi
    manifest_add file "$CONFIG_FILE"
    say "  [记录] manifest 登记文件：$CONFIG_FILE"
    ok "已写入配置（600）：$CONFIG_FILE"
}

module_render_config() {
    local out="$1"
    say "  [渲染] 配置模板：$MODULE_DIR/$ENV_TEMPLATE → $out（REDIS_PASSWORD 仅写入，不打印）"
    render_tpl "$MODULE_DIR/$ENV_TEMPLATE" "$out" \
        "REDIS_PASSWORD=$REDIS_PASSWORD_ESC" \
        "REDIS_ADDR=$REDIS_ADDR" \
        "REDIS_PORT=$REDIS_PORT"
}

module_render_unit() {
    local out="$1"
    say "  [渲染] unit 模板：$MODULE_DIR/$UNIT_TEMPLATE → $out（User=$SERVICE_USER，监听 ${LISTEN_ADDR}:${LISTEN_PORT}）"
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

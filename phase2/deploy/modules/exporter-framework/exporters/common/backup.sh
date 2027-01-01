# shellcheck shell=bash
# 所有 Exporter 共用：备份、失败回滚（只操作本工具管理的产物；所有关键动作打印路径/结果）

# A-15：备份父目录是回滚恢复材料的唯一来源。若它可被非 root 主体写入，攻击者
# 可以在 $BK_EXPORTER 建好后把它换掉，回滚就会以 root 身份把攻击者提供的
# unit/config 「恢复」到受管路径上。故此处 fail-closed：不符号链接、是实体目录、
# 属主 root、无组/其他写位、解析后仍在 $P1_ROOT 之内。权限设置失败不再「继续」。
exporter_backup_dir_guard() {
    local d="$P1_BACKUPS" own="" m="" bits="" root_real="" bk_real=""
    [[ ! -L "$d" ]] || die "备份目录是符号链接，拒绝处理：$d" "ls -ld $d" "移出符号链接后重试"
    mkdir -p "$d" || die "创建备份目录失败：$d" "ls -ld $P1_ROOT"
    [[ -d "$d" ]] || die "备份路径存在但不是目录：$d" "ls -ld $d" "移出该占位物后重试"
    root_real="$(linux_path_realpath_existing "$P1_ROOT")" \
        || die "安装根目录无法解析：$P1_ROOT" "ls -ld $P1_ROOT"
    bk_real="$(linux_path_realpath_existing "$d")" \
        || die "备份目录无法解析：$d" "ls -ld $d"
    [[ "$bk_real" == "$root_real"/* ]] \
        || die "备份目录解析越界（$bk_real 不在 $root_real 之下）：$d" "readlink -f $d" "改用根目录内的备份路径后重试"
    own="$(linux_fs_owner "$d" 2>/dev/null)" \
        || die "无法读取备份目录属主（fail-closed）：$d" "stat -c '%u:%g' $d"
    [[ "$own" == 0:* ]] || die "备份目录属主不是 root（实际 $own）：$d" \
        "stat -c '%u:%g %a' $d" "把该目录交还 root 管理后重试"
    linux_fs_chmod 700 "$d" \
        || die "设置备份目录权限 700 失败（拒绝继续）：$d" "stat -c '%u:%g %a' $d" "修正权限后重试"
    m="$(linux_fs_mode "$d" 2>/dev/null)" \
        || die "无法读取备份目录权限（fail-closed）：$d" "stat -c '%u:%g %a' $d"
    bits=$(( 8#$m & 8#022 ))
    [[ "$bits" -eq 0 ]] \
        || die "备份目录权限不安全（实际 $m，组/其他可写）：$d" "stat -c '%u:%g %a' $d" "去掉组/其他写位（g-w,o-w）后重试"
    say "  [备份] 备份目录合规：$d（$own $m）"
}

exporter_backup_init() {
    say "  [备份] 准备备份现有产物"
    exporter_backup_dir_guard
    BK_EXPORTER="$(mktemp -d "$P1_BACKUPS/exporter-${MODULE_ID}-$(date +%Y%m%d-%H%M%S).XXXXXX")" || die "创建 Exporter 备份目录失败" "ls -ld $P1_BACKUPS"
    # A-15：子目录由 mktemp -d 建（700），但仍复核一次身份，避免父目录在两步之间被换掉
    # 而落的子目录落在别人可控的位置上。
    local bk_own="" bk_mode="" bk_bits=""
    bk_own="$(linux_fs_owner "$BK_EXPORTER" 2>/dev/null)" \
        || die "无法读取备份子目录属主（fail-closed）：$BK_EXPORTER" "ls -ld $BK_EXPORTER"
    [[ "$bk_own" == 0:* ]] \
        || die "备份子目录属主不是 root（实际 $bk_own）：$BK_EXPORTER" "ls -ld $BK_EXPORTER" "人工核对备份目录后重试"
    bk_mode="$(linux_fs_mode "$BK_EXPORTER" 2>/dev/null)" \
        || die "无法读取备份子目录权限（fail-closed）：$BK_EXPORTER" "ls -ld $BK_EXPORTER"
    bk_bits=$(( 8#$bk_mode & 8#022 ))
    [[ "$bk_bits" -eq 0 ]] \
        || die "备份子目录权限不安全（实际 $bk_mode，组/其他可写）：$BK_EXPORTER" "ls -ld $BK_EXPORTER" "人工核对备份目录后重试"
    say "  [备份] 备份目录：$BK_EXPORTER"
    BIN_EXISTED=0; CONFIG_EXISTED=0; UNIT_EXISTED=0; SYMLINK_EXISTED=0; ANCHOR_TYPE="none"; MANIFEST_EXISTED=0; SERVICE_WAS_ACTIVE=0; SERVICE_WAS_ENABLED=0
    MODULE_CREATED_DIRS=()
    local anchor="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"
    local bk_link_target=""

    if [[ -f "$P1_RUNTIME/$EXPORTER_BIN" ]]; then
        BIN_EXISTED=1
        say "  [备份] 旧二进制：$P1_RUNTIME/$EXPORTER_BIN → $BK_EXPORTER/$EXPORTER_BIN"
        cp -a "$P1_RUNTIME/$EXPORTER_BIN" "$BK_EXPORTER/$EXPORTER_BIN" || die "备份旧二进制失败" "ls -ld $BK_EXPORTER"
    fi
    if [[ -f "$CONFIG_FILE" ]]; then
        CONFIG_EXISTED=1
        say "  [备份] 旧配置：$CONFIG_FILE → $BK_EXPORTER/config"
        cp -a "$CONFIG_FILE" "$BK_EXPORTER/config" || die "备份旧配置失败" "ls -ld $BK_EXPORTER"
    fi
    if [[ -f "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" ]]; then
        UNIT_EXISTED=1
        say "  [备份] 旧 unit：$P1_SYSTEMD_DIR/$SERVICE_NAME.service → $BK_EXPORTER/unit.service"
        cp -a "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" "$BK_EXPORTER/unit.service" || die "备份旧 unit 失败" "ls -ld $BK_EXPORTER"
    fi
    if [[ -L "$anchor" ]]; then
        SYMLINK_EXISTED=1; ANCHOR_TYPE="symlink"
        bk_link_target="$(linux_path_readlink "$anchor" 2>/dev/null)" || bk_link_target='?'
        say "  [备份] 旧 systemd 锚点（符号链接）：$anchor → $bk_link_target"
        if linux_path_readlink "$anchor" > "$BK_EXPORTER/symlink.target" 2>/dev/null; then
            say "  [备份] 已记录旧锚点目标：$BK_EXPORTER/symlink.target"
        else
            warn "记录旧 systemd 锚点目标失败（回滚将使用默认目标）：$anchor"
        fi
    elif [[ -f "$anchor" ]]; then
        ANCHOR_TYPE="file"
        say "  [备份] 旧 systemd 锚点（普通文件）：$anchor → $BK_EXPORTER/anchor.file"
        cp -a "$anchor" "$BK_EXPORTER/anchor.file" || die "备份旧 systemd 锚点文件失败" "ls -ld $BK_EXPORTER"
    fi
    if [[ -f "$P1_MANIFEST" ]]; then
        MANIFEST_EXISTED=1
        say "  [备份] 旧 manifest：$P1_MANIFEST → $BK_EXPORTER/manifest.list"
        cp -a "$P1_MANIFEST" "$BK_EXPORTER/manifest.list" || die "备份 manifest 失败" "ls -ld $P1_STATE"
    fi
    if command -v systemctl >/dev/null 2>&1; then
        if exporter_systemd_is_active "$SERVICE_NAME"; then SERVICE_WAS_ACTIVE=1; fi
        if exporter_systemd_is_enabled "$SERVICE_NAME"; then SERVICE_WAS_ENABLED=1; fi
    fi
    say "  [备份] 原服务状态：active=$SERVICE_WAS_ACTIVE enabled=$SERVICE_WAS_ENABLED"
    # A-15：完整性标记。全部备份项写完才落 .complete；中途 die 的残留目录没有这个
    # 标记，人工恢复前必须先看标记，避免把半个快照当成有效备份。回滚只按显式文件名
    # 读取（bin/config/unit/manifest/symlink.target），不整目录搬用，故多一个标记文件无副作用。
    if ! printf 'module=%s\ntime=%s\nroot=%s\n' "$MODULE_ID" "$(date '+%F %T')" "$P1_ROOT" > "$BK_EXPORTER/.complete" 2>/dev/null; then
        warn "写备份完整性标记失败（该备份不可当作有效快照）：$BK_EXPORTER/.complete"
    fi
    ok "已备份到：$BK_EXPORTER（原服务运行状态：active=$SERVICE_WAS_ACTIVE enabled=$SERVICE_WAS_ENABLED）"
}

exporter_rollback() {
    local errs="" anchor="$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"
    local restore_target=""
    say "  [回滚] 开始回滚本次安装产物（备份：${BK_EXPORTER:-无}）"
    # A-15：.complete 由 exporter_backup_init 在全部备份项写完后落盘。缺标记说明快照
    # 不完整（备份中途失败，或被外部改动）。回滚仍尽力恢复（不因缺标记就放弃），但必须
    # 让操作者看到「这份恢复材料不完整」，而不是静默当成有效快照。
    if [[ -n "${BK_EXPORTER:-}" && -d "${BK_EXPORTER:-}" && ! -f "$BK_EXPORTER/.complete" ]]; then
        warn "回滚：备份目录缺少完整性标记（备份可能未完成，恢复材料不完整）：$BK_EXPORTER/.complete"
    fi

    if command -v systemctl >/dev/null 2>&1; then
        say "  [回滚] 停止/禁用本次服务：$SERVICE_NAME"
        if linux_systemd_disable_now "$SERVICE_NAME"; then
            say "  [回滚] 已停止/禁用本次服务：$SERVICE_NAME"
        else
            warn "回滚：停止/禁用服务失败（继续回滚）：$SERVICE_NAME"
        fi
    fi

    say "  [回滚] 删除本次新建二进制：$P1_RUNTIME/$EXPORTER_BIN"
    rm -f "$P1_RUNTIME/$EXPORTER_BIN" 2>/dev/null || errs="$errs rm-bin"
    say "  [回滚] 删除本次新建配置：$CONFIG_FILE"
    rm -f "$CONFIG_FILE" 2>/dev/null || errs="$errs rm-config"
    say "  [回滚] 删除本次新建 unit：$P1_SYSTEMD_DIR/$SERVICE_NAME.service"
    rm -f "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" 2>/dev/null || errs="$errs rm-unit"
    say "  [回滚] 处理本次安装改动过的锚点：$anchor"
    # 删除对象只有一类：安装新建、且指向本工具 unit 的那个链接（M2-1:367 拒绝删除语义）。
    # 按安装前的现状（ANCHOR_TYPE）分三态判断，避免把并发出现的异物当成安装产物删掉。
    local installed_target="$P1_SYSTEMD_DIR/$SERVICE_NAME.service"
    local original_target="" current_target=""
    case "${ANCHOR_TYPE:-none}" in
        symlink)
            original_target="$(cat "$BK_EXPORTER/symlink.target" 2>/dev/null)" || original_target=""
            if linux_path_is_symlink "$anchor"; then
                current_target="$(linux_path_readlink "$anchor" 2>/dev/null)" || current_target=""
                if [[ "$current_target" == "$installed_target" ]]; then
                    say "  [回滚] 锚点是本次安装新建的链接，删除：$anchor → $current_target"
                    linux_path_symlink_remove_exact "$anchor" "$installed_target" 2>/dev/null || errs="$errs rm-anchor"
                elif [[ -n "$original_target" && "$current_target" == "$original_target" ]]; then
                    say "  [回滚] 锚点仍指向安装前的目标，保留链接：$anchor → $current_target"
                else
                    say "  [回滚] 锚点指向未知目标，保留（不删他人条目）：$anchor → ${current_target:-?}"
                    errs="$errs rm-anchor-target-mismatch"
                fi
            elif [[ -e "$anchor" ]]; then
                say "  [回滚] 锚点已不是符号链接，保留（不删他人条目）：$anchor"
                errs="$errs rm-anchor-foreign"
            else
                say "  [回滚] 锚点已不存在，无需删除：$anchor"
            fi
            ;;
        file)
            if linux_path_is_symlink "$anchor"; then
                say "  [回滚] 锚点已被安装改为链接，删除：$anchor → $installed_target"
                linux_path_symlink_remove_exact "$anchor" "$installed_target" 2>/dev/null || errs="$errs rm-anchor"
            else
                say "  [回滚] 锚点仍是普通文件或已不存在，留给恢复步骤：$anchor"
            fi
            ;;
        *)
            if linux_path_is_symlink "$anchor"; then
                current_target="$(linux_path_readlink "$anchor" 2>/dev/null)" || current_target=""
                if [[ "$current_target" == "$installed_target" ]]; then
                    say "  [回滚] 删除本次安装新建的锚点：$anchor → $current_target"
                    linux_path_symlink_remove_exact "$anchor" "$installed_target" 2>/dev/null || errs="$errs rm-anchor"
                else
                    say "  [回滚] 锚点指向未知目标，保留（不删他人条目）：$anchor → ${current_target:-?}"
                    errs="$errs rm-anchor-foreign"
                fi
            elif [[ -e "$anchor" ]]; then
                say "  [回滚] 锚点是并发出现的异物，保留（不删他人条目）：$anchor"
                errs="$errs rm-anchor-foreign"
            else
                say "  [回滚] 锚点未由本次安装创建，无需删除：$anchor"
            fi
            ;;
    esac

    if [[ "${BIN_EXISTED:-0}" -eq 1 && -f "$BK_EXPORTER/$EXPORTER_BIN" ]]; then
        say "  [回滚] 恢复旧二进制：$BK_EXPORTER/$EXPORTER_BIN → $P1_RUNTIME/$EXPORTER_BIN"
        linux_fs_install_file 0755 "$BK_EXPORTER/$EXPORTER_BIN" "$P1_RUNTIME/$EXPORTER_BIN" 2>/dev/null || errs="$errs restore-bin"
    fi
    if [[ "${CONFIG_EXISTED:-0}" -eq 1 && -f "$BK_EXPORTER/config" ]]; then
        say "  [回滚] 恢复旧配置：$BK_EXPORTER/config → $CONFIG_FILE"
        linux_fs_install_file 600 "$BK_EXPORTER/config" "$CONFIG_FILE" 2>/dev/null || errs="$errs restore-config"
    fi
    if [[ "${UNIT_EXISTED:-0}" -eq 1 && -f "$BK_EXPORTER/unit.service" ]]; then
        say "  [回滚] 恢复旧 unit：$BK_EXPORTER/unit.service → $P1_SYSTEMD_DIR/$SERVICE_NAME.service"
        linux_fs_install_file 644 "$BK_EXPORTER/unit.service" "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" 2>/dev/null || errs="$errs restore-unit"
    fi
    if [[ "${ANCHOR_TYPE:-none}" == "symlink" ]]; then
        say "  [回滚] 恢复旧 systemd 锚点符号链接：$anchor"
        mkdir -p "$P1_SYSTEMD_UNIT_DIR" 2>/dev/null || true
        # 目标取安装前记录；记录缺失或读失败时沿用旧行为（默认指向本工具 unit）并只 warn
        restore_target="$(cat "$BK_EXPORTER/symlink.target" 2>/dev/null)" || restore_target=""
        [[ -n "$restore_target" ]] || { restore_target="$P1_SYSTEMD_DIR/$SERVICE_NAME.service"; warn "旧锚点目标未能恢复（记录缺失），回滚后锚点指向默认目标：$anchor"; }
        linux_path_symlink_ensure "$anchor" "$restore_target" 2>/dev/null || errs="$errs restore-symlink"
        exporter_check_anchor_entry_trust_after_ensure "$anchor" "$restore_target" || errs="$errs restore-symlink-owner"
    elif [[ "${ANCHOR_TYPE:-none}" == "file" ]]; then
        say "  [回滚] 恢复旧 systemd 锚点文件：$anchor"
        mkdir -p "$P1_SYSTEMD_UNIT_DIR" 2>/dev/null || true
        if [[ -L "$anchor" ]]; then
            # install 会写穿符号链接改到别处，必须先拒绝（M2-1:367 同一收紧方向）
            warn "回滚：锚点路径已被改为符号链接，拒绝写穿，跳过恢复：$anchor"
            errs="$errs restore-anchor-file"
        else
            linux_fs_install_file 644 "$BK_EXPORTER/anchor.file" "$anchor" 2>/dev/null || errs="$errs restore-anchor-file"
        fi
    fi
    if [[ "${MANIFEST_EXISTED:-0}" -eq 1 && -f "$BK_EXPORTER/manifest.list" ]]; then
        say "  [回滚] 恢复旧 manifest：$BK_EXPORTER/manifest.list → $P1_MANIFEST"
        cp -a "$BK_EXPORTER/manifest.list" "$P1_MANIFEST" 2>/dev/null || errs="$errs restore-manifest"
    elif [[ "${MANIFEST_EXISTED:-0}" -eq 0 ]]; then
        say "  [回滚] 删除本次新建 manifest：$P1_MANIFEST"
        rm -f "$P1_MANIFEST" 2>/dev/null || true
    fi
    if [[ "${SECRETS_DIR_CREATED:-0}" -eq 1 ]]; then
        say "  [回滚] 删除本次新建的 secrets 目录（仅空目录）：$P1_SECRETS"
        if rmdir "$P1_SECRETS" 2>/dev/null; then
            say "  [回滚] 已删除空 secrets 目录：$P1_SECRETS"
        else
            say "  [回滚] secrets 目录非空或删除失败，保留：$P1_SECRETS"
        fi
    fi
    # F-4：模块新建目录的安装回滚（仅 rmdir 空目录；非空即保留并记入 errs）
    # A-13：登记项格式 「路径|device:inode」。回滚前复核同一性——路径可以被外部特权
    # 进程换成另一个空目录，只比路径无法证明「这是本次创建的目录」。
    if declare -p MODULE_CREATED_DIRS >/dev/null 2>&1 && [[ "${#MODULE_CREATED_DIRS[@]}" -gt 0 ]]; then
        say "  [回滚] 删除本次安装新建的模块目录（仅空目录，逆序）：${#MODULE_CREATED_DIRS[@]} 个"
        local i=0 mdir="" mentry="" mid="" mcur=""
        for (( i=${#MODULE_CREATED_DIRS[@]}-1; i>=0; i-- )); do
            mentry="${MODULE_CREATED_DIRS[i]}"
            [[ -n "$mentry" ]] || continue
            mdir="${mentry%%|*}"
            mid="${mentry#*|}"
            [[ "$mid" == "$mentry" ]] && mid=""      # 无 '|' ⇒ 旧格式/未记录身份
            if [[ -z "$mid" ]]; then
                say "  [回滚] 目录未登记身份，无法证明是本次创建，保留：$mdir"
                errs="$errs rmdir-module-dir-no-id"
                continue
            fi
            mcur="$(stat -c '%d:%i' -- "$mdir" 2>/dev/null)" || mcur=""
            if [[ "$mcur" != "$mid" ]]; then
                say "  [回滚] 目录身份已变（期望 $mid，实际 ${mcur:-不可读}），保留不删：$mdir"
                errs="$errs rmdir-module-dir-replaced"
                continue
            fi
            if rmdir -- "$mdir" 2>/dev/null; then
                say "  [回滚] 已删除本次新建的空目录：$mdir"
            else
                say "  [回滚] 目录非空或删除失败，保留：$mdir"
                errs="$errs rmdir-module-dir"
            fi
        done
    fi
    # 回滚路径禁止 die（会中断后续回滚动作）：三态判定，查不出时保留账号
    # 并把该事件记入 errs，由调用方按「回滚存在失败项」处理。
    local rc_id=0
    if [[ "${USER_CREATED:-0}" -eq 1 && "${USER_EXISTED:-0}" -eq 0 ]]; then
        linux_identity_user_exists "$SERVICE_USER" || rc_id=$?
        case "$rc_id" in
            0)
                say "  [回滚] 删除本次新建系统用户：$SERVICE_USER"
                linux_identity_delete_user "$SERVICE_USER" >/dev/null 2>&1 || errs="$errs userdel"
                ;;
            1) say "  [回滚] 本次新建系统用户已不存在：$SERVICE_USER" ;;
            *)
                say "  [回滚] 无法判定系统用户是否存在，保留不删：$SERVICE_USER（查询返回 $rc_id）"
                errs="$errs user-exists-unknown"
                ;;
        esac
    fi
    rc_id=0
    if [[ "${GROUP_CREATED:-0}" -eq 1 && "${GROUP_EXISTED:-0}" -eq 0 ]]; then
        linux_identity_group_exists "$SERVICE_GROUP" || rc_id=$?
        case "$rc_id" in
            0)
                say "  [回滚] 删除本次新建系统组：$SERVICE_GROUP"
                linux_identity_delete_group "$SERVICE_GROUP" >/dev/null 2>&1 || errs="$errs groupdel"
                ;;
            1) say "  [回滚] 本次新建系统组已不存在：$SERVICE_GROUP" ;;
            *)
                say "  [回滚] 无法判定系统组是否存在，保留不删：$SERVICE_GROUP（查询返回 $rc_id）"
                errs="$errs group-exists-unknown"
                ;;
        esac
    fi
    if command -v systemctl >/dev/null 2>&1; then
        say "  [回滚] systemctl daemon-reload"
        linux_systemd_daemon_reload >/dev/null 2>&1 || errs="$errs daemon-reload"
        if [[ "${SERVICE_WAS_ACTIVE:-0}" -eq 1 && -f "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" ]]; then
            say "  [回滚] 恢复原服务 active 状态：$SERVICE_NAME（enable + restart）"
            linux_systemd_enable "$SERVICE_NAME" >/dev/null 2>&1 || errs="$errs enable-old"
            linux_systemd_restart "$SERVICE_NAME" >/dev/null 2>&1 || errs="$errs restart-old"
            exporter_systemd_is_active "$SERVICE_NAME" || errs="$errs old-service-not-active"
        elif [[ "${SERVICE_WAS_ENABLED:-0}" -eq 1 && -f "$P1_SYSTEMD_DIR/$SERVICE_NAME.service" ]]; then
            say "  [回滚] 恢复原服务 enabled 状态：$SERVICE_NAME"
            linux_systemd_enable "$SERVICE_NAME" >/dev/null 2>&1 || errs="$errs enable-old"
        fi
    fi
    if [[ -n "$errs" ]]; then
        warn "回滚存在失败项：${errs}；备份保留：$BK_EXPORTER"
        return 1
    fi
    ok "已回滚到安装前状态（备份保留：$BK_EXPORTER）"
    return 0
}

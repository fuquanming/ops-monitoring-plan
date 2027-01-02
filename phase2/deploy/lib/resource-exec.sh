#!/usr/bin/env bash
# shellcheck shell=bash
# =============================================================================
# 资源生命周期编排（M3-3-C）。
#
# 用途：把 resources.conf 的声明交给 resources_load 校验，并提供只读计划。
# 参数：rx_plan <module_dir> <module_id>。
# 退出码：0=计划有效；1/2/3/4/5=透传 resources_load 的分类错误；
#         6=内部拓扑无法收敛（防御性失败）。
# 依赖：调用方按顺序加载 paths.sh、lib.sh、allowlist.sh、manifest-validation.sh、
#       resources.sh；本文件不 source 依赖，不执行 Docker 命令，不写账本或 manifest。
# =============================================================================

RX_ORDER=()

_rx_plan_order() { # 使用稳定 Kahn 排序；同一层按声明顺序输出。
    local i id type target extra action delete after
    local progress
    local -A seen=()
    RX_ORDER=()

    for ((i = 0; i < RES_COUNT; i++)); do
        IFS='|' read -r id type target extra action delete after <<< "${RES_ROWS[$i]}"
        seen["$id"]=0
    done

    while (( ${#RX_ORDER[@]} < RES_COUNT )); do
        progress=0
        for ((i = 0; i < RES_COUNT; i++)); do
            IFS='|' read -r id type target extra action delete after <<< "${RES_ROWS[$i]}"
            [[ "${seen[$id]}" == "0" ]] || continue
            if [[ "$after" != "-" && "$after" != @* && "${seen[$after]:-0}" != "1" ]]; then
                continue
            fi
            RX_ORDER+=("$i")
            seen["$id"]=1
            progress=1
        done
        (( progress == 1 )) || {
            printf '[失败] 资源 AFTER 拓扑无法收敛；检查资源 ID 和依赖环：%s\n' "${RES_IDS[*]}" >&2
            return 6
        }
    done
    return 0
}

rx_plan() { # <module_dir> <module_id>：只读输出，不取锁、不写盘、不调用 Adapter。
    local module_dir="${1:-}" module_id="${2:-}" rc i
    if [[ -z "$module_dir" || -z "$module_id" ]]; then
        printf '[失败] rx_plan 参数缺失：module_dir=<%s> module_id=<%s>\n' "$module_dir" "$module_id" >&2
        return 1
    fi
    if resources_load "$module_dir" "$module_id"; then
        rc=0
    else
        rc=$?
        printf '[失败] 资源声明校验失败（rc=%s，模块=%s，文件=%s/resources.conf）\n' "$rc" "$module_id" "$module_dir" >&2
        return "$rc"
    fi
    _rx_plan_order || return $?
    printf '[计划] 模块=%s 资源数=%s\n' "$module_id" "$RES_COUNT"
    for i in "${RX_ORDER[@]}"; do
        local row_id row_type row_target row_extra row_action row_delete row_after
        IFS='|' read -r row_id row_type row_target row_extra row_action row_delete row_after <<< "${RES_ROWS[$i]}"
        printf '[计划] id=%s type=%s target=%s extra=%s action=%s delete=%s after=%s\n' \
            "$row_id" "$row_type" "$row_target" "$row_extra" "$row_action" "$row_delete" "$row_after"
    done
    return 0
}

RX_APPLIED_IDS=()
RX_APPLIED_MODULE=""

_rx_session_for() { # <module_id> <res_id>：生成符合 ledger SESSION 形状的单资源会话值。
    local module_id="$1" res_id="$2" stamp
    stamp="$(date -u +%Y%m%dt%H%M%Sz 2>/dev/null)" || return 1
    [[ "$stamp" =~ ^[0-9]{8}t[0-9]{6}z$ ]] || return 1
    printf '%s-%s-%s-%s\n' "$module_id" "$res_id" "$stamp" "$$"
}

_rx_root_hash() { # P1_ROOT 的 SHA-256 前 12 位；标签只作必要条件。
    local sum
    [[ -n "${P1_ROOT:-}" ]] || return 1
    sum="$(printf '%s' "$P1_ROOT" | sha256sum 2>/dev/null)" || return 1
    sum="${sum%% *}"
    [[ "$sum" =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s\n' "${sum:0:12}"
}

_rx_dir_identity() { # <path> → dev:ino:uid:gid:mode。
    local path="$1"
    [[ -d "$path" && ! -L "$path" ]] || return 1
    stat -c '%d:%i:%u:%g:%a' -- "$path" 2>/dev/null
}

_rx_resource_index() { # <res_id> → ledger row index via stdout。
    _ledger_find_res "$1"
}

_rx_foreign_refs_loaded() { # <refs> <owner>：只解析本轮 ledger_load 已校验的内存快照，不二次读账本。
    local refs="$1" owner="$2" module out=""
    local -a modules=()
    [[ -n "$refs" && -n "$owner" ]] || return 1
    IFS=',' read -r -a modules <<< "$refs"
    for module in "${modules[@]}"; do
        [[ "$module" == "$owner" ]] || out+="$module"
_rx_existing_resource_ok() { # <res_id> <type> <name> <delete> <module_id>：验证 ACTIVE 账本行与实际身份。
    local res_id="$1" type="$2" name="$3" delete="$4" module_id="$5" i ident session actual rc=0
    i="$(_rx_resource_index "$res_id")" || return 1
    [[ "${_L_TYPE[$i]}" == "$type" && "${_L_NAME[$i]}" == "$name" \
        && "${_L_OWNER[$i]}" == "$module_id" && "${_L_DELETE[$i]}" == "$delete" \
        && "${_L_STATE[$i]}" == "ACTIVE" ]] || return 1
    ident="${_L_IDENT[$i]}"
    session="${_L_SESSION[$i]}"
    case "$type" in
        dir)
            actual="$(_rx_dir_identity "$name")" || return 1
            [[ "$actual" == "$ident" ]] || return 1
            ;;
        docker-network)
            declare -F ledger_probe_resource >/dev/null 2>&1 || return 2
            ledger_probe_resource "$type" "$name" "$ident" "$session" >/dev/null || rc=$?
            (( rc == 0 )) || return 1
            ;;
        docker-image)
            actual="$(docker_res_identity image "$name")" || return 1
            [[ "$actual" == "$ident" ]] || return 1
            ;;
        *) return 1 ;;
    esac
    return 0
}

_rx_apply_one() { # <row> <phase> <module_id>：单资源事务，失败保留 ERROR/open TXN。
    local row="$1" phase="$2" module_id="$3"
    local res_id type name extra action delete after session txn_id ident root_hash digest rc=0
    IFS='|' read -r res_id type name extra action delete after <<< "$row"
    case "$type:$action:$delete" in
        dir:create:exact|dir:create:manual)
            [[ "$phase" == A ]] || return 0
            ;;
        docker-network:create:exact)
            [[ "$phase" == B ]] || return 0
            ;;
        docker-image:ensure:keep)
            [[ "$phase" == C ]] || return 0
            ;;
        file:*)
            printf '[说明] 文件资源由 stack_files_apply 管理，resource-exec 不直接写文件：%s\n' "$res_id"
            return 0
            ;;
        *)
            printf '[失败] resource-exec 不支持资源声明策略：id=%s type=%s action=%s delete=%s\n' "$res_id" "$type" "$action" "$delete" >&2
            return 5
            ;;
    esac

    ledger_load || return 5
    if _ledger_find_res "$res_id" >/dev/null 2>&1; then
        if _rx_existing_resource_ok "$res_id" "$type" "$name" "$delete" "$module_id"; then
            printf '[跳过] 资源已登记且身份匹配：%s (%s)\n' "$res_id" "$type"
            return 0
        fi
        printf '[失败] 资源已有账本行但状态/归属/实际身份不匹配，拒绝覆盖：%s\n' "$res_id" >&2
        return 3
    fi

    case "$type" in
        dir)
            if [[ -e "$name" || -L "$name" ]]; then
                printf '[失败] 目标目录已存在但账本无记录，按他方资源拒绝接管：%s\n' "$name" >&2
                return 5
            fi
            _ledger_ancestors_ok "$name" || {
                printf '[失败] 目录父链不可信：%s（拒绝创建；检查 %s）\n' "$name" "${_LEDGER_BAD_ANCESTOR:-父目录链}" >&2
                return 5
            }
            ;;
        docker-network)
            [[ -n "${DOCKER_NETWORK_SUBNET:-}" && -n "${DOCKER_GW_IP:-}" ]] || {
                printf '[失败] 创建 Docker 网络缺少 DOCKER_NETWORK_SUBNET/DOCKER_GW_IP；由 stack_preflight 从 prod.env 读取后再调用\n' >&2
                return 5
            }
            _docker_cidr_ok "$DOCKER_NETWORK_SUBNET" && _docker_ipv4_ok "$DOCKER_GW_IP" || {
                printf '[失败] Docker 网络 IPAM 参数非法：subnet=%s gateway=%s；检查 prod.env\n' "$DOCKER_NETWORK_SUBNET" "$DOCKER_GW_IP" >&2
                return 5
            }
            root_hash="$(_rx_root_hash)" || {
                printf '[失败] 无法计算 P1_ROOT 身份摘要，拒绝创建网络\n' >&2
                return 5
            }
            rc=0; docker_res_exists network "$name" || rc=$?
            if (( rc == 0 )); then
                printf '[失败] 同名 Docker 网络已存在但账本无记录，拒绝接管：%s\n' "$name" >&2
                return 5
            elif (( rc != 1 )); then
                printf '[失败] Docker 网络状态无法判定（rc=%s），拒绝创建：%s\n' "$rc" "$name" >&2
                return 1
            fi
            ;;
        docker-image)
            [[ "$name" =~ @sha256:[0-9a-f]{64}$ ]] || { printf '[失败] 镜像必须使用完整 64 位 digest 引用：%s\n' "$name" >&2; return 5; }
            rc=0; docker_res_exists image "$name" || rc=$?
            (( rc == 0 || rc == 1 )) || {
                printf '[失败] 镜像 daemon 状态无法判定（rc=%s），拒绝创建事务：%s\n' "$rc" "$name" >&2
                return 1
            }
            ;;
    esac

    session="$(_rx_session_for "$module_id" "$res_id")" || { printf '[失败] 无法生成合法 SESSION：%s\n' "$res_id" >&2; return 5; }
    txn_id="$(ledger_txn_begin install "$res_id")" || { printf '[失败] 无法创建资源事务：%s\n' "$res_id" >&2; return 5; }
    if ! ledger_put "$res_id" "$type" "$name" "$module_id" "$module_id" PREPARING "$delete" - "$session" "$txn_id"; then
        printf '[失败] 写入 PREPARING 账本行失败；事务现场保留：%s (%s)\n' "$res_id" "$txn_id" >&2
        return 3
    fi

    case "$type" in
        dir)
            if ! mkdir -m 755 -- "$name"; then
                ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true
                printf '[失败] 创建目录失败，PREPARING 行转 ERROR 保留：%s\n' "$name" >&2
                return 3
            fi
            chmod 755 -- "$name" || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 设置目录权限失败：%s\n' "$name" >&2; return 3; }
            ledger_attr_ok "$name" 755 || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 新目录属主/模式复核失败：%s\n' "$name" >&2; return 3; }
            ident="$(_rx_dir_identity "$name")" || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 无法读取新目录身份：%s\n' "$name" >&2; return 3; }
            ;;
        docker-network)
            if ! docker_res_create_network "$name" "$DOCKER_NETWORK_SUBNET" "$DOCKER_GW_IP" \
                "io.monitoring.owner=$module_id" "io.monitoring.res=$res_id" \
                "io.monitoring.session=$session" "io.monitoring.generation=phase2" \
                "io.monitoring.root=$root_hash"; then
                ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true
                printf '[失败] Docker 网络创建失败；按 A-12 保留 ERROR 行与 open TXN：%s\n' "$name" >&2
                return 3
            fi
            ident="$(docker_res_identity network "$name")" || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 网络创建后无法读取 Engine ID；保留 ERROR：%s\n' "$name" >&2; return 3; }
            [[ "$ident" =~ ^[0-9a-f]{64}$ ]] || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 网络 Engine ID 形状非法；保留 ERROR：%s\n' "$name" >&2; return 3; }
            [[ "$(docker_res_network_label "$name" io.monitoring.session)" == "$session" \
                && "$(docker_res_network_label "$name" io.monitoring.owner)" == "$module_id" \
                && "$(docker_res_network_label "$name" io.monitoring.res)" == "$res_id" \
                && "$(docker_res_network_label "$name" io.monitoring.generation)" == "phase2" \
                && "$(docker_res_network_label "$name" io.monitoring.root)" == "$root_hash" ]] || {
                ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true
                printf '[失败] 新网络 owner/res/session/generation/root 标签复核失败；保留 ERROR：%s\n' "$name" >&2
                return 3
            }
            ;;
        docker-image)
            digest="${name##*@}"
            if ! docker_res_ensure_image "$name" "$digest"; then
                ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true
                printf '[失败] 镜像 digest ensure 失败；按 A-12 保留 ERROR 行与 open TXN：%s\n' "$name" >&2
                return 3
            fi
            ident="$(docker_res_identity image "$name")" || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 镜像 ensure 后无法读取 Engine ID；保留 ERROR：%s\n' "$name" >&2; return 3; }
            [[ "$ident" =~ ^sha256:[0-9a-f]{64}$ ]] || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 镜像 Engine ID 形状非法；保留 ERROR：%s\n' "$name" >&2; return 3; }
            ;;
    esac

    if ! ledger_set_state "$res_id" CREATED "$ident" || ! ledger_set_state "$res_id" ACTIVE; then
        ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true
        printf '[失败] 写入 CREATED/ACTIVE 失败；资源与账本现场保留：%s\n' "$res_id" >&2
        return 3
    fi
    RX_APPLIED_IDS+=("$res_id")
    if ! ledger_txn_end "$txn_id" done; then
        RX_APPLIED_IDS=("${RX_APPLIED_IDS[@]:0:${#RX_APPLIED_IDS[@]}-1}")
        printf '[失败] 结束资源事务失败；ACTIVE 行与 open TXN 现场保留，交恢复流程处理：%s\n' "$res_id" >&2
        return 3
    fi
    printf '[完成] 资源已登记 ACTIVE：%s (%s)\n' "$res_id" "$type"
    return 0
}

_rx_rollback_applied() { # <module_id>：逆序回滚本轮新建的 exact 资源；keep/manual 只保留。
    local module_id="$1" n res_id i type name owner refs delete ident session txn_id rc=0 absent_rc=0 remove_rc=0
    for ((n = ${#RX_APPLIED_IDS[@]} - 1; n >= 0; n--)); do
        res_id="${RX_APPLIED_IDS[$n]}"
        ledger_load || { rc=1; continue; }
        i="$(_ledger_find_res "$res_id")" || { rc=1; continue; }
        type="${_L_TYPE[$i]}"; name="${_L_NAME[$i]}"; owner="${_L_OWNER[$i]}"
        refs="${_L_REFS[$i]}"; delete="${_L_DELETE[$i]}"
        ident="${_L_IDENT[$i]}"; session="${_L_SESSION[$i]}"
        [[ "$owner" == "$module_id" ]] || { rc=1; continue; }
        remove_rc=0; absent_rc=0
        if [[ "$delete" == keep || "$delete" == manual ]]; then
            printf '[保留] 回滚不删除策略=%s 的资源：%s\n' "$delete" "$res_id"
            continue
        fi
        txn_id="$(ledger_txn_begin uninstall "$res_id")" || { rc=1; continue; }
        if ! ledger_put "$res_id" "$type" "$name" "$owner" "$refs" DELETING "$delete" "$ident" "$session" "$txn_id"; then
            rc=1
            continue
        fi
        case "$type" in
            dir)
                if [[ "$(_rx_dir_identity "$name" 2>/dev/null)" != "$ident" ]]; then rc=1; continue; fi
                rmdir -- "$name" || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; rc=1; continue; }
                [[ ! -e "$name" && ! -L "$name" ]] || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; rc=1; continue; }
                ;;
            docker-network)
                docker_res_remove_network "$name" "$ident" "$session" || remove_rc=$?
                docker_res_exists network "$name"; absent_rc=$?
                if (( absent_rc == 1 && remove_rc != 0 )); then
                    printf '[回滚] Adapter 返回 rc=%s，但独立探测确认网络已不存在：%s\n' "$remove_rc" "$name"
                fi
                (( absent_rc == 1 )) || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; rc=1; continue; }
                ;;
            *) rc=1; continue ;;
        esac
        if ! ledger_drop_deleted "$res_id" "$type" "$name" "$ident" "$session"; then rc=1; continue; fi
        ledger_txn_end "$txn_id" done || rc=1
    done
    if (( rc == 0 )); then RX_APPLIED_IDS=(); RX_APPLIED_MODULE=""; fi
    return "$rc"
}

_rx_has_open_txn_for_module() { # <module_id>：声明资源仍有关联 open TXN 时返回 1。
    local module_id="$1" txn_i row_i txn_res row_id row_type row_name row_extra row_action row_delete row_after
    for ((txn_i = 0; txn_i < _L_N_TXN; txn_i++)); do
        [[ "${_L_TXN_STATE[$txn_i]}" == open ]] || continue
        txn_res="${_L_TXN_RES[$txn_i]}"
        for ((row_i = 0; row_i < RES_COUNT; row_i++)); do
            IFS='|' read -r row_id row_type row_name row_extra row_action row_delete row_after <<< "${RES_ROWS[$row_i]}"
            if [[ "$row_id" == "$txn_res" ]]; then
                printf '[失败] 模块资源仍有关联 open TXN：res_id=%s txn_id=%s；先执行恢复/人工核验\n' "$txn_res" "${_L_TXN_ID[$txn_i]}" >&2
                return 1
            fi
        done
    done
    return 0
}
_rx_check_module_ledger() { # <module_id>：拒绝未声明的模块账本行及关联 open TXN。
    local module_id="$1" ledger_i row_i res_id type name extra action delete after declared
    for ((ledger_i = 0; ledger_i < _L_N_RES; ledger_i++)); do
        [[ "${_L_OWNER[$ledger_i]}" == "$module_id" ]] || continue
        [[ "${_L_TYPE[$ledger_i]}" == compose-project ]] && continue
        declared=0
        for ((row_i = 0; row_i < RES_COUNT; row_i++)); do
            IFS='|' read -r res_id type name extra action delete after <<< "${RES_ROWS[$row_i]}"
            [[ "$res_id" == "${_L_RES_ID[$ledger_i]}" ]] && declared=1
        done
        (( declared == 1 )) || {
            printf '[失败] 账本存在未在 resources.conf 声明的模块资源：%s\n' "${_L_RES_ID[$ledger_i]}" >&2
            return 1
        }
    done
    _rx_has_open_txn_for_module "$module_id"
}
rx_apply() { # <module_dir> <module_id> <A|B|C>：按阶段应用目录/网络/镜像。
    local module_dir="${1:-}" module_id="${2:-}" phase="${3:-}" i row rc=0
    [[ "$phase" =~ ^(A|B|C)$ ]] || { printf '[失败] rx_apply 阶段必须是 A/B/C，实际=%s\n' "$phase" >&2; return 1; }
    [[ -n "$module_dir" && -n "$module_id" ]] || { printf '[失败] rx_apply 缺少 module_dir/module_id\n' >&2; return 1; }
    if [[ "${P1_DRY_RUN:-0}" == 1 ]]; then
        printf '[计划] dry-run：不取账本锁、不写账本、不执行资源动作\n'
        rx_plan "$module_dir" "$module_id"
        return $?
    fi
    _ledger_require_lock || { printf '[失败] rx_apply 要求调用方先持有 ledger_lock\n' >&2; return 5; }
    if [[ -n "$RX_APPLIED_MODULE" && "$RX_APPLIED_MODULE" != "$module_id" ]]; then
        printf '[失败] rx_apply 阶段模块与当前事务不一致：%s != %s\n' "$module_id" "$RX_APPLIED_MODULE" >&2
        return 4
    fi
    if [[ -z "$RX_APPLIED_MODULE" ]]; then
        RX_APPLIED_IDS=()
        RX_APPLIED_MODULE="$module_id"
    fi
    resources_load "$module_dir" "$module_id" || return $?
    _rx_plan_order || return $?
    ledger_load || return 5
    _rx_check_module_ledger "$module_id" || return 3
    for i in "${RX_ORDER[@]}"; do
        row="${RES_ROWS[$i]}"
        if _rx_apply_one "$row" "$phase" "$module_id"; then
            continue
        else
            rc=$?
            printf '[失败] 阶段 %s 应用资源失败（rc=%s），开始逆序回滚本轮已创建资源\n' "$phase" "$rc" >&2
            if _rx_rollback_applied "$module_id"; then
                return "$rc"
            fi
            printf '[告警] 逆序回滚未完成；账本/事务现场保留供人工核验\n' >&2
            return 3
        fi
    done
    return 0
}

rx_rollback() { # <module_id>：Compose/selfcheck 阶段失败时，由调用方回滚本进程 rx_apply 创建的资源。
    local module_id="${1:-}"
    [[ -n "$module_id" ]] || { printf '[失败] rx_rollback 缺少 module_id\n' >&2; return 1; }
    if [[ "${P1_DRY_RUN:-0}" == 1 ]]; then printf '[计划] dry-run：跳过资源回滚，不写账本/不调用 Adapter\n'; return 0; fi
    _ledger_require_lock || { printf '[失败] rx_rollback 要求调用方先持有 ledger_lock\n' >&2; return 5; }
    [[ -z "$RX_APPLIED_MODULE" || "$RX_APPLIED_MODULE" == "$module_id" ]] || {
        printf '[失败] rx_rollback 模块与本轮应用记录不一致：%s != %s\n' "$module_id" "$RX_APPLIED_MODULE" >&2
        return 4
    }
    _rx_rollback_applied "$module_id"
}

_rx_teardown_preflight() { # <module_id>：全表只读闸门，任何一项失败则零删除。
    local module_id="$1" row_i ledger_i res_id type name extra action delete after ident session rc foreign children
    ledger_load || return 5
    _rx_check_module_ledger "$module_id" || return 4
    for ((row_i = 0; row_i < RES_COUNT; row_i++)); do
        IFS='|' read -r res_id type name extra action delete after <<< "${RES_ROWS[$row_i]}"
        if ! ledger_i="$(_ledger_find_res "$res_id")"; then
            case "$type:$delete" in
                docker-image:keep|dir:manual)
                    printf '[保留] 无账本行的 keep/manual 声明不接管：%s\n' "$res_id"
                    continue
                    ;;
                dir:exact|file:exact)
                    if [[ -e "$name" || -L "$name" ]]; then
                        printf '[失败] 目标存在但账本无记录，按他方资源拒绝卸载：%s\n' "$name" >&2
                        return 4
                    fi
                    continue
                    ;;
                docker-network:exact)
                    rc=0; docker_res_exists network "$name" || rc=$?
                    (( rc == 1 )) && continue
                    printf '[失败] 网络无账本记录且不能确认 ABSENT（rc=%s），零删除：%s\n' "$rc" "$name" >&2
                    return 4
                    ;;
                *)
                    printf '[失败] 声明资源无账本行，零删除：%s\n' "$res_id" >&2
                    return 4
                    ;;
            esac
        fi
        [[ "${_L_OWNER[$ledger_i]}" == "$module_id" && "${_L_TYPE[$ledger_i]}" == "$type" \
            && "${_L_NAME[$ledger_i]}" == "$name" && "${_L_DELETE[$ledger_i]}" == "$delete" \
            && "${_L_STATE[$ledger_i]}" == "ACTIVE" ]] || {
            printf '[失败] 资源账本状态/OWNER/TYPE/NAME/DELETE 不匹配，零删除：%s\n' "$res_id" >&2
            return 4
        }
        delete="${_L_DELETE[$ledger_i]}"
        foreign="$(_rx_foreign_refs_loaded "${_L_REFS[$ledger_i]}" "$module_id")" || {
            printf '[失败] 无法解析已校验账本中的 REFS，零删除：%s\\n' "$res_id" >&2
            return 5
        }
        if [[ -n "$foreign" ]]; then
            printf '[失败] 资源仍被其他模块引用，零删除：%s；引用=%s\\n' "$res_id" "${foreign//$'\\n'/,}" >&2
            return 4
        fi
        case "$type" in
            dir)
                ident="${_L_IDENT[$ledger_i]}"
                [[ "$(_rx_dir_identity "$name" 2>/dev/null)" == "$ident" ]] || {
                    printf '[失败] 目录身份变化或无法读取，零删除：%s\\n' "$name" >&2
                    return 4
                }
                if [[ "$delete" == manual ]]; then
                    printf '[保留] DELETE=manual，目录身份匹配，卸载不删除：%s\\n' "$res_id"
                    continue
                fi
                children="$(find "$name" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" || return 4
                [[ -z "$children" ]] || {
                    printf '[失败] 目录非空，卸载前置检查拒绝整批删除：%s\\n' "$name" >&2
                    return 4
                }
                ;;
            docker-network)
                ident="${_L_IDENT[$ledger_i]}"; session="${_L_SESSION[$ledger_i]}"
                rc=0; ledger_probe_resource "$type" "$name" "$ident" "$session" >/dev/null || rc=$?
                (( rc == 0 )) || {
                    printf '[失败] 网络归属探测非 MATCH（rc=%s），零删除：%s\\n' "$rc" "$name" >&2
                    return 4
                }
                ;;
            docker-image)
                ident="${_L_IDENT[$ledger_i]}"
                actual="$(docker_res_identity image "$name" 2>/dev/null)" || {
                    printf '[失败] keep 镜像身份无法读取，零删除：%s\\n' "$name" >&2
                    return 4
                }
                [[ "$actual" == "$ident" ]] || {
                    printf '[失败] keep 镜像身份与账本不匹配，零删除：%s\\n' "$name" >&2
                    return 4
                }
                printf '[保留] DELETE=keep，镜像身份匹配，卸载不删除：%s\\n' "$res_id"
                continue
                ;;
            file)
                printf '[说明] 文件由 stack_files_remove 按指纹单独处理：%s\\n' "$res_id"
                continue
                ;;
            *)
                printf '[失败] C 批不支持该资源类型的自动卸载：%s (%s)\\n' "$res_id" "$type" >&2
                return 5
                ;;
        esac
    done
    return 0
}
_rx_teardown_one() { # <row> <module_id>：单资源 DELETING→删除→后探测→专用清账。
    local row="$1" module_id="$2"
    local res_id type name extra action delete after i owner refs ident session txn_id rc=0
    IFS='|' read -r res_id type name extra action delete after <<< "$row"
    case "$type:$delete" in
        docker-image:keep|dir:manual|file:*) return 0 ;;
        dir:exact|docker-network:exact) : ;;
        *) return 5 ;;
    esac
    ledger_load || return 5
    i="$(_ledger_find_res "$res_id")" || return 0
    owner="${_L_OWNER[$i]}"; refs="${_L_REFS[$i]}"
    ident="${_L_IDENT[$i]}"; session="${_L_SESSION[$i]}"
    [[ "$owner" == "$module_id" && "${_L_TYPE[$i]}" == "$type" \
        && "${_L_NAME[$i]}" == "$name" && "${_L_DELETE[$i]}" == "$delete" \
        && "${_L_STATE[$i]}" == "ACTIVE" ]] || return 4
    txn_id="$(ledger_txn_begin uninstall "$res_id")" || return 5
    if ! ledger_put "$res_id" "$type" "$name" "$owner" "$refs" DELETING "$delete" "$ident" "$session" "$txn_id"; then
        printf '[失败] 写入 DELETING 失败；资源未删除：%s\n' "$res_id" >&2
        return 5
    fi
    case "$type" in
        dir)
            [[ "$(_rx_dir_identity "$name" 2>/dev/null)" == "$ident" ]] || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; return 4; }
            rmdir -- "$name" || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 目录非空或删除失败，保留 ERROR：%s\n' "$name" >&2; return 3; }
            [[ ! -e "$name" && ! -L "$name" ]] || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; return 3; }
            ;;
        docker-network)
            docker_res_remove_network "$name" "$ident" "$session" || rc=$?
            docker_res_exists network "$name"; rc=$?
            (( rc == 1 )) || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 网络删除后探测未确认 ABSENT（rc=%s），保留现场：%s\n' "$rc" "$name" >&2; return 3; }
            ;;
    esac
    if ! ledger_drop_deleted "$res_id" "$type" "$name" "$ident" "$session"; then
        printf '[失败] 资源已确认删除，但账本专用出口失败；保留 DELETING：%s\n' "$res_id" >&2
        return 3
    fi
    ledger_txn_end "$txn_id" done || { printf '[失败] 删除事务收尾失败：%s\n' "$res_id" >&2; return 3; }
    if declare -F manifest_remove >/dev/null 2>&1; then
        if ! ( manifest_remove "$type|$name|$extra" ); then
            audit_log manifest-pending "remove:$res_id" 1
            printf '[告警] 资源已删除，manifest 记录待人工清理：%s\n' "$res_id" >&2
            return 1
        fi
    fi
    printf '[完成] 已删除并清理账本/manifest：%s\n' "$res_id"
    return 0
}

rx_teardown() { # <module_dir> <module_id>：全表闸门通过后按逆 AFTER 拓扑卸载 exact 资源。
    local module_dir="${1:-}" module_id="${2:-}" n i row rc=0
    [[ -n "$module_dir" && -n "$module_id" ]] || { printf '[失败] rx_teardown 缺少 module_dir/module_id\n' >&2; return 1; }
    if [[ "${P1_DRY_RUN:-0}" == 1 ]]; then
        printf '[计划] dry-run：不取账本锁、不删除资源、不写账本/manifest\n'
        rx_plan "$module_dir" "$module_id"
        return $?
    fi
    _ledger_require_lock || { printf '[失败] rx_teardown 要求调用方先持有 ledger_lock\n' >&2; return 5; }
    resources_load "$module_dir" "$module_id" || return $?
    _rx_plan_order || return $?
    _rx_teardown_preflight "$module_id" || return $?
    for ((n = ${#RX_ORDER[@]} - 1; n >= 0; n--)); do
        i="${RX_ORDER[$n]}"; row="${RES_ROWS[$i]}"
        if _rx_teardown_one "$row" "$module_id"; then
            continue
        else
            rc=$?
            printf '[失败] 卸载资源失败（rc=%s）；停止后续删除并保留现场\n' "$rc" >&2
            return "$rc"
        fi
    done
    return 0
}

rx_status() { # <module_dir> <module_id>：只读比较声明/账本/实际资源。
    local module_dir="${1:-}" module_id="${2:-}" i row res_id type name extra action delete after idx ident session actual rc=0 probe_rc
    [[ -n "$module_dir" && -n "$module_id" ]] || { printf '[失败] rx_status 缺少 module_dir/module_id\n' >&2; return 1; }
    resources_load "$module_dir" "$module_id" || return $?
    _rx_plan_order || return $?
    ledger_load || return 5
    for i in "${RX_ORDER[@]}"; do
        row="${RES_ROWS[$i]}"
        IFS='|' read -r res_id type name extra action delete after <<< "$row"
        if ! idx="$(_ledger_find_res "$res_id")"; then
            printf '[状态] id=%s state=MISSING（账本无记录）\n' "$res_id"
            rc=1
            continue
        fi
        ident="${_L_IDENT[$idx]}"; session="${_L_SESSION[$idx]}"
        if [[ "${_L_OWNER[$idx]}" != "$module_id" || "${_L_TYPE[$idx]}" != "$type" \
            || "${_L_NAME[$idx]}" != "$name" || "${_L_DELETE[$idx]}" != "$delete" \
            || "${_L_STATE[$idx]}" != ACTIVE ]]; then
            printf '[状态] id=%s state=%s owner=%s（声明/账本不一致或非 ACTIVE）\n' "$res_id" "${_L_STATE[$idx]}" "${_L_OWNER[$idx]}"
            rc=1
            continue
        fi
        case "$type" in
            dir) actual="$(_rx_dir_identity "$name" 2>/dev/null)"; [[ "$actual" == "$ident" ]] && probe_rc=0 || probe_rc=1 ;;
            docker-network) ledger_probe_resource "$type" "$name" "$ident" "$session" >/dev/null; probe_rc=$? ;;
            docker-image) actual="$(docker_res_identity image "$name" 2>/dev/null)"; [[ "$actual" == "$ident" ]] && probe_rc=0 || probe_rc=1 ;;
            file) probe_rc=2 ;;
            *) probe_rc=2 ;;
        esac
        case "$probe_rc" in
            0) printf '[状态] id=%s state=ACTIVE actual=MATCH\n' "$res_id" ;;
            1) printf '[状态] id=%s state=ACTIVE actual=FOREIGN_OR_MISSING\n' "$res_id"; rc=1 ;;
            *) printf '[状态] id=%s state=ACTIVE actual=UNREACHABLE_OR_DEFERRED\n' "$res_id"; rc=1 ;;
        esac
    done
    return "$rc"
}

rx_manifest_sync() { # <module_dir> <module_id>：同步 ACTIVE 声明；失败只记 manifest-pending，不回滚资源。
    local module_dir="${1:-}" module_id="${2:-}" row_i res_id type name extra action delete after ledger_i rc=0
    [[ -n "$module_dir" && -n "$module_id" ]] || { printf '[失败] rx_manifest_sync 缺少 module_dir/module_id\n' >&2; return 1; }
    if [[ "${P1_DRY_RUN:-0}" == 1 ]]; then printf '[计划] dry-run：不写 manifest，不修改资源/账本\n'; return 0; fi
    _ledger_require_lock || { printf '[失败] rx_manifest_sync 要求调用方先持有 ledger_lock\n' >&2; return 5; }
    declare -F manifest_add >/dev/null 2>&1 || { printf '[失败] manifest_add 未加载；请先 source lib/manifest.sh\n' >&2; return 5; }
    resources_load "$module_dir" "$module_id" || return $?
    ledger_load || return 5
    _rx_check_module_ledger "$module_id" || return 3
    for ((row_i = 0; row_i < RES_COUNT; row_i++)); do
        IFS='|' read -r res_id type name extra action delete after <<< "${RES_ROWS[$row_i]}"
        ledger_i="$(_ledger_find_res "$res_id")" || continue
        [[ "${_L_OWNER[$ledger_i]}" == "$module_id" && "${_L_TYPE[$ledger_i]}" == "$type" \
            && "${_L_NAME[$ledger_i]}" == "$name" && "${_L_DELETE[$ledger_i]}" == "$delete" \
            && "${_L_STATE[$ledger_i]}" == ACTIVE ]] || {
            audit_log manifest-pending "ledger-mismatch:$res_id" 1
            printf '[失败] manifest 同步发现声明与账本不一致：%s\n' "$res_id" >&2
            rc=1
            continue
        }
        case "$type" in
            dir|file|docker-network|docker-image) : ;;
            compose-project) continue ;;
            *)
                audit_log manifest-pending "unsupported-type:$res_id" 1
                printf '[失败] manifest 同步不支持资源类型：%s (%s)\n' "$res_id" "$type" >&2
                rc=1
                continue
                ;;
        esac
        if ! ( manifest_add "$type" "$name" "$extra" ); then
            audit_log manifest-pending "add:$res_id" 1
            printf '[失败] manifest 登记失败；资源保持 ACTIVE，不回滚：%s\n' "$res_id" >&2
            rc=1
        else
            printf '[完成] manifest 已同步：%s (%s)\n' "$res_id" "$type"
        fi
    done
    return "$rc"
}

rx_apply_commit() { # <module_id>：完整 install/selfcheck 成功后，关闭本进程回滚跟踪。
    local module_id="${1:-}"
    [[ -n "$module_id" && "$RX_APPLIED_MODULE" == "$module_id" ]] || {
        printf '[失败] rx_apply_commit 模块与本轮记录不匹配：%s\n' "$module_id" >&2
        return 4
    }
    RX_APPLIED_IDS=()
    RX_APPLIED_MODULE=""
    printf '[完成] 已提交本轮资源应用记录：%s\n' "$module_id"
    return 0
}
\\n'
    done
    printf '%s' "$out"
}

_rx_existing_resource_ok() { # <res_id> <type> <name> <delete> <module_id>：验证 ACTIVE 账本行与实际身份。
    local res_id="$1" type="$2" name="$3" delete="$4" module_id="$5" i ident session actual rc=0
    i="$(_rx_resource_index "$res_id")" || return 1
    [[ "${_L_TYPE[$i]}" == "$type" && "${_L_NAME[$i]}" == "$name" \
        && "${_L_OWNER[$i]}" == "$module_id" && "${_L_DELETE[$i]}" == "$delete" \
        && "${_L_STATE[$i]}" == "ACTIVE" ]] || return 1
    ident="${_L_IDENT[$i]}"
    session="${_L_SESSION[$i]}"
    case "$type" in
        dir)
            actual="$(_rx_dir_identity "$name")" || return 1
            [[ "$actual" == "$ident" ]] || return 1
            ;;
        docker-network)
            declare -F ledger_probe_resource >/dev/null 2>&1 || return 2
            ledger_probe_resource "$type" "$name" "$ident" "$session" >/dev/null || rc=$?
            (( rc == 0 )) || return 1
            ;;
        docker-image)
            actual="$(docker_res_identity image "$name")" || return 1
            [[ "$actual" == "$ident" ]] || return 1
            ;;
        *) return 1 ;;
    esac
    return 0
}

_rx_apply_one() { # <row> <phase> <module_id>：单资源事务，失败保留 ERROR/open TXN。
    local row="$1" phase="$2" module_id="$3"
    local res_id type name extra action delete after session txn_id ident root_hash digest rc=0
    IFS='|' read -r res_id type name extra action delete after <<< "$row"
    case "$phase:$type:$action:$delete" in
        A:dir:create:exact|A:dir:create:manual) : ;;
        B:docker-network:create:exact) : ;;
        C:docker-image:ensure:keep) : ;;
        *) return 0 ;;
    esac

    ledger_load || return 5
    if _ledger_find_res "$res_id" >/dev/null 2>&1; then
        if _rx_existing_resource_ok "$res_id" "$type" "$name" "$delete" "$module_id"; then
            printf '[跳过] 资源已登记且身份匹配：%s (%s)\n' "$res_id" "$type"
            return 0
        fi
        printf '[失败] 资源已有账本行但状态/归属/实际身份不匹配，拒绝覆盖：%s\n' "$res_id" >&2
        return 3
    fi

    case "$type" in
        dir)
            if [[ -e "$name" || -L "$name" ]]; then
                printf '[失败] 目标目录已存在但账本无记录，按他方资源拒绝接管：%s\n' "$name" >&2
                return 5
            fi
            _ledger_ancestors_ok "$name" || {
                printf '[失败] 目录父链不可信：%s（拒绝创建；检查 %s）\n' "$name" "${_LEDGER_BAD_ANCESTOR:-父目录链}" >&2
                return 5
            }
            ;;
        docker-network)
            [[ -n "${DOCKER_NETWORK_SUBNET:-}" && -n "${DOCKER_GW_IP:-}" ]] || {
                printf '[失败] 创建 Docker 网络缺少 DOCKER_NETWORK_SUBNET/DOCKER_GW_IP；由 stack_preflight 从 prod.env 读取后再调用\n' >&2
                return 5
            }
            _docker_cidr_ok "$DOCKER_NETWORK_SUBNET" && _docker_ipv4_ok "$DOCKER_GW_IP" || {
                printf '[失败] Docker 网络 IPAM 参数非法：subnet=%s gateway=%s；检查 prod.env\n' "$DOCKER_NETWORK_SUBNET" "$DOCKER_GW_IP" >&2
                return 5
            }
            root_hash="$(_rx_root_hash)" || {
                printf '[失败] 无法计算 P1_ROOT 身份摘要，拒绝创建网络\n' >&2
                return 5
            }
            rc=0; docker_res_exists network "$name" || rc=$?
            if (( rc == 0 )); then
                printf '[失败] 同名 Docker 网络已存在但账本无记录，拒绝接管：%s\n' "$name" >&2
                return 5
            elif (( rc != 1 )); then
                printf '[失败] Docker 网络状态无法判定（rc=%s），拒绝创建：%s\n' "$rc" "$name" >&2
                return 1
            fi
            ;;
        docker-image)
            [[ "$name" =~ @sha256:[0-9a-f]{64}$ ]] || { printf '[失败] 镜像必须使用完整 64 位 digest 引用：%s\n' "$name" >&2; return 5; }
            rc=0; docker_res_exists image "$name" || rc=$?
            (( rc == 0 || rc == 1 )) || {
                printf '[失败] 镜像 daemon 状态无法判定（rc=%s），拒绝创建事务：%s\n' "$rc" "$name" >&2
                return 1
            }
            ;;
    esac

    session="$(_rx_session_for "$module_id" "$res_id")" || { printf '[失败] 无法生成合法 SESSION：%s\n' "$res_id" >&2; return 5; }
    txn_id="$(ledger_txn_begin install "$res_id")" || { printf '[失败] 无法创建资源事务：%s\n' "$res_id" >&2; return 5; }
    if ! ledger_put "$res_id" "$type" "$name" "$module_id" "$module_id" PREPARING "$delete" - "$session" "$txn_id"; then
        printf '[失败] 写入 PREPARING 账本行失败；事务现场保留：%s (%s)\n' "$res_id" "$txn_id" >&2
        return 3
    fi

    case "$type" in
        dir)
            if ! mkdir -m 755 -- "$name"; then
                ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true
                printf '[失败] 创建目录失败，PREPARING 行转 ERROR 保留：%s\n' "$name" >&2
                return 3
            fi
            chmod 755 -- "$name" || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 设置目录权限失败：%s\n' "$name" >&2; return 3; }
            ledger_attr_ok "$name" 755 || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 新目录属主/模式复核失败：%s\n' "$name" >&2; return 3; }
            ident="$(_rx_dir_identity "$name")" || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 无法读取新目录身份：%s\n' "$name" >&2; return 3; }
            ;;
        docker-network)
            if ! docker_res_create_network "$name" "$DOCKER_NETWORK_SUBNET" "$DOCKER_GW_IP" \
                "io.monitoring.owner=$module_id" "io.monitoring.res=$res_id" \
                "io.monitoring.session=$session" "io.monitoring.generation=phase2" \
                "io.monitoring.root=$root_hash"; then
                ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true
                printf '[失败] Docker 网络创建失败；按 A-12 保留 ERROR 行与 open TXN：%s\n' "$name" >&2
                return 3
            fi
            ident="$(docker_res_identity network "$name")" || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 网络创建后无法读取 Engine ID；保留 ERROR：%s\n' "$name" >&2; return 3; }
            [[ "$ident" =~ ^[0-9a-f]{64}$ ]] || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 网络 Engine ID 形状非法；保留 ERROR：%s\n' "$name" >&2; return 3; }
            [[ "$(docker_res_network_label "$name" io.monitoring.session)" == "$session" \
                && "$(docker_res_network_label "$name" io.monitoring.owner)" == "$module_id" \
                && "$(docker_res_network_label "$name" io.monitoring.res)" == "$res_id" \
                && "$(docker_res_network_label "$name" io.monitoring.generation)" == "phase2" \
                && "$(docker_res_network_label "$name" io.monitoring.root)" == "$root_hash" ]] || {
                ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true
                printf '[失败] 新网络 owner/res/session/generation/root 标签复核失败；保留 ERROR：%s\n' "$name" >&2
                return 3
            }
            ;;
        docker-image)
            digest="${name##*@}"
            if ! docker_res_ensure_image "$name" "$digest"; then
                ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true
                printf '[失败] 镜像 digest ensure 失败；按 A-12 保留 ERROR 行与 open TXN：%s\n' "$name" >&2
                return 3
            fi
            ident="$(docker_res_identity image "$name")" || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 镜像 ensure 后无法读取 Engine ID；保留 ERROR：%s\n' "$name" >&2; return 3; }
            [[ "$ident" =~ ^sha256:[0-9a-f]{64}$ ]] || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 镜像 Engine ID 形状非法；保留 ERROR：%s\n' "$name" >&2; return 3; }
            ;;
    esac

    if ! ledger_set_state "$res_id" CREATED "$ident" || ! ledger_set_state "$res_id" ACTIVE; then
        ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true
        printf '[失败] 写入 CREATED/ACTIVE 失败；资源与账本现场保留：%s\n' "$res_id" >&2
        return 3
    fi
    RX_APPLIED_IDS+=("$res_id")
    if ! ledger_txn_end "$txn_id" done; then
        RX_APPLIED_IDS=("${RX_APPLIED_IDS[@]:0:${#RX_APPLIED_IDS[@]}-1}")
        printf '[失败] 结束资源事务失败；ACTIVE 行与 open TXN 现场保留，交恢复流程处理：%s\n' "$res_id" >&2
        return 3
    fi
    printf '[完成] 资源已登记 ACTIVE：%s (%s)\n' "$res_id" "$type"
    return 0
}

_rx_rollback_applied() { # <module_id>：逆序回滚本轮新建的 exact 资源；keep/manual 只保留。
    local module_id="$1" n res_id i type name owner refs delete ident session txn_id rc=0 absent_rc=0 remove_rc=0
    for ((n = ${#RX_APPLIED_IDS[@]} - 1; n >= 0; n--)); do
        res_id="${RX_APPLIED_IDS[$n]}"
        ledger_load || { rc=1; continue; }
        i="$(_ledger_find_res "$res_id")" || { rc=1; continue; }
        type="${_L_TYPE[$i]}"; name="${_L_NAME[$i]}"; owner="${_L_OWNER[$i]}"
        refs="${_L_REFS[$i]}"; delete="${_L_DELETE[$i]}"
        ident="${_L_IDENT[$i]}"; session="${_L_SESSION[$i]}"
        [[ "$owner" == "$module_id" ]] || { rc=1; continue; }
        remove_rc=0; absent_rc=0
        if [[ "$delete" == keep || "$delete" == manual ]]; then
            printf '[保留] 回滚不删除策略=%s 的资源：%s\n' "$delete" "$res_id"
            continue
        fi
        txn_id="$(ledger_txn_begin uninstall "$res_id")" || { rc=1; continue; }
        if ! ledger_put "$res_id" "$type" "$name" "$owner" "$refs" DELETING "$delete" "$ident" "$session" "$txn_id"; then
            rc=1
            continue
        fi
        case "$type" in
            dir)
                if [[ "$(_rx_dir_identity "$name" 2>/dev/null)" != "$ident" ]]; then rc=1; continue; fi
                rmdir -- "$name" || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; rc=1; continue; }
                [[ ! -e "$name" && ! -L "$name" ]] || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; rc=1; continue; }
                ;;
            docker-network)
                docker_res_remove_network "$name" "$ident" "$session" || remove_rc=$?
                docker_res_exists network "$name"; absent_rc=$?
                if (( absent_rc == 1 && remove_rc != 0 )); then
                    printf '[回滚] Adapter 返回 rc=%s，但独立探测确认网络已不存在：%s\n' "$remove_rc" "$name"
                fi
                (( absent_rc == 1 )) || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; rc=1; continue; }
                ;;
            *) rc=1; continue ;;
        esac
        if ! ledger_drop_deleted "$res_id" "$type" "$name" "$ident" "$session"; then rc=1; continue; fi
        ledger_txn_end "$txn_id" done || rc=1
    done
    if (( rc == 0 )); then RX_APPLIED_IDS=(); RX_APPLIED_MODULE=""; fi
    return "$rc"
}

_rx_has_open_txn_for_module() { # <module_id>：声明资源仍有关联 open TXN 时返回 1。
    local module_id="$1" txn_i row_i txn_res row_id row_type row_name row_extra row_action row_delete row_after
    for ((txn_i = 0; txn_i < _L_N_TXN; txn_i++)); do
        [[ "${_L_TXN_STATE[$txn_i]}" == open ]] || continue
        txn_res="${_L_TXN_RES[$txn_i]}"
        for ((row_i = 0; row_i < RES_COUNT; row_i++)); do
            IFS='|' read -r row_id row_type row_name row_extra row_action row_delete row_after <<< "${RES_ROWS[$row_i]}"
            if [[ "$row_id" == "$txn_res" ]]; then
                printf '[失败] 模块资源仍有关联 open TXN：res_id=%s txn_id=%s；先执行恢复/人工核验\n' "$txn_res" "${_L_TXN_ID[$txn_i]}" >&2
                return 1
            fi
        done
    done
    return 0
}
_rx_check_module_ledger() { # <module_id>：拒绝未声明的模块账本行及关联 open TXN。
    local module_id="$1" ledger_i row_i res_id type name extra action delete after declared
    for ((ledger_i = 0; ledger_i < _L_N_RES; ledger_i++)); do
        [[ "${_L_OWNER[$ledger_i]}" == "$module_id" ]] || continue
        [[ "${_L_TYPE[$ledger_i]}" == compose-project ]] && continue
        declared=0
        for ((row_i = 0; row_i < RES_COUNT; row_i++)); do
            IFS='|' read -r res_id type name extra action delete after <<< "${RES_ROWS[$row_i]}"
            [[ "$res_id" == "${_L_RES_ID[$ledger_i]}" ]] && declared=1
        done
        (( declared == 1 )) || {
            printf '[失败] 账本存在未在 resources.conf 声明的模块资源：%s\n' "${_L_RES_ID[$ledger_i]}" >&2
            return 1
        }
    done
    _rx_has_open_txn_for_module "$module_id"
}
rx_apply() { # <module_dir> <module_id> <A|B|C>：按阶段应用目录/网络/镜像。
    local module_dir="${1:-}" module_id="${2:-}" phase="${3:-}" i row rc=0
    [[ "$phase" =~ ^(A|B|C)$ ]] || { printf '[失败] rx_apply 阶段必须是 A/B/C，实际=%s\n' "$phase" >&2; return 1; }
    [[ -n "$module_dir" && -n "$module_id" ]] || { printf '[失败] rx_apply 缺少 module_dir/module_id\n' >&2; return 1; }
    if [[ "${P1_DRY_RUN:-0}" == 1 ]]; then
        printf '[计划] dry-run：不取账本锁、不写账本、不执行资源动作\n'
        rx_plan "$module_dir" "$module_id"
        return $?
    fi
    _ledger_require_lock || { printf '[失败] rx_apply 要求调用方先持有 ledger_lock\n' >&2; return 5; }
    if [[ -n "$RX_APPLIED_MODULE" && "$RX_APPLIED_MODULE" != "$module_id" ]]; then
        printf '[失败] rx_apply 阶段模块与当前事务不一致：%s != %s\n' "$module_id" "$RX_APPLIED_MODULE" >&2
        return 4
    fi
    if [[ -z "$RX_APPLIED_MODULE" ]]; then
        RX_APPLIED_IDS=()
        RX_APPLIED_MODULE="$module_id"
    fi
    resources_load "$module_dir" "$module_id" || return $?
    _rx_plan_order || return $?
    ledger_load || return 5
    _rx_check_module_ledger "$module_id" || return 3
    for i in "${RX_ORDER[@]}"; do
        row="${RES_ROWS[$i]}"
        if _rx_apply_one "$row" "$phase" "$module_id"; then
            continue
        else
            rc=$?
            printf '[失败] 阶段 %s 应用资源失败（rc=%s），开始逆序回滚本轮已创建资源\n' "$phase" "$rc" >&2
            if _rx_rollback_applied "$module_id"; then
                return "$rc"
            fi
            printf '[告警] 逆序回滚未完成；账本/事务现场保留供人工核验\n' >&2
            return 3
        fi
    done
    return 0
}

rx_rollback() { # <module_id>：Compose/selfcheck 阶段失败时，由调用方回滚本进程 rx_apply 创建的资源。
    local module_id="${1:-}"
    [[ -n "$module_id" ]] || { printf '[失败] rx_rollback 缺少 module_id\n' >&2; return 1; }
    if [[ "${P1_DRY_RUN:-0}" == 1 ]]; then printf '[计划] dry-run：跳过资源回滚，不写账本/不调用 Adapter\n'; return 0; fi
    _ledger_require_lock || { printf '[失败] rx_rollback 要求调用方先持有 ledger_lock\n' >&2; return 5; }
    [[ -z "$RX_APPLIED_MODULE" || "$RX_APPLIED_MODULE" == "$module_id" ]] || {
        printf '[失败] rx_rollback 模块与本轮应用记录不一致：%s != %s\n' "$module_id" "$RX_APPLIED_MODULE" >&2
        return 4
    }
    _rx_rollback_applied "$module_id"
}

_rx_teardown_preflight() { # <module_id>：全表只读闸门，任何一项失败则零删除。
    local module_id="$1" row_i ledger_i res_id type name extra action delete after ident session rc foreign children
    ledger_load || return 5
    _rx_check_module_ledger "$module_id" || return 4
    for ((row_i = 0; row_i < RES_COUNT; row_i++)); do
        IFS='|' read -r res_id type name extra action delete after <<< "${RES_ROWS[$row_i]}"
        if ! ledger_i="$(_ledger_find_res "$res_id")"; then
            case "$type:$delete" in
                docker-image:keep|dir:manual)
                    printf '[保留] 无账本行的 keep/manual 声明不接管：%s\n' "$res_id"
                    continue
                    ;;
                dir:exact|file:exact)
                    if [[ -e "$name" || -L "$name" ]]; then
                        printf '[失败] 目标存在但账本无记录，按他方资源拒绝卸载：%s\n' "$name" >&2
                        return 4
                    fi
                    continue
                    ;;
                docker-network:exact)
                    rc=0; docker_res_exists network "$name" || rc=$?
                    (( rc == 1 )) && continue
                    printf '[失败] 网络无账本记录且不能确认 ABSENT（rc=%s），零删除：%s\n' "$rc" "$name" >&2
                    return 4
                    ;;
                *)
                    printf '[失败] 声明资源无账本行，零删除：%s\n' "$res_id" >&2
                    return 4
                    ;;
            esac
        fi
        [[ "${_L_OWNER[$ledger_i]}" == "$module_id" && "${_L_TYPE[$ledger_i]}" == "$type" \
            && "${_L_NAME[$ledger_i]}" == "$name" && "${_L_DELETE[$ledger_i]}" == "$delete" \
            && "${_L_STATE[$ledger_i]}" == "ACTIVE" ]] || {
            printf '[失败] 资源账本状态/OWNER/TYPE/NAME/DELETE 不匹配，零删除：%s\n' "$res_id" >&2
            return 4
        }
        delete="${_L_DELETE[$ledger_i]}"
        if [[ "$delete" == keep || "$delete" == manual ]]; then
            printf '[保留] DELETE=%s，卸载不删除：%s\n' "$delete" "$res_id"
            continue
        fi
        foreign="$(ledger_foreign_refs "$res_id" "$module_id" 2>/dev/null)"
        if [[ -n "$foreign" ]]; then
            printf '[失败] 资源仍被其他模块引用，零删除：%s；引用=%s\n' "$res_id" "${foreign//$'\n'/,}" >&2
            return 4
        fi
        case "$type" in
            dir)
                ident="${_L_IDENT[$ledger_i]}"
                [[ "$(_rx_dir_identity "$name" 2>/dev/null)" == "$ident" ]] || {
                    printf '[失败] 目录身份变化或无法读取，零删除：%s\n' "$name" >&2
                    return 4
                }
                children="$(find "$name" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" || return 4
                [[ -z "$children" ]] || {
                    printf '[失败] 目录非空，卸载前置检查拒绝整批删除：%s\n' "$name" >&2
                    return 4
                }
                ;;
            docker-network)
                ident="${_L_IDENT[$ledger_i]}"; session="${_L_SESSION[$ledger_i]}"
                rc=0; ledger_probe_resource "$type" "$name" "$ident" "$session" >/dev/null || rc=$?
                (( rc == 0 )) || {
                    printf '[失败] 网络归属探测非 MATCH（rc=%s），零删除：%s\n' "$rc" "$name" >&2
                    return 4
                }
                ;;
            file)
                printf '[说明] 文件由 stack_files_remove 按指纹单独处理：%s\n' "$res_id"
                ;;
            *)
                printf '[失败] C 批不支持该资源类型的自动卸载：%s (%s)\n' "$res_id" "$type" >&2
                return 5
                ;;
        esac
    done
    return 0
}
_rx_teardown_one() { # <row> <module_id>：单资源 DELETING→删除→后探测→专用清账。
    local row="$1" module_id="$2"
    local res_id type name extra action delete after i owner refs ident session txn_id rc=0
    IFS='|' read -r res_id type name extra action delete after <<< "$row"
    case "$type:$delete" in
        docker-image:keep|dir:manual|file:*) return 0 ;;
        dir:exact|docker-network:exact) : ;;
        *) return 5 ;;
    esac
    ledger_load || return 5
    i="$(_ledger_find_res "$res_id")" || return 0
    owner="${_L_OWNER[$i]}"; refs="${_L_REFS[$i]}"
    ident="${_L_IDENT[$i]}"; session="${_L_SESSION[$i]}"
    [[ "$owner" == "$module_id" && "${_L_TYPE[$i]}" == "$type" \
        && "${_L_NAME[$i]}" == "$name" && "${_L_DELETE[$i]}" == "$delete" \
        && "${_L_STATE[$i]}" == "ACTIVE" ]] || return 4
    txn_id="$(ledger_txn_begin uninstall "$res_id")" || return 5
    if ! ledger_put "$res_id" "$type" "$name" "$owner" "$refs" DELETING "$delete" "$ident" "$session" "$txn_id"; then
        printf '[失败] 写入 DELETING 失败；资源未删除：%s\n' "$res_id" >&2
        return 5
    fi
    case "$type" in
        dir)
            [[ "$(_rx_dir_identity "$name" 2>/dev/null)" == "$ident" ]] || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; return 4; }
            rmdir -- "$name" || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 目录非空或删除失败，保留 ERROR：%s\n' "$name" >&2; return 3; }
            [[ ! -e "$name" && ! -L "$name" ]] || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; return 3; }
            ;;
        docker-network)
            docker_res_remove_network "$name" "$ident" "$session" || rc=$?
            docker_res_exists network "$name"; rc=$?
            (( rc == 1 )) || { ledger_set_state "$res_id" ERROR >/dev/null 2>&1 || true; printf '[失败] 网络删除后探测未确认 ABSENT（rc=%s），保留现场：%s\n' "$rc" "$name" >&2; return 3; }
            ;;
    esac
    if ! ledger_drop_deleted "$res_id" "$type" "$name" "$ident" "$session"; then
        printf '[失败] 资源已确认删除，但账本专用出口失败；保留 DELETING：%s\n' "$res_id" >&2
        return 3
    fi
    ledger_txn_end "$txn_id" done || { printf '[失败] 删除事务收尾失败：%s\n' "$res_id" >&2; return 3; }
    if declare -F manifest_remove >/dev/null 2>&1; then
        if ! ( manifest_remove "$type|$name|$extra" ); then
            audit_log manifest-pending "remove:$res_id" 1
            printf '[告警] 资源已删除，manifest 记录待人工清理：%s\n' "$res_id" >&2
            return 1
        fi
    fi
    printf '[完成] 已删除并清理账本/manifest：%s\n' "$res_id"
    return 0
}

rx_teardown() { # <module_dir> <module_id>：全表闸门通过后按逆 AFTER 拓扑卸载 exact 资源。
    local module_dir="${1:-}" module_id="${2:-}" n i row rc=0
    [[ -n "$module_dir" && -n "$module_id" ]] || { printf '[失败] rx_teardown 缺少 module_dir/module_id\n' >&2; return 1; }
    if [[ "${P1_DRY_RUN:-0}" == 1 ]]; then
        printf '[计划] dry-run：不取账本锁、不删除资源、不写账本/manifest\n'
        rx_plan "$module_dir" "$module_id"
        return $?
    fi
    _ledger_require_lock || { printf '[失败] rx_teardown 要求调用方先持有 ledger_lock\n' >&2; return 5; }
    resources_load "$module_dir" "$module_id" || return $?
    _rx_plan_order || return $?
    _rx_teardown_preflight "$module_id" || return $?
    for ((n = ${#RX_ORDER[@]} - 1; n >= 0; n--)); do
        i="${RX_ORDER[$n]}"; row="${RES_ROWS[$i]}"
        if _rx_teardown_one "$row" "$module_id"; then
            continue
        else
            rc=$?
            printf '[失败] 卸载资源失败（rc=%s）；停止后续删除并保留现场\n' "$rc" >&2
            return "$rc"
        fi
    done
    return 0
}

rx_status() { # <module_dir> <module_id>：只读比较声明/账本/实际资源。
    local module_dir="${1:-}" module_id="${2:-}" i row res_id type name extra action delete after idx ident session actual rc=0 probe_rc
    [[ -n "$module_dir" && -n "$module_id" ]] || { printf '[失败] rx_status 缺少 module_dir/module_id\n' >&2; return 1; }
    resources_load "$module_dir" "$module_id" || return $?
    _rx_plan_order || return $?
    ledger_load || return 5
    for i in "${RX_ORDER[@]}"; do
        row="${RES_ROWS[$i]}"
        IFS='|' read -r res_id type name extra action delete after <<< "$row"
        if ! idx="$(_ledger_find_res "$res_id")"; then
            printf '[状态] id=%s state=MISSING（账本无记录）\n' "$res_id"
            rc=1
            continue
        fi
        ident="${_L_IDENT[$idx]}"; session="${_L_SESSION[$idx]}"
        if [[ "${_L_OWNER[$idx]}" != "$module_id" || "${_L_TYPE[$idx]}" != "$type" \
            || "${_L_NAME[$idx]}" != "$name" || "${_L_DELETE[$idx]}" != "$delete" \
            || "${_L_STATE[$idx]}" != ACTIVE ]]; then
            printf '[状态] id=%s state=%s owner=%s（声明/账本不一致或非 ACTIVE）\n' "$res_id" "${_L_STATE[$idx]}" "${_L_OWNER[$idx]}"
            rc=1
            continue
        fi
        case "$type" in
            dir) actual="$(_rx_dir_identity "$name" 2>/dev/null)"; [[ "$actual" == "$ident" ]] && probe_rc=0 || probe_rc=1 ;;
            docker-network) ledger_probe_resource "$type" "$name" "$ident" "$session" >/dev/null; probe_rc=$? ;;
            docker-image) actual="$(docker_res_identity image "$name" 2>/dev/null)"; [[ "$actual" == "$ident" ]] && probe_rc=0 || probe_rc=1 ;;
            file) probe_rc=2 ;;
            *) probe_rc=2 ;;
        esac
        case "$probe_rc" in
            0) printf '[状态] id=%s state=ACTIVE actual=MATCH\n' "$res_id" ;;
            1) printf '[状态] id=%s state=ACTIVE actual=FOREIGN_OR_MISSING\n' "$res_id"; rc=1 ;;
            *) printf '[状态] id=%s state=ACTIVE actual=UNREACHABLE_OR_DEFERRED\n' "$res_id"; rc=1 ;;
        esac
    done
    return "$rc"
}

rx_manifest_sync() { # <module_dir> <module_id>：同步 ACTIVE 声明；失败只记 manifest-pending，不回滚资源。
    local module_dir="${1:-}" module_id="${2:-}" row_i res_id type name extra action delete after ledger_i rc=0
    [[ -n "$module_dir" && -n "$module_id" ]] || { printf '[失败] rx_manifest_sync 缺少 module_dir/module_id\n' >&2; return 1; }
    if [[ "${P1_DRY_RUN:-0}" == 1 ]]; then printf '[计划] dry-run：不写 manifest，不修改资源/账本\n'; return 0; fi
    _ledger_require_lock || { printf '[失败] rx_manifest_sync 要求调用方先持有 ledger_lock\n' >&2; return 5; }
    declare -F manifest_add >/dev/null 2>&1 || { printf '[失败] manifest_add 未加载；请先 source lib/manifest.sh\n' >&2; return 5; }
    resources_load "$module_dir" "$module_id" || return $?
    ledger_load || return 5
    _rx_check_module_ledger "$module_id" || return 3
    for ((row_i = 0; row_i < RES_COUNT; row_i++)); do
        IFS='|' read -r res_id type name extra action delete after <<< "${RES_ROWS[$row_i]}"
        ledger_i="$(_ledger_find_res "$res_id")" || continue
        [[ "${_L_OWNER[$ledger_i]}" == "$module_id" && "${_L_TYPE[$ledger_i]}" == "$type" \
            && "${_L_NAME[$ledger_i]}" == "$name" && "${_L_DELETE[$ledger_i]}" == "$delete" \
            && "${_L_STATE[$ledger_i]}" == ACTIVE ]] || {
            audit_log manifest-pending "ledger-mismatch:$res_id" 1
            printf '[失败] manifest 同步发现声明与账本不一致：%s\n' "$res_id" >&2
            rc=1
            continue
        }
        case "$type" in dir|file|docker-network|docker-image) : ;; *) continue ;; esac
        if ! ( manifest_add "$type" "$name" "$extra" ); then
            audit_log manifest-pending "add:$res_id" 1
            printf '[失败] manifest 登记失败；资源保持 ACTIVE，不回滚：%s\n' "$res_id" >&2
            rc=1
        else
            printf '[完成] manifest 已同步：%s (%s)\n' "$res_id" "$type"
        fi
    done
    return "$rc"
}

rx_apply_commit() { # <module_id>：完整 install/selfcheck 成功后，关闭本进程回滚跟踪。
    local module_id="${1:-}"
    [[ -n "$module_id" && "$RX_APPLIED_MODULE" == "$module_id" ]] || {
        printf '[失败] rx_apply_commit 模块与本轮记录不匹配：%s\n' "$module_id" >&2
        return 4
    }
    RX_APPLIED_IDS=()
    RX_APPLIED_MODULE=""
    printf '[完成] 已提交本轮资源应用记录：%s\n' "$module_id"
    return 0
}

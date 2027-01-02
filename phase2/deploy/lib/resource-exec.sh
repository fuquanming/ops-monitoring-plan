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

_rx_rollback_applied() { # 逆序回滚本进程本轮新建的 exact 资源；keep/manual 只保留。
    local n res_id i type name owner refs delete ident session txn_id rc=0 absent_rc=0 remove_rc=0
    for ((n = ${#RX_APPLIED_IDS[@]} - 1; n >= 0; n--)); do
        res_id="${RX_APPLIED_IDS[$n]}"
        ledger_load || { rc=1; continue; }
        i="$(_ledger_find_res "$res_id")" || { rc=1; continue; }
        type="${_L_TYPE[$i]}"; name="${_L_NAME[$i]}"; owner="${_L_OWNER[$i]}"
        refs="${_L_REFS[$i]}"; delete="${_L_DELETE[$i]}"
        ident="${_L_IDENT[$i]}"; session="${_L_SESSION[$i]}"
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
    if (( rc == 0 )); then RX_APPLIED_IDS=(); fi
    return "$rc"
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
    resources_load "$module_dir" "$module_id" || return $?
    _rx_plan_order || return $?
    ledger_load || return 5
    for i in "${RX_ORDER[@]}"; do
        row="${RES_ROWS[$i]}"
        if _rx_apply_one "$row" "$phase" "$module_id"; then
            continue
        else
            rc=$?
            printf '[失败] 阶段 %s 应用资源失败（rc=%s），开始逆序回滚本轮已创建资源\n' "$phase" "$rc" >&2
            if _rx_rollback_applied; then
                return "$rc"
            fi
            printf '[告警] 逆序回滚未完成；账本/事务现场保留供人工核验\n' >&2
            return 3
        fi
    done
    return 0
}

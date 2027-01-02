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
    local progress remaining=0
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
    local module_dir="${1:-}" module_id="${2:-}" rc=0 i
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

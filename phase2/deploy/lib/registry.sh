# shellcheck shell=bash
# =============================================================================
# 模块注册表解析器（M2-2）：`deploy/registry/modules.conf` 的唯一解析实现
#
# 用途：把「有哪些模块、命令怎么路由、能不能装/校验/卸载」集中到一张表里，
#       供 platform-ctl.sh 分发、Manifest 白名单、M2-6 平台卸载器三方共用。
# 使用：由入口脚本 source；本文件只有常量、顶层初始化与函数，无顶层 exit，
#       不修改调用方的 set 选项，不写任何文件（只读）。
# 表格式：MODULE_ID|MODULE_DIR|CLI_CMD|CLI_SUB|MODULE_CONF|ACTIONS|STATE
# 返回码：registry_load / registry_ensure_loaded / registry_units 的加载失败码
#           60=注册表缺失  61=不可读  62=行语法错  63=重复  64=字段值非法  65=形状冲突
#         registry_resolve：70=未知命令 71=动作不支持 72=缺少组件 73=未登记组件
#                           74=组件不支持该动作 75=预留(reserved) 76=单元配置无效
#         pkg_resolve_rel / module_conf_get 的失败码见各自注释
# 依赖：bash（含 declare -A）、realpath（-m / -e）、awk；不调用其他语言运行时
# 域（M3-1）：命令面固定五个域——exporter/monitor/gateway/config/ops。
#   域名与该域允许的动作只在 _reg_domains / _reg_domain_actions 定义；
#   platform-ctl.sh 的 usage、域帮助、域 list 校验与测试断言都从这里取值。
#   route_exec 的 case 分支是 bash 字面量（case 无法由数组生成），
#   两处一致性由测试 R-38 锁定，属「受控重复」而非第二份注册表。
# =============================================================================

# 顶层初始化：全部给默认值，避免调用方开 `set -u` 时报「未绑定变量」
REG_LOADED=0
REG_FILE=""
REG_ROWS=()            # 每元素一条记录原文（7 字段，| 分隔）
REG_ROWNO=()           # 与 REG_ROWS 同下标：该记录在文件中的行号
REG_ROW_INVALID=()     # 与 REG_ROWS 同下标：非空表示「单元配置无效」的原因
REG_COMPONENT_SHAPE_CMDS=" exporter monitor gateway "   # 受组件级形状约束的命令（list 只在无组件行）
REG_DOMAIN_SHAPE_CMDS=" config ops "                    # 域级命令：CLI_SUB 必须为 -

# 本文件所在目录 = <deploy>/lib，上两级即 <deploy> 根
_REG_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
_REG_DEPLOY_ROOT="$(cd "$_REG_LIB_DIR/.." && pwd -P)"

# pkg_deploy_root：打印 deploy/ 根（不带结尾斜杠）
#   为什么不用 $P1_PKG_DIR/deploy：测试副本目录名是 deploy-copy，
#   此时 $P1_PKG_DIR/deploy 不存在，注册表会被误判为「缺失」。
pkg_deploy_root() {
    if [[ -n "${P1_PACKAGE_DIR:-}" ]]; then
        printf '%s/deploy\n' "${P1_PACKAGE_DIR%/}"
    else
        printf '%s\n' "$_REG_DEPLOY_ROOT"
    fi
}

registry_default_path() {
    printf '%s/registry/modules.conf\n' "$(pkg_deploy_root)"
}

# 注册表失败文案统一从 stderr 输出，不带 [失败] 前缀（前缀由调用方拼装）
_reg_fail() {
    local code="$1"
    shift
    printf '%s\n' "$*" >&2
    return "$code"
}

# 把一行原文拆成 7 个字段，结果放在全局数组 _REG_F 中（0..6）
#   为什么用全局数组：调用点都在同一进程、无嵌套，省掉逐字段子 shell
_REG_F=()
_reg_split_row() {
    _REG_F=()
    IFS='|' read -r -a _REG_F <<< "$1"
}

# 字段值的语法检查（pkg_resolve_rel 的规则 1、2）
_reg_rel_syntax_ok() {
    local rel="${1:-}"
    [[ -n "$rel" ]] || return 1
    [[ "$rel" != /* ]] || return 1
    [[ "$rel" != *\\* ]] || return 1
    [[ "$rel" != *..* ]] || return 1
    [[ "$rel" != *//* ]] || return 1
    [[ "$rel" != */./* ]] || return 1
    [[ "$rel" != *./ ]] || return 1
    [[ "$rel" != *. ]] || return 1
    [[ "$rel" != *[[:cntrl:]]* ]] || return 1
    case "$rel" in
        *%*|*\**|*\?*|*\[*|*\|*) return 1 ;;
    esac
    return 0
}

# pkg_resolve_rel <相对路径>
#   0 + stdout=规范化后的绝对路径；1 = 语法非法 / 越界 / 解析失败
#   规则 3 用 case 前缀匹配而不是字符串比较：`$root-evil` 不能被当成 `$root` 的子路径。
pkg_resolve_rel() {
    local rel="${1:-}" root resolved actual
    if ! _reg_rel_syntax_ok "$rel"; then
        return 1
    fi
    root="$(pkg_deploy_root)"
    if ! resolved="$(realpath -m "$root/$rel" 2>/dev/null)"; then
        return 1
    fi
    [[ -n "$resolved" ]] || return 1
    case "$resolved" in
        "$root"/*) ;;
        *) return 1 ;;
    esac
    if [[ -e "$resolved" ]]; then
        if ! actual="$(realpath -e "$root/$rel" 2>/dev/null)"; then
            return 1
        fi
        [[ "$actual" == "$resolved" ]] || return 1
    fi
    printf '%s\n' "$resolved"
    return 0
}

# 字段名 -> 下标（0 基），仅用于错误文案
_reg_field_name() {
    case "$1" in
        1) printf 'MODULE_ID' ;;
        2) printf 'MODULE_DIR' ;;
        3) printf 'CLI_CMD' ;;
        4) printf 'CLI_SUB' ;;
        5) printf 'MODULE_CONF' ;;
        6) printf 'ACTIONS' ;;
        7) printf 'STATE' ;;
        *) printf '字段%s' "$1" ;;
    esac
}

# ---------------------------------------------------------------------------
# 域与动作（M3-1 的唯一代码来源）
#   域名只在这里出现一次；动作分三层：
#     1. _reg_platform_actions：平台知道的全部动词（拼写白名单）
#     2. _reg_domain_actions <cmd>：该域允许的动词（未知域返回 1）
#     3. _reg_action_allowed <cmd> <act>：两者交集判定
#   注册表 ACTIONS 必须落在 2 里；不在 2 里但拼写合法的动词一律 64 拒绝。
# ---------------------------------------------------------------------------

# 五个域（空格分隔，按 usage 展示顺序）
_reg_domains() {
    printf 'exporter monitor gateway config ops\n'
}

# 平台动作全集（只用于拼写校验；不是任何域的允许集）
_reg_platform_actions() {
    printf 'list install verify uninstall status render plan apply backup restore\n'
}

# 某域允许的动作集；未知域返回 1
_reg_domain_actions() {
    case "${1:-}" in
        exporter) printf 'list install verify uninstall\n' ;;
        monitor)  printf 'list install verify uninstall status\n' ;;
        gateway)  printf 'list install verify uninstall\n' ;;
        config)   printf 'render plan apply\n' ;;
        ops)      printf 'backup restore verify\n' ;;
        *) return 1 ;;
    esac
}

# <cmd> <act>：动作是否被该域允许；未知域或空参数返回 1
_reg_action_allowed() {
    local cmd="${1:-}" act="${2:-}" a acts
    [[ -n "$cmd" && -n "$act" ]] || return 1
    acts="$(_reg_domain_actions "$cmd" 2>/dev/null)" || return 1
    [[ -n "$acts" ]] || return 1
    for a in $acts; do
        [[ "$a" == "$act" ]] && return 0
    done
    return 1
}

# 该命令是否受组件级形状约束（list 只在无组件行，其余动作只在带组件行）
_reg_is_component_shaped() {
    case "$REG_COMPONENT_SHAPE_CMDS" in
        *" ${1:-} "*) return 0 ;;
    esac
    return 1
}

# 该命令是否域级（CLI_SUB 必须为 -）
_reg_is_domain_shaped() {
    case "$REG_DOMAIN_SHAPE_CMDS" in
        *" ${1:-} "*) return 0 ;;
    esac
    return 1
}

# registry_load [path]：填 REG_* 全局，成功置 REG_LOADED=1；重复调用直接返回 0
registry_load() {
    local path="${1:-}" line n=0 i k dir_raw="" raw=""
    local -a ids=() keys=() dirs=() confs=()
    local -A seen_id=() seen_key=() seen_dir=() seen_conf=()

    if [[ "${REG_LOADED:-0}" == "1" ]]; then
        return 0
    fi
    [[ -n "$path" ]] || path="$(registry_default_path)"

    # L0：缺失、非普通文件、符号链接一律视为「没有可用的注册表」
    if [[ ! -f "$path" || -L "$path" ]]; then
        _reg_fail 60 "模块注册表缺失：$path"
        return 60
    fi
    # L1：不可读 / 路径无法规范化
    if [[ ! -r "$path" ]]; then
        _reg_fail 61 "模块注册表不可读：$path（权限不足）"
        return 61
    fi
    if ! command -v realpath >/dev/null 2>&1; then
        _reg_fail 61 "模块注册表不可读：$path（realpath 不可用）"
        return 61
    fi
    if ! REG_FILE="$(realpath -m "$path" 2>/dev/null)" || [[ -z "$REG_FILE" ]]; then
        _reg_fail 61 "模块注册表不可读：$path（路径规范化失败）"
        return 61
    fi

    REG_ROWS=()
    REG_ROWNO=()
    REG_ROW_INVALID=()

    # L2：逐行语法（字段数、空字段、控制字符、空动作 token）
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        [[ -z "$line" ]] && continue
        [[ "$line" == \#* ]] && continue
        if [[ "$line" == *[[:cntrl:]]* ]]; then
            _reg_fail 62 "注册表第 $n 行语法错误：含控制字符（CRLF 或 BOM 不被接受）：$line"
            return 62
        fi
        _reg_split_row "$line"
        if [[ ${#_REG_F[@]} -ne 7 ]]; then
            _reg_fail 62 "注册表第 $n 行语法错误：字段数=${#_REG_F[@]}（应为 7）：$line"
            return 62
        fi
        for k in 1 2 3 4 5 6 7; do
            if [[ -z "${_REG_F[$((k - 1))]}" ]]; then
                _reg_fail 62 "注册表第 $n 行语法错误：$(_reg_field_name "$k") 为空：$line"
                return 62
            fi
        done
        if [[ ",${_REG_F[5]}," == *",,"* ]]; then
            _reg_fail 62 "注册表第 $n 行语法错误：ACTIONS 含空项：$line"
            return 62
        fi
        REG_ROWS+=("$line")
        REG_ROWNO+=("$n")
        REG_ROW_INVALID+=("")
    done < "$path"

    # L3：重复键（MODULE_ID / CLI_CMD+CLI_SUB / MODULE_DIR / 非 - 的 MODULE_CONF）
    for i in "${!REG_ROWS[@]}"; do
        _reg_split_row "${REG_ROWS[$i]}"
        ids[i]="${_REG_F[0]}"
        dirs[i]="${_REG_F[1]}"
        keys[i]="${_REG_F[2]}|${_REG_F[3]}"
        confs[i]="${_REG_F[4]}"
        if [[ -n "${seen_id[${ids[i]}]:-}" ]]; then
            _reg_fail 63 "注册表第 ${REG_ROWNO[$i]} 行与第 ${seen_id[${ids[i]}]} 行重复：MODULE_ID=${ids[i]}"
            return 63
        fi
        seen_id["${ids[i]}"]="${REG_ROWNO[$i]}"
        if [[ -n "${seen_key[${keys[i]}]:-}" ]]; then
            _reg_fail 63 "注册表第 ${REG_ROWNO[$i]} 行与第 ${seen_key[${keys[i]}]} 行重复：CLI_CMD|CLI_SUB=${keys[i]}"
            return 63
        fi
        seen_key["${keys[i]}"]="${REG_ROWNO[$i]}"
        if [[ -n "${seen_dir[${dirs[i]}]:-}" ]]; then
            _reg_fail 63 "注册表第 ${REG_ROWNO[$i]} 行与第 ${seen_dir[${dirs[i]}]} 行重复：MODULE_DIR=${dirs[i]}"
            return 63
        fi
        seen_dir["${dirs[i]}"]="${REG_ROWNO[$i]}"
        if [[ "${confs[i]}" != "-" ]]; then
            if [[ -n "${seen_conf[${confs[i]}]:-}" ]]; then
                _reg_fail 63 "注册表第 ${REG_ROWNO[$i]} 行与第 ${seen_conf[${confs[i]}]} 行重复：MODULE_CONF=${confs[i]}"
                return 63
            fi
            seen_conf["${confs[i]}"]="${REG_ROWNO[$i]}"
        fi
    done

    # L4：字段值合法性（逐行，报告行号最小的一行）
    for i in "${!REG_ROWS[@]}"; do
        _reg_split_row "${REG_ROWS[$i]}"
        if [[ ! "${_REG_F[0]}" =~ ^[a-z][a-z0-9_-]{1,31}$ ]]; then
            _reg_fail 64 "注册表第 ${REG_ROWNO[$i]} 行字段值非法：MODULE_ID=${_REG_F[0]}（须匹配 ^[a-z][a-z0-9_-]{1,31}$）"
            return 64
        fi
        if [[ ! "${_REG_F[2]}" =~ ^[a-z][a-z0-9_-]{1,31}$ ]]; then
            _reg_fail 64 "注册表第 ${REG_ROWNO[$i]} 行字段值非法：CLI_CMD=${_REG_F[2]}（须匹配 ^[a-z][a-z0-9_-]{1,31}$）"
            return 64
        fi
        if [[ "${_REG_F[3]}" != "-" && ! "${_REG_F[3]}" =~ ^[a-z][a-z0-9_-]{1,31}$ ]]; then
            _reg_fail 64 "注册表第 ${REG_ROWNO[$i]} 行字段值非法：CLI_SUB=${_REG_F[3]}（须为 - 或匹配 ^[a-z][a-z0-9_-]{1,31}$）"
            return 64
        fi
        case "${_REG_F[6]}" in
            enabled|reserved) ;;
            *)
                _reg_fail 64 "注册表第 ${REG_ROWNO[$i]} 行字段值非法：STATE=${_REG_F[6]}（只接受 enabled/reserved）"
                return 64
                ;;
        esac
        if ! _reg_actions_ok "${_REG_F[2]}" "${_REG_F[5]}"; then
            _reg_fail 64 "注册表第 ${REG_ROWNO[$i]} 行字段值非法：ACTIONS=${_REG_F[5]}（${_REG_F[2]} 域允许：$(_reg_domain_actions "${_REG_F[2]}" 2>/dev/null || _reg_platform_actions)）"
            return 64
        fi
        if [[ "${_REG_F[3]}" != "-" && "${_REG_F[4]}" == "-" ]]; then
            _reg_fail 64 "注册表第 ${REG_ROWNO[$i]} 行字段值非法：MODULE_CONF=-（带组件的行必须声明 module.conf）"
            return 64
        fi
        if [[ "${_REG_F[3]}" != "-" && "${_REG_F[0]}" != "${_REG_F[3]}" ]]; then
            _reg_fail 64 "注册表第 ${REG_ROWNO[$i]} 行字段值非法：MODULE_ID=${_REG_F[0]}（带组件行的 MODULE_ID 必须等于 CLI_SUB=${_REG_F[3]}）"
            return 64
        fi
        if [[ "${_REG_F[4]}" != "-" ]]; then
            if [[ "${_REG_F[4]}" != "${_REG_F[1]}/module.conf" ]]; then
                _reg_fail 64 "注册表第 ${REG_ROWNO[$i]} 行字段值非法：MODULE_CONF=${_REG_F[4]}（必须等于 <MODULE_DIR>/module.conf）"
                return 64
            fi
            if ! _reg_rel_syntax_ok "${_REG_F[4]}"; then
                _reg_fail 64 "注册表第 ${REG_ROWNO[$i]} 行字段值非法：MODULE_CONF=${_REG_F[4]}（相对路径、不得含 .. // 控制字符或通配符）"
                return 64
            fi
        fi
        if ! pkg_resolve_rel "${_REG_F[1]}" >/dev/null; then
            _reg_fail 64 "注册表第 ${REG_ROWNO[$i]} 行字段值非法：MODULE_DIR=${_REG_F[1]}（相对路径、规范化后必须仍在 deploy/ 根内）"
            return 64
        fi
        if [[ "${_REG_F[6]}" == "enabled" ]]; then
            dir_raw="$(pkg_deploy_root)/${_REG_F[1]}"
            if [[ ! -d "$dir_raw" || -L "$dir_raw" ]]; then
                _reg_fail 64 "注册表第 ${REG_ROWNO[$i]} 行字段值非法：MODULE_DIR=${_REG_F[1]}（enabled 行的模块目录必须是已存在的实体目录）"
                return 64
            fi
        fi
    done

    # L4 尾部：单元配置有效性（不整表拒绝，只把该行标为无效）
    for i in "${!REG_ROWS[@]}"; do
        _reg_split_row "${REG_ROWS[$i]}"
        [[ "${_REG_F[6]}" == "enabled" ]] || continue
        [[ "${_REG_F[4]}" != "-" ]] || continue
        raw="$(pkg_deploy_root)/${_REG_F[4]}"
        if [[ ! -f "$raw" || -L "$raw" || ! -r "$raw" ]]; then
            REG_ROW_INVALID[i]="module.conf 缺失、不可读、为符号链接或不是普通文件"
        fi
    done

    # L5：形状冲突（失败码由子函数直接返回，交由调用方透传）
    _reg_check_shapes || return $?

    REG_LOADED=1
    return 0
}

# ACTIONS 字段：<cmd> <actions>；逗号分隔，拼写属平台词表、属该域允许集、不重复、无空项
#   未知命令（不在五域内）只做拼写与去重校验，不拦域外动词——保持 M2-2 的既有行为，
#   命令集本身的偏差由 R-23/R-38 在命令层拦截。
_reg_actions_ok() {
    local cmd="${1:-}" actions="${2:-}" item dom
    local -a tokens=()
    local -A seen=()
    dom="$(_reg_domain_actions "$cmd" 2>/dev/null || true)"
    IFS=',' read -r -a tokens <<< "$actions"
    for item in "${tokens[@]}"; do
        case " $(_reg_platform_actions) " in
            *" $item "*) ;;
            *) return 1 ;;
        esac
        if [[ -n "$dom" ]] && ! _reg_action_allowed "$cmd" "$item"; then
            return 1
        fi
        [[ -n "${seen[$item]:-}" ]] && return 1
        seen["$item"]=1
    done
    return 0
}

# 形状校验（三件）：
#   1. 同一命令同一动作不得同时出现在无组件行与带组件行；
#   2. 组件级命令（exporter/monitor/gateway）：list 只能在无组件行，其余动作只能在带组件行；
#   3. 域级命令（config/ops）：CLI_SUB 必须为 -。
_reg_check_shapes() {
    local i cmd sub actions act
    local -a _REG_ACTS=()
    local -A no_sub=() with_sub=()
    for i in "${!REG_ROWS[@]}"; do
        _reg_split_row "${REG_ROWS[$i]}"
        cmd="${_REG_F[2]}"
        sub="${_REG_F[3]}"
        actions="${_REG_F[5]}"
        if [[ "$sub" == "-" ]]; then
            IFS=',' read -r -a _REG_ACTS <<< "$actions"
            for act in "${_REG_ACTS[@]}"; do
                no_sub["$cmd|$act"]="${REG_ROWNO[$i]}"
            done
        else
            IFS=',' read -r -a _REG_ACTS <<< "$actions"
            for act in "${_REG_ACTS[@]}"; do
                with_sub["$cmd|$act"]="${REG_ROWNO[$i]}"
            done
        fi
    done
    for i in "${!REG_ROWS[@]}"; do
        _reg_split_row "${REG_ROWS[$i]}"
        cmd="${_REG_F[2]}"
        sub="${_REG_F[3]}"
        actions="${_REG_F[5]}"
        IFS=',' read -r -a _REG_ACTS <<< "$actions"
        for act in "${_REG_ACTS[@]}"; do
            if [[ -n "${no_sub["$cmd|$act"]:-}" && -n "${with_sub["$cmd|$act"]:-}" ]]; then
                _reg_fail 65 "注册表第 ${REG_ROWNO[$i]} 行形状冲突：动作 $act 同时出现在 $cmd 的无组件行与带组件行"
                return 65
            fi
            if _reg_is_domain_shaped "$cmd" && [[ "$sub" != "-" ]]; then
                _reg_fail 65 "注册表第 ${REG_ROWNO[$i]} 行形状冲突：$cmd 是域级命令，CLI_SUB 必须为 -"
                return 65
            fi
            if _reg_is_component_shaped "$cmd"; then
                if [[ "$sub" != "-" && "$act" == "list" ]]; then
                    _reg_fail 65 "注册表第 ${REG_ROWNO[$i]} 行形状冲突：list 只能登记在 $cmd 的无组件行"
                    return 65
                fi
                if [[ "$sub" == "-" && "$act" != "list" ]]; then
                    _reg_fail 65 "注册表第 ${REG_ROWNO[$i]} 行形状冲突：$act 只能登记在 $cmd 的带组件行"
                    return 65
                fi
            fi
        done
    done
    return 0
}

# registry_ensure_loaded：同进程内只读一次注册表
registry_ensure_loaded() {
    if [[ "${REG_LOADED:-0}" == "1" ]]; then
        return 0
    fi
    registry_load
}

# registry_list_subs <cmd>：stdout 为 "redis, another"（文件顺序，排除无组件行）
registry_list_subs() {
    local cmd="${1:-}" i out="" rc=0
    if registry_ensure_loaded; then rc=0; else rc=$?; fi
    [[ "$rc" -eq 0 ]] || return "$rc"
    for i in "${!REG_ROWS[@]}"; do
        _reg_split_row "${REG_ROWS[$i]}"
        [[ "${_REG_F[2]}" == "$cmd" ]] || continue
        [[ "${_REG_F[3]}" != "-" ]] || continue
        if [[ -z "$out" ]]; then out="${_REG_F[3]}"; else out="$out, ${_REG_F[3]}"; fi
    done
    if [[ -z "$out" ]]; then
        _reg_fail 70 "未知命令：$cmd"
        return 70
    fi
    printf '%s\n' "$out"
    return 0
}

# registry_modules_for <action>：stdout 为 MODULE_ID<TAB>MODULE_DIR（文件顺序）
#   三条件过滤：STATE=enabled 且 CLI_SUB != "-"（排除域级行）且 ACTIONS 含该动作。
#   签名与输出形态保持 M2-2 冻结契约（只接受一个动作参数、只输出两列）；
#   完整注册信息（含 reserved、含域级）请用 registry_units，本函数不加"全量"开关。
registry_modules_for() {
    local action="${1:-}" i rc=0
    if [[ $# -ne 1 || -z "$action" ]]; then
        _reg_fail 2 "registry_modules_for 只接受一个动作参数"
        return 2
    fi
    if registry_ensure_loaded; then rc=0; else rc=$?; fi
    [[ "$rc" -eq 0 ]] || return "$rc"
    for i in "${!REG_ROWS[@]}"; do
        _reg_split_row "${REG_ROWS[$i]}"
        [[ "${_REG_F[6]}" == "enabled" ]] || continue
        [[ "${_REG_F[3]}" != "-" ]] || continue
        case ",${_REG_F[5]}," in
            *",$action,"*) printf '%s\t%s\n' "${_REG_F[0]}" "${_REG_F[1]}" ;;
        esac
    done
    return 0
}

# registry_units [--cmd C] [--action A]：stdout 为 7 字段（TAB 分隔，MODULE_CONF 原样输出）
registry_units() {
    local want_cmd="" want_action="" i rc=0
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --cmd) [[ $# -ge 2 ]] || { _reg_fail 2 "--cmd 缺少取值"; return 2; }; want_cmd="$2"; shift 2 ;;
            --action) [[ $# -ge 2 ]] || { _reg_fail 2 "--action 缺少取值"; return 2; }; want_action="$2"; shift 2 ;;
            *) _reg_fail 2 "registry_units 不支持的参数：$1"; return 2 ;;
        esac
    done
    if registry_ensure_loaded; then rc=0; else rc=$?; fi
    [[ "$rc" -eq 0 ]] || return "$rc"
    for i in "${!REG_ROWS[@]}"; do
        _reg_split_row "${REG_ROWS[$i]}"
        if [[ -n "$want_cmd" && "${_REG_F[2]}" != "$want_cmd" ]]; then continue; fi
        if [[ -n "$want_action" ]]; then
            case ",${_REG_F[5]}," in
                *",$want_action,"*) ;;
                *) continue ;;
            esac
        fi
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
            "${_REG_F[0]}" "${_REG_F[1]}" "${_REG_F[2]}" "${_REG_F[3]}" \
            "${_REG_F[4]}" "${_REG_F[5]}" "${_REG_F[6]}"
    done
    return 0
}

# registry_resolve <cmd> <act> [comp]
#   成功：stdout 为 "<MODULE_ID>\t<MODULE_DIR>\t<MODULE_CONF>"；act 为空时输出空行并返回 0
#   拒绝：stderr 为不含前缀的原因，返回码见文件头
registry_resolve() {
    local cmd="${1:-}" act="${2:-}" comp="${3:-}" rc=0 i found=0
    local no_sub_row="" with_sub_row="" comp_registered=0 hint=""
    local -a cand=() hits=() subs=()
    if registry_ensure_loaded; then rc=0; else rc=$?; fi
    [[ "$rc" -eq 0 ]] || return "$rc"

    for i in "${!REG_ROWS[@]}"; do
        _reg_split_row "${REG_ROWS[$i]}"
        [[ "${_REG_F[2]}" == "$cmd" ]] && cand+=("$i")
    done
    if [[ ${#cand[@]} -eq 0 ]]; then
        _reg_fail 70 "未知命令：$cmd"
        return 70
    fi
    if [[ -z "$act" ]]; then
        printf '\n'
        return 0
    fi

    for i in "${cand[@]}"; do
        _reg_split_row "${REG_ROWS[$i]}"
        case ",${_REG_F[5]}," in
            *",$act,"*) hits+=("$i") ;;
        esac
        if [[ "${_REG_F[3]}" != "-" ]]; then subs+=("${_REG_F[3]}"); fi
    done
    if [[ ${#hits[@]} -eq 0 ]]; then
        _reg_fail 71 "该命令不支持动作：$act（本命令已登记动作：$(_reg_actions_union "${cand[@]}")）"
        return 71
    fi

    # 无组件行优先：无组件行的 CLI_SUB 全为 -，且 L3 已保证至多一个
    for i in "${hits[@]}"; do
        _reg_split_row "${REG_ROWS[$i]}"
        if [[ "${_REG_F[3]}" == "-" ]]; then
            no_sub_row="$i"
            break
        fi
    done
    if [[ -n "$no_sub_row" ]]; then
        found="$no_sub_row"
    else
        if [[ -z "$comp" ]]; then
            _reg_fail 72 "缺少组件；已登记：$(_reg_join "${subs[@]}")"
            return 72
        fi
        for i in "${cand[@]}"; do
            _reg_split_row "${REG_ROWS[$i]}"
            if [[ "${_REG_F[3]}" == "$comp" ]]; then
                comp_registered=1
                case ",${_REG_F[5]}," in
                    *",$act,"*) with_sub_row="$i" ;;
                esac
            fi
        done
        if [[ -z "$with_sub_row" ]]; then
            if [[ "$comp_registered" -eq 1 ]]; then
                _reg_fail 74 "该组件不支持 $act；$comp 已登记动作：$(_reg_actions_of "$comp" "${cand[@]}")"
                return 74
            fi
            case "$comp" in -*) hint="（选项须放在组件名之后）" ;; esac
            _reg_fail 73 "未登记组件 $comp；已登记：$(_reg_join "${subs[@]}")$hint"
            return 73
        fi
        found="$with_sub_row"
    fi

    _reg_split_row "${REG_ROWS[$found]}"
    if [[ -n "${REG_ROW_INVALID[$found]:-}" ]]; then
        _reg_fail 76 "该单元配置无效：${_REG_F[0]}（${REG_ROW_INVALID[$found]}）"
        return 76
    fi
    if [[ "${_REG_F[6]}" == "reserved" ]]; then
        _reg_fail 75 "模块 ${_REG_F[0]} 处于预留状态（reserved）"
        return 75
    fi
    printf '%s\t%s\t%s\n' "${_REG_F[0]}" "${_REG_F[1]}" "${_REG_F[4]}"
    return 0
}

# 逗号拼接（"redis, another"）
_reg_join() {
    local item out=""
    for item in "$@"; do
        if [[ -z "$out" ]]; then out="$item"; else out="$out, $item"; fi
    done
    printf '%s' "$out"
}

# 某命令所有已登记动作的并集（去重、保持首次出现顺序）
_reg_actions_union() {
    local i act out=""
    local -a _REG_ACTS=()
    local -A seen=()
    for i in "$@"; do
        _reg_split_row "${REG_ROWS[$i]}"
        IFS=',' read -r -a _REG_ACTS <<< "${_REG_F[5]}"
        for act in "${_REG_ACTS[@]}"; do
            [[ -n "${seen[$act]:-}" ]] && continue
            seen["$act"]=1
            if [[ -z "$out" ]]; then out="$act"; else out="$out, $act"; fi
        done
    done
    printf '%s' "$out"
}

# 某个组件行已登记的动作（逗号分隔）
_reg_actions_of() {
    local comp="$1" i act out=""
    local -a _REG_ACTS=()
    shift
    for i in "$@"; do
        _reg_split_row "${REG_ROWS[$i]}"
        [[ "${_REG_F[3]}" == "$comp" ]] || continue
        IFS=',' read -r -a _REG_ACTS <<< "${_REG_F[5]}"
        for act in "${_REG_ACTS[@]}"; do
            if [[ -z "$out" ]]; then out="$act"; else out="$out, $act"; fi
        done
    done
    printf '%s' "$out"
}

# module_conf_get <path> <KEY>
#   0 + stdout=值；1 = 文件里没有该键；2 = 文件不可读
#   解析口径与现状 awk -F= '/^KEY=/' 一致：首个匹配行、去掉引号与空格、保留行内 # 之后内容
module_conf_get() {
    local path="${1:-}" key="${2:-}" value=""
    if [[ -z "$path" || -z "$key" ]]; then
        return 2
    fi
    if [[ ! -r "$path" ]]; then
        return 2
    fi
    if ! value="$(awk -F= -v k="$key" 'index($0, k "=") == 1 { gsub(/[" ]/, "", $2); print $2; exit }' "$path" 2>/dev/null)"; then
        return 2
    fi
    if [[ -z "$value" ]]; then
        return 1
    fi
    printf '%s\n' "$value"
    return 0
}

#!/usr/bin/env bash
# =============================================================================
# 监控平台（phase2/）统一入口（platform-ctl.sh）
# 用法：
#   sudo bash deploy/platform-ctl.sh exporter list
#   sudo bash deploy/platform-ctl.sh exporter install redis [--auto|--online|--offline] [--bin <离线二进制>]
#   sudo bash deploy/platform-ctl.sh exporter verify redis
#   sudo bash deploy/platform-ctl.sh exporter uninstall redis
#   bash deploy/platform-ctl.sh --help
# 说明：deploy/ 是唯一复制到目标机的部署文件夹；本入口只做模块分发，不包含具体 Exporter 逻辑。
#
# M2-2 起模块发现改由 deploy/registry/modules.conf 唯一提供：
#   帮助（--help / -h / help / 无参数）不读注册表；其余命令先加载注册表、再用
#   registry_resolve 判定「命令/动作/组件」是否被允许，最后交给 route_exec 分发。
#   注册表损坏时一律 exit 1（fail-closed），不回退到旧的静态 case 分支。
# 退出码：0 = 成功；1 = 注册表或判定失败（内部码 70–76 只出现在文案里）
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

usage() {
    cat <<'EOF'
监控平台（phase2/）统一入口

用法：
  platform-ctl.sh exporter <list|install|verify|uninstall> [组件] [选项]
  platform-ctl.sh monitor <list|install|verify|uninstall|status> [组件] [选项]
  platform-ctl.sh gateway <list|install|verify|uninstall> [组件] [选项]
  platform-ctl.sh config <render|plan|apply>
  platform-ctl.sh ops <backup|restore|verify>
  platform-ctl.sh --help

当前模块：
  exporter    Exporter Framework（当前含 redis、node_exporter 组件）
  monitor     监控中心（未实现，reserved）
  gateway     采集网关（未实现，reserved）
  config      声明配置引擎（未实现，reserved）
  ops         平台级运维（未实现，reserved）

当前组件（exporter）：
  redis
  node_exporter

当前组件（monitor）：
  stack

当前组件（gateway）：
  edge

Exporter 选项：
  --auto（默认）  探测下载源；可达在线安装，不可达提示离线 --bin
  --online        必须在线，失败直接退出
  --offline       不联网，必须同时提供 --bin <离线二进制>
  --offline-dir <目录>  预留接口（第一版未实现，使用 --offline --bin）
  --bin <路径>    离线二进制（默认离线优先，不做外网探测）
  --bin-sha256 <sha256>  可选离线二进制校验
  --root <目录>   安装根（默认 /opt/monitoring；非默认 root 仅用于 fixture/演练，须同时将 P1_SYSTEMD_UNIT_DIR/P1_TMP_DIR 隔离到该根内）
  --dry-run       只预览，不写入
  --yes|-y        非交互：不等待任何输入；Redis 连接参数用环境变量 EXPORTER_REDIS_ADDR（默认 127.0.0.1）、EXPORTER_REDIS_PORT（默认 16379）、EXPORTER_REDIS_PASSWORD（非 dry-run 必填；不落日志/命令行）
EOF
}

# 域帮助：只用代码常量（_reg_domains / _reg_domain_actions），不读注册表。
#   为什么要这么严：注册表损坏时 --help 也必须可用（R-27/R-47），
#   而 registry_units 内部会调 registry_ensure_loaded，用它就等于读表。
#   返回 1 表示 cmd 不是已知域（调用方按「未知命令」继续走注册表判定）。
domain_usage() {
    local cmd="${1:-}" acts
    acts="$(_reg_domain_actions "$cmd" 2>/dev/null)" || return 1
    [[ -n "$acts" ]] || return 1
    printf '用法：\n'
    if _reg_action_allowed "$cmd" list; then
        printf '  platform-ctl.sh %s <%s> [组件] [选项]\n\n' "$cmd" "$(printf '%s' "$acts" | tr ' ' '|')"
        printf '当前域：%s（已登记，业务未实现；当前支持 --help 与 list）\n' "$cmd"
    else
        printf '  platform-ctl.sh %s <%s>\n\n' "$cmd" "$(printf '%s' "$acts" | tr ' ' '|')"
        printf '当前域：%s（已登记，业务未实现；当前仅支持 --help）\n' "$cmd"
    fi
    return 0
}

# 域 list：从注册表输出「组件<TAB>状态」，排除 CLI_SUB=- 的域级行。
#   只有平台允许 list 的域才能进这里（config/ops 会在下面被 71 拦住）。
#   附加参数一律拒绝：exporter list redis 的「忽略组件」是既有契约，仅对 exporter 保留。
domain_list() {
    local cmd="${1:-}" rows="" id mdir c sub conf acts state shown
    shift || true
    if [[ $# -gt 0 ]]; then
        printf '[失败] list 不接受组件参数：%s\n' "$*" >&2
        return 1
    fi
    if ! _reg_domain_actions "$cmd" >/dev/null 2>&1; then
        printf '[失败] 模块解析被拒绝（registry rc=70）：%s\n' "${REG_FILE:-$(registry_default_path)}" >&2
        printf '       查哪里：未知命令 %s（已知域：%s）\n' "$cmd" "$(_reg_domains)" >&2
        return 1
    fi
    if ! _reg_action_allowed "$cmd" list; then
        printf '[失败] 模块解析被拒绝（registry rc=71）：%s\n' "$REG_FILE" >&2
        printf '       查哪里：%s 域不提供 list（该域允许：%s）\n' "$cmd" "$(_reg_domain_actions "$cmd")" >&2
        return 1
    fi
    if ! rows="$(registry_units --cmd "$cmd")"; then
        return 1
    fi
    shown=0
    while IFS=$'\t' read -r id mdir c sub conf acts state; do
        [[ -n "$id" ]] || continue
        [[ "$sub" != "-" ]] || continue
        case "$state" in
            enabled) state="已启用（enabled）" ;;
            reserved) state="预留（reserved）" ;;
        esac
        printf '%s\t%s\n' "$sub" "$state"
        shown=1
    done <<< "$rows"
    if [[ "$shown" -eq 0 ]]; then
        printf '（该域暂无可列组件）\n'
    fi
    return 0
}

# 未实现域的拦截：域已登记但业务未落地时必须明确失败，
#   绝不能 exec 一个不存在的脚本（那会返回 shell 的 127 并掩盖真实原因）。
die_not_implemented() {
    local cmd="$1" stage="$2"
    printf '[失败] %s 域已注册但未实现（计划 %s）；当前仅支持 --help 与 list\n' "$cmd" "$stage" >&2
    exit 1
}

# route_exec <一级命令> <参数...>
#   全文件唯一的「命令 → 入口脚本」映射，只允许命令级映射：
#   不得在这里写模块、组件或动作名单，否则等于第二份注册表。
#   必须先 shift：否则 "$@" 仍含命令名，入口会把它当成未知参数。
route_exec() {
    local cmd="${1:-}"
    shift || true
    case "$cmd" in
        exporter)
            exec bash "$SCRIPT_DIR/modules/exporter-framework/install-exporter.sh" "$@"
            ;;
        monitor)
            die_not_implemented monitor M3-3
            ;;
        gateway)
            die_not_implemented gateway M3-7
            ;;
        config)
            die_not_implemented config M3-4
            ;;
        ops)
            die_not_implemented ops M3-8
            ;;
        *)
            printf '[失败] 未知命令：%s（注册表与路由表不一致；用 --help 查看用法）\n' "$cmd" >&2
            exit 1
            ;;
    esac
}

cmd="${1:-}"

# 帮助在加载注册表之前处理：注册表损坏时也必须能看到用法
case "$cmd" in
    -h|--help|help|"")
        usage
        exit 0
        ;;
esac

if [[ ! -f "$SCRIPT_DIR/lib/registry.sh" ]]; then
    printf '[失败] 缺少公共库：%s\n' "$SCRIPT_DIR/lib/registry.sh" >&2
    exit 1
fi

# shellcheck source=/dev/null
source "$SCRIPT_DIR/lib/registry.sh"

act="${2:-}"
comp="${3:-}"

# 帮助透传：同样先于 registry_load。
#   exporter 交给入口脚本打印（输出与入口 --help 一致，R-27 断言 Exporter Framework）；
#   其余域由本文件用代码常量打印域帮助（不读注册表）；未知命令继续走下面的注册表判定。
if [[ "$act" == "-h" || "$act" == "--help" || "$act" == "help" ]]; then
    case "$cmd" in
        exporter)
            route_exec "$cmd" "${@:2}"
            ;;
        *)
            if domain_usage "$cmd"; then
                exit 0
            fi
            ;;
    esac
fi

# 必须在当前进程判定：命令替换会开子 shell，registry_load 填的 REG_FILE/REG_ROWS 回不来
if registry_load; then rc=0; else rc=$?; fi
if [[ "$rc" -ne 0 ]]; then
    printf '[失败] 读取模块注册表失败（registry rc=%s）：%s\n' "$rc" "${REG_FILE:-$(registry_default_path)}" >&2
    printf '       查哪里：见上一条 [失败] 原因（文件名与行号由 registry_load 打印）\n' >&2
    exit 1
fi

# list 是平台只读能力：不经过 registry_resolve 的 STATE 判定，因此 reserved 期也能列出。
#   exporter 例外——保持原有透传（R-01/R-02/T1/T2 的既有契约，含注册表损坏时 rc=60）。
if [[ "$act" == "list" && "$cmd" != "exporter" ]]; then
    if domain_list "$cmd" "${@:3}"; then
        exit 0
    fi
    exit 1
fi

# 判定期：只判「是否允许」，解析出的三字段不用于路由也不打印（路由是代码）
if registry_resolve "$cmd" "$act" "$comp" >/dev/null; then rc=0; else rc=$?; fi
if [[ "$rc" -ne 0 ]]; then
    printf '[失败] 模块解析被拒绝（registry rc=%s）：%s\n' "$rc" "$REG_FILE" >&2
    printf '       查哪里：见上一条 [失败] 原因\n' >&2
    exit 1
fi

# 命令存在但没有动作：打印本入口的用法（不是入口脚本的用法）
if [[ -z "$act" ]]; then
    usage
    exit 0
fi

route_exec "$cmd" "${@:2}"

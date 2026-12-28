# shellcheck shell=bash
# =============================================================================
# 内置放行集（M2-2）：Manifest 侧「系统级名字」白名单，与模块注册表无关
#
# 用途：给 Manifest 记录校验提供 systemd-unit / user / group 三类的放行名单。
#       名单只在本文件维护：新增名字必须改代码 + 加负向测试；
#       注册表（deploy/registry/modules.conf）新增模块行【不会】扩大本放行集。
# 使用：被 lib/registry.sh 的消费者、modules/exporter-framework/lib/manifest-validation.sh
#       以及 M2-6 的平台卸载器 source；本文件只有常量与函数，无顶层副作用。
# 函数：allowlist_has <kind> <name>
#         kind ∈ systemd-unit | user | group
#         返回 0 = 放行；1 = 拒绝；2 = kind 非法
#         调用方必须把 2 当「失败」处理，不得当成普通拒绝静默吞掉
# 退出码：本文件被 source 时恒为 0；判定结果只看 allowlist_has 的返回码
# 依赖：纯 Bash；不调用外部命令；不使用 eval / 不 source 其他文件
# 名称来源：phase1 既有白名单（M2-1 §6.6）；
#           phase2 现状见 modules/exporter-framework/lib/manifest-validation.sh
# =============================================================================

# 三类放行集逐字固定；顺序不影响判定结果
ALLOW_SYSTEMD_UNITS=(node_exporter.service monitoring-nat-exclude.service)
ALLOW_USERS=(node_exporter)
ALLOW_GROUPS=(node_exporter)

# allowlist_has <kind> <name>
#   0 = 名字在放行集内；1 = 不在放行集内、或 name 为空；2 = kind 非法
#   为什么把 kind 非法单独用 2：调用方若把「类别写错」当成「拒绝」，
#   会表现为「本该放行的记录被拒」而不是配置错误，排障时无法定位。
allowlist_has() {
    local kind="${1:-}"
    local name="${2:-}"
    local item
    local -a names=()

    case "$kind" in
        systemd-unit) names=("${ALLOW_SYSTEMD_UNITS[@]}") ;;
        user)         names=("${ALLOW_USERS[@]}") ;;
        group)        names=("${ALLOW_GROUPS[@]}") ;;
        *)
            printf '[失败] 放行集类别非法：<%s>；只接受 systemd-unit/user/group\n' "$kind" >&2
            return 2
            ;;
    esac

    if [[ -z "$name" ]]; then
        printf '[失败] 放行集查询的名字为空（kind=%s）\n' "$kind" >&2
        return 1
    fi

    for item in "${names[@]}"; do
        if [[ "$item" == "$name" ]]; then
            return 0
        fi
    done
    return 1
}

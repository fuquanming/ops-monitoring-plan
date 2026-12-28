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
  platform-ctl.sh --help

当前模块：
  exporter    Exporter Framework（当前含 redis 组件）

当前组件（exporter）：
  redis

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

# 帮助透传：同样先于 registry_load；只在路由命中时交给入口打印（输出与入口 --help 一致）
if [[ "$act" == "-h" || "$act" == "--help" || "$act" == "help" ]]; then
    route_exec "$cmd" "${@:2}"
fi

# 必须在当前进程判定：命令替换会开子 shell，registry_load 填的 REG_FILE/REG_ROWS 回不来
if registry_load; then rc=0; else rc=$?; fi
if [[ "$rc" -ne 0 ]]; then
    printf '[失败] 读取模块注册表失败（registry rc=%s）：%s\n' "$rc" "${REG_FILE:-$(registry_default_path)}" >&2
    printf '       查哪里：见上一条 [失败] 原因（文件名与行号由 registry_load 打印）\n' >&2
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

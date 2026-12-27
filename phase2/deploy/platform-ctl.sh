#!/usr/bin/env bash
# =============================================================================
# 监控平台 Phase 2 统一入口（platform-ctl.sh）
# 用法：
#   sudo bash deploy/platform-ctl.sh exporter list
#   sudo bash deploy/platform-ctl.sh exporter install redis [--auto|--online|--offline] [--bin <离线二进制>]
#   sudo bash deploy/platform-ctl.sh exporter verify redis
#   sudo bash deploy/platform-ctl.sh exporter uninstall redis
#   bash deploy/platform-ctl.sh --help
# 说明：deploy/ 是唯一复制到目标机的部署文件夹；本入口只做模块分发，不包含具体 Exporter 逻辑。
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

usage() {
    cat <<'EOF'
监控平台 Phase 2 统一入口

用法：
  platform-ctl.sh exporter <list|install|verify|uninstall> [组件] [选项]
  platform-ctl.sh --help

当前模块：
  exporter    Exporter Framework（当前含 redis 组件）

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

module_name="${1:-}"
case "$module_name" in
    exporter)
        shift
        printf '  [入口] platform-ctl.sh 分发模块：exporter\n'
        exec bash "$SCRIPT_DIR/modules/exporter-framework/install-exporter.sh" "$@"
        ;;
    -h|--help|help|"")
        usage
        exit 0
        ;;
    *)
        printf '[失败] 未知模块：%s（当前支持：exporter；用 --help 查看用法）\n' "$module_name" >&2
        exit 1
        ;;
esac

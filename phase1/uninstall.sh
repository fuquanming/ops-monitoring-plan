#!/usr/bin/env bash
# =============================================================================
# 阶段一监控（新版）· 唯一卸载入口（从上传的安装包运行；服务器上不保留卸载脚本）
# 用法：
#   sudo bash uninstall.sh                # 默认全清（含 data/backups/镜像/日志/用户/配置）
#   sudo bash uninstall.sh --dry-run      # 先看计划，不改任何文件
#   sudo bash uninstall.sh --keep-data --keep-backups --keep-certs   # 按需保留
#   sudo bash uninstall.sh --purge-ca     # 证书机：同时删除 CA 私钥/证书（默认保留；交互时会询问）
#   选项：--root <dir> --yes
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec bash "$SCRIPT_DIR/deploy/uninstall/uninstall-core.sh" "$@"

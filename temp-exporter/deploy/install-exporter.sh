#!/usr/bin/env bash
# =============================================================================
# 部署入口（复制 temp-exporter/deploy 文件夹到目标机后执行）
# 用法：
#   sudo bash deploy/install-exporter.sh list
#   sudo bash deploy/install-exporter.sh install redis [--bin <离线二进制>] [--root /opt/monitoring]
#   sudo bash deploy/install-exporter.sh verify redis [--root /opt/monitoring]
#   sudo bash deploy/install-exporter.sh uninstall redis [--root /opt/monitoring]
# 说明：本入口只转发到 modules/exporter-framework/install-exporter.sh；
#       lib/ 与 modules/ 均在本 deploy 文件夹内，不依赖当前目录或外部 phase1/phase2。
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
exec bash "$SCRIPT_DIR/modules/exporter-framework/install-exporter.sh" "$@"

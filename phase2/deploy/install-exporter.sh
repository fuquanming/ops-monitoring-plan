#!/usr/bin/env bash
# =============================================================================
# 兼容入口：转发到 platform-ctl.sh exporter
# 用法：
#   sudo bash deploy/install-exporter.sh install redis [--auto|--online|--offline] [--bin <离线二进制>]
#   sudo bash deploy/install-exporter.sh verify redis
#   sudo bash deploy/install-exporter.sh uninstall redis
#   bash deploy/install-exporter.sh --help
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
exec bash "$SCRIPT_DIR/platform-ctl.sh" exporter "$@"

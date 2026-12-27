#!/usr/bin/env bash
# =============================================================================
# 监控系统（阶段一）· 傻瓜式卸载向导（唯一卸载入口）
# =============================================================================
# 用法（需要 root，在终端里交互运行）：
#   sudo bash uninstall.sh
#
# 说明：
#   - 先说明会删什么 / 不会删什么，再问 3 个问题；
#   - 先演练（dry-run）把计划完整打印出来，确认后才真正执行；
#   - 任何失败都会明确打印并停下，绝不静默跳过或悄悄继续；
#   - 只卸载阶段一组件：不卸载 OpenResty/Docker 软件本身，不改原系统防火墙开关/默认策略。
# =============================================================================
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INNER="$REPO_DIR/deploy/uninstall/uninstall-phase1.sh"

say()   { printf '%s\n' "$*"; }
title() { printf '\n==============================================================\n %s\n==============================================================\n' "$*"; }
ok()    { printf '  [成功] %s\n' "$*"; }
info()  { printf '  [说明] %s\n' "$*"; }
die()   { printf '\n[失败] %s\n' "$*" >&2; exit 1; }

confirm() { # confirm "问题" [默认值 y|n]
    local prompt="$1" def="${2:-y}" ans=""
    while true; do
        if [[ "$def" == "y" ]]; then
            if ! read -r -p "  $prompt [Y/n]: " ans; then return 1; fi
            ans="${ans:-y}"
        else
            if ! read -r -p "  $prompt [y/N]: " ans; then return 1; fi
            ans="${ans:-n}"
        fi
        case "$ans" in
            y|Y|yes|YES|是) return 0 ;;
            n|N|no|NO|否)   return 1 ;;
            *) printf '  请输入 y 或 n。\n' ;;
        esac
    done
}

usage() {
    cat <<'EOF'
监控系统（阶段一）· 傻瓜式卸载向导（唯一卸载入口）

用法（需要 root，在终端里交互运行）：
  sudo bash uninstall.sh     # 先看说明、回答 3 个问题、演练确认后执行卸载
  sudo bash uninstall.sh --help

不会做：卸载 OpenResty/Docker 软件本身；修改 ufw 开关/默认策略/原系统其他规则；
        删除 /var/backups/monitoring-phase1 备份；默认不删监控数据。
EOF
    exit 0
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then usage; fi
if [[ $# -gt 0 ]]; then die "未知参数：$1（用 --help 查看用法）"; fi

main() {
    if [[ ! -t 0 ]]; then
        die "请在终端里交互运行本脚本（不要用管道或重定向输入）。"
    fi
    if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
        die "需要 root 权限。请用：sudo bash uninstall.sh"
    fi
    [[ -f "$INNER" ]] || die "缺少卸载脚本：$INNER（仓库不完整，请完整复制 ops-monitoring-plan 文件夹）。"

    title "监控系统（阶段一）· 傻瓜式卸载向导"
    say "这个向导只做一件事：把当前这台机器上的阶段一监控组件卸载掉。"
    say ""
    say "会删除（只删阶段一相关的）："
    say "  - 阶段一添加的防火墙规则（只删脚本自己记录过的）"
    say "  - 阶段一生成的 OpenResty 配置：monitoring-9443.conf、monitoring-s3-ui-9091.conf"
    say "  - 监控栈容器（docker compose down，不删数据卷）"
    say "  - node_exporter（systemd 服务 + 程序）与证书到期定时任务"
    say "  - 阶段一配置与证书（证书可以选择保留）"
    say ""
    say "不会动："
    say "  - OpenResty 软件本身、Docker、业务服务/配置"
    say "  - 原系统已有的 ufw 规则、ufw 开关/默认策略"
    say "  - 备份目录 /var/backups/monitoring-phase1"
    say "  - 监控数据 /opt/monitoring/data（除非你选择删除）"
    say "  - 阶段一之前就存在的探活脚本/定时任务/钉钉配置（阶段一自己创建的探活组件会一并清理）"
    say ""
    confirm "了解以上内容，继续卸载流程？" y || die "已取消，未做任何改动。"

    local purge=0 keep_certs=0 keep_ufw=0
    if confirm "1) 是否同时删除监控数据（历史指标/看板数据，删除后不可恢复）？" n; then purge=1; fi
    if confirm "2) 是否保留证书文件（/etc/monitoring-tls 与 /opt/monitoring/tls）？" n; then keep_certs=1; fi
    if confirm "3) 是否保留阶段一添加的 ufw 放行规则（SERVER3 的 nat 排除规则始终删除，不在保留范围）？" n; then keep_ufw=1; fi

    local -a args=()
    if [[ $purge -eq 1 ]]; then args+=(--purge-data); fi
    if [[ $keep_certs -eq 1 ]]; then args+=(--keep-certs); fi
    if [[ $keep_ufw -eq 1 ]]; then args+=(--keep-ufw-rules); fi

    # 如果本机装了 OpenResty，自动找配置目录并传给卸载脚本
    if command -v openresty >/dev/null 2>&1; then
        local conf_dir="" d prefix
        for d in /usr/local/openresty/nginx/conf/conf.d /etc/openresty/conf.d; do
            if [[ -d "$d" ]]; then conf_dir="$d"; break; fi
        done
        if [[ -z "$conf_dir" ]]; then
            prefix="$(openresty -V 2>&1 | tr ' ' '\n' | sed -n 's/^--prefix=//p' | head -1 || true)"
            if [[ -n "$prefix" && -d "$prefix/conf/conf.d" ]]; then conf_dir="$prefix/conf/conf.d"; fi
        fi
        if [[ -n "$conf_dir" ]]; then
            local real_conf=""
            real_conf="$(readlink -f "$conf_dir" 2>/dev/null || echo "$conf_dir")"
            args+=(--conf-dir "$real_conf")
            info "将使用 OpenResty 配置目录：$real_conf"
            if [[ "$real_conf" != "$conf_dir" ]]; then
                info "（$conf_dir 是符号链接别名，已按真实路径传入；卸载脚本还会按真实路径去重）"
            fi
        else
            say "没有自动找到 OpenResty 配置目录（如果本机没装 OpenResty 可忽略）。"
            local input="" real_input=""
            read -r -p "  请输入 OpenResty 配置目录（直接回车跳过）: " input || true
            if [[ -n "$input" ]]; then
                [[ -d "$input" ]] || die "目录不存在：$input"
                real_input="$(readlink -f "$input" 2>/dev/null || echo "$input")"
                info "该目录真实路径：$real_input"
                confirm "确认使用这个目录作为 OpenResty 配置目录？" y || die "已取消，未做任何改动。"
                args+=(--conf-dir "$real_input")
            fi
        fi
    fi

    say ""
    say "先演练一遍（只打印将要执行的操作，不会改动任何东西）："
    say "--------------------------------------------------------------"
    bash "$INNER" --dry-run ${args[@]+"${args[@]}"} \
        || die "卸载演练（dry-run）失败（见上面输出）；未做任何改动。请按提示处理后重跑。"
    say "--------------------------------------------------------------"
    if ! confirm "确认按以上计划执行卸载？" n; then
        say "已取消，未做任何改动。"
        exit 0
    fi

    say ""
    say "开始执行卸载……"
    bash "$INNER" --yes ${args[@]+"${args[@]}"} \
        || die "卸载脚本执行失败（见上面输出）；本机可能处于半卸载状态，请按提示处理后重新运行 sudo bash uninstall.sh。"
    say ""
    ok "卸载完成。"

    if [[ -d /var/backups/monitoring-phase1 ]]; then
        local latest=""
        latest="$(ls -dt /var/backups/monitoring-phase1/uninstall-* 2>/dev/null | head -1 || true)"
        if [[ -n "$latest" ]]; then
            say "本次卸载前的备份在：$latest"
        fi
    fi
    if [[ -f /usr/local/sbin/probe-monitoring.sh ]]; then
        info "提示：/usr/local/sbin/probe-monitoring.sh 仍然存在（它不是阶段一创建的，或原本就存在）；卸载不会自动删除原有探活组件，如不再需要请由运维按原流程处理。"
    fi
}

main "$@"

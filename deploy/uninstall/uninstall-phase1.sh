#!/usr/bin/env bash
# =============================================================================
# 阶段一监控系统卸载脚本（单机执行；三台分别执行，或只对装过的机器执行）
# =============================================================================
# 用法（需 root）：
#   sudo bash uninstall-phase1.sh --dry-run            # 只显示将要做什么（不改动）
#   sudo bash uninstall-phase1.sh                      # 卸载阶段一监控组件（默认保留监控数据）
#   sudo bash uninstall-phase1.sh --yes                # 非交互确认
#   sudo bash uninstall-phase1.sh --purge-data         # 同时删除 /opt/monitoring/data 与 textfile 数据
#   sudo bash uninstall-phase1.sh --keep-certs         # 保留 /etc/monitoring-tls 与 /opt/monitoring/tls
#   sudo bash uninstall-phase1.sh --keep-ufw-rules     # 保留阶段一记录的 ufw 放行规则（不含 SERVER3 的 nat POSTROUTING 排除规则，后者始终删除）
#   sudo bash uninstall-phase1.sh --conf-dir /etc/openresty/conf.d
#
# 卸载范围（顺序固定；任何失败都会明确报错并中止，绝不静默跳过）：
#   1) 先备份：把阶段一配置/证书/systemd unit/ufw 记录/nat 规则记录/阶段一创建清单/OpenResty UI 目录
#      备份到 /var/backups/monitoring-phase1/uninstall-<时间>/（600）；备份失败会中止卸载。
#   2) 只删除本工具记录在 /etc/monitoring-phase1/ufw-rules.list 的监控专用 allow 规则，
#      以及 /etc/monitoring-phase1/nat-no-snat.list 记录的 nat POSTROUTING 排除规则（SERVER3 方案 A）；
#      绝不执行 ufw enable/disable/reset/default，绝不动原系统其他 ufw 规则/开关/默认策略，不改其它 iptables 规则。
#   3) 只删除阶段一生成的 OpenResty 文件：monitoring-9443.conf、monitoring-s3-ui-9091.conf；
#      删除前备份，openresty -t 失败会自动恢复；不改业务/8443/其他 OpenResty 配置。
#   4) 卸载监控栈容器（docker compose down --remove-orphans，不使用 -v，不动数据卷/其他容器）。
#   5) 卸载 node_exporter（systemd unit + 二进制）与阶段一证书到期 cron；
#      并清理"阶段一自己创建的"探活组件（记录在 created-by-phase1.list 里的才删，原有组件不动）。
#   6) 删除阶段一证书（除非 --keep-certs）与阶段一配置；默认保留 /opt/monitoring/data。
#   7) 不删除 /var/backups/monitoring-phase1 备份。
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../common/lib.sh
source "$SCRIPT_DIR/../common/lib.sh"

DRY_RUN=0
YES=0
PURGE_DATA=0
KEEP_CERTS=0
KEEP_UFW_RULES=0
CONF_DIR=""
SERVICE_NAME="openresty"
MONITOR_DIR="${MONITOR_DIR:-/opt/monitoring}"
BACKUP_DIR="/var/backups/monitoring-phase1"
PHASE1_STATE_DIR="/etc/monitoring-phase1"
UFW_STATE_FILE="${PHASE1_UFW_STATE:-/etc/monitoring-phase1/ufw-rules.list}"
NAT_STATE_FILE="${PHASE1_NAT_STATE:-/etc/monitoring-phase1/nat-no-snat.list}"
CREATED_LIST="$PHASE1_STATE_DIR/created-by-phase1.list"
TS="$(date +%Y%m%d-%H%M%S)"
UNINSTALL_BACKUP="$BACKUP_DIR/uninstall-$TS"
_n=2
while [[ -e "$UNINSTALL_BACKUP" ]]; do
    UNINSTALL_BACKUP="$BACKUP_DIR/uninstall-$TS-$_n"
    _n=$((_n + 1))
done

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --yes|-y) YES=1; shift ;;
        --purge-data) PURGE_DATA=1; shift ;;
        --keep-certs) KEEP_CERTS=1; shift ;;
        --keep-ufw-rules) KEEP_UFW_RULES=1; shift ;;
        --conf-dir)
            [[ $# -ge 2 ]] || die "参数 --conf-dir 缺少取值"
            CONF_DIR="$2"; shift 2 ;;
        --service-name)
            [[ $# -ge 2 ]] || die "参数 --service-name 缺少取值"
            SERVICE_NAME="$2"; shift 2 ;;
        --monitor-dir)
            [[ $# -ge 2 ]] || die "参数 --monitor-dir 缺少取值"
            MONITOR_DIR="$2"; shift 2 ;;
        -h|--help) awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0"; exit 0 ;;
        *) die "未知参数：$1（-h 看帮助）" ;;
    esac
done

require_root
[[ "$SERVICE_NAME" =~ ^[A-Za-z0-9_.@-]+$ ]] || die "--service-name 含非法字符：$SERVICE_NAME"

# 读取监控端口（用于校验 ufw 规则记录只允许删监控端口；读不到就用默认值）
ENV_FILE="$SCRIPT_DIR/../inventory/prod.env"
HTTPS_PORT=9443
UI_PORT=9091
read_env_val() {
    local k="$1" f="$2"
    [[ -f "$f" ]] || return 0
    grep -E "^${k}=" "$f" | head -1 | cut -d= -f2- || true
}
_v="$(read_env_val MONITOR_HTTPS_PORT "$ENV_FILE")"
if [[ -n "$_v" ]]; then HTTPS_PORT="$_v"; fi
_v="$(read_env_val MONITOR_UI_PORT "$ENV_FILE")"
if [[ -n "$_v" ]]; then UI_PORT="$_v"; fi

plan() { printf '  [PLAN] %s\n' "$*"; }
do_cmd() {
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '  [PLAN]'
        printf ' %q' "$@"
        printf '\n'
    else
        "$@"
    fi
}

echo "=============================================================="
echo " 阶段一监控系统卸载"
echo " 模式   : $( [[ $DRY_RUN -eq 1 ]] && echo '干跑（不改动）' || echo '实际执行' )"
echo " 数据   : $( [[ $PURGE_DATA -eq 1 ]] && echo '删除监控数据' || echo '默认保留 /opt/monitoring/data' )"
echo " 证书   : $( [[ $KEEP_CERTS -eq 1 ]] && echo '保留' || echo '删除阶段一证书' )"
echo " ufw    : $( [[ $KEEP_UFW_RULES -eq 1 ]] && echo '保留阶段一记录的规则' || echo '仅删除阶段一记录的规则' )"
echo " nat    : 删除阶段一记录的 nat POSTROUTING 排除规则（--keep-ufw-rules 不影响；仅 SERVER3）"
echo "=============================================================="

if [[ $DRY_RUN -eq 0 && $YES -eq 0 ]]; then
    read -r -p "确认卸载本机阶段一监控组件？[y/N] " ans
    [[ "$ans" =~ ^[yY]$ ]] || die "已取消"
fi

# ---------------------------------------------------------------------------
# 1. 备份（先备份，再动手；备份失败直接中止，不会在没有备份的情况下删除）
# ---------------------------------------------------------------------------
echo
echo "--- 1/7 备份（先备份，再卸载）---"
if [[ $DRY_RUN -eq 1 ]]; then
    plan "创建备份目录 $UNINSTALL_BACKUP（700）"
    plan "备份监控配置（.env .env.example docker-compose.yml prometheus alertmanager blackbox dingtalk grafana nginx secrets 中存在的项）到 $UNINSTALL_BACKUP/monitoring-config.tar.gz"
    if [[ $KEEP_CERTS -eq 0 ]]; then
        plan "备份证书目录（/etc/monitoring-tls、/opt/monitoring/tls）到 $UNINSTALL_BACKUP/certs.tar.gz"
    else
        plan "按 --keep-certs 不备份证书（证书会保留）"
    fi
    plan "备份 /etc/systemd/system/node_exporter.service（如存在）"
    if [[ -f "$UFW_STATE_FILE" ]]; then
        plan "备份阶段一 ufw 规则记录文件 $UFW_STATE_FILE"
    fi
    if [[ -f "$CREATED_LIST" ]]; then
        plan "备份阶段一创建清单 $CREATED_LIST"
    fi
    if [[ -f "$NAT_STATE_FILE" ]]; then
        plan "备份阶段一 nat 排除规则记录文件 $NAT_STATE_FILE"
    fi
    if [[ -d /etc/monitoring-openresty ]]; then
        plan "备份 /etc/monitoring-openresty（htpasswd/routes）到 $UNINSTALL_BACKUP/monitoring-openresty.tar.gz"
    fi
else
    if ! command -v tar >/dev/null 2>&1; then
        die "未安装 tar：无法在卸载前备份配置/证书。请先安装 tar 后重试（本脚本不会在没有备份的情况下删除）。"
    fi
    mkdir -p "$UNINSTALL_BACKUP"
    chmod 700 "$UNINSTALL_BACKUP"

    backup_items=()
    if [[ -d "$MONITOR_DIR" ]]; then
        for item in .env .env.example docker-compose.yml prometheus alertmanager blackbox dingtalk grafana nginx secrets; do
            [[ -e "$MONITOR_DIR/$item" ]] && backup_items+=("$item")
        done
    fi
    if [[ ${#backup_items[@]} -gt 0 ]]; then
        if ! tar czf "$UNINSTALL_BACKUP/monitoring-config.tar.gz" -C "$MONITOR_DIR" "${backup_items[@]}"; then
            die "备份监控配置失败（tar 报错见上）；已中止卸载，未删除任何东西。"
        fi
        chmod 600 "$UNINSTALL_BACKUP/monitoring-config.tar.gz"
        log "已备份监控配置：$UNINSTALL_BACKUP/monitoring-config.tar.gz"
    else
        log "未发现监控配置（$MONITOR_DIR 不存在或为空），无需备份配置"
    fi

    if [[ $KEEP_CERTS -eq 0 ]]; then
        cert_backup_items=()
        [[ -d /etc/monitoring-tls ]] && cert_backup_items+=("etc/monitoring-tls")
        [[ -d "$MONITOR_DIR/tls" ]] && cert_backup_items+=("${MONITOR_DIR#/}/tls")
        if [[ ${#cert_backup_items[@]} -gt 0 ]]; then
            if ! tar czf "$UNINSTALL_BACKUP/certs.tar.gz" -C / "${cert_backup_items[@]}"; then
                die "备份证书失败（tar 报错见上）；已中止卸载，未删除任何东西。"
            fi
            chmod 600 "$UNINSTALL_BACKUP/certs.tar.gz"
            log "已备份证书：$UNINSTALL_BACKUP/certs.tar.gz（含私钥，禁止外传）"
        else
            log "未发现证书目录，无需备份证书"
        fi
    else
        log "按 --keep-certs 保留证书，不备份也不删除"
    fi

    if [[ -f /etc/systemd/system/node_exporter.service ]]; then
        if ! cp -a /etc/systemd/system/node_exporter.service "$UNINSTALL_BACKUP/"; then
            die "备份 /etc/systemd/system/node_exporter.service 失败；已中止卸载，未删除任何东西。"
        fi
        log "已备份 node_exporter.service"
    fi
    if [[ -f "$UFW_STATE_FILE" ]]; then
        if ! cp -a "$UFW_STATE_FILE" "$UNINSTALL_BACKUP/"; then
            die "备份 ufw 规则记录文件 $UFW_STATE_FILE 失败；已中止卸载，未删除任何东西。"
        fi
        log "已备份 ufw 规则记录文件：$UFW_STATE_FILE"
    fi
    if [[ -f "$CREATED_LIST" ]]; then
        if ! cp -a "$CREATED_LIST" "$UNINSTALL_BACKUP/"; then
            die "备份阶段一创建清单 $CREATED_LIST 失败；已中止卸载，未删除任何东西。"
        fi
        log "已备份阶段一创建清单：$CREATED_LIST"
    fi
    if [[ -f "$NAT_STATE_FILE" ]]; then
        if ! cp -a "$NAT_STATE_FILE" "$UNINSTALL_BACKUP/"; then
            die "备份 nat 规则记录文件 $NAT_STATE_FILE 失败；已中止卸载，未删除任何东西。"
        fi
        log "已备份 nat 规则记录文件：$NAT_STATE_FILE"
    fi
    if [[ -d /etc/monitoring-openresty ]]; then
        if ! tar czf "$UNINSTALL_BACKUP/monitoring-openresty.tar.gz" -C / etc/monitoring-openresty; then
            die "备份 /etc/monitoring-openresty 失败（tar 报错见上）；已中止卸载，未删除任何东西。"
        fi
        chmod 600 "$UNINSTALL_BACKUP/monitoring-openresty.tar.gz"
        log "已备份 /etc/monitoring-openresty：$UNINSTALL_BACKUP/monitoring-openresty.tar.gz（含 htpasswd，禁止外传）"
    fi
    log "备份完成：$UNINSTALL_BACKUP（700，保留不删）"
fi

# ---------------------------------------------------------------------------
# 2. 防火墙：只删除阶段一记录过的规则；不 enable/disable/reset/改默认策略
# ---------------------------------------------------------------------------
echo
echo "--- 2/7 防火墙（只处理阶段一记录的规则，不改原系统 ufw 功能）---"
UFW_SKIPPED=0
if [[ $KEEP_UFW_RULES -eq 1 ]]; then
    log "按 --keep-ufw-rules 保留 ufw 规则；不修改 ufw"
elif [[ ! -f "$UFW_STATE_FILE" ]]; then
    log "未发现阶段一规则记录文件 $UFW_STATE_FILE：完全不修改 ufw（原系统规则保持原样）"
elif ! command -v ufw >/dev/null 2>&1; then
    die "发现阶段一规则记录文件 $UFW_STATE_FILE，但未安装 ufw，无法按记录删除规则。请先恢复 ufw 命令后重试；或确认规则不再需要后手工处理并删除该记录文件。"
else
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        # 仅允许删除阶段一记录的本工具规则格式（且端口只能是监控端口），防止误删原系统规则
        if [[ ! "$line" =~ ^allow\ from\ [^[:space:]]+\ to\ any\ port\ (${HTTPS_PORT}|${UI_PORT})\ proto\ tcp$ ]]; then
            warn "跳过不符合阶段一规则格式的记录（不改动原系统 ufw）：$line"
            UFW_SKIPPED=$((UFW_SKIPPED + 1))
            continue
        fi
        if [[ $DRY_RUN -eq 1 ]]; then
            plan "ufw --force delete $line"
        else
            # shellcheck disable=SC2086
            out="$(ufw --force delete $line 2>&1 || true)"
            if grep -qiE 'Could not delete|not found|non-existent' <<< "$out"; then
                log "规则已不存在（无需删除）：$line"
            elif grep -qiE 'ERROR|Invalid|Bad' <<< "$out"; then
                die "删除阶段一 ufw 规则失败：$line；输出：$out（规则记录文件已保留：$UFW_STATE_FILE）"
            else
                log "已删除阶段一记录的 ufw 规则：$line"
            fi
        fi
    done < "$UFW_STATE_FILE"
    if [[ $UFW_SKIPPED -gt 0 ]]; then
        warn "有 $UFW_SKIPPED 行不符合阶段一规则格式（端口只允许 ${HTTPS_PORT}/${UI_PORT}），已保留记录文件 $UFW_STATE_FILE 供人工核对（未删除）"
    elif [[ $DRY_RUN -eq 1 ]]; then
        plan "删除记录文件 $UFW_STATE_FILE"
    else
        rm -f "$UFW_STATE_FILE"
        if [[ -d "$PHASE1_STATE_DIR" ]]; then
            if rmdir "$PHASE1_STATE_DIR" 2>/dev/null; then
                log "已删除空目录：$PHASE1_STATE_DIR"
            else
                log "目录非空，保留：$PHASE1_STATE_DIR"
            fi
        fi
    fi
fi
log "说明：本脚本从不执行 ufw enable/disable/reset/default，也不删除非阶段一记录的规则"

# 阶段一在 SERVER3 添加的 nat POSTROUTING 排除规则（方案 A：避免同网段互访被 Docker MASQUERADE）
valid_nat_cidr() {
    local v="$1" ip prefix a b c d oct
    [[ "$v" =~ ^((0|[1-9][0-9]{0,2})\.){3}(0|[1-9][0-9]{0,2})/([1-9]|[12][0-9]|3[0-2])$ ]] || return 1
    ip="${v%%/*}"; prefix="${v#*/}"
    IFS=. read -r a b c d <<< "$ip"
    for oct in "$a" "$b" "$c" "$d"; do (( 10#$oct <= 255 )) || return 1; done
    (( 10#$prefix >= 1 && 10#$prefix <= 32 )) || return 1
    return 0
}
if [[ -f "$NAT_STATE_FILE" ]]; then
    if ! command -v iptables >/dev/null 2>&1; then
        warn "发现 nat 规则记录文件 $NAT_STATE_FILE，但未找到 iptables，无法删除规则；请人工核对后删除该记录文件"
    else
        NAT_SKIPPED=0
        while IFS= read -r subnet || [[ -n "$subnet" ]]; do
            [[ -z "$subnet" || "$subnet" == \#* ]] && continue
            if ! valid_nat_cidr "$subnet"; then
                warn "跳过不符合 CIDR 格式的 nat 规则记录（不改动 iptables）：$subnet"
                NAT_SKIPPED=$((NAT_SKIPPED + 1))
                continue
            fi
            if [[ $DRY_RUN -eq 1 ]]; then
                plan "iptables -w -t nat -D POSTROUTING -s $subnet -d $subnet -j ACCEPT"
            else
                removed=0
                while true; do
                    out="$(iptables -w -t nat -D POSTROUTING -s "$subnet" -d "$subnet" -j ACCEPT 2>&1)" && { removed=$((removed + 1)); continue; }
                    if grep -qiE 'Bad rule|does a matching rule exist' <<< "$out"; then
                        break
                    fi
                    die "删除阶段一 nat 规则失败：-s $subnet -d $subnet -j ACCEPT；输出：${out:-（无输出）}（规则记录文件已保留：$NAT_STATE_FILE）"
                done
                if [[ $removed -gt 0 ]]; then
                    log "已删除阶段一添加的 nat POSTROUTING 排除规则（${removed} 条）：-s $subnet -d $subnet -j ACCEPT"
                else
                    log "nat POSTROUTING 排除规则已不存在（无需删除）：-s $subnet -d $subnet -j ACCEPT"
                fi
            fi
        done < "$NAT_STATE_FILE"
        if [[ $NAT_SKIPPED -gt 0 ]]; then
            warn "有 $NAT_SKIPPED 行不符合 CIDR 格式，已保留记录文件 $NAT_STATE_FILE 供人工核对（未删除）"
        elif [[ $DRY_RUN -eq 1 ]]; then
            plan "删除记录文件 $NAT_STATE_FILE"
        else
            rm -f "$NAT_STATE_FILE"
        fi
    fi
fi

# ---------------------------------------------------------------------------
# 3. OpenResty：只删除阶段一生成的两个配置文件
# ---------------------------------------------------------------------------
echo
echo "--- 3/7 OpenResty（只删 monitoring-9443.conf / monitoring-s3-ui-9091.conf）---"
CAND_DIRS=()
[[ -n "$CONF_DIR" ]] && CAND_DIRS+=("$CONF_DIR")
CAND_DIRS+=("/usr/local/openresty/nginx/conf/conf.d" "/etc/openresty/conf.d")

# 扫描候选配置文件：
#   - 按真实路径去重（同一文件可能因 conf.d 符号链接别名出现在多个候选目录下，不能处理两次）
#   - 单独的符号链接（含悬空链接）记录到 OR_LINKS：删链接本身，避免留下悬空 *.conf 影响 openresty -t
declare -A SEEN_REAL=() SEEN_LINK=() SEEN_ROOT=()
OR_FILES=()            # 真实文件路径（备份 + 删除）
OR_BACKUPS=()          # 与 OR_FILES 一一对应的备份路径
OR_LINKS=()            # 符号链接路径（删除链接本身）
OR_LINK_TARGETS=()     # 与 OR_LINKS 一一对应的链接目标
OR_LINK_DANGLING=()    # 与 OR_LINKS 一一对应：1=原本就是悬空链接
CONF_ROOTS=()          # 候选配置目录的真实路径（只允许删除这些目录内的真实文件）

for d in "${CAND_DIRS[@]}"; do
    [[ -d "$d" ]] || continue
    # readlink -f 失败时失败闭合：不把未规范化的路径加入信任根
    if ! rd="$(readlink -f "$d" 2>/dev/null)"; then
        warn "无法规范化配置目录（跳过，不作为删除范围）：$d"
        continue
    fi
    if [[ -z "${SEEN_ROOT[$rd]:-}" ]]; then
        SEEN_ROOT[$rd]=1
        CONF_ROOTS+=("$rd")
    fi
done
if [[ ${#CONF_ROOTS[@]} -gt 0 ]]; then
    for r in "${CONF_ROOTS[@]}"; do
        log "OpenResty 配置根（真实路径）：$r"
    done
fi

path_in_conf_roots() {
    local p="$1" r
    for r in ${CONF_ROOTS[@]+"${CONF_ROOTS[@]}"}; do
        [[ "$p" == "$r"/* ]] && return 0
    done
    return 1
}

scan_one() {
    local f="$1" real target dangling link_key
    if [[ -L "$f" ]]; then
        # 同一链接可能经"别名目录"和"真实目录"两条路径字符串到达：按真实目录+文件名去重
        link_key="$(readlink -f "$(dirname "$f")" 2>/dev/null || dirname "$f")/$(basename "$f")"
        if [[ -z "${SEEN_LINK[$link_key]:-}" ]]; then
            SEEN_LINK[$link_key]=1
            OR_LINKS+=("$f")
            target="$(readlink "$f" 2>/dev/null || true)"
            OR_LINK_TARGETS+=("$target")
            if [[ -e "$f" ]]; then
                dangling=0
                if real="$(readlink -f "$f" 2>/dev/null)" && [[ -n "$real" && -f "$real" ]]; then
                    if path_in_conf_roots "$real"; then
                        if [[ -z "${SEEN_REAL[$real]:-}" ]]; then
                            SEEN_REAL[$real]=1
                            OR_FILES+=("$real")
                        fi
                    else
                        warn "符号链接指向配置目录之外，只删除链接本身、不删除目标文件：$f -> $real"
                    fi
                fi
            else
                dangling=1
            fi
            OR_LINK_DANGLING+=("$dangling")
        fi
        return 0
    fi
    [[ -f "$f" ]] || return 0
    if ! real="$(readlink -f "$f" 2>/dev/null)" || [[ -z "$real" ]]; then
        warn "无法规范化文件路径（跳过，不删除）：$f"
        return 0
    fi
    if ! path_in_conf_roots "$real"; then
        warn "文件不在候选配置目录内，跳过（不删除）：$f（真实路径 $real）"
        return 0
    fi
    if [[ -n "${SEEN_REAL[$real]:-}" ]]; then
        log "检测到同一配置文件的路径别名，已跳过重复项：$f（真实路径 $real）"
        return 0
    fi
    SEEN_REAL[$real]=1
    OR_FILES+=("$f")
}

for d in "${CAND_DIRS[@]}"; do
    for name in monitoring-9443.conf monitoring-s3-ui-9091.conf; do
        scan_one "$d/$name"
    done
done

restore_or_files() {
    local i dangling_note=0
    if [[ ${#OR_FILES[@]} -gt 0 ]]; then
        for i in "${!OR_FILES[@]}"; do
            if ! cp -a "${OR_BACKUPS[$i]}" "${OR_FILES[$i]}"; then
                echo "[错误] 回滚失败：无法恢复 ${OR_FILES[$i]}（备份在 ${OR_BACKUPS[$i]}）" >&2
            fi
        done
    fi
    if [[ ${#OR_LINKS[@]} -gt 0 ]]; then
        for i in "${!OR_LINKS[@]}"; do
            if [[ "${OR_LINK_DANGLING[$i]}" == "1" ]]; then
                dangling_note=1
                continue
            fi
            if [[ ! -e "${OR_LINKS[$i]}" && ! -L "${OR_LINKS[$i]}" ]]; then
                if ! ln -s "${OR_LINK_TARGETS[$i]}" "${OR_LINKS[$i]}" 2>/dev/null; then
                    echo "[错误] 回滚失败：无法恢复符号链接 ${OR_LINKS[$i]} -> ${OR_LINK_TARGETS[$i]}" >&2
                fi
            fi
        done
    fi
    if [[ $dangling_note -eq 1 ]]; then
        log "注：原本悬空的符号链接不回滚（属于待清理残留）"
    fi
}

# 尝试 reload OpenResty：systemd 单元存在且运行中走 systemctl reload；
# 失败或单元未运行（可能是手工启动的实例）时回退 openresty -s reload
openresty_reload_any() {
    local units=""
    if command -v systemctl >/dev/null 2>&1; then
        units="$(systemctl list-unit-files 2>/dev/null || true)"
        if grep -q "^${SERVICE_NAME}\.service" <<< "$units"; then
            if systemctl is-active --quiet "$SERVICE_NAME"; then
                if systemctl reload "$SERVICE_NAME"; then return 0; fi
                warn "systemctl reload $SERVICE_NAME 失败，尝试 openresty -s reload"
            fi
        fi
    fi
    openresty -s reload
}

OR_TOUCHED=0
if [[ ${#OR_FILES[@]} -gt 0 || ${#OR_LINKS[@]} -gt 0 ]]; then
    OR_TOUCHED=1
fi

if [[ $DRY_RUN -eq 1 ]]; then
    if [[ $OR_TOUCHED -eq 0 ]]; then
        log "未发现阶段一 OpenResty 配置文件（将只做 openresty -t 校验并 reload，清理可能残留的内存配置）"
    else
        if [[ ${#OR_FILES[@]} -gt 0 ]]; then
            for f in "${OR_FILES[@]}"; do plan "备份并删除 $f"; done
        fi
        if [[ ${#OR_LINKS[@]} -gt 0 ]]; then
            for f in "${OR_LINKS[@]}"; do plan "删除符号链接 $f"; done
        fi
        plan "删除后 openresty -t 校验并 reload；失败恢复备份"
    fi
else
    if [[ $OR_TOUCHED -eq 1 ]]; then
        mkdir -p "$UNINSTALL_BACKUP/openresty"
        # 第一阶段：全部备份（全部成功后才进入删除阶段，避免删一半就中止）
        if [[ ${#OR_FILES[@]} -gt 0 ]]; then
            for i in "${!OR_FILES[@]}"; do
                dest="$UNINSTALL_BACKUP/openresty/${i}_$(basename "${OR_FILES[$i]}")"
                if ! cp -a "${OR_FILES[$i]}" "$dest"; then
                    die "备份 OpenResty 配置失败：${OR_FILES[$i]}（尚未删除任何文件，已中止卸载）"
                fi
                OR_BACKUPS+=("$dest")
            done
        fi
        # 第二阶段：删除真实文件与符号链接
        if [[ ${#OR_FILES[@]} -gt 0 ]]; then
            for i in "${!OR_FILES[@]}"; do
                if ! rm -f "${OR_FILES[$i]}"; then
                    restore_or_files
                    die "删除 OpenResty 配置失败：${OR_FILES[$i]}（已尝试恢复备份）"
                fi
            done
        fi
        if [[ ${#OR_LINKS[@]} -gt 0 ]]; then
            for i in "${!OR_LINKS[@]}"; do
                if [[ -L "${OR_LINKS[$i]}" ]]; then
                    if ! rm -f "${OR_LINKS[$i]}"; then
                        restore_or_files
                        die "删除 OpenResty 符号链接失败：${OR_LINKS[$i]}（已尝试恢复备份）"
                    fi
                fi
            done
        fi
        log "已删除阶段一 OpenResty 配置：${#OR_FILES[@]} 个文件、${#OR_LINKS[@]} 个符号链接（备份：$UNINSTALL_BACKUP/openresty）"
    else
        log "未发现阶段一 OpenResty 配置文件（将只做 openresty -t 校验并 reload，清理可能残留的内存配置）"
    fi

    # 校验 + reload：即使本次没删文件，只要 OpenResty 在运行也 reload 一次，
    # 防止上次卸载/删除未 reload 导致旧 9091/9443 配置仍留在内存
    if command -v openresty >/dev/null 2>&1; then
        T_T="$(mktemp /tmp/openresty-uninstall-t.XXXXXX)"
        trap 'rm -f "${T_T:-}"' EXIT
        if ! openresty -t >"$T_T" 2>&1; then
            cat "$T_T" >&2
            if [[ $OR_TOUCHED -eq 1 ]]; then
                restore_or_files
                die "删除阶段一 OpenResty 配置后 openresty -t 失败，已恢复原文件；未 reload"
            fi
            warn "openresty -t 未通过（本次未改动 OpenResty 配置，可能是原有配置问题），跳过 reload；请按上面输出手工检查 OpenResty 配置后再 reload"
        else
            rm -f "$T_T"
            if ! openresty_reload_any; then
                if [[ $OR_TOUCHED -eq 1 ]]; then
                    restore_or_files
                    if openresty -t >/dev/null 2>&1; then
                        if openresty_reload_any; then
                            die "OpenResty reload 失败：已恢复被删除的配置文件并重新 reload；未完成卸载，请检查 openresty 状态"
                        fi
                        die "OpenResty reload 失败：已恢复被删除的配置文件，但恢复后 reload 仍失败；请手工 reload（systemctl reload $SERVICE_NAME 或 openresty -s reload）"
                    fi
                    die "OpenResty reload 失败：已恢复被删除的配置文件，但恢复后 openresty -t 未通过；未 reload，请手工检查"
                fi
                warn "OpenResty reload 失败（本次未改动 OpenResty 配置）；请手工检查并 reload（systemctl reload $SERVICE_NAME 或 openresty -s reload）"
            else
                log "OpenResty 已 reload"
            fi
        fi
    else
        if [[ $OR_TOUCHED -eq 1 ]]; then
            warn "未检测到 openresty 命令：阶段一配置已删除但未做语法校验/reload，请确认本机 OpenResty 安装状态并手工检查"
        else
            log "未检测到 openresty 命令：跳过 openresty -t / reload（如本机确实未安装 OpenResty 则无需处理）"
        fi
    fi
fi

# ---------------------------------------------------------------------------
# 4. 监控栈容器（仅 compose 项目自身；不使用 -v）
# ---------------------------------------------------------------------------
echo
echo "--- 4/7 监控栈容器（docker compose down，不改其他容器/不删数据）---"
if command -v docker >/dev/null 2>&1 && [[ -f "$MONITOR_DIR/docker-compose.yml" ]]; then
    do_cmd docker compose -f "$MONITOR_DIR/docker-compose.yml" down --remove-orphans
    if docker ps -a --format '{{.Names}}' | grep -qx 'monitoring-nginx'; then
        do_cmd docker rm -f monitoring-nginx
    fi
else
    log "未发现 docker 或 $MONITOR_DIR/docker-compose.yml，跳过容器卸载"
fi

# ---------------------------------------------------------------------------
# 5. node_exporter、证书到期 cron、阶段一创建的探活组件
# ---------------------------------------------------------------------------
echo
echo "--- 5/7 node_exporter + 证书到期 cron + 阶段一创建的探活组件 ---"
if command -v systemctl >/dev/null 2>&1; then
    _units="$(systemctl list-unit-files 2>/dev/null || true)"
    if grep -q '^node_exporter\.service' <<< "$_units"; then
        do_cmd systemctl disable --now node_exporter
    fi
fi
if [[ -f /etc/systemd/system/node_exporter.service ]]; then
    do_cmd rm -f /etc/systemd/system/node_exporter.service
    if command -v systemctl >/dev/null 2>&1; then
        do_cmd systemctl daemon-reload
    else
        log "未检测到 systemctl，跳过 daemon-reload（请确认本机使用 systemd）"
    fi
fi
if [[ -f /usr/local/bin/node_exporter ]]; then
    do_cmd rm -f /usr/local/bin/node_exporter
fi
if [[ -f /etc/cron.d/monitoring-cert-expiry ]]; then
    do_cmd rm -f /etc/cron.d/monitoring-cert-expiry
fi

# 阶段一自己创建的探活组件（只删记录在 created-by-phase1.list 里的；原有组件不动）
if [[ -f "$CREATED_LIST" ]]; then
    while IFS= read -r cline || [[ -n "$cline" ]]; do
        [[ -z "$cline" || "$cline" == \#* ]] && continue
        case "$cline" in
            /etc/cron.d/monitoring-probe|/usr/local/sbin/probe-monitoring.sh|/etc/monitoring-probe/dingtalk)
                if [[ -e "$cline" ]]; then
                    if [[ $DRY_RUN -eq 1 ]]; then
                        plan "删除阶段一创建的组件 $cline"
                    else
                        rm -f "$cline" || die "删除失败：$cline"
                        log "阶段一创建的组件已清理：$cline"
                    fi
                fi
                ;;
            *)
                warn "跳过不在允许清单内的记录（不删除）：$cline"
                ;;
        esac
    done < "$CREATED_LIST"
    if [[ $DRY_RUN -eq 0 ]]; then
        if [[ -d /etc/monitoring-probe ]]; then
            if rmdir /etc/monitoring-probe 2>/dev/null; then
                log "已删除空目录：/etc/monitoring-probe"
            else
                log "目录非空，保留：/etc/monitoring-probe"
            fi
        fi
        rm -f "$CREATED_LIST"
    else
        plan "删除阶段一创建清单 $CREATED_LIST"
    fi
else
    log "未发现阶段一创建清单 $CREATED_LIST：不删除探活脚本/钉钉配置（可能是阶段一之前就存在的组件）"
fi
log "node_exporter 与阶段一 cron 清理完成（若本机原本未安装则自动跳过）"

# ---------------------------------------------------------------------------
# 6. 阶段一配置、证书、数据
# ---------------------------------------------------------------------------
echo
echo "--- 6/7 阶段一配置/证书/数据 ---"
if [[ -d "$MONITOR_DIR" ]]; then
    for item in .env .env.example docker-compose.yml prometheus alertmanager blackbox dingtalk grafana nginx secrets; do
        if [[ -e "$MONITOR_DIR/$item" ]]; then
            do_cmd rm -rf "$MONITOR_DIR/$item"
        fi
    done
fi
if [[ $KEEP_CERTS -eq 0 ]]; then
    [[ -d /etc/monitoring-tls ]] && do_cmd rm -rf /etc/monitoring-tls
    [[ -d "$MONITOR_DIR/tls" ]] && do_cmd rm -rf "$MONITOR_DIR/tls"
else
    log "按 --keep-certs 保留 /etc/monitoring-tls 与 /opt/monitoring/tls"
fi
# /etc/monitoring-openresty 是阶段一 OpenResty 配置/htpasswd，不属于证书：始终清理（已备份）
if [[ -d /etc/monitoring-openresty ]]; then
    do_cmd rm -rf /etc/monitoring-openresty
fi
if [[ $PURGE_DATA -eq 1 ]]; then
    [[ -d "$MONITOR_DIR/data" ]] && do_cmd rm -rf "$MONITOR_DIR/data"
    [[ -d /var/lib/node_exporter ]] && do_cmd rm -rf /var/lib/node_exporter
    if [[ -d "$MONITOR_DIR" ]]; then
        if [[ $DRY_RUN -eq 1 ]]; then
            plan "rmdir $MONITOR_DIR（若非空则保留）"
        else
            if rmdir "$MONITOR_DIR" 2>/dev/null; then
                log "已删除空目录：$MONITOR_DIR"
            else
                log "目录非空，保留：$MONITOR_DIR"
            fi
        fi
    fi
else
    log "默认保留监控数据：$MONITOR_DIR/data（需要删除请加 --purge-data）"
fi
if [[ $KEEP_UFW_RULES -eq 0 && -d "$PHASE1_STATE_DIR" ]]; then
    if [[ $DRY_RUN -eq 1 ]]; then
        plan "rmdir $PHASE1_STATE_DIR（若非空则保留）"
    else
        if rmdir "$PHASE1_STATE_DIR" 2>/dev/null; then
            log "已删除空目录：$PHASE1_STATE_DIR"
        else
            log "目录非空，保留：$PHASE1_STATE_DIR"
        fi
    fi
fi
log "备份目录保留未删：$BACKUP_DIR（本次卸载备份在 $UNINSTALL_BACKUP，600）"

# ---------------------------------------------------------------------------
# 7. 汇总
# ---------------------------------------------------------------------------
echo
echo "--- 7/7 汇总 ---"
if [[ $DRY_RUN -eq 1 ]]; then
    log "DRY-RUN 完成：未修改任何文件/容器/防火墙"
else
    log "阶段一监控组件卸载完成；仅阶段一记录过的 ufw 规则（如未加 --keep-ufw-rules）与 nat POSTROUTING 排除规则被删除，原系统其他防火墙规则/开关/默认策略未改动"
    if command -v ufw >/dev/null 2>&1; then
        log "可执行 'ufw status verbose' 自行核对原系统规则；本脚本未执行任何 ufw enable/disable/reset/default"
    fi
fi

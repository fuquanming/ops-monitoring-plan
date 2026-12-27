#!/usr/bin/env bash
# =============================================================================
# 监控安全阶段一 · 公共函数库（被 deploy/openresty、deploy/certs 脚本 source）
# 只放通用工具：日志/变量校验/模板渲染/备份；不放环境 IP/端口等事实
# 注意：不在此文件里 set -e，避免影响 check-security.sh 等允许失败探测的脚本
# =============================================================================

log()  { printf '[%s] %s\n' "$(date '+%F %T')" "$*" >&2; }
warn() { printf '[%s] WARN: %s\n' "$(date '+%F %T')" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "$(date '+%F %T')" "$*" >&2; exit 1; }

require_cmd() {
    local c
    for c in "$@"; do
        command -v "$c" >/dev/null 2>&1 || die "缺少命令：$c（请先由运维/用户安装该软件；本脚本不会自动安装）"
    done
}

# require_cmd_hint <cmd> <安装提示>
require_cmd_hint() {
    local c="$1" hint="${2:-}"
    command -v "$c" >/dev/null 2>&1 || \
        die "缺少命令：$c。${hint:-请先由运维/用户安装该软件；本脚本不会自动安装。}"
}

# OpenResty 必须由用户/运维在宿主机预装；脚本只生成/校验配置，不自动安装软件
require_openresty() {
    if ! command -v openresty >/dev/null 2>&1; then
        die "未检测到宿主机 OpenResty（command -v openresty 失败）。本脚本只配置 OpenResty，不会自动安装软件：请先按现场软件源安装固定版本（宿主机包，不是 Docker 容器），确认 openresty -t 与 systemd 服务可用后再重跑。"
    fi
}

# 阶段一 ufw 规则记录文件：只记录本工具新增的监控专用 allow 规则；
# 绝不执行 ufw enable/disable/reset/default，也不删除非本文件记录的规则。
PHASE1_UFW_STATE="${PHASE1_UFW_STATE:-/etc/monitoring-phase1/ufw-rules.list}"

# ufw_allow_once <来源IP或CIDR> <端口>
# 注意：只有显式传入 --apply-ufw 才会走到这里；任何失败都会停止（绝不静默跳过）。
ufw_allow_once() {
    local src="$1" port="$2" rule out st
    [[ "$src" =~ ^[0-9A-Fa-f:.]+(/[0-9]{1,2})?$ ]] || die "ufw_allow_once 非法来源：$src"
    [[ "$port" =~ ^[0-9]{1,5}$ && "$port" -ge 1 && "$port" -le 65535 ]] || die "ufw_allow_once 非法端口：$port"
    rule="allow from ${src} to any port ${port} proto tcp"
    if ! command -v ufw >/dev/null 2>&1; then
        die "未安装 ufw：无法添加监控专用防火墙规则「$rule」。请先安装/启用 ufw 后重试，或不要加 --apply-ufw（由运维按 docs/02 手工放行）。"
    fi
    st="$(ufw status 2>&1 || true)"
    if ! grep -q '^Status: active' <<< "$st"; then
        die "ufw 未启用（inactive）：本脚本不会修改 ufw 开关/默认策略。请先确认防火墙状态，或不要加 --apply-ufw（由运维按 docs/02 手工放行）：$rule"
    fi
    out="$(ufw allow from "$src" to any port "$port" proto tcp 2>&1 || true)"
    if grep -qi 'Skipping adding existing rule' <<< "$out"; then
        log "ufw 规则已存在（原系统规则，不改动、不记录到卸载清单）：$rule"
        return 0
    fi
    if grep -qiE 'ERROR|Invalid|Bad' <<< "$out" || [[ -z "$out" ]]; then
        die "ufw 添加监控规则失败：$rule；输出：$out"
    fi
    mkdir -p "$(dirname "$PHASE1_UFW_STATE")"
    if [[ ! -f "$PHASE1_UFW_STATE" ]]; then
        : > "$PHASE1_UFW_STATE"
        chmod 600 "$PHASE1_UFW_STATE"
    fi
    if ! grep -qxF "$rule" "$PHASE1_UFW_STATE"; then
        printf '%s\n' "$rule" >> "$PHASE1_UFW_STATE"
    fi
    log "已添加并记录监控专用 ufw 规则：$rule（未修改 ufw 默认策略/开关；卸载只删除本记录文件中的规则）"
}

require_root() {
    [[ ${EUID:-$(id -u)} -eq 0 ]] || die "需要 root（sudo bash $0 ...）"
}

load_env_file() {
    local f="$1"
    [[ -f "$f" ]] || die "变量文件不存在：$f"
    set -a
    # shellcheck disable=SC1090
    source "$f"
    set +a
}

req_var() {
    local n v
    for n in "$@"; do
        v="${!n:-}"
        [[ -n "$v" ]] || die "变量未设置或为空：$n（检查 inventory env 文件）"
    done
}

# render_template <tpl> <out> "VAR=value" ...
# 占位符格式 @@VAR@@；只做变量替换，不做 shell 求值
render_template() {
    local tpl="$1" out="$2"; shift 2
    local content k v kv
    [[ -f "$tpl" ]] || die "模板不存在：$tpl"
    content="$(cat "$tpl")"
    for kv in "$@"; do
        k="${kv%%=*}"
        v="${kv#*=}"
        content="${content//@@${k}@@/$v}"
    done
    if grep -q '@@[A-Za-z_][A-Za-z0-9_]*@@' <<< "$content"; then
        die "模板仍有未替换占位符：$(grep -o '@@[A-Za-z_][A-Za-z0-9_]*@@' <<< "$content" | sort -u | tr '\n' ' ')"
    fi
    printf '%s\n' "$content" > "$out"
}

backup_file() {
    local f="$1" bdir="$2" dest
    [[ -e "$f" ]] || return 0
    mkdir -p "$bdir"
    dest="$bdir/$(basename "$f").$(date +%Y%m%d-%H%M%S).bak"
    cp -a "$f" "$dest"
    printf '%s\n' "$dest"
}

# 在 JSON/配置里安全判断：仅允许校验过的环境变量用于 sed/模板替换（模板渲染本身不执行）
validate_safe_value() {
    local name="$1" value="$2"
    [[ "$value" =~ ^[A-Za-z0-9._:/,@+-]+$ ]] || die "$name 含非法字符：$value"
}

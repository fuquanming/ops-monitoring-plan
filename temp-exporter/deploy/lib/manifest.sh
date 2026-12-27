# shellcheck shell=bash
# =============================================================================
# 安装清单（“购物小票”）：安装时记录每个创建物，卸载时按清单精确删除
# 格式：type|path|extra
#   file|/opt/monitoring/etc/openresty/monitoring-9443.conf|
#   symlink|/etc/cron.d/monitoring-cert-expiry|/opt/monitoring/etc/cron.d/monitoring-cert-expiry
#   dir|/opt/monitoring/data/prometheus|
#   user|node_exporter|       group|node_exporter|
#   ufw|allow from 192.168.1.3 to any port 9443 proto tcp|
#   iptables|nat POSTROUTING -s 172.31.240.0/24 -d 172.31.240.0/24 -j ACCEPT|
#   docker-image|prom/prometheus:v2.53.1|
#   docker-network|monitoring|created
#   systemd-unit|node_exporter.service|   cron|monitoring-cert-expiry|
# =============================================================================
manifest_init() {
    [[ "$P1_DRY_RUN" == "1" ]] && return 0
    mkdir -p "$P1_STATE" || die "创建状态目录失败：$P1_STATE" "ls -ld $P1_ROOT"
    chmod 700 "$P1_STATE" 2>/dev/null || true
    if [[ ! -f "$P1_MANIFEST" ]]; then : > "$P1_MANIFEST"; chmod 600 "$P1_MANIFEST"; fi
}
manifest_add() {
    local type="$1" path="$2" extra="${3:-}" line
    line="${type}|${path}|${extra}"
    [[ "$P1_DRY_RUN" == "1" ]] && return 0
    manifest_init
    if ! grep -qxF -- "$line" "$P1_MANIFEST" 2>/dev/null; then
        printf '%s\n' "$line" >> "$P1_MANIFEST"
    fi
}
manifest_has() {
    local line="$1"
    [[ -f "$P1_MANIFEST" ]] && grep -qxF -- "$line" "$P1_MANIFEST" 2>/dev/null
}
manifest_entries() { # manifest_entries <type>
    local type="$1"
    [[ -f "$P1_MANIFEST" ]] || return 0
    awk -F'|' -v t="$type" '$1==t{print $2}' "$P1_MANIFEST" 2>/dev/null || true
}
manifest_entries_extra() { # manifest_entries_extra <type>
    local type="$1"
    [[ -f "$P1_MANIFEST" ]] || return 0
    awk -F'|' -v t="$type" '$1==t{print $2"|"$3}' "$P1_MANIFEST" 2>/dev/null || true
}

manifest_remove() { # manifest_remove <完整行>：删除 manifest 中指定记录（用于 IP 变更后移除旧 ufw 规则记录）
    local line="$1" tmp
    [[ "$P1_DRY_RUN" == "1" ]] && return 0
    [[ -f "$P1_MANIFEST" ]] || return 0
    tmp="$(mktemp "$(dirname "$P1_MANIFEST")/.manifest.XXXXXX")" || die "创建临时清单失败：$P1_STATE" "ls -ld $P1_STATE"
    chmod 600 "$tmp" 2>/dev/null || true
    awk -v l="$line" '$0 != l' "$P1_MANIFEST" > "$tmp" || { rm -f "$tmp"; die "生成新清单失败：$P1_MANIFEST" "ls -l $P1_MANIFEST"; }
    mv -f "$tmp" "$P1_MANIFEST" || { rm -f "$tmp"; die "替换清单失败：$P1_MANIFEST" "ls -l $P1_MANIFEST"; }
}

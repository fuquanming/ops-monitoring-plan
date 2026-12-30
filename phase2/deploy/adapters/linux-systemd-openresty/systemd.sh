# shellcheck shell=bash
# =============================================================================
# Linux 适配层：systemd（M2-3 批 1，A 组 9 函数）
# 契约：2026.12.27.M2-1.md §2.2 A 组；设计：M2-3-实施设计.md §3.1 / §3.1-a~c
#
# 约定（三条，逐条有实测依据）：
#   1. 查询类：成功 0 + stdout 单值；无法判定 2；**不用 1**。is_enabled 认六态
#      （enabled/enabled-runtime/linked/disabled/static/masked，G4 审计 P2-4 扩白名单，
#      取代 Q1 原四态裁决），其余取值一律 2，不折叠成布尔。
#   2. 变更类：原样返回底层 rc，不折叠成 0/1（M2-1 §2.1 第 2 条）。
#   3. **以 stdout 为状态源，不得用 rc 判否定**：真实 is-active/is-enabled 对
#      inactive/disabled/masked 均回非 0 但 stdout 有值（记录 §2.5/§2.6 实测，
#      systemd 249 与 255 逐态一致）。
#
# 不 die、不 exit、不打印进度文案；诊断丢弃（调用方负责用户可见输出）。
# =============================================================================

# systemd 是否可用：0=可用；1=无 systemctl
linux_systemd_available() {
    command -v systemctl >/dev/null 2>&1
}

# 服务运行态：0 + active|inactive|failed|unknown；2=无法判定
linux_systemd_is_active() {
    local unit="${1:-}" out=""
    [[ -n "$unit" ]] || return 2
    out="$(systemctl is-active "$unit" 2>/dev/null)" || true
    case "$out" in
        active|inactive|failed|unknown) printf '%s\n' "$out"; return 0 ;;
        *) return 2 ;;
    esac
}

# 服务启用态：0 + enabled|enabled-runtime|linked|disabled|static|masked；2=无法判定
# 白名单仍封闭（六态）：masked-runtime/not-found/indirect/generated 等一律 2。
# P2-4（G4 审计裁定，2026-12-30）：enabled-runtime 与 linked 在 systemd 语义上
#   都表示「该单元处于启用态」。原四态把它们折叠成 2，令调用方谓词返回 2、
#   SERVICE_WAS_ENABLED 恒 0，于是安装失败回滚后不恢复原有启用态（状态丢失）。
linux_systemd_is_enabled() {
    local unit="${1:-}" out=""
    [[ -n "$unit" ]] || return 2
    out="$(systemctl is-enabled "$unit" 2>/dev/null)" || true
    case "$out" in
        enabled|enabled-runtime|linked|disabled|static|masked) printf '%s\n' "$out"; return 0 ;;
        *) return 2 ;;
    esac
}

# unit 片段路径：0 + 路径（空串＝未加载）；2=查询失败
linux_systemd_fragment_path() {
    local unit="${1:-}" out=""
    [[ -n "$unit" ]] || return 2
    out="$(systemctl show -p FragmentPath --value "$unit" 2>/dev/null)" || return 2
    printf '%s\n' "$out"
}

# 变更类：原样透传 rc
linux_systemd_daemon_reload() {
    systemctl daemon-reload
}

linux_systemd_enable() {
    local unit="${1:-}"
    [[ -n "$unit" ]] || return 2
    systemctl enable "$unit" >/dev/null 2>&1
}

linux_systemd_restart() {
    local unit="${1:-}"
    [[ -n "$unit" ]] || return 2
    systemctl restart "$unit"
}

# disable --now 必须一次调用，不得拆成 disable + stop（M2-1 §2.2 冻结）
linux_systemd_disable_now() {
    local unit="${1:-}"
    [[ -n "$unit" ]] || return 2
    systemctl disable --now "$unit" >/dev/null 2>&1
}

linux_systemd_reload() {
    local unit="${1:-}"
    [[ -n "$unit" ]] || return 2
    systemctl reload "$unit"
}

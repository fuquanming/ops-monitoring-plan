# shellcheck shell=bash
# =============================================================================
# Linux 适配层：OpenResty（M2-3 批 5，E 组 3 函数）
# 契约：2026.12.27.M2-1.md §2.1（通用规则）/ §2.6（E 组）；实施设计 §3.5 / §4.3
#
# 约定（逐条对应冻结条款，改任一条都要同步 M2-1 §2.6）：
#   1. 不 die、不 exit（§2.1 第 1 条）；诊断走 stderr，stdout 只放值。
#   2. detect_conf_dir 的三候选顺序冻结：OPENRESTY_CONF_DIR → DEFAULT → ALT。
#      命中第一个「非空且是目录」的候选即返回；一个都不命中 → 1，不给兜底路径。
#   3. reload 语义冻结（M2-1:381）：systemd 管的 openresty 处于 active 时优先
#      systemctl reload，失败再试 openresty -s reload；两路都失败 → 1。
#      不得新增「systemd 不可用就跳过」的宽松分支——跳过会让「配置没生效」
#      被当成成功。
#   4. test 与 reload 分离（配置校验通过 ≠ reload 成功）。test 是执行类：
#      原始 rc 原样透传，命令缺失时就是 shell 的 127（M2-1:383 已定案），
#      不折叠成 0（当成功）也不折叠成 2（那是查询类的「无法判定」码）。
#   5. 本文件依赖 systemd.sh 的 linux_systemd_is_active / linux_systemd_reload，
#      入口必须先加载 systemd.sh 再加载本文件（§2.1 冻结的加载顺序）。
# =============================================================================

# 检测 OpenResty 配置目录：0 + stdout 一行目录；三个候选都不存在 → 1
linux_openresty_detect_conf_dir() {
    local d=""
    for d in "${OPENRESTY_CONF_DIR:-}" "${P1_OPENRESTY_CONF_DIR_DEFAULT:-}" "${P1_OPENRESTY_CONF_DIR_ALT:-}"; do
        if [[ -n "$d" && -d "$d" ]]; then
            printf '%s\n' "$d"
            return 0
        fi
    done
    return 1
}

# 校验 OpenResty 配置：原样返回 openresty -t 的 rc（缺失命令 → 127）
# stdout 保持空（执行类不产出值）；-t 的诊断信息留在 stderr，便于排查
linux_openresty_test() {
    openresty -t 1>/dev/null
}

# 重载 OpenResty：0 = 某一路成功；1 = 两路都失败
#   第一路：systemd 管的 openresty active → systemctl reload（失败不 return，继续回落）
#   第二路：openresty -s reload（命令不存在 → 1）
linux_openresty_reload() {
    local state=""
    if command -v systemctl >/dev/null 2>&1; then
        # linux_systemd_is_active 回 0 + 状态词；无法判定（2）时按「未知」处理，只回落不报错
        state="$(linux_systemd_is_active openresty 2>/dev/null)" || state=""
        if [[ "$state" == "active" ]]; then
            linux_systemd_reload openresty 2>/dev/null && return 0
        fi
    fi
    command -v openresty >/dev/null 2>&1 || return 1
    openresty -s reload >/dev/null 2>&1 && return 0
    return 1
}

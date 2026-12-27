# shellcheck shell=bash
# =============================================================================
# 证据记录：每次操作把关键命令输出/校验结果写入 evidence 文件，便于排障与修复
# 注意：过滤常见凭据关键字，避免证据文件泄露明文口令/token
# =============================================================================
evidence_add() {
    local title="$1" body="${2:-}"
    [[ "${P1_DRY_RUN:-0}" == "1" ]] && return 0
    [[ -z "${P1_EVIDENCE_FILE:-}" ]] && return 0
    [[ -f "$P1_EVIDENCE_FILE" ]] || return 0
    {
        printf '\n===== %s =====\n' "$title"
        printf '%s\n' "$body" | grep -viE '(password|passwd|secret|token|access_token|sign=|authorization|PRIVATE KEY)' | head -n 80
    } >> "$P1_EVIDENCE_FILE" 2>/dev/null || true
}
evidence_ok()   { evidence_add "OK: $*" ""; }
evidence_fail() { evidence_add "FAIL: $*" "${2:-}"; }

evidence_add_file() { # evidence_add_file <title> <file>：追加完整文件内容（仍过滤凭据关键字，不截断行数）
    local title="$1" file="$2"
    [[ "${P1_DRY_RUN:-0}" == "1" ]] && return 0
    [[ -z "${P1_EVIDENCE_FILE:-}" || ! -f "${P1_EVIDENCE_FILE:-}" ]] && return 0
    [[ -f "$file" ]] || return 0
    {
        printf '\n===== %s（%s） =====\n' "$title" "$file"
        grep -viE '(password|passwd|secret|token|access_token|sign=|authorization|PRIVATE KEY)' "$file" || true
    } >> "$P1_EVIDENCE_FILE" 2>/dev/null || true
}

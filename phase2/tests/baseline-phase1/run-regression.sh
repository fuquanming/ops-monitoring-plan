#!/usr/bin/env bash
# =============================================================================
# Phase 2 回归测试入口
# 用法：
#   bash tests/baseline-phase1/run-regression.sh              # 跑全部用例
#   bash tests/baseline-phase1/run-regression.sh 01 03        # 只跑名称包含指定关键字的用例
# 说明：
#   - 只读调用 phase1/ 脚本；所有写入都发生在临时目录/临时副本中；
#   - 不依赖真实 systemd/OpenResty/Docker/root；
#   - 完成后清理临时目录，不修改 phase1/ 与生产环境。
# =============================================================================
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CASES_DIR="$SCRIPT_DIR/cases"

FILTERS=("$@")
case_selected() {
    local name="$1" f
    [[ ${#FILTERS[@]} -eq 0 ]] && return 0
    for f in "${FILTERS[@]}"; do
        [[ "$name" == *"$f"* ]] && return 0
    done
    return 1
}

printf '==============================================================\n'
printf ' Phase 2 回归测试基线（只读调用 phase1）\n'
printf ' phase1 路径：%s\n' "${PHASE1_DIR:-$SCRIPT_DIR/../../../phase1}"
printf '==============================================================\n'

total=0
failed=0
for case_file in "$CASES_DIR"/*.sh; do
    [[ -f "$case_file" ]] || continue
    case_name="$(basename "$case_file" .sh)"
    case_selected "$case_name" || continue
    total=$((total + 1))
    printf '%s\n' '--------------------------------------------------------------'
    printf '运行用例：%s\n' "$case_name"
    printf '%s\n' '--------------------------------------------------------------'
    if bash "$case_file"; then
        :
    else
        failed=$((failed + 1))
        printf '[用例失败] %s\n' "$case_name" >&2
    fi
done

printf '\n==============================================================\n'
if [[ $total -eq 0 ]]; then
    printf ' 未匹配到任何测试用例\n'
    printf '==============================================================\n'
    exit 1
fi
if [[ $failed -eq 0 ]]; then
    printf ' 回归测试全部通过：%d/%d 个用例\n' "$total" "$total"
    printf '==============================================================\n'
    exit 0
fi
printf ' 回归测试存在失败：%d/%d 个用例失败\n' "$failed" "$total" >&2
printf '==============================================================\n'
exit 1

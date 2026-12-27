#!/usr/bin/env bash
# Phase 2 平台/模块测试入口（不依赖额外语言运行时）
# 用法：bash tests/run-tests.sh
set -uo pipefail
unset -f rm rmdir 2>/dev/null || true
unset BASH_ENV 2>/dev/null || true
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PHASE2_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)"
DEPLOY="$PHASE2_DIR/deploy"

cleanup_leftovers() {
    rm -rf "$SCRIPT_DIR/.tmp" "$SCRIPT_DIR"/.tar-test.* "$SCRIPT_DIR"/.test-tmp.* \
        "$SCRIPT_DIR/baseline-phase1/.tmp" 2>/dev/null || true
}
cleanup_leftovers
trap cleanup_leftovers EXIT

total=0
failed=0
run_group() {
    local name="$1"; shift
    total=$((total + 1))
    printf '\n==============================================================\n'
    printf '测试组：%s\n' "$name"
    printf '==============================================================\n'
    if "$@"; then
        printf '[测试组通过] %s\n' "$name"
    else
        failed=$((failed + 1))
        printf '[测试组失败] %s\n' "$name" >&2
    fi
}

echo "== 语法检查（deploy/ 与 tests/） =="
syntax_ok=1
while IFS= read -r f; do
    if ! bash -n "$f"; then
        echo "[FAIL] bash -n $f" >&2
        syntax_ok=0
    fi
done < <(find "$DEPLOY" "$SCRIPT_DIR" \( -name '.tmp' -o -name '.tar-test.*' -o -name '.test-tmp.*' -o -name 'baseline-phase1' \) -prune -o -type f -name '*.sh' -print | sort)
if [[ $syntax_ok -eq 1 ]]; then
    echo "[PASS] 所有 .sh 语法通过"
else
    exit 1
fi

run_group "platform-safety（无依赖语言/CWD/dry-run/模式/探测）" bash "$SCRIPT_DIR/test-platform-safety.sh"
run_group "online-install（自动探测在线安装/SHA256）" bash "$SCRIPT_DIR/test-online-install.sh"
run_group "manifest（混合/根目录/损坏/缺函数）" bash "$SCRIPT_DIR/test-manifest.sh"
run_group "tar-safety（纯 Bash + GNU tar）" bash "$SCRIPT_DIR/test-tar-safety.sh"
run_group "signals（INT/TERM/HUP 回滚）" bash "$SCRIPT_DIR/test-signals.sh"
run_group "exporter-framework（28 项行为）" bash "$SCRIPT_DIR/test-exporter-framework.sh"
run_group "rollback-failures（exit 3 失败注入）" bash "$SCRIPT_DIR/test-rollback-failures.sh"

printf '\n==============================================================\n'
if [[ $failed -eq 0 ]]; then
    printf '全部测试组通过：%d/%d\n' "$total" "$total"
    printf '提示：phase1 原始 82 项基线请另跑 bash tests/baseline-phase1/run-regression.sh\n'
    printf '==============================================================\n'
    exit 0
fi
printf '存在失败测试组：%d/%d 失败\n' "$failed" "$total" >&2
printf '==============================================================\n'
exit 1

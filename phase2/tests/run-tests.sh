#!/usr/bin/env bash
# M2 平台/模块测试入口（不依赖额外语言运行时）
# 用法：bash tests/run-tests.sh
set -uo pipefail
unset -f rm rmdir 2>/dev/null || true
unset BASH_ENV 2>/dev/null || true
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PHASE2_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)"
DEPLOY="$PHASE2_DIR/deploy"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/lib/workroot.sh"

WORKROOT_CANON="$(workroot_require)" || exit $?
workroot_lock || exit $?
trap on_suite_exit EXIT

# 启动清理：只处理「上一轮留下、已批准删除」的目录；不做任何「本轮退出时清理」
workroot_cleanup_leftovers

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

# 既有页脚的提取：十一组汇总（含 M3-3-C 只读资源计划测试组）
#   + 启动清理告警数 + 证据位置提示
print_footer() {
    printf '\n==============================================================\n'
    printf '失败现场保留在 phase2/tests/.evidence/\n'
    printf '需要保留成功现场：PHASE2_TEST_KEEP=1\n'
    if (( ${STARTUP_CLEAN_WARN:-0} > 0 )); then
        printf '启动清理告警：%d 项（见上方 [告警]）\n' "$STARTUP_CLEAN_WARN"
    else
        printf '启动清理：无告警\n'
    fi
    if [[ $failed -eq 0 ]]; then
        printf '全部测试组通过：%d/%d\n' "$total" "$total"
        printf '提示：phase1 原始 82 项基线请另跑 bash tests/baseline-phase1/run-regression.sh\n'
    else
        printf '存在失败测试组：%d/%d 失败\n' "$failed" "$total"
    fi
    printf '==============================================================\n'
}

# 套件退出：只释放锁 + 打页脚；不调用任何清理函数，失败也不覆盖 rc
on_suite_exit() {
    local rc=$?
    if ! workroot_unlock; then
        printf '[告警] 锁释放失败，下次运行可能返回 31；确认无并发后人工删除锁目录\n' >&2
    fi
    print_footer
    exit "$rc"
}

echo "== 语法检查（deploy/ 与 tests/） =="
syntax_ok=1
while IFS= read -r f; do
    if ! bash -n "$f"; then
        echo "[FAIL] bash -n $f" >&2
        syntax_ok=0
    fi
done < <(find "$DEPLOY" "$SCRIPT_DIR" \( -name '.tmp' -o -name '.tar-test.*' -o -name '.test-tmp.*' -o -name 'baseline-phase1' -o -name '.evidence' \) -prune -o -type f -name '*.sh' -print | sort)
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
# exporter-framework fixtures deliberately exercise real chown; on hosted CI the
# suite itself remains unprivileged, while this one isolated group may opt into root.
if [[ "${PHASE2_TEST_EXPORTER_AS_ROOT:-0}" == "1" ]]; then
    run_group "exporter-framework（N-T1…N-T75 + 平台用例；仅此组提权）" \
        sudo --preserve-env=PHASE2_TEST_WORKROOT bash "$SCRIPT_DIR/test-exporter-framework.sh"
else
    run_group "exporter-framework（N-T1…N-T75 + 平台用例）" bash "$SCRIPT_DIR/test-exporter-framework.sh"
fi
run_group "resource-docker-types（R-123…R-125 声明解析）" bash "$SCRIPT_DIR/test-resource-docker-types.sh"
run_group "rollback-failures（exit 3 失败注入）" bash "$SCRIPT_DIR/test-rollback-failures.sh"
run_group "ledger（M3-3-A 账本层：R-103/109/110/115/118/119）" bash "$SCRIPT_DIR/test-ledger.sh"
run_group "docker-adapter（M3-3-B 适配器：R-117/T-07/T-08/三态探测）" bash "$SCRIPT_DIR/test-docker-adapter.sh"
run_group "resource-exec（M3-3-C 计划/apply/rollback/teardown/status）" bash "$SCRIPT_DIR/test-resource-exec.sh"

if [[ $failed -eq 0 ]]; then
    exit 0
fi
exit 1

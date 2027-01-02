#!/usr/bin/env bash
# shellcheck shell=bash
# =============================================================================
# 用途：验证 M3-3-C 资源执行层的只读计划与 AFTER 拓扑排序。
# 参数：无。
# 退出码：0=全部断言通过；1=至少一项失败；初始化失败返回非 0。
# 依赖：Bash、仓库 test-helpers.sh、GNU coreutils/findutils、grep、realpath。
#       只运行隔离 fixture，不调用 Docker，不写账本或 manifest。
# =============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# 本组使用独立工作根，避免被其他测试组遗留的 pending 凭据污染清理判定。
TEST_PRIVATE_WORKROOT="$SCRIPT_DIR/.tmp/resource-exec-workroot"
if ! mkdir -m 700 -p "$TEST_PRIVATE_WORKROOT" || ! chmod 700 "$TEST_PRIVATE_WORKROOT"; then
    printf "[失败] 无法准备独立测试工作根：%s\n" "$TEST_PRIVATE_WORKROOT" >&2
    exit 1
fi
export PHASE2_TEST_WORKROOT="$TEST_PRIVATE_WORKROOT"
source "$SCRIPT_DIR/lib/test-helpers.sh"
if ! new_workspace; then
    printf '[失败] 无法创建受管测试工作区；检查 tests/.tmp 与工作根权限\n' >&2
    exit 1
fi

WORK="$TEST_WORKSPACE"
DEPLOY_COPY="$WORK/deploy-copy"
ROOT="$WORK/install-root"
MODULE="$WORK/module"
PROBE="$WORK/resource-plan-probe.sh"
if ! prepare_phase2_test_copy "$DEPLOY_COPY" "$WORK/support"; then
    printf '[失败] 无法准备 deploy 测试副本；检查测试辅助函数与工作区\n' >&2
    exit 1
fi
mkdir -p "$ROOT" "$MODULE"
cat > "$MODULE/module.conf" <<'MODULE_CONF'
SERVICE_NAME="test_exporter"
SERVICE_USER="test_exporter"
SERVICE_GROUP="test_exporter"
MODULE_CONF

cat > "$PROBE" <<'PROBE_SCRIPT'
#!/usr/bin/env bash
set -uo pipefail
DEPLOY="$1"
export P1_ROOT="$2"
MODULE="$3"
source "$DEPLOY/lib/paths.sh" || exit 90
source "$DEPLOY/lib/lib.sh" || exit 91
source "$DEPLOY/lib/allowlist.sh" || exit 92
source "$DEPLOY/modules/exporter-framework/lib/manifest-validation.sh" || exit 93
source "$DEPLOY/lib/resources.sh" || exit 94
source "$DEPLOY/lib/resource-exec.sh" || exit 95
rx_plan "$MODULE" test_module
exit $?
PROBE_SCRIPT

run_plan() {
    local label="$1" expected_rc="$2" output rc
    output="$(bash "$PROBE" "$DEPLOY_COPY" "$ROOT" "$MODULE" 2>&1)"
    rc=$?
    printf '[执行] %s（退出码 %s）\n%s\n' "$label" "$rc" "$output"
    if [[ "$rc" -eq "$expected_rc" ]]; then
        pass "$label（rc=$rc）"
    else
        fail "$label（期望 rc=$expected_rc，实际 rc=$rc）：$output"
    fi
    PLAN_OUTPUT="$output"
    PLAN_RC="$rc"
}

printf '== C-RX-01：AFTER 依赖按稳定拓扑顺序输出 ==\n'
IMAGE_DIGEST="sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
IMAGE_REF="registry.example/team/prometheus@$IMAGE_DIGEST"
cat > "$MODULE/resources.conf" <<EOF
child_img|docker-image|$IMAGE_REF|-|ensure|keep|base_net
base_net|docker-network|monitoring|-|create|exact|-
EOF
run_plan "C-RX-01 反向声明依赖仍先输出 base_net" 0
base_line="$(printf '%s\n' "$PLAN_OUTPUT" | grep -n 'id=base_net ' | head -1 | cut -d: -f1)"
child_line="$(printf '%s\n' "$PLAN_OUTPUT" | grep -n 'id=child_img ' | head -1 | cut -d: -f1)"
if [[ -n "$base_line" && -n "$child_line" && "$base_line" -lt "$child_line" ]]; then
    pass "C-RX-01 base_net 在 child_img 之前执行"
else
    fail "C-RX-01 拓扑顺序错误（base=$base_line child=$child_line）"
fi
if [[ ! -e "$ROOT/state" && ! -e "$ROOT/manifest.list" && ! -e "$WORK/docker_calls.log" ]]; then
    pass "C-RX-01 计划阶段没有创建 state/manifest，也没有 Docker 调用日志"
else
    fail "C-RX-01 只读计划产生了副作用"
fi

printf '\n== C-RX-02：循环依赖 fail-closed ==\n'
cat > "$MODULE/resources.conf" <<'CYCLE'
cycle_a|docker-network|net-a|-|create|exact|cycle_b
cycle_b|docker-network|net-b|-|create|exact|cycle_a
CYCLE
run_plan "C-RX-02 循环依赖返回 3" 3

printf '\n== C-RX-03：缺失依赖 fail-closed ==\n'
cat > "$MODULE/resources.conf" <<'MISSING'
child_img|docker-image|registry.example/team/prometheus@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa|-|ensure|keep|missing_resource
MISSING
run_plan "C-RX-03 AFTER 指向不存在资源返回 3" 3

printf '\n== C-RX-04：资源声明缺失返回 5 ==\n'
rm -f -- "$MODULE/resources.conf"
run_plan "C-RX-04 缺失 resources.conf 返回 5" 5

finish_case "resource-exec"

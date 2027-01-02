#!/usr/bin/env bash
# shellcheck shell=bash
# =============================================================================
# 用途：验证 docker-image / docker-network 经 resources_load 的完整声明校验链。
# 参数：无。
# 退出码：0=全部断言通过；1=至少一项失败；环境初始化失败时返回非 0。
# 依赖：bash、GNU coreutils/findutils、grep、sed、realpath，以及仓库现有
#       phase2 Bash 测试辅助库；不调用真实 Docker。
# =============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/lib/test-helpers.sh"

if ! new_workspace; then
    printf '[失败] 无法创建受管测试工作区；检查 tests/.tmp 与工作根权限\n' >&2
    exit 1
fi

WORK="$TEST_WORKSPACE"
DEPLOY_COPY="$WORK/deploy-copy"
ROOT="$WORK/install-root"
MODULE="$WORK/module"
PROBE="$WORK/resources-probe.sh"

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
# 用途：在独立子进程中装载生产校验库并调用 resources_load。
# 参数：$1=deploy 副本；$2=安装根；$3=模块目录。
# 退出码：透传 resources_load 返回码；库内 die 会直接返回非 0。
set -uo pipefail
DEPLOY="$1"
export P1_ROOT="$2"

source "$DEPLOY/lib/paths.sh" || exit 90
source "$DEPLOY/lib/lib.sh" || exit 91
source "$DEPLOY/lib/allowlist.sh" || exit 92
source "$DEPLOY/modules/exporter-framework/lib/manifest-validation.sh" || exit 93
source "$DEPLOY/lib/resources.sh" || exit 94

resources_load "$3" test_module
rc=$?
printf 'RC=%s\n' "$rc"
printf 'COUNT=%s\n' "$RES_COUNT"
index=0
while (( index < RES_COUNT )); do
    printf 'ROW=%s\n' "${RES_ROWS[$index]}"
    index=$((index + 1))
done
exit "$rc"
PROBE_SCRIPT

run_resource_case() {
    local label="$1"
    local expected_rc="$2"
    local declaration="$3"
    local expected_row="$4"
    local output actual_rc

    printf '%s\n' "$declaration" > "$MODULE/resources.conf"
    output="$(bash "$PROBE" "$DEPLOY_COPY" "$ROOT" "$MODULE" 2>&1)"
    actual_rc=$?
    printf "[执行] %s（退出码 %s）\n%s\n" "$label" "$actual_rc" "$output"

    if [[ "$actual_rc" -ne "$expected_rc" ]]; then
        fail "$label（期望退出码 $expected_rc，实际 $actual_rc）；输出：$output"
        return
    fi

    if [[ "$expected_rc" -eq 0 ]]; then
        if [[ "$output" == *"COUNT=1"* && "$output" == *"ROW=$expected_row"* ]]; then
            pass "$label（完整解析通过，记录与预期一致）"
        else
            fail "$label（期望 COUNT=1 且记录为 $expected_row；实际输出：$output）"
        fi
    elif [[ "$output" == *"COUNT=0"* && "$output" != *"ROW="* ]]; then
        pass "$label（非法声明被拒绝，RES_COUNT=0 且没有资源记录）"
    else
        fail "$label（期望 RES_COUNT=0 且没有 RES_ROWS；实际输出：$output）"
    fi
}

printf '== R-123：docker-image 合法声明完整通过 resources_load ==\n'
IMAGE_DIGEST="sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
IMAGE_REF="registry.example:5000/team/prometheus@$IMAGE_DIGEST"
run_resource_case \
    "R-123 docker-image digest 引用" 0 \
    "img_prom|docker-image|$IMAGE_REF|-|ensure|keep|-" \
    "img_prom|docker-image|$IMAGE_REF|-|ensure|keep|-"

printf '\n== R-124：docker-network 合法声明完整通过 resources_load ==\n'
run_resource_case \
    "R-124 docker-network 声明" 0 \
    "net_monitor|docker-network|monitoring|-|create|exact|-" \
    "net_monitor|docker-network|monitoring|-|create|exact|-"

printf '\n== R-125：两类 Docker 声明的非法字段 fail-closed ==\n'
run_resource_case \
    "R-125a docker-image 含空格的引用" 4 \
    "img_bad|docker-image|registry.example/team/prometheus image|-|ensure|keep|-" ""
run_resource_case \
    "R-125b docker-network 非法名称" 4 \
    "net_bad|docker-network|bad/network|-|create|exact|-" ""
run_resource_case \
    "R-125c docker-network 非法 EXTRA" 4 \
    "net_extra|docker-network|monitoring|unexpected|create|exact|-" ""

finish_case "resource-docker-types"

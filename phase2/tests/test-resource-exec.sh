#!/usr/bin/env bash
# shellcheck shell=bash
# =============================================================================
# 用途：验证 M3-3-C 资源执行层的计划、分阶段 apply、逆序回滚、
#       只读 status、teardown 全表闸门与 A-11/A-12 失败语义。
# 参数：无。
# 退出码：0=全部断言通过；1=至少一项失败；初始化失败返回非 0。
# 依赖：Bash、仓库 test-helpers.sh、GNU coreutils/findutils、grep、realpath、
#       sha256sum、Docker Adapter 桩；不连接 Docker daemon、不操作生产路径。
#       所有写入仅发生在隔离 fixture，完整打印每次 probe 输出和退出码。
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

printf '\n== C-RX-05：分阶段 apply 与 A-12 失败保留 ==\n'
source "$SCRIPT_DIR/lib/docker-stubs.sh"
STUB_STATE="$WORK/docker-state"
export STUB_STATE
if ! install_docker_stubs "$WORK/bin"; then
    fail "C-RX-05 无法安装 Docker 桩"
else
    export PATH="$WORK/bin:$PATH"
    IMG_ONE_REF="registry.example/team/one@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    IMG_ONE_KEY="$(docker_stub_key "$IMG_ONE_REF")"
    printf '%s\n' "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc" > "$STUB_STATE/images/$IMG_ONE_KEY"
    printf '%s\n' "$IMG_ONE_REF" > "$STUB_STATE/repodigests/$IMG_ONE_KEY"
    APPLY_PROBE="$WORK/resource-apply-probe.sh"
    mkdir -m 755 "$ROOT/data"
    cat > "$MODULE/resources.conf" <<'EOF'
dir_base|dir|$P1_ROOT/data/compose|-|create|exact|-
dir_manual|dir|$P1_ROOT/data/manual|-|create|manual|dir_base
net_monitor|docker-network|monitoring|-|create|exact|dir_base
img_one|docker-image|registry.example/team/one@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa|-|ensure|keep|net_monitor
img_two|docker-image|registry.example/team/two@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb|-|ensure|keep|img_one
EOF
    cat > "$APPLY_PROBE" <<'APPLY_SCRIPT'
#!/usr/bin/env bash
set -uo pipefail
DEPLOY="$1" ROOT="$2" MODULE="$3"
export P1_ROOT="$ROOT" P1_DRY_RUN=0
export DOCKER_NETWORK_SUBNET=172.31.240.0/24 DOCKER_GW_IP=172.31.240.1
source "$DEPLOY/lib/paths.sh" || exit 90
P1_AUDIT_LOG="$ROOT/audit.log"
source "$DEPLOY/lib/lib.sh" || exit 91
source "$DEPLOY/lib/allowlist.sh" || exit 92
source "$DEPLOY/modules/exporter-framework/lib/manifest-validation.sh" || exit 93
source "$DEPLOY/lib/resources.sh" || exit 94
source "$DEPLOY/lib/ledger.sh" || exit 95
source "$DEPLOY/adapters/linux-docker/docker.sh" || exit 96
source "$DEPLOY/lib/resource-exec.sh" || exit 97
mkdir -m 700 -p "$P1_STATE" || exit 79
ledger_lock || exit 80
rx_apply "$MODULE" test_module A || { rc=$?; ledger_unlock; exit "$rc"; }
rx_apply "$MODULE" test_module B || { rc=$?; ledger_unlock; exit "$rc"; }
touch "$STUB_STATE/fail_pull"
rx_apply "$MODULE" test_module C; apply_rc=$?
ledger_load || { ledger_unlock; exit 81; }
i="$(_ledger_find_res img_two)" || { ledger_unlock; exit 82; }
printf 'IMG_TWO_STATE=%s\n' "${_L_STATE[$i]}"
tid="${_L_TXN[$i]}"
t="$(_ledger_find_txn "$tid")" || { ledger_unlock; exit 83; }
printf 'IMG_TWO_TXN_STATE=%s\n' "${_L_TXN_STATE[$t]}"
i="$(_ledger_find_res img_one)" || { ledger_unlock; exit 84; }
printf 'IMG_ONE_STATE=%s\n' "${_L_STATE[$i]}"
i="$(_ledger_find_res dir_manual)" || { ledger_unlock; exit 85; }
printf 'MANUAL_DIR_STATE=%s\n' "${_L_STATE[$i]}"
if _ledger_find_res net_monitor >/dev/null 2>&1; then echo NETWORK_ROW=present; else echo NETWORK_ROW=absent; fi
if _ledger_find_res dir_base >/dev/null 2>&1; then echo BASE_DIR_ROW=present; else echo BASE_DIR_ROW=absent; fi
ledger_unlock || exit 86
exit "$apply_rc"
APPLY_SCRIPT
    chmod 700 "$APPLY_PROBE"
    apply_output="$(bash "$APPLY_PROBE" "$DEPLOY_COPY" "$ROOT" "$MODULE" 2>&1)"
    apply_rc=$?
    printf '[执行] C-RX-05 分阶段 apply（退出码 %s）\n%s\n' "$apply_rc" "$apply_output"
    if [[ "$apply_rc" -eq 3 \
        && "$apply_output" == *"IMG_TWO_STATE=ERROR"* \
        && "$apply_output" == *"IMG_TWO_TXN_STATE=open"* \
        && "$apply_output" == *"IMG_ONE_STATE=ACTIVE"* \
        && "$apply_output" == *"MANUAL_DIR_STATE=ACTIVE"* \
        && "$apply_output" == *"NETWORK_ROW=absent"* \
        && "$apply_output" == *"BASE_DIR_ROW=absent"* ]]; then
        pass "C-RX-05 拉取失败按 A-12 留 ERROR/open TXN；网络/exact 目录回滚，keep 镜像/manual 目录保留"
    else
        fail "C-RX-05 失败回滚结果不符合 A-12（rc=$apply_rc）：$apply_output"
    fi
fi

printf '\n== C-RX-06：status 只读、teardown 保留 keep/manual ==\n'
TEARDOWN_ROOT="$WORK/teardown-root"
TEARDOWN_MODULE="$WORK/teardown-module"
mkdir -m 755 -p "$TEARDOWN_ROOT/data" "$TEARDOWN_MODULE"
cat > "$TEARDOWN_MODULE/module.conf" <<'MODULE_CONF'
SERVICE_NAME="test_exporter"
SERVICE_USER="test_exporter"
SERVICE_GROUP="test_exporter"
MODULE_CONF
cat > "$TEARDOWN_MODULE/resources.conf" <<'EOF'
dir_base|dir|$P1_ROOT/data/compose|-|create|exact|-
dir_manual|dir|$P1_ROOT/data/manual|-|create|manual|dir_base
net_monitor|docker-network|monitoring|-|create|exact|dir_base
img_one|docker-image|registry.example/team/one@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa|-|ensure|keep|net_monitor
EOF
STUB_STATE="$WORK/docker-state-teardown"
export STUB_STATE
if ! install_docker_stubs "$WORK/bin-teardown"; then
    fail "C-RX-06 无法准备 teardown Docker 桩"
else
    export PATH="$WORK/bin-teardown:$PATH"
    TEARDOWN_PROBE="$WORK/resource-teardown-probe.sh"
    cat > "$TEARDOWN_PROBE" <<'TEARDOWN_SCRIPT'
#!/usr/bin/env bash
set -uo pipefail
DEPLOY="$1" ROOT="$2" MODULE="$3"
export P1_ROOT="$ROOT" P1_DRY_RUN=0
export DOCKER_NETWORK_SUBNET=172.31.240.0/24 DOCKER_GW_IP=172.31.240.1
source "$DEPLOY/lib/paths.sh" || exit 90
P1_AUDIT_LOG="$ROOT/audit.log"
source "$DEPLOY/lib/lib.sh" || exit 91
source "$DEPLOY/lib/allowlist.sh" || exit 92
source "$DEPLOY/modules/exporter-framework/lib/manifest-validation.sh" || exit 93
source "$DEPLOY/lib/resources.sh" || exit 94
source "$DEPLOY/lib/ledger.sh" || exit 95
source "$DEPLOY/lib/manifest.sh" || exit 96
source "$DEPLOY/adapters/linux-docker/docker.sh" || exit 97
source "$DEPLOY/lib/resource-exec.sh" || exit 98
export P1_DRY_RUN=1
rx_apply "$MODULE" test_module A || exit 78
rx_teardown "$MODULE" test_module || exit 77
rx_rollback test_module || exit 76
rx_manifest_sync "$MODULE" test_module || exit 75
[[ ! -e "$P1_STATE" && ! -e "$P1_MANIFEST" ]] || exit 74
echo DRY_RUN_SIDE_EFFECTS=PASS
export P1_DRY_RUN=0
mkdir -m 700 -p "$P1_STATE" || exit 79
ledger_lock || exit 80
rx_apply "$MODULE" test_module A || { rc=$?; ledger_unlock; exit "$rc"; }
rx_apply "$MODULE" test_module B || { rc=$?; ledger_unlock; exit "$rc"; }
rx_apply "$MODULE" test_module C || { rc=$?; ledger_unlock; exit "$rc"; }
rx_apply_commit test_module || { ledger_unlock; exit 81; }
open_tid="$(ledger_txn_begin install net_monitor)" || { ledger_unlock; exit 82; }
rx_apply "$MODULE" test_module C; open_apply_rc=$?
rx_manifest_sync "$MODULE" test_module; open_sync_rc=$?
[[ $open_apply_rc -eq 3 && $open_sync_rc -eq 3 ]] || { ledger_unlock; exit 83; }
echo OPEN_TXN_GUARD=PASS
ledger_txn_end "$open_tid" aborted || { ledger_unlock; exit 84; }
rx_manifest_sync "$MODULE" test_module || { ledger_unlock; exit 85; }
before_ledger="$(sha256sum "$LEDGER_FILE" | cut -d' ' -f1)"
before_manifest="$(sha256sum "$P1_MANIFEST" | cut -d' ' -f1)"
rx_status "$MODULE" test_module || { ledger_unlock; exit 83; }
after_ledger="$(sha256sum "$LEDGER_FILE" | cut -d' ' -f1)"
after_manifest="$(sha256sum "$P1_MANIFEST" | cut -d' ' -f1)"
[[ "$before_ledger" == "$after_ledger" && "$before_manifest" == "$after_manifest" ]] || { ledger_unlock; exit 84; }
echo STATUS_READ_ONLY=PASS

# 在生产 CLI 的严格 errexit 模式下，daemon 不可达必须被分类为 UNREACHABLE，
# 不能让 rx_status 内部的非零探测提前终止调用方 shell。
STRICT_STATUS_PROBE="$ROOT/resource-status-strict-probe.sh"
cat > "$STRICT_STATUS_PROBE" <<'STRICT_STATUS_SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
DEPLOY="$1" ROOT="$2" MODULE="$3"
export P1_ROOT="$ROOT" P1_DRY_RUN=0
source "$DEPLOY/lib/paths.sh"
P1_AUDIT_LOG="$ROOT/audit.log"
source "$DEPLOY/lib/lib.sh"
source "$DEPLOY/lib/allowlist.sh"
source "$DEPLOY/modules/exporter-framework/lib/manifest-validation.sh"
source "$DEPLOY/lib/resources.sh"
source "$DEPLOY/lib/ledger.sh"
source "$DEPLOY/adapters/linux-docker/docker.sh"
source "$DEPLOY/lib/resource-exec.sh"
touch "$STUB_STATE/daemon_fail"
if rx_status "$MODULE" test_module; then
    status_rc=0
else
    status_rc=$?
fi
rm -f -- "$STUB_STATE/daemon_fail"
[[ "$status_rc" -eq 1 ]]
echo STRICT_STATUS_RETURNED=PASS
STRICT_STATUS_SCRIPT
chmod 700 "$STRICT_STATUS_PROBE"
strict_status_output="$(bash "$STRICT_STATUS_PROBE" "$DEPLOY" "$ROOT" "$MODULE" 2>&1)"
strict_status_rc=$?
printf '[执行] C-RX-08 set -e 下 daemon 不可达状态分类（退出码 %s）\\n%s\\n' "$strict_status_rc" "$strict_status_output"
if [[ "$strict_status_rc" -eq 0 && "$strict_status_output" == *"actual=UNREACHABLE_OR_DEFERRED"* && "$strict_status_output" == *"STRICT_STATUS_RETURNED=PASS"* ]]; then
    pass "C-RX-08 set -e 下 rx_status 不被非零 Adapter 探测提前终止"
else
    fail "C-RX-08 set -e 下状态探测异常（rc=$strict_status_rc）：$strict_status_output"
fi

# foreign REF 检查必须使用本轮 ledger_load 的内存快照。
# 模拟旧 helper 的“读取失败却返回 1”，执行层仍必须识别外部引用并零删除。
ledger_ref_add net_monitor external_consumer || { ledger_unlock; exit 93; }
ledger_foreign_refs() { printf '%s\n' '[桩] 模拟 foreign refs 查询失败' >&2; return 1; }
rx_teardown "$MODULE" test_module; foreign_gate_rc=$?
docker_res_exists network monitoring; foreign_network_rc=$?
[[ "$foreign_gate_rc" -eq 4 && "$foreign_network_rc" -eq 0 ]] || {
    printf '%s\n' "FOREIGN_REF_GATE=FAIL rc=$foreign_gate_rc network_rc=$foreign_network_rc"
    ledger_unlock
    exit 94
}
echo FOREIGN_REF_FAIL_CLOSED=PASS
unset -f ledger_foreign_refs
ledger_ref_remove net_monitor external_consumer || { ledger_unlock; exit 95; }

printf '%s\n' '== C-RX-07：keep 镜像身份漂移与 manual 目录替换均零删除 =='
image_file="$(find "$STUB_STATE/images" -type f -print -quit)"
[[ -n "$image_file" && -f "$image_file" ]] || { ledger_unlock; exit 96; }
cp -- "$image_file" "$P1_ROOT/keep-image-id"
printf '%s\n' 'sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb' > "$image_file"
rx_teardown "$MODULE" test_module; keep_gate_rc=$?
docker_res_exists network monitoring; keep_network_rc=$?
[[ "$keep_gate_rc" -eq 4 && "$keep_network_rc" -eq 0 ]] || {
    printf '%s\n' "KEEP_IDENTITY_GATE=FAIL rc=$keep_gate_rc network_rc=$keep_network_rc"
    ledger_unlock
    exit 97
}
echo KEEP_IDENTITY_FAIL_CLOSED=PASS
cp -- "$P1_ROOT/keep-image-id" "$image_file" || { ledger_unlock; exit 98; }

# DELETE=manual 只是不删除，不代表可以跳过目录身份核验。
mv "$P1_ROOT/data/manual" "$P1_ROOT/data/manual-original" || { ledger_unlock; exit 96; }
mkdir -m 755 "$P1_ROOT/data/manual" || { ledger_unlock; exit 97; }
rx_teardown "$MODULE" test_module; manual_gate_rc=$?
docker_res_exists network monitoring; manual_network_rc=$?
[[ "$manual_gate_rc" -eq 4 && "$manual_network_rc" -eq 0 ]] || {
    printf '%s\n' "MANUAL_IDENTITY_GATE=FAIL rc=$manual_gate_rc network_rc=$manual_network_rc"
    ledger_unlock
    exit 98
}
echo MANUAL_IDENTITY_FAIL_CLOSED=PASS
rmdir "$P1_ROOT/data/manual" || { ledger_unlock; exit 99; }
mv "$P1_ROOT/data/manual-original" "$P1_ROOT/data/manual" || { ledger_unlock; exit 100; }

touch "$P1_ROOT/data/compose/preflight-blocker"
rx_teardown "$MODULE" test_module; preflight_rc=$?
docker_res_exists network monitoring; preflight_network_rc=$?
[[ $preflight_rc -eq 4 && $preflight_network_rc -eq 0 && -d "$P1_ROOT/data/compose" ]] || { ledger_unlock; exit 86; }
echo ZERO_DELETE_PREFLIGHT=PASS
rm -f -- "$P1_ROOT/data/compose/preflight-blocker"
rx_teardown "$MODULE" test_module || { rc=$?; ledger_unlock; exit "$rc"; }
ledger_load || { ledger_unlock; exit 87; }
i="$(_ledger_find_res img_one)" || { ledger_unlock; exit 86; }
echo "IMAGE_KEEP_STATE=${_L_STATE[$i]}"
i="$(_ledger_find_res dir_manual)" || { ledger_unlock; exit 87; }
echo "MANUAL_DIR_STATE=${_L_STATE[$i]}"
if _ledger_find_res net_monitor >/dev/null 2>&1; then echo NETWORK_ROW=present; else echo NETWORK_ROW=absent; fi
if _ledger_find_res dir_base >/dev/null 2>&1; then echo BASE_DIR_ROW=present; else echo BASE_DIR_ROW=absent; fi
open_count=0
for ((i = 0; i < _L_N_TXN; i++)); do [[ "${_L_TXN_STATE[$i]}" == open ]] && open_count=$((open_count + 1)); done
echo "OPEN_TXN_COUNT=$open_count"
grep -qxF "docker-image|registry.example/team/one@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa|-" "$P1_MANIFEST" || { ledger_unlock; exit 88; }
grep -qxF "dir|$P1_ROOT/data/manual|-" "$P1_MANIFEST" || { ledger_unlock; exit 89; }
if grep -qF 'docker-network|monitoring|' "$P1_MANIFEST"; then ledger_unlock; exit 90; fi
docker_res_exists network monitoring; network_rc=$?
[[ $network_rc -eq 1 && -d "$P1_ROOT/data/manual" && ! -e "$P1_ROOT/data/compose" ]] || { ledger_unlock; exit 91; }
ledger_unlock || exit 92
TEARDOWN_SCRIPT
    chmod 700 "$TEARDOWN_PROBE"
    teardown_output="$(bash "$TEARDOWN_PROBE" "$DEPLOY_COPY" "$TEARDOWN_ROOT" "$TEARDOWN_MODULE" 2>&1)"
    teardown_rc=$?
    printf '[执行] C-RX-06 status/teardown（退出码 %s）\n%s\n' "$teardown_rc" "$teardown_output"
    if [[ "$teardown_rc" -eq 0 \
        && "$teardown_output" == *"STATUS_READ_ONLY=PASS"* \
        && "$teardown_output" == *"FOREIGN_REF_FAIL_CLOSED=PASS"* \
        && "$teardown_output" == *"KEEP_IDENTITY_FAIL_CLOSED=PASS"* \
        && "$teardown_output" == *"MANUAL_IDENTITY_FAIL_CLOSED=PASS"* \
        && "$teardown_output" == *"IMAGE_KEEP_STATE=ACTIVE"* \
        && "$teardown_output" == *"MANUAL_DIR_STATE=ACTIVE"* \
        && "$teardown_output" == *"NETWORK_ROW=absent"* \
        && "$teardown_output" == *"BASE_DIR_ROW=absent"* \
        && "$teardown_output" == *"OPEN_TXN_COUNT=0"* \
        && "$teardown_output" == *"OPEN_TXN_GUARD=PASS"* \
        && "$teardown_output" == *"ZERO_DELETE_PREFLIGHT=PASS"* \
        && "$teardown_output" == *"DRY_RUN_SIDE_EFFECTS=PASS"* ]]; then
        pass "C-RX-06 status 零写入；teardown 删除 exact 资源并保留 keep/manual 记录"
    else
        fail "C-RX-06 status/teardown 结果不符合契约（rc=$teardown_rc）：$teardown_output"
    fi
fi

finish_case "resource-exec"

#!/usr/bin/env bash
# M3-3-B 批单测：adapters/linux-docker/{docker,compose}.sh
# 覆盖（本地可判部分，§12 出口证据）：
#   R-117 网络删除按 Engine ID（不是名字）、T-07 同名网络被替换、T-08 容器重建不改判据，
#   以及三态探测（EXISTS_MATCH / EXISTS_FOREIGN / UNREACHABLE）各自用例。
# 另附 compose 版本硬门槛、`-p`/`-f` 必带、ps 解析与 wait_healthy 的本地分支。
# 不在本文件判的：真实 Docker daemon 行为、网络命名空间语义
#   （§9.4 `[待实机验证]`，本地只判"实参是什么"与"桩摆出的时序下返回什么"）。
# 真实 `compose ps --format json` 的形态已在目标机取到（§13 `S-44`/`S-45`）：逐行对象、
#   值里带 `\"`、`Publishers` 两端口=4 个对象、无 healthcheck 时 `Health` 为空；
#   `D-45`/`D-54` 的夹具就是照那一行抄的，不是凭空构造的形态。
set -uo pipefail
# 与 A 批一致：建目录前压住 umask（ledger.sh 载入后会变成 077，快照必须提前取）
umask 022
UMASK_AT_START="$(umask)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/lib/test-helpers.sh"
source "$SCRIPT_DIR/lib/docker-stubs.sh"

new_workspace >/dev/null
WORK="$TEST_WORKSPACE"
DEPLOY="$WORKROOT_PHASE2_DIR/deploy"

ROOT="$WORK/root"
mkdir -p "$ROOT/state" "$ROOT/logs" "$ROOT/etc/compose"
P1_ROOT="$ROOT"
export P1_ROOT
# shellcheck source=/dev/null
source "$DEPLOY/lib/paths.sh"
# shellcheck source=/dev/null
source "$DEPLOY/lib/lib.sh"
# shellcheck source=/dev/null
source "$DEPLOY/lib/ledger.sh"
# shellcheck source=/dev/null
source "$DEPLOY/adapters/linux-docker/docker.sh"
# shellcheck source=/dev/null
source "$DEPLOY/adapters/linux-docker/compose.sh"

# lib.sh 自带一个只打印不计数的 skip，source 之后会把 test-helpers 的计数版顶掉
skip() {
    SKIP_COUNT=$((SKIP_COUNT + 1))
    printf '  [SKIP] %s\n' "$*"
}

STUB_STATE="$WORK/stub"
export STUB_STATE
STUB_BIN="$WORK/bin"
install_docker_stubs "$STUB_BIN" || { printf '[失败] 无法安装 docker 桩\n' >&2; exit 1; }

printf 'services:\n  prometheus:\n    image: x\n' > "$P1_COMPOSE_FILE"
STACK_SERVICES="prometheus alertmanager grafana blackbox webhook-dingtalk"
COMPOSE_PROJECT="phase2-monitor-stack"
export STACK_SERVICES COMPOSE_PROJECT

# ---------------------------------------------------------------------------
# 基础夹具
# ---------------------------------------------------------------------------
NET="monitoring"
SESSION="11111111-2222-3333-4444-555555555555"
OWNER="monitor"
GEN="phase2"
ROOT_HASH="$(docker_stub_hex 'root:hash')"
ROOT_HASH="${ROOT_HASH:0:12}"
# 稳定身份摘要：**必须**由 compose_stable_identity 生成（账本 IDENTITY 的唯一来源）
IDENT="$(compose_stable_identity "$COMPOSE_PROJECT" "$OWNER" "$GEN" "$ROOT_HASH" $STACK_SERVICES)"

# 造齐"我方"容器的两个视图（两视图对应两条真实命令，缺一个就不是真实形态）：
#   docker ps --filter label=com.docker.compose.project=...  → 归属判定
#   docker compose ps --all --format json                    → 生命周期/健康
stack_ct_ok() { # [owner] [gen] [root]（显式传空串 = 该标签缺失，必须保留空值，不能回落默认）
    local o="${1-$OWNER}" g="${2-$GEN}" r="${3-$ROOT_HASH}" s
    for s in $STACK_SERVICES; do
        docker_stub_ct_add "$s" "p2-$s" running healthy "$o" "$g" "$r"
    done
}
stack_ps_ok() {
    local s
    for s in $STACK_SERVICES; do docker_stub_ps_add "$s" "p2-$s" running healthy; done
}

# 建一张"我方"网络：ID 由种子派生，标签齐三件套
net_add_ours() { # <name> <seed> [session] [owner]
    local n="${1:-$NET}" seed="${2:-ours}" s="${3:-$SESSION}" o="${4:-$OWNER}"
    docker_stub_add_network "$n" "$(docker_stub_hex "$seed")" \
        "io.monitoring.session=$s" "io.monitoring.owner=$o" "io.monitoring.generation=$GEN" \
        "io.monitoring.res=$n"
}

# 取某张网络的当前 ID
net_id() { cat -- "$STUB_STATE/networks/${1:-$NET}" 2>/dev/null; }

# 断言 rc：<期望> <标签> <命令...>
expect_rc() {
    local want="$1" label="$2" got=0
    shift 2
    "$@" >/dev/null 2>&1 || got=$?
    assert_eq "$want" "$got" "$label"
}

# 断言 rc 并把 stdout 留在 LAST_OUT（stderr 丢弃）
LAST_OUT=""
expect_out() {
    local want="$1" label="$2" got=0 out=""
    shift 2
    out="$("$@" 2>/dev/null)" || got=$?
    LAST_OUT="$out"
    assert_eq "$want" "$got" "$label"
}

# 断言日志里有/没有以某前缀开头的调用：<前缀> <期望 yes|no> <标签>
expect_call() {
    local prefix="$1" want="$2" label="$3" n=0
    n="$(grep -cF -- "$prefix" "$STUB_STATE/docker_calls.log" 2>/dev/null || true)"
    n="${n:-0}"
    if [[ "$want" == "yes" ]]; then
        if (( n > 0 )); then pass "$label"; else fail "$label（docker_calls.log 中无 $prefix）"; fi
    else
        if (( n == 0 )); then pass "$label"; else fail "$label（docker_calls.log 中出现了 $prefix ×$n）"; fi
    fi
}

echo "== D-01…D-04 基础探测：0 有值 / 1 明确不存在 / 2 无法判定 =="
docker_stub_reset
net_add_ours
expect_out 0 "D-01 存在的网络探测 rc=0" _docker_probe network "$NET"
if [[ "$LAST_OUT" =~ ^[0-9a-f]{64}$ ]]; then
    pass "D-01 探测输出是 64 位 hex Engine ID"
else
    fail "D-01 探测输出不是 64 位 hex：$LAST_OUT"
fi
expect_rc 1 "D-02 不存在的网络返回 1（明确不存在）" _docker_probe network "no-such-net"

docker_stub_reset
: > "$STUB_STATE/daemon_fail"
expect_rc 2 "D-03 daemon 不可达返回 2（不得折叠成 1）" _docker_probe network "$NET"

docker_stub_reset
printf 'not-a-hex-id\n' > "$STUB_STATE/networks/$NET"
expect_rc 2 "D-04 输出不合形状（非 64 位 hex）返回 2" _docker_probe network "$NET"

echo "== D-05…D-08 三态钩子：docker-network =="
docker_stub_reset
net_add_ours
expect_rc 0 "D-05 session/ID 均吻合 → 0 EXISTS_MATCH" \
    ledger_probe_resource docker-network "$NET" "$(net_id)" "$SESSION"
expect_rc 1 "D-06 session 不符 → 1 EXISTS_FOREIGN" \
    ledger_probe_resource docker-network "$NET" "$(net_id)" "99999999-0000-0000-0000-000000000000"
expect_rc 1 "D-06 同 session 但 ID 不符 → 1 EXISTS_FOREIGN" \
    ledger_probe_resource docker-network "$NET" "$(docker_stub_hex other)" "$SESSION"
expect_rc 2 "D-07 网络不存在 → 2（A-12：不存在绝不返 0）" \
    ledger_probe_resource docker-network "gone" "-" "$SESSION"
expect_rc 2 "D-07 账本没记 Engine ID（IDENTITY=-）→ 2（标签可被复制，ID 才是充分条件）" \
    ledger_probe_resource docker-network "$NET" "-" "$SESSION"
expect_rc 2 "D-07 名字以 - 开头 → 2（不把可疑串递给 docker，参数注入面）" \
    _docker_probe network "--help"
expect_rc 2 "D-07 镜像引用不带 @sha256: → 2（tag 不是身份，§4.4）" \
    _docker_probe image "prom/prometheus:latest"
: > "$STUB_STATE/daemon_fail"
expect_rc 2 "D-08 daemon 不可达 → 2 UNREACHABLE" \
    ledger_probe_resource docker-network "$NET" "-" "$SESSION"
rm -f -- "$STUB_STATE/daemon_fail"
expect_rc 2 "D-08 缺 session 无法证明归属 → 2（不猜）" \
    ledger_probe_resource docker-network "$NET" "-" "-"

echo "== D-09/D-10 R-117 网络删除按 Engine ID =="
docker_stub_reset
net_add_ours
OLD_ID="$(net_id)"
expect_rc 0 "D-09 身份三项吻合 → 删除成功 rc=0" \
    docker_res_remove_network "$NET" "$OLD_ID" "$SESSION"
if grep -qF "network rm -- $OLD_ID" "$STUB_STATE/docker_calls.log" 2>/dev/null; then
    pass "D-09 network rm 用的是 Engine ID（不是名字）"
else
    fail "D-09 network rm 未使用 Engine ID：$(grep -F 'network rm' "$STUB_STATE/docker_calls.log" 2>/dev/null || echo 无调用)"
fi
assert_file_missing "$STUB_STATE/networks/$NET" "D-09 删除后网络确已消失"

# R-117：inspect 通过后、rm 之前，同名网络被删掉并重建（新 ID）
docker_stub_reset
net_add_ours
OLD_ID="$(net_id)"
NEW_ID="$(docker_stub_hex "replaced:$OLD_ID")"
printf '%s\n' "$NEW_ID" > "$STUB_STATE/race_net/$NET"
expect_rc 1 "D-10 R-117 竞态下返回 1（旧 ID 已不存在，rm 失败）" \
    docker_res_remove_network "$NET" "$OLD_ID" "$SESSION"
assert_file_exists "$STUB_STATE/networks/$NET" "D-10 同名新网络仍在（未被误删）"
assert_eq "$NEW_ID" "$(net_id)" "D-10 同名新网络的 ID 未被改动"
if grep -qE '^network rm -- [0-9a-f]{64}$' "$STUB_STATE/docker_calls.log" 2>/dev/null; then
    pass "D-10 docker_calls.log 里 network rm 的实参是 64 位 ID"
else
    fail "D-10 network rm 实参不是 64 位 ID：$(grep -F 'network rm' "$STUB_STATE/docker_calls.log" 2>/dev/null || echo 无调用)"
fi
if grep -qF "network rm -- $NEW_ID" "$STUB_STATE/docker_calls.log" 2>/dev/null; then
    fail "D-10 误按新 ID 删除（应当只用账本里的旧 ID，且失败即止）"
else
    pass "D-10 未使用竞态后出现的新 ID"
fi

echo "== D-11…D-14 身份不符一律 3（拒绝，零删除）=="
docker_stub_reset
net_add_ours
expect_rc 3 "D-11 T-07 同名但 ID 已变 → 3（拒绝删除）" \
    docker_res_remove_network "$NET" "$(docker_stub_hex other)" "$SESSION"
assert_file_exists "$STUB_STATE/networks/$NET" "D-11 网络仍在（零删除）"
expect_call "network rm" no "D-11 未发起任何 network rm"

docker_stub_reset
net_add_ours
expect_rc 3 "D-12 session 标签不符 → 3" \
    docker_res_remove_network "$NET" "$(net_id)" "00000000-0000-0000-0000-000000000000"
expect_call "network rm" no "D-12 未发起任何 network rm"

docker_stub_reset
docker_stub_add_network "$NET" "$(docker_stub_hex ours)" "io.monitoring.owner=$OWNER"
expect_rc 3 "D-13 缺 io.monitoring.session 标签 → 3（证明不了归属）" \
    docker_res_remove_network "$NET" "$(net_id)" "$SESSION"
expect_call "network rm" no "D-13 未发起任何 network rm"

docker_stub_reset
net_add_ours
expect_rc 3 "D-14 期望 ID 不是 64 位 hex → 3（拒绝按它删）" \
    docker_res_remove_network "$NET" "$NET" "$SESSION"
expect_call "network rm" no "D-14 未发起任何 network rm"

echo "== D-14b 网络创建：参数形状自证 =="
docker_stub_reset
expect_rc 0 "D-14b 合规参数创建成功" docker_res_create_network "monitoring" "172.28.0.0/16" "172.28.0.1" \
    "io.monitoring.session=$SESSION" "io.monitoring.generation=phase2"
if grep -qE '^network create ' "$STUB_STATE/docker_calls.log" 2>/dev/null; then
    if grep -qE '^network create .*--label io\.monitoring\.session=' "$STUB_STATE/docker_calls.log" 2>/dev/null; then
        pass "D-14b 标签与创建是同一条命令（不留先建后打标的窗口）"
    else
        fail "D-14b 标签未与 create 同批传递"
    fi
else
    fail "D-14b 未发起 network create"
fi
expect_rc 1 "D-14b 非法 subnet（不是 CIDR）→ 1，且不递给 docker" \
    docker_res_create_network "monitoring2" "8.8.8.8" "8.8.8.1" "io.monitoring.session=$SESSION"
expect_rc 1 "D-14b 非法 gateway → 1" \
    docker_res_create_network "monitoring3" "172.29.0.0/16" "--help" "io.monitoring.session=$SESSION"
expect_rc 1 "D-14b 标签形状不合规 → 1" \
    docker_res_create_network "monitoring4" "172.30.0.0/16" "172.30.0.1" "not a label"
expect_call "network create --driver bridge --subnet 8.8.8.8" no "D-14b 非法 subnet 未到达 docker"

echo "== D-15…D-18 镜像：digest 复核与重拉（§4.4）=="
REF="prom/prometheus@sha256:$(docker_stub_hex 'digest:prom')"
DIG="${REF#*@}"
docker_stub_reset
docker_stub_add_image "$REF" "sha256:$(docker_stub_hex 'id:prom')" "$DIG"
expect_rc 0 "D-15 本地 RepoDigest 已含声明 digest → 0" docker_res_ensure_image "$REF" "$DIG"
expect_call "pull" no "D-15 未重复拉取"

docker_stub_reset
docker_stub_add_image "$REF" "sha256:$(docker_stub_hex 'id:prom-wrong')" \
    "prom/prometheus@sha256:$(docker_stub_hex 'digest:other')"
printf '%s\n' "$DIG" > "$STUB_STATE/pull_digest"
expect_rc 0 "D-16 本地 digest 不符 → 重拉后 rc=0" docker_res_ensure_image "$REF" "$DIG"
expect_call "pull -- $REF" yes "D-16 digest 不符必须重拉（不静默沿用同名镜像）"

docker_stub_reset
docker_stub_add_image "$REF" "sha256:$(docker_stub_hex 'id:prom-wrong')" \
    "prom/prometheus@sha256:$(docker_stub_hex 'digest:other')"
: > "$STUB_STATE/fail_pull"
expect_rc 1 "D-17 重拉失败 → 1" docker_res_ensure_image "$REF" "$DIG"
rm -f -- "$STUB_STATE/fail_pull"

# 首次 RepoDigests 读失败（rc≠0）→ 重拉 → 复核成功：必须返回 0。
# 若把上一次的失败码带进"重拉后复核"，这里会假报"拉取后 inspect 失败"（审计 S-35 ⑤）。
docker_stub_reset
docker_stub_add_image "$REF" "sha256:$(docker_stub_hex 'id:prom-wrong')" \
    "prom/prometheus@sha256:$(docker_stub_hex 'digest:other')"
printf '%s\n' "$DIG" > "$STUB_STATE/pull_digest"
: > "$STUB_STATE/repodigest_fail"
expect_rc 0 "D-17 首次 digest 读取失败后重拉成功 → 0（失败码不得跨调用复用）" \
    docker_res_ensure_image "$REF" "$DIG"

docker_stub_reset
expect_rc 1 "D-17 未带 @sha256: 的 ref 一律拒绝（tag 不是身份）" \
    docker_res_ensure_image "prom/prometheus:v2.51.0" "$DIG"

docker_stub_reset
IMG_ID="sha256:$(docker_stub_hex 'id:prom')"
docker_stub_add_image "$REF" "$IMG_ID" "$DIG"
expect_out 0 "D-18 镜像在且 ID 吻合 → 0 EXISTS_MATCH" \
    ledger_probe_resource docker-image "$REF" "$IMG_ID" "-"
expect_rc 1 "D-18 镜像在但 ID 不符 → 1 EXISTS_FOREIGN" \
    ledger_probe_resource docker-image "$REF" "sha256:$(docker_stub_hex 'id:other')" "-"
expect_rc 2 "D-18 镜像不存在 → 2（A-12：不返 0）" \
    ledger_probe_resource docker-image "redis@sha256:$(docker_stub_hex 'digest:redis')" "-" "-"

echo "== D-19 T-08 容器重建（新 ID）不改归属判据 =="
docker_stub_reset
stack_ct_ok
expect_rc 0 "D-19 稳定身份摘要五项全等 → 0 EXISTS_MATCH" \
    compose_probe_project "$COMPOSE_PROJECT" "$IDENT" "-"
expect_out 0 "D-19 compose_containers_by_project 可用（归属视图）" compose_containers_by_project
assert_eq "5" "$(printf '%s\n' "$LAST_OUT" | grep -c .)" "D-19 归属视图列出 5 个容器"
docker_stub_reset
for s in $STACK_SERVICES; do
    docker_stub_ct_add "$s" "p2-$s-r2" running healthy "$OWNER" "$GEN" "$ROOT_HASH"
done
expect_rc 0 "D-19 容器全部被外部重建（新 ID）仍 → 0，不判漂移（T-08）" \
    compose_probe_project "$COMPOSE_PROJECT" "$IDENT" "-"

echo "== D-20 compose 版本硬门槛（v2 之外一律拒绝）=="
docker_stub_reset
expect_rc 0 "D-20 v2 版本输出 → 0" compose_version_ok
: > "$STUB_STATE/compose_v1"
expect_out 1 "D-20 v1（docker-compose 1.29.2）→ 1" compose_version_ok
if grep -qF 'compose-v1-rejected' <<< "$(compose_version_ok 2>&1)"; then
    pass "D-20 拒绝时输出 compose-v1-rejected 标记"
else
    fail "D-20 拒绝时缺少 compose-v1-rejected 标记"
fi
rm -f -- "$STUB_STATE/compose_v1"
printf 'Docker Compose version v2\n' > "$STUB_STATE/compose_version"
expect_rc 1 "D-20 形似 v2 但缺小版本号 → 1（按契约正则严格匹配）" compose_version_ok
rm -f -- "$STUB_STATE/compose_version"

echo "== D-21 compose up/down 必须显式 -p 与 -f =="
docker_stub_reset
expect_rc 0 "D-21 compose_up rc=0" compose_up
expect_rc 0 "D-21 compose_down rc=0" compose_down
if grep -qF "compose -p $COMPOSE_PROJECT -f $P1_COMPOSE_FILE up" "$STUB_STATE/docker_calls.log" 2>/dev/null; then
    pass "D-21 up 显式带 -p \$COMPOSE_PROJECT 与 -f"
else
    fail "D-21 up 未显式带 -p/-f：$(grep -F 'compose' "$STUB_STATE/docker_calls.log" 2>/dev/null | head -3)"
fi
if grep -qF "compose -p $COMPOSE_PROJECT -f $P1_COMPOSE_FILE down --remove-orphans" "$STUB_STATE/docker_calls.log" 2>/dev/null; then
    pass "D-21 down 显式带 -p/-f 且只加 --remove-orphans"
else
    fail "D-21 down 参数不符：$(grep -F 'down' "$STUB_STATE/docker_calls.log" 2>/dev/null | head -3)"
fi
if grep -qE 'compose .* down .*(-v|--rmi|--volumes)' "$STUB_STATE/docker_calls.log" 2>/dev/null; then
    fail "D-21 down 带了 -v/--rmi（数据与镜像必须保留）"
else
    pass "D-21 down 不带 -v/--rmi（数据与镜像保留）"
fi

echo "== D-22 compose-project 三态（真实字段 + 稳定身份摘要）=="
docker_stub_reset
stack_ct_ok
stack_ps_ok
expect_rc 0 "D-22 摘要五项全等 + 全服务 running → 0 EXISTS_MATCH" \
    compose_probe_project "$COMPOSE_PROJECT" "$IDENT" "-"
if grep -qF 'io.monitoring' "$STUB_STATE/compose_ps" 2>/dev/null; then
    fail "D-22 夹具把自定义标签塞进了 compose ps JSON（真实输出没有该字段，B-R1）"
else
    pass "D-22 compose ps JSON 夹具只含真实字段（不靠自定义标签凑绿）"
fi
expect_rc 1 "D-22 项目名不是本平台那个 → 1（身份优先于名称）" \
    compose_probe_project "monitoring" "$IDENT" "-"
expect_rc 2 "D-22 账本没记稳定身份（IDENTITY=-）→ 2（证明不了归属，不认领）" \
    compose_probe_project "$COMPOSE_PROJECT" "-" "-"
expect_rc 2 "D-22 摘要格式不可信（缺 services）→ 2（不是外来，是判不了）" \
    compose_probe_project "$COMPOSE_PROJECT" "project=$COMPOSE_PROJECT;owner=$OWNER;generation=$GEN;root=$ROOT_HASH" "-"
expect_rc 2 "D-22 摘要含未知键 → 2" \
    compose_probe_project "$COMPOSE_PROJECT" "$IDENT;extra=1" "-"

docker_stub_reset
stack_ct_ok "someone-else"
expect_rc 1 "D-22 owner 标签不是本项目 → 1（他方部署，不接管）" \
    compose_probe_project "$COMPOSE_PROJECT" "$IDENT" "-"
docker_stub_reset
stack_ct_ok "" "$GEN" "$ROOT_HASH"
expect_rc 1 "D-22 缺 io.monitoring.owner 标签 → 1（证明不了归属）" \
    compose_probe_project "$COMPOSE_PROJECT" "$IDENT" "-"
docker_stub_reset
stack_ct_ok "$OWNER" "$GEN" "deadbeef0000"
expect_rc 1 "D-22 root 哈希不符（另一套部署根）→ 1" \
    compose_probe_project "$COMPOSE_PROJECT" "$IDENT" "-"
docker_stub_reset
stack_ct_ok "$OWNER" "stage1" "$ROOT_HASH"
expect_rc 1 "D-22 generation 标签不是 phase2 → 1" \
    compose_probe_project "$COMPOSE_PROJECT" "$IDENT" "-"
docker_stub_reset
stack_ct_ok
expect_rc 1 "D-22 账本摘要的服务集合与 STACK_SERVICES 不一致 → 1" \
    compose_probe_project "$COMPOSE_PROJECT" \
    "project=$COMPOSE_PROJECT;owner=$OWNER;generation=$GEN;root=$ROOT_HASH;services=prometheus" "-"

docker_stub_reset
for s in $STACK_SERVICES; do
    [[ "$s" == "grafana" ]] && continue
    docker_stub_ct_add "$s" "p2-$s" running healthy "$OWNER" "$GEN" "$ROOT_HASH"
done
expect_rc 1 "D-22 缺一个服务（半套）→ 1 EXISTS_FOREIGN" \
    compose_probe_project "$COMPOSE_PROJECT" "$IDENT" "-"
docker_stub_reset
stack_ct_ok
docker_stub_ct_add "cadvisor" "p2-cadvisor" running healthy "$OWNER" "$GEN" "$ROOT_HASH"
expect_rc 1 "D-22 混入非 STACK_SERVICES 的服务 → 1（外来，不删）" \
    compose_probe_project "$COMPOSE_PROJECT" "$IDENT" "-"
docker_stub_reset
for s in $STACK_SERVICES; do
    if [[ "$s" == "blackbox" ]]; then
        docker_stub_ct_add "$s" "p2-$s" exited "" "$OWNER" "$GEN" "$ROOT_HASH"
    else
        docker_stub_ct_add "$s" "p2-$s" running healthy "$OWNER" "$GEN" "$ROOT_HASH"
    fi
done
expect_rc 1 "D-22 有服务 exited → 1（半套不可接管）" \
    compose_probe_project "$COMPOSE_PROJECT" "$IDENT" "-"
docker_stub_reset
stack_ct_ok
docker_stub_ct_add "prometheus" "p2-prometheus-2" running healthy "$OWNER" "$GEN" "$ROOT_HASH"
expect_rc 1 "D-22 同一服务出现两个容器（被扩过/有残留）→ 1，不接管" \
    compose_probe_project "$COMPOSE_PROJECT" "$IDENT" "-"
docker_stub_reset
expect_rc 2 "D-22 容器全无 → 2（A-12：不存在不返 0）" \
    compose_probe_project "$COMPOSE_PROJECT" "$IDENT" "-"
docker_stub_reset
stack_ct_ok
: > "$STUB_STATE/ps_fail"
expect_rc 2 "D-22 docker ps 失败（daemon 不可达）→ 2" \
    compose_probe_project "$COMPOSE_PROJECT" "$IDENT" "-"
rm -f -- "$STUB_STATE/ps_fail"
OLD_STACK="$STACK_SERVICES"
STACK_SERVICES=""
expect_rc 2 "D-22 没有 STACK_SERVICES 无法逐服务比对 → 2（不猜）" \
    compose_probe_project "$COMPOSE_PROJECT" "$IDENT" "-"
STACK_SERVICES="$OLD_STACK"

echo "== D-23 compose_wait_healthy =="
docker_stub_reset
stack_ps_ok
expect_rc 0 "D-23 全部 healthy → 0" compose_wait_healthy 5 5
docker_stub_reset
stack_ps_ok
docker_stub_ps_add "cadvisor" "p2-cadvisor" running healthy
expect_rc 1 "D-23 容器数多于期望（6 > 5）→ 1（数量契约，B-R7）" compose_wait_healthy 5 1
docker_stub_reset
for s in $STACK_SERVICES; do docker_stub_ps_add "$s" "p2-$s" running starting; done
WAIT_ERR="$(compose_wait_healthy 5 1 2>&1 >/dev/null)"
expect_rc 1 "D-23 一直 starting → 超时返回 1" compose_wait_healthy 5 1
if grep -qF '健康=starting' <<< "$WAIT_ERR"; then
    pass "D-23 超时输出各服务最后一态"
else
    fail "D-23 超时未输出各服务最后一态"
fi
expect_rc 1 "D-23 服务数非正整数 → 1（不猜期望数量）" compose_wait_healthy 0 1

echo "== D-24 compose_config_check 与 -p 覆盖 =="
docker_stub_reset
expect_rc 0 "D-24 配置可解析 → 0" compose_config_check
: > "$STUB_STATE/config_fail"
expect_rc 1 "D-24 config -q 失败 → 1" compose_config_check
rm -f -- "$STUB_STATE/config_fail"
mv -- "$P1_COMPOSE_FILE" "$P1_COMPOSE_FILE.bak"
expect_rc 1 "D-24 compose 文件缺失 → 1（不猜）" compose_config_check
mv -- "$P1_COMPOSE_FILE.bak" "$P1_COMPOSE_FILE"

echo "== D-25 D-8 项目名不可覆盖 =="
docker_stub_reset
expect_rc 0 "D-25 COMPOSE_PROJECT 等于内置常量 → 0" compose_project_ok
UNSET_RC=0
( unset COMPOSE_PROJECT; compose_project_ok >/dev/null 2>&1 ) || UNSET_RC=$?
assert_eq "0" "$UNSET_RC" "D-25 COMPOSE_PROJECT 未设置 → 用内置常量（0）"
OVERRIDE_RC=0
( COMPOSE_PROJECT=monitoring; compose_project_ok >/dev/null 2>&1 ) || OVERRIDE_RC=$?
assert_eq "5" "$OVERRIDE_RC" "D-25 试图覆盖成 monitoring → 5（D-8 拒绝）"
OVERRIDE_RC=0
( COMPOSE_PROJECT=monitoring; compose_down >/dev/null 2>&1 ) || OVERRIDE_RC=$?
assert_eq "5" "$OVERRIDE_RC" "D-25 覆盖后的 compose_down 直接 5，不执行任何删除"
expect_call "down" no "D-25 覆盖被拒时未发起 down"

echo "== D-26 唯一出口与缺依赖的返回码 =="
if declare -F ledger_run_ext >/dev/null 2>&1; then
    pass "D-26 ledger_run_ext 由 deploy/lib/ledger.sh 提供（适配器不自己实现出口）"
else
    fail "D-26 未载入 ledger_run_ext"
fi
MISS_RC=0
( unset -f ledger_run_ext; _docker_ext docker info >/dev/null 2>&1 ) || MISS_RC=$?
assert_eq "70" "$MISS_RC" "D-26 缺 ledger_run_ext 时外部出口返回 70"
MISS_RC=0
( unset -f ledger_run_ext; _docker_probe network "$NET" >/dev/null 2>&1 ) || MISS_RC=$?
assert_eq "2" "$MISS_RC" "D-26 缺出口时探测返回 2（不得说成'不存在'）"

for f in "$DEPLOY/adapters/linux-docker/docker.sh" "$DEPLOY/adapters/linux-docker/compose.sh"; do
    # 判据：`docker` 出现在**命令位置**（行首或命令分隔符之后）且后跟真实子命令。
    # 这样 `_docker_ext docker ...`（唯一出口）与提示文案里的"无 docker 命令"都不算命中。
    bare="$(grep -nE '(^|[;&|({]|then|else|do)[[:space:]]*docker[[:space:]]+(network|image|ps|info|pull|compose|rmi|container|volume|system|version)' "$f" 2>/dev/null || true)"
    if [[ -z "$bare" ]]; then
        pass "D-26 $(basename "$f") 无裸 docker 调用（外部命令只经唯一出口）"
    else
        fail "D-26 $(basename "$f") 存在裸 docker 调用：$(printf '%s' "$bare" | head -3 | tr '\n' ' ')"
    fi
done

assert_eq "0022" "$UMASK_AT_START" "D-26 建目录前 umask=0022（不依赖调用方环境）"

echo "== D-27 R-58 责任面：谁才许含删除字面量 =="
# 只判**可执行行**：注释里写"本文件不提供 rmi"是说明，不是调用（R-58 针对的是实参/命令字面量）
code_hits() { # <pattern> <file...>
    grep -nE "$1" "${@:2}" 2>/dev/null | grep -vE '^[^:]*:[0-9]+:[[:space:]]*#' || true
}
if [[ -n "$(code_hits 'network rm' "$DEPLOY/adapters/linux-docker/compose.sh")" ]]; then
    fail "D-27 compose.sh 出现 network rm 字面量（网络只能由 docker.sh 删）"
else
    pass "D-27 compose.sh 不含 network rm（网络删除责任在 docker.sh）"
fi
if [[ -n "$(code_hits '(^|[^_[:alnum:]-])down([^_[:alnum:]-]|$)' "$DEPLOY/adapters/linux-docker/docker.sh")" ]]; then
    fail "D-27 docker.sh 出现 down（栈删除只能由 compose.sh 做）"
else
    pass "D-27 docker.sh 不含 down（容器删除责任在 compose.sh）"
fi
if [[ -n "$(code_hits '(^|[^_[:alnum:]-])rmi([^_[:alnum:]-]|$)' "$DEPLOY/adapters/linux-docker/"*.sh)" ]]; then
    fail "D-27 适配器出现 rmi（镜像 keep，平台不删镜像）"
else
    pass "D-27 适配器不含 rmi（镜像恒 keep，§4.4）"
fi

echo "== D-28 标签读取不被 stderr 噪音带偏（审计 B-R4）=="
docker_stub_reset
net_add_ours
: > "$STUB_STATE/label_noise"
expect_out 0 "D-28 值前面有 WARNING 行仍能读到标签" _docker_network_label "$NET" io.monitoring.session
assert_eq "$SESSION" "$LAST_OUT" "D-28 读到的是会话值，不是诊断行"
expect_rc 0 "D-28 噪音下身份复核仍通过（session 与 ID 均吻合）" \
    ledger_probe_resource docker-network "$NET" "$(net_id)" "$SESSION"
rm -f -- "$STUB_STATE/label_noise"
docker_stub_reset
docker_stub_add_network "$NET" "$(docker_stub_hex ours)" "io.monitoring.owner=$OWNER"
expect_rc 1 "D-28 缺该标签（<no value>）→ 1（不猜成有值）" _docker_network_label "$NET" io.monitoring.session

echo "== D-29 subnet/gateway 数值范围（审计 B-R5）=="
docker_stub_reset
expect_rc 1 "D-29 八位组越界 999.999.999.999/99 → 1，不递给 docker" \
    docker_res_create_network "n1" "999.999.999.999/99" "172.28.0.1" "io.monitoring.session=$SESSION"
expect_rc 1 "D-29 前缀越界 /33 → 1" \
    docker_res_create_network "n2" "172.28.0.0/33" "172.28.0.1" "io.monitoring.session=$SESSION"
expect_rc 1 "D-29 gateway 八位组越界 → 1" \
    docker_res_create_network "n3" "172.28.0.0/16" "172.28.0.300" "io.monitoring.session=$SESSION"
expect_call "network create" no "D-29 越界参数一条都没递给 docker"
expect_rc 0 "D-29 边界值 255.255.255.255/32 → 0（形状与范围都合法，由 docker 判语义）" \
    docker_res_create_network "n4" "255.255.255.255/32" "255.255.255.255" "io.monitoring.session=$SESSION"

echo "== D-30 镜像两个身份参数必须互证（审计 B-R6）=="
REF2="prom/alertmanager@sha256:$(docker_stub_hex 'digest:am')"
DIG2="${REF2#*@}"
OTHER_DIG="sha256:$(docker_stub_hex 'digest:am-other')"
docker_stub_reset
docker_stub_add_image "$REF2" "sha256:$(docker_stub_hex 'id:am')" "$DIG2"
expect_rc 1 "D-30 ref 的 digest 与期望不一致 → 1（拒绝执行，两个身份参数互证）" \
    docker_res_ensure_image "$REF2" "$OTHER_DIG"
expect_call "pull" no "D-30 参数互相矛盾时零拉取"
docker_stub_reset
NEAR="${DIG2%?}$( [[ "${DIG2: -1}" == "0" ]] && printf '1' || printf '0' )"
docker_stub_add_image "$REF2" "sha256:$(docker_stub_hex 'id:am')" "prom/alertmanager@$NEAR"
printf '%s\n' "$DIG2" > "$STUB_STATE/pull_digest"
expect_rc 0 "D-30 RepoDigest 只差最后一位（近似命中）→ 必须重拉后 0" docker_res_ensure_image "$REF2" "$DIG2"
expect_call "pull -- $REF2" yes "D-30 近似 RepoDigest 不算已存在（不靠子串命中）"

echo "== D-31 网络删除的两种非零诊断（审计 B-R8）=="
docker_stub_reset
: > "$STUB_STATE/daemon_fail"
RM_ERR="$(docker_res_remove_network "$NET" "$(docker_stub_hex ours)" "$SESSION" 2>&1 >/dev/null)" || true
RM_RC=0
( docker_res_remove_network "$NET" "$(docker_stub_hex ours)" "$SESSION" >/dev/null 2>&1 ) || RM_RC=$?
rm -f -- "$STUB_STATE/daemon_fail"
assert_eq "1" "$RM_RC" "D-31 daemon 不可达仍返回 1（未删成，不扩大返回码面）"
if grep -qF '无法判定' <<< "$RM_ERR"; then
    pass "D-31 daemon 不可达的诊断是'无法判定'，不是'已不存在'"
else
    fail "D-31 daemon 不可达被写成'已不存在'：$RM_ERR"
fi
docker_stub_reset
ABSENT_ERR="$(docker_res_remove_network "no-such-net" "$(docker_stub_hex ours)" "$SESSION" 2>&1 >/dev/null)" || true
if grep -qF '已不存在' <<< "$ABSENT_ERR"; then
    pass "D-31 对象确实不存在时诊断是'已不存在'"
else
    fail "D-31 对象不存在时诊断不准确：$ABSENT_ERR"
fi

echo "== D-32 compose ps JSON 的注入面（审计 B-R3；S-44 改判）=="
docker_stub_reset
# 审计 `S-44`：真机（Compose v2.33.1）的 `"Command":"\"/docker-entrypoint.…\""` 说明
# "含 `\"` 就整段判 2" 拦的是正常输出。改判后这一条断言的是**伪字段进不来**，不是"有转义就拒绝"：
# 值里那个 `\"Service\":\"grafana\"` 后面跟的是 `\` 而不是 `:`，所以既不计入重复键、也取不到值。
printf '%s\n' '{"Command":"echo \"Service\":\"grafana\"","Health":"healthy","ID":"abc123456789","Name":"p2-x","Service":"prometheus","State":"running"}' \
    > "$STUB_STATE/compose_ps"
expect_out 0 "D-32 值里嵌 \"Service\":\"grafana\" → 0，且取到的是真 Service（伪字段后跟 \\ 不是 :）" compose_ps
assert_eq "prometheus" "$(printf '%s\n' "$LAST_OUT" | cut -f1)" "D-32 服务名没有被值里的伪字段替换"
printf '%s\n' '{"Command":"echo \"Service\":\"grafana\"","Health":"healthy","ID":"abc123456789","Name":"p2-x","Service":"prometheus"}' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-32 转义把字符串撑开（少一个引号，行不闭合）→ 2（这才是该守的边界）" compose_ps
docker_stub_reset
printf '%s\n' '{"Health":"healthy","ID":"abc123456789","Name":"p2-x","Service":"prometheus","State":"weird"}' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-32 State 不在枚举内 → 2（形状白名单）" compose_ps

echo "== D-33 稳定身份摘要的生成与解析（唯一入口）=="
expect_out 0 "D-33 compose_stable_identity 生成成功" \
    compose_stable_identity "$COMPOSE_PROJECT" "$OWNER" "$GEN" "$ROOT_HASH" $STACK_SERVICES
assert_eq "$IDENT" "$LAST_OUT" "D-33 同一组字段生成的摘要逐字一致（可复算）"
if [[ "$(compose_stable_identity "$COMPOSE_PROJECT" "" "$GEN" "$ROOT_HASH" $STACK_SERVICES)" == "" ]]; then
    pass "D-33 缺 owner 时拒绝生成摘要（不输出半份身份）"
else
    fail "D-33 缺 owner 仍生成了摘要"
fi
BAD_RC=0
( _compose_ident_fields "project=x;owner=y" >/dev/null 2>&1 ) || BAD_RC=$?
assert_eq "2" "$BAD_RC" "D-33 摘要缺字段 → 2（判不了，不是外来）"

echo "== D-34 自审两处收紧（S-37 ②③）=="
docker_stub_reset
stack_ct_ok
STAGE1_IDENT="$(compose_stable_identity "$COMPOSE_PROJECT" "$OWNER" "stage1" "$ROOT_HASH" $STACK_SERVICES)"
docker_stub_reset
stack_ct_ok "$OWNER" "stage1" "$ROOT_HASH"
expect_rc 1 "D-34 摘要与标签同为 generation=stage1 → 1（代际不是 phase2，不是本平台）" \
    compose_probe_project "$COMPOSE_PROJECT" "$STAGE1_IDENT" "-"
docker_stub_reset
stack_ct_ok
: > "$STUB_STATE/ps_noise"
expect_rc 2 "D-34 docker ps 输出混入无制表符的诊断行 → 2（判不了，不判成外来）" \
    compose_probe_project "$COMPOSE_PROJECT" "$IDENT" "-"
rm -f -- "$STUB_STATE/ps_noise"

echo "== D-35 compose 版本行前面有 WARNING（审计 B37-05）=="
docker_stub_reset
printf '%s\n%s\n' \
    "WARNING: Error loading config file: /root/.docker/config.json: permission denied" \
    "Docker Compose version v2.24.0" > "$STUB_STATE/compose_version"
expect_rc 0 "D-35 版本行前面排着 WARNING → 仍判 v2（0），不误拒" compose_version_ok
printf '%s\n%s\n' "Docker Compose version v2.24.0" "WARNING: something" > "$STUB_STATE/compose_version"
expect_rc 0 "D-35 版本行后面跟着 WARNING → 0" compose_version_ok
printf '%s\n%s\n' "WARNING: x" "docker-compose version 1.29.2, build unknown" > "$STUB_STATE/compose_version"
expect_rc 1 "D-35 WARNING 之后是 v1 → 1（硬门槛不打折）" compose_version_ok
printf '%s\n' "WARNING: only noise, no version line" > "$STUB_STATE/compose_version"
expect_rc 1 "D-35 只有 WARNING、找不到版本行 → 1（不猜）" compose_version_ok
docker_stub_reset

echo "== D-36 镜像 ref 允许 registry 端口（审计 B37-04）=="
REG_REF="registry.example.com:5000/team/image@sha256:$(docker_stub_hex 'digest:reg')"
REG_DIG="${REG_REF#*@}"
docker_stub_reset
docker_stub_add_image "$REG_REF" "sha256:$(docker_stub_hex 'id:reg')" "$REG_DIG"
expect_out 0 "D-36 带端口的 registry ref 能解析到本地镜像（不再被形状判死）" _docker_probe image "$REG_REF"
expect_rc 0 "D-36 带端口的 registry ref 可 ensure（digest 相同）" docker_res_ensure_image "$REG_REF" "$REG_DIG"
expect_call "pull" no "D-36 本地已有该 digest 时零拉取"
BAD_REF="registry.example.com/te:am/image@sha256:$(docker_stub_hex 'digest:bad')"
expect_rc 1 "D-36 冒号出现在路径段（非 host 段）→ 1，仍按畸形 ref 拒" \
    docker_res_ensure_image "$BAD_REF" "${BAD_REF#*@}"
docker_stub_reset
expect_rc 0 "D-36 本地缺镜像时按带端口的完整 ref 拉取" docker_res_ensure_image "$REG_REF" "$REG_DIG"
expect_call "pull -- $REG_REF" yes "D-36 拉取实参与声明 ref 逐字相同（不截断端口）"

echo "== D-37 缺标签时空列不左移（审计 B37-08）=="
docker_stub_reset
stack_ct_ok "" "$GEN" "$ROOT_HASH"
expect_out 0 "D-37 归属视图可读出" _compose_project_labels_tsv
ROW1="$(printf '%s\n' "$LAST_OUT" | head -n 1)"
_compose_fields "$ROW1"
assert_eq "7" "$COMPOSE_NF" "D-37 owner 缺失时仍是 7 列（tab 没有被合并）"
assert_eq "" "${COMPOSE_FIELDS[4]}" "D-37 第 5 列（owner）是空串，没有被 generation 顶上来"
assert_eq "$GEN" "${COMPOSE_FIELDS[5]}" "D-37 第 6 列仍是 generation"
assert_eq "$ROOT_HASH" "${COMPOSE_FIELDS[6]}" "D-37 第 7 列仍是 root（没有左移）"
expect_rc 1 "D-37 结论不变（缺 owner → 1），但依据的是对的那一列" \
    compose_probe_project "$COMPOSE_PROJECT" "$IDENT" "-"
docker_stub_reset
printf '%s\n%s\n' \
    '{"Health":"","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}' \
    '{"Health":"","ID":"abcdef123457","Name":"p2-y","Service":"grafana","State":"running"}' \
    > "$STUB_STATE/compose_ps"
expect_out 0 "D-37 无健康检查（Health 空）的行可解析" compose_ps
PS_ROW="$(printf '%s\n' "$LAST_OUT" | head -n 1)"
_compose_fields "$PS_ROW"
assert_eq "4" "$COMPOSE_NF" "D-37 health 为空时最后一列仍是空串（生命周期视图列不左移）"
assert_eq "" "${COMPOSE_FIELDS[3]}" "D-37 第 4 列（health）为空，没有被 ID 顶上来"

echo "== D-38 数组形态 JSON 的拆分边界（审计 B37-07）=="
CID_A="$(docker_stub_hex 'cid:ja')"
CID_B="$(docker_stub_hex 'cid:jb')"
docker_stub_reset
printf '%s\n' "{\"Command\":\"echo }\",\"Health\":\"healthy\",\"ID\":\"$CID_A\",\"Name\":\"p2-prometheus\",\"Service\":\"prometheus\",\"State\":\"running\"}" \
    > "$STUB_STATE/compose_ps"
expect_rc 0 "D-38 字符串里带 } 的完整对象照常解析（不因数字符误判成坏行）" compose_ps
printf '%s\n' "[{\"Command\":\"a},{b\",\"Health\":\"healthy\",\"ID\":\"$CID_A\",\"Name\":\"p2-prometheus\",\"Service\":\"prometheus\",\"State\":\"running\"}" \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-38 数组被截断（括号/方括号配不平）→ 2，不把半截图当容器" compose_ps

echo "== D-39 身份解析不受 CWD 文件名影响（审计 B37-01/02）=="
GLOBDIR="$WORK/globdir"
mkdir -p "$GLOBDIR"
: > "$GLOBDIR/owner=evil"
: > "$GLOBDIR/prometheus"
GLOB_RC=0
( cd "$GLOBDIR" && _compose_ident_fields "project=$COMPOSE_PROJECT;owner=*;generation=$GEN;root=$ROOT_HASH;services=$STACK_SERVICES" >/dev/null 2>&1 ) || GLOB_RC=$?
assert_eq "2" "$GLOB_RC" "D-39 摘要里的 * 不会被展开成 owner=evil（形状不合 → 2）"
GLOB_RC=0
( cd "$GLOBDIR" && _compose_services_ok "prometheus" "*" >/dev/null 2>&1 ) || GLOB_RC=$?
assert_eq "1" "$GLOB_RC" "D-39 服务清单里的 * 不会命中 CWD 里的同名文件（判 1，不判相等）"
GLOB_RC=0
( cd "$GLOBDIR" && _compose_services_ok "prometheus grafana" "grafana,prometheus" >/dev/null 2>&1 ) || GLOB_RC=$?
assert_eq "0" "$GLOB_RC" "D-39 顺序不同的同一集合仍判相等（0）"

echo "== D-40 镜像身份 = 内容 digest（审计 B37-03 的契约）=="
REF3="prom/prometheus@sha256:$(docker_stub_hex 'digest:prom')"
DIG3="${REF3#*@}"
docker_stub_reset
docker_stub_add_image "$REF3" "sha256:$(docker_stub_hex 'id:prom')" \
    "mirror.example.com:5000/prom/prometheus@$DIG3"
expect_rc 0 "D-40 同 digest、不同仓库的 RepoDigest 视为同一份内容（内容寻址契约）" \
    docker_res_ensure_image "$REF3" "$DIG3"
expect_call "pull" no "D-40 命中内容身份即零拉取"
docker_stub_reset
docker_stub_add_image "$REF3" "sha256:$(docker_stub_hex 'id:prom')" \
    "prom/prometheus@sha256:$(docker_stub_hex 'digest:other')"
printf '%s\n' "$DIG3" > "$STUB_STATE/pull_digest"
expect_rc 0 "D-40 仓库相同、digest 不同 → 必须重拉后 0（§4.4）" docker_res_ensure_image "$REF3" "$DIG3"
expect_call "pull" yes "D-40 digest 不同时确实重拉，不沿用同名镜像"

echo "== D-41 compose ps 的三态判定（审计 S38-01 ①）=="
docker_stub_reset
printf '%s\n' "WARNING: Error loading config file: /root/.docker/config.json" > "$STUB_STATE/compose_ps"
expect_rc 2 "D-41 只有 WARNING、没有任何 JSON 对象 → 2（判不了，不是'没有容器'）" compose_ps
printf '%s\n' "some non-json diagnostic text" > "$STUB_STATE/compose_ps"
expect_rc 2 "D-41 只有非 JSON 诊断文本 → 2（命令成功但输出看不懂）" compose_ps
printf '%s\n' "[]" > "$STUB_STATE/compose_ps"
expect_rc 1 "D-41 空数组 [] → 1（明确无容器）" compose_ps
printf '%s\n' "[ ]" > "$STUB_STATE/compose_ps"
expect_rc 1 "D-41 带空白的空数组 [ ] → 1（明确无容器）" compose_ps
: > "$STUB_STATE/compose_ps"
expect_rc 1 "D-41 输出为空 → 1（明确无容器）" compose_ps
docker_stub_reset
{ printf '%s\n' "WARNING: Error loading config file: /root/.docker/config.json"; \
  printf '%s\n' '{"Command":"x","Health":"healthy","ID":"abcdef123456","Name":"p2-p","Project":"phase2-monitor-stack","Service":"prometheus","State":"running"}'; } \
  > "$STUB_STATE/compose_ps"
expect_rc 0 "D-41 WARNING 与合法 JSON 并存 → 0（跳过噪音照常解析）" compose_ps

echo "== D-42 身份摘要：解析与生成同一套规则（审计 S38-02）=="
expect_out 0 "D-42 生成器产出的摘要可被解析" _compose_ident_fields "$IDENT"
BAD_RC=0
( _compose_ident_fields "project=$COMPOSE_PROJECT;owner=$OWNER:x;generation=$GEN;root=$ROOT_HASH;services=$STACK_SERVICES" >/dev/null 2>&1 ) || BAD_RC=$?
assert_eq "2" "$BAD_RC" "D-42 owner 含冒号（生成器产不出）→ 2"
BAD_RC=0
( _compose_ident_fields "project=$COMPOSE_PROJECT;owner=$OWNER;generation=$GEN;root=$ROOT_HASH@0;services=$STACK_SERVICES" >/dev/null 2>&1 ) || BAD_RC=$?
assert_eq "2" "$BAD_RC" "D-42 root 含 @（生成器产不出）→ 2"
LONG_GEN="${GEN}${GEN}${GEN}${GEN}${GEN}${GEN}${GEN}${GEN}${GEN}${GEN}${GEN}${GEN}${GEN}${GEN}${GEN}${GEN}${GEN}"
BAD_RC=0
( _compose_ident_fields "project=$COMPOSE_PROJECT;owner=$OWNER;generation=$LONG_GEN;root=$ROOT_HASH;services=$STACK_SERVICES" >/dev/null 2>&1 ) || BAD_RC=$?
assert_eq "2" "$BAD_RC" "D-42 generation 超过生成器上限（32 字符）→ 2"
BAD_RC=0
( _compose_ident_fields "project=$COMPOSE_PROJECT;owner=$OWNER;generation=$GEN;root=$ROOT_HASH;services=$STACK_SERVICES;extra=1" >/dev/null 2>&1 ) || BAD_RC=$?
assert_eq "2" "$BAD_RC" "D-42 未知键 → 2（与生成器的五个字段一一对应）"
docker_stub_reset
stack_ct_ok
expect_rc 2 "D-42 形状坏的摘要 → 2，不判成 FOREIGN（形状坏 ≠ 他方资源）" \
    compose_probe_project "$COMPOSE_PROJECT" \
    "project=$COMPOSE_PROJECT;owner=$OWNER:x;generation=$GEN;root=$ROOT_HASH;services=$STACK_SERVICES" "-"

echo "== D-43 空 Health 与畸形 JSON 的兜底（自审）=="
docker_stub_reset
printf '%s\n' '{"Health":"","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}' \
    > "$STUB_STATE/compose_ps"
expect_rc 1 "D-43 Health 为空（无健康检查）→ wait_healthy 不报 healthy（1）" compose_wait_healthy 1 1
printf '%s\n' '{"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}{"Health":"healthy","ID":"abcdef123457","Name":"p2-y","Service":"grafana","State":"running"}' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-43 一行里挤了两个对象（State 出现两次）→ 2，不按一行一个容器少算" compose_ps
printf '%s\n' '{"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"} trailing-garbage' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-43 对象后面跟尾随垃圾（不以 } 收尾）→ 2" compose_ps
printf '%s\n' '{"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","Service":"grafana","State":"running"}' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-43 同键出现两次（重复字段）→ 2，不取第一个就信" compose_ps

echo "== D-44 重复键的空白形式（审计 S39-01）=="
docker_stub_reset
printf '%s\n' '{"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running","State" : "exited"}' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-44 \"State\" : \"exited\" 这种带空白的重复 State 也必须算重复 → 2（不许读成 healthy）" compose_ps
printf '%s\n' '{"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","Service" : "grafana","State":"running"}' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-44 \"Service\" : \"grafana\" 的重复 Service → 2" compose_ps
printf '%s\n' '{"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State" : "running"}' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-44 单键但写成 \"State\" : 形式 → 2（扁平解析只认紧凑写法，needs 转人工）" compose_ps
printf '%s\n' '{"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}' \
    > "$STUB_STATE/compose_ps"
expect_rc 0 "D-44 正常单字段对象 → 0（新的计数方式不漏判、不误判）" compose_ps

echo "== D-45 Publishers 嵌套数组与数组形态输出（审计 S39-02）=="
PUB='{"Command":"x","Health":"healthy","ID":"abcdef123456","Name":"p2-grafana","Project":"phase2-monitor-stack","Publishers":[{"URL":"0.0.0.0","TargetPort":3000,"PublishedPort":3000,"Protocol":"tcp"},{"URL":"0.0.0.0","TargetPort":3001,"PublishedPort":3001,"Protocol":"tcp"}],"Service":"grafana","State":"running"}'
docker_stub_reset
printf '%s\n' "$PUB" > "$STUB_STATE/compose_ps"
expect_out 0 "D-45 一个服务发布两个端口（Publishers 里就有 },{）→ 0，不再被劈成两半" compose_ps
assert_eq "grafana" "$(printf '%s\n' "$LAST_OUT" | cut -f1)" "D-45 解析出的服务名正是 grafana（列没错位）"
expect_rc 0 "D-45 这种行进得了健康等待（不会恒超时）" compose_wait_healthy 1 1
docker_stub_reset
{ printf '%s\n' "["
  printf '  %s,\n' "$PUB"
  printf '%s\n' '  {"Health":"healthy","ID":"abcdef123457","Name":"p2-prom","Service":"prometheus","State":"running"}'
  printf '%s\n' "]"; } > "$STUB_STATE/compose_ps"
expect_out 0 "D-45 数组形态 + 对象间空白换行 + 嵌套 Publishers → 0" compose_ps
assert_eq "2" "$(printf '%s\n' "$LAST_OUT" | grep -c .)" "D-45 数组形态切出 2 个对象（不合并、不少算）"
docker_stub_reset
printf '%s\n' '[{"Command":"a},{b","Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"},{"Health":"healthy","ID":"abcdef123457","Name":"p2-y","Service":"grafana","State":"running"}]' \
    > "$STUB_STATE/compose_ps"
expect_rc 0 "D-45 字符串里含 },{ 的合法数组 → 0（深度感知切分不切进字符串）" compose_ps

echo "== D-46 数组形态的结构校验（审计 S40-R01…R04 → S-41）=="
# 合法基线：两个对象，其中一个带两端口 Publishers（内部就有 },{）
ARR_OK='[{"Health":"healthy","ID":"abcdef123456","Name":"p2-grafana","Publishers":[{"URL":"0.0.0.0","TargetPort":3000},{"URL":"0.0.0.0","TargetPort":3001}],"Service":"grafana","State":"running"},{"Health":"healthy","ID":"abcdef123457","Name":"p2-prom","Service":"prometheus","State":"running"}]'
docker_stub_reset
printf '%s\n' "$ARR_OK" > "$STUB_STATE/compose_ps"
expect_out 0 "D-46-07 正常数组（多端口 Publishers + 两对象）→ 0" compose_ps
assert_eq "2" "$(printf '%s\n' "$LAST_OUT" | grep -c .)" "D-46-07 正常数组切出 2 个对象（不多不少）"
expect_rc 0 "D-46-07 正常数组进得了健康等待（n=2）→ 0" compose_wait_healthy 2 1
docker_stub_reset
printf '%s\n' '[{"Command":"a},{b","Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"},{"Health":"healthy","ID":"abcdef123457","Name":"p2-y","Service":"grafana","State":"running"}]' \
    > "$STUB_STATE/compose_ps"
expect_rc 0 "D-46-08 字符串里含 },{ 的合法数组 → 0（分隔符只认结构里那个）" compose_ps
docker_stub_reset
printf '%s\n' '[garbage {"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}]' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-46-01 对象前有垃圾字符 → 2（不许丢掉垃圾照常出对象）" compose_ps
printf '%s\n' '[{"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"} garbage]' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-46-02 对象后有垃圾字符 → 2" compose_ps
printf '%s\n' '[{"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}{"Health":"healthy","ID":"abcdef123457","Name":"p2-y","Service":"grafana","State":"running"}]' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-46-03 两个对象之间缺逗号 → 2（不许当成两个容器）" compose_ps
printf '%s\n' '[{"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"},]' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-46-04 数组尾随逗号 → 2（JSON 不允许，输出可能被截断）" compose_ps
printf '%s\n' '[,{"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}]' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-46-04b 数组开头就是逗号 → 2" compose_ps
printf '%s\n' '[1,2]' > "$STUB_STATE/compose_ps"
expect_rc 2 "D-46-05 元素不是对象（标量数组）→ 2，不判成'没有容器'" compose_ps
printf '%s\n' '[[1],{"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}]' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-46-05b 元素是嵌套数组、后面还跟着对象 → 2（顶层只允许对象元素）" compose_ps
printf '%s\n' '[{"Publishers":[},"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}]' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-46-06 括号类型错配（[ 被 } 关闭）→ 2（只数总深度会放过它）" compose_ps
printf '%s\n' '[{"Stack":[{"x":1}},"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}]' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-46-06b 括号类型错配的另一形态（{ 被 ] 关闭）→ 2" compose_ps
docker_stub_reset
stack_ct_ok
printf '%s\n' '[{"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}]' \
    > "$STUB_STATE/compose_ps"
expect_rc 0 "D-46 单对象数组（无嵌套）→ 0（收紧没伤到最简单形态）" compose_ps

echo "== D-47 多层嵌套与空白分隔的容忍度（审计 S41-09 的测试缺口）=="
docker_stub_reset
printf '%s\n' '[{"Extra":{"deep":{"deeper":[{"leaf":1},{"leaf":2}]}},"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}]' \
    > "$STUB_STATE/compose_ps"
expect_out 0 "D-47 三层嵌套 + 多层数组 → 0（收紧没把正常嵌套判坏）" compose_ps
assert_eq "1" "$(printf '%s\n' "$LAST_OUT" | grep -c .)" "D-47 多层嵌套仍只切出 1 个对象"
printf '%s\n' $'[\n\t{"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}\r\n\t,\t\r\n\t{"Health":"healthy","ID":"abcdef123457","Name":"p2-y","Service":"grafana","State":"running"}\n]' \
    > "$STUB_STATE/compose_ps"
expect_out 0 "D-48 对象之间用 Tab/CRLF/换行分隔 → 0（不因空白形态判 2）" compose_ps
assert_eq "2" "$(printf '%s\n' "$LAST_OUT" | grep -c .)" "D-48 空白分隔仍切出 2 个对象"
printf '%s\n' $'[{"Health":"healthy",\r\n"ID":"abcdef123456",\r\n"Name":"p2-x",\r\n"Service":"prometheus",\r\n"State":"running"}]' \
    > "$STUB_STATE/compose_ps"
expect_out 0 "D-48b 对象**内部**带 CRLF 折行 → 0（只折叠不判坏）" compose_ps
assert_eq "prometheus" "$(printf '%s\n' "$LAST_OUT" | cut -f1)" "D-48b 折行没把列挤错位（服务名仍是 prometheus）"
assert_eq "4" "$(printf '%s\n' "$LAST_OUT" | awk -F'\t' '{print NF}')" "D-48b 折行后仍是 4 列 TSV（compose_ps 只外露 Service/Name/State/Health）"
assert_eq "5" "$(_compose_ps_tsv | awk -F'\t' '{print NF}')" "D-48b 内层 TSV 仍是 5 列（ID 列没被折行吃掉）"
printf '%s\n' '[{"Command":"a\"{\"","Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}]' \
    > "$STUB_STATE/compose_ps"
expect_rc 0 "D-50 数组形态里值带转义引号 → 0（S-44 改判：真机正常输出就是这种）" compose_ps
printf '%s\n' '[{"Command":"a[,]{}","Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}]' \
    > "$STUB_STATE/compose_ps"
expect_rc 0 "D-49 字符串里塞满括号和逗号 → 0（字符串内不参与结构判断）" compose_ps
printf '%s\n' '[{"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"},{"Health":"healthy","ID":"abcdef123457","Name":"p2-y","Service":"grafana","State":"running"} trailing]' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-49b 已切出对象后才发现坏结构 → 2（部分输出不得当成完整列表）" compose_ps
printf '%s\n' '[{"Extra":[{"a":[{"b":[}]}]},"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}]' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-53 深层嵌套里的括号类型错配 → 2（栈不只在第一层管用）" compose_ps
docker_stub_reset
# 规模用例只测切分层：`_compose_ps_tsv` 每行要做 11 次命令替换，60 行就是 660 次 fork，
# 在 MSYS 上要几十秒；"大数组不丢对象"这个风险点本身在切分器，不在逐行校验。
BULK=''; BULK_OBJ='{"Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}'
for _i in $(seq 1 60); do BULK+="$BULK_OBJ"; (( _i < 60 )) && BULK+=','; done
expect_out 0 "D-52 60 个对象（约 6KB）的数组 → 0（规模上不报错）" _compose_split_array "$BULK"
assert_eq "60" "$(printf '%s\n' "$LAST_OUT" | grep -c .)" "D-52 60 个对象一个不少（不丢、不合并）"
printf '%s\n' "[$BULK_OBJ,$BULK_OBJ,$BULK_OBJ]" > "$STUB_STATE/compose_ps"
expect_rc 0 "D-52b 3 个对象的数组端到端 → 0" compose_ps

echo "== D-54 真机形态：Compose v2.33.1 的转义引号（S-44）=="
# 这一行是从 Ubuntu 实机 `docker compose -p phase2-probe ps --all --format json` 抄下来的形态：
# 20 个字段、`ExitCode` 是数字、`Command` 的值本身带引号（→ 输出里出现 `\"`）、
# `Labels` 里有 `\u003c` 转义、`Publishers` 是两端口（IPv4+IPv6）的对象数组。
REAL_LINE='{"Command":"\"/bin/prometheus --config.file=/etc/prometheus/prometheus.yml\"","CreatedAt":"2027-01-02 15:33:14 +0800 CST","ExitCode":0,"Health":"starting","ID":"6370ce2f1441","Image":"prom/prometheus:v2.51.0","Labels":"maintainer=Prometheus \u003cprometheus-developers@googlegroups.com\u003e,com.docker.compose.project=phase2-monitor-stack,com.docker.compose.service=prometheus","LocalVolumes":"0","Mounts":"","Name":"phase2-monitor-stack-prometheus-1","Names":"phase2-monitor-stack-prometheus-1","Networks":"phase2-monitor-stack_monitoring","Ports":"0.0.0.0:9090-\u003e9090/tcp, :::9090-\u003e9090/tcp","Project":"phase2-monitor-stack","Publishers":[{"URL":"0.0.0.0","TargetPort":9090,"PublishedPort":9090,"Protocol":"tcp"},{"URL":"::","TargetPort":9090,"PublishedPort":9090,"Protocol":"tcp"}],"RunningFor":"5 seconds","Service":"prometheus","Size":"0B","State":"running","Status":"Up 5 seconds (health: starting)"}'
docker_stub_reset
printf '%s\n' "$REAL_LINE" > "$STUB_STATE/compose_ps"
expect_out 0 "D-54 真机行（值里带 \"、Labels 带 \u003c、两端口 Publishers）→ 0（原来整段拒绝 `\"`，真实环境恒判 2）" compose_ps
assert_eq "prometheus" "$(printf '%s\n' "$LAST_OUT" | cut -f1)" "D-54 服务名解析正确"
assert_eq "phase2-monitor-stack-prometheus-1" "$(printf '%s\n' "$LAST_OUT" | cut -f2)" "D-54 容器名解析正确"
assert_eq "starting" "$(printf '%s\n' "$LAST_OUT" | cut -f4)" "D-54 Health=starting 被识别（不是空）"
printf '%s\n' "[$REAL_LINE]" > "$STUB_STATE/compose_ps"
expect_rc 0 "D-54 同一条真机行的数组形态 → 0" compose_ps
printf '%s\n' '{"Command":"echo \"}\" and \"{\"","Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}' \
    > "$STUB_STATE/compose_ps"
expect_rc 0 "D-54 值里有 \"}\" / \"{\" 也算得清括号（不会误判成坏行）" compose_ps
printf '%s\n' '{"Command":"x\"Service\":\"evil\"","Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}' \
    > "$STUB_STATE/compose_ps"
expect_out 0 "D-54 值里伪造的 \"Service\":\"evil\" 不被采信 → 仍判 0" compose_ps
assert_eq "prometheus" "$(printf '%s\n' "$LAST_OUT" | cut -f1)" "D-54 取到的仍是真 Service（伪字段后面跟的是 \\ 不是 :）"
printf '%s\n' '{"Command":"a\","Health":"healthy","ID":"abcdef123456","Name":"p2-x","Service":"prometheus","State":"running"}' \
    > "$STUB_STATE/compose_ps"
expect_rc 2 "D-54 转义少一个（字符串真的没闭合）→ 2，不猜" compose_ps
printf '%s\n' "$REAL_LINE" > "$STUB_STATE/compose_ps"
expect_rc 1 "D-55 Health=starting 时 wait_healthy 不报 healthy（超时 1s → 1）" compose_wait_healthy 1 1

finish_case "docker-adapter"


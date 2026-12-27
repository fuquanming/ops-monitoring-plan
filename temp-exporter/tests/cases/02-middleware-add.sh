#!/usr/bin/env bash
# 用例 02：middleware-add 四类入口 dry-run、Nacos 实际写入/apply、候选冲突不写正式文件
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../lib/test-helpers.sh"

new_workspace >/dev/null
WORK="$TEST_WORKSPACE"
ROOT="$WORK/root"
STUB="$WORK/bin"
PKG="$WORK/phase1-copy"
mkdir -p "$ROOT/etc/env" "$ROOT/etc/inventory" "$ROOT/state" "$ROOT/tls" "$ROOT/backups" "$ROOT/logs" "$ROOT/run" "$ROOT/etc/compose" "$STUB"

copy_phase1_for_test "$PKG"
disable_root_check_in_lib "$PKG"
disable_root_check_in_render "$PKG"
stub "$STUB/promtool" '#!/usr/bin/env bash
exit 0'
stub "$STUB/flock" '#!/usr/bin/env bash
exit 0'
stub "$STUB/ss" '#!/usr/bin/env bash
exit 0'
stub "$STUB/systemctl" '#!/usr/bin/env bash
exit 0'
stub "$STUB/getent" '#!/usr/bin/env bash
exit 2'

cp "$PHASE1_DIR/deploy/inventory/prod.env.example" "$ROOT/etc/env/prod.env"
cp "$PHASE1_DIR/deploy/inventory/hosts.tsv.example" "$ROOT/etc/inventory/hosts.tsv"
cp "$PHASE1_DIR/deploy/monitor/docker-compose.yml" "$ROOT/etc/compose/docker-compose.yml"
printf '# middleware\n' > "$ROOT/etc/inventory/middleware.tsv"
printf '# services\n' > "$ROOT/etc/inventory/services.tsv"
printf 'gateway\tserver1\t8080\t/metrics/jvm/gateway\tenv=prod;tier=gateway\ttrue\t192.168.1.2\n' > "$ROOT/etc/inventory/jvm.tsv"
printf '{"host":"server3","role":"monitor"}\n' > "$ROOT/state/version.json"
printf 'dir|%s|\n' "$ROOT" > "$ROOT/state/manifest.list"
for f in ca.crt prometheus.crt prometheus.key; do printf 'test\n' > "$ROOT/tls/$f"; done

run_middleware_add() {
    local input="$1"; shift
    # 剩余参数为附加选项（例如 --dry-run）；不传则实际写入
    printf '%b' "$input" | PATH="$STUB:$PATH" bash "$PKG/monitoring-ctl.sh" middleware-add --root "$ROOT" "$@" 2>&1
}

echo "== dry-run：Nacos / RabbitMQ / Redis Exporter 分支 =="
out="$(run_middleware_add '1\nnacos\n\nserver2\nprod\n\n\n\n1\n\n\n\n' --dry-run)"; rc=$?
assert_eq "0" "$rc" "Nacos dry-run 返回 0"
if [[ "$out" == *"component=nacos;env=prod"* && "$out" == *"/metrics/mw/nacos"* && "$out" == *"/nacos/actuator/health"* ]]; then
    pass "Nacos dry-run 输出默认路由/health_path/标签"
else
    fail "Nacos dry-run 输出不符：$(printf '%s' "$out" | tail -5 | tr '\n' ' ')"
fi

out="$(run_middleware_add '2\nrabbitmq\ny\n\nserver2\nprod\n\n\n\n1\n\n\n\n' --dry-run)"; rc=$?
assert_eq "0" "$rc" "RabbitMQ 确认提示后 dry-run 返回 0"
if [[ "$out" == *"15692"* && "$out" == *"/metrics/mw/rabbitmq"* && "$out" == *"component=rabbitmq;env=prod"* ]]; then
    pass "RabbitMQ dry-run 输出端口/路由/标签"
else
    fail "RabbitMQ dry-run 输出不符：$(printf '%s' "$out" | tail -6 | tr '\n' ' ')"
fi

out="$(run_middleware_add '3\nredis\n\nserver1\nprod\n\n\n\n1\n\n\n\n' --dry-run)"; rc=$?
assert_eq "0" "$rc" "Redis Exporter 类 dry-run 返回 0"
if [[ "$out" == *"install-exporter.sh install redis"* && "$out" == *"/metrics/mw/redis"* && "$out" == *"component=redis;env=prod"* ]]; then
    pass "Redis Exporter 类 dry-run 提示调用 install-exporter.sh 并生成默认行"
else
    fail "Redis dry-run 输出不符：$(printf '%s' "$out" | tail -6 | tr '\n' ' ')"
fi

echo "== Nacos 实际写入（临时副本 + 桩环境）=="
# 输入：类别1/组件nacos/名称空/host server2/env prod/tier空/team空/port空/上游1/route空/upath空/health空/apply y
out="$(run_middleware_add '1\nnacos\n\nserver2\nprod\n\n\n\n1\n\n\n\ny\n')"; rc=$?
assert_eq "0" "$rc" "Nacos middleware-add 实际写入返回 0"
if grep -q $'^nacos\tserver2\t8848\t/metrics/mw/nacos\t/nacos/actuator/prometheus\tcomponent=nacos;env=prod\ttrue\t127.0.0.1\t/nacos/actuator/health$' "$ROOT/etc/inventory/middleware.tsv"; then
    pass "middleware.tsv 写入 Nacos 行（含 component/env/route/health_path/upstream_host）"
else
    fail "middleware.tsv 行不符：$(grep '^nacos' "$ROOT/etc/inventory/middleware.tsv" || true)"
fi
assert_contains "$ROOT/etc/prometheus/targets/middleware.json" '"name":"nacos"' "apply 生成 middleware.json 含 Nacos"
assert_contains "$ROOT/etc/prometheus/targets/middleware-health.json" 'https://192.168.1.1:9443/health/mw/nacos' "apply 生成 middleware-health.json 含 Nacos 健康探测"
if ls -d "$ROOT/backups"/middleware.tsv.pre-mw-add-* >/dev/null 2>&1; then pass "middleware-add 生成 middleware.tsv 备份"; else fail "未找到 pre-mw-add 备份"; fi

echo "== 候选冲突预校验失败时不写正式文件 =="
before="$(sha256sum "$ROOT/etc/inventory/middleware.tsv" | awk '{print $1}')"
# RabbitMQ 类型 + route 与已有 nacos 冲突；最后不需要 apply 确认（预校验失败即退出）
out="$(run_middleware_add '2\nrabbitmq\ny\nrabbitmq\nserver2\nprod\n\n\n\n1\n/metrics/mw/nacos\n\n\n')"; rc=$?
after="$(sha256sum "$ROOT/etc/inventory/middleware.tsv" | awk '{print $1}')"
if [[ $rc -ne 0 && "$before" == "$after" ]]; then
    pass "route 重复候选预校验失败且 middleware.tsv 未变"
else
    fail "冲突预校验异常（rc=$rc，hash_before=$before，hash_after=$after，输出：$(printf '%s' "$out" | tail -4 | tr '\n' ' ')）"
fi

finish_case "02-middleware-add"

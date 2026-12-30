#!/usr/bin/env bash
# 用例 01：render-config 中间件标签/health_path/路由/targets/规则/受管规则基线
# 只读调用 phase1；apply 测试在临时副本中禁用 root 检查，不改源目录。
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../lib/test-helpers.sh"

new_workspace >/dev/null
WORK="$TEST_WORKSPACE"
ROOT="$WORK/root"
INV="$ROOT/etc/inventory"
STUB="$WORK/bin"
PKG="$WORK/phase1-copy"
mkdir -p "$ROOT/etc/env" "$INV" "$ROOT/state" "$ROOT/tls" "$ROOT/backups" "$ROOT/etc/compose" "$STUB"

copy_phase1_for_test "$PKG"
disable_root_check_in_render "$PKG"
stub "$STUB/promtool" '#!/usr/bin/env bash
exit 0'
stub "$STUB/flock" '#!/usr/bin/env bash
exit 0'
# 路由 apply 在 command -v openresty 命中时会跑真实 openresty -t + reload_openresty（真实 systemctl）。
# 本用例只验渲染内容，不依赖也不得触碰宿主机 OpenResty（否则装了 openresty 的机器会假红、且会真 reload 现网）。
stub "$STUB/openresty" '#!/usr/bin/env bash
exit 0'
stub "$STUB/systemctl" '#!/usr/bin/env bash
exit 0'

cp "$PHASE1_DIR/deploy/inventory/prod.env.example" "$ROOT/etc/env/prod.env"
# 主机清单用 TEST-NET 段生成，不复制示例里的 192.168.1.x：
# render-config 会用 ip 地址反查 hosts.tsv 判定本机身份，示例 IP 一旦撞上执行机真实网卡，
# --host server2 就会被「只能在目标主机上渲染」拒绝，结果随机器漂移（SERVER3 eno4=192.168.1.3 即此例）。
printf '%s\n' \
    $'server1\thost\t192.0.2.2\t9443\tserver1\t192.0.2.2\ttrue' \
    $'server2\thost\t192.0.2.1\t9443\tserver2\t192.0.2.1\ttrue' \
    $'server3\tmonitor\t192.0.2.3\t9443\tserver3\t172.31.240.1\ttrue' \
    > "$INV/hosts.tsv"
cp "$PHASE1_DIR/deploy/monitor/docker-compose.yml" "$ROOT/etc/compose/docker-compose.yml"
printf 'gateway\tserver1\t8080\t/metrics/jvm/gateway\tenv=prod;tier=gateway\ttrue\t192.168.1.2\n' > "$INV/jvm.tsv"
printf '# services\n' > "$INV/services.tsv"
printf '{"host":"server3","role":"monitor"}\n' > "$ROOT/state/version.json"
for f in ca.crt prometheus.crt prometheus.key; do printf 'test\n' > "$ROOT/tls/$f"; done

write_valid_middleware_rows() {
    cat > "$INV/middleware.tsv" <<'EOF'
nacos	server2	8848	/metrics/mw/nacos	/nacos/actuator/prometheus	component=nacos;env=prod	true	192.168.1.1	/nacos/actuator/health
rabbitmq	server2	15692	/metrics/mw/rabbitmq	/metrics	component=rabbitmq;env=prod	true	127.0.0.1
redis	server1	9121	/metrics/mw/redis	/metrics	component=redis;env=prod	true	127.0.0.1
xxl-job	server2	8080	/metrics/mw/xxl-job	/xxl-job-admin/actuator/prometheus	component=xxl-job;env=prod	true	192.168.1.1	/xxl-job-admin/actuator/health
EOF
}

echo "== render-config 合法/非法清单 =="
write_valid_middleware_rows
out="$(PATH="$STUB:$PATH" bash "$PHASE1_DIR/deploy/render/render-config.sh" --dry-run --root "$ROOT" --inventory-dir "$INV" 2>&1)"; rc=$?
assert_eq "0" "$rc" "合法 4 组件中间件 dry-run 返回 0"
if [[ "$out" == *"middleware=4 middleware-health=2"* ]]; then pass "dry-run 汇总 middleware=4 middleware-health=2"; else fail "dry-run 汇总不符：$(printf '%s' "$out" | tail -3 | tr '\n' ' ')"; fi
if [[ "$out" == *"rule_files: jvm.yml middleware.yml"* ]]; then pass "dry-run 规则包含 jvm.yml 与 middleware.yml"; else fail "rule_files 汇总不符"; fi

check_bad_row() {
    local label="$1" row="$2" expected="$3"
    printf '%s\n' "$row" > "$INV/middleware.tsv"
    local out rc
    out="$(PATH="$STUB:$PATH" bash "$PHASE1_DIR/deploy/render/render-config.sh" --dry-run --root "$ROOT" --inventory-dir "$INV" 2>&1)"; rc=$?
    if [[ $rc -ne 0 && "$out" == *"[清单错误]"* && "$out" == *"$expected"* ]]; then
        pass "$label 被拒绝（$expected）"
    else
        fail "$label 未被正确拒绝（rc=$rc，输出：$(printf '%s' "$out" | tail -3 | tr '\n' ' ')）"
    fi
}
check_bad_row "缺 component" $'nacos\tserver2\t8848\t/metrics/mw/nacos\t/nacos/actuator/prometheus\tenv=prod\ttrue\t127.0.0.1' "缺少必填标签 component"
check_bad_row "缺 env" $'nacos\tserver2\t8848\t/metrics/mw/nacos\t/nacos/actuator/prometheus\tcomponent=nacos\ttrue\t127.0.0.1' "缺少必填标签 env"
check_bad_row "覆盖 name" $'nacos\tserver2\t8848\t/metrics/mw/nacos\t/nacos/actuator/prometheus\tname=x;component=nacos;env=prod\ttrue\t127.0.0.1' "系统保留标签"
check_bad_row "非法 component" $'nacos\tserver2\t8848\t/metrics/mw/nacos\t/nacos/actuator/prometheus\tcomponent=Bad;env=prod\ttrue\t127.0.0.1' "component"
check_bad_row "非法 tier" $'nacos\tserver2\t8848\t/metrics/mw/nacos\t/nacos/actuator/prometheus\tcomponent=nacos;env=prod;tier=bad\ttrue\t127.0.0.1' "tier"
check_bad_row "未知 label 键" $'nacos\tserver2\t8848\t/metrics/mw/nacos\t/nacos/actuator/prometheus\tcomponent=nacos;env=prod;foo=bar\ttrue\t127.0.0.1' "仅允许 component/env/tier/team"
check_bad_row "保留路由" $'nacos\tserver2\t8848\t/health/mw/nacos\t/nacos/actuator/prometheus\tcomponent=nacos;env=prod\ttrue\t127.0.0.1' "固定/自动路由冲突"
check_bad_row "非法 health_path" $'nacos\tserver2\t8848\t/metrics/mw/nacos\t/nacos/actuator/prometheus\tcomponent=nacos;env=prod\ttrue\t127.0.0.1\t../bad' "health_path 非法"

echo "== render-config apply：targets / 规则 / 路由 =="
write_valid_middleware_rows
out="$(PATH="$STUB:$PATH" bash "$PKG/deploy/render/render-config.sh" --apply --root "$ROOT" --inventory-dir "$INV" 2>&1)"; rc=$?
assert_eq "0" "$rc" "monitor apply 返回 0"
MW_JSON="$ROOT/etc/prometheus/targets/middleware.json"
MW_HEALTH_JSON="$ROOT/etc/prometheus/targets/middleware-health.json"
assert_contains "$MW_JSON" '"name":"nacos"' "middleware.json 含 Nacos 实例"
assert_contains "$MW_JSON" '"component":"nacos"' "middleware.json 含 component 标签"
assert_contains "$MW_JSON" '"env":"prod"' "middleware.json 含 env 标签"
assert_contains "$MW_HEALTH_JSON" 'https://192.0.2.1:9443/health/mw/nacos' "middleware-health.json 含 Nacos 健康探测"
assert_contains "$MW_HEALTH_JSON" 'https://192.0.2.1:9443/health/mw/xxl-job' "middleware-health.json 含 xxl-job 健康探测"
assert_not_contains "$MW_HEALTH_JSON" 'health/mw/rabbitmq' "middleware-health.json 不包含未配置 health_path 的 RabbitMQ"
assert_contains "$ROOT/etc/prometheus/prometheus.yml" 'job_name: middleware-health' "prometheus.yml 含 middleware-health job"
assert_contains "$ROOT/etc/prometheus/prometheus.yml" "files: ['/etc/prometheus/targets/middleware-health.json']" "prometheus.yml 引用 middleware-health targets"
assert_contains "$ROOT/etc/prometheus/prometheus.yml" '  - /etc/prometheus/rules/middleware.yml' "rule_files 包含 middleware.yml"
assert_file_exists "$ROOT/etc/prometheus/rules/middleware.yml" "受管规则 middleware.yml 已安装"
assert_contains "$ROOT/state/prometheus-rules-managed.list" 'middleware.yml' "受管规则状态清单记录 middleware.yml"

# 路由：独立临时根（无 version.json）执行 --host server2，验证 Nacos 指标+健康、RabbitMQ 仅指标、xxl-job 健康
ROUTE_ROOT="$WORK/route-root"
mkdir -p "$ROUTE_ROOT/etc/inventory"
cp "$INV/hosts.tsv" "$INV/jvm.tsv" "$INV/middleware.tsv" "$INV/services.tsv" "$ROUTE_ROOT/etc/inventory/"
out="$(PATH="$STUB:$PATH" bash "$PKG/deploy/render/render-config.sh" --apply --host server2 --root "$ROUTE_ROOT" --inventory-dir "$ROUTE_ROOT/etc/inventory" 2>&1)"; rc=$?
assert_eq "0" "$rc" "server2 路由 apply 返回 0"
NACOS_ROUTE="$ROUTE_ROOT/etc/openresty/routes/middleware-nacos.conf"
RABBIT_ROUTE="$ROUTE_ROOT/etc/openresty/routes/middleware-rabbitmq.conf"
XXL_ROUTE="$ROUTE_ROOT/etc/openresty/routes/middleware-xxl-job.conf"
assert_contains "$NACOS_ROUTE" 'location = /metrics/mw/nacos' "Nacos 路由含指标 location"
assert_contains "$NACOS_ROUTE" 'location = /health/mw/nacos' "Nacos 路由含健康 location"
assert_contains "$NACOS_ROUTE" 'proxy_pass http://192.168.1.1:8848/nacos/actuator/prometheus;' "Nacos 指标 proxy_pass 正确"
assert_contains "$NACOS_ROUTE" 'proxy_pass http://192.168.1.1:8848/nacos/actuator/health;' "Nacos 健康 proxy_pass 正确"
assert_contains "$RABBIT_ROUTE" 'proxy_pass http://127.0.0.1:15692/metrics;' "RabbitMQ proxy_pass 正确"
assert_not_contains "$RABBIT_ROUTE" 'location = /health/mw/rabbitmq' "RabbitMQ 无健康 location"
assert_contains "$XXL_ROUTE" 'location = /health/mw/xxl-job' "xxl-job 路由含健康 location"
assert_contains "$XXL_ROUTE" 'proxy_pass http://192.168.1.1:8080/xxl-job-admin/actuator/health;' "xxl-job 健康 proxy_pass 正确"

echo "== 禁用旧行 health_path 不覆盖启用行路由 =="
cat > "$ROUTE_ROOT/etc/inventory/middleware.tsv" <<'EOF'
nacos	server2	8848	/metrics/mw/nacos	/nacos/actuator/prometheus	component=nacos;env=prod	false	127.0.0.1	/disabled/wrong
nacos	server2	8848	/metrics/mw/nacos	/nacos/actuator/prometheus	component=nacos;env=prod	true	192.168.1.1	/nacos/actuator/health
EOF
out="$(PATH="$STUB:$PATH" bash "$PKG/deploy/render/render-config.sh" --apply --host server2 --root "$ROUTE_ROOT" --inventory-dir "$ROUTE_ROOT/etc/inventory" 2>&1)"; rc=$?
assert_eq "0" "$rc" "禁用旧行 + 启用新行 apply 返回 0"
assert_contains "$ROUTE_ROOT/etc/openresty/routes/middleware-nacos.conf" 'proxy_pass http://192.168.1.1:8848/nacos/actuator/health;' "启用行健康路径生效"
assert_not_contains "$ROUTE_ROOT/etc/openresty/routes/middleware-nacos.conf" '/disabled/wrong' "禁用旧行健康路径不生效"

finish_case "01-render-config"

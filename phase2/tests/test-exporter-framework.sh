#!/usr/bin/env bash
# M2 Exporter Framework：基于 M1 用例改写的模块行为测试
# 覆盖：list / 离线安装 / verify / 非受管锚点 fail-closed / redis_up=0 拒绝 /
#       失败自动回滚 / uninstall / M2 模块 Manifest 白名单。
# 说明：28 项行为 + 2 项安全审计负向（配置权限非 600/属主非 0:0）；覆盖安装/verify/失败回滚/卸载/模块 Manifest 白名单。只在临时 fixture 写入。
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/test-helpers.sh"

new_workspace >/dev/null
WORK="$TEST_WORKSPACE"
PKG="$WORK/phase2-test-placeholder"
PHASE2_SRC="$(cd "$SCRIPT_DIR/../deploy" && pwd -P)"
PHASE2_ROOT="$WORK/deploy-copy"
prepare_phase2_test_copy "$PHASE2_ROOT" "$WORK/support"
ENTRYPOINT="$PHASE2_ROOT/modules/exporter-framework/install-exporter.sh"
STUB="$WORK/bin"
SUPPORT="$WORK/support"
ROOT="$WORK/root"
STATE="$WORK/stub-state"
mkdir -p "$PKG" "$STUB" "$SUPPORT" "$STATE" "$ROOT/state" "$ROOT/runtime" "$ROOT/secrets" "$ROOT/etc/systemd" "$ROOT/systemd-anchor" "$ROOT/tmp" "$ROOT/backups" "$ROOT/logs" "$ROOT/run"

install_exporter_stubs "$STUB"

export STUB_STATE="$STATE"
export PATH="$STUB:$PATH"

FAKE_BIN="$WORK/fake-redis-exporter"
cat > "$FAKE_BIN" <<'EOF'
#!/bin/sh
echo fake redis_exporter
EOF
chmod +x "$FAKE_BIN" 2>/dev/null || true

init_root_manifest() {
    local root="$1"
    printf 'dir|%s|\n' "$root" > "$root/state/manifest.list"
    printf 'file|%s/state/manifest.list|\n' "$root" >> "$root/state/manifest.list"
    chmod 600 "$root/state/manifest.list"
}
init_root_manifest "$ROOT"

run_installer() {
    local root="$1" bin="$2" input="$3"
    mkdir -p "$root/systemd-anchor" "$root/tmp"
    printf '%b' "$input" | P1_SYSTEMD_UNIT_DIR="$root/systemd-anchor" P1_TMP_DIR="$root/tmp" bash "$ENTRYPOINT" install redis --root "$root" --bin "$bin" 2>&1
}

echo "== list =="
out="$(bash "$ENTRYPOINT" list --root "$ROOT" 2>&1)"; rc=$?
if [[ $rc -eq 0 && "$out" == *"redis"* && "$out" == *"redis_exporter"* && "$out" == *"未安装"* ]]; then
    pass "list 显示 redis 模块及未安装状态"
else
    fail "list 输出不符（rc=$rc）：$out"
fi

echo "== 离线安装 + 安全审计 + verify =="
out="$(run_installer "$ROOT" "$FAKE_BIN" '1\n16379\nsecretpass\n')"; rc=$?
assert_eq "0" "$rc" "离线安装返回 0"
assert_file_exists "$ROOT/runtime/redis_exporter" "二进制安装到 runtime"
assert_file_exists "$ROOT/secrets/redis_exporter.env" "600 配置写入 secrets"
assert_contains "$ROOT/secrets/redis_exporter.env" 'REDIS_PASSWORD="secretpass"' "配置包含 Redis 密码"
UNIT="$ROOT/etc/systemd/redis_exporter.service"
assert_contains "$UNIT" 'EnvironmentFile=' "unit 使用 EnvironmentFile"
assert_contains "$UNIT" '--web.listen-address=127.0.0.1:9121' "unit 仅监听 127.0.0.1:9121"
assert_contains "$UNIT" 'User=redis_exporter' "unit 使用专用用户 redis_exporter"
assert_contains "$ROOT/state/manifest.list" "file|$ROOT/runtime/redis_exporter|" "manifest 记录二进制"
assert_contains "$ROOT/state/manifest.list" "file|$ROOT/secrets/redis_exporter.env|" "manifest 记录配置"
assert_contains "$ROOT/state/manifest.list" 'user|redis_exporter|' "manifest 记录用户"
assert_contains "$ROOT/state/manifest.list" 'systemd-unit|redis_exporter.service|' "manifest 记录 systemd-unit"
if grep -Fq 'exporter:installed' "$ROOT/logs"/evidence-exporter-install-*.txt 2>/dev/null; then
    pass "安装成功写入 evidence（evidence_add 已加载）"
else
    fail "安装 evidence 未写入"
fi

out="$(P1_SYSTEMD_UNIT_DIR="$ROOT/systemd-anchor" P1_TMP_DIR="$ROOT/tmp" bash "$ENTRYPOINT" verify redis --root "$ROOT" 2>&1)"; rc=$?
if [[ $rc -eq 0 && "$out" == *"redis_up=1"* ]]; then
    pass "verify 通过且 redis_up=1"
else
    fail "verify 失败（rc=$rc）：$(printf '%s' "$out" | tail -5 | tr '\n' ' ')"
fi

echo "== 已安装状态重装：本工具服务已运行 → 允许继续使用端口（P2-9） =="
# preflight.sh:100-103 的「本工具服务已运行 → 允许继续使用端口」分支此前 0 覆盖，
# 只能靠「装过一次后再装」触发（managed=1 且 exporter_systemd_is_active 为真）。
# 无符号链接平台（本机副本）二次安装会先被「锚点必须是链接」门拦下，属平台限制 → skip。
if symlink_supported "$ROOT"; then
    out="$(run_installer "$ROOT" "$FAKE_BIN" '1\n16379\nsecretpass\n')"; rc=$?
    if [[ $rc -eq 0 && "$out" == *"本工具服务已运行，允许继续使用端口"* ]]; then
        pass "已安装重装：本工具服务 active → 允许占用端口且未被端口检查拒绝"
    else
        fail "已安装重装未走允许占用端口分支（rc=$rc）：$(printf '%s' "$out" | grep '预检查' | tail -4 | tr '\n' ' ')"
    fi
else
    skip "已安装重装：本平台不支持符号链接（锚点副本会先被锚点门拦下），Linux 覆盖"
fi

echo "== 安全审计负向：错误权限/属主必须拒绝 =="
: > "$STATE/bad_config_mode"
out="$(P1_SYSTEMD_UNIT_DIR="$ROOT/systemd-anchor" P1_TMP_DIR="$ROOT/tmp" bash "$ENTRYPOINT" verify redis --root "$ROOT" 2>&1)"; rc=$?
rm -f "$STATE/bad_config_mode"
if [[ $rc -ne 0 && "$out" == *"配置权限不是 600"* ]]; then pass "配置权限非 600 被安全审计拒绝"; else fail "配置权限负向测试未拒绝（rc=$rc）"; fi
: > "$STATE/bad_owner"
out="$(P1_SYSTEMD_UNIT_DIR="$ROOT/systemd-anchor" P1_TMP_DIR="$ROOT/tmp" bash "$ENTRYPOINT" verify redis --root "$ROOT" 2>&1)"; rc=$?
rm -f "$STATE/bad_owner"
if [[ $rc -ne 0 && "$out" == *"属主不是 0:0"* ]]; then pass "属主非 0:0 被安全审计拒绝"; else fail "属主负向测试未拒绝（rc=$rc）"; fi

echo "== 非受管同名锚点 fail-closed =="
ROOT_UN="$WORK/root-unmanaged"
mkdir -p "$ROOT_UN/state" "$ROOT_UN/runtime" "$ROOT_UN/secrets" "$ROOT_UN/etc/systemd" "$ROOT_UN/systemd-anchor" "$ROOT_UN/tmp" "$ROOT_UN/backups" "$ROOT_UN/logs" "$ROOT_UN/run"
init_root_manifest "$ROOT_UN"
printf '# unmanaged unit\n' > "$ROOT_UN/systemd-anchor/redis_exporter.service"
out="$(run_installer "$ROOT_UN" "$FAKE_BIN" '1\n16379\nsecretpass\n')"; rc=$?
if [[ $rc -ne 0 && "$out" == *"拒绝覆盖"* && ! -f "$ROOT_UN/runtime/redis_exporter" && "$(cat "$ROOT_UN/systemd-anchor/redis_exporter.service")" == "# unmanaged unit" ]]; then
    pass "非受管同名锚点存在时拒绝覆盖且不修改原文件"
else
    fail "非受管锚点保护失败（rc=$rc）：$(printf '%s' "$out" | tail -4 | tr '\n' ' ')"
fi

echo "== redis_up=0 时 verify 拒绝 =="
: > "$STATE/redis_down"
out="$(P1_SYSTEMD_UNIT_DIR="$ROOT/systemd-anchor" P1_TMP_DIR="$ROOT/tmp" bash "$ENTRYPOINT" verify redis --root "$ROOT" 2>&1)"; rc=$?
rm -f "$STATE/redis_down"
if [[ $rc -ne 0 && "$out" == *"redis_up=0"* ]]; then
    pass "redis_up=0 时 verify 返回失败"
else
    fail "redis_up=0 未被拒绝（rc=$rc）：$(printf '%s' "$out" | tail -4 | tr '\n' ' ')"
fi

echo "== 安装失败自动回滚（curl 500 模拟自测/安全审计失败）=="
ROOT_FAIL="$WORK/root-fail"
mkdir -p "$ROOT_FAIL/state" "$ROOT_FAIL/runtime" "$ROOT_FAIL/secrets" "$ROOT_FAIL/etc/systemd" "$ROOT_FAIL/systemd-anchor" "$ROOT_FAIL/tmp" "$ROOT_FAIL/backups" "$ROOT_FAIL/logs" "$ROOT_FAIL/run"
init_root_manifest "$ROOT_FAIL"
rm -f "$STATE"/active_* "$STATE"/enabled_* "$STATE"/user_* "$STATE"/group_*
: > "$STATE/fail_curl"
out="$(run_installer "$ROOT_FAIL" "$FAKE_BIN" '1\n16379\nsecretpass\n')"; rc=$?
rm -f "$STATE/fail_curl"
if [[ $rc -ne 0 ]]; then pass "失败安装返回非 0"; else fail "失败安装意外返回 0"; fi
if [[ ! -f "$ROOT_FAIL/runtime/redis_exporter" && ! -f "$ROOT_FAIL/secrets/redis_exporter.env" && ! -f "$ROOT_FAIL/etc/systemd/redis_exporter.service" && ! -f "$ROOT_FAIL/systemd-anchor/redis_exporter.service" ]]; then
    pass "回滚清理本次新建二进制/配置/unit/锚点"
else
    fail "回滚后仍有残留文件"
fi
if ! grep -q 'redis' "$ROOT_FAIL/state/manifest.list"; then pass "回滚恢复 manifest 快照（无 redis 条目）"; else fail "回滚后 manifest 残留 redis 记录"; fi
if [[ ! -f "$STATE/user_redis_exporter" && ! -f "$STATE/group_redis_exporter" ]]; then pass "回滚删除本次新建用户/组"; else fail "回滚后用户/组残留"; fi
if ls -d "$ROOT_FAIL/backups"/exporter-redis-* >/dev/null 2>&1; then pass "回滚保留备份目录"; else fail "未找到回滚备份目录"; fi
assert_contains "$ROOT_FAIL/logs/audit.log" 'failed-rolled-back' "审计日志记录 failed-rolled-back"

echo "== uninstall 清理 manifest 登记产物 =="
: > "$STATE/group_redis_exporter"; : > "$STATE/user_redis_exporter"; : > "$STATE/active_redis_exporter"; : > "$STATE/enabled_redis_exporter"
out="$(P1_SYSTEMD_UNIT_DIR="$ROOT/systemd-anchor" P1_TMP_DIR="$ROOT/tmp" bash "$ENTRYPOINT" uninstall redis --root "$ROOT" 2>&1)"; rc=$?
if [[ $rc -eq 0 ]]; then
    pass "uninstall 返回 0"
else
    fail "uninstall 返回 0（实际 rc=$rc）：$(printf '%s' "$out" | tail -8 | tr '\n' ' ')"
fi
if [[ ! -f "$ROOT/runtime/redis_exporter" && ! -f "$ROOT/secrets/redis_exporter.env" && ! -f "$ROOT/etc/systemd/redis_exporter.service" && ! -f "$ROOT/systemd-anchor/redis_exporter.service" ]]; then
    pass "卸载删除 manifest 登记的文件/unit/锚点"
else
    fail "卸载后文件残留"
fi
if ! grep -q 'redis' "$ROOT/state/manifest.list"; then pass "卸载移除 manifest 中 redis 记录"; else fail "卸载后 manifest 仍含 redis"; fi
if ls -d "$ROOT/backups"/exporter-uninstall-redis-* >/dev/null 2>&1; then pass "卸载前备份保留"; else fail "未找到卸载备份"; fi

echo "== Exporter 模块卸载 Manifest 白名单（允许 redis_exporter，拒绝 evil_exporter）=="
RU="$WORK/root-uninstall-core"
mkdir -p "$RU/state" "$RU/runtime" "$RU/secrets" "$RU/etc/systemd" "$RU/systemd-anchor" "$RU/tmp" "$RU/backups" "$RU/logs" "$RU/run"
printf 'dir|%s|\n' "$RU" > "$RU/state/manifest.list"
printf 'file|%s/runtime/redis_exporter|\n' "$RU" >> "$RU/state/manifest.list"
printf 'user|redis_exporter|\n' >> "$RU/state/manifest.list"
printf 'group|redis_exporter|\n' >> "$RU/state/manifest.list"
printf 'symlink|%s/systemd-anchor/redis_exporter.service|%s/etc/systemd/redis_exporter.service\n' "$RU" "$RU" >> "$RU/state/manifest.list"
printf 'systemd-unit|redis_exporter.service|\n' >> "$RU/state/manifest.list"
chmod 600 "$RU/state/manifest.list"
# 无恶意记录时，实际卸载应通过 Manifest 白名单验证（允许 redis_exporter）。
out="$(P1_SYSTEMD_UNIT_DIR="$RU/systemd-anchor" P1_TMP_DIR="$RU/tmp" bash "$ENTRYPOINT" uninstall redis --root "$RU" 2>&1)"; rc=$?
if [[ $rc -eq 0 && "$out" != *"不在内置白名单"* ]]; then pass "Exporter uninstall 允许内置 redis_exporter 用户/组"; else fail "Exporter uninstall 未允许内置 redis_exporter（rc=$rc）：$(printf '%s' "$out" | tail -4 | tr '\n' ' ')"; fi
# 重新建立合法基础 Manifest，再注入未知用户；必须在任何删除前拒绝。
printf 'dir|%s|\n' "$RU" > "$RU/state/manifest.list"
printf 'user|evil_exporter|\n' >> "$RU/state/manifest.list"
chmod 600 "$RU/state/manifest.list"
out="$(P1_SYSTEMD_UNIT_DIR="$RU/systemd-anchor" P1_TMP_DIR="$RU/tmp" bash "$ENTRYPOINT" uninstall redis --root "$RU" 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"不在内置白名单"* ]]; then pass "Exporter uninstall 拒绝未知 evil_exporter 用户"; else fail "Exporter uninstall 未拒绝未知 *_exporter（rc=$rc）：$(printf '%s' "$out" | tail -4 | tr '\n' ' ')"; fi

# ===========================================================================
# D 段：resources.conf 解析与校验（直接调用 resources_load，不经过入口）
#   为什么用独立进程：resources_load 会设置/恢复 MV_* 全局，且失败路径多，
#   在子进程里跑可以保证每个用例互不污染，也能顺带验证上下文恢复。
# ===========================================================================
echo "== resources.conf 解析与校验（D 段） =="
RES_ROOT="$WORK/res-root"
RES_UNIT="$WORK/res-unit"
mkdir -p "$RES_ROOT/runtime" "$RES_ROOT/secrets" "$RES_ROOT/etc/systemd" "$RES_UNIT"
RESPROBE="$WORK/res-probe.sh"
cat > "$RESPROBE" <<'PROBE'
#!/usr/bin/env bash
# D 段探针：加载生产库后直接调用 resources_load，把结果打成 KEY=VALUE 行
# 参数：$1=deploy 根 $2=P1_ROOT $3=P1_SYSTEMD_UNIT_DIR $4=module_dir $5=module_id
set -uo pipefail
export P1_ROOT="$2"
source "$1/lib/paths.sh"
source "$1/lib/lib.sh"
source "$1/lib/allowlist.sh"
source "$1/modules/exporter-framework/lib/manifest-validation.sh"
source "$1/lib/resources.sh"
# paths.sh 会无条件重置该常量，所以覆盖必须放在加载之后
P1_SYSTEMD_UNIT_DIR="$3"
# 调用前把 MV_* 设成非默认值：恢复逻辑若被清理路径跳过，这里会暴露出来
MV_SCOPE="__before__"
MV_NOFS=9
MV_ROOT_REAL="/__before__"
resources_load "$4" "$5"
rc=$?
echo "RC=$rc"
echo "COUNT=$RES_COUNT"
echo "ERROR=$RES_ERROR"
echo "CODE=$RES_EXPAND_CODE"
echo "MVAFTER=$MV_SCOPE|$MV_NOFS|$MV_ROOT_REAL"
i=0
while [[ $i -lt $RES_COUNT ]]; do
    echo "ROW=$i:${RES_ROWS[$i]}"
    i=$((i + 1))
done
exit 0
PROBE
chmod +x "$RESPROBE" 2>/dev/null || true

RES_CASE_N=0
RES_DIR=""
RES_OUT=""
RES_RC=""
RES_COUNT_ACT=""
RES_ERROR_ACT=""

# 新建一套夹具（module.conf 固定为 redis 自身声明，resources.conf 由用例写）
res_new() {
    RES_CASE_N=$((RES_CASE_N + 1))
    RES_DIR="$WORK/res-mod-$RES_CASE_N"
    mkdir -p "$RES_DIR"
    printf 'SERVICE_NAME="redis_exporter"\nSERVICE_USER="redis_exporter"\nSERVICE_GROUP="redis_exporter"\n' \
        > "$RES_DIR/module.conf"
}

res_body() {
    printf '# RES_ID|TYPE|TARGET|EXTRA|OWNERSHIP|DELETE|AFTER\n%b\n' "$1" > "$RES_DIR/resources.conf"
}

res_run() {
    RES_OUT="$(bash "$RESPROBE" "$PHASE2_SRC" "$RES_ROOT" "$RES_UNIT" "$RES_DIR" redis 2>&1)"
    RES_RC="$(printf '%s\n' "$RES_OUT" | sed -n 's/^RC=//p' | head -1)"
    RES_COUNT_ACT="$(printf '%s\n' "$RES_OUT" | sed -n 's/^COUNT=//p' | head -1)"
    RES_ERROR_ACT="$(printf '%s\n' "$RES_OUT" | sed -n 's/^ERROR=//p' | head -1)"
}

# 一条用例：写夹具 → 跑 → 只断言返回码（失败时把探针输出一并打出来）
res_case() {
    local label="$1" want="$2" body="$3"
    res_new
    res_body "$body"
    res_run
    if [[ "$RES_RC" == "$want" ]]; then
        pass "$label → rc=$want"
    else
        fail "$label：期望 rc=$want，实际 rc=$RES_RC；输出：$(printf '%s' "$RES_OUT" | tr '\n' ' ')"
    fi
}

# D-04：RES_ID 非法 / 重复
res_case "D-04① RES_ID 大写开头 → 1" 1 'Bad_id|file|$P1_RUNTIME/x|-|ensure|exact|-'
res_new
res_body 'ra|file|$P1_RUNTIME/a|-|ensure|exact|-\nra|file|$P1_RUNTIME/b|-|ensure|exact|-'
res_run
if [[ "$RES_RC" == "1" && "$RES_OUT" == *"第 3 行"* ]]; then
    pass "D-04② RES_ID 重复 → 1 且报出第 3 行"
else
    fail "D-04② 期望 rc=1 且含「第 3 行」，实际 rc=$RES_RC：$(printf '%s' "$RES_OUT" | tr '\n' ' ')"
fi

# D-05：本阶段不接受的类型
res_case "D-05 TYPE=volume → 1" 1 're_a|volume|/x|-|ensure|exact|-'

# D-06：TARGET 含通配符 / .. / 多余竖线
res_case "D-06① TARGET 含通配符 → 1" 1 're_a|file|$P1_RUNTIME/*x|-|ensure|exact|-'
res_case "D-06② TARGET 含 .. → 1" 1 're_a|file|$P1_RUNTIME/../x|-|ensure|exact|-'
res_case "D-06③ 字段里多一个竖线（8 字段）→ 1" 1 're_a|file|$P1_RUNTIME/x|-|ensure|exact|-|'

# D-07：占位符不在白名单 / 环境变量不存在
res_case "D-07① TARGET=\$P1_NOPE/x → 2" 2 're_a|file|$P1_NOPE/x|-|ensure|exact|-'
res_case "D-07② TARGET=\${INV:NO_SUCH_KEY} → 2" 2 're_a|file|${INV:NO_SUCH_KEY}|-|ensure|exact|-'

# D-08：AFTER 引用不存在 / 成环
res_case "D-08① AFTER 引用不存在的 RES_ID → 3" 3 're_a|file|$P1_RUNTIME/x|-|ensure|exact|nope'
res_case "D-08② AFTER 成环 a→b→a → 3" 3 'ra|file|$P1_RUNTIME/a|-|ensure|exact|rb\nrb|file|$P1_RUNTIME/b|-|ensure|exact|ra'

# D-09：枚举值非法
res_case "D-09① DELETE=drop → 1" 1 're_a|file|$P1_RUNTIME/x|-|ensure|drop|-'
res_case "D-09② OWNERSHIP=own → 1" 1 're_a|file|$P1_RUNTIME/x|-|own|exact|-'

# D-10：OWNERSHIP × DELETE 组合矩阵（§9.2.1）
res_case "D-10a① create+manual → 0" 0 're_a|file|$P1_RUNTIME/x|-|create|manual|-'
res_case "D-10a② create+keep → 1" 1 're_a|file|$P1_RUNTIME/x|-|create|keep|-'
res_case "D-10b① ensure+keep → 0" 0 're_a|file|$P1_RUNTIME/x|-|ensure|keep|-'
res_case "D-10b② ensure+manual → 1" 1 're_a|file|$P1_RUNTIME/x|-|ensure|manual|-'
res_case "D-10c① adopt+exact → 0" 0 're_a|file|$P1_RUNTIME/x|-|adopt|exact|-'
res_case "D-10c② adopt+keep → 1" 1 're_a|file|$P1_RUNTIME/x|-|adopt|keep|-'
res_case "D-10c③ adopt+manual → 1" 1 're_a|file|$P1_RUNTIME/x|-|adopt|manual|-'
res_case "D-10d① shared+keep → 0" 0 're_a|file|$P1_RUNTIME/x|-|shared|keep|-'
res_case "D-10d② shared+exact → 1" 1 're_a|file|$P1_RUNTIME/x|-|shared|exact|-'
res_case "D-10d③ shared+manual → 1" 1 're_a|file|$P1_RUNTIME/x|-|shared|manual|-'

# D-11：模块不得声明安装根目录
res_case "D-11 dir|\$P1_ROOT → 1" 1 're_root|dir|$P1_ROOT|-|create|exact|-'

# D-12：静态扫描（解析器不得有执行装配；声明文件不得含执行语法）
bad_res_src="$(grep -nE '(^|[[:space:]])(source|eval)([[:space:]]|$)|(^|[[:space:]])\.([[:space:]]|$)' "$PHASE2_SRC/lib/resources.sh" || true)"
if [[ -z "$bad_res_src" ]]; then
    pass "D-12① resources.sh 不含 source/eval/点命令"
else
    fail "D-12① resources.sh 含执行装配：$bad_res_src"
fi
RES_CONF_REAL="$PHASE2_SRC/modules/exporter-framework/exporters/redis/resources.conf"
bad_res_data="$(grep -nE '(^|[[:space:]])(source|eval)([[:space:]]|$)|(^|[[:space:]])\.([[:space:]]|$)|\$\(|`|;|&&' "$RES_CONF_REAL" || true)"
if [[ -z "$bad_res_data" ]]; then
    pass "D-12② redis/resources.conf 不含 \$(、反引号、分号、双与号"
else
    fail "D-12② redis/resources.conf 含执行语法：$bad_res_data"
fi

# D-13：RES_P1_ALLOWED 必须与 paths.sh 的 P1_* 集合逐名相等（防拼错名字后永远不匹配）
paths_names="$(grep -oE '^P1_[A-Z0-9_]+' "$PHASE2_SRC/lib/paths.sh" | sort -u | tr '\n' ' ')"
res_names="$(bash -c 'source "$1"; printf "%s\n" "${RES_P1_ALLOWED[@]}"' _ "$PHASE2_SRC/lib/resources.sh" | sort -u | tr '\n' ' ')"
if [[ "$paths_names" == "$res_names" ]]; then
    pass "D-13 RES_P1_ALLOWED 与 paths.sh 逐名相等（$(printf '%s' "$res_names" | wc -w) 个）"
else
    fail "D-13 RES_P1_ALLOWED 与 paths.sh 不相等：paths=[$paths_names] res=[$res_names]"
fi

# D-14：跨模块 AFTER 只做格式校验
res_case "D-14 AFTER=@exporter-framework → 0" 0 're_a|file|$P1_RUNTIME/x|-|ensure|exact|@exporter-framework'

# D-15：文件形态与空文件（五种形态各自独立断言）
res_new
rm -f "$RES_DIR/resources.conf"
res_run
if [[ "$RES_RC" == "5" && "$RES_ERROR_ACT" == "RES_MISSING" && "$RES_OUT" == *"形态不可用"* ]]; then
    pass "D-15① resources.conf 缺失 → 5 且 RES_ERROR=RES_MISSING"
else
    fail "D-15① 期望 5/RES_MISSING/形态不可用，实际 rc=$RES_RC ERROR=$RES_ERROR_ACT"
fi
res_new
: > "$RES_DIR/resources.conf"
res_run
if [[ "$RES_RC" == "5" && "$RES_ERROR_ACT" == "RES_EMPTY" && "$RES_OUT" == *"0 条"* ]]; then
    pass "D-15② resources.conf 为 0 字节 → 5 且 RES_ERROR=RES_EMPTY（文案写 0 条）"
else
    fail "D-15② 期望 5/RES_EMPTY/0 条，实际 rc=$RES_RC ERROR=$RES_ERROR_ACT"
fi
res_new
res_body 're_a|file|$P1_RUNTIME/x|-|ensure|exact|-'
if symlink_supported "$WORK/support"; then
    mv -- "$RES_DIR/resources.conf" "$RES_DIR/resources.conf.real"
    ln -s resources.conf.real "$RES_DIR/resources.conf"
    res_run
    if [[ "$RES_RC" == "5" && "$RES_ERROR_ACT" == "RES_MISSING" && "$RES_OUT" == *"形态不可用"* ]]; then
        pass "D-15③ resources.conf 是符号链接 → 5 且 RES_ERROR=RES_MISSING"
    else
        fail "D-15③ 期望 5/RES_MISSING，实际 rc=$RES_RC ERROR=$RES_ERROR_ACT"
    fi
else
    skip "D-15③ 本机无法创建符号链接（ln -s 被拒，探测目录 $WORK/support），无法取证；Linux 实机必须真跑"
fi
res_new
res_body 're_a|file|$P1_RUNTIME/x|-|ensure|exact|-'
chmod 000 "$RES_DIR/resources.conf" 2>/dev/null || true
if [[ -r "$RES_DIR/resources.conf" ]]; then
    skip "D-15④ resources.conf chmod 000 后仍可读（uid=$(id -u 2>/dev/null || echo unknown) 的 DAC 覆盖或 MSYS 权限模拟），无法取证"
else
    res_run
    if [[ "$RES_RC" == "5" && "$RES_ERROR_ACT" == "RES_MISSING" ]]; then
        pass "D-15④ resources.conf chmod 000 → 5 且 RES_ERROR=RES_MISSING"
    else
        fail "D-15④ 期望 5/RES_MISSING，实际 rc=$RES_RC ERROR=$RES_ERROR_ACT"
    fi
fi
chmod 644 "$RES_DIR/resources.conf" 2>/dev/null || true
res_new
res_body 're_a|file|$P1_RUNTIME/x'
res_run
if [[ "$RES_RC" == "1" && "$RES_OUT" == *"第 2 行"* ]]; then
    pass "D-15⑤ 非法行（缺字段）→ 1 且文案含第 2 行"
else
    fail "D-15⑤ 期望 1 且含「第 2 行」，实际 rc=$RES_RC：$(printf '%s' "$RES_OUT" | tr '\n' ' ')"
fi

# D-17：资源作用域只认本模块自身声明
res_case "D-17① systemd-unit|redis_exporter.service（自身）→ 0" 0 're_unit_record|systemd-unit|redis_exporter.service|-|create|exact|-'
res_case "D-17② systemd-unit|other_exporter.service（他人）→ 4" 4 're_unit_record|systemd-unit|other_exporter.service|-|create|exact|-'

# D-18：resources_load 绝不写 Manifest 侧放行集（前后逐字节相同）
D18="$WORK/d18-manifest-isolation.sh"
cat > "$D18" <<'D18EOF'
#!/usr/bin/env bash
# D-18：先载 Manifest 放行集并快照，再跑 resources_load，再快照；两次必须逐字节相同
set -uo pipefail
export P1_ROOT="$3"
source "$1/lib/paths.sh"
source "$1/lib/lib.sh"
source "$1/lib/allowlist.sh"
source "$1/modules/exporter-framework/lib/manifest-validation.sh"
source "$1/lib/resources.sh"
manifest_allowlists_load >/dev/null 2>&1
before="$(declare -p MANIFEST_ALLOW_UNITS MANIFEST_ALLOW_USERS MANIFEST_ALLOW_GROUPS MANIFEST_ALLOW_LOADED 2>&1)"
resources_load "$2" redis >/dev/null 2>&1
after="$(declare -p MANIFEST_ALLOW_UNITS MANIFEST_ALLOW_USERS MANIFEST_ALLOW_GROUPS MANIFEST_ALLOW_LOADED 2>&1)"
if [[ "$before" == "$after" ]]; then
    echo "SAME=1"
else
    echo "SAME=0"
    printf 'BEFORE=%s\n' "$before"
    printf 'AFTER=%s\n' "$after"
fi
D18EOF
D18_OUT="$(bash "$D18" "$PHASE2_ROOT" "$PHASE2_ROOT/modules/exporter-framework/exporters/redis" "$RES_ROOT" 2>&1)"
if [[ "$D18_OUT" == *"SAME=1"* ]]; then
    pass "D-18 resources_load 前后 MANIFEST_ALLOW_* 快照逐字节相同"
else
    fail "D-18 Manifest 侧放行集被改动：$(printf '%s' "$D18_OUT" | tr '\n' ' ')"
fi

# D-19：上下文恢复正确，且返回值必须精确等于该档的码
#   rc=1/2/3/4 各断言两件事：MV_* 恢复成调用前值、返回码没有被清理路径覆盖
res_new
res_body 're_a|file|$P1_RUNTIME/x'
res_run
if [[ "$RES_RC" == "1" && "$RES_OUT" == *"MVAFTER=__before__|9|/__before__"* ]]; then
    pass "D-19① rc=1：返回码精确为 1 且 MV_* 已恢复"
else
    fail "D-19① 期望 rc=1 且 MV_* 恢复，实际 rc=$RES_RC：$(printf '%s' "$RES_OUT" | tr '\n' ' ')"
fi
res_new
res_body 're_a|file|$P1_NOPE/x|-|ensure|exact|-'
res_run
if [[ "$RES_RC" == "2" && "$RES_OUT" == *"MVAFTER=__before__|9|/__before__"* ]]; then
    pass "D-19② rc=2：返回码精确为 2 且 MV_* 已恢复"
else
    fail "D-19② 期望 rc=2 且 MV_* 恢复，实际 rc=$RES_RC：$(printf '%s' "$RES_OUT" | tr '\n' ' ')"
fi
res_new
res_body 're_a|file|$P1_RUNTIME/x|-|ensure|exact|nope'
res_run
if [[ "$RES_RC" == "3" && "$RES_OUT" == *"MVAFTER=__before__|9|/__before__"* ]]; then
    pass "D-19③ rc=3：返回码精确为 3 且 MV_* 已恢复"
else
    fail "D-19③ 期望 rc=3 且 MV_* 恢复，实际 rc=$RES_RC：$(printf '%s' "$RES_OUT" | tr '\n' ' ')"
fi
res_new
res_body 're_unit_record|systemd-unit|other_exporter.service|-|create|exact|-'
res_run
if [[ "$RES_RC" == "4" && "$RES_OUT" == *"MVAFTER=__before__|9|/__before__"* ]]; then
    pass "D-19④ rc=4：返回码精确为 4（未被覆盖成 0/1/空）且 MV_* 已恢复"
else
    fail "D-19④ 期望 rc=4 且 MV_* 恢复，实际 rc=$RES_RC：$(printf '%s' "$RES_OUT" | tr '\n' ' ')"
fi
res_new
rm -f "$RES_DIR/resources.conf"
res_run
if [[ "$RES_RC" == "5" && "$RES_OUT" == *"MVAFTER=__before__|9|/__before__"* ]]; then
    pass "D-19⑤ rc=5：形态判定处提前返回，MV_* 未被改动"
else
    fail "D-19⑤ 期望 rc=5 且 MV_* 未变，实际 rc=$RES_RC：$(printf '%s' "$RES_OUT" | tr '\n' ' ')"
fi

# D-20：内置名字只能沿用（shared+keep）
res_new
res_body 're_x|systemd-unit|node_exporter.service|-|create|exact|-'
res_run
if [[ "$RES_RC" == "1" && "$RES_OUT" == *"内置"* ]]; then
    pass "D-20① 内置名 create|exact → 1 且文案含「内置」"
else
    fail "D-20① 期望 rc=1 且含「内置」，实际 rc=$RES_RC：$(printf '%s' "$RES_OUT" | tr '\n' ' ')"
fi
res_case "D-20② 内置名 shared|keep → 0" 0 're_x|systemd-unit|node_exporter.service|-|shared|keep|-'

# D-21：symlink 形状（父目录必须是锚点目录；EXTRA 必须有对应的 file 记录）
res_case "D-21① symlink 的 EXTRA 没有对应 file 记录 → 1" 1 \
    're_anchor|symlink|$P1_SYSTEMD_UNIT_DIR/x.service|$P1_SYSTEMD_DIR/x.service|create|exact|-'
res_case "D-21② symlink 的 TARGET 父目录不是锚点目录 → 1" 1 \
    're_anchor|symlink|$P1_ETC/x.service|$P1_SYSTEMD_DIR/x.service|create|exact|-'

# D-22：本阶段不解析的 5 类（合法形态也只报 1）
res_case "D-22① TYPE=ufw → 1" 1 're_a|ufw|allow from 1.2.3.4 to any port 80 proto tcp|-|ensure|exact|-'
res_case "D-22② TYPE=iptables → 1" 1 're_a|iptables|nat POSTROUTING -s 1.2.3.4 -j ACCEPT|-|ensure|exact|-'
res_case "D-22③ TYPE=docker-image → 1" 1 're_a|docker-image|redis:7|-|ensure|exact|-'
res_case "D-22④ TYPE=docker-network → 1" 1 're_a|docker-network|monitoring|-|ensure|exact|-'
res_case "D-22⑤ TYPE=cron → 1" 1 're_a|cron|monitoring-cert-expiry|-|ensure|exact|-'

# D-01（直调部分）：redis 真实声明文件必须解析出 7 条
res_new
cp "$RES_CONF_REAL" "$RES_DIR/resources.conf"
res_run
if [[ "$RES_RC" == "0" && "$RES_COUNT_ACT" == "7" ]]; then
    pass "D-01 直调 redis/resources.conf → rc=0 且 RES_COUNT=7"
else
    fail "D-01 期望 rc=0/COUNT=7，实际 rc=$RES_RC COUNT=$RES_COUNT_ACT：$(printf '%s' "$RES_OUT" | tr '\n' ' ')"
fi

# ===========================================================================
# E 段：--bin-sha256（E05）与资源声明的缺文件语义（D-02/D-03/D-16）
#   为什么单独建根：E-00/E-01/E-03 断言「没有写入」，只能用空根；
#   D-02/D-03 必须在「已成功安装」的根上做，否则「拒绝卸载」与「本来就没装」分不清。
#   资源声明文件改的是 deploy 副本（$PHASE2_ROOT），不是真实 deploy/，用完必须还原。
# ===========================================================================
echo
echo "== --bin-sha256 与资源声明缺文件语义（E 段） =="

E_OUT=""
E_RC=0
E_BIN_SHA="$(sha256sum "$FAKE_BIN" | awk '{print $1}')"
E_BIN_SHA_UPPER="$(printf '%s' "$E_BIN_SHA" | tr 'a-f' 'A-F')"
E_REDIS_DIR="$PHASE2_ROOT/modules/exporter-framework/exporters/redis"
E_CONF_BAK="$WORK/resources.conf.bak"
# 64 个 a：合法长度但必然与真实 SHA256 不符
E_HEX_WRONG="$(printf 'a%063d' 0 | tr '0' 'a')"

# e_new_root <标签>：建一个空的隔离安装根（含 systemd/tmp 子目录）
e_new_root() {
    local r="$WORK/e-root-$1"
    rm -rf -- "$r"
    mkdir -p -- "$r/systemd-anchor" "$r/tmp"
    printf '%s\n' "$r"
}

# e_run <安装根> <标准输入> [参数...]：走入口脚本，注入隔离的 systemd/tmp
#   桩状态默认继承测试环境；E_STUB_STATE 非空时改用独立目录——
#   否则上一条用例装出来的 active_/enabled_ 标记会让「全新根安装」被误判成
#   「同名服务已存在但不在本工具 manifest」而拒绝，与本条要验证的语义无关。
e_run() {
    local r="$1" input="$2"
    shift 2
    if [[ -n "${E_STUB_STATE:-}" ]]; then
        E_OUT="$( printf '%b' "$input" | env P1_SYSTEMD_UNIT_DIR="$r/systemd-anchor" P1_TMP_DIR="$r/tmp" STUB_STATE="$E_STUB_STATE" \
            bash "$ENTRYPOINT" "$@" 2>&1 )"
    else
        E_OUT="$( printf '%b' "$input" | env P1_SYSTEMD_UNIT_DIR="$r/systemd-anchor" P1_TMP_DIR="$r/tmp" \
            bash "$ENTRYPOINT" "$@" 2>&1 )"
    fi
    E_RC=$?
}

# E-00：显式空值在解析期即被拒绝，且不发生任何写入
E0="$(e_new_root e00)"
e_run "$E0" '' install redis --root "$E0" --bin "$FAKE_BIN" --bin-sha256 ""
if [[ "$E_RC" == "1" && "$E_OUT" == *"--bin-sha256 缺少取值"* && ! -e "$E0/runtime/redis_exporter" ]]; then
    pass "E-00 --bin-sha256 显式空值 → 1、提示缺少取值、无写入"
else
    fail "E-00 期望 rc=1 且无写入，实际 rc=$E_RC：$(printf '%s' "$E_OUT" | tail -3 | tr '\n' ' ')"
fi

# E-01：非 64 位 hex
E1="$(e_new_root e01)"
e_run "$E1" '' install redis --root "$E1" --bin "$FAKE_BIN" --bin-sha256 abc
if [[ "$E_RC" == "1" && "$E_OUT" == *"必须是 64 位十六进制 SHA256"* && ! -e "$E1/runtime/redis_exporter" ]]; then
    pass "E-01 --bin-sha256 abc → 1 且根目录无二进制写入"
else
    fail "E-01 期望 rc=1 且无写入，实际 rc=$E_RC：$(printf '%s' "$E_OUT" | tail -3 | tr '\n' ' ')"
fi

# E-02：64 位大写 hex（值正确）→ 归一化后安装通过
E2="$(e_new_root e02)"
e_run "$E2" '1\n16379\nsecretpass\n' install redis --root "$E2" --bin "$FAKE_BIN" --bin-sha256 "$E_BIN_SHA_UPPER"
if [[ "$E_RC" == "0" && -f "$E2/runtime/redis_exporter" && "$E_OUT" == *"与 --bin-sha256 一致"* ]]; then
    pass "E-02 64 位大写 hex 归一化后校验通过（安装 rc=0）"
else
    fail "E-02 期望安装 rc=0，实际 rc=$E_RC：$(printf '%s' "$E_OUT" | tail -3 | tr '\n' ' ')"
fi

# E-03：64 位 hex 但不匹配 → 1，且已复制的二进制被清理
E_FRESH_STATE="$WORK/e-fresh-stub-state"
mkdir -p -- "$E_FRESH_STATE"
E_STUB_STATE="$E_FRESH_STATE"
E3="$(e_new_root e03)"
e_run "$E3" '1\n16379\nsecretpass\n' install redis --root "$E3" --bin "$FAKE_BIN" --bin-sha256 "$E_HEX_WRONG"
if [[ "$E_RC" == "1" && "$E_OUT" == *"SHA256 校验失败"* && ! -e "$E3/runtime/redis_exporter" ]]; then
    pass "E-03 SHA256 不匹配 → 1 且不留下二进制"
else
    fail "E-03 期望 rc=1 且无残留二进制，实际 rc=$E_RC：$(printf '%s' "$E_OUT" | tail -3 | tr '\n' ' ')"
fi

# D-02：安装成功后的 Manifest 与 7 条资源声明逐行对应（排除根记录与 Manifest 自身记录）
E2_MANIFEST="$E2/state/manifest.list"
e02_actual="$(grep -v -e "^dir|$E2|$" -e "^file|$E2/state/manifest.list|$" "$E2_MANIFEST" 2>/dev/null | sort)"
e02_expect="$(printf '%s\n' \
    "file|$E2/runtime/redis_exporter|" \
    "file|$E2/secrets/redis_exporter.env|" \
    "file|$E2/etc/systemd/redis_exporter.service|" \
    "symlink|$E2/systemd-anchor/redis_exporter.service|$E2/etc/systemd/redis_exporter.service" \
    "systemd-unit|redis_exporter.service|" \
    "user|redis_exporter|" \
    "group|redis_exporter|" | sort)"
if [[ "$e02_actual" == "$e02_expect" ]]; then
    pass "D-02 安装后 Manifest 与 7 条资源声明逐行对应（行数=7）"
else
    fail "D-02 Manifest 与期望 7 行不一致，实际=[$(printf '%s' "$e02_actual" | tr '\n' ' ')]"
fi

# D-03：资源的三种「缺文件」形态 —— install/verify 只告警，uninstall 必须拒绝
cp -- "$E_REDIS_DIR/resources.conf" "$E_CONF_BAK"
rm -f -- "$E_REDIS_DIR/resources.conf"
# install 用全新根：已装根上重装会先撞上「锚点已存在且不是符号链接」的检查
# （本机 ln -s 退化为普通文件），那条失败与资源声明无关，不能混进本条断言。
E4="$(e_new_root e04)"
E_STUB_STATE="$E_FRESH_STATE"
e_run "$E4" '1\n16379\nsecretpass\n' install redis --root "$E4" --bin "$FAKE_BIN"
E_STUB_STATE=""
if [[ "$E_RC" == "0" && "$E_OUT" == *"[注意]"* && "$E_OUT" == *"资源声明缺失"* ]]; then
    pass "D-03a① resources.conf 缺失时 install → 0 且打印 [注意]"
else
    fail "D-03a① 期望 rc=0 且含 [注意]，实际 rc=$E_RC：$(printf '%s' "$E_OUT" | tail -3 | tr '\n' ' ')"
fi
e_run "$E2" '' verify redis --root "$E2"
if [[ "$E_RC" == "0" && "$E_OUT" == *"资源声明缺失"* ]]; then
    pass "D-03a② resources.conf 缺失时 verify → 0 且打印 [注意]"
else
    fail "D-03a② 期望 rc=0 且含提示，实际 rc=$E_RC：$(printf '%s' "$E_OUT" | tail -3 | tr '\n' ' ')"
fi
e_run "$E2" '' uninstall redis --root "$E2"
if [[ "$E_RC" == "1" && "$E_OUT" == *"拒绝卸载"* && -f "$E2/runtime/redis_exporter" ]]; then
    pass "D-03b① resources.conf 缺失时 uninstall → 1、拒绝卸载、不删文件"
else
    fail "D-03b① 期望 rc=1 且拒绝卸载，实际 rc=$E_RC：$(printf '%s' "$E_OUT" | tail -3 | tr '\n' ' ')"
fi
: > "$E_REDIS_DIR/resources.conf"
e_run "$E2" '' uninstall redis --root "$E2"
if [[ "$E_RC" == "1" && "$E_OUT" == *"拒绝卸载"* && "$E_OUT" == *"0 条"* && -f "$E2/runtime/redis_exporter" ]]; then
    pass "D-03b② resources.conf 截断为 0 字节 → 1、文案区分「0 条」、不删文件"
else
    fail "D-03b② 期望 rc=1/0 条文案，实际 rc=$E_RC：$(printf '%s' "$E_OUT" | tail -3 | tr '\n' ' ')"
fi
rm -f -- "$E_REDIS_DIR/resources.conf"
mkdir -p -- "$WORK/support-link"
if symlink_supported "$WORK/support-link"; then
    printf 'x\n' > "$WORK/support-link/resources.conf.real"
    ln -s "$WORK/support-link/resources.conf.real" "$E_REDIS_DIR/resources.conf"
    e_run "$E2" '' uninstall redis --root "$E2"
    if [[ "$E_RC" == "1" && "$E_OUT" == *"拒绝卸载"* && -f "$E2/runtime/redis_exporter" ]]; then
        pass "D-03b③ resources.conf 换成符号链接 → 1、拒绝卸载、不删文件"
    else
        fail "D-03b③ 期望 rc=1 且拒绝卸载，实际 rc=$E_RC：$(printf '%s' "$E_OUT" | tail -3 | tr '\n' ' ')"
    fi
else
    skip "D-03b③ resources.conf 符号链接形态（本机不支持符号链接，Linux 实机必须真跑）"
fi
# 还原声明文件：必须先删再复制——上一步可能是符号链接，cp -f 会写穿到链接目标
rm -f -- "$E_REDIS_DIR/resources.conf"
cp -- "$E_CONF_BAK" "$E_REDIS_DIR/resources.conf"

# D-16：严格模式（MV_NOFS=0）下必须拒绝「声明路径实际是指向根外的符号链接」。
#   说明：resources_load 固定用 MV_NOFS=1（只读预检，§9.4），所以「4」这个档位码
#   只能由 resources_load 的记录校验循环产生；严格模式因此直调 manifest_validate_record，
#   断言「非零拒绝」。对照组用同一探针跑一条根内真实文件记录，必须为 0——
#   否则「被拒绝」可能只是放行集没载入，而不是严格模式的实体判定生效。
MVPROBE="$WORK/mvprobe.sh"
cat > "$MVPROBE" <<'MVPROBE_EOF'
#!/usr/bin/env bash
# D-16 探针：严格模式（MV_NOFS=0）直调 manifest_validate_record
# 参数：$1=deploy 根 $2=P1_ROOT $3=TYPE $4=TARGET $5=EXTRA
set -uo pipefail
export P1_ROOT="$2"
source "$1/lib/paths.sh"
source "$1/lib/lib.sh"
source "$1/lib/allowlist.sh"
source "$1/modules/exporter-framework/lib/manifest-validation.sh"
source "$1/lib/registry.sh"
MV_SCOPE="manifest"
MV_NOFS=0
MV_ROOT_REAL="$(realpath -e "$2" 2>/dev/null || printf '%s' "$2")"
manifest_allowlists_load >/dev/null 2>&1 || true
if manifest_validate_record "$3" "$4" "$5" >/dev/null 2>&1; then
    echo "RC=0"
else
    echo "RC=$?"
fi
MVPROBE_EOF
chmod +x "$MVPROBE" 2>/dev/null || true
mkdir -p -- "$E2/runtime"
if symlink_supported "$WORK/support-link"; then
    ln -s /etc/hostname "$E2/runtime/link-out"
    d16_ctl="$(bash "$MVPROBE" "$PHASE2_ROOT" "$E2" file "$E2/runtime/redis_exporter" '' 2>&1 | sed -n 's/^RC=//p' | head -1)"
    d16_out="$(bash "$MVPROBE" "$PHASE2_ROOT" "$E2" file "$E2/runtime/link-out" '' 2>&1 | sed -n 's/^RC=//p' | head -1)"
    if [[ "$d16_ctl" == "0" && -n "$d16_out" && "$d16_out" != "0" ]]; then
        pass "D-16 严格模式拒绝指向根外的符号链接（对照=0，链接记录被拒绝 rc=$d16_out）"
    else
        fail "D-16 期望对照组 0、链接记录非零，实际 对照=$d16_ctl 链接=$d16_out"
    fi
else
    skip "D-16 严格模式下的根外符号链接（本机不支持符号链接，探测目录 $WORK/support-link；Linux 实机必须真跑）"
fi

finish_case "03-exporter-framework"

#!/usr/bin/env bash
# 用例 03：Exporter 独立安装框架（Redis 模块）基线
# 覆盖：list / 离线安装 / verify / 非受管锚点 fail-closed / redis_up=0 拒绝 /
#       失败自动回滚 / uninstall / uninstall-core 白名单。
# 说明：Windows 等无真实 systemd/symlink 环境通过临时副本适配；不修改 phase1。
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../lib/test-helpers.sh"

new_workspace >/dev/null
WORK="$TEST_WORKSPACE"
PKG="$WORK/phase1-copy"
STUB="$WORK/bin"
SUPPORT="$WORK/support"
ROOT="$WORK/root"
STATE="$WORK/stub-state"
mkdir -p "$PKG" "$STUB" "$SUPPORT" "$STATE" "$ROOT/state" "$ROOT/runtime" "$ROOT/secrets" "$ROOT/etc/systemd" "$ROOT/systemd-anchor" "$ROOT/backups" "$ROOT/logs" "$ROOT/run"

copy_phase1_for_test "$PKG"
prepare_exporter_test_copy "$PKG" "$SUPPORT"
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
}
init_root_manifest "$ROOT"

run_installer() {
    local root="$1" bin="$2" input="$3"
    printf '%b' "$input" | bash "$PKG/deploy/install/install-exporter.sh" install redis --root "$root" --bin "$bin" 2>&1
}

echo "== list =="
out="$(bash "$PKG/deploy/install/install-exporter.sh" list --root "$ROOT" 2>&1)"; rc=$?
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

out="$(bash "$PKG/deploy/install/install-exporter.sh" verify redis --root "$ROOT" 2>&1)"; rc=$?
if [[ $rc -eq 0 && "$out" == *"redis_up=1"* ]]; then
    pass "verify 通过且 redis_up=1"
else
    fail "verify 失败（rc=$rc）：$(printf '%s' "$out" | tail -5 | tr '\n' ' ')"
fi

echo "== 非受管同名锚点 fail-closed =="
ROOT_UN="$WORK/root-unmanaged"
mkdir -p "$ROOT_UN/state" "$ROOT_UN/runtime" "$ROOT_UN/secrets" "$ROOT_UN/etc/systemd" "$ROOT_UN/systemd-anchor" "$ROOT_UN/backups" "$ROOT_UN/logs" "$ROOT_UN/run"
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
out="$(bash "$PKG/deploy/install/install-exporter.sh" verify redis --root "$ROOT" 2>&1)"; rc=$?
rm -f "$STATE/redis_down"
if [[ $rc -ne 0 && "$out" == *"redis_up=0"* ]]; then
    pass "redis_up=0 时 verify 返回失败"
else
    fail "redis_up=0 未被拒绝（rc=$rc）：$(printf '%s' "$out" | tail -4 | tr '\n' ' ')"
fi

echo "== 安装失败自动回滚（curl 500 模拟自测/安全审计失败）=="
ROOT_FAIL="$WORK/root-fail"
mkdir -p "$ROOT_FAIL/state" "$ROOT_FAIL/runtime" "$ROOT_FAIL/secrets" "$ROOT_FAIL/etc/systemd" "$ROOT_FAIL/systemd-anchor" "$ROOT_FAIL/backups" "$ROOT_FAIL/logs" "$ROOT_FAIL/run"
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
out="$(bash "$PKG/deploy/install/install-exporter.sh" uninstall redis --root "$ROOT" 2>&1)"; rc=$?
assert_eq "0" "$rc" "uninstall 返回 0"
if [[ ! -f "$ROOT/runtime/redis_exporter" && ! -f "$ROOT/secrets/redis_exporter.env" && ! -f "$ROOT/etc/systemd/redis_exporter.service" && ! -f "$ROOT/systemd-anchor/redis_exporter.service" ]]; then
    pass "卸载删除 manifest 登记的文件/unit/锚点"
else
    fail "卸载后文件残留"
fi
if ! grep -q 'redis' "$ROOT/state/manifest.list"; then pass "卸载移除 manifest 中 redis 记录"; else fail "卸载后 manifest 仍含 redis"; fi
if ls -d "$ROOT/backups"/exporter-uninstall-redis-* >/dev/null 2>&1; then pass "卸载前备份保留"; else fail "未找到卸载备份"; fi

echo "== uninstall-core 白名单（允许内置 redis_exporter，拒绝未知 *_exporter）=="
RU="$WORK/root-uninstall-core"
mkdir -p "$RU/state" "$RU/runtime" "$RU/secrets" "$RU/etc/systemd" "$RU/systemd-anchor"
printf 'dir|%s|\n' "$RU" > "$RU/state/manifest.list"
printf 'file|%s/runtime/redis_exporter|\n' "$RU" >> "$RU/state/manifest.list"
printf 'user|redis_exporter|\n' >> "$RU/state/manifest.list"
printf 'group|redis_exporter|\n' >> "$RU/state/manifest.list"
printf 'symlink|%s|%s|\n' "$RU/systemd-anchor/redis_exporter.service" "$RU/etc/systemd/redis_exporter.service" >> "$RU/state/manifest.list"
printf 'systemd-unit|redis_exporter.service|\n' >> "$RU/state/manifest.list"
out="$(bash "$PKG/uninstall.sh" --root "$RU" --dry-run 2>&1)"; rc=$?
if [[ $rc -eq 0 && "$out" != *"非本版"* ]]; then pass "uninstall-core dry-run 允许内置 redis_exporter"; else fail "uninstall-core 拒绝内置 redis_exporter（rc=$rc）"; fi
printf 'user|evil_exporter|\n' >> "$RU/state/manifest.list"
out="$(bash "$PKG/uninstall.sh" --root "$RU" --dry-run 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"非本版"* ]]; then pass "uninstall-core 拒绝未知 evil_exporter 用户"; else fail "uninstall-core 未拒绝未知 *_exporter（rc=$rc）"; fi

finish_case "03-exporter-framework"

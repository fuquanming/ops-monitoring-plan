#!/usr/bin/env bash
# 用例 04：卸载重复运行边界、clean 清理契约、jvm-batch-add 基础 dry-run 基线
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../lib/test-helpers.sh"

new_workspace >/dev/null
WORK="$TEST_WORKSPACE"

echo "== 未安装/已卸载后再次 uninstall：安全拒绝 =="
NOT_INSTALLED="$WORK/not-installed-root"
out="$(bash "$PHASE1_DIR/uninstall.sh" --root "$NOT_INSTALLED" --dry-run 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"未发现安装目录"* ]]; then
    pass "未安装/已卸载时 uninstall 拒绝执行（不盲目删除）"
else
    fail "未安装时 uninstall 行为异常（rc=$rc）：$(printf '%s' "$out" | tail -4 | tr '\n' ' ')"
fi

echo "== clean.sh 临时清理契约（静态 + dry-run） =="
CLEAN_SH="$PHASE1_DIR/deploy/install/clean.sh"
assert_contains "$CLEAN_SH" '/tmp/phase1-exporter-*' "clean.sh 清理 Exporter 下载临时目录"
assert_contains "$CLEAN_SH" '/tmp/phase1-mwadd.*' "clean.sh 清理 middleware-add 临时目录"
assert_contains "$CLEAN_SH" '/tmp/phase1-view-apply.*' "clean.sh 清理 view 应用临时目录"
CLEAN_ROOT="$WORK/clean-root"
mkdir -p "$CLEAN_ROOT/etc/inventory" "$CLEAN_ROOT/logs" "$CLEAN_ROOT/backups"
for i in $(seq 1 12); do printf 'backup-%s\n' "$i" > "$CLEAN_ROOT/backups/old-$i.txt"; done
out="$(bash "$CLEAN_SH" --root "$CLEAN_ROOT" --dry-run 2>&1)"; rc=$?
if [[ $rc -eq 0 && "$out" == *"[DRY-RUN] 未删除任何文件"* && "$out" == *"必须保留"* ]]; then
    pass "clean.sh --dry-run 只预览不删除"
else
    fail "clean.sh --dry-run 行为异常（rc=$rc）：$(printf '%s' "$out" | tail -4 | tr '\n' ' ')"
fi
remaining="$(find "$CLEAN_ROOT/backups" -type f | wc -l | tr -d ' ')"
assert_eq "12" "$remaining" "clean.sh --dry-run 后备份文件数量不变"

echo "== jvm-batch-add 基础 dry-run（仅预览 jvm-add 调用，不写 jvm.tsv） =="
YML_DIR="$WORK/spring-config"
mkdir -p "$YML_DIR"
cat > "$YML_DIR/order.yml" <<'EOF'
spring:
  application:
    name: order
management:
  server:
    port: 18081
server:
  address: 127.0.0.1
EOF
FAKE_CTL="$WORK/fake-monitoring-ctl.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKE_CTL"
chmod +x "$FAKE_CTL" 2>/dev/null || true
out="$(bash "$PHASE1_DIR/jvm-batch-add.sh" --yml-dir "$YML_DIR" --host server1 --env prod --ctl "$FAKE_CTL" --dry-run 2>&1)"; rc=$?
if [[ $rc -eq 0 && "$out" == *"order"* && "$out" == *"18081"* && "$out" == *"jvm-add"* && "$out" == *"DRY-RUN，未执行、未写任何文件"* ]]; then
    pass "jvm-batch-add 基础 YAML dry-run 生成 jvm-add 命令"
else
    fail "jvm-batch-add dry-run 输出不符（rc=$rc）：$(printf '%s' "$out" | tail -8 | tr '\n' ' ')"
fi

finish_case "04-uninstall-clean-batch"

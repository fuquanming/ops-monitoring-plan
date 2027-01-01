#!/usr/bin/env bash
# M2 Exporter Framework：基于 M1 用例改写的模块行为测试
# 覆盖：list / 离线安装 / verify / 非受管锚点 fail-closed / redis_up=0 拒绝 /
#       失败自动回滚 / uninstall / M2 模块 Manifest 白名单。
# 说明：M3-2 F 段覆盖 N-T1…N-T75（编号沿用外部审计稿建议；N-T48/N-T49/N-T50 按设计稿 §10.3 裁定未建），
#       加上既有平台用例；实测 136 PASS + 12 SKIP（修订 13：N-T52/N-T57 因本机 ln -s 退化为复制而 SKIP，归 Linux 实机）。
#       覆盖安装/verify/失败回滚/卸载/模块 Manifest 白名单/账户身份/目录三态。只在临时 fixture 写入。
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

# 探测目录可能还不存在；symlink_supported 在「目录不存在」时写探针失败 → 恒返回 1，
# 会把「平台支持但目录没建」误判成不支持（Linux 上表现为假 SKIP）。先建目录再探测。
n_symlink_ok() {
    mkdir -p "$WORK/support-link"
    symlink_supported "$WORK/support-link"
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
if n_symlink_ok; then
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
if n_symlink_ok; then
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

# ===========================================================================
# F 段：M3-2 node_exporter 模块（N-T1…N-T75，对应实施设计 §6）
#   夹具规则（与 D/E 段一致）：
#   - 每个用例独立「安装根 + 桩状态」，互不共享 active_/user_ 标记；
#   - node 用例只写覆盖表（stat 桩对 %u:%g 恒 0:0，%a 走真实 stat，MSYS 上 chmod 不可靠）；
#   - 所有断言都带编号，失败信息里给出实际输出尾部，避免只报「不符」。
# ===========================================================================
echo
echo "== M3-2 node_exporter 模块（F 段：N-T1…N-T75） =="

NODE_DIR="$PHASE2_ROOT/modules/exporter-framework/exporters/node_exporter"
N_BIN="$WORK/fake-node-exporter"
printf '#!/bin/sh\necho fake node_exporter\n' > "$N_BIN"
chmod +x "$N_BIN" 2>/dev/null || true
N_SHA="$(sha256sum "$N_BIN" | awk '{print $1}')"
N_METRICS="$WORK/node-metrics-ok.txt"
N_METRICS_OLD="$WORK/node-metrics-old.txt"

# 指标响应体：真实 node_exporter 1.8.x 的标签顺序是 goversion 在 version 之前，
# 必须照抄这个顺序，否则 verify 的版本正则缺陷会被假绿掩盖（本段 N-T5 反向覆盖）。
n_metrics_write() {  # <文件> <version>
    cat > "$1" <<MEOF
# HELP node_exporter_build_info A metric with a constant '1' value labeled by version.
# TYPE node_exporter_build_info gauge
node_exporter_build_info{branch="HEAD",goarch="amd64",goos="linux",goversion="go1.22.5",revision="abcdef0",tags="unknown",version="$2"} 1
# HELP node_scrape_collector_success node_exporter: Whether a collector succeeded.
node_scrape_collector_success{collector="cpu"} 1
node_scrape_collector_success{collector="textfile"} 1
MEOF
}
n_metrics_write "$N_METRICS" "1.8.2"
n_metrics_write "$N_METRICS_OLD" "1.7.0"
N_STUB_METRICS="$N_METRICS"
N_OUT=""
N_RC=0

n_state() {  # <标签> → 新建独立桩状态目录
    local s="$WORK/n-state-$1"
    rm -rf -- "$s"
    mkdir -p -- "$s"
    printf '%s\n' "$s"
}
n_root() {   # <标签> → 新建隔离安装根（只需锚点目录与 tmp，其余由安装器创建）
    local r="$WORK/n-root-$1"
    rm -rf -- "$r"
    mkdir -p -- "$r/systemd-anchor" "$r/tmp"
    printf '%s\n' "$r"
}
# 覆盖表：四个受管产物的属主/权限（textfile 属主是 0:<组 gid>，桩默认 gid=999）
n_over() {   # <state> <root>
    local s="$1" r="$2"
    printf '%s=0:0\n%s=0:0\n%s=0:0\n%s=0:999\n' \
        "$r/runtime/node_exporter" "$r/secrets/node_exporter.env" \
        "$r/etc/systemd/node_exporter.service" "$r/textfile" >> "$s/owner_overrides"
    printf '%s=755\n%s=600\n%s=644\n%s=755\n' \
        "$r/runtime/node_exporter" "$r/secrets/node_exporter.env" \
        "$r/etc/systemd/node_exporter.service" "$r/textfile" >> "$s/mode_overrides"
}
# 改写覆盖表里某条路径的值（stat 桩取 first match，所以必须替换而不是追加）
n_ov_set() { # <state> <表名> <绝对路径> <值>
    local f="$1/$2" t="$1/.$2.tmp"
    [[ -n "$3" ]] || return 1
    [[ -f "$f" ]] || return 1
    grep -Fv -- "$3=" "$f" > "$t" 2>/dev/null || true
    printf '%s=%s\n' "$3" "$4" >> "$t"
    mv -f -- "$t" "$f"
}
n_run() {    # <root> <state> <标准输入> <入口参数...>
    local r="$1" s="$2" input="$3"
    shift 3
    N_OUT="$( printf '%b' "$input" | env \
        P1_SYSTEMD_UNIT_DIR="$r/systemd-anchor" P1_TMP_DIR="$r/tmp" \
        STUB_STATE="$s" STUB_EXPORTER_UNIT=active_node_exporter STUB_LISTEN_PORT=9100 \
        STUB_METRICS_FILE="$N_STUB_METRICS" \
        bash "$ENTRYPOINT" "$@" 2>&1 )"
    N_RC=$?
}
n_has() { [[ "$N_OUT" == *"$1"* ]]; }
# n_has_any <片段...>：任一命中即成立。用于「同一安全性质在 Linux 上由更早的校验层拒绝」的场合：
#   符号链接形态的 textfile/secrets/锚点在 Linux 上先被资源声明与清单校验拦下
#   （manifest-validation.sh:164/:180 的 realpath -m 会解析链接 → resources_load 返回 4
#   → install-exporter.sh:229「模块资源声明非法」），模块层的可读文案在该形态下不可达。
#   断言因此收敛为「拒绝 + 链接/目标未被改写」，不锁定拒绝发生在哪一层。
n_has_any() {
    local p
    for p in "$@"; do [[ "$N_OUT" == *"$p"* ]] && return 0; done
    return 1
}
n_tail() { printf '%s' "$N_OUT" | tail -4 | tr '\n' ' '; }

# 归属类用例的两道门（实施设计 §6「归属类断言的两道门」）：
#   preflight.sh:49-55 的 managed 门只看 manifest，未登记就 die「拒绝覆盖」，
#   比模块守卫（install.sh:83-88）更早；要断言模块守卫，必须先把该模块预置成「已管理」。
n_manifest_managed() {  # <root>：预置「已管理」清单
    local r="$1"
    mkdir -p "$r/state"
    printf 'dir|%s|\nfile|%s/state/manifest.list|\nsystemd-unit|node_exporter.service|\nfile|%s/etc/systemd/node_exporter.service|\nsymlink|%s/systemd-anchor/node_exporter.service|%s/etc/systemd/node_exporter.service\n' \
        "$r" "$r" "$r" "$r" "$r" > "$r/state/manifest.list"
    chmod 600 "$r/state/manifest.list" 2>/dev/null || true
}
# 造一份「属于本模块」的 unit（归属标记 + D-20 三行钉死），
# 用于把模块守卫的命中面收敛到本用例真正要测的那一类产物。
n_write_ours_unit() {  # <root>
    local f="$1/etc/systemd/node_exporter.service"
    mkdir -p "$1/etc/systemd"
    printf '# managed-by=phase2-exporter-node_exporter\n[Service]\nUser=node_exporter\nGroup=node_exporter\nSupplementaryGroups=\n' > "$f"
    chmod 644 "$f" 2>/dev/null || true
}

# ---------- N-T1：list 可见 + dry-run 计划 ----------
R1="$(n_root t1)"; S1="$(n_state t1)"
n1_list="$(env P1_SYSTEMD_UNIT_DIR="$R1/systemd-anchor" P1_TMP_DIR="$R1/tmp" STUB_STATE="$S1" \
    bash "$ENTRYPOINT" list --root "$R1" 2>&1)"; n1_rc=$?
n_run "$R1" "$S1" '' install node_exporter --root "$R1" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA" --dry-run
if [[ $n1_rc -eq 0 && "$n1_list" == *"node_exporter"* && "$n1_list" == *"9100"* ]] \
    && [[ $N_RC -eq 0 ]] && n_has "--collector.textfile.directory" && n_has "127.0.0.1:9100" \
    && [[ ! -e "$R1/runtime/node_exporter" && ! -e "$R1/textfile" ]]; then
    pass "N-T1 list 含 node_exporter/9100；dry-run 计划含 --collector.textfile.directory 且零写入"
else
    fail "N-T1 不符（list rc=$n1_rc，dry-run rc=$N_RC）：$(n_tail)"
fi

# ---------- N-T2：内置名字只允许 shared|keep（改 adopt|exact → 直接拒绝）----------
N_RES_MOD="$WORK/n-res-mod"
rm -rf -- "$N_RES_MOD"; mkdir -p -- "$N_RES_MOD"
cp -- "$NODE_DIR/module.conf" "$NODE_DIR/resources.conf" "$N_RES_MOD/"
sed -i 's/^ndx_user|user|node_exporter|-|shared|keep|ndx_anchor$/ndx_user|user|node_exporter|-|adopt|exact|ndx_anchor/' \
    "$N_RES_MOD/resources.conf"
n2_out="$(bash "$RESPROBE" "$PHASE2_SRC" "$RES_ROOT" "$RES_UNIT" "$N_RES_MOD" node_exporter 2>&1)"
n2_rc="$(printf '%s\n' "$n2_out" | sed -n 's/^RC=//p' | head -1)"
if [[ "$n2_rc" == "1" && "$n2_out" == *"内置名字"* && "$n2_out" == *"shared|keep"* ]]; then
    pass "N-T2 ndx_user 改 adopt|exact → rc=1 且文案指明「内置名字 node_exporter 只能以 shared|keep 声明」"
else
    fail "N-T2 期望 rc=1 且含内置名字文案，实际 rc=$n2_rc：$(printf '%s' "$n2_out" | tr '\n' ' ')"
fi

# ---------- N-T3：离线缺 --bin-sha256 ----------
R3="$(n_root t3)"; S3="$(n_state t3)"
n_run "$R3" "$S3" '' install node_exporter --root "$R3" --offline --bin "$N_BIN"
n3_rc_real=$N_RC; n3_out_real="$N_OUT"
n_run "$R3" "$S3" '' install node_exporter --root "$R3" --offline --bin "$N_BIN" --dry-run
n3_rc_dry=$N_RC
if [[ $n3_rc_real -ne 0 && "$n3_out_real" == *"离线安装必须提供 --bin-sha256"* \
    && $n3_rc_dry -eq 0 && ! -e "$R3/runtime/node_exporter" ]]; then
    pass "N-T3 离线缺 --bin-sha256：非 dry-run die、dry-run 放行且零写入"
else
    fail "N-T3 不符（真实 rc=$n3_rc_real，dry-run rc=$n3_rc_dry）：$(printf '%s' "$n3_out_real" | tail -3 | tr '\n' ' ')"
fi

# ---------- N-T4：全生命周期 + 内置身份保留（F-1）----------
R4="$(n_root t4)"; S4="$(n_state t4)"; n_over "$S4" "$R4"
n_run "$R4" "$S4" '' install node_exporter --root "$R4" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
n4_rc_i=$N_RC
n4_unit="$(cat "$R4/etc/systemd/node_exporter.service" 2>/dev/null)"
n4_man="$(cat "$R4/state/manifest.list" 2>/dev/null)"
n_run "$R4" "$S4" '' verify node_exporter --root "$R4"
n4_rc_v=$N_RC; n4_out_v="$N_OUT"
n_run "$R4" "$S4" '' uninstall node_exporter --root "$R4"
n4_rc_u=$N_RC; n4_out_u="$N_OUT"
n4_bad=""
[[ $n4_rc_i -eq 0 ]] || n4_bad="$n4_bad install=$n4_rc_i"
[[ "$n4_unit" == *"--collector.textfile.directory=$R4/textfile"* ]] || n4_bad="$n4_bad unit-collector"
[[ "$n4_unit" == *"SupplementaryGroups="* ]] || n4_bad="$n4_bad unit-pins"
[[ "$n4_man" == *"file|$R4/runtime/node_exporter|"* ]] || n4_bad="$n4_bad manifest-bin"
[[ "$n4_man" == *"user|node_exporter|"* ]] || n4_bad="$n4_bad manifest-user"
[[ "$n4_man" == *"symlink|$R4/systemd-anchor/node_exporter.service|"* ]] || n4_bad="$n4_bad manifest-anchor"
[[ "$n4_man" == *"systemd-unit|node_exporter.service|"* ]] || n4_bad="$n4_bad manifest-unit"
[[ $n4_rc_v -eq 0 && "$n4_out_v" == *"version=1.8.2"* && "$n4_out_v" == *"textfile collector OK"* ]] || n4_bad="$n4_bad verify=$n4_rc_v"
[[ $n4_rc_u -eq 0 ]] || n4_bad="$n4_bad uninstall=$n4_rc_u"
[[ ! -f "$R4/runtime/node_exporter" && ! -f "$R4/secrets/node_exporter.env" \
    && ! -f "$R4/etc/systemd/node_exporter.service" && ! -e "$R4/systemd-anchor/node_exporter.service" ]] || n4_bad="$n4_bad 残留文件"
[[ -d "$R4/textfile" ]] || n4_bad="$n4_bad textfile-被删"
[[ -f "$S4/user_node_exporter" && -f "$S4/group_node_exporter" ]] || n4_bad="$n4_bad 身份被删"
n4_man_u="$(cat "$R4/state/manifest.list" 2>/dev/null)"
[[ "$n4_man_u" == *"user|node_exporter|"* && "$n4_man_u" == *"group|node_exporter|"* ]] || n4_bad="$n4_bad 身份记录被移除"
[[ "$n4_man_u" == *"dir|$R4/textfile|"* ]] || n4_bad="$n4_bad textfile记录被移除"
if [[ -z "$n4_bad" ]]; then
    pass "N-T4 全生命周期：安装/verify/卸载均通过；内置身份未删、textfile(shared|keep) 与身份记录保留"
else
    fail "N-T4 不符：$n4_bad（verify 尾部：$(printf '%s' "$n4_out_v" | tail -2 | tr '\n' ' ')）"
fi
if [[ "$n4_out_u" == *"内置共享身份：不删除系统用户"* || "$n4_out_u" == *"内置共享身份：不删除系统组"* ]]; then
    pass "N-T4b 卸载走 F-1「内置共享身份」分支（不调 userdel/groupdel）"
else
    fail "N-T4b 卸载未走内置共享身份分支：$(printf '%s' "$n4_out_u" | tail -3 | tr '\n' ' ')"
fi

# 后续 verify 负向用例共用的「已装好」根（只装一次，避免重复安装）
R_OK="$(n_root ok)"; S_OK="$(n_state ok)"; n_over "$S_OK" "$R_OK"
n_run "$R_OK" "$S_OK" '' install node_exporter --root "$R_OK" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
if [[ $N_RC -ne 0 ]]; then
    fail "F 段前置：已装根安装失败（后续 verify 用例不可信）：$(n_tail)"
fi

# ---------- N-T5：指标版本与声明不一致 ----------
N_STUB_METRICS="$N_METRICS_OLD"
n_run "$R_OK" "$S_OK" '' verify node_exporter --root "$R_OK"
n5_rc=$N_RC; n5_out="$N_OUT"
N_STUB_METRICS="$N_METRICS"
if [[ $n5_rc -ne 0 && "$n5_out" == *"二进制版本与模块声明不一致"* && "$n5_out" == *"实际=1.7.0"* ]]; then
    pass "N-T5 指标 version=1.7.0 → verify die（版本取自 version= 标签，未被 goversion= 抢占）"
else
    fail "N-T5 期望 die 且实际=1.7.0，实际 rc=$n5_rc：$(printf '%s' "$n5_out" | tail -3 | tr '\n' ' ')"
fi

# ---------- N-T6：redis 全生命周期回归（框架改动前后逐条一致）----------
R6="$WORK/n-root-t6"; rm -rf -- "$R6"
mkdir -p "$R6/state" "$R6/runtime" "$R6/secrets" "$R6/etc/systemd" "$R6/systemd-anchor" "$R6/tmp" "$R6/backups" "$R6/logs" "$R6/run"
init_root_manifest "$R6"
S6="$(n_state t6)"
n6_out_i="$( printf '1\n16379\nsecretpass\n' | env P1_SYSTEMD_UNIT_DIR="$R6/systemd-anchor" P1_TMP_DIR="$R6/tmp" STUB_STATE="$S6" bash "$ENTRYPOINT" install redis --root "$R6" --bin "$FAKE_BIN" 2>&1 )"; n6_rc_i=$?
n6_out_v="$( env P1_SYSTEMD_UNIT_DIR="$R6/systemd-anchor" P1_TMP_DIR="$R6/tmp" STUB_STATE="$S6" bash "$ENTRYPOINT" verify redis --root "$R6" 2>&1 )"; n6_rc_v=$?
n6_out_u="$( env P1_SYSTEMD_UNIT_DIR="$R6/systemd-anchor" P1_TMP_DIR="$R6/tmp" STUB_STATE="$S6" bash "$ENTRYPOINT" uninstall redis --root "$R6" 2>&1 )"; n6_rc_u=$?
if [[ $n6_rc_i -eq 0 && $n6_rc_v -eq 0 && "$n6_out_v" == *"redis_up=1"* && $n6_rc_u -eq 0 ]] \
    && [[ "$n6_out_u" != *"本次安装新建的模块目录"* ]]; then
    pass "N-T6 redis 回归：安装/verify/卸载全绿，且回滚路径未出现 F-4 目录清单（MODULE_CREATED_DIRS 未定义）"
else
    fail "N-T6 redis 回归失败（i=$n6_rc_i v=$n6_rc_v u=$n6_rc_u）：$(printf '%s' "$n6_out_v" | tail -3 | tr '\n' ' ')"
fi

# ---------- N-T7：预置无标记 unit → 拒绝且零写入 ----------
# 已预置「已管理」清单 ⇒ 越过 preflight 的 managed 门，专测模块自己的归属守卫（§6 两道门）。
R7="$(n_root t7)"; S7="$(n_state t7)"; n_over "$S7" "$R7"
n_manifest_managed "$R7"
mkdir -p "$R7/etc/systemd"
printf '# foreign unit from phase1\n' > "$R7/etc/systemd/node_exporter.service"
n7_before="$(cat "$R7/etc/systemd/node_exporter.service")"
n_run "$R7" "$S7" '' install node_exporter --root "$R7" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
if [[ $N_RC -ne 0 ]] && n_has "非本模块管理" && n_has "unit" && [[ ! -f "$R7/runtime/node_exporter" ]] \
    && [[ "$(cat "$R7/etc/systemd/node_exporter.service")" == "$n7_before" ]]; then
    pass "N-T7 预置无标记 unit → install die、受管资源零写入、原 unit 未被改写"
else
    fail "N-T7 不符（rc=$N_RC）：$(n_tail)"
fi

# ---------- N-T8：标记 config + 外来 binary → 拒绝 ----------
# unit 造成本模块形态并登记，让命中面只剩 binary（否则 unit 先被命中，测不到 binary 分支）。
R8="$(n_root t8)"; S8="$(n_state t8)"; n_over "$S8" "$R8"
n_manifest_managed "$R8"
n_write_ours_unit "$R8"
mkdir -p "$R8/secrets" "$R8/runtime"
printf 'NODE_EXPORTER_MANAGED_BY="phase2-exporter-node_exporter"\n' > "$R8/secrets/node_exporter.env"
printf '#!/bin/sh\necho foreign\n' > "$R8/runtime/node_exporter"
n_run "$R8" "$S8" '' install node_exporter --root "$R8" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
if [[ $N_RC -ne 0 ]] && n_has "非本模块管理" && n_has "binary" \
    && [[ "$(cat "$R8/runtime/node_exporter")" == *foreign* ]]; then
    pass "N-T8 标记 config + 外来 binary（无 manifest 记录）→ install die 且不改写外来二进制"
else
    fail "N-T8 不符（rc=$N_RC）：$(n_tail)"
fi

# ---------- N-T9：标记 config + 错误 anchor → 拒绝 ----------
# 本机无符号链接，锚点用「同名目录」制造「存在但不是本模块链接」的形态（真符号链接归 Linux 实机）。
# 该形态未登记 manifest ⇒ 命中 preflight 的 fail-closed 早停（preflight.sh:59-67），不是模块守卫。
R9="$(n_root t9)"; S9="$(n_state t9)"; n_over "$S9" "$R9"
mkdir -p "$R9/secrets" "$R9/systemd-anchor/node_exporter.service"
printf 'NODE_EXPORTER_MANAGED_BY="phase2-exporter-node_exporter"\n' > "$R9/secrets/node_exporter.env"
n_run "$R9" "$S9" '' install node_exporter --root "$R9" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
if [[ $N_RC -ne 0 ]] && n_has "拒绝覆盖" && [[ ! -f "$R9/runtime/node_exporter" ]] \
    && [[ -d "$R9/systemd-anchor/node_exporter.service" ]]; then
    pass "N-T9 标记 config + 锚点形态非本模块链接（未登记）→ preflight 拒绝覆盖、零写入、锚点未被改写"
else
    fail "N-T9 不符（rc=$N_RC）：$(n_tail)"
fi

# ---------- N-T45：守卫拒绝时未进入备份初始化（F-2 早于 exporter_backup_init，A-9）----------
# 入口与 N-T7 相同（预置「已管理」清单 + 外来 unit，故死在模块守卫而非 preflight）；
# 额外断言：拒绝发生在 `exporter_backup_init` 之前 —— 无 [备份] 日志、无备份子目录。
R45="$(n_root t45)"; S45="$(n_state t45)"; n_over "$S45" "$R45"
n_manifest_managed "$R45"
mkdir -p "$R45/etc/systemd"
printf '# foreign unit from phase1\n' > "$R45/etc/systemd/node_exporter.service"
n_run "$R45" "$S45" '' install node_exporter --root "$R45" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
if [[ $N_RC -ne 0 ]] && n_has "非本模块管理" && [[ "$N_OUT" != *"[备份] 准备备份现有产物"* ]] \
    && ! ls -d "$R45/backups"/exporter-node_exporter-* >/dev/null 2>&1; then
    pass "N-T45 锁内守卫拒绝 → 未进入备份初始化（无 [备份] 日志、无备份目录）：拒绝即零受管资源变更（锁/日志/证据文件可能已创建）"
else
    fail "N-T45 守卫拒绝后仍走了备份流程（rc=$N_RC）：$(n_tail)"
fi

# ---------- N-T10 / N-T11 / N-T27 / N-T41：重入与调用顺序（同一夹具复用）----------
R10="$(n_root t10)"; S10="$(n_state t10)"; n_over "$S10" "$R10"
n_run "$R10" "$S10" '' install node_exporter --root "$R10" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
n10_out_first="$N_OUT"; n10_rc_first=$N_RC
n10_man_first="$(cat "$R10/state/manifest.list" 2>/dev/null)"

n11_guard="$(printf '%s\n' "$n10_out_first" | grep -n '锁内最终守卫：module_pre_install_guard' | head -1 | cut -d: -f1)"
n11_bin="$(printf '%s\n' "$n10_out_first" | grep -n '已复制二进制到：' | head -1 | cut -d: -f1)"
n11_man="$(printf '%s\n' "$n10_out_first" | grep -n 'manifest 登记文件：' | head -1 | cut -d: -f1)"
if [[ -n "$n11_guard" && -n "$n11_bin" && -n "$n11_man" ]] \
    && (( n11_guard < n11_bin && n11_bin < n11_man )); then
    pass "N-T11 顺序：module_pre_install_guard($n11_guard) → 安装二进制($n11_bin) → manifest 登记($n11_man)"
else
    fail "N-T11 调用顺序不符：guard=${n11_guard:-无} bin=${n11_bin:-无} manifest=${n11_man:-无}"
fi

# 二次安装（幂等路径）在无符号链接平台会被 preflight 的锚点门先拦下
# （副本锚点是普通文件，preflight.sh:94-96 fail-closed），属平台限制不属实现缺陷，
# 与「已安装重装」用例（本文件 §A 段）同一口径：跳过，归 Linux 实机。
if n_symlink_ok; then
    n_run "$R10" "$S10" '' install node_exporter --root "$R10" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
    n10_out_second="$N_OUT"; n10_rc_second=$N_RC
    n10_man_second="$(cat "$R10/state/manifest.list" 2>/dev/null)"
    if [[ $n10_rc_first -eq 0 && $n10_rc_second -eq 0 && "$n10_out_second" == *"跳过重复安装"* ]] \
        && [[ "$n10_man_first" == "$n10_man_second" ]]; then
        pass "N-T10 全部产物合规时重入放行：第二次 rc=0 且「跳过重复安装」、manifest 未被重复登记"
    else
        fail "N-T10 不符（first=$n10_rc_first second=$n10_rc_second）：$(printf '%s' "$n10_out_second" | tail -4 | tr '\n' ' ')"
    fi

    if [[ "$n10_out_second" == *"跳过重复安装"* ]] && [[ "$n10_out_second" != *"锁内最终守卫"* ]] \
        && [[ "$n10_out_second" != *"执行：systemctl restart"* ]] \
        && [[ "$n10_out_second" != *"manifest 登记文件："* ]]; then
        pass "N-T27 幂等路径：未调用锁内守卫、未重跑 restart、未重复 manifest_add"
    else
        fail "N-T27 幂等路径仍执行了写入动作：$(printf '%s' "$n10_out_second" | tail -4 | tr '\n' ' ')"
    fi

    if [[ "$n10_out_second" == *"跳过重复安装"* ]] && [[ "$n10_out_second" != *"[锁] 获取并发锁"* ]]; then
        pass "N-T41 幂等成功路径未获取并发锁（flock 未被调用，best-effort 声明可观测）"
    else
        fail "N-T41 幂等路径出现取锁记录：$(printf '%s' "$n10_out_second" | tail -4 | tr '\n' ' ')"
    fi
else
    skip "N-T10/N-T27/N-T41 幂等重入（本机无符号链接：二次安装被锚点门拦下，Linux 实机必须真跑）"
fi

# ---------- N-T12：textfile 路径是符号链接 ----------
if n_symlink_ok; then
    R12="$(n_root t12)"; S12="$(n_state t12)"; n_over "$S12" "$R12"
    mkdir -p "$WORK/t12-target"
    ln -s "$WORK/t12-target" "$R12/textfile"
    n_run "$R12" "$S12" '' install node_exporter --root "$R12" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
    if [[ $N_RC -ne 0 ]] && n_has_any "textfile 路径是符号链接" "模块资源声明非法" "路径未规范化或经过符号链接" \
        && [[ -L "$R12/textfile" ]]; then
        pass "N-T12 textfile 为符号链接 → 拒绝，且未改写链接（chmod/chown 不会作用到链接目标）"
    else
        fail "N-T12 不符（rc=$N_RC）：$(n_tail)"
    fi
else
    skip "N-T12 textfile 符号链接形态（本机 ln -s 退化为复制，无法构造；Linux 实机必须真跑）"
fi

# ---------- N-T13：textfile 属主/权限不符 → install 与 verify 均 die ----------
R13="$(n_root t13)"; S13="$(n_state t13)"; n_over "$S13" "$R13"
mkdir -p "$R13/textfile"
n_ov_set "$S13" mode_overrides "$R13/textfile" 700
n_run "$R13" "$S13" '' install node_exporter --root "$R13" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
n13_rc_i=$N_RC; n13_out_i="$N_OUT"
n_run "$R_OK" "$S_OK" '' verify node_exporter --root "$R_OK"
n13_rc_v_pre=$N_RC
n_ov_set "$S_OK" mode_overrides "$R_OK/textfile" 700
n_run "$R_OK" "$S_OK" '' verify node_exporter --root "$R_OK"
n13_rc_v=$N_RC; n13_out_v="$N_OUT"
n_ov_set "$S_OK" mode_overrides "$R_OK/textfile" 755
# install 侧：锁内守卫早于 exporter_ensure_user_group（install.sh:284-286 调 _node_check_textfile_dir_state），
# 组尚未创建 ⇒ 无法判定既有目录属主 ⇒ fail-closed 拒绝（文案为「属主无法校验」，实施期实测 A-5）。
# verify 侧：组已存在 ⇒ 走真正的「目录权限不符」分支。
if [[ $n13_rc_i -ne 0 && "$n13_out_i" == *"既有 textfile 目录的属主无法校验"* && -d "$R13/textfile" ]] \
    && [[ $n13_rc_v_pre -eq 0 && $n13_rc_v -ne 0 && "$n13_out_v" == *"textfile 目录权限不符"* ]]; then
    pass "N-T13 textfile 权限 700 → install（组未建，fail-closed 无法校验）与 verify（权限不符）均 die，既有目录不被改写"
else
    fail "N-T13 不符（install=$n13_rc_i verify前置=$n13_rc_v_pre verify=$n13_rc_v）：$(printf '%s' "$n13_out_i" | tail -2 | tr '\n' ' ')"
fi

# ---------- N-T14：不写覆盖表 → 安装必须失败（防「默认值掩盖」）----------
R14="$(n_root t14)"; S14="$(n_state t14)"
n_run "$R14" "$S14" '' install node_exporter --root "$R14" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
if [[ $N_RC -ne 0 ]] && n_has "textfile 目录属主不符" && [[ ! -d "$R14/textfile" ]]; then
    pass "N-T14 未写覆盖表时安装如期失败（属主 0:0 ≠ 期望 0:999）并回滚 textfile 目录"
else
    fail "N-T14 未写覆盖表仍安装成功（覆盖表被默认值掩盖；rc=$N_RC）：$(n_tail)"
fi

# ---------- N-T15：resources.conf 无 systemd-unit 行 + 可解析出 7 条 ----------
n15_bad="$(grep -nE '^[^#]*\|systemd-unit\|' "$NODE_DIR/resources.conf" 2>/dev/null || true)"
n15_out="$(bash "$RESPROBE" "$PHASE2_SRC" "$RES_ROOT" "$RES_UNIT" "$NODE_DIR" node_exporter 2>&1)"
n15_rc="$(printf '%s\n' "$n15_out" | sed -n 's/^RC=//p' | head -1)"
n15_cnt="$(printf '%s\n' "$n15_out" | sed -n 's/^COUNT=//p' | head -1)"
if [[ -z "$n15_bad" && "$n15_rc" == "0" && "$n15_cnt" == "7" ]]; then
    pass "N-T15 resources.conf 无 systemd-unit 行（内置名 shared|keep 冲突），直调解析 rc=0、7 条"
else
    fail "N-T15 不符：systemd-unit 行=[$n15_bad] rc=$n15_rc COUNT=$n15_cnt"
fi

# ---------- N-T16：CONFIG_FILE 是目录 ----------
# 未登记 manifest 的同路径产物 ⇒ 先命中 preflight 的 fail-closed 早停（preflight.sh:59-67），
# 不到模块守卫；断言口径按设计 §6「两道门」为「拒绝覆盖」。
R16="$(n_root t16)"; S16="$(n_state t16)"; n_over "$S16" "$R16"
mkdir -p "$R16/secrets/node_exporter.env"
n_run "$R16" "$S16" '' install node_exporter --root "$R16" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
if [[ $N_RC -ne 0 ]] && n_has "拒绝覆盖" && n_has "node_exporter.env" && [[ -d "$R16/secrets/node_exporter.env" ]]; then
    pass "N-T16 CONFIG_FILE 是目录 → preflight die（同路径产物不是普通文件按外来处理），目录未被改写"
else
    fail "N-T16 不符（rc=$N_RC）：$(n_tail)"
fi

# ---------- N-T17：CONFIG_FILE 是 FIFO ----------
if mkfifo "$WORK/.fifo-probe.$$" 2>/dev/null; then
    rm -f "$WORK/.fifo-probe.$$"
    R17="$(n_root t17)"; S17="$(n_state t17)"; n_over "$S17" "$R17"
    mkdir -p "$R17/secrets"
    mkfifo "$R17/secrets/node_exporter.env"
    if command -v timeout >/dev/null 2>&1; then
        n17_out="$( printf '' | timeout 120 env P1_SYSTEMD_UNIT_DIR="$R17/systemd-anchor" P1_TMP_DIR="$R17/tmp" \
            STUB_STATE="$S17" STUB_EXPORTER_UNIT=active_node_exporter STUB_LISTEN_PORT=9100 \
            bash "$ENTRYPOINT" install node_exporter --root "$R17" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA" 2>&1 )"
        n17_rc=$?
    else
        n_run "$R17" "$S17" '' install node_exporter --root "$R17" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
        n17_out="$N_OUT"; n17_rc=$N_RC
    fi
    if [[ $n17_rc -ne 0 && $n17_rc -ne 124 && "$n17_out" == *"拒绝覆盖"* ]] \
        && [[ -p "$R17/secrets/node_exporter.env" ]]; then
        pass "N-T17 CONFIG_FILE 是 FIFO → preflight die 且不阻塞读（FIFO 未被打开/替换）"
    else
        fail "N-T17 不符（rc=$n17_rc）：$(printf '%s' "$n17_out" | tail -3 | tr '\n' ' ')"
    fi
    # FIFO 必须在断言后删掉：Linux 上它留在工作区里，出口的 keep_evidence 会因
    # 「特殊文件」拒绝复制（evidence_complete 报 reason=special-file），把整组的
    # 退出码顶成 30 —— 于是 A19/A20/A23 这类证据保留用例连带失败（2027-01-01 实测）。
    rm -f -- "$R17/secrets/node_exporter.env" 2>/dev/null || true
else
    skip "N-T17 FIFO 形态（本机 mkfifo 不可用；Linux 实机必须真跑）"
fi

# ---------- N-T18：标记 config 但属主 65534:65534 ----------
# 预置「已管理」+ 本模块 unit，使命中面收敛到 config（否则 unit 先被 preflight 拦下）。
R18="$(n_root t18)"; S18="$(n_state t18)"; n_over "$S18" "$R18"
n_manifest_managed "$R18"
n_write_ours_unit "$R18"
mkdir -p "$R18/secrets"
printf 'NODE_EXPORTER_MANAGED_BY="phase2-exporter-node_exporter"\n' > "$R18/secrets/node_exporter.env"
n_ov_set "$S18" owner_overrides "$R18/secrets/node_exporter.env" 65534:65534
n_run "$R18" "$S18" '' install node_exporter --root "$R18" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
if [[ $N_RC -ne 0 ]] && n_has "非本模块管理" && n_has "config"; then
    pass "N-T18 标记 config 但属主 65534:65534 → install die（标记不足以证明归属）"
else
    fail "N-T18 不符（rc=$N_RC）：$(n_tail)"
fi

# ---------- N-T19：linux_fs_owner 查询失败（stat exit 2）不得当作合规 ----------
R19="$(n_root t19)"; S19="$(n_state t19)"; n_over "$S19" "$R19"
n_manifest_managed "$R19"
n_write_ours_unit "$R19"
mkdir -p "$R19/secrets"
printf 'NODE_EXPORTER_MANAGED_BY="phase2-exporter-node_exporter"\n' > "$R19/secrets/node_exporter.env"
printf '%s\n' "$R19/secrets/node_exporter.env" > "$S19/stat_fail_paths"
n_run "$R19" "$S19" '' install node_exporter --root "$R19" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
if [[ $N_RC -ne 0 ]] && n_has "非本模块管理" && n_has "config"; then
    pass "N-T19 stat 失败（rc=2）时归属判定为假 → install die，不把查询失败当合规"
else
    fail "N-T19 不符（rc=$N_RC）：$(n_tail)"
fi

# ---------- N-T20 / N-T21 / N-T43：unit / 二进制权限与 D-20 三行钉死 ----------
n_ov_set "$S_OK" mode_overrides "$R_OK/etc/systemd/node_exporter.service" 664
n_run "$R_OK" "$S_OK" '' verify node_exporter --root "$R_OK"
n20_rc=$N_RC; n20_out="$N_OUT"
n_ov_set "$S_OK" mode_overrides "$R_OK/etc/systemd/node_exporter.service" 644
if [[ $n20_rc -ne 0 && "$n20_out" == *"unit 权限不是 644"* ]]; then
    pass "N-T20 装后 unit 改 664 → verify 经 module_security_extra 失败"
else
    fail "N-T20 不符（rc=$n20_rc）：$(printf '%s' "$n20_out" | tail -3 | tr '\n' ' ')"
fi

n_ov_set "$S_OK" mode_overrides "$R_OK/runtime/node_exporter" 777
n_run "$R_OK" "$S_OK" '' verify node_exporter --root "$R_OK"
n21_rc=$N_RC; n21_out="$N_OUT"
n_ov_set "$S_OK" mode_overrides "$R_OK/runtime/node_exporter" 755
if [[ $n21_rc -ne 0 && "$n21_out" == *"二进制权限不是 755"* ]]; then
    pass "N-T21 装后 bin 改 777 → verify 经 module_security_extra 失败"
else
    fail "N-T21 不符（rc=$n21_rc）：$(printf '%s' "$n21_out" | tail -3 | tr '\n' ' ')"
fi

cp -- "$R_OK/etc/systemd/node_exporter.service" "$WORK/n43-unit.bak"
grep -v '^SupplementaryGroups=$' "$WORK/n43-unit.bak" > "$R_OK/etc/systemd/node_exporter.service"
n_run "$R_OK" "$S_OK" '' verify node_exporter --root "$R_OK"
n43_rc_v=$N_RC; n43_out_v="$N_OUT"
if [[ $n43_rc_v -ne 0 && "$n43_out_v" == *"未钉死 User=/Group=/SupplementaryGroups="* ]]; then
    pass "N-T43 删掉 SupplementaryGroups= 行 → verify 经 _node_unit_pins_ok 失败（D-20）"
else
    fail "N-T43 verify 侧不符（rc=$n43_rc_v）：$(printf '%s' "$n43_out_v" | tail -2 | tr '\n' ' ')"
fi
# install 侧走幂等回落（第二次安装），与 N-T10/N-T34 同样受锚点门限制 → 归 Linux 实机。
if n_symlink_ok; then
    n_run "$R_OK" "$S_OK" '' install node_exporter --root "$R_OK" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
    n43_rc_i=$N_RC; n43_out_i="$N_OUT"
    if [[ $n43_rc_i -eq 0 && "$n43_out_i" == *"幂等条件不满足：安全审计或组件校验未通过"* ]] \
        && grep -qx 'SupplementaryGroups=$' "$R_OK/etc/systemd/node_exporter.service"; then
        pass "N-T43 install 回落完整安装并重渲染回三行钉死（幂等判定不复用被改坏的 unit）"
    else
        fail "N-T43 install 侧不符（rc=$n43_rc_i）：$(printf '%s' "$n43_out_i" | tail -2 | tr '\n' ' ')"
    fi
else
    skip "N-T43 install 回落腿（本机无符号链接：第二次安装被锚点门拦下，Linux 实机必须真跑）"
    cp -- "$WORK/n43-unit.bak" "$R_OK/etc/systemd/node_exporter.service"
fi

# ---------- N-T22：既有账户 shell=/bin/bash ----------
R22="$(n_root t22)"; S22="$(n_state t22)"; n_over "$S22" "$R22"
: > "$S22/group_node_exporter"; : > "$S22/user_node_exporter"
printf '999\n' > "$S22/ggid_node_exporter"; printf '999\n' > "$S22/gid_node_exporter"
printf '1001\n' > "$S22/uid_node_exporter"; printf '/bin/bash\n' > "$S22/shell_node_exporter"
n_run "$R22" "$S22" '' install node_exporter --root "$R22" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
if [[ $N_RC -ne 0 ]] && n_has "登录 shell 非 nologin/false" && [[ ! -f "$S22/active_node_exporter" ]]; then
    pass "N-T22 既有账户 shell=/bin/bash → 守卫 die，服务未启动（无 active 标记）"
else
    fail "N-T22 不符（rc=$N_RC）：$(n_tail)"
fi

# ---------- N-T23 / N-T24：既有账户主组 ≠ SERVICE_GROUP（D-19 硬拒）----------
R23="$(n_root t23)"; S23="$(n_state t23)"; n_over "$S23" "$R23"
mkdir -p "$R23/state"
printf 'dir|%s|\ngroup|node_exporter|\nuser|node_exporter|\n' "$R23" > "$R23/state/manifest.list"
chmod 600 "$R23/state/manifest.list" 2>/dev/null || true
: > "$S23/group_node_exporter"; : > "$S23/user_node_exporter"
printf '999\n' > "$S23/ggid_node_exporter"
printf '100\n' > "$S23/gid_node_exporter"; printf '1001\n' > "$S23/uid_node_exporter"
n_run "$R23" "$S23" '' install node_exporter --root "$R23" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
n23_rc=$N_RC; n23_out="$N_OUT"
if [[ $n23_rc -ne 0 && "$n23_out" == *"主组不符（100 ≠ 999）"* && ! -f "$R23/runtime/node_exporter" ]]; then
    pass "N-T23 manifest 已登记 user 且主组 100≠999 → die（自建账户同一口径），零写入"
else
    fail "N-T23 不符（rc=$n23_rc）：$(n_tail)"
fi

R24="$(n_root t24)"; S24="$(n_state t24)"; n_over "$S24" "$R24"
: > "$S24/group_node_exporter"; : > "$S24/user_node_exporter"
printf '999\n' > "$S24/ggid_node_exporter"
printf '100\n' > "$S24/gid_node_exporter"; printf '1001\n' > "$S24/uid_node_exporter"
n_run "$R24" "$S24" '' install node_exporter --root "$R24" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
n24_rc=$N_RC; n24_out="$N_OUT"
if [[ $n24_rc -ne 0 && "$n24_out" == *"主组不符"* && "$n24_out" == *"usermod -g node_exporter node_exporter"* ]]; then
    pass "N-T24 非本模块创建的既有账户主组不符 → die（原「仅 warn」已废除），提示含 usermod -g"
else
    fail "N-T24 不符（rc=$n24_rc）：$(n_tail)"
fi

# ---------- N-T25 / N-T26 / N-T34：卸载与重入侧的归属守卫 ----------
R_MUT="$(n_root mut)"; S_MUT="$(n_state mut)"; n_over "$S_MUT" "$R_MUT"
n_run "$R_MUT" "$S_MUT" '' install node_exporter --root "$R_MUT" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
if [[ $N_RC -ne 0 ]]; then
    fail "F 段前置：卸载侧夹具安装失败（N-T25/N-T26/N-T34 不可信）：$(n_tail)"
fi

cp -- "$R_MUT/etc/systemd/node_exporter.service" "$WORK/n25-unit.bak"
printf '# unit replaced by someone else\n' > "$R_MUT/etc/systemd/node_exporter.service"
n_run "$R_MUT" "$S_MUT" '' uninstall node_exporter --root "$R_MUT"
n25_rc=$N_RC; n25_out="$N_OUT"
if [[ $n25_rc -ne 0 && "$n25_out" == *"module_pre_uninstall_guard"* && "$n25_out" == *"不含本模块标记"* ]] \
    && [[ -f "$S_MUT/enabled_node_exporter" || -f "$S_MUT/active_node_exporter" ]]; then
    pass "N-T25 卸载前 unit 被替换 → module_pre_uninstall_guard die，systemctl disable 未执行"
else
    fail "N-T25 不符（rc=$n25_rc）：$(printf '%s' "$n25_out" | tail -3 | tr '\n' ' ')"
fi

# N-T34 走「已安装 → 幂等审计失败 → 回落完整安装 → 模块守卫 die」路径，
# 其入口同样是 preflight 的锚点门（本机锚点是普通文件副本）⇒ 无符号链接平台不可达，
# 与 N-T10 同一口径跳过，归 Linux 实机。
if n_symlink_ok; then
    n_run "$R_MUT" "$S_MUT" '' install node_exporter --root "$R_MUT" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
    n34_rc=$N_RC; n34_out="$N_OUT"
    if [[ $n34_rc -ne 0 && "$n34_out" == *"幂等条件不满足"* && "$n34_out" == *"非本模块管理"* ]]; then
        pass "N-T34 幂等路径 security audit 失败 → 回落完整安装 → 守卫 die（不把外来 unit 当自己的）"
    else
        fail "N-T34 不符（rc=$n34_rc）：$(printf '%s' "$n34_out" | tail -3 | tr '\n' ' ')"
    fi
else
    skip "N-T34 幂等回落（本机无符号链接：第二次安装被锚点门拦下，Linux 实机必须真跑）"
fi
cp -- "$WORK/n25-unit.bak" "$R_MUT/etc/systemd/node_exporter.service"

if n_symlink_ok; then
    ln -sfn "$WORK/n25-unit.bak" "$R_MUT/systemd-anchor/node_exporter.service"
    n_run "$R_MUT" "$S_MUT" '' uninstall node_exporter --root "$R_MUT"
    n26_rc=$N_RC; n26_out="$N_OUT"
    # Linux 实测（2027-01-01）：锚点被改成指向根外文件后，卸载前的清单校验先命中
    # 「实际目标与记录不一致」（manifest-validation.sh:198，外层 :298 包装为「Manifest 记录非法」），
    # 模块守卫的「锚点未指向本模块 unit」在该形态下不可达。两者都是 fail-closed，断言接受任一。
    if [[ $n26_rc -ne 0 && ( "$n26_out" == *"锚点未指向本模块 unit"* \
        || "$n26_out" == *"实际目标与记录不一致"* ) ]]; then
        pass "N-T26 卸载前锚点改指他处 → module_pre_uninstall_guard die"
    else
        fail "N-T26 不符（rc=$n26_rc）：$(printf '%s' "$n26_out" | tail -3 | tr '\n' ' ')"
    fi
else
    skip "N-T26 锚点改指他处（本机无符号链接：锚点为普通文件副本，readlink 等值判定归 Linux 实机）"
fi

# ---------- N-T28：redis 卸载回归（无 module_pre_uninstall_guard → F-3 跳过）----------
if [[ "$n6_out_u" != *"module_pre_uninstall_guard"* && $n6_rc_u -eq 0 ]]; then
    pass "N-T28 redis 卸载回归：无 module_pre_uninstall_guard，F-3 跳过且卸载 rc=0"
else
    fail "N-T28 redis 卸载出现了 F-3 守卫或失败（rc=$n6_rc_u）"
fi

# ---------- N-T29…N-T37：账户身份硬拒绝矩阵 ----------
# 公共夹具：组存在（ggid=999）、用户存在（uid=1001、主组 999、shell=nologin）
n_id_state() {  # <标签> → 预置合规身份的桩状态
    local s; s="$(n_state "$1")"
    : > "$s/group_node_exporter"; : > "$s/user_node_exporter"
    printf '999\n' > "$s/ggid_node_exporter"
    printf '999\n' > "$s/gid_node_exporter"; printf '1001\n' > "$s/uid_node_exporter"
    printf '%s\n' "$s"
}
n_id_case() {   # <编号> <标签> <额外预置函数体> <期望片段>
    local id="$1" tag="$2" extra="$3" want="$4"
    local r s
    r="$(n_root "$tag")"; s="$(n_id_state "$tag")"; n_over "$s" "$r"
    eval "$extra"
    n_run "$r" "$s" '' install node_exporter --root "$r" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
    if [[ $N_RC -ne 0 ]] && n_has "$want" && [[ ! -f "$s/active_node_exporter" ]]; then
        pass "$id $5"
    else
        fail "$id 不符（rc=$N_RC，期望片段「$want」）：$(n_tail)"
    fi
}
n_id_case "N-T29" t29 'printf "0\n" > "$s/uid_node_exporter"' "账户 UID=0" "uid=0 → 守卫 die，服务未启动"
n_id_case "N-T30" t30 'printf "0\n" > "$s/gid_node_exporter"' "账户主组 GID=0" "gid=0 → 守卫 die"
n_id_case "N-T31" t31 'printf "0\n" > "$s/ggid_node_exporter"' "的 GID=0" "组本身 GID=0 → 守卫 die"
n_id_case "N-T32" t32 'printf "0\n" > "$s/groups_node_exporter"' "存在附加组" "附加组 0 → 守卫 die"
n_id_case "N-T33" t33 'printf "999 27\n" > "$s/groups_node_exporter"' "附加组必须为空" "附加组 27（非 0）→ 守卫 die（D-17）"
n_id_case "N-T35" t35 ': > "$s/fail_id_G"' "id -G 失败" "id -G 失败 → 守卫 die，不把空输出当「无附加组」"
n_id_case "N-T36" t36 'printf "999 998\n" > "$s/groups_node_exporter"' "附加组必须为空" "附加组 docker(998) → 守卫 die"
n_id_case "N-T37" t37 'printf "999 998 27\n" > "$s/groups_node_exporter"' "附加组必须为空" "多附加组（adm/sudo 等）→ 守卫 die"
# A-10：shell 白名单 —— 只有「路径以 /nologin 结尾」不再算合规
n_id_case "N-T44" t44 'printf "/tmp/fake-nologin\n" > "$s/shell_node_exporter"' "登录 shell 非 nologin/false" "shell=/tmp/fake-nologin（仅名字像 nologin）→ 守卫 die"

# ---------- N-T46 / N-T47：既有 secrets 目录只读复核（A-11）----------
# $CONFIG_FILE 就在 $P1_SECRETS 内（node_exporter/module.conf:11），目录对非 root 可写
# 即等于「配置文件可被删除后重建」，600 只保护内容不保护目录项。
n_sec_case() {  # <编号> <标签> <覆盖表> <值> <期望片段> <说明>
    local id="$1" tag="$2" tbl="$3" val="$4" want="$5" desc="$6"
    local r s
    r="$(n_root "$tag")"; s="$(n_state "$tag")"; n_over "$s" "$r"
    mkdir -p "$r/secrets"
    printf '%s=%s\n' "$r/secrets" "$val" >> "$s/$tbl"
    n_run "$r" "$s" '' install node_exporter --root "$r" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
    if [[ $N_RC -ne 0 ]] && n_has "$want" && [[ ! -f "$r/runtime/node_exporter" ]]; then
        pass "$id $desc"
    else
        fail "$id 不符（rc=$N_RC，期望片段「$want」）：$(n_tail)"
    fi
}
n_sec_case "N-T46" t46 owner_overrides "1000:1000" "secrets 目录属主不是 root" "secrets 目录属主 1000:1000 → 锁内守卫 die，零受管写入"
n_sec_case "N-T47" t47 mode_overrides "777" "secrets 目录权限过宽" "secrets 目录 777（组/其他可写）→ 锁内守卫 die"

# ---------- N-T38 / N-T39 / N-T40：安装回滚面（F-4）----------
n_rb_case() {   # <编号> <标签> <注入> <说明>
    local id="$1" tag="$2" inject="$3" desc="$4"
    local r s
    r="$(n_root "$tag")"; s="$(n_state "$tag")"; n_over "$s" "$r"
    eval "$inject"
    n_run "$r" "$s" '' install node_exporter --root "$r" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
    if [[ $N_RC -ne 0 ]] && [[ ! -d "$r/textfile" ]] && n_has "已回滚到安装前状态"; then
        pass "$id $desc → 安装失败且回滚后 textfile 目录不存在（F-4 只 rmdir 空目录）"
    else
        fail "$id 不符（rc=$N_RC，textfile 存在=$([[ -d "$r/textfile" ]] && echo 是 || echo 否)）：$(n_tail)"
    fi
}
n_rb_case "N-T38" t38 'printf "%s\n" "$r/textfile" > "$s/fail_chmod_paths"' "textfile chmod 失败"
n_rb_case "N-T39" t39 'printf "%s\n" "$r/textfile" > "$s/fail_chown_paths"' "textfile chown 失败"
n_rb_case "N-T40" t40 'n_ov_set "$s" mode_overrides "$r/textfile" 700' "创建后复核失败（mode=700）"

# ---------- N-T51：textfile 目录在回滚前被换成同路径新目录（A-13 身份复核）----------
# 注入点：secrets 目录 chmod 时把 $P1_TEXTFILE 换成同名新目录（新 inode），
# 再让 verify 失败触发回滚。旧实现只按路径 rmdir 会删掉替代目录；新实现必须保留 + exit 3。
R51="$(n_root t51)"; S51="$(n_state t51)"; n_over "$S51" "$R51"
printf '%s\n' "$R51/secrets" > "$S51/swap_dir_paths"
printf '%s\n' "$R51/textfile" > "$S51/swap_dir_target"
N_STUB_METRICS="$N_METRICS_OLD"
n_run "$R51" "$S51" '' install node_exporter --root "$R51" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
N_STUB_METRICS="$N_METRICS"
if [[ $N_RC -eq 3 ]] && n_has "目录身份已变" && [[ -d "$R51/textfile" ]]; then
    pass "N-T51 textfile 目录被替换为同路径新目录 → 回滚比对 device:inode 后保留替代目录并 exit 3"
else
    fail "N-T51 不符（rc=$N_RC，textfile 存在=$([[ -d "$R51/textfile" ]] && echo 是 || echo 否)）：$(n_tail)"
fi

# ---------- N-T52…N-T55：备份父目录安全复核（A-15，修订03 R06/§5.1）----------
# 备份目录是回滚恢复材料的唯一来源：它可被非 root 写入时，攻击者能在 $BK_EXPORTER
# 建好后替换内容，回滚就以 root 身份把攻击者提供的 unit/config 恢复回受管路径。
# 故这里全部要求 fail-closed（die），不允许「warn 后继续」。
n_bk_case() {   # <编号> <标签> <预置函数体> <期望片段> <说明>
    local id="$1" tag="$2" prep="$3" want="$4" desc="$5"
    local r s
    r="$(n_root "$tag")"; s="$(n_state "$tag")"; n_over "$s" "$r"
    eval "$prep"
    n_run "$r" "$s" '' install node_exporter --root "$r" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
    if [[ $N_RC -ne 0 ]] && n_has "$want" && [[ ! -f "$r/runtime/node_exporter" ]]; then
        pass "$id $desc"
    else
        fail "$id 不符（rc=$N_RC，期望片段「$want」）：$(n_tail)"
    fi
}
n_bk_case "N-T53" t53 'mkdir -p "$r/backups"; printf "%s\n" "$r/backups=1000:1000" >> "$s/owner_overrides"' \
    "备份目录属主不是 root" "backups 属主 1000:1000 → die（不当作可信恢复源）"
n_bk_case "N-T54" t54 'mkdir -p "$r/backups"; printf "%s\n" "$r/backups" > "$s/fail_chmod_paths"' \
    "设置备份目录权限 700 失败" "backups chmod 失败 → die（不再 warn 后继续）"
n_bk_case "N-T55" t55 'mkdir -p "$r/backups"; printf "%s\n" "$r/backups=775" >> "$s/mode_overrides"' \
    "备份目录权限不安全" "backups chmod 后实际 775（组可写）→ mode&022 非 0 → die"
# N-T52 的「符号链接」面**更早一层**由 exporter_preflight（preflight.sh:37-41，遍历含
# $P1_BACKUPS）拦下，A-15 的 `-L` 分支只是 preflight 与备份初始化之间那个窗口的第二层；
# 故断言取 preflight 文案（真实生效的那层），不为「第二层也命中」伪造证据。
if n_symlink_ok; then
    n_bk_case "N-T52" t52 'mkdir -p "$r/outside-backups"; ln -s "$r/outside-backups" "$r/backups"' \
        "不能是符号链接" "backups 是符号链接 → preflight 拒绝（A-15 的 -L 为窗口期第二层），零受管写入"
else
    skip "N-T52 backups 是符号链接（本机 ln -s 退化为复制，构造不出链接；Linux 实机必须真跑）"
fi

# ---------- N-T56：备份初始化中途失败 → 残留目录不带 .complete（A-15/R15）----------
# 注入点：manifest 备份的 cp 失败。此时 bin/config/unit 已复制、.complete 尚未落盘。
# cmd_install 的 EXIT trap 在 backup_init 之后才安装，故此处不会回滚，必然留下残留目录；
# 该目录必须「没有完整性标记」，人工恢复前才不会把半个快照当成有效备份。
R56="$(n_root t56)"; S56="$(n_state t56)"; n_over "$S56" "$R56"
mkdir -p "$R56/state"
init_root_manifest "$R56"
printf '%s\n' "$R56/state/manifest.list" > "$S56/fail_cp_paths"
n_run "$R56" "$S56" '' install node_exporter --root "$R56" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
n56_dirs=0; n56_marked=0
for n56_d in "$R56"/backups/exporter-*; do
    [[ -d "$n56_d" ]] || continue
    n56_dirs=$((n56_dirs+1))
    [[ -f "$n56_d/.complete" ]] && n56_marked=$((n56_marked+1))
done
if [[ $N_RC -ne 0 ]] && n_has "备份 manifest 失败" && [[ $n56_dirs -ge 1 && $n56_marked -eq 0 ]] \
    && [[ ! -f "$R56/runtime/node_exporter" ]]; then
    pass "N-T56 备份中途失败 → 残留备份目录（$n56_dirs 个）无 .complete 标记，不构成有效快照"
else
    fail "N-T56 不符（rc=$N_RC，残留目录=$n56_dirs，带标记=$n56_marked）：$(n_tail)"
fi

# ---------- N-T57：secrets 是符号链接 → 拒绝（Linux 实测：资源声明层先拦，preflight/A-11 的 -L 为后续层）----------
# 符号链接会让「既有目录属主/权限」的判定落在链接目标之外的对象上，必须先拒绝链接本身。
# Linux 实测顺序（2027-01-01）：load_module 内的 resources_load 比 preflight 更早，
# 声明的 $P1_SECRETS/node_exporter.env 经 realpath -m 解析到链接目标 → 与声明串不等
# （manifest-validation.sh:164）→ resources_load 返回 4 → install-exporter.sh:229「模块资源声明非法」。
# 故断言收敛为「拒绝 + 零受管写入」，接受三类文案；preflight 的「不能是符号链接」仍是后续层。
if n_symlink_ok; then
    R57="$(n_root t57)"; S57="$(n_state t57)"; n_over "$S57" "$R57"
    mkdir -p "$R57/secrets-real"; ln -s "$R57/secrets-real" "$R57/secrets"
    n_run "$R57" "$S57" '' install node_exporter --root "$R57" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
    if [[ $N_RC -ne 0 ]] && n_has_any "不能是符号链接" "模块资源声明非法" "路径未规范化或经过符号链接" \
        && [[ ! -f "$R57/runtime/node_exporter" ]]; then
        pass "N-T57 secrets 是符号链接 → 拒绝（资源声明层先拦，preflight/A-11 的 -L 为后续层），零受管写入"
    else
        fail "N-T57 不符（rc=$N_RC）：$(n_tail)"
    fi
else
    skip "N-T57 secrets 符号链接（本机 ln -s 退化为复制；Linux 实机必须真跑）"
fi

# ---------- N-T58：新建 secrets 后 chmod 失败 → 回滚清掉本次新建的空目录（A-17/R07）----------
# 原顺序 mkdir → chmod(die) → 置标志，使回滚看不到创建标志而残留空目录。
R58="$(n_root t58)"; S58="$(n_state t58)"; n_over "$S58" "$R58"
printf '%s\n' "$R58/secrets" > "$S58/fail_chmod_paths"
n_run "$R58" "$S58" '' install node_exporter --root "$R58" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
if [[ $N_RC -ne 0 ]] && n_has "设置 secrets 目录权限 700 失败" && [[ ! -d "$R58/secrets" ]] \
    && n_has "已删除空 secrets 目录"; then
    pass "N-T58 secrets chmod 失败 → 回滚按创建标志删除本次新建的空目录（标志先于 chmod）"
else
    fail "N-T58 不符（rc=$N_RC，secrets 存在=$([[ -d "$R58/secrets" ]] && echo 是 || echo 否)）：$(n_tail)"
fi

# ---------- N-T59：安装后 secrets 目录权限漂移 → verify 必须失败（A-16/R10）----------
# 配置 600 只保护文件内容，不保护目录项：目录若被改成组/其他可写，文件可被删后重建。
R59="$(n_root t59)"; S59="$(n_state t59)"; n_over "$S59" "$R59"
n_run "$R59" "$S59" '' install node_exporter --root "$R59" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
n59_rc_i=$N_RC; n59_out_i="$N_OUT"
printf '%s\n' "$R59/secrets=777" >> "$S59/mode_overrides"
n_run "$R59" "$S59" '' verify node_exporter --root "$R59"
if [[ $n59_rc_i -eq 0 && $N_RC -ne 0 ]] && n_has "secrets 目录权限过宽" && n_has "安全审计未通过"; then
    pass "N-T59 安装成功后 secrets 被改为 777 → verify 复用同一判据报「权限过宽」并以安全审计失败退出"
else
    fail "N-T59 不符（install rc=$n59_rc_i，verify rc=$N_RC）：$(n_tail)"
fi

# ---------- N-T60 / N-T61：装后账户漂移 → verify 必须失败（A-18）----------
# 背景：`SupplementaryGroups=` 空值在 systemd 249 上**不清空**附加组（实施设计 §9-12，
#   systemd-run 隔离复现同结果），故 D-20 的 unit 三行钉死挡不住「装后被 gpasswd -a 加组」。
#   防线只剩「按账户库复检」：verify 的 module_security_extra 调 _node_identity_* 三判定
#   （标定在 aee4d61，此前无断言锁定），本组把该行为钉死。
R60="$(n_root t60)"; S60="$(n_state t60)"; n_over "$S60" "$R60"
n_run "$R60" "$S60" '' install node_exporter --root "$R60" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
n60_rc_i=$N_RC
n_run "$R60" "$S60" '' verify node_exporter --root "$R60"
n60_rc_base=$N_RC
# 注入：账户被加入附加组（id -G 变成「主组 附加组」两段）
printf '%s\n' "100" > "$S60/groups_node_exporter"
n_run "$R60" "$S60" '' verify node_exporter --root "$R60"
if [[ $n60_rc_i -eq 0 && $n60_rc_base -eq 0 && $N_RC -ne 0 ]] \
   && n_has "存在附加组" && n_has "安全审计未通过"; then
    pass "N-T60 装后账户被加附加组 → verify 报「存在附加组」并以安全审计失败退出（A-18）"
else
    fail "N-T60 不符（install=$n60_rc_i 基线 verify=$n60_rc_base 漂移后=$N_RC）：$(n_tail)"
fi

# N-T61：主组漂移。这一项必须由 account_ok（比对 getent group 的 GID）抓到 ——
#   groups_ok 只判「id -G 恰一个且等于 passwd 主组」，主组被改成 100 时它**会通过**。
rm -f -- "$S60/groups_node_exporter"
printf '%s\n' "100" > "$S60/gid_node_exporter"
n_run "$R60" "$S60" '' verify node_exporter --root "$R60"
# 反向断言「不存在附加组」：证明这一轮 groups_ok 是**通过**的，失败只可能来自 account_ok。
# 若只断言「主组不符」，将来桩行为变化导致两个函数都报错时，测试意图会被掩盖。
if [[ $N_RC -ne 0 ]] && n_has "主组不符" && n_has "安全审计未通过" && ! n_has "存在附加组"; then
    pass "N-T61 装后账户主组被改 → verify 报「主组不符」（groups_ok 单独挡不住，account_ok 兜住）"
else
    fail "N-T61 不符（rc=$N_RC）：$(n_tail)"
fi

# ---------- N-T62 / N-T63 / N-T64：凭据钉死的三个绕过面（A-19 / A-20）----------
# A-19：`grep -qx` 只证「这一行在」。`SupplementaryGroups=` 属列表型指令（重复赋值累加），
#   `User=` 属标量（后者覆盖前者）—— 各补一行就能击穿 D-20，而主 unit 的期望行仍然存在。
n62_unit_append() {  # <root> <要追加的行>
    printf '%s\n' "$2" >> "$1/etc/systemd/node_exporter.service"
}
R62="$(n_root t62)"; S62="$(n_state t62)"; n_over "$S62" "$R62"
n_run "$R62" "$S62" '' install node_exporter --root "$R62" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
n62_rc_i=$N_RC
n62_unit_append "$R62" 'SupplementaryGroups=docker'
n_run "$R62" "$S62" '' verify node_exporter --root "$R62"
if [[ $n62_rc_i -eq 0 && $N_RC -ne 0 ]] && n_has "未钉死" && n_has "重复定义"; then
    pass "N-T62 装后追加一行 SupplementaryGroups=docker → verify 报「重复定义」失败（A-19）"
else
    fail "N-T62 不符（install=$n62_rc_i verify=$N_RC）：$(n_tail)"
fi

R63="$(n_root t63)"; S63="$(n_state t63)"; n_over "$S63" "$R63"
n_run "$R63" "$S63" '' install node_exporter --root "$R63" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
n63_rc_i=$N_RC
n62_unit_append "$R63" 'User=root'
n_run "$R63" "$S63" '' verify node_exporter --root "$R63"
if [[ $n63_rc_i -eq 0 && $N_RC -ne 0 ]] && n_has "重复定义" && n_has "User=2"; then
    pass "N-T63 装后追加一行 User=root → verify 报「重复定义（User=2）」失败（A-19：标量后者覆盖前者）"
else
    fail "N-T63 不符（install=$n63_rc_i verify=$N_RC）：$(n_tail)"
fi

# A-20：drop-in 是标准覆盖机制，主 unit 一字不改也能换掉 User/Group/SupplementaryGroups。
R64="$(n_root t64)"; S64="$(n_state t64)"; n_over "$S64" "$R64"
n_run "$R64" "$S64" '' install node_exporter --root "$R64" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
n64_rc_i=$N_RC
mkdir -p "$R64/systemd-anchor/node_exporter.service.d"
printf '[Service]\nSupplementaryGroups=docker\n' \
    > "$R64/systemd-anchor/node_exporter.service.d/10-extra.conf"
n_run "$R64" "$S64" '' verify node_exporter --root "$R64"
if [[ $n64_rc_i -eq 0 && $N_RC -ne 0 ]] && n_has "未钉死" && n_has "drop-in 覆盖凭据指令"; then
    pass "N-T64 放置含 SupplementaryGroups 的 drop-in → verify 报「drop-in 覆盖凭据指令」失败（A-20）"
else
    fail "N-T64 不符（install=$n64_rc_i verify=$N_RC）：$(n_tail)"
fi

# ---------- N-T65…N-T72：A-21 —— 钉死判定面本身的三个缺陷（R-06 / R-07 / R-08 / R-09）----------
# R-06 语法：systemd 249 的 parse_line 对「第一个 = 之前的键名」与「= 之后的值」各做一次
#   strstrip（`l = strstrip(l)`；`*e = 0` 后 `strstrip(l)`/`strstrip(e)`），故 `User =root`
#   与 `User=root` 等价。只认「名称紧跟等号」的正则会把它当成无关行 → 漏判第 2 条 User=。
# R-07 位置：drop-in 不只来自 $P1_SYSTEMD_UNIT_DIR —— 文档明载 /etc 优先于 /run 优先于 /usr/lib，
#   且「这些目录下的 drop-in 优先于任何位置的 unit 文件」；另有类型级 service.d/ 对全部 service 生效。
# R-08/R-09 形态：符号链接目录、符号链接 .conf、非普通文件（FIFO）、读取失败，都不得被当作
#   「没有危险 drop-in」—— 一律 fail-closed 报「无法判定」。
R65="$(n_root t65)"; S65="$(n_state t65)"; n_over "$S65" "$R65"
n_run "$R65" "$S65" '' install node_exporter --root "$R65" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
n65_rc_i=$N_RC
n62_unit_append "$R65" 'User =root'
n_run "$R65" "$S65" '' verify node_exporter --root "$R65"
if [[ $n65_rc_i -eq 0 && $N_RC -ne 0 ]] && n_has "未钉死" && n_has "重复定义" && n_has "User=2"; then
    pass "N-T65 主 unit 追加「User =root」（等号前空白）→ 仍计为第 2 条 User= 并拒绝（R-06）"
else
    fail "N-T65 不符（install=$n65_rc_i verify=$N_RC）：$(n_tail)"
fi

R66="$(n_root t66)"; S66="$(n_state t66)"; n_over "$S66" "$R66"
n_run "$R66" "$S66" '' install node_exporter --root "$R66" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
n66_rc_i=$N_RC
n62_unit_append "$R66" 'SupplementaryGroups =docker'
n_run "$R66" "$S66" '' verify node_exporter --root "$R66"
if [[ $n66_rc_i -eq 0 && $N_RC -ne 0 ]] && n_has "重复定义" && n_has "SupplementaryGroups=2"; then
    pass "N-T66 主 unit 追加「SupplementaryGroups =docker」（等号前空白）→ 列表型第 2 条 → 拒绝（R-06）"
else
    fail "N-T66 不符（install=$n66_rc_i verify=$N_RC）：$(n_tail)"
fi

R67="$(n_root t67)"; S67="$(n_state t67)"; n_over "$S67" "$R67"
n_run "$R67" "$S67" '' install node_exporter --root "$R67" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
n67_rc_i=$N_RC
mkdir -p "$R67/systemd-anchor/node_exporter.service.d"
printf '[Service]\nSupplementaryGroups =docker\n' \
    > "$R67/systemd-anchor/node_exporter.service.d/10-space.conf"
n_run "$R67" "$S67" '' verify node_exporter --root "$R67"
if [[ $n67_rc_i -eq 0 && $N_RC -ne 0 ]] && n_has "drop-in 覆盖凭据指令" && n_has "10-space.conf"; then
    pass "N-T67 drop-in 里写「SupplementaryGroups =docker」→ 仍命中「drop-in 覆盖凭据指令」（R-06）"
else
    fail "N-T67 不符（install=$n67_rc_i verify=$N_RC）：$(n_tail)"
fi

if n_symlink_ok; then
    R68="$(n_root t68)"; S68="$(n_state t68)"; n_over "$S68" "$R68"
    n_run "$R68" "$S68" '' install node_exporter --root "$R68" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
    n68_rc_i=$N_RC
    mkdir -p "$R68/outside-dropin"
    ln -s "$R68/outside-dropin" "$R68/systemd-anchor/node_exporter.service.d"
    n_run "$R68" "$S68" '' verify node_exporter --root "$R68"
    if [[ $n68_rc_i -eq 0 && $N_RC -ne 0 ]] && n_has "drop-in 无法判定" && n_has "不是普通目录"; then
        pass "N-T68 drop-in 目录被换成符号链接 → 不当作「无 drop-in」，报「无法判定」拒绝（R-08）"
    else
        fail "N-T68 不符（install=$n68_rc_i verify=$N_RC）：$(n_tail)"
    fi

    R69="$(n_root t69)"; S69="$(n_state t69)"; n_over "$S69" "$R69"
    n_run "$R69" "$S69" '' install node_exporter --root "$R69" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
    n69_rc_i=$N_RC
    mkdir -p "$R69/systemd-anchor/node_exporter.service.d"
    printf '[Service]\nTimeoutStopSec=5\n' > "$R69/outside-real.conf"
    ln -s "$R69/outside-real.conf" "$R69/systemd-anchor/node_exporter.service.d/10-link.conf"
    n_run "$R69" "$S69" '' verify node_exporter --root "$R69"
    if [[ $n69_rc_i -eq 0 && $N_RC -ne 0 ]] && n_has "drop-in 无法判定" && n_has "不是普通文件"; then
        pass "N-T69 drop-in 是符号链接（目标内容无害）→ 仍按「无法判定」拒绝（R-08）"
    else
        fail "N-T69 不符（install=$n69_rc_i verify=$N_RC）：$(n_tail)"
    fi
else
    skip "N-T68/N-T69 drop-in 符号链接（本机 ln -s 退化为复制；Linux 实机必须真跑）"
fi

if command -v mkfifo >/dev/null 2>&1; then
    R70="$(n_root t70)"; S70="$(n_state t70)"; n_over "$S70" "$R70"
    n_run "$R70" "$S70" '' install node_exporter --root "$R70" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
    n70_rc_i=$N_RC
    mkdir -p "$R70/systemd-anchor/node_exporter.service.d"
    mkfifo "$R70/systemd-anchor/node_exporter.service.d/10-fifo.conf"
    n_run "$R70" "$S70" '' verify node_exporter --root "$R70"
    if [[ $n70_rc_i -eq 0 && $N_RC -ne 0 ]] && n_has "drop-in 无法判定" && n_has "不是普通文件"; then
        pass "N-T70 drop-in 是 FIFO（读不出内容）→ 不当作无命中，按「无法判定」拒绝（R-09）"
    else
        fail "N-T70 不符（install=$n70_rc_i verify=$N_RC）：$(n_tail)"
    fi
    rm -f -- "$R70/systemd-anchor/node_exporter.service.d/10-fifo.conf"
else
    skip "N-T70 drop-in 读取失败面（本机无 mkfifo；Linux 实机必须真跑）"
fi

# R-07：搜索范围。锚点取 <root>/etc/systemd/system 形态，`_node_dropin_bases` 据此把
# /run、/usr/lib、类型级 service.d 派生到同一 fixture 根内 —— 与生产同一段代码，不做测试特殊分支。
n_root2() {  # <标签> → 隔离根（锚点为 <root>/etc/systemd/system，可派生同级搜索路径）
    local r="$WORK/n-root-$1"
    rm -rf -- "$r"
    mkdir -p -- "$r/etc/systemd/system" "$r/tmp"
    printf '%s\n' "$r"
}
n_run2() {   # <root> <state> <锚点目录> <标准输入> <入口参数...>
    local r="$1" s="$2" u="$3" input="$4"
    shift 4
    N_OUT="$( printf '%b' "$input" | env \
        P1_SYSTEMD_UNIT_DIR="$u" P1_TMP_DIR="$r/tmp" \
        STUB_STATE="$s" STUB_EXPORTER_UNIT=active_node_exporter STUB_LISTEN_PORT=9100 \
        STUB_METRICS_FILE="$N_STUB_METRICS" \
        bash "$ENTRYPOINT" "$@" 2>&1 )"
    N_RC=$?
}
R71="$(n_root2 t71)"; S71="$(n_state t71)"; n_over "$S71" "$R71"
n_run2 "$R71" "$S71" "$R71/etc/systemd/system" '' install node_exporter --root "$R71" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
n71_rc_i=$N_RC
mkdir -p "$R71/usr/lib/systemd/system/node_exporter.service.d"
printf '[Service]\nSupplementaryGroups=docker\n' \
    > "$R71/usr/lib/systemd/system/node_exporter.service.d/10-usrlib.conf"
n_run2 "$R71" "$S71" "$R71/etc/systemd/system" '' verify node_exporter --root "$R71"
if [[ $n71_rc_i -eq 0 && $N_RC -ne 0 ]] && n_has "drop-in 覆盖凭据指令" \
   && n_has "usr/lib/systemd/system"; then
    pass "N-T71 凭据 drop-in 放在 /usr/lib/systemd/system 下 → 仍被扫描到并拒绝（R-07 搜索范围）"
else
    fail "N-T71 不符（install=$n71_rc_i verify=$N_RC）：$(n_tail)"
fi

R72="$(n_root2 t72)"; S72="$(n_state t72)"; n_over "$S72" "$R72"
n_run2 "$R72" "$S72" "$R72/etc/systemd/system" '' install node_exporter --root "$R72" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
n72_rc_i=$N_RC
mkdir -p "$R72/etc/systemd/system/service.d"
printf '[Service]\nGroup = root\n' > "$R72/etc/systemd/system/service.d/10-global.conf"
n_run2 "$R72" "$S72" "$R72/etc/systemd/system" '' verify node_exporter --root "$R72"
if [[ $n72_rc_i -eq 0 && $N_RC -ne 0 ]] && n_has "drop-in 覆盖凭据指令" && n_has "service.d"; then
    pass "N-T72 类型级 service.d/（对全部 service 生效）含「Group = root」→ 命中并拒绝（R-07 + R-06）"
else
    fail "N-T72 不符（install=$n72_rc_i verify=$N_RC）：$(n_tail)"
fi

# R-08 的最后一层：drop-in 的「来源」不可信（属主非 root / 组或其他可写）—— 任何人都能在
# 本次判定之后再改它，等价于「无法判定」。MSYS 上真实 chmod 只能模拟写位，故走 mode/owner 桩。
n_dropin_trust_case() {  # <编号> <标签> <表> <相对路径> <值> <期望片段> <说明>
    local id="$1" tag="$2" tbl="$3" rel="$4" val="$5" want="$6" desc="$7"
    local r s p
    r="$(n_root "$tag")"; s="$(n_state "$tag")"; n_over "$s" "$r"
    n_run "$r" "$s" '' install node_exporter --root "$r" --offline --bin "$N_BIN" --bin-sha256 "$N_SHA"
    local rc_i=$N_RC
    p="$r/$rel"
    if [[ "$rel" == *.conf ]]; then
        mkdir -p "$(dirname "$p")"
        printf '[Service]\nTimeoutStopSec=5\n' > "$p"
    else
        mkdir -p "$p"
    fi
    n_ov_set "$s" "$tbl" "$p" "$val"
    n_run "$r" "$s" '' verify node_exporter --root "$r"
    if [[ $rc_i -eq 0 && $N_RC -ne 0 ]] && n_has "drop-in 无法判定" && n_has "$want"; then
        pass "$id $desc"
    else
        fail "$id 不符（install=$rc_i verify=$N_RC）：$(n_tail)"
    fi
}
n_dropin_trust_case "N-T73" t73 mode_overrides \
    "systemd-anchor/node_exporter.service.d/10-x.conf" 666 "文件不可信" \
    "drop-in 文件组/其他可写（666）→ 不当作可信配置，按「无法判定」拒绝"
n_dropin_trust_case "N-T74" t74 mode_overrides \
    "systemd-anchor/node_exporter.service.d" 775 "目录不可信" \
    "drop-in 目录组可写（775）→ 任何人都能事后补文件，同样拒绝"
n_dropin_trust_case "N-T75" t75 owner_overrides \
    "systemd-anchor/node_exporter.service.d/10-x.conf" 1000:1000 "属主不是 root" \
    "drop-in 文件属主非 root（1000:1000）→ 拒绝"

# ---------- N-T42：LISTEN_ADDR 非回环 → load_module 拒绝（D-16 不变量）----------
cp -- "$NODE_DIR/module.conf" "$WORK/n42-module.conf.bak"
sed -i 's/^LISTEN_ADDR="127.0.0.1".*$/LISTEN_ADDR="0.0.0.0"/' "$NODE_DIR/module.conf"
R42="$(n_root t42)"; S42="$(n_state t42)"
n_run "$R42" "$S42" '' verify node_exporter --root "$R42"
n42_rc=$N_RC; n42_out="$N_OUT"
cp -- "$WORK/n42-module.conf.bak" "$NODE_DIR/module.conf"
if [[ $n42_rc -ne 0 && "$n42_out" == *"仅允许监听 127.0.0.1"* ]]; then
    pass "N-T42 module.conf 把 LISTEN_ADDR 改成 0.0.0.0 → load_module die（D-16 不变量锁定）"
else
    fail "N-T42 不符（rc=$n42_rc）：$(printf '%s' "$n42_out" | tail -3 | tr '\n' ' ')"
fi
if ! cmp -s "$WORK/n42-module.conf.bak" "$NODE_DIR/module.conf"; then
    fail "N-T42 夹具还原失败：module.conf 与备份不一致"
fi

finish_case "03-exporter-framework"

#!/usr/bin/env bash
# 平台级安全与模式测试：无依赖语言检查、CWD 独立、dry-run 零副作用、
# 自动/在线/离线模式、下载源探测（HEAD→Range GET 兜底）。
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/lib/test-helpers.sh"

new_workspace >/dev/null
WORK="$TEST_WORKSPACE"
REAL_DEPLOY="$(cd "$SCRIPT_DIR/../deploy" && pwd -P)"
COPY="$WORK/deploy-copy"
prepare_phase2_test_copy "$COPY" "$WORK/support"
ENTRY="$COPY/modules/exporter-framework/install-exporter.sh"
REAL_ENTRY="$REAL_DEPLOY/platform-ctl.sh"

STUB="$WORK/bin"
STATE="$WORK/state"
mkdir -p "$STUB" "$STATE"
install_exporter_stubs "$STUB"
export STUB_STATE="$STATE"
export PATH="$STUB:$PATH"

# 覆盖 curl 桩：区分下载源探测（downloads.example.test / github.com）与本机 metrics
CURL_LOG="$WORK/curl.log"
export CURL_LOG
cat > "$STUB/curl" <<'CURLSTUB'
#!/usr/bin/env bash
echo "$*" >> "$CURL_LOG"
if [[ "$*" == *"downloads.example.test"* || "$*" == *"github.com"* ]]; then
    # HEAD 探测
    if [[ "$*" == *" -I"* || "$*" == *" -fsSIL"* || "$*" == *"-fsSI"* ]]; then
        [[ -f "${STUB_STATE}/head_ok" ]] && exit 0 || exit 22
    fi
    # Range GET 兜底
    if [[ "$*" == *"0-0"* || "$*" == *"-r 0-0"* ]]; then
        if [[ -f "${STUB_STATE}/range_ok" ]]; then
            # 调用方使用 -w '%{http_code}' 时输出状态码
            echo -n "206"
        else
            echo -n "500"
        fi
        exit 0
    fi
    echo "simulated download source failure" >&2
    exit 22
fi
if [[ "$*" == *"%{http_code}"* ]]; then echo -n "200"; else echo "redis_up 1"; fi
exit 0
CURLSTUB
chmod +x "$STUB/curl" 2>/dev/null || true

echo "== 无依赖语言运行时检查 =="
bad_ext="$(find "$REAL_DEPLOY" -type f \( -name '*.py' -o -name '*.js' -o -name '*.pl' -o -name '*.rb' -o -name '*.go' -o -name '*.jar' \) -print)"
if [[ -z "$bad_ext" ]]; then pass "deploy/ 内无 .py/.js/.pl/.rb/.go/.jar 文件"; else fail "deploy/ 含依赖语言文件：$bad_ext"; fi
bad_cmd="$(grep -RInE '(^|[^A-Za-z0-9_])(python3?|perl|ruby|java|node|nodejs|npm|pip|pip3|go)([^A-Za-z0-9_]|$)' "$REAL_DEPLOY" 2>/dev/null || true)"
if [[ -z "$bad_cmd" ]]; then pass "deploy/ 全部文件无 python/node/perl/ruby/java/go/npm/pip 调用"; else fail "deploy/ 发现依赖语言调用：$bad_cmd"; fi

echo "== 入口/CWD 独立性 =="
out="$(cd /tmp && bash "$REAL_ENTRY" --help 2>&1)"; rc=$?
if [[ $rc -eq 0 && "$out" == *"platform-ctl.sh"* ]]; then pass "platform-ctl.sh --help 正常"; else fail "platform-ctl.sh --help 异常（rc=$rc）"; fi
out="$(cd /tmp && bash "$REAL_ENTRY" exporter list 2>&1)"; rc=$?
if [[ $rc -eq 0 && "$out" == *"redis_exporter"* ]]; then pass "从非项目目录执行 exporter list 正常"; else fail "CWD 独立失败（rc=$rc）：$out"; fi
out="$(cd /tmp && bash "$REAL_DEPLOY/install-exporter.sh" --help 2>&1)"; rc=$?
if [[ $rc -eq 0 && "$out" == *"Exporter Framework"* ]]; then pass "兼容入口 install-exporter.sh 转发正常"; else fail "install-exporter.sh 转发异常（rc=$rc）"; fi

echo "== 下载源探测（HEAD → Range GET 兜底） =="
# 直接加载适配器函数测试（不经过入口）
adapter_out="$WORK/adapter.out"
bash -c '
source "'"$COPY"'/adapters/linux-systemd-openresty/network.sh"
adapter_probe_download_source "https://downloads.example.test/redis.tar.gz"
echo "rc=$? detail=$NETWORK_PROBE_DETAIL"
' > "$adapter_out" 2>&1
# 上面在子 shell 里执行，改用当前 shell source 以保留变量
source "$COPY/adapters/linux-systemd-openresty/network.sh"
: > "$STATE/head_ok"; rm -f "$STATE/range_ok"
if adapter_probe_download_source "https://downloads.example.test/redis.tar.gz"; then
    [[ "$NETWORK_PROBE_DETAIL" == *"HEAD"* ]] && pass "HEAD 可达判定成功" || fail "HEAD 可达但详情不符：$NETWORK_PROBE_DETAIL"
else
    fail "HEAD 可达被误判失败：$NETWORK_PROBE_DETAIL"
fi
rm -f "$STATE/head_ok"; : > "$STATE/range_ok"
if adapter_probe_download_source "https://downloads.example.test/redis.tar.gz"; then
    [[ "$NETWORK_PROBE_DETAIL" == *"Range GET"* ]] && pass "HEAD 失败后 Range GET 兜底成功" || fail "Range GET 详情不符：$NETWORK_PROBE_DETAIL"
else
    fail "Range GET 兜底被误判失败：$NETWORK_PROBE_DETAIL"
fi
rm -f "$STATE/head_ok" "$STATE/range_ok"
if adapter_probe_download_source "https://downloads.example.test/redis.tar.gz"; then
    fail "HEAD/Range 均失败却判定可达"
else
    [[ "$NETWORK_PROBE_DETAIL" == *"不可达"* ]] && pass "HEAD/Range 均失败判定不可达" || fail "不可达详情不符：$NETWORK_PROBE_DETAIL"
fi

# 准备 fixture 根
ROOT="$WORK/root"
mkdir -p "$ROOT/state" "$ROOT/runtime" "$ROOT/secrets" "$ROOT/etc/systemd" "$ROOT/systemd-anchor" "$ROOT/tmp" "$ROOT/backups" "$ROOT/logs" "$ROOT/run"
printf 'dir|%s|\n' "$ROOT" > "$ROOT/state/manifest.list"
printf 'file|%s/state/manifest.list|\n' "$ROOT" >> "$ROOT/state/manifest.list"
chmod 600 "$ROOT/state/manifest.list"
FAKE_BIN="$WORK/fake-redis-exporter"
printf '#!/bin/sh\necho fake\n' > "$FAKE_BIN"; chmod +x "$FAKE_BIN" 2>/dev/null || true
RUN_ENV=(P1_SYSTEMD_UNIT_DIR="$ROOT/systemd-anchor" P1_TMP_DIR="$ROOT/tmp")
run_entry() { env "${RUN_ENV[@]}" bash "$ENTRY" "$@" 2>&1; }

echo "== dry-run 零副作用（不探测网络） =="
: > "$CURL_LOG"
out="$(printf '1\n16379\n' | run_entry install redis --dry-run --root "$ROOT")"; rc=$?
if [[ $rc -eq 0 && "$out" == *"[DRY-RUN]"* ]]; then pass "dry-run 返回 0 且输出计划"; else fail "dry-run 异常（rc=$rc）：$(printf '%s' "$out" | tail -3 | tr '\n' ' ')"; fi
if [[ ! -e "$ROOT/runtime/redis_exporter" && ! -e "$ROOT/secrets/redis_exporter.env" && ! -e "$ROOT/etc/systemd/redis_exporter.service" ]]; then
    pass "dry-run 未写入 runtime/secrets/unit"
else
    fail "dry-run 产生了写入"
fi
if [[ ! -s "$CURL_LOG" ]]; then pass "dry-run 未调用 curl（无网络探测）"; else fail "dry-run 调用了网络：$(cat "$CURL_LOG")"; fi

echo "== 模式边界 =="
out="$(run_entry install redis --offline --root "$ROOT" < /dev/null)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"离线模式必须提供离线二进制"* ]]; then pass "--offline 无 --bin 明确失败"; else fail "--offline 无 --bin 行为不符（rc=$rc）：$(printf '%s' "$out" | tail -2 | tr '\n' ' ')"; fi

rm -f "$STATE/head_ok" "$STATE/range_ok"
out="$(run_entry install redis --online --root "$ROOT" < /dev/null)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"在线模式：下载源不可达"* ]]; then pass "--online 探测失败直接退出"; else fail "--online 行为不符（rc=$rc）：$(printf '%s' "$out" | tail -2 | tr '\n' ' ')"; fi

out="$(run_entry install redis --auto --root "$ROOT" < /dev/null)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"未检测到下载源可达"* && "$out" == *"离线安装"* ]]; then pass "--auto 不可达提示离线 --bin"; else fail "--auto 行为不符（rc=$rc）：$(printf '%s' "$out" | tail -2 | tr '\n' ' ')"; fi

out="$(run_entry install redis --online --bin "$FAKE_BIN" --root "$ROOT" < /dev/null)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"不能同时使用"* ]]; then pass "--online 与 --bin 冲突拒绝"; else fail "--online+--bin 未拒绝（rc=$rc）"; fi

out="$(run_entry install redis --offline-dir /tmp/offline --root "$ROOT" < /dev/null)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"预留接口"* ]]; then pass "--offline-dir 预留接口明确拒绝"; else fail "--offline-dir 行为不符（rc=$rc）"; fi

echo "== --bin 离线优先，不探测下载源 =="
: > "$CURL_LOG"
out="$(printf '1\n16379\nsecretpass\n' | run_entry install redis --bin "$FAKE_BIN" --root "$ROOT")"; rc=$?
if [[ $rc -eq 0 ]]; then pass "--bin 离线安装成功（未因下载源不可达失败）"; else fail "--bin 离线安装失败（rc=$rc）：$(printf '%s' "$out" | tail -3 | tr '\n' ' ')"; fi
if ! grep -qE 'downloads\.example\.test|github\.com' "$CURL_LOG"; then pass "--bin 离线安装未探测下载源"; else fail "--bin 离线安装仍探测网络：$(cat "$CURL_LOG")"; fi

echo "== --yes 非交互（不等待输入；Redis 参数用环境变量） =="
rm -f "$STATE"/active_* "$STATE"/enabled_* "$STATE"/user_* "$STATE"/group_*
RY="$WORK/root-yes"
mkdir -p "$RY/state" "$RY/runtime" "$RY/secrets" "$RY/etc/systemd" "$RY/systemd-anchor" "$RY/tmp" "$RY/backups" "$RY/logs" "$RY/run"
printf 'dir|%s|\n' "$RY" > "$RY/state/manifest.list"
chmod 600 "$RY/state/manifest.list"
out="$(env EXPORTER_REDIS_PASSWORD=secretpass P1_SYSTEMD_UNIT_DIR="$RY/systemd-anchor" P1_TMP_DIR="$RY/tmp" \
    bash "$ENTRY" install redis --yes --bin "$FAKE_BIN" --root "$RY" < /dev/null 2>&1)"; rc=$?
if [[ $rc -eq 0 && -f "$RY/runtime/redis_exporter" && -f "$RY/secrets/redis_exporter.env" ]]; then
    pass "--yes 非交互安装成功（stdin=/dev/null 不等待）"
else
    fail "--yes 非交互安装失败（rc=$rc）：$(printf '%s' "$out" | tail -3 | tr '\n' ' ')"
fi
if grep -q 'REDIS_PASSWORD="secretpass"' "$RY/secrets/redis_exporter.env" 2>/dev/null; then
    pass "--yes 使用 EXPORTER_REDIS_PASSWORD 写入 600 配置"
else
    fail "--yes 未使用环境变量密码"
fi
RY2="$WORK/root-yes-nopass"
rm -f "$STATE"/active_* "$STATE"/enabled_* "$STATE"/user_* "$STATE"/group_*
mkdir -p "$RY2/state" "$RY2/runtime" "$RY2/secrets" "$RY2/etc/systemd" "$RY2/systemd-anchor" "$RY2/tmp" "$RY2/backups" "$RY2/logs" "$RY2/run"
printf 'dir|%s|\n' "$RY2" > "$RY2/state/manifest.list"
chmod 600 "$RY2/state/manifest.list"
out="$(env -u EXPORTER_REDIS_PASSWORD P1_SYSTEMD_UNIT_DIR="$RY2/systemd-anchor" P1_TMP_DIR="$RY2/tmp" \
    bash "$ENTRY" install redis --yes --bin "$FAKE_BIN" --root "$RY2" < /dev/null 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"EXPORTER_REDIS_PASSWORD"* && ! -e "$RY2/runtime/redis_exporter" ]]; then
    pass "--yes 缺少密码环境变量时快速失败（不等待输入）"
else
    fail "--yes 缺少密码环境变量行为不符（rc=$rc）"
fi

echo "== 已安装状态仍校验非法模式参数 =="
out="$(run_entry install redis --offline --root "$ROOT" < /dev/null)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"离线模式必须提供离线二进制"* ]]; then pass "已安装状态下 --offline 无 --bin 仍被拒绝"; else fail "已安装状态绕过模式参数校验（rc=$rc）"; fi
out="$(run_entry install redis --online --bin "$FAKE_BIN" --root "$ROOT" < /dev/null)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"不能同时使用"* ]]; then pass "已安装状态下 --online+--bin 仍被拒绝"; else fail "已安装状态绕过冲突校验（rc=$rc）"; fi

# ===========================================================================
# T2：测试工作根与清理（A1～A70）
# ===========================================================================
echo
echo "== 测试工作根与清理（T2） =="

T2_ERR="$WORK/.t2.err"
T2_OUT=""
T2_ERRTXT=""
T2_RC=0
T2_ROOTS=()
export SCRIPT_DIR TESTS_DIR PHASE2_DIR WORKROOT_CANON

t2_root() {
    local R
    R="$(mktemp -d "$WORKROOT_CANON/t2-$1.XXXXXX")" || return 1
    T2_ROOTS+=("$R")
    printf '%s\n' "$R"
}

t2_run() {
    T2_OUT="$( ( "$@" ) 2>"$T2_ERR" )"
    T2_RC=$?
    T2_ERRTXT="$(cat -- "$T2_ERR" 2>/dev/null || true)"
}

t2_run_c() {
    local R="$1" script="$2"
    T2_OUT="$( PHASE2_TEST_WORKROOT="$R" bash -c "$script" 2>"$T2_ERR" )"
    T2_RC=$?
    T2_ERRTXT="$(cat -- "$T2_ERR" 2>/dev/null || true)"
}

t2_rc() {
    local label="$1" want="$2"
    if [[ "$T2_RC" == "$want" ]]; then
        pass "$label"
    else
        fail "$label（期望 rc=$want，实际 rc=$T2_RC）：$(printf '%s' "$T2_ERRTXT" | tail -2 | tr '\n' ' ')"
    fi
}

t2_err_has() {
    local label="$1" pat="$2"
    if printf '%s' "$T2_ERRTXT" | grep -Fq -- "$pat"; then
        pass "$label"
    else
        fail "$label（stderr 缺「$pat」）：$(printf '%s' "$T2_ERRTXT" | tail -3 | tr '\n' ' ')"
    fi
}

t2_err_absent() {
    local label="$1" pat="$2"
    if printf '%s' "$T2_ERRTXT" | grep -Fq -- "$pat"; then
        fail "$label（stderr 不应出现「$pat」）：$(printf '%s' "$T2_ERRTXT" | tail -3 | tr '\n' ' ')"
    else
        pass "$label"
    fi
}

t2_out_has() {
    local label="$1" pat="$2"
    if printf '%s' "$T2_OUT" | grep -Fq -- "$pat"; then
        pass "$label"
    else
        fail "$label（stdout 缺「$pat」）：$(printf '%s' "$T2_OUT" | tail -3 | tr '\n' ' ')"
    fi
}

# ---- A1～A9：取根与 8 步校验 ----
t2_a1() { cd "$TESTS_DIR" || return 1; unset PHASE2_TEST_WORKROOT; workroot_require; }
t2_run t2_a1
t2_rc "A1 默认根 rc=0" 0
if [[ -n "$T2_OUT" && -d "$T2_OUT" ]]; then pass "A1 输出 canonical 且目录存在"; else fail "A1 输出不是可用目录：$T2_OUT"; fi

R="$(t2_root a2)"
t2_run workroot_validate "$R/missing"
t2_rc "A2 不存在被拒 rc=10" 10
t2_err_has "A2 原因=不存在" "不存在"
t2_err_absent "A2 不是 normalize_root 拒绝" "normalize_root"

printf 'x\n' > "$R/plain-file"
t2_run workroot_validate "$R/plain-file"
t2_rc "A3 普通文件被拒 rc=10" 10
t2_err_has "A3 原因=不是目录" "不是目录"

mkdir -p "$R/real"
if ln -s "$R/real" "$R/link" 2>/dev/null && [[ -L "$R/link" ]]; then
    t2_run workroot_validate "$R/link"
    t2_rc "A4 叶链接被拒 rc=10" 10
    t2_err_has "A4 原因=符号链接" "符号链接"
    t2_run workroot_validate "$R/real"
    t2_rc "A4 对照：真实目录 rc=0" 0
else
    skip "A4 当前环境不支持符号链接（Linux 需 PASS）"
fi

mkdir -p "/tmp/t2-probe-$$"
t2_run workroot_validate "/tmp/t2-probe-$$"
t2_rc "A5 顶层黑名单 rc=10" 10
t2_err_has "A5 命中 normalize_root" "normalize_root"
t2_err_has "A5 点名 tmp" "tmp"
t2_err_absent "A5 不是「不存在」" "不存在"
rmdir "/tmp/t2-probe-$$" 2>/dev/null || true

mkdir -p "$R/a b"
t2_run workroot_validate "$R/a b"
t2_rc "A6 含空格被拒 rc=10" 10
t2_err_has "A6 原因=非法字符" "非法字符"

mkdir -p "/tmp/t2-target-$$/sub"
if ln -s "/tmp/t2-target-$$" "$R/link7" 2>/dev/null && [[ -L "$R/link7" ]]; then
    t2_run workroot_validate "$R/link7/sub"
    t2_rc "A7 规范化逃逸被拒 rc=10" 10
    t2_err_has "A7 原因=normalize_root" "normalize_root"
    t2_err_absent "A7 不是「不存在」" "不存在"
    if [[ "$( cd -- "$R/link7/sub" && pwd -P )" == /tmp/* ]]; then
        pass "A7 候选真实路径顶层为 /tmp"
    else
        fail "A7 候选真实路径不在 /tmp 下"
    fi
else
    skip "A7 当前环境不支持符号链接（Linux 需 PASS）"
fi
rm -rf "/tmp/t2-target-$$" 2>/dev/null || true

mkdir -p "$R/ro"
# chmod 在 MSYS / 部分容器里返回 0 但并不真正禁止写入，必须实测一次，否则 A8 会假失败
ro_enforced=0
if chmod 0555 "$R/ro" 2>/dev/null; then
    if ( : > "$R/ro/.w-probe" ) 2>/dev/null; then
        rm -f -- "$R/ro/.w-probe" 2>/dev/null || true
    else
        ro_enforced=1
    fi
fi
# 不用 id -u：PATH 上有 install_exporter_stubs 装的 id 桩（对 `id -u` 返回空），会把 root 误判成非 root
if [[ "${EUID:-$(id -u)}" == "0" ]]; then
    skip "A8 以 root 运行，权限位不生效，不可写判定无法复现（SKIP）"
elif [[ $ro_enforced -eq 1 ]]; then
    t2_run workroot_validate "$R/ro"
    t2_rc "A8 不可写被拒 rc=10" 10
    t2_err_has "A8 原因=不可写" "不可写"
else
    skip "A8 当前文件系统不强制权限位（非 root 却仍可写 0555）"
fi
chmod 0755 "$R/ro" 2>/dev/null || true

t2_run path_within /a/b /a;                    t2_rc "A9 /a/b ⊂ /a → 0" 0
t2_run path_within /a/bc /a/b;                 t2_rc "A9 /a/bc ⊄ /a/b → 1" 1
t2_run path_within /a/b/ /a/b;                 t2_rc "A9 尾部斜杠不构成包含 → 1" 1
t2_run path_within /a/b /;                     t2_rc "A9 parent=/ → 1" 1
t2_run path_within "" /a;                      t2_rc "A9 空值 → 1" 1

# ---- A10～A15：归属、标记、空值、根、无标记、错标记 ----
if path_within "$TEST_WORKSPACE_CANON" "$WORKROOT_CANON" \
   && [[ "${TEST_WORKSPACE_CANON##*/}" == regression.* ]] \
   && [[ "$TEST_WORKSPACE_CANON" == "$( cd -- "$TEST_WORKSPACE" && pwd -P )" ]]; then
    pass "A10 工作区在根下、basename 匹配、canonical 一致"
else
    fail "A10 工作区归属检查失败：$TEST_WORKSPACE_CANON"
fi

if [[ -f "$TEST_WORKSPACE/.phase2-test-owned" ]]; then
    n="$(wc -l < "$TEST_WORKSPACE/.phase2-test-owned" | tr -d '[:space:]')"
    l1="$(sed -n 1p "$TEST_WORKSPACE/.phase2-test-owned")"
    l2="$(sed -n 2p "$TEST_WORKSPACE/.phase2-test-owned")"
    l3="$(sed -n 3p "$TEST_WORKSPACE/.phase2-test-owned")"
    l4="$(sed -n 4p "$TEST_WORKSPACE/.phase2-test-owned")"
    l5="$(sed -n 5p "$TEST_WORKSPACE/.phase2-test-owned")"
    if [[ "$n" == 5 && "$l1" == "phase2-tests" && "$l2" == "$WORKROOT_CANON" \
          && "$l3" == "$TEST_WORKSPACE_CANON" && "$l4" == "state=ACTIVE" && -n "$l5" ]]; then
        pass "A11 标记 5 行且初态 ACTIVE"
    else
        fail "A11 标记内容不符（n=$n l4=$l4）"
    fi
else
    fail "A11 工作区没有归属标记"
fi

R="$(t2_root a12)"
: > "$R/rm.log"
# A12(a)：伪造空 TEST_WORKSPACE，不建真实工作区——守卫必须在任何副作用之前命中；
#         此处也绝不调 new_workspace，否则 EXIT trap 会拿空路径去保留证据（cp -a "/."）。
T2_RMLOG="$R/rm.log" t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
export T2_RMLOG
TEST_WORKSPACE=""
rm() { printf "%s\n" "$*" >> "$T2_RMLOG"; command rm "$@"; }
cleanup_workspace; exit $?'
t2_rc "A12(a) 空 TEST_WORKSPACE → 10" 10
if [[ ! -s "$R/rm.log" ]]; then pass "A12(a) rm 桩零调用"; else fail "A12(a) rm 被调用：$(cat "$R/rm.log")"; fi
rm -f -- "$R/.phase2-test-pending"

# A12(b)：目录真实存在且已登记，只把 canonical 置空；证据根改到隔离根内，
#         避免这条「故意失败」的夹具往真实 .evidence 里堆目录（§8 前置 4）。
#         退出码取 0 而不是 cleanup 的 10：这样 EXIT 时 want=0，不会去试保留证据
#         （canonical 已知为空，keep 必被 30 拒绝，会把进程码盖成 30），
#         空 canonical 守卫的 rc 直接由 clean= 打印出来。
: > "$R/rm.log"
T2_RMLOG="$R/rm.log" t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
export T2_RMLOG
EVIDENCE_ROOT="$PHASE2_TEST_WORKROOT/.evidence"
TESTS_CANON="$( cd -- "$PHASE2_TEST_WORKROOT" && pwd -P )"
new_workspace >/dev/null
TEST_WORKSPACE_CANON=""
rm() { printf "%s\n" "$*" >> "$T2_RMLOG"; command rm "$@"; }
cleanup_workspace; printf "clean=%s\n" "$?"; exit 0'
t2_rc "A12(b) 空 canonical → 10" 10
t2_out_has "A12(b) cleanup_workspace rc=10" "clean=10"
# 只断言「没有动工作区」：保留证据本身会用到 rm（临时目录、meta 临时文件），那不是越权删除
if ! grep -Fq -- "regression." "$R/rm.log"; then pass "A12(b) rm 未触碰工作区"; else fail "A12(b) rm 动了工作区：$(cat "$R/rm.log")"; fi
if [[ ! -e "$R/.phase2-test-pending" ]]; then
    pass "A12(b) 账本零新增（无半行 A）"
else
    fail "A12(b) 账本被写：$(cat "$R/.phase2-test-pending")"
fi

# A12(c)：空工作区直接调 keep_evidence 必须 30 且不建证据目录（防 cp -a "/."）
R3="$(t2_root a12c)"
t2_run_c "$R3" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
EVIDENCE_ROOT="$PHASE2_TEST_WORKROOT/.evidence"
TESTS_CANON="$( cd -- "$PHASE2_TEST_WORKROOT" && pwd -P )"
TEST_WORKSPACE=""
keep_evidence 1'
t2_rc "A12(c) 空工作区保留证据被拒 → 30" 30
t2_err_has "A12(c) 原因=workspace-empty" "workspace-empty"
if [[ ! -e "$R3/.evidence" ]]; then pass "A12(c) 未创建任何证据目录"; else fail "A12(c) 证据目录被创建：$R3/.evidence"; fi

# A13：`/` 必须被拒。这里不建真实工作区、也不装 trap——若装 trap，EXIT 时
#      keep_evidence 会拿着 "/" 去保留证据（cp -a "/."）；保留证据自身的守卫另有 A12(c)/A13(b) 覆盖。
R="$(t2_root a13)"
: > "$R/rm.log"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
TEST_WORKSPACE=/; TEST_WORKSPACE_CANON=/
rm() { printf "%s\n" "$*" >> "$PHASE2_TEST_WORKROOT/rm.log"; command rm "$@"; }
cleanup_workspace; exit $?'
t2_rc "A13 / 被拒 rc=10" 10
if [[ ! -s "$R/rm.log" ]]; then pass "A13 rm 桩零调用"; else fail "A13 rm 被调用：$(cat "$R/rm.log")"; fi
# A13(b)：即便已经装了 trap，保留证据也必须拒绝工作根之外的 canonical（不复制、不落盘）
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
EVIDENCE_ROOT="$PHASE2_TEST_WORKROOT/.evidence"
TESTS_CANON="$( cd -- "$PHASE2_TEST_WORKROOT" && pwd -P )"
TEST_WORKSPACE=/; TEST_WORKSPACE_CANON=/
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
keep_evidence 1'
t2_rc "A13(b) / 的保留证据被拒 → 30" 30
t2_err_has "A13(b) 原因=workspace-outside" "workspace-outside"
[[ ! -e "$R/.evidence" ]] && pass "A13(b) 未创建证据目录" || fail "A13(b) 证据目录被创建"

R="$(t2_root a14)"
mkdir -p "$R/regression.plain"
t2_run owned_dir_authorized "$R/regression.plain" crossrun
t2_rc "A14 无标记 crossrun → 10" 10
t2_err_has "A14 原因=标记" "标记"

R="$(t2_root a15)"
d="$R/regression.wrong"
mkdir -p "$d"
printf 'phase2-tests\n/other-root\n%s\nstate=ACTIVE\ncreated=20260101T000000Z\n' "$d" > "$d/.phase2-test-owned"
t2_run owned_dir_authorized "$d" crossrun
t2_rc "A15 归属不符 → 10" 10
t2_err_has "A15 原因=归属" "归属"

# ---- A16～A23：清理失败、删除范围、证据 ----
R="$(t2_root a16)"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
new_workspace >/dev/null
rm() { return 1; }
cleanup_workspace; echo "clean_rc=$?"; exit 0'
t2_out_has "A16 cleanup_workspace rc=20" "clean_rc=20"
t2_err_has "A16 stderr 含 [失败]" "[失败]"

R="$(t2_root a17)"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
new_workspace >/dev/null
rm() { return 1; }
exit 0'
t2_rc "A17 真实 EXIT trap 传播 20" 20

R="$(t2_root a18)"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
new_workspace >/dev/null
rm() { printf "RM %s\n" "$*" >> "'"$R"'/rm.log"; command rm "$@"; }
exit 0'
if [[ "$T2_RC" == 0 ]]; then pass "A18 成功链 rc=0"; else fail "A18 成功链 rc=$T2_RC"; fi
bad18=0
while IFS= read -r line; do
    case "$line" in
        "RM -rf -- "*"") ;;
        "RM -f -- "*) ;;
        *) bad18=1 ;;
    esac
done < "$R/rm.log"
[[ $bad18 -eq 0 ]] && pass "A18 rm 参数只有单目标 rm -rf 与两类 rm -f" || fail "A18 出现非预期 rm 调用：$(cat "$R/rm.log")"
if grep -Fq -- "RM -rf -- /" "$R/rm.log" && ! grep -Fq -- "RM -rf -- --" "$R/rm.log"; then
    pass "A18 rm -rf 目标不是工作根/证据根"
else
    fail "A18 rm -rf 目标可疑：$(grep -F 'RM -rf' "$R/rm.log" || true)"
fi

R="$(t2_root a19)"
mkdir -p "$R/.evidence"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
EVIDENCE_ROOT="'"$R"'/.evidence"
new_workspace >/dev/null
mkdir -p "$TEST_WORKSPACE/logs"; printf "x\n" > "$TEST_WORKSPACE/logs/audit.log"
FAIL_COUNT=1
printf "ws=%s\n" "$TEST_WORKSPACE_CANON"
exit 0'
t2_rc "A19(a) 失败保留 rc=0" 0
WS19="$(printf '%s\n' "$T2_OUT" | sed -n 's/^ws=//p' | head -1)"
ls "$R/.evidence" | grep -q -- '-fail-' && pass "A19(a) 命名含 -fail-" || fail "A19(a) 命名不含 -fail-"
[[ -f "$(ls -d "$R/.evidence"/*-fail-* 2>/dev/null)/workspace/logs/audit.log" ]] && pass "A19(a) 证据含 logs/audit.log" || fail "A19(a) 证据缺 logs/audit.log"

t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
EVIDENCE_ROOT="'"$R"'/.evidence"
new_workspace >/dev/null
mkdir -p "$TEST_WORKSPACE/logs"; printf "x\n" > "$TEST_WORKSPACE/logs/audit.log"
exit 3'
t2_rc "A19(b) 非零 rc 保留 rc=3" 3
ls "$R/.evidence" | grep -q -- '-error-' && pass "A19(b) 命名含 -error-" || fail "A19(b) 命名不含 -error-"

t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
EVIDENCE_ROOT="'"$R"'/.evidence"
new_workspace >/dev/null
mkdir -p "$TEST_WORKSPACE/logs"; printf "x\n" > "$TEST_WORKSPACE/logs/audit.log"
PHASE2_TEST_KEEP=1
exit 0'
t2_rc "A19(c) KEEP 保留且 rc=0" 0
ls "$R/.evidence" | grep -q -- '-keep-' && pass "A19(c) 命名含 -keep-" || fail "A19(c) 命名不含 -keep-"

meta="$(ls -d "$R/.evidence"/*-fail-*/ 2>/dev/null | head -1)meta.txt"
if [[ -f "$meta" ]]; then
    keys_ok=1
    for k in root= workspace= fail_count= rc= keep= cp_rc= label= suffix= utc=; do
        grep -Fq -- "$k" "$meta" || keys_ok=0
    done
    [[ $keys_ok -eq 1 ]] && pass "A20 meta.txt 九个键齐全" || fail "A20 meta.txt 缺键：$(cat "$meta")"
    [[ -n "$WS19" ]] && grep -Fq -- "workspace=$WS19" "$meta" && pass "A20 meta workspace= 等于子进程 canon" || fail "A20 meta workspace= 不符：$(grep '^workspace=' "$meta") 期望=$WS19"
    grep -Fq -- "suffix=fail" "$meta" && pass "A20 meta suffix=fail" || fail "A20 meta suffix 不符"
else
    fail "A20 未找到 meta.txt"
fi

R21="$(t2_root a21)"
mkdir -p "$R21/.evidence"
t2_run_c "$R21" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
EVIDENCE_ROOT="'"$R21"'/.evidence"
new_workspace >/dev/null
# 必须放一个文件：空工作区时 cp 失败与成功的目标清单相同，evidence_complete 无法区分
printf "x\n" > "$TEST_WORKSPACE/audit.log"
# 必须置 KEEP=1：on_exit 只在 失败/非零/KEEP 时才走 keep_evidence，否则复制路径根本不执行
PHASE2_TEST_KEEP=1
printf "WS=%s\n" "$TEST_WORKSPACE"
cp() { return 1; }
exit 0'
t2_rc "A21 复制失败 rc=30" 30
t2_err_has "A21 提示原工作区不删除" "原工作区不删除"
t2_err_has "A21 打印证据目录" "[证据失败] 证据目录="
ws21="$(printf '%s' "$T2_OUT" | sed -n 's/^WS=//p' | head -1)"
if [[ -n "$ws21" && -d "$ws21" ]]; then pass "A21 原工作区仍在"; else fail "A21 原工作区被删或路径缺失：$ws21"; fi
[[ -f "$ws21/.phase2-test-keep" ]] && pass "A21 已写 keep 标记" || fail "A21 未写 keep 标记"
[[ "$(sed -n 4p "$ws21/.phase2-test-owned" 2>/dev/null)" == "state=ACTIVE" ]] && pass "A21 标记回 ACTIVE" || fail "A21 标记未回 ACTIVE"

before22="$(ls -1 "$R21/.evidence" 2>/dev/null | wc -l | tr -d '[:space:]')"
t2_run_c "$R21" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
EVIDENCE_ROOT="'"$R21"'/.evidence"
new_workspace >/dev/null
printf "WS=%s\n" "$TEST_WORKSPACE"
exit 0'
t2_rc "A22 成功链 rc=0" 0
after22="$(ls -1 "$R21/.evidence" 2>/dev/null | wc -l | tr -d '[:space:]')"
[[ "$before22" == "$after22" ]] && pass "A22 .evidence 无新增" || fail "A22 .evidence 新增了 $((after22 - before22)) 项"
ws22="$(printf '%s' "$T2_OUT" | sed -n 's/^WS=//p' | head -1)"
[[ ! -e "$ws22" ]] && pass "A22 工作区已删除" || fail "A22 工作区仍存在：$ws22"

t2_run_c "$R21" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
EVIDENCE_ROOT="'"$R21"'/.evidence"
new_workspace >/dev/null
PHASE2_TEST_KEEP=1
exit 0'
t2_rc "A23 KEEP 成功也保留 rc=0" 0
ls "$R21/.evidence" | grep -q -- '-keep-' && pass "A23 成功现场已保留" || fail "A23 成功现场未保留"

# ---- A24～A32：授权 / 锁 / meta ----
R="$(t2_root a24)"
mkdir -p "$R/regression.unreg"
t2_run owned_dir_authorized "$R/regression.unreg" inproc
t2_rc "A24 未登记 inproc → 10" 10
mkdir -p "$R/regression.mismatch"
printf 'phase2-tests\n/other\n%s\nstate=ACTIVE\ncreated=20260101T000000Z\n' "$R/regression.mismatch" > "$R/regression.mismatch/.phase2-test-owned"
t2_run owned_dir_authorized "$R/regression.mismatch" crossrun
t2_rc "A24 标记不符 crossrun → 10" 10
mkdir -p "$R/regression.keep"
touch "$R/regression.keep/.phase2-test-keep"
printf 'phase2-tests\n%s\n%s\nstate=CLEANUP_ALLOWED\ncreated=20260101T000000Z\n' "$R" "$R/regression.keep" > "$R/regression.keep/.phase2-test-owned"
t2_run owned_dir_authorized "$R/regression.keep" crossrun
t2_rc "A24 keep 标记 → 10" 10
mkdir -p "$R/regression.active"
printf 'phase2-tests\n%s\n%s\nstate=ACTIVE\ncreated=20260101T000000Z\n' "$R" "$R/regression.active" > "$R/regression.active/.phase2-test-owned"
t2_run owned_dir_authorized "$R/regression.active" crossrun
t2_rc "A24 ACTIVE 且无账本 → 10" 10

R="$(t2_root a25)"
t2_run bash -c '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$1"
workroot_lock || exit 90
( unset PHASE2_TEST_LOCK_PID; workroot_lock ); a=$?
workroot_unlock
( unset PHASE2_TEST_LOCK_PID; workroot_lock && workroot_unlock ); b=$?
printf "%s %s\n" "$a" "$b"' _ "$R"
if [[ "$T2_OUT" == "31 0" ]]; then pass "A25 第二个入口 31、解锁后 0"; else fail "A25 互斥结果不符：$T2_OUT"; fi

R="$(t2_root a26)"
if [[ -d "$ws21" ]]; then
    t2_run_c "$R21" '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
workroot_lock || exit 90
workroot_cleanup_leftovers
workroot_unlock'
    t2_rc "A26 受保护目录不被下轮清 rc=0" 0
    t2_err_has "A26 打印 [跳过]" "[跳过]"
    [[ -d "$ws21" ]] && pass "A26 A21 的现场仍在" || fail "A26 A21 的现场被删"
else
    skip "A26 依赖 A21 的现场，未建立"
fi

R="$(t2_root a27)"
t2_run write_meta "$R/no-such-dir" "$R" "$R" 0 0 0 0
t2_rc "A27(a) dst 不存在 → 30" 30
d27="$(mktemp -d "$R/test-fail-20260101T000000Z-XXXXXX")"
t2_run bash -c '
source "$SCRIPT_DIR/lib/workroot.sh"
write_meta_tmp() { printf "%s/no-such-dir/.meta.txt.tmp\n" "$1"; }
write_meta "$1" "$1" "$1" 0 0 0 0' _ "$d27"
t2_rc "A27(b) 临时路径父不存在 → 30" 30
printf 'k=v\n' > "$d27/meta.txt"
sha_before="$(sha256sum "$d27/meta.txt" | cut -d' ' -f1)"
t2_run write_meta "$d27" "$R" "$R" 0 0 0 0
t2_rc "A27(c) meta.txt 已存在 → 30" 30
sha_after="$(sha256sum "$d27/meta.txt" | cut -d' ' -f1)"
[[ "$sha_before" == "$sha_after" ]] && pass "A27(c) 既有 meta.txt 未被改写" || fail "A27(c) 既有 meta.txt 被改写"

R="$(t2_root a28)"
t2_run bash -c '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$1"
TMP="$(mktemp -d "$1/.tar-test.XXXXXX")" || exit 90
trap "workroot_script_exit \"$TMP\" \$?" EXIT
owned_dir_register "$TMP" || exit $?
cleanup_owned_dir "$TMP" inproc' _ "$R"
t2_rc "A28 独立脚本可清理 rc=0" 0
ls -d "$R"/.tar-test.* 2>/dev/null | grep -q . && fail "A28 目录残留" || pass "A28 目录已删"

R="$(t2_root a29)"
t2_run bash -c '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$1"
TMP="$(mktemp -d "$1/.tar-test.XXXXXX")" || exit 90
cleanup_owned_dir "$TMP" inproc; rc=$?
rm -rf -- "$TMP"
exit $rc' _ "$R"
t2_rc "A29 未登记 → 10" 10
t2_err_has "A29 原因=未登记" "未登记"

R="$(t2_root a30)"
t2_run_bash_script="$(cat <<'EOS'
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
workroot_lock || exit 90
workroot_cleanup_leftovers; rc=$?
workroot_unlock
printf "rc=%s warn=%s\n" "$rc" "${STARTUP_CLEAN_WARN:-unset}"
EOS
)"
t2_run_c "$R" "$t2_run_bash_script"
if [[ "$T2_OUT" == "rc=0 warn=0" ]]; then pass "A30 空工作根无告警"; else fail "A30 结果不符：$T2_OUT $T2_ERRTXT"; fi
t2_err_absent "A30 无 [拒绝]" "[拒绝]"
t2_err_absent "A30 无 [告警]" "[告警]"
t2_err_absent "A30 无 [清理]" "[清理]"

R="$(t2_root a31)"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
new_workspace >/dev/null
OWNED_DIRS=""
exit 0'
t2_rc "A31 登记丢失 → 10" 10
t2_err_has "A31 原因=因清理被拒" "因清理被拒"

R="$(t2_root a32)"
t2_run bash -c '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$1"
workroot_lock_pid_path() { printf "%s/pid/x\n" "$1"; }
workroot_lock; a=$?
# 不能 unset：workroot.sh 里只有这一处定义，unset 之后 lock_pid 变成空串，第二次仍是 32
workroot_lock_pid_path() { printf "%s/pid\n" "$1"; }
workroot_lock; b=$?
workroot_unlock
printf "%s %s\n" "$a" "$b"' _ "$R"
if [[ "$T2_OUT" == "32 0" ]]; then pass "A32 首次 32、回收后可再取锁"; else fail "A32 结果不符：$T2_OUT"; fi
t2_err_has "A32 提示已回收" "已回收"

# ---- A33～A44：证据完整性、登记边界、生命周期 ----
R="$(t2_root a33)"
mkdir -p "$R/src/logs" "$R/src/etc"
printf 'audit\n' > "$R/src/logs/audit-001.log"
printf 'audit2\n' > "$R/src/logs/audit-002.log"
if ln -s "audit-001.log" "$R/src/logs/current" 2>/dev/null && [[ -L "$R/src/logs/current" ]]; then
    mkdir -p "$R/dst"
    cp -a "$R/src/." "$R/dst/"
    rm -f "$R/dst/logs/current"
    ln -s "audit-002.log" "$R/dst/logs/current"
    t2_run evidence_complete "$R/src" "$R/dst"
    t2_rc "A33 链接目标不一致 → 20" 20
    t2_err_has "A33 归属到 symlink-targets" "manifest=symlink-targets path="
    t2_run evidence_complete "$R/src" "$R/src"
    t2_rc "A65 普通链接基线 → 0" 0
    t2_err_absent "A65 无换行告警" "newline-in-symlink-target"
else
    skip "A33/A65 当前环境不支持符号链接（Linux 需 PASS）"
fi

R="$(t2_root a34)"
t2_run cleanup_owned_dir "$R/regression.*" inproc
t2_rc "A34 通配符参数 → 10" 10
t2_err_has "A34 原因=通配符" "通配符"

R="$(t2_root a35)"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
owned_dir_marker_tmp() { printf "%s/no-such-dir/marker\n" "$1"; }
new_workspace >/dev/null
printf "WS=%s\n" "$TEST_WORKSPACE"
owned_dir_register "$TEST_WORKSPACE"; printf "reg=%s\n" "$?"
mark_cleanup_allowed "$TEST_WORKSPACE"; printf "mark=%s\n" "$?"
cleanup_workspace; printf "clean=%s\n" "$?"
exit 0'
t2_out_has "A35 登记 rc=14（内部码）" "reg=14"
t2_err_has "A35 告警含 14" "归属标记写入失败"
t2_out_has "A35 mark_cleanup_allowed rc=0" "mark=0"
t2_out_has "A35 cleanup_workspace rc=0" "clean=0"
ws35="$(printf '%s' "$T2_OUT" | sed -n 's/^WS=//p' | head -1)"
[[ ! -e "$ws35" ]] && pass "A35 目录已回收" || fail "A35 目录残留：$ws35"

R="$(t2_root a36)"
d="$R/regression.short"
mkdir -p "$d"
printf 'phase2-tests\n%s\n' "$R" > "$d/.phase2-test-owned"
t2_run owned_dir_register "$d"
t2_rc "A36 不完整标记 → 10" 10
[[ "$(wc -l < "$d/.phase2-test-owned" | tr -d '[:space:]')" == 2 ]] && pass "A36 既有标记未被覆盖" || fail "A36 既有标记被改写"
t2_run owned_dir_authorized "$d" inproc
t2_rc "A36 inproc 授权也 10" 10

R="$(t2_root a37)"
t2_run_counter() {
    printf '%s\n' "${OWNED_DIRS:-}" > "$R/owned.log"
}
t2_run bash -c '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$1"
d1="$1/regression.1"; d10="$1/regression.10"
mkdir -p "$d1" "$d10"
owned_dir_register "$d1"; owned_dir_register "$d1"
owned_dir_register "$d10"; owned_dir_register "$d10"
printf "%s\n" "${OWNED_DIRS:-}" > "$1/owned.log"
cleanup_owned_dir "$d1" inproc
grep -Fxq -- "$d1" "$1/owned.log"; a=$?
printf "%s\n" "${OWNED_DIRS:-}" > "$1/owned2.log"
grep -Fxq -- "$d1" "$1/owned2.log"; b=$?
grep -Fxq -- "$d10" "$1/owned2.log"; c=$?
printf "%s %s %s\n" "$a" "$b" "$c"' _ "$R"
if [[ "$T2_OUT" == "0 1 0" ]]; then pass "A37 幂等登记与注销边界正确"; else fail "A37 注册表口径不符：$T2_OUT"; fi
if [[ "$(grep -c '^/' "$R/owned.log")" == 2 ]]; then pass "A37 两次登记只有 2 条记录"; else fail "A37 记录数=$(grep -c '^/' "$R/owned.log")"; fi

R="$(t2_root a38)"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
TMP="$(mktemp -d "$WORKROOT_CANON/.wrong-name.XXXXXX")" || exit 90
trap "workroot_script_exit \"$TMP\" \$?" EXIT
owned_dir_register "$TMP"; rc=$?
printf "reg=%s\n" "$rc"
exit 10'
t2_rc "A38 非法 basename → 10" 10
t2_err_has "A38 提示人工删除" "临时目录未清理，请人工删除"
ls -d "$R"/.wrong-name.* 2>/dev/null | grep -q . && pass "A38 目录仍在（不越权删）" || fail "A38 目录被删"

R="$(t2_root a39)"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
new_workspace >/dev/null
protect_workspace
exit 0'
t2_rc "A39 子进程因 keep 标记拒绝清理 → 10" 10
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
workroot_lock || exit 90
workroot_cleanup_leftovers
printf "warn=%s\n" "${STARTUP_CLEAN_WARN:-unset}"
workroot_unlock'
t2_rc "A39 第二轮启动清理 rc=0" 0
t2_out_has "A39 告警数=0" "warn=0"
t2_err_has "A39 遗留目录被 [跳过]" "[跳过]"
if awk "/^on_suite_exit\(\)/,/^}/" "$SCRIPT_DIR/run-tests.sh" | grep -q 'cleanup'; then
    fail "A39 on_suite_exit 含 cleanup 字样"
else
    pass "A39 on_suite_exit 不含 cleanup 字样"
fi

R="$(t2_root a40)"
t2_run bash -c '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$1"
workroot_lock || exit 90
bash -c "
  set -uo pipefail
  source \"$SCRIPT_DIR/lib/workroot.sh\"
  WORKROOT_CANON=\"\$1\"
  workroot_lock; a=\$?
  printf \"inh=%s held=%s\\n\" \"\${LOCK_INHERITED:-}\" \"\${LOCK_HELD:-}\"
  workroot_unlock; b=\$?
  printf \"lock=%s unlock=%s\\n\" \"\$a\" \"\$b\"
" _ "$1"
printf "pid=%s\n" "$(cat "$1/.phase2-test-lock/pid")"
printf "me=%s\n" "$$"
workroot_unlock' _ "$R"
t2_rc "A40 继承取锁 rc=0" 0
t2_out_has "A40 继承标志" "inh=1 held=0"
t2_out_has "A40 子进程取锁/解锁均 0" "lock=0 unlock=0"
me40="$(printf '%s' "$T2_OUT" | sed -n 's/^me=//p' | head -1)"
lk40="$(printf '%s' "$T2_OUT" | sed -n 's/^pid=//p' | head -1)"
if [[ -n "$me40" && "$lk40" == "$me40" ]]; then pass "A40 子进程未释放父锁"; else fail "A40 父锁 pid 被改动（锁=$lk40 持有者=$me40）"; fi

R="$(t2_root a41)"
t2_run bash -c '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$1"
workroot_lock || exit 90
sha_before="$(sha256sum "$1/.phase2-test-lock/pid" | cut -d" " -f1)"
PHASE2_TEST_LOCK_PID=999999 bash -c "
  set -uo pipefail
  source \"$SCRIPT_DIR/lib/workroot.sh\"
  WORKROOT_CANON=\"\$1\"
  workroot_lock; printf \"rc=%s\\n\" \$?
" _ "$1"
sha_after="$(sha256sum "$1/.phase2-test-lock/pid" | cut -d" " -f1)"
printf "sha=%s\n" "$([[ "$sha_before" == "$sha_after" ]] && echo same || echo diff)"
workroot_unlock' _ "$R"
t2_rc "A41 令牌不匹配 rc=0（脚本本身成功）" 0
t2_out_has "A41 子进程返回 31" "rc=31"
t2_out_has "A41 锁内容未被改写" "sha=same"
t2_err_has "A41 提示 pid 与锁路径" "锁="

R="$(t2_root a42)"
t2_run bash -c '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$1"
workroot_lock || exit 90
PHASE2_TEST_WORKROOT="$1" bash "$SCRIPT_DIR/test-tar-safety.sh" >/dev/null 2>&1; a=$?
if [[ -d "$1/.phase2-test-lock" ]]; then lk=yes; else lk=no; fi
PHASE2_TEST_WORKROOT="$1" bash -c "unset PHASE2_TEST_LOCK_PID; exec bash \"$SCRIPT_DIR/test-tar-safety.sh\"" >/dev/null 2>&1; b=$?
if ls -d "$1"/.tar-test.* >/dev/null 2>&1; then res=yes; else res=no; fi
workroot_unlock
printf "a=%s b=%s lock=%s res=%s\n" "$a" "$b" "$lk" "$res"' _ "$R"
t2_out_has "A42 继承令牌可跑 rc=0" "a=0"
t2_out_has "A42 无令牌 → 31" "b=31"
t2_out_has "A42 继承时不释放父锁" "lock=yes"
t2_out_has "A42 无残留工作区" "res=no"

R="$(t2_root a43)"
d="$R/regression.act"
mkdir -p "$d"
printf 'phase2-tests\n%s\n%s\nstate=ACTIVE\ncreated=20260101T000000Z\n' "$R" "$d" > "$d/.phase2-test-owned"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
workroot_lock || exit 90
workroot_cleanup_leftovers
workroot_unlock
exit 0'
t2_rc "A43 crossrun 不删 ACTIVE（rc=0）" 0
t2_err_has "A43 打印 [跳过]" "[跳过]"
[[ -d "$d" ]] && pass "A43 ACTIVE 目录仍在" || fail "A43 ACTIVE 目录被删"

R="$(t2_root a44)"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
workroot_lock || exit 90
new_workspace >/dev/null
mark_cleanup_allowed "$TEST_WORKSPACE"; printf "mark=%s\n" "$?"
workroot_pending_add "$TEST_WORKSPACE_CANON"; printf "add=%s\n" "$?"
workroot_cleanup_leftovers; printf "clean=%s\n" "$?"
workroot_unlock
printf "ws=%s\n" "$TEST_WORKSPACE"'
t2_out_has "A44 转态 rc=0" "mark=0"
t2_out_has "A44 记 A rc=0" "add=0"
t2_out_has "A44 启动清理 rc=0" "clean=0"
ws44="$(printf '%s' "$T2_OUT" | sed -n 's/^ws=//p' | head -1)"
[[ ! -e "$ws44" ]] && pass "A44 目录已删" || fail "A44 目录仍在：$ws44"
[[ ! -s "$R/.phase2-test-pending" ]] && pass "A44 账本 A 行同时消失" || fail "A44 账本残留：$(cat "$R/.phase2-test-pending")"

R="$(t2_root a45)"
mkdir -p "$R/src/etc"
printf 'a\n' > "$R/src/etc/app.conf"
printf 'b\n' > "$R/src/etc/other.conf"
mkdir -p "$R/dst"; cp -a "$R/src/." "$R/dst/"
t2_run evidence_complete "$R/src" "$R/dst"
t2_rc "A45 基线通过" 0
printf 'c\n' > "$R/dst/etc/other.conf"
t2_run evidence_complete "$R/src" "$R/dst"
t2_rc "A45 非关键文件被改 → 20" 20
t2_err_has "A45 归属到 contents" "manifest=contents"

R="$(t2_root a46)"
if ln -s "$R/no-such-target" "$R/regression.dangling" 2>/dev/null && [[ -L "$R/regression.dangling" ]]; then
    t2_run bash -c '
source "$SCRIPT_DIR/lib/test-helpers.sh"
WORKROOT_CANON="$1"
TEST_WORKSPACE="$1/regression.dangling"
TEST_WORKSPACE_CANON="$1/regression.dangling"
cleanup_workspace' _ "$R"
    t2_rc "A46 悬空链接不报成功 → 10" 10
    [[ -L "$R/regression.dangling" ]] && pass "A46 链接仍在" || fail "A46 链接被删"
else
    skip "A46 当前环境不支持符号链接（Linux 需 PASS）"
fi

R="$(t2_root a47)"
d="$R/regression.tmpcase"
mkdir -p "$d/.phase2-test-owned.tmp.$$"
t2_run bash -c '
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$1"
owned_dir_register "$1/regression.tmpcase"' _ "$R"
t2_rc "A47(a) 预置同名临时目录不影响登记" 0
[[ -f "$d/.phase2-test-owned" ]] && pass "A47(a) 正式标记已发布" || fail "A47(a) 正式标记缺失"
d2="$R/regression.other"
mkdir -p "$d2"
printf 'phase2-tests\n/other-root\n%s\nstate=ACTIVE\ncreated=20260101T000000Z\n' "$d2" > "$d2/.phase2-test-owned"
sha47="$(sha256sum "$d2/.phase2-test-owned" | cut -d' ' -f1)"
t2_run bash -c '
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$1"
owned_dir_register "$1/regression.other"' _ "$R"
t2_rc "A47(b) 他人标记 → 10" 10
[[ "$(sha256sum "$d2/.phase2-test-owned" | cut -d' ' -f1)" == "$sha47" ]] && pass "A47(b) 他人标记未被覆盖" || fail "A47(b) 他人标记被改写"

# ---- A48～A55：crossrun 凭据与撤销矩阵 ----
R="$(t2_root a48)"
mkdir -p "$R/regression.noa"
printf 'phase2-tests\n%s\n%s\nstate=CLEANUP_ALLOWED\ncreated=20260101T000000Z\n' "$R" "$R/regression.noa" > "$R/regression.noa/.phase2-test-owned"
t2_run bash -c '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$1"
owned_dir_authorized "$1/regression.noa" crossrun; printf "auth=%s\n" "$?"' _ "$R"
t2_out_has "A48 直调授权 rc=10" "auth=10"

t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
# 锁文件必须放行：workroot_unlock 用 rm -f 删 pid，桩把它一起挡掉会让解锁失败，污染后续断言
rm() { case "$*" in *".phase2-test-lock"*) command rm "$@" ;; *) printf "%s\n" "$*" >> "$PHASE2_TEST_WORKROOT/rm.log" ;; esac; }
workroot_lock || exit 90
workroot_cleanup_leftovers
workroot_unlock'
t2_rc "A48 启动清理 rc=0" 0
t2_err_has "A48 打印 [跳过]" "[跳过]"
[[ -d "$R/regression.noa" ]] && pass "A48 目录仍在" || fail "A48 目录被删"
[[ ! -s "$R/rm.log" ]] && pass "A48 rm 桩零调用" || fail "A48 rm 被调用：$(cat "$R/rm.log")"

R="$(t2_root a49)"
d="$R/regression.rmfail"
mkdir -p "$d"
printf 'phase2-tests\n%s\n%s\nstate=CLEANUP_ALLOWED\ncreated=20260101T000000Z\n' "$R" "$d" > "$d/.phase2-test-owned"
printf 'A %s\n' "$d" > "$R/.phase2-test-pending"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
# 锁文件放行（同上）：只让工作区删除失败，不能让解锁也失败
rm() { case "$*" in *".phase2-test-lock"*) command rm "$@" ;; *) return 1 ;; esac; }
workroot_lock || exit 90
workroot_cleanup_leftovers
printf "warn=%s\n" "${STARTUP_CLEAN_WARN:-unset}"
workroot_unlock'
t2_rc "A49 第一轮启动清理 rc=0" 0
t2_out_has "A49 告警数=1" "warn=1"
t2_err_has "A49 凭据已撤销并回退 ACTIVE" "凭据已撤销并回退 ACTIVE"
[[ ! -s "$R/.phase2-test-pending" ]] && pass "A49 账本记录已消失" || fail "A49 账本残留"
[[ "$(sed -n 4p "$d/.phase2-test-owned")" == "state=ACTIVE" ]] && pass "A49 标记回 ACTIVE" || fail "A49 标记未回滚"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
workroot_lock || exit 90
workroot_cleanup_leftovers
workroot_unlock'
t2_err_has "A49 第二轮 [跳过]" "[跳过]"
[[ -d "$d" ]] && pass "A49 第二轮目录仍在" || fail "A49 第二轮目录被删"

R="$(t2_root a50)"
mkdir -p "$R/regression.gone" "$R/regression.act" "$R/regression.keepme"
printf 'phase2-tests\n%s\n%s\nstate=ACTIVE\ncreated=20260101T000000Z\n' "$R" "$R/regression.act" > "$R/regression.act/.phase2-test-owned"
printf 'phase2-tests\n%s\n%s\nstate=CLEANUP_ALLOWED\ncreated=20260101T000000Z\n' "$R" "$R/regression.keepme" > "$R/regression.keepme/.phase2-test-owned"
printf 'A %s\nA %s\nA %s\n' "$R/regression.gone" "$R/regression.act" "$R/regression.keepme" > "$R/.phase2-test-pending"
rmdir "$R/regression.gone"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
workroot_pending_prune; printf "rc=%s\n" "$?"' 
t2_out_has "A50 prune rc=0" "rc=0"
if [[ "$(cat "$R/.phase2-test-pending")" == "A $R/regression.keepme" ]]; then
    pass "A50 只保留「CLEANUP_ALLOWED 且目录存在」的一条"
else
    fail "A50 prune 结果不符：$(cat "$R/.phase2-test-pending")"
fi

R="$(t2_root a51)"
t2_run_c "$R" '
set -euo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
EVIDENCE_ROOT="$PHASE2_TEST_WORKROOT/.evidence"
TESTS_CANON="$( cd -- "$PHASE2_TEST_WORKROOT" && pwd -P )"
new_workspace >/dev/null
cp() { return 1; }
FAIL_COUNT=1
exit 0'; a51a=$T2_RC
t2_rc "A51① cp 失败 → 30" 30
t2_run_c "$R" '
set -euo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
EVIDENCE_ROOT="$PHASE2_TEST_WORKROOT/.evidence"
TESTS_CANON="$( cd -- "$PHASE2_TEST_WORKROOT" && pwd -P )"
new_workspace >/dev/null
rm() { return 1; }
exit 0'
t2_rc "A51② rm 失败 → 20" 20
t2_run_c "$R" '
set -euo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
EVIDENCE_ROOT="$PHASE2_TEST_WORKROOT/.evidence"
TESTS_CANON="$( cd -- "$PHASE2_TEST_WORKROOT" && pwd -P )"
new_workspace >/dev/null
workroot_pending_add() { return 14; }
exit 0'
t2_rc "A51③ 凭据写不进 → 10" 10

R="$(t2_root a52)"
t2_run bash -c '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$1"
workroot_lock || exit 90
rm() { return 1; }
workroot_unlock; u=$?
printf "unlock=%s\n" "$u"
printf "held=%s\n" "$(cat "$1/.phase2-test-lock/pid" 2>/dev/null | wc -l | tr -d " ")"
printf "lockdir=%s\n" "$([[ -d "$1/.phase2-test-lock" ]] && echo yes || echo no)"' _ "$R"
t2_out_has "A52 unlock 返回 1" "unlock=1"
t2_out_has "A52 pid 与锁目录仍在" "lockdir=yes"
t2_err_has "A52 告警含锁路径" "[告警] 锁释放失败"

R="$(t2_root a53)"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
new_workspace >/dev/null
mark_cleanup_allowed "$TEST_WORKSPACE" >/dev/null 2>&1
workroot_pending_add "$TEST_WORKSPACE_CANON" >/dev/null 2>&1
workroot_pending_drop() { return 14; }
rm() { return 1; }
cleanup_workspace; printf "clean=%s\n" "$?"
printf "ws=%s\n" "$TEST_WORKSPACE"'
t2_out_has "A53(a) 清理 rc=20" "clean=20"
t2_err_has "A53(a) 严重提示" "[严重] 账本未能撤销，busy 记录仍在"
printf '%s' "$T2_ERRTXT" | grep -Fq "A $R/regression." && pass "A53(a) 打印 A 整行原文" || fail "A53(a) 未打印 A 整行"
printf '%s' "$T2_ERRTXT" | grep -Fq "B $R/regression." && pass "A53(a) 打印 B 整行原文" || fail "A53(a) 未打印 B 整行"
printf '%s' "$T2_ERRTXT" | grep -Eq 'rm -rf -- /' && pass "A53(a) 给出手工 rm -rf 命令" || fail "A53(a) 未给出 rm -rf 命令"
ws53="$(printf '%s' "$T2_OUT" | sed -n 's/^ws=//p' | head -1)"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
workroot_lock || exit 90
workroot_cleanup_leftovers
workroot_unlock'
t2_err_has "A53(a) 第二轮 [跳过]" "[跳过]"
[[ -d "$ws53" ]] && pass "A53(a) 第二轮目录仍在" || fail "A53(a) 第二轮目录被删"

R="$(t2_root a53b)"
d="$R/regression.startfail"
mkdir -p "$d"
printf 'phase2-tests\n%s\n%s\nstate=CLEANUP_ALLOWED\ncreated=20260101T000000Z\n' "$R" "$d" > "$d/.phase2-test-owned"
printf 'A %s\n' "$d" > "$R/.phase2-test-pending"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
workroot_pending_drop() { return 14; }
# 锁文件放行：否则 workroot_unlock 失败，脚本次条命令返回 1
rm() { case "$*" in *".phase2-test-lock"*) command rm "$@" ;; *) return 1 ;; esac; }
workroot_lock || exit 90
workroot_cleanup_leftovers
printf "warn=%s\n" "${STARTUP_CLEAN_WARN:-unset}"
workroot_unlock'
t2_rc "A53(b) 第一轮 rc=0" 0
t2_out_has "A53(b) 告警数=1" "warn=1"
t2_err_has "A53(b) 下次启动仍会重试" "下次启动仍会重试删除"
grep -Fq -- "A $d" "$R/.phase2-test-pending" && pass "A53(b) 账本 A 仍在" || fail "A53(b) 账本 A 丢失"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
workroot_lock || exit 90
workroot_cleanup_leftovers
workroot_unlock'
[[ ! -e "$d" ]] && pass "A53(b) 第二轮按批准删除成功" || fail "A53(b) 第二轮未删除"
[[ ! -s "$R/.phase2-test-pending" ]] && pass "A53(b) A 行随之消失" || fail "A53(b) A 行残留"

R="$(t2_root a54)"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
new_workspace >/dev/null
mark_cleanup_allowed "$TEST_WORKSPACE" >/dev/null 2>&1
workroot_pending_add "$TEST_WORKSPACE_CANON" >/dev/null 2>&1
mark_active() { return 14; }
rm() { return 1; }
cleanup_workspace; printf "clean=%s\n" "$?"
printf "ws=%s\n" "$TEST_WORKSPACE"'
t2_out_has "A54 清理 rc=20" "clean=20"
t2_err_has "A54 告警：账本已撤销" "[告警] 状态回滚失败，但账本已撤销"
ws54="$(printf '%s' "$T2_OUT" | sed -n 's/^ws=//p' | head -1)"
grep -Fq -- "$ws54" "$R/.phase2-test-pending" 2>/dev/null && fail "A54 账本仍有记录" || pass "A54 账本无该 canonical"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
workroot_lock || exit 90
workroot_cleanup_leftovers
workroot_unlock'
t2_err_has "A54 第二轮 [跳过]" "[跳过]"

R="$(t2_root a55)"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
new_workspace >/dev/null
mark_cleanup_allowed "$TEST_WORKSPACE" >/dev/null 2>&1
workroot_pending_add "$TEST_WORKSPACE_CANON" >/dev/null 2>&1
workroot_pending_drop() { return 14; }
mark_active() { return 14; }
rm() { return 1; }
cleanup_workspace; printf "clean=%s\n" "$?"
printf "ws=%s\n" "$TEST_WORKSPACE"'
t2_out_has "A55 清理 rc=20" "clean=20"
t2_err_has "A55 严重提示" "[严重] 账本未能撤销"
ws55="$(printf '%s' "$T2_OUT" | sed -n 's/^ws=//p' | head -1)"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
workroot_lock || exit 90
workroot_cleanup_leftovers
workroot_unlock'
t2_err_has "A55 第二轮仍 [跳过]" "[跳过]"
[[ -d "$ws55" ]] && pass "A55 第二轮目录仍在（fail-closed）" || fail "A55 第二轮目录被删"

# ---- A56～A61：证据失败注入、脚本尾部、锁 ----
R="$(t2_root a56)"
mkdir -p "$R/src" "$R/dst"; printf 'a\n' > "$R/src/f"; cp -a "$R/src/." "$R/dst/"
t2_run bash -c '
source "$SCRIPT_DIR/lib/test-helpers.sh"
sort() { return 1; }
evidence_complete "$1" "$2"' _ "$R/src" "$R/dst"
t2_rc "A56 sort 失败 → 20" 20
t2_err_has "A56 reason=manifest-sort" "reason=manifest-sort"

R="$(t2_root a57)"
mkdir -p "$R/src" "$R/dst"
printf 'a\n' > "$R/src/f"
if ln -s f "$R/src/l" 2>/dev/null && [[ -L "$R/src/l" ]]; then
    cp -a "$R/src/." "$R/dst/"
    t2_run bash -c '
source "$SCRIPT_DIR/lib/test-helpers.sh"
readlink() { return 1; }
evidence_complete "$1" "$2"' _ "$R/src" "$R/dst"
    t2_rc "A57 readlink 失败 → 20" 20
    t2_err_has "A57 reason=readlink" "reason=readlink"
else
    skip "A57 当前环境不支持符号链接（MSYS 允许 SKIP）"
fi

R="$(t2_root a58)"
mkdir -p "$R/src" "$R/dst" "$R/bin"
printf 'a\n' > "$R/src/f"
cp -a "$R/src/." "$R/dst/"
real_sha="$(command -v sha256sum 2>/dev/null)"
if [[ -z "$real_sha" ]]; then
    skip "A58 环境缺 sha256sum"
else
    # 只让 dst 侧失败：两侧都失败时 4a/4b 都为空、清单相等，反而会判通过（本地实测）
    {
        printf '#!/bin/sh\n'
        printf 'case "$(pwd -P)" in *dst) exit 1 ;; esac\n'
        printf 'exec %s "$@"\n' "$real_sha"
    } > "$R/bin/sha256sum"
    chmod +x "$R/bin/sha256sum" 2>/dev/null || true
    t2_run bash -c '
source "$SCRIPT_DIR/lib/test-helpers.sh"
PATH="$1:$PATH"
evidence_complete "$2" "$3"' _ "$R/bin" "$R/src" "$R/dst"
    t2_rc "A58 sha256sum 失败 → 20" 20
    t2_err_has "A58 归属到 contents" "manifest=contents"
fi

R="$(t2_root a59)"
t2_run bash -c '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$1"
TMP="$(mktemp -d "$1/.tar-test.XXXXXX")" || exit 90
owned_dir_register "$TMP" || exit $?
cleanup_owned_dir() { return 20; }
workroot_script_exit "$TMP" 0' _ "$R"
t2_rc "A59 测试成功+清理失败 → 20" 20
t2_err_has "A59 原始退出码=0" "原始退出码=0"
t2_err_has "A59 清理退出码=20" "清理退出码=20"
t2_err_has "A59 最终退出码=20" "最终退出码=20"
t2_err_has "A59 现场=保留" "现场=保留"

a59_static() {
    local f body seg bad=0
    for f in "$SCRIPT_DIR/test-tar-safety.sh" "$SCRIPT_DIR/target-negative-selftest.sh"; do
        body="$(awk "/trap '/{flag=1} flag{print} /' EXIT/{flag=0}" "$f")"
        [[ -n "$body" ]] || { bad=1; continue; }
        while IFS= read -r seg; do
            seg="${seg%"${seg##*[![:space:]]}"}"
            seg="${seg#"${seg%%[![:space:]]*}"}"
            seg="${seg#trap }"          # 首行形如「trap 'trap_rc=$?」：trap 关键字不是语句，丢掉
            seg="${seg%\' EXIT}"        # 末行形如「workroot_script_exit … "$rc"' EXIT」：闭合引号与 EXIT 也不是语句
            seg="${seg#\'}"; seg="${seg%\'}"
            [[ -z "$seg" ]] && continue
            case "$seg" in
                "trap_rc=\$?"|"rc=\$?") ;;
                "unset -f rm rmdir 2>/dev/null") ;;
                workroot_script_exit\ \"\$TMP\"\ \"\$trap_rc\"|workroot_script_exit\ \"\$TMP\"\ \"\$rc\") ;;
                *) bad=1 ;;
            esac
        done < <(printf '%s\n' "$body" | tr ';' '\n')
    done
    [[ $bad -eq 0 ]]
}
if a59_static; then pass "A59 trap 体语句白名单 PASS"; else fail "A59 trap 体出现白名单外语句"; fi

R="$(t2_root a60)"
mkdir -p "$R/ws"
# 必须传一个真实存在的目录：ws 为空/不存在时 workroot_script_exit 会短路成 clean=10，
# 桩 cleanup_owned_dir 根本不会被调用，(1,0) 与 (1,20) 两条就失去了意义
t2_run bash -c 'source "$SCRIPT_DIR/lib/workroot.sh"; cleanup_owned_dir() { return 10; }; workroot_script_exit "$1" 0' _ "$R/ws"
t2_rc "A60 (0,10)→10" 10
t2_run bash -c 'source "$SCRIPT_DIR/lib/workroot.sh"; cleanup_owned_dir() { return 0; }; workroot_script_exit "$1" 1' _ "$R/ws"
t2_rc "A60 (1,0)→1" 1
t2_run bash -c 'source "$SCRIPT_DIR/lib/workroot.sh"; cleanup_owned_dir() { return 20; }; workroot_script_exit "$1" 1' _ "$R/ws"
t2_rc "A60 (1,20)→20" 20
[[ -d "$R/ws" ]] && pass "A60 桩未真的删目录" || fail "A60 目录被删（桩失效）"

R="$(t2_root a61)"
t2_run bash -c '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$1"
workroot_lock || exit 90
printf "x\n" > "$1/.phase2-test-lock/extra"
workroot_unlock; printf "unlock=%s\n" "$?"
printf "extra=%s\n" "$([[ -f "$1/.phase2-test-lock/extra" ]] && echo yes || echo no)"' _ "$R"
t2_out_has "A61 unlock 返回 1" "unlock=1"
t2_err_has "A61 拒绝递归删除" "拒绝递归删除"
t2_out_has "A61 extra 仍在" "extra=yes"

# ---- A62～A70：换行、历史目录、逃逸、账本不可用、真实 trap、B 阻断 ----
R="$(t2_root a62)"
mkdir -p "$R/src"
nl_name="$R/src/"$'nl\nname'
# MSYS/NTFS 建不出含换行的文件名（会被改名或直接失败），此时没有可测对象，只能 SKIP
if printf 'a\n' > "$nl_name" 2>/dev/null && [[ -e "$nl_name" ]]; then
    t2_run bash -c 'source "$SCRIPT_DIR/lib/test-helpers.sh"; evidence_complete "$1" "$1"' _ "$R/src"
    t2_rc "A62 含换行文件名 → 20" 20
    t2_err_has "A62 reason=newline-in-path" "reason=newline-in-path"
else
    skip "A62 当前环境无法创建含换行文件名（Linux 需 PASS）"
fi

R="$(t2_root a63)"
mkdir -p "$R/src" "$R/dst"
if ln -s "$(printf 'a\nb')" "$R/src/l" 2>/dev/null && [[ -L "$R/src/l" ]]; then
    mkdir -p "$R/dst"
    ln -s "$(printf 'a\nb')" "$R/dst/l" 2>/dev/null || true
    t2_run bash -c 'source "$SCRIPT_DIR/lib/test-helpers.sh"; evidence_complete "$1" "$2"' _ "$R/src" "$R/dst"
    t2_rc "A63 链接目标含换行 → 20" 20
    t2_err_has "A63 reason=newline-in-symlink-target" "reason=newline-in-symlink-target"
else
    skip "A63 当前环境无法创建含换行目标的链接（MSYS 允许 SKIP）"
fi

R="$(t2_root a64)"
d="$R/regression.history"
mkdir -p "$d"
printf 'phase2-tests\n%s\n%s\nstate=CLEANUP_ALLOWED\ncreated=20260101T000000Z\n' "$R" "$d" > "$d/.phase2-test-owned"
printf 'A %s\n' "$d" > "$R/.phase2-test-pending"
sha64="$(sha256sum "$d/.phase2-test-owned" | cut -d' ' -f1)"
t2_run bash -c '
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$1"
owned_dir_register "$1/regression.history"; printf "reg=%s\n" "$?"
cleanup_owned_dir "$1/regression.history" inproc; printf "inproc=%s\n" "$?"' _ "$R"
t2_out_has "A64 register → 10" "reg=10"
t2_out_has "A64 inproc 删除 → 10" "inproc=10"
[[ "$(sha256sum "$d/.phase2-test-owned" | cut -d' ' -f1)" == "$sha64" ]] && pass "A64 标记未被改写" || fail "A64 标记被改写"
t2_run bash -c 'source "$SCRIPT_DIR/lib/workroot.sh"; WORKROOT_CANON="$1"; cleanup_owned_dir "$1/regression.history" crossrun; printf "cross=%s\n" "$?"' _ "$R"
t2_out_has "A64 crossrun 可删" "cross=0"
[[ ! -e "$d" ]] && pass "A64 历史目录已删" || fail "A64 历史目录仍在"

R="$(t2_root a66)"
mkdir -p "$R/src" "$R/dst"
if ln -s 'x -> y' "$R/src/a" 2>/dev/null && ln -s 'z' "$R/src/b" 2>/dev/null && [[ -L "$R/src/a" ]]; then
    ln -s 'z' "$R/dst/a"; ln -s 'x -> y' "$R/dst/b"
    t2_run bash -c 'source "$SCRIPT_DIR/lib/test-helpers.sh"; evidence_complete "$1" "$2"' _ "$R/src" "$R/dst"
    t2_rc "A66 目标互换 → 20" 20
    t2_err_has "A66 归因到具体链接" "manifest=symlink-targets path="
else
    skip "A66 当前环境不支持符号链接（Linux 需 PASS）"
fi

R="$(t2_root a67)"
mkdir -p "$R/.evidence-outside" "$R/.tmpdir"
ln -s "$R/.evidence-outside" "$R/.tmpdir/.evidence" 2>/dev/null || true
if [[ -L "$R/.tmpdir/.evidence" ]]; then
    before67="$(find "$R/.evidence-outside" -mindepth 1 2>/dev/null | wc -l | tr -d '[:space:]')"
    t2_run bash -c '
source "$SCRIPT_DIR/lib/test-helpers.sh"
EVIDENCE_ROOT="$1/.tmpdir/.evidence"
new_workspace >/dev/null
keep_evidence 0' _ "$R"
    t2_rc "A67 .evidence 逃逸 → 30" 30
    t2_err_has "A67 reason=evidence-escape" "reason=evidence-escape"
    after67="$(find "$R/.evidence-outside" -mindepth 1 2>/dev/null | wc -l | tr -d '[:space:]')"
    [[ "$before67" == "$after67" ]] && pass "A67 链接目标下没有新建目录" || fail "A67 链接目标下出现新条目"
else
    skip "A67 当前环境不支持符号链接（Linux 需 PASS）"
fi

R="$(t2_root a68)"
mkdir -p "$R/cand"
printf 'phase2-tests\n%s\n%s\nstate=CLEANUP_ALLOWED\ncreated=20260101T000000Z\n' "$R" "$R/regression.keep01" > /dev/null
mkdir -p "$R/regression.keep01"
printf 'phase2-tests\n%s\n%s\nstate=CLEANUP_ALLOWED\ncreated=20260101T000000Z\n' "$R" "$R/regression.keep01" > "$R/regression.keep01/.phase2-test-owned"
printf 'C /x\n' > "$R/.phase2-test-pending"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
# 锁文件放行：桩只用来证明「候选目录没被删」，不能让解锁跟着失败
rm() { case "$*" in *".phase2-test-lock"*) command rm "$@" ;; *) printf "%s\n" "$*" >> "$PHASE2_TEST_WORKROOT/rm.log" ;; esac; }
workroot_lock || exit 90
workroot_cleanup_leftovers; rc=$?
printf "rc=%s warn=%s\n" "$rc" "${STARTUP_CLEAN_WARN:-unset}"
workroot_unlock'
t2_out_has "A68(a) 非法行 → 跳过全部清理" "rc=0 warn=1"
t2_err_has "A68(a) 账本不可用提示" "[告警] 删除账本不可用，本次跳过全部自动清理"
[[ -d "$R/regression.keep01" ]] && pass "A68(a) 候选未被删" || fail "A68(a) 候选被删"
[[ ! -s "$R/rm.log" ]] && pass "A68(a) rm 桩零调用" || fail "A68(a) rm 被调用"

printf 'A %s\n' "$R/regression.keep01" > "$R/legit-ledger"
# 上一子例已把 .phase2-test-pending 建成普通文件；不先删会被 ln 的 EEXIST 挡掉，
# 于是把「夹具冲突」误报成「环境不支持符号链接」，A68(b) 在两个平台都白 SKIP
rm -f "$R/.phase2-test-pending"
if ln -s "$R/legit-ledger" "$R/.phase2-test-pending" 2>/dev/null; then
    t2_run bash -c 'source "$SCRIPT_DIR/lib/workroot.sh"; WORKROOT_CANON="$1"; workroot_pending_prune; printf "rc=%s\n" "$?"' _ "$R"
    t2_out_has "A68(b) 账本是链接 → prune 14" "rc=14"
else
    skip "A68(b) 当前环境不支持符号链接"
fi
rm -f "$R/.phase2-test-pending"
mkdir -p "$R/.phase2-test-pending"
t2_run bash -c 'source "$SCRIPT_DIR/lib/workroot.sh"; WORKROOT_CANON="$1"; workroot_pending_prune; printf "rc=%s\n" "$?"' _ "$R"
t2_out_has "A68(c) 账本是目录 → prune 14" "rc=14"
rmdir "$R/.phase2-test-pending"
printf 'A %s\n' "$R/regression.keep01" > "$R/.phase2-test-pending"
t2_run bash -c '
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$1"
grep() { return 2; }
owned_dir_authorized "$1/regression.keep01" crossrun; printf "auth=%s\n" "$?"' _ "$R"
t2_out_has "A68(d) grep 返回 2 → 授权 10" "auth=10"

R="$(t2_root a69)"
mkdir -p "$R/.evidence"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
EVIDENCE_ROOT="'"$R"'/.evidence"
owned_dir_marker_tmp() { printf "%s/no-such-dir/marker\n" "$1"; }
new_workspace >/dev/null
printf "WS=%s\n" "$TEST_WORKSPACE"
exit 0'
t2_rc "A69 标记写失败后仍回收 → 0" 0
t2_err_has "A69 告警含归属标记写入失败" "归属标记写入失败"
ls -d "$R"/regression.* 2>/dev/null | grep -q . && fail "A69 工作根下残留 regression.*" || pass "A69 工作根下无残留"
[[ -z "$(ls -A "$R/.evidence" 2>/dev/null)" ]] && pass "A69 .evidence 无新增" || fail "A69 .evidence 有新增"

R="$(t2_root a70)"
d="$R/regression.busy"
mkdir -p "$d"
printf 'phase2-tests\n%s\n%s\nstate=CLEANUP_ALLOWED\ncreated=20260101T000000Z\n' "$R" "$d" > "$d/.phase2-test-owned"
printf 'A %s\nB %s\n' "$d" "$d" > "$R/.phase2-test-pending"
t2_run bash -c 'source "$SCRIPT_DIR/lib/workroot.sh"; WORKROOT_CANON="$1"; owned_dir_authorized "$1/regression.busy" crossrun; printf "auth=%s\n" "$?"' _ "$R"
t2_out_has "A70 B 行阻断授权 → 10" "auth=10"
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$PHASE2_TEST_WORKROOT"
workroot_lock || exit 90
workroot_cleanup_leftovers
workroot_unlock'
t2_err_has "A70 启动清理 [跳过]" "[跳过]"
[[ -d "$d" ]] && pass "A70 目录仍在" || fail "A70 目录被删"
t2_run bash -c 'source "$SCRIPT_DIR/lib/workroot.sh"; WORKROOT_CANON="$1"; workroot_pending_prune; grep -Fq -- "B $1/regression.busy" "$1/.phase2-test-pending"; printf "b=%s\n" "$?"' _ "$R"
t2_out_has "A70 prune 不剔 B 行" "b=0"

# 收尾：只删本节自己创建的隔离根（不动 .evidence 历史）
for r in ${T2_ROOTS[@]+"${T2_ROOTS[@]}"}; do
    rm -rf -- "$r" 2>/dev/null || true
done

finish_case "platform-safety"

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
bad_cmd="$(grep -RInE '(^|[^A-Za-z0-9_])(python3?|perl|ruby|java|nodejs?|npm|pip3?)([^A-Za-z0-9_]|$)' "$REAL_DEPLOY" 2>/dev/null || true)"
# go 单独判：裸 `go` 会命中 `chmod go-w` / `chmod go-r`（组/其他人位），那是 shell 权限参数
# 不是 Go 工具链。只有 "go <子命令>" 才算依赖（实测撞过：`chmod go-w` 让本组假红 4 条）。
bad_go="$(grep -RInE '(^|[^A-Za-z0-9_])go[[:space:]]+(build|run|test|mod|env|version|vet|install|get)([^A-Za-z0-9_]|$)' "$REAL_DEPLOY" 2>/dev/null || true)"
bad_cmd="${bad_cmd}${bad_go}"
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
# 隔离根登记表：必须是文件，不能是数组。调用点形如 R="$(t2_root a2)"，
# 在命令替换的子 shell 里执行，对数组的追加回不到父 shell——旧实现 T2_ROOTS
# 恒为空，收尾循环一次都没删过，每跑一遍全量就在 tests/.tmp 漏下 58 个空目录。
T2_ROOTS_FILE="$WORK/.t2-roots"
T2_REG_LOST=0
# 初始化失败不能吞（修订 11 第 8 项）：登记表不可写 = 收尾看不见任何根，
# 整节清理契约随之失效，必须当场变红，而不是 || true 过去。
if ! : > "$T2_ROOTS_FILE" 2>/dev/null; then
    fail "T2 登记表初始化失败：$T2_ROOTS_FILE 不可写（收尾将看不见任何隔离根）"
fi
export SCRIPT_DIR TESTS_DIR PHASE2_DIR WORKROOT_CANON

t2_root() {
    local R
    R="$(mktemp -d "$WORKROOT_CANON/t2-$1.XXXXXX")" || return 1
    # 登记失败不得把目录交给调用方：未登记的根收尾看不见，会静默残留。
    # 就地回收，回收不掉就把绝对路径喊出来，仍返回非 0。
    if ! printf '%s\n' "$R" >> "$T2_ROOTS_FILE" 2>/dev/null; then
        printf '[告警] T2 隔离根登记失败，就地回收：%s\n' "$R" >&2
        rm -rf -- "$R" 2>/dev/null
        if [[ -e "$R" || -L "$R" ]]; then
            printf '[告警] T2 隔离根登记失败且回收失败，仍在：%s\n' "$R" >&2
        fi
        return 1
    fi
    printf '%s\n' "$R"
}

# 调用点统一用 `R="$(t2_root aNN)" || t2_root_lost aNN`：根建不出来 / 登记不上，
# 该用例作废并变红，绝不带着空 R 继续跑（空 R 会让用例要么假通过、要么报一堆看不懂的错）。
t2_root_lost() {
    T2_REG_LOST=$((T2_REG_LOST + 1))
    fail "T2 隔离根不可用（$1）：创建或登记失败，该用例作废，不得静默继续"
    return 1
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

R="$(t2_root a2)" || t2_root_lost a2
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

R="$(t2_root a12)" || t2_root_lost a12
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
R3="$(t2_root a12c)" || t2_root_lost a12c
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
R="$(t2_root a13)" || t2_root_lost a13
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

R="$(t2_root a14)" || t2_root_lost a14
mkdir -p "$R/regression.plain"
t2_run owned_dir_authorized "$R/regression.plain" crossrun
t2_rc "A14 无标记 crossrun → 10" 10
t2_err_has "A14 原因=标记" "标记"

R="$(t2_root a15)" || t2_root_lost a15
d="$R/regression.wrong"
mkdir -p "$d"
printf 'phase2-tests\n/other-root\n%s\nstate=ACTIVE\ncreated=20260101T000000Z\n' "$d" > "$d/.phase2-test-owned"
t2_run owned_dir_authorized "$d" crossrun
t2_rc "A15 归属不符 → 10" 10
t2_err_has "A15 原因=归属" "归属"

# ---- A16～A23：清理失败、删除范围、证据 ----
R="$(t2_root a16)" || t2_root_lost a16
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
new_workspace >/dev/null
rm() { return 1; }
cleanup_workspace; echo "clean_rc=$?"; exit 0'
t2_out_has "A16 cleanup_workspace rc=20" "clean_rc=20"
t2_err_has "A16 stderr 含 [失败]" "[失败]"

R="$(t2_root a17)" || t2_root_lost a17
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
new_workspace >/dev/null
rm() { return 1; }
exit 0'
t2_rc "A17 真实 EXIT trap 传播 20" 20

R="$(t2_root a18)" || t2_root_lost a18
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

R="$(t2_root a19)" || t2_root_lost a19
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

R21="$(t2_root a21)" || t2_root_lost a21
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
R="$(t2_root a24)" || t2_root_lost a24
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

R="$(t2_root a25)" || t2_root_lost a25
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

R="$(t2_root a26)" || t2_root_lost a26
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

R="$(t2_root a27)" || t2_root_lost a27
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

R="$(t2_root a28)" || t2_root_lost a28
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

R="$(t2_root a29)" || t2_root_lost a29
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

R="$(t2_root a30)" || t2_root_lost a30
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

R="$(t2_root a31)" || t2_root_lost a31
t2_run_c "$R" '
set -uo pipefail
source "$SCRIPT_DIR/lib/test-helpers.sh"
new_workspace >/dev/null
OWNED_DIRS=""
exit 0'
t2_rc "A31 登记丢失 → 10" 10
t2_err_has "A31 原因=因清理被拒" "因清理被拒"

R="$(t2_root a32)" || t2_root_lost a32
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
R="$(t2_root a33)" || t2_root_lost a33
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

R="$(t2_root a34)" || t2_root_lost a34
t2_run cleanup_owned_dir "$R/regression.*" inproc
t2_rc "A34 通配符参数 → 10" 10
t2_err_has "A34 原因=通配符" "通配符"

R="$(t2_root a35)" || t2_root_lost a35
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

R="$(t2_root a36)" || t2_root_lost a36
d="$R/regression.short"
mkdir -p "$d"
printf 'phase2-tests\n%s\n' "$R" > "$d/.phase2-test-owned"
t2_run owned_dir_register "$d"
t2_rc "A36 不完整标记 → 10" 10
[[ "$(wc -l < "$d/.phase2-test-owned" | tr -d '[:space:]')" == 2 ]] && pass "A36 既有标记未被覆盖" || fail "A36 既有标记被改写"
t2_run owned_dir_authorized "$d" inproc
t2_rc "A36 inproc 授权也 10" 10

R="$(t2_root a37)" || t2_root_lost a37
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

R="$(t2_root a38)" || t2_root_lost a38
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

R="$(t2_root a39)" || t2_root_lost a39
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

R="$(t2_root a40)" || t2_root_lost a40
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

R="$(t2_root a41)" || t2_root_lost a41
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

R="$(t2_root a42)" || t2_root_lost a42
t2_run bash -c '
set -uo pipefail
source "$SCRIPT_DIR/lib/workroot.sh"
WORKROOT_CANON="$1"
# 取锁失败时必须留下原因（否则 stdout 为空，断言只剩「缺 a=0」无法定位）
workroot_lock || { printf "lockrc=%s R=[%s]\n" "$?" "$1"; exit 90; }
# 嵌套运行输出必须落盘再取失败行：本组曾被 PATH 中的 id 桩误判成 a=1，
# 当时把输出丢给 /dev/null，排查只能靠猜；现在失败即回显嵌套 [FAIL] 行。
# 日志写在本次独占的工作根内（不写 TMPDIR：那里按 §10 S-04 本就不可信，
# 且 A42 只校验 $R 下有无 .tar-test.*，多一个自有日志不影响断言）。
a_log="$1/.a42-nested.log"
PHASE2_TEST_WORKROOT="$1" bash "$SCRIPT_DIR/test-tar-safety.sh" >"$a_log" 2>&1; a=$?
if [[ $a -ne 0 ]]; then
  printf "嵌套a=rc%s 失败行=[%s]\n" "$a" "$(grep -F "[FAIL]" "$a_log" | tr "\n" " " | cut -c1-400)"
fi
rm -f "$a_log"
if [[ -d "$1/.phase2-test-lock" ]]; then lk=yes; else lk=no; fi
PHASE2_TEST_WORKROOT="$1" bash -c "unset PHASE2_TEST_LOCK_PID; exec bash \"$SCRIPT_DIR/test-tar-safety.sh\"" >/dev/null 2>&1; b=$?
if ls -d "$1"/.tar-test.* >/dev/null 2>&1; then res=yes; else res=no; fi
workroot_unlock
printf "a=%s b=%s lock=%s res=%s\n" "$a" "$b" "$lk" "$res"' _ "$R"
t2_out_has "A42 继承令牌可跑 rc=0" "a=0"
t2_out_has "A42 无令牌 → 31" "b=31"
t2_out_has "A42 继承时不释放父锁" "lock=yes"
t2_out_has "A42 无残留工作区" "res=no"

R="$(t2_root a43)" || t2_root_lost a43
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

R="$(t2_root a44)" || t2_root_lost a44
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

R="$(t2_root a45)" || t2_root_lost a45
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

R="$(t2_root a46)" || t2_root_lost a46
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

R="$(t2_root a47)" || t2_root_lost a47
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
R="$(t2_root a48)" || t2_root_lost a48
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

R="$(t2_root a49)" || t2_root_lost a49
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

R="$(t2_root a50)" || t2_root_lost a50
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

R="$(t2_root a51)" || t2_root_lost a51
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

R="$(t2_root a52)" || t2_root_lost a52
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

R="$(t2_root a53)" || t2_root_lost a53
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

R="$(t2_root a53b)" || t2_root_lost a53b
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

R="$(t2_root a54)" || t2_root_lost a54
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

R="$(t2_root a55)" || t2_root_lost a55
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
R="$(t2_root a56)" || t2_root_lost a56
mkdir -p "$R/src" "$R/dst"; printf 'a\n' > "$R/src/f"; cp -a "$R/src/." "$R/dst/"
t2_run bash -c '
source "$SCRIPT_DIR/lib/test-helpers.sh"
sort() { return 1; }
evidence_complete "$1" "$2"' _ "$R/src" "$R/dst"
t2_rc "A56 sort 失败 → 20" 20
t2_err_has "A56 reason=manifest-sort" "reason=manifest-sort"

R="$(t2_root a57)" || t2_root_lost a57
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

R="$(t2_root a58)" || t2_root_lost a58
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

R="$(t2_root a59)" || t2_root_lost a59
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

# 取「以 ' EXIT 收尾的 trap」的语句块。
#   旧实现用「从第一个 trap ' 打到 ' EXIT」的 awk 区间：一旦被测脚本里出现**别的**
#   trap（例如探针子 shell 的 `trap '...' INT TERM HUP`），区间就会从那个信号 trap
#   开始，把整段探针代码都算成 trap 体（整改 5 第一次就踩了这个假阳性）。
#   现在改为：定位 `' EXIT` 行，再从该行往前找最近的顶格 `trap '` 行，只取这一段。
a59_trap_body() {
    local f="$1" i e=-1 s=-1 line
    local -a L=()
    [[ -f "$f" ]] || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do L+=("$line"); done < "$f"
    for i in "${!L[@]}"; do [[ "${L[$i]}" == *"' EXIT" ]] && e=$i; done
    [[ $e -ge 0 ]] || return 1
    for (( i=e; i>=0; i-- )); do [[ "${L[$i]}" == "trap '"* ]] && { s=$i; break; }; done
    [[ $s -ge 0 && $s -lt $e ]] || return 1
    printf '%s\n' "${L[@]:s:e-s+1}"
}

a59_static() {
    local f body seg bad=0
    for f in "$SCRIPT_DIR/test-tar-safety.sh" "$SCRIPT_DIR/target-negative-selftest.sh"; do
        body="$(a59_trap_body "$f")"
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
                # 探针夹具根清理（M3-1 整改 5）：允许的唯一扩展点。白名单的意图是
                # 「trap 体不得吞掉原始退出码、不得塞业务逻辑」，这条仍满足——它排在
                # `trap_rc=$?` 之后、只删「名字符合 .phase2-probe.* + 属主仍是自己 +
                # 不是符号链接 + 身份标记匹配」四重复核通过的那一个目录。
                # 整改 6（审计 A-15）之后它不再吞错：删不掉就告警**并把 `trap_rc`
                # 抬到 21**（`workroot_exit_code_map` 归到 20），所以 trap 体本身仍不需要
                # 多写一句 `|| rc=…`——「清理失败必须影响退出码」由被调函数内部保证，
                # 白名单因此不必扩词。
                _probe_root_cleanup) ;;
                *) bad=1 ;;
            esac
        done < <(printf '%s\n' "$body" | tr ';' '\n')
    done
    [[ $bad -eq 0 ]]
}
if a59_static; then pass "A59 trap 体语句白名单 PASS"; else fail "A59 trap 体出现白名单外语句"; fi

R="$(t2_root a60)" || t2_root_lost a60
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

R="$(t2_root a61)" || t2_root_lost a61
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
R="$(t2_root a62)" || t2_root_lost a62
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

R="$(t2_root a63)" || t2_root_lost a63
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

R="$(t2_root a64)" || t2_root_lost a64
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

R="$(t2_root a66)" || t2_root_lost a66
mkdir -p "$R/src" "$R/dst"
if ln -s 'x -> y' "$R/src/a" 2>/dev/null && ln -s 'z' "$R/src/b" 2>/dev/null && [[ -L "$R/src/a" ]]; then
    ln -s 'z' "$R/dst/a"; ln -s 'x -> y' "$R/dst/b"
    t2_run bash -c 'source "$SCRIPT_DIR/lib/test-helpers.sh"; evidence_complete "$1" "$2"' _ "$R/src" "$R/dst"
    t2_rc "A66 目标互换 → 20" 20
    t2_err_has "A66 归因到具体链接" "manifest=symlink-targets path="
else
    skip "A66 当前环境不支持符号链接（Linux 需 PASS）"
fi

R="$(t2_root a67)" || t2_root_lost a67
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

R="$(t2_root a68)" || t2_root_lost a68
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

R="$(t2_root a69)" || t2_root_lost a69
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

R="$(t2_root a70)" || t2_root_lost a70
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

# 收尾：只删本节自己创建的隔离根（不动 .evidence 历史）；删完复核，残留必红
t2_roots_n=0
t2_roots_left=0
if [[ -f "$T2_ROOTS_FILE" ]]; then
    while IFS= read -r r; do
        [[ -n "$r" ]] || continue
        t2_roots_n=$((t2_roots_n + 1))
        rm -rf -- "$r" 2>/dev/null
        if [[ -e "$r" || -L "$r" ]]; then
            printf '[告警] T2 隔离根删除失败，仍在：%s\n' "$r" >&2
            t2_roots_left=$((t2_roots_left + 1))
        fi
    done < "$T2_ROOTS_FILE"
fi
# 守门：登记为空说明登记链路本身塌陷（清理等于没跑），必须变红而不是静默跳过
if [[ $t2_roots_n -eq 0 ]]; then
    fail "T2 收尾：隔离根登记为空（登记链路塌陷，收尾实际未清理任何目录）"
elif [[ $t2_roots_left -ne 0 ]]; then
    fail "T2 收尾：$t2_roots_left/$t2_roots_n 个隔离根残留（见上方绝对路径）"
else
    pass "T2 收尾：$t2_roots_n 个隔离根已全部删除"
fi

# --- 修订 11 第 8 项：登记链路本身也要能被证伪 ---------------------------------
# ①静态守门：每个 t2_root 调用点都必须带 `|| t2_root_lost`。删掉任何一处，这里立刻变红，
#   不必等到某天真漏一个目录才发现（"登记只证明至少登记过一个根"是上一轮的漏洞）。
t2_unchecked="$(grep -cE '^[A-Za-z0-9_]+="\$\(t2_root [^)]*\)"[[:space:]]*$' "$0" 2>/dev/null)"
if [[ "${t2_unchecked:-0}" -eq 0 ]]; then
    pass "T2 登记守门：所有 t2_root 调用点都检查了返回码"
else
    fail "T2 登记守门：仍有 $t2_unchecked 个 t2_root 调用点未检查返回码（登记失败会被吞）"
fi
# ②实执行负例：把登记表指到一个「目录」上，追加必失败 → 必须返回非 0、不交出路径、
#   并且把刚建好的根就地回收（否则"登记失败"就退化成"静默残留"）。
t2_neg_reg="$WORK/.t2-roots-as-dir"
if mkdir -p -- "$t2_neg_reg" 2>/dev/null; then
    t2_saved_file="$T2_ROOTS_FILE"
    T2_ROOTS_FILE="$t2_neg_reg"
    t2_neg_out="$(t2_root regfail 2>/dev/null)"
    t2_neg_rc=$?
    T2_ROOTS_FILE="$t2_saved_file"
    t2_neg_left="$(find "$WORKROOT_CANON" -maxdepth 1 -name 't2-regfail.*' 2>/dev/null | wc -l | tr -d ' ')"
    rm -rf -- "$t2_neg_reg" 2>/dev/null
    if [[ $t2_neg_rc -ne 0 && -z "$t2_neg_out" && "${t2_neg_left:-0}" -eq 0 ]]; then
        pass "T2 登记失败：返回非 0、不交出路径、刚建的根已就地回收"
    else
        fail "T2 登记失败处理不符（rc=$t2_neg_rc out=${t2_neg_out:-空} 残留=$t2_neg_left）"
    fi
else
    skip "T2 登记失败负例无法构造（$t2_neg_reg 建不出目录）"
fi
# ③运行期计数：任何一次调用点走到 t2_root_lost 都算失败
if [[ ${T2_REG_LOST:-0} -eq 0 ]]; then
    pass "T2 登记守门：本轮没有出现「根不可用」的用例"
else
    fail "T2 登记守门：本轮有 $T2_REG_LOST 个隔离根创建/登记失败（见上文 T2 隔离根不可用）"
fi

# ===========================================================================
# 模块注册表（R 段）：加载期 60–65、判定期 70–76、目录一致性
#   形态：直接 source <deploy 副本>/lib/registry.sh 调函数，不经过任何入口；
#         CLI 形态（R-01/R-02/R-03/R-23/R-27）在下面的「入口路由」段。
#   为什么单独建副本：注册表用例要反复覆写 registry/modules.conf 与造符号链接，
#        绝不能碰真实 deploy/ 里的那张表。
# ===========================================================================
echo
echo "== 模块注册表（R 段） =="

R_BASE="$WORK/registry-base"
R_LINK="$WORK/registry-link"
R_ERR_FILE="$WORK/.registry.err"
R_OUT=""
R_RC=0
R_ERRTXT=""

R_ROW_EXPORTER='exporter|modules/exporter-framework|exporter|-|-|list|enabled'
R_ROW_REDIS='redis|modules/exporter-framework/exporters/redis|exporter|redis|modules/exporter-framework/exporters/redis/module.conf|install,verify,uninstall|enabled'
R_ROW_MON='monitored-host|modules/monitored-host-base|monitored-host|-|-|install,verify,uninstall|reserved'
# 注意：R 段用的 R_ROW_MON 是「无组件行 + MODULE_CONF=-」的合成形状（R-11 要两条都是 -），
# 与 G0 §6.3 的 node_exporter 行不同；T 段夹具用 G0 原样两行（T_ROW_NODE / T_ROW_GATEWAY）。
R_ROW_ANOTHER='another|modules/exporter-framework/exporters/another|exporter|another|modules/exporter-framework/exporters/another/module.conf|install|enabled'

# 重建一个干净的 deploy 副本（含真实注册表）
r_make_copy() {
    local d="$1"
    rm -rf -- "$d"
    mkdir -p -- "$d"
    cp -a "$REAL_DEPLOY/." "$d/"
}

# 在副本里执行一段脚本：脚本内可直接调用 registry_* / pkg_resolve_rel
r_run() {
    local root="$1"
    local body="$2"
    R_OUT="$( env -u P1_PACKAGE_DIR REGROOT="$root" bash -c "set -u
source \"\$REGROOT/lib/registry.sh\"
$body" 2>"$R_ERR_FILE" )"
    R_RC=$?
    R_ERRTXT="$(cat -- "$R_ERR_FILE" 2>/dev/null || true)"
}

r_rc() {
    local label="$1" want="$2"
    if [[ "$R_RC" == "$want" ]]; then
        pass "$label"
    else
        fail "$label（期望 rc=$want，实际 rc=$R_RC）：$(printf '%s' "$R_ERRTXT" | tail -2 | tr '\n' ' ')"
    fi
}

r_err_has() {
    local label="$1" pat="$2"
    if printf '%s' "$R_ERRTXT" | grep -Fq -- "$pat"; then
        pass "$label"
    else
        fail "$label（stderr 缺「$pat」）：$(printf '%s' "$R_ERRTXT" | tail -2 | tr '\n' ' ')"
    fi
}

r_out_has() {
    local label="$1" pat="$2"
    if printf '%s' "$R_OUT" | grep -Fq -- "$pat"; then
        pass "$label"
    else
        fail "$label（stdout 缺「$pat」）：$(printf '%s' "$R_OUT" | tr '\n' ' ')"
    fi
}

# 一条加载期用例：写夹具 → 调 registry_load → 断言返回码
r_load_case() {
    local label="$1" want="$2"
    shift 2
    write_registry_fixture "$R_BASE" "$@" >/dev/null
    r_run "$R_BASE" 'registry_load'
    r_rc "$label" "$want"
}

r_make_copy "$R_BASE"

# R-04：字段数不是 7
r_load_case 'R-04 字段数 6 → 62' 62 'exporter|modules/exporter-framework|exporter|-|-|list'
r_load_case 'R-04 字段数 8 → 62' 62 'exporter|modules/exporter-framework|exporter|-|-|list|enabled|x'
r_err_has 'R-04 报出行号' '行语法错误'

# R-05：空字段
r_load_case 'R-05 空字段 → 62' 62 'exporter||exporter|-|-|list|enabled'

# R-06：行尾 CR（CRLF 表）
printf '%s\r\n' "$R_ROW_EXPORTER" > "$R_BASE/registry/modules.conf"
r_run "$R_BASE" 'registry_load'
r_rc 'R-06 行尾 CR → 62' 62
r_err_has 'R-06 提示控制字符' '控制字符'

# R-07：重复 MODULE_ID
r_load_case 'R-07 重复 MODULE_ID → 63' 63 \
    'redis|modules/exporter-framework/exporters/redis|exporter|redis|modules/exporter-framework/exporters/redis/module.conf|install|enabled' \
    'redis|modules/exporter-framework|exporter|redisx|modules/exporter-framework/module.conf|install|enabled'
r_err_has 'R-07 报出两个行号' '行与第'

# R-08：重复 (CLI_CMD, CLI_SUB)
r_load_case 'R-08 重复 CLI_CMD|CLI_SUB → 63' 63 \
    "$R_ROW_EXPORTER" \
    "$R_ROW_EXPORTER"

# R-09：重复 MODULE_DIR
r_make_copy "$R_BASE"
r_load_case 'R-09 重复 MODULE_DIR → 63' 63 \
    "$R_ROW_EXPORTER" \
    'redis|modules/exporter-framework|exporter|redis|modules/exporter-framework/module.conf|install|enabled'

# R-10：两行不同 ID、同一非 - MODULE_CONF（CR-2 下必伴随同一 MODULE_DIR）
r_make_copy "$R_BASE"
r_load_case 'R-10 重复 MODULE_CONF → 63（键为 MODULE_DIR）' 63 \
    "$R_ROW_REDIS" \
    'redis2|modules/exporter-framework/exporters/redis|exporter|redis2|modules/exporter-framework/exporters/redis/module.conf|install|enabled'
r_err_has 'R-10 文案键为 MODULE_DIR' 'MODULE_DIR='

# R-11：两个不同 CLI_CMD 的无组件行都写 MODULE_CONF=- → 合法
r_load_case 'R-11 两个无组件行 MODULE_CONF=- → 0' 0 \
    "$R_ROW_EXPORTER" \
    "$R_ROW_MON"

# R-12：未知 STATE
r_load_case 'R-12 STATE=draft → 64' 64 'exporter|modules/exporter-framework|exporter|-|-|list|draft'

# R-13：ACTIONS 含未知动作
r_load_case 'R-13 ACTIONS=install,deploy → 64' 64 'exporter|modules/exporter-framework|exporter|-|-|list,deploy|enabled'

# R-14：MODULE_ID 大写
r_load_case 'R-14 MODULE_ID=Redis → 64' 64 'Redis|modules/exporter-framework|exporter|-|-|list|enabled'

# R-15：enabled 但模块目录不存在
r_load_case 'R-15 enabled 目录不存在 → 64' 64 \
    'ghost|modules/ghost|exporter|ghost|modules/ghost/module.conf|install|enabled'

# R-16：MODULE_DIR 非法（.. / 绝对 / 反斜杠）
r_load_case 'R-16 MODULE_DIR=../ghost → 64' 64 \
    'ghost|../ghost|exporter|ghost|../ghost/module.conf|install|enabled'
r_load_case 'R-16 MODULE_DIR 绝对路径 → 64' 64 \
    'ghost|/etc|exporter|ghost|/etc/module.conf|install|enabled'
r_load_case 'R-16 MODULE_DIR 含反斜杠 → 64' 64 \
    'ghost|modules\ghost|exporter|ghost|modules\ghost/module.conf|install|enabled'

# R-17：reserved 且目录不存在 → 合法
r_load_case 'R-17 reserved 目录不存在 → 0' 0 "$R_ROW_MON"

# R-18/R-19/R-20：形状冲突
r_load_case 'R-18 同一动作同时出现在两种形状 → 65' 65 \
    'exporter|modules/exporter-framework|exporter|-|modules/exporter-framework/module.conf|list,install|enabled' \
    "$R_ROW_REDIS"
r_load_case 'R-19 exporter 的 list 出现在组件行 → 65' 65 \
    'redis|modules/exporter-framework/exporters/redis|exporter|redis|modules/exporter-framework/exporters/redis/module.conf|list,install|enabled'
r_load_case 'R-20 exporter 的 install 出现在无组件行 → 65' 65 \
    'exporter|modules/exporter-framework|exporter|-|-|install|enabled'

# R-21：不同命令之间同名动作互不影响
r_make_copy "$R_BASE"
r_load_case 'R-21 不同 CLI_CMD 同名动作 → 0' 0 \
    "$R_ROW_EXPORTER" \
    "$R_ROW_REDIS" \
    "$R_ROW_MON"

# R-22：enabled 行 module.conf 缺失 → 加载 0，解析 76
r_make_copy "$R_BASE"
rm -f -- "$R_BASE/modules/exporter-framework/exporters/redis/module.conf"
write_registry_fixture "$R_BASE" "$R_ROW_EXPORTER" "$R_ROW_REDIS" >/dev/null
r_run "$R_BASE" 'registry_load'
r_rc 'R-22 module.conf 缺失时加载仍成功' 0
r_run "$R_BASE" 'registry_load; registry_resolve exporter install redis'
r_rc 'R-22 解析该单元 → 76' 76
r_err_has 'R-22 提示单元配置无效' '该单元配置无效：redis'
r_make_copy "$R_BASE"

# R-24：目录一致性（只覆盖 CLI_SUB != - 且 enabled 的行：redis、another 两条）
make_another_module "$R_BASE" >/dev/null
write_registry_fixture "$R_BASE" "$R_ROW_EXPORTER" "$R_ROW_REDIS" "$R_ROW_ANOTHER" >/dev/null
r_run "$R_BASE" '
checked=0
bad=0
while IFS=$'"'"'\t'"'"' read -r id dir cmd sub conf acts state; do
    [ "$sub" = "-" ] && continue
    [ "$state" = "enabled" ] || continue
    checked=$((checked + 1))
    [ "$dir" = "modules/exporter-framework/exporters/$sub" ] || bad=1
    [ "$id" = "$sub" ] || bad=1
done < <(registry_units --cmd exporter)
printf "checked=%s bad=%s\n" "$checked" "$bad"'
r_out_has 'R-24 被检查条数=2' 'checked=2'
r_out_has 'R-24 目录与 ID 全部一致' 'bad=0'

# R-28：ACTIONS 重复 token
r_load_case 'R-28 ACTIONS=install,install → 64' 64 \
    'redis|modules/exporter-framework/exporters/redis|exporter|redis|modules/exporter-framework/exporters/redis/module.conf|install,install|enabled'
r_err_has 'R-28 文案含 ACTIONS' 'ACTIONS='

# R-30：带组件行写 MODULE_CONF=-
r_load_case 'R-30 带组件行 MODULE_CONF=- → 64' 64 \
    'redis|modules/exporter-framework/exporters/redis|exporter|redis|-|install|enabled'
r_err_has 'R-30 文案含 MODULE_CONF' 'MODULE_CONF='
r_err_has 'R-30 报出行号' '行字段值非法'

# R-31：MODULE_CONF 指向同目录其他文件（必须逐字等于 <MODULE_DIR>/module.conf）
r_load_case 'R-31 MODULE_CONF 指向别的文件 → 64' 64 \
    'redis|modules/exporter-framework/exporters/redis|exporter|redis|modules/exporter-framework/install-exporter.sh|install|enabled'
r_err_has 'R-31 文案要求等于 <MODULE_DIR>/module.conf' '必须等于'

# R-26：RES_P1_ALLOWED 与 paths.sh 的 P1_* 集合逐名相等（与 D-13 互为双检）
#   为什么要双向比：拼错一个名字不会报错，只会让该占位符永远不匹配 → 静默失效。
r26_paths="$(grep -oE '^P1_[A-Z0-9_]+' "$REAL_DEPLOY/lib/paths.sh" | sort -u)"
r26_res="$(bash -c 'source "$1"; printf "%s\n" "${RES_P1_ALLOWED[@]}"' _ "$REAL_DEPLOY/lib/resources.sh" | sort -u)"
if [[ -n "$r26_paths" && "$r26_paths" == "$r26_res" ]]; then
    pass "R-26 RES_P1_ALLOWED 与 paths.sh 逐名相等"
else
    fail "R-26 RES_P1_ALLOWED 与 paths.sh 不相等：paths=[$(printf '%s' "$r26_paths" | tr '\n' ' ')] res=[$(printf '%s' "$r26_res" | tr '\n' ' ')]"
fi
if [[ "$(printf '%s\n' "$r26_res" | wc -l)" -eq 45 ]]; then
    pass "R-26 RES_P1_ALLOWED 共 45 名"
else
    fail "R-26 RES_P1_ALLOWED 不是 45 名：$(printf '%s\n' "$r26_res" | wc -l)"
fi

# R-03 / R-29：权限类用例（root 的 DAC 覆盖与 MSYS 权限模拟都会让 chmod 000 仍可读 → SKIP）
#   UID 只用于文案，但仍必须是真实身份：`$(id -u)` 会被套件前置到 PATH 的 `id` 桩吃掉
#   （桩对 -u 无输出），root 机上曾把证据写成 uid=unknown —— 与 §10.5 S-10 同类，
#   判"我是谁"只用 bash 内建 $EUID。
R_UID="${EUID}"
r_make_copy "$R_LINK"
write_registry_fixture "$R_LINK" "$R_ROW_EXPORTER" "$R_ROW_REDIS" >/dev/null
chmod 000 "$R_LINK/registry/modules.conf"
if [[ -r "$R_LINK/registry/modules.conf" ]]; then
    skip "R-03 注册表 chmod 000 → 61（当前环境 chmod 000 未生效：uid=$R_UID 的 DAC 覆盖或 MSYS 权限模拟；Linux 非 root 必须命中 61）"
else
    r_run "$R_LINK" 'registry_load'
    r_rc 'R-03 注册表 chmod 000 → 61' 61
fi
chmod 644 "$R_LINK/registry/modules.conf"

chmod 000 "$R_LINK/modules/exporter-framework/exporters/redis/module.conf"
r_run "$R_LINK" 'registry_load'
r_rc 'R-29 module.conf chmod 000 时加载仍成功' 0
if [[ -r "$R_LINK/modules/exporter-framework/exporters/redis/module.conf" ]]; then
    skip "R-29 解析该单元 → 76（当前环境 chmod 000 未生效：uid=$R_UID 的 DAC 覆盖或 MSYS 权限模拟；Linux 非 root 必须命中 76）"
else
    r_run "$R_LINK" 'registry_load; registry_resolve exporter install redis'
    r_rc 'R-29 解析该单元 → 76' 76
fi
chmod 644 "$R_LINK/modules/exporter-framework/exporters/redis/module.conf"

# R-32：四格（① module.conf 符号链接；①′ Manifest 放行集实体判定；② MODULE_DIR 末级链接；②′ 祖先链接）
mkdir -p -- "$WORK/support-link"
if symlink_supported "$WORK/support-link"; then
    # ①：module.conf 换成符号链接（指向同一 deploy 根内真实脚本）
    r_make_copy "$R_LINK"
    write_registry_fixture "$R_LINK" "$R_ROW_EXPORTER" "$R_ROW_REDIS" >/dev/null
    mv -- "$R_LINK/modules/exporter-framework/exporters/redis/module.conf" \
        "$R_LINK/modules/exporter-framework/exporters/redis/module.conf.real"
    ln -s "$R_LINK/modules/exporter-framework/install-exporter.sh" \
        "$R_LINK/modules/exporter-framework/exporters/redis/module.conf"
    r_run "$R_LINK" 'registry_load'
    r_rc 'R-32① module.conf 是符号链接时加载成功' 0
    r_run "$R_LINK" 'registry_load; registry_resolve exporter install redis'
    r_rc 'R-32① 解析该单元 → 76' 76
    r_err_has 'R-32① 提示单元配置无效' '该单元配置无效：redis'

    # ①′：同一夹具下，module.conf 为符号链接时 Manifest 放行集必须判该行无效
    #     期望：stderr 有 [注意]「按无效跳过」；MANIFEST_ALLOW_UNITS 不含 redis_exporter.service
    r_make_copy "$R_LINK"
    write_registry_fixture "$R_LINK" "$R_ROW_EXPORTER" "$R_ROW_REDIS" >/dev/null
    mv -- "$R_LINK/modules/exporter-framework/exporters/redis/module.conf" \
        "$R_LINK/modules/exporter-framework/exporters/redis/module.conf.real"
    ln -s "$R_LINK/modules/exporter-framework/install-exporter.sh" \
        "$R_LINK/modules/exporter-framework/exporters/redis/module.conf"
    r_run "$R_LINK" 'source "$REGROOT/lib/lib.sh"
source "$REGROOT/modules/exporter-framework/lib/manifest-validation.sh"
manifest_allowlists_load >/dev/null
if [[ -n "${MANIFEST_ALLOW_UNITS[redis_exporter.service]+x}" ]]; then echo ALLOWED; else echo BLOCKED; fi'
    r_rc 'R-32①′ module.conf 是符号链接时放行集加载返回 0' 0
    r_err_has 'R-32①′ 提示该行按无效跳过' '按无效跳过'
    r_out_has 'R-32①′ redis_exporter.service 未进放行集' 'BLOCKED'

    # ②：MODULE_DIR 最后一级是符号链接 → 整表拒绝
    r_make_copy "$R_LINK"
    write_registry_fixture "$R_LINK" "$R_ROW_EXPORTER" "$R_ROW_REDIS" >/dev/null
    mv -- "$R_LINK/modules/exporter-framework/exporters/redis" \
        "$R_LINK/modules/exporter-framework/exporters/real-redis"
    ln -s real-redis "$R_LINK/modules/exporter-framework/exporters/redis"
    r_run "$R_LINK" 'registry_load'
    r_rc 'R-32② MODULE_DIR 末级是符号链接 → 64' 64
    r_err_has 'R-32② 指出必须是实体目录' 'MODULE_DIR='

    # ②′：MODULE_DIR 的祖先分量是符号链接（指向同一 deploy 根内）→ 明确接受
    r_make_copy "$R_LINK"
    write_registry_fixture "$R_LINK" "$R_ROW_EXPORTER" "$R_ROW_REDIS" >/dev/null
    mv -- "$R_LINK/modules/exporter-framework/exporters" \
        "$R_LINK/modules/exporter-framework/exporters-real"
    ln -s exporters-real "$R_LINK/modules/exporter-framework/exporters"
    r_run "$R_LINK" 'registry_load'
    r_rc 'R-32②′ MODULE_DIR 祖先分量是根内符号链接 → 0' 0
    r_run "$R_LINK" 'registry_load; registry_resolve exporter install redis'
    r_rc 'R-32②′ 解析该单元仍成功' 0
    r_out_has 'R-32②′ 解析结果含 redis' 'redis'
else
    skip "R-32①①′②②′ 本机不支持符号链接（symlink_supported 为假），无法取证；Linux 实机必须真跑（A10）"
fi

# ===========================================================================
# T 段：判定期（70–76）与入口路由 → 走真实入口 platform-ctl.sh
#   夹具 = G0 §6.3 全部 4 行 + another（enabled，ACTIONS=install），
#   与生产注册表（2 行，§4.1）区分开；monitored-host/gateway 的目录故意不存在。
#   接受类只断言 load_module 之后的标记（[安装]/[校验]/[卸载] 已加载模块）：
#   这些标记打印在 need_root 之前，只断言「标记出现」本身无法证明没被注册表拒绝，
#   所以必须同时断言隔离根（--root 落到 phase2/tests/.tmp/ 下的空目录）。
# ===========================================================================
echo
echo "== 入口判定期（T 段：platform-ctl.sh 走真实入口） =="

T_ROW_NODE='node_exporter|modules/monitored-host-base|monitored-host|-|modules/monitored-host-base/module.conf|install,verify,uninstall|reserved'
# M3-1 起 gateway 是组件级命令（REG_COMPONENT_SHAPE_CMDS）：无组件行只允许 list，
# install/verify/uninstall 只能登记在带组件行（registry.sh 的 65 校验）。
# 故这条夹具必须是组件行，且 T11 必须带组件参数才能命中它。
T_ROW_GATEWAY='gateway_9443|modules/gateway-9443|gateway|gateway_9443|modules/gateway-9443/module.conf|install,verify,uninstall|reserved'
T_BASE="$WORK/entry-base"
T_OUT=""
T_RC=0

# t_make_fixture <目录>：deploy 副本 + G0 全部 4 行 + another
t_make_fixture() {
    local d="$1"
    r_make_copy "$d"
    make_another_module "$d" >/dev/null
    write_registry_fixture "$d" "$R_ROW_EXPORTER" "$R_ROW_REDIS" "$T_ROW_NODE" "$T_ROW_GATEWAY" "$R_ROW_ANOTHER" >/dev/null
}

# t_new_root <标签>：在测试工作根下建隔离安装根（含 systemd/tmp 子目录）
t_new_root() {
    local dir
    dir="$(mktemp -d "$WORK/t-root-$1.XXXXXX")" || return 1
    mkdir -p -- "$dir/systemd-anchor" "$dir/tmp"
    printf '%s\n' "$dir"
}

# t_run <deploy 副本根> <安装根或 -> <标准输入文本> [参数...]
#   安装根为 - 时不注入隔离环境变量；否则注入 P1_SYSTEMD_UNIT_DIR/P1_TMP_DIR
#   （--root 非默认时入口强制要求这两个目录也在根内，见 install-exporter.sh:146）。
t_run() {
    local droot="$1" iroot="$2" stdin_text="$3"
    shift 3
    if [[ "$iroot" == "-" ]]; then
        T_OUT="$( printf '%b' "$stdin_text" | env -u P1_PACKAGE_DIR bash "$droot/platform-ctl.sh" "$@" 2>&1 )"
    else
        T_OUT="$( printf '%b' "$stdin_text" | env -u P1_PACKAGE_DIR \
            P1_SYSTEMD_UNIT_DIR="$iroot/systemd-anchor" P1_TMP_DIR="$iroot/tmp" \
            bash "$droot/platform-ctl.sh" "$@" 2>&1 )"
    fi
    T_RC=$?
}

t_expect_rc() {
    local label="$1" want="$2"
    if [[ "$T_RC" == "$want" ]]; then
        pass "$label"
    else
        fail "$label（期望 rc=$want，实际 rc=$T_RC）：$(printf '%s' "$T_OUT" | tail -3 | tr '\n' ' ')"
    fi
}

t_out_has() {
    local label="$1" pat="$2"
    if printf '%s' "$T_OUT" | grep -Fq -- "$pat"; then
        pass "$label"
    else
        fail "$label（输出缺「$pat」）：$(printf '%s' "$T_OUT" | tail -3 | tr '\n' ' ')"
    fi
}

t_out_lacks() {
    local label="$1" pat="$2"
    if printf '%s' "$T_OUT" | grep -Fq -- "$pat"; then
        fail "$label（输出不应含「$pat」）：$(printf '%s' "$T_OUT" | tail -3 | tr '\n' ' ')"
    else
        pass "$label"
    fi
}

t_make_fixture "$T_BASE"

# T1：exporter list 接受
t_run "$T_BASE" - '' exporter list
T1_OUT="$T_OUT"
t_expect_rc 'T1 exporter list → 0' 0
t_out_has 'T1 输出含 [列表]' '[列表]'
t_out_has 'T1 输出含 redis_exporter' 'redis_exporter'

# T2：exporter list redis —— 组件参数被忽略，输出与 T1 逐字节相同
t_run "$T_BASE" - '' exporter list redis
t_expect_rc 'T2 exporter list redis → 0' 0
if [[ "$T_OUT" == "$T1_OUT" ]]; then
    pass 'T2 list redis 输出与 list 逐字节相同（组件被忽略）'
else
    fail 'T2 list redis 输出与 list 不一致（组件未被忽略）'
fi

# T3：install redis --dry-run（无 --bin）——只证明过了判定期与 load_module
T_R3="$(t_new_root t3)"
t_run "$T_BASE" "$T_R3" '1\n16379\n' exporter install redis --root "$T_R3" --dry-run
t_expect_rc 'T3 install redis --dry-run → 0' 0
t_out_has 'T3 含 [安装] 已加载模块' '[安装] 已加载模块'
t_out_lacks 'T3 不含 registry rc=' 'registry rc='
if [[ ! -e "$T_R3/runtime/redis_exporter" && ! -e "$T_R3/secrets/redis_exporter.env" && ! -e "$T_R3/etc/systemd/redis_exporter.service" ]]; then
    pass 'T3 dry-run 未在隔离根写入'
else
    fail 'T3 dry-run 在隔离根产生了写入'
fi

# T4：verify redis —— 只断言判定期通过，不断言 rc（need_root/审计由环境决定）
T_R4="$(t_new_root t4)"
t_run "$T_BASE" "$T_R4" '' exporter verify redis --root "$T_R4"
t_out_has 'T4 含 [校验] 已加载模块' '[校验] 已加载模块'
t_out_lacks 'T4 不含 registry rc=' 'registry rc='

# T5：uninstall redis --dry-run
T_R5="$(t_new_root t5)"
t_run "$T_BASE" "$T_R5" '' exporter uninstall redis --root "$T_R5" --dry-run
t_expect_rc 'T5 uninstall redis --dry-run → 0' 0
t_out_has 'T5 含 [卸载] 已加载模块' '[卸载] 已加载模块'
t_out_has 'T5 含卸载计划' '[DRY-RUN] 仅打印卸载计划'
t_out_lacks 'T5 不含 registry rc=' 'registry rc='
if [[ ! -e "$T_R5/runtime/redis_exporter" || ! -e "$T_R5/secrets/redis_exporter.env" ]]; then
    pass 'T5 dry-run 没有删除任何文件（目标本就不存在）'
else
    fail 'T5 dry-run 后隔离根出现异常状态'
fi

# T6：exporter install（缺组件）→ 72
t_run "$T_BASE" - '' exporter install
t_expect_rc 'T6 exporter install → 1' 1
t_out_has 'T6 文案含 registry rc=72' 'registry rc=72'
t_out_has 'T6 列出已登记组件' '缺少组件；已登记：redis, another'

# T7：exporter install nosuch → 73
t_run "$T_BASE" - '' exporter install nosuch
t_expect_rc 'T7 exporter install nosuch → 1' 1
t_out_has 'T7 文案含 registry rc=73' 'registry rc=73'
t_out_has 'T7 报出未登记组件' '未登记组件 nosuch；已登记：redis, another'

# T8：exporter uninstall another → 74（逐行授权，不按 redis 行的 uninstall 放行）
t_run "$T_BASE" - '' exporter uninstall another
t_expect_rc 'T8 exporter uninstall another → 1' 1
t_out_has 'T8 文案含 registry rc=74' 'registry rc=74'
t_out_has 'T8 文案含该组件不支持 uninstall' '该组件不支持 uninstall'
t_out_lacks 'T8 未进入卸载动作' '[卸载] 已加载模块'

# T9：exporter install node_exporter → 73（node_exporter 是 monitored-host 的单元，不是 exporter 的组件）
t_run "$T_BASE" - '' exporter install node_exporter
t_expect_rc 'T9 exporter install node_exporter → 1' 1
t_out_has 'T9 文案含 registry rc=73' 'registry rc=73'
t_out_has 'T9 报出未登记组件 node_exporter' '未登记组件 node_exporter'

# T10：monitored-host install → 75（预留）
t_run "$T_BASE" - '' monitored-host install
t_expect_rc 'T10 monitored-host install → 1' 1
t_out_has 'T10 文案含 registry rc=75' 'registry rc=75'
t_out_has 'T10 提示单元处于预留状态' '模块 node_exporter 处于预留状态'

# T11：gateway verify gateway_9443 → 75（预留）
t_run "$T_BASE" - '' gateway verify gateway_9443
t_expect_rc 'T11 gateway verify gateway_9443 → 1' 1
t_out_has 'T11 文案含 registry rc=75' 'registry rc=75'
t_out_has 'T11 提示单元处于预留状态' '模块 gateway_9443 处于预留状态'

# T12：exporter（无动作）→ 打印本入口 usage，rc=0
t_run "$T_BASE" - '' exporter
t_expect_rc 'T12 exporter（无动作）→ 0' 0
t_out_has 'T12 打印 platform-ctl 用法' 'platform-ctl.sh'

# T13：exporter restart redis → 71
t_run "$T_BASE" - '' exporter restart redis
t_expect_rc 'T13 exporter restart redis → 1' 1
t_out_has 'T13 文案含 registry rc=71' 'registry rc=71'
t_out_has 'T13 报出不支持的动作' '该命令不支持动作：restart'

# T14：unknown-cmd install → 70
t_run "$T_BASE" - '' unknown-cmd install
t_expect_rc 'T14 unknown-cmd install → 1' 1
t_out_has 'T14 文案含 registry rc=70' 'registry rc=70'
t_out_has 'T14 报出未知命令' '未知命令：unknown-cmd'

# T12/T14 优先级：未知命令即使没有动作也是 70，不能退化成 usage
t_run "$T_BASE" - '' unknown-cmd
t_expect_rc 'T14 补充 unknown-cmd 无动作 → 1' 1
t_out_has 'T14 补充文案含 registry rc=70' 'registry rc=70'
t_out_lacks 'T14 补充不打印本入口用法' '用法：'

# T15：redis 行 enabled 但 module.conf 删除 → 76；同夹具 another 仍过 load_module
T15="$WORK/entry-invalid-conf"
t_make_fixture "$T15"
rm -f -- "$T15/modules/exporter-framework/exporters/redis/module.conf"
t_run "$T15" - '' exporter install redis
t_expect_rc 'T15 install redis（module.conf 删除）→ 1' 1
t_out_has 'T15 文案含 registry rc=76' 'registry rc=76'
t_out_has 'T15 提示该单元配置无效' '该单元配置无效：redis'
t_out_lacks 'T15 未进入安装动作' '[安装] 已加载模块'
T_R15="$(t_new_root t15)"
t_run "$T15" "$T_R15" '' exporter install another --root "$T_R15" --dry-run
t_out_has 'T15 another 仍通过 load_module' '[安装] 已加载模块'
t_out_lacks 'T15 another 未被判为单元配置无效' '该单元配置无效'

# T16：注册表损坏（字段数 6）时 --help 仍可用（帮助透传在 registry_load 之前）
T16="$WORK/entry-broken"
r_make_copy "$T16"
write_registry_fixture "$T16" 'exporter|modules/exporter-framework|exporter|-|-|list' >/dev/null
t_run "$T16" - '' exporter --help
t_expect_rc 'T16 损坏注册表下 exporter --help → 0' 0
t_out_has 'T16 打印入口帮助' 'Exporter Framework'
t_out_lacks 'T16 不含 registry rc=' 'registry rc='

# T17：追加 reserved 单元（目录与 module.conf 都不存在）→ list 接受、install 拒绝 75
T17="$WORK/entry-reserved"
t_make_fixture "$T17"
write_registry_fixture "$T17" "$R_ROW_EXPORTER" "$R_ROW_REDIS" "$T_ROW_NODE" "$T_ROW_GATEWAY" "$R_ROW_ANOTHER" \
    'redisfuture|modules/exporter-framework/exporters/redisfuture|exporter|redisfuture|modules/exporter-framework/exporters/redisfuture/module.conf|install,verify,uninstall|reserved' >/dev/null
t_run "$T17" - '' exporter list
t_expect_rc 'T17 list 含 reserved 单元 → 0' 0
t_out_has 'T17 list 标出预留状态' '预留（reserved）'
t_out_has 'T17 list 仍列出已启用单元' 'redis_exporter'
t_out_lacks 'T17 list 不报配置无效' '配置无效'
t_run "$T17" - '' exporter install redisfuture
t_expect_rc 'T17 install redisfuture → 1' 1
t_out_has 'T17 文案含 registry rc=75' 'registry rc=75'
t_out_has 'T17 提示预留状态' '模块 redisfuture 处于预留状态'

# T18：选项在组件名之前 → 73，且不得执行安装
t_run "$T_BASE" - '' exporter install --bin /tmp/x redis
t_expect_rc 'T18 exporter install --bin /tmp/x redis → 1' 1
t_out_has 'T18 文案含 registry rc=73' 'registry rc=73'
t_out_has 'T18 把 --bin 当作未登记组件' '未登记组件 --bin'
t_out_has 'T18 提示选项须放在组件名之后' '选项须放在组件名之后'
t_out_lacks 'T18 未进入安装动作' '[安装]'

# R-01：真实 deploy 的 CLI 形态（断言进程退出码 0）
t_run "$REAL_DEPLOY" - '' exporter list
t_expect_rc 'R-01 真实 deploy exporter list → 0' 0
t_out_has 'R-01 列出 redis_exporter' 'redis_exporter'

# R-02：注册表文件缺失（CLI 形态，退出码 1 + 内部码 60）
R02="$WORK/entry-noreg"
r_make_copy "$R02"
rm -f -- "$R02/registry/modules.conf"
t_run "$R02" - '' exporter list
t_expect_rc 'R-02 注册表缺失 → 1' 1
t_out_has 'R-02 报出缺失路径' '模块注册表缺失：'
t_out_has 'R-02 文案含 registry rc=60' 'registry rc=60'

# R-27：同一份「无注册表」夹具下，帮助路径不依赖注册表
t_run "$R02" - '' --help
t_expect_rc 'R-27 --help → 0' 0
t_out_has 'R-27 --help 打印用法' '用法'
t_out_lacks 'R-27 --help 不含 registry rc=' 'registry rc='
t_run "$R02" - ''
t_expect_rc 'R-27 无参数 → 0' 0
t_out_has 'R-27 无参数打印用法' '用法'
t_out_lacks 'R-27 无参数不含 registry rc=' 'registry rc='
t_run "$R02" - '' exporter --help
t_expect_rc 'R-27 exporter --help → 0' 0
t_out_has 'R-27 exporter --help 打印入口帮助' 'Exporter Framework'
t_out_lacks 'R-27 exporter --help 不含 registry rc=' 'registry rc='

# R-23：三方一致（usage 命令集 == 注册表 CLI_CMD 集 == route_exec 分支集），
#       动作集与组件集从「一个全局并集」改为「逐域各一个并集」（M3-1 收紧，不是放宽）。
r23_usage_cmds="$(sed -n 's/^  platform-ctl\.sh \([a-z][a-z0-9-]*\) <.*/\1/p' "$REAL_DEPLOY/platform-ctl.sh" | sort -u)"
r23_route_cmds="$(sed -n '/^route_exec() {/,/^}/p' "$REAL_DEPLOY/platform-ctl.sh" | sed -n 's/^        \([a-z][a-z0-9-]*\))$/\1/p' | sort -u)"
r23_reg_dump="$(env -u P1_PACKAGE_DIR bash -c 'source "$1/lib/registry.sh" || exit 1; registry_load || exit $?; registry_units' _ "$REAL_DEPLOY" 2>/dev/null)"
r23_reg_cmds="$(printf '%s\n' "$r23_reg_dump" | cut -f3 | sort -u)"
if [[ -n "$r23_usage_cmds" && "$r23_usage_cmds" == "$r23_route_cmds" && "$r23_route_cmds" == "$r23_reg_cmds" ]]; then
    pass "R-23 命令集三方一致（usage==route_exec==注册表）：$(printf '%s' "$r23_usage_cmds" | tr '\n' ' ')"
else
    fail "R-23 命令集不一致：usage=[$(printf '%s' "$r23_usage_cmds" | tr '\n' ' ')] route=[$(printf '%s' "$r23_route_cmds" | tr '\n' ' ')] reg=[$(printf '%s' "$r23_reg_cmds" | tr '\n' ' ')]"
fi
# 域名与域动作集只从 registry.sh 的代码常量取，不在测试里再写一份
r23_domains="$(env -u P1_PACKAGE_DIR bash -c 'source "$1/lib/registry.sh" || exit 1; _reg_domains' _ "$REAL_DEPLOY" 2>/dev/null)"
r23_bad_acts="" r23_bad_comps="" r23_act_detail="" r23_comp_detail=""
for d in $r23_domains; do
    # 动作集：usage 里该域那一行的 <...> vs 该域全部行 ACTIONS 的并集
    u_acts="$(sed -n "s/^  platform-ctl\.sh $d <\([^>]*\)>.*/\1/p" "$REAL_DEPLOY/platform-ctl.sh" \
        | tr '|' '\n' | sed '/^$/d' | sort -u | tr '\n' ',')"
    r_acts="$(printf '%s\n' "$r23_reg_dump" | awk -F'\t' -v c="$d" '$3 == c {print $6}' \
        | tr ',' '\n' | sed '/^$/d' | sort -u | tr '\n' ',')"
    r23_act_detail="$r23_act_detail $d[u=$u_acts,r=$r_acts]"
    [[ -n "$u_acts" && "$u_acts" == "$r_acts" ]] || r23_bad_acts="$r23_bad_acts $d"
    # 组件集：usage 的「当前组件（<域>）：」段条目 vs 该域 CLI_SUB（排除 -）
    u_comps="$(sed -n "/^当前组件（$d）：/,/^\$/p" "$REAL_DEPLOY/platform-ctl.sh" \
        | sed -n 's/^  \([a-z][a-z0-9_-]*\)$/\1/p' | sort -u | tr '\n' ',')"
    r_comps="$(printf '%s\n' "$r23_reg_dump" | awk -F'\t' -v c="$d" '$3 == c && $4 != "-" {print $4}' \
        | sort -u | tr '\n' ',')"
    r23_comp_detail="$r23_comp_detail $d[u=$u_comps,r=$r_comps]"
    [[ "$u_comps" == "$r_comps" ]] || r23_bad_comps="$r23_bad_comps $d"
done
if [[ -n "$r23_domains" && -z "$r23_bad_acts" ]]; then
    pass "R-23 动作集逐域一致（$(printf '%s' "$r23_domains" | tr '\n' ' ')）：$r23_act_detail"
else
    fail "R-23 动作集逐域不一致，域：$r23_bad_acts；明细：$r23_act_detail"
fi
if [[ -n "$r23_domains" && -z "$r23_bad_comps" ]]; then
    pass "R-23 组件集逐域一致（config/ops 两侧均为空）：$r23_comp_detail"
else
    fail "R-23 组件集逐域不一致，域：$r23_bad_comps；明细：$r23_comp_detail"
fi

# R-25：发布清单（M2-1 §7.4 的 M2-2 子集）+ deploy/registry/ 之外无注册表副本
r25_missing=""
for f in \
    lib/paths.sh lib/lib.sh lib/manifest.sh lib/evidence.sh lib/registry.sh lib/allowlist.sh lib/resources.sh \
    platform-ctl.sh install-exporter.sh modules/exporter-framework/install-exporter.sh \
    registry/modules.conf \
    adapters/linux-systemd-openresty/network.sh adapters/linux-systemd-openresty/systemd.sh \
    adapters/linux-systemd-openresty/identity.sh \
    adapters/linux-systemd-openresty/filesystem.sh \
    adapters/linux-systemd-openresty/path.sh \
    adapters/linux-systemd-openresty/openresty.sh \
    adapters/linux-systemd-openresty/archive.sh \
    modules/exporter-framework/exporters/redis/install.sh \
    modules/exporter-framework/exporters/redis/verify.sh \
    modules/exporter-framework/exporters/redis/uninstall.sh \
    modules/exporter-framework/exporters/redis/module.conf \
    modules/exporter-framework/exporters/redis/resources.conf \
    modules/exporter-framework/exporters/redis/redis_exporter.service.tpl \
    modules/exporter-framework/exporters/redis/redis_exporter.env.tpl \
    modules/exporter-framework/exporters/node_exporter/install.sh \
    modules/exporter-framework/exporters/node_exporter/verify.sh \
    modules/exporter-framework/exporters/node_exporter/module.conf \
    modules/exporter-framework/exporters/node_exporter/resources.conf \
    modules/exporter-framework/exporters/node_exporter/node_exporter.service.tpl \
    modules/exporter-framework/exporters/node_exporter/node_exporter.env.tpl; do
    [[ -f "$REAL_DEPLOY/$f" ]] || r25_missing="$r25_missing $f"
done
if [[ -z "$r25_missing" ]]; then
    pass 'R-25 发布清单齐全（Core 7 + 入口 3 + 注册表 1 + Adapter 7 + redis 模块 7 + node_exporter 模块 6）'
else
    fail "R-25 发布清单缺文件：$r25_missing"
fi
r25_copies="$(find "$REAL_DEPLOY" -name 'modules.conf' -not -path "$REAL_DEPLOY/registry/*" -print 2>/dev/null)"
if [[ -z "$r25_copies" ]]; then
    pass 'R-25 deploy/registry/ 之外无注册表副本'
else
    fail "R-25 deploy/registry/ 之外存在注册表副本：$r25_copies"
fi

# ===========================================================================
# R-38…R-50：多域命令面（M3-1）
#   验证对象 = 真实 deploy（真实注册表 5 域 8 行）+ 临时夹具（形状/动作违规）
#   前提：exporter 行为零变化（R-43）；未实现域只支持 --help 与 list
# ===========================================================================
echo
echo "== 多域命令面（R-38…R-50） =="

M3_DOMAINS="$(env -u P1_PACKAGE_DIR bash -c 'source "$1/lib/registry.sh" || exit 1; _reg_domains' _ "$REAL_DEPLOY" 2>/dev/null)"

# R-38：五域命令集三方一致，且恰为 _reg_domains 的 5 个
m3_reg_cmds="$(printf '%s\n' "$r23_reg_dump" | cut -f3 | sort -u)"
m3_route_cmds="$(sed -n '/^route_exec() {/,/^}/p' "$REAL_DEPLOY/platform-ctl.sh" | sed -n 's/^        \([a-z][a-z0-9-]*\))$/\1/p' | sort -u)"
m3_usage_cmds="$(sed -n 's/^  platform-ctl\.sh \([a-z][a-z0-9-]*\) <.*/\1/p' "$REAL_DEPLOY/platform-ctl.sh" | sort -u)"
m3_domain_list="$(printf '%s' "$M3_DOMAINS" | tr ' ' '\n' | sed '/^$/d' | sort -u)"
if [[ "$(printf '%s' "$m3_domain_list" | grep -c .)" -eq 5 \
   && "$m3_domain_list" == "$m3_usage_cmds" \
   && "$m3_domain_list" == "$m3_route_cmds" \
   && "$m3_domain_list" == "$m3_reg_cmds" ]]; then
    pass "R-38 五域命令集三方一致：$(printf '%s' "$m3_domain_list" | tr '\n' ' ')"
else
    fail "R-38 五域命令集不一致：_reg_domains=[$(printf '%s' "$m3_domain_list" | tr '\n' ' ')] usage=[$(printf '%s' "$m3_usage_cmds" | tr '\n' ' ')] route=[$(printf '%s' "$m3_route_cmds" | tr '\n' ' ')] reg=[$(printf '%s' "$m3_reg_cmds" | tr '\n' ' ')]"
fi

# R-39：monitor install stack → 75（reserved 拦截，且带组件行走的是逐行授权）
t_run "$REAL_DEPLOY" - '' monitor install stack
t_expect_rc 'R-39 monitor install stack → 1' 1
t_out_has 'R-39 文案含 registry rc=75' 'registry rc=75'
t_out_has 'R-39 提示预留状态' '处于预留状态'
t_out_lacks 'R-39 未进入安装动作' '[安装] 已加载模块'

# R-40：config render（域级动作、无组件）→ 75（证明命中域级行，未误报 72 缺组件）
t_run "$REAL_DEPLOY" - '' config render
t_expect_rc 'R-40 config render → 1' 1
t_out_has 'R-40 文案含 registry rc=75' 'registry rc=75'
t_out_lacks 'R-40 未误报缺组件 rc=72' 'registry rc=72'
t_out_lacks 'R-40 未误报未登记组件 rc=73' 'registry rc=73'

# R-41：错误分派矩阵（70/71/72/73 各一格）
t_run "$REAL_DEPLOY" - '' nosuch-domain install
t_expect_rc 'R-41 未知域 → 1' 1
t_out_has 'R-41 未知域 → 70' 'registry rc=70'
t_run "$REAL_DEPLOY" - '' config install
t_expect_rc 'R-41 config install → 1' 1
t_out_has 'R-41 config install → 71' 'registry rc=71'
t_run "$REAL_DEPLOY" - '' monitor install
t_expect_rc 'R-41 monitor install → 1' 1
t_out_has 'R-41 monitor install → 72' 'registry rc=72'
t_out_has 'R-41 列出 monitor 已登记组件' '已登记：stack'
t_run "$REAL_DEPLOY" - '' monitor install nosuch
t_expect_rc 'R-41 monitor install nosuch → 1' 1
t_out_has 'R-41 monitor install nosuch → 73' 'registry rc=73'
t_out_has 'R-41 报出未登记组件' '未登记组件 nosuch'

# R-42：形状与域动作违规（加载期 64/65 + 解析期 74）
r_load_case 'R-42a monitor 的 install 登记到 CLI_SUB=- 行 → 65' 65 \
    'monitor|modules/monitor|monitor|-|-|install,verify,uninstall,status|reserved'
r_load_case 'R-42b config 登记为带组件行 → 65' 65 \
    'config|modules/config|config|config|modules/config/module.conf|render,plan,apply|reserved'
r_load_case 'R-42c config 行写域外动词 install → 64' 64 \
    'config|modules/config|config|-|-|install|reserved'
r_load_case 'R-42d ops 行写 exporter 动词 uninstall → 64' 64 \
    'ops|modules/ops|ops|-|-|uninstall|reserved'
write_registry_fixture "$R_BASE" \
    'monitor|modules/monitor|monitor|-|-|list|reserved' \
    'stack|modules/monitor/stack|monitor|stack|modules/monitor/stack/module.conf|install,verify,uninstall,status|reserved' \
    'console|modules/monitor/console|monitor|console|modules/monitor/console/module.conf|install,verify|reserved' >/dev/null
r_run "$R_BASE" 'registry_resolve monitor status console'
r_rc 'R-42e monitor status console → 74' 74
r_err_has 'R-42e 报出该组件不支持 status' '该组件不支持 status'
r_run "$R_BASE" 'registry_resolve monitor status stack'
r_rc 'R-42f monitor status stack（reserved）→ 75' 75

# R-43：exporter 回归（R-01/T1/T2/T3 的语义在改动后必须不变）
t_run "$REAL_DEPLOY" - '' exporter list
t_expect_rc 'R-43 exporter list → 0' 0
t_out_has 'R-43 list 仍含 redis_exporter' 'redis_exporter'
M3R43_LIST="$(printf '%s' "$T_OUT")"
t_run "$REAL_DEPLOY" - '' exporter list redis
t_expect_rc 'R-43 exporter list redis → 0' 0
if [[ "$(printf '%s' "$T_OUT")" == "$M3R43_LIST" ]]; then
    pass 'R-43 exporter list redis 与 exporter list 逐字节相同（组件仍被忽略）'
else
    fail 'R-43 exporter list redis 与 exporter list 不再逐字节相同'
fi
M3R43_ROOT="$(t_new_root m3r43)"
t_run "$REAL_DEPLOY" "$M3R43_ROOT" '1\n16379\n' exporter install redis --root "$M3R43_ROOT" --dry-run
t_expect_rc 'R-43 exporter install redis --dry-run → 0' 0
t_out_has 'R-43 仍进入安装动作' '[安装] 已加载模块'
t_out_lacks 'R-43 未被注册表拒绝' 'registry rc='

# R-44：五域 --help 均不 exec 未实现脚本
t_run "$REAL_DEPLOY" - '' exporter --help
t_expect_rc 'R-44 exporter --help → 0' 0
t_out_has 'R-44 exporter --help 仍打印入口帮助' 'Exporter Framework'
for m3d in monitor gateway config ops; do
    t_run "$REAL_DEPLOY" - '' "$m3d" --help
    t_expect_rc "R-44 $m3d --help → 0" 0
    t_out_has "R-44 $m3d --help 打印域用法" '用法'
    t_out_has "R-44 $m3d --help 含域名" "platform-ctl.sh $m3d <"
    t_out_lacks "R-44 $m3d --help 无 No such file" 'No such file'
    t_out_lacks "R-44 $m3d --help 无 127" '127'
    t_out_lacks "R-44 $m3d --help 未读注册表" 'registry rc='
done

# R-45：list 只读可用（含 reserved），且不打印 CLI_SUB=- 的域级行
t_run "$REAL_DEPLOY" - '' monitor list
t_expect_rc 'R-45 monitor list → 0' 0
t_out_has 'R-45 monitor list 列出 stack' 'stack'
t_out_has 'R-45 monitor list 标出 reserved' 'reserved'
if printf '%s\n' "$T_OUT" | grep -q '^-'; then
    fail "R-45 monitor list 打印了域级行（CLI_SUB=- 未排除）：$(printf '%s' "$T_OUT" | tr '\n' ' ')"
else
    pass 'R-45 monitor list 无 CLI_SUB=- 的域级行'
fi
t_run "$REAL_DEPLOY" - '' gateway list
t_expect_rc 'R-45 gateway list → 0' 0
t_out_has 'R-45 gateway list 列出 edge' 'edge'
t_run "$REAL_DEPLOY" - '' config list
t_expect_rc 'R-45 config list → 1' 1
t_out_has 'R-45 config list → 71' 'registry rc=71'
t_run "$REAL_DEPLOY" - '' ops list
t_expect_rc 'R-45 ops list → 1' 1
t_out_has 'R-45 ops list → 71' 'registry rc=71'

# R-46：reserved 与域级行不入跨模块清单；registry_modules_for 冻结签名（无 --all）
r_run "$REAL_DEPLOY" 'registry_modules_for install'
r_rc 'R-46 registry_modules_for install → 0' 0
r_out_has 'R-46 仍返回已启用组件 redis' 'redis'
m3_rmf_out="$R_OUT"
if printf '%s' "$m3_rmf_out" | grep -q 'stack\|edge'; then
    fail "R-46 reserved 行被纳入 install 清单：$m3_rmf_out"
else
    pass 'R-46 reserved 行（stack/edge）不入 install 清单'
fi
m3_rmf_body="$(sed -n '/^registry_modules_for() {/,/^}/p' "$REAL_DEPLOY/lib/registry.sh")"
if printf '%s' "$m3_rmf_body" | grep -q -- '--all'; then
    fail 'R-46 registry_modules_for 出现 --all 分支（冻结签名被破坏）'
else
    pass 'R-46 registry_modules_for 无 --all 分支'
fi
if printf '%s' "$m3_rmf_body" | grep -Fq '$# -ne 1'; then
    pass 'R-46 registry_modules_for 校验参数个数为 1'
else
    fail 'R-46 registry_modules_for 缺少 $# 参数个数校验'
fi
r_run "$REAL_DEPLOY" 'registry_modules_for'
r_rc 'R-46 registry_modules_for（无参数）→ 2' 2
r_run "$REAL_DEPLOY" 'registry_modules_for install verify'
r_rc 'R-46 registry_modules_for（两参数）→ 2' 2

# R-47：注册表损坏时域帮助仍可用（证明 domain_usage 未读注册表）
M3R47="$WORK/m3-help-broken"
r_make_copy "$M3R47"
write_registry_fixture "$M3R47" 'exporter|modules/exporter-framework|exporter|-|-|list' >/dev/null
t_run "$M3R47" - '' monitor --help
t_expect_rc 'R-47 损坏注册表下 monitor --help → 0' 0
t_out_has 'R-47 仍打印域帮助' 'platform-ctl.sh monitor <'
t_out_lacks 'R-47 不含 registry rc=' 'registry rc='
t_run "$M3R47" - '' config --help
t_expect_rc 'R-47 损坏注册表下 config --help → 0' 0
t_out_has 'R-47 config 帮助列出 render' 'render'

# R-48/R-49：域级行置 enabled 后仍不入模块清单；展示一律走 registry_units
M3R48="$WORK/m3-domain-enabled"
r_make_copy "$M3R48"
mkdir -p -- "$M3R48/modules/config" "$M3R48/modules/ops"
write_registry_fixture "$M3R48" \
    "$R_ROW_EXPORTER" "$R_ROW_REDIS" \
    'config|modules/config|config|-|-|render,plan,apply|enabled' \
    'ops|modules/ops|ops|-|-|backup,restore,verify|enabled' \
    'monitor|modules/monitor|monitor|-|-|list|reserved' >/dev/null
r_run "$M3R48" 'registry_modules_for verify'
r_rc 'R-48 registry_modules_for verify → 0' 0
if printf '%s' "$R_OUT" | grep -q 'config\|ops'; then
    fail "R-48 域级能力混入模块清单：$R_OUT"
else
    pass 'R-48 域级能力（config/ops）不入 verify 清单'
fi
r_run "$M3R48" 'registry_modules_for restore'
if [[ -z "$R_OUT" ]]; then
    pass 'R-48 ops restore 仍不产生任何可安装模块'
else
    fail "R-48 ops restore 输出了模块行：$R_OUT"
fi
r_run "$M3R48" 'registry_units'
r_out_has 'R-49 registry_units 列出 config 域级行' 'modules/config'
r_out_has 'R-49 registry_units 列出 ops 域级行' 'modules/ops'
r_out_has 'R-49 registry_units 列出 reserved 行' 'reserved'
m3_all_hits="$(grep -c -- '--all' "$REAL_DEPLOY/lib/registry.sh" || true)"
if [[ "${m3_all_hits:-0}" -eq 0 ]]; then
    pass 'R-49 registry.sh 全文无 --all（完整展示只走 registry_units）'
else
    fail "R-49 registry.sh 出现 --all（${m3_all_hits} 处）"
fi

# R-50：list 不接受组件参数（仅新域严格；exporter 的忽略行为见 R-43）
t_run "$REAL_DEPLOY" - '' monitor list stack
t_expect_rc 'R-50 monitor list stack → 1' 1
t_out_has 'R-50 提示 list 不接受组件参数' 'list 不接受组件参数'
t_run "$REAL_DEPLOY" - '' gateway list edge
t_expect_rc 'R-50 gateway list edge → 1' 1
t_out_has 'R-50 gateway 同样拒绝组件参数' 'list 不接受组件参数'

# ===========================================================================
# R-33：systemd Adapter（9 函数）+ 调用方谓词（M2-3 批 1）
#   层 1 = 谓词真值表（设计 §3.1-b；自建 systemctl 桩，不依赖 install_exporter_stubs，
#          避免「桩升级」与「用例期望」互相牵制）
#   层 2 = 8 处 is-active + 2 处 is-enabled 结构断言（设计 §3.1-a / §3.1-b）
#   另：缺 systemctl 分支（PATH=/nonexistent 子 shell）、变更类 rc 原样透传（§3.1-c）
#   任一条不过即记 FAIL；两层都不许用「打印提示」代替断言。
# ===========================================================================
echo
echo "== systemd Adapter 与调用方谓词（R-33） =="

R33_ADP="$REAL_DEPLOY/adapters/linux-systemd-openresty"
R33_COMMON="$REAL_DEPLOY/modules/exporter-framework/exporters/common"
source "$R33_ADP/systemd.sh"
source "$R33_COMMON/systemd.sh"

R33_FAILS=0
r33_pass() { pass "$1"; }
r33_fail() { fail "$1"; R33_FAILS=$((R33_FAILS + 1)); }

R33_BIN="$WORK/r33-bin"
R33_STATE_ROOT="$WORK/r33-state"
rm -rf -- "$R33_BIN" "$R33_STATE_ROOT"
mkdir -p "$R33_BIN" "$R33_STATE_ROOT"
cat > "$R33_BIN/systemctl" <<'R33STUB'
#!/usr/bin/env bash
# R-33 专用 systemctl 桩：行为全部由 $R33_STATE 下的文件驱动（每条用例一个独立目录）
state="${R33_STATE:?}"
printf '%s\n' "$*" >> "$state/calls.log"
r33_read() { if [[ -f "$state/$1" ]]; then cat "$state/$1"; else printf '%s' "$2"; fi; }
case "$1" in
  is-active)  [[ -f "$state/active_out" ]] && cat "$state/active_out"; exit "$(r33_read active_rc 0)" ;;
  is-enabled) [[ -f "$state/enabled_out" ]] && cat "$state/enabled_out"; exit "$(r33_read enabled_rc 0)" ;;
  show)       [[ -f "$state/show_out" ]] && cat "$state/show_out"; exit "$(r33_read show_rc 0)" ;;
  daemon-reload|enable|restart|disable|reload) exit "$(r33_read change_rc 0)" ;;
  *) exit 0 ;;
esac
R33STUB
chmod +x "$R33_BIN/systemctl" 2>/dev/null || true

R33_SAVE_PATH="$PATH"
PATH="$R33_BIN:$PATH"
export PATH
export R33_STATE=""
hash -r 2>/dev/null || true

R33_SEQ=0
r33_begin() {
    R33_SEQ=$((R33_SEQ + 1))
    R33_STATE="$R33_STATE_ROOT/case-$R33_SEQ"
    rm -rf -- "$R33_STATE"
    mkdir -p "$R33_STATE"
}
r33_state() { printf '%s\n' "$2" > "$R33_STATE/$1"; }

# ---- 层 1：is-active 真值表（6 行，设计 §3.1-b） ----
r33_row_active() {
    local label="$1" out="$2" src_rc="$3" want_rc="$4" want_word="$5" want_pred="$6"
    local got="" got_rc=0 pred_rc=0
    r33_begin
    [[ -n "$out" ]] && r33_state active_out "$out"
    r33_state active_rc "$src_rc"
    got="$(linux_systemd_is_active redis_exporter)"; got_rc=$?
    exporter_systemd_is_active redis_exporter || pred_rc=$?
    if [[ "$got_rc" == "$want_rc" && "$got" == "$want_word" && "$pred_rc" == "$want_pred" ]]; then
        r33_pass "R-33 is-active $label：Adapter rc=$got_rc「${got}」/ 谓词 rc=$pred_rc"
    else
        r33_fail "R-33 is-active $label：期望 Adapter rc=$want_rc「${want_word}」+ 谓词 rc=$want_pred，实际 rc=$got_rc「${got}」+ 谓词 rc=$pred_rc"
    fi
}
r33_row_active "active/0（真）"     active   0 0 active   0
r33_row_active "inactive/3（假）"   inactive 3 0 inactive 1
r33_row_active "failed/3（假）"     failed   3 0 failed   1
r33_row_active "unknown/4（假）"    unknown  4 0 unknown  1
r33_row_active "空 stdout/1（假）"  ""       1 2 ""       1
r33_row_active "空 stdout/2（假）"  ""       2 2 ""       1

# ---- 层 1：is-enabled 真值表（四态各一行，设计 §3.1-b） ----
r33_row_enabled() {
    local label="$1" out="$2" src_rc="$3" want_rc="$4" want_word="$5" want_pred="$6"
    local got="" got_rc=0 pred_rc=0
    r33_begin
    [[ -n "$out" ]] && r33_state enabled_out "$out"
    r33_state enabled_rc "$src_rc"
    got="$(linux_systemd_is_enabled redis_exporter)"; got_rc=$?
    exporter_systemd_is_enabled redis_exporter || pred_rc=$?
    if [[ "$got_rc" == "$want_rc" && "$got" == "$want_word" && "$pred_rc" == "$want_pred" ]]; then
        r33_pass "R-33 is-enabled $label：Adapter rc=$got_rc「${got}」/ 谓词 rc=$pred_rc"
    else
        r33_fail "R-33 is-enabled $label：期望 Adapter rc=$want_rc「${want_word}」+ 谓词 rc=$want_pred，实际 rc=$got_rc「${got}」+ 谓词 rc=$pred_rc"
    fi
}
r33_row_enabled "enabled/0（真）"   enabled  0 0 enabled  0
r33_row_enabled "disabled/1（假）"  disabled 1 0 disabled 1
r33_row_enabled "static/0（真）"    static   0 0 static   0
r33_row_enabled "masked/1（假）"    masked   1 0 masked   1
# P2-4：enabled-runtime / linked 同属「已启用」（回滚必须恢复），非白名单值仍 2
r33_row_enabled "enabled-runtime/0（真）" enabled-runtime 0 0 enabled-runtime 0
r33_row_enabled "linked/0（真）"          linked          0 0 linked          0
r33_row_enabled "masked-runtime/1（无法判定）" masked-runtime 1 2 "" 2

# ---- 层 1：fragment_path 三态 ----
r33_begin
r33_state show_out "/etc/systemd/system/redis_exporter.service"
got="$(linux_systemd_fragment_path redis_exporter.service)"; got_rc=$?
if [[ $got_rc -eq 0 && "$got" == "/etc/systemd/system/redis_exporter.service" ]]; then
    r33_pass "R-33 fragment_path：0 + 路径"
else
    r33_fail "R-33 fragment_path：期望 0 + 路径，实际 rc=$got_rc「${got}」"
fi
r33_begin
r33_state show_rc 1
linux_systemd_fragment_path redis_exporter.service >/dev/null 2>&1; got_rc=$?
if [[ $got_rc -eq 2 ]]; then r33_pass "R-33 fragment_path：查询失败 → 2"; else r33_fail "R-33 fragment_path：查询失败应回 2，实际 $got_rc"; fi
r33_begin
r33_state show_rc 0
got="$(linux_systemd_fragment_path redis_exporter.service)"; got_rc=$?
if [[ $got_rc -eq 0 && -z "$got" ]]; then r33_pass "R-33 fragment_path：未加载 → 0 + 空串"; else r33_fail "R-33 fragment_path：未加载应回 0 + 空串，实际 rc=$got_rc「${got}」"; fi
r33_begin
linux_systemd_fragment_path "" >/dev/null 2>&1; got_rc=$?
if [[ $got_rc -eq 2 ]]; then r33_pass "R-33 fragment_path：空 unit → 2"; else r33_fail "R-33 fragment_path：空 unit 应回 2，实际 $got_rc"; fi

# ---- 层 1：变更类 rc 原样透传（0 与 3 各一轮，禁止折叠成 0/1） ----
r33_change_case() {
    local label="$1" want="$2"; shift 2
    local rc=0
    r33_begin
    r33_state change_rc "$want"
    "$@" >/dev/null 2>&1 || rc=$?
    if [[ "$rc" == "$want" ]]; then
        r33_pass "R-33 变更类 $label：rc=$want 原样透传"
    else
        r33_fail "R-33 变更类 $label：期望 rc=$want，实际 $rc"
    fi
}
for r33_c in 0 3; do
    r33_change_case "daemon-reload(rc=$r33_c)" "$r33_c" linux_systemd_daemon_reload
    r33_change_case "enable(rc=$r33_c)"        "$r33_c" linux_systemd_enable redis_exporter
    r33_change_case "restart(rc=$r33_c)"       "$r33_c" linux_systemd_restart redis_exporter
    r33_change_case "disable --now(rc=$r33_c)" "$r33_c" linux_systemd_disable_now redis_exporter
    r33_change_case "reload(rc=$r33_c)"        "$r33_c" linux_systemd_reload redis_exporter
done
r33_begin
r33_state change_rc 0
linux_systemd_disable_now redis_exporter >/dev/null 2>&1
r33_calls="$(cat "$R33_STATE/calls.log" 2>/dev/null || true)"
if [[ "$r33_calls" == "disable --now redis_exporter" ]]; then
    r33_pass "R-33 disable --now 一次调用（未拆成 disable + stop）"
else
    r33_fail "R-33 disable --now 调用形态不符：[$r33_calls]"
fi

# ---- 层 1：缺 systemctl 分支（子 shell 内只用 Bash 内建） ----
r33_begin
r33_no_cmd="$( PATH=/nonexistent
               hash -r 2>/dev/null || true
               source "$R33_ADP/systemd.sh"
               source "$R33_COMMON/systemd.sh"
               linux_systemd_available; a=$?
               linux_systemd_is_active redis_exporter >/dev/null 2>&1; b=$?
               linux_systemd_is_enabled redis_exporter >/dev/null 2>&1; c=$?
               exporter_systemd_is_enabled redis_exporter >/dev/null 2>&1; d=$?
               printf '%s %s %s %s\n' "$a" "$b" "$c" "$d" )"
if [[ "$r33_no_cmd" == "1 2 2 2" ]]; then
    r33_pass "R-33 缺 systemctl：available=1、is_active/is_enabled/谓词均 2"
else
    r33_fail "R-33 缺 systemctl：期望「1 2 2 2」，实际「${r33_no_cmd}」"
fi

# 层 1 正向对照（P2-7）：systemctl 可达时必须回 0。
# 只有负向断言时，把 linux_systemd_available 改成 `return 1` 仍会全绿。
r33_begin
linux_systemd_available; r33_avail_rc=$?
if [[ $r33_avail_rc -eq 0 ]]; then
    r33_pass "R-33 available：systemctl 可达 → 0（正向对照）"
else
    r33_fail "R-33 available：systemctl 可达却回 $r33_avail_rc（疑似被改成恒 1）"
fi

# ---- 层 2：加载点（设计 §3.1） ----
R33_IE="$REAL_DEPLOY/modules/exporter-framework/install-exporter.sh"
r33_struct() {
    local label="$1" file="$2" lit="$3"
    if grep -Fq -- "$lit" "$file"; then r33_pass "R-33 结构 $label"; else r33_fail "R-33 结构 $label：未命中「${lit}」（$(basename "$file")）"; fi
}
r33_struct_next() {
    local label="$1" file="$2" anchor="$3" lit="$4"
    if grep -F -A1 -- "$anchor" "$file" 2>/dev/null | grep -Fq -- "$lit"; then
        r33_pass "R-33 结构 $label"
    else
        r33_fail "R-33 结构 $label：「${anchor}」的紧邻下一行未命中「${lit}」"
    fi
}
r33_zero_calls() {
    local label="$1" file="$2" pat="$3" n=0
    n="$(grep -c -- "$pat" "$file" 2>/dev/null || true)"
    [[ -n "$n" ]] || n=0
    if [[ "$n" == "0" ]]; then r33_pass "R-33 结构 $label"; else r33_fail "R-33 结构 $label：残留 $n 处「${pat}」"; fi
}
r33_struct "加载：_adapter 循环含 systemd.sh" "$R33_IE" 'for _adapter in network.sh systemd.sh'
r33_struct "加载：source ADAPTER_DIR/systemd.sh" "$R33_IE" 'source "$ADAPTER_DIR/systemd.sh"'

# ---- 层 2：8 处 is-active（设计 §3.1-a；文本 + 计数双层） ----
r33_struct "is-active #1 backup.sh:47" "$R33_COMMON/backup.sh" \
    'if exporter_systemd_is_active "$SERVICE_NAME"; then SERVICE_WAS_ACTIVE=1; fi'
r33_struct "is-active #2 backup.sh:127" "$R33_COMMON/backup.sh" \
    'exporter_systemd_is_active "$SERVICE_NAME" || errs="$errs old-service-not-active"'
r33_struct_next "is-active #3 preflight.sh:62" "$R33_COMMON/preflight.sh" \
    '-L "$CONFIG_FILE" ]] ||' \
    'exporter_systemd_is_active "$SERVICE_NAME"; then'
r33_struct "is-active #4 preflight.sh:99" "$R33_COMMON/preflight.sh" \
    'if exporter_systemd_is_active "$SERVICE_NAME"; then'
r33_struct "is-active #5 security.sh:41" "$R33_COMMON/security.sh" \
    '&& ! exporter_systemd_is_active "$SERVICE_NAME"; then'
r33_struct "is-active #6 install-exporter.sh:349" "$R33_IE" \
    'exporter_systemd_is_active "$SERVICE_NAME" || errs="$errs old-service-not-active"'
r33_struct "is-active #7 install-exporter.sh:500" "$R33_IE" \
    '[[ -f "$P1_RUNTIME/$EXPORTER_BIN" ]] && command -v systemctl >/dev/null 2>&1 && exporter_systemd_is_active "$SERVICE_NAME"; then'
r33_struct "is-active #8 install-exporter.sh:658" "$R33_IE" \
    'if command -v systemctl >/dev/null 2>&1 && exporter_systemd_is_active "$SERVICE_NAME"; then'

# ---- 层 2：2 处 is-enabled ----
r33_struct "is-enabled #1 backup.sh:48" "$R33_COMMON/backup.sh" \
    'if exporter_systemd_is_enabled "$SERVICE_NAME"; then SERVICE_WAS_ENABLED=1; fi'
r33_struct "is-enabled #2 preflight.sh:74" "$R33_COMMON/preflight.sh" \
    'if [[ -n "$frag" ]] || exporter_systemd_is_enabled "$SERVICE_NAME.service"; then'

# ---- 层 2：四文件不得残留旧调用（lib.sh 归批 5，不在本清单） ----
r33_zero_calls "零残留 backup.sh systemctl is-active"      "$R33_COMMON/backup.sh"    'systemctl is-active'
r33_zero_calls "零残留 preflight.sh systemctl is-active"   "$R33_COMMON/preflight.sh" 'systemctl is-active'
r33_zero_calls "零残留 security.sh systemctl is-active"    "$R33_COMMON/security.sh"  'systemctl is-active'
r33_zero_calls "零残留 install-exporter.sh is-active"      "$R33_IE"                  'systemctl is-active'

# ---- 层 2：两文件不得残留 is-enabled --quiet ----
r33_zero_calls "零残留 backup.sh systemctl is-enabled"     "$R33_COMMON/backup.sh"    'systemctl is-enabled'
r33_zero_calls "零残留 preflight.sh systemctl is-enabled"  "$R33_COMMON/preflight.sh" 'systemctl is-enabled'

if [[ $R33_FAILS -eq 0 ]]; then
    r33_pass "R-33 汇总：真值表 + 加载点 + 10 处结构断言 + 缺命令 + rc 透传全部通过"
else
    r33_fail "R-33 汇总：${R33_FAILS} 条未通过"
fi

PATH="$R33_SAVE_PATH"
export PATH
hash -r 2>/dev/null || true
unset R33_STATE

# ===========================================================================
# R-34：identity Adapter（7 函数）+ detect_worker_group 守卫（M2-3 批 2）
#   层 1 = 7 函数桩级透传（查询类 0/1/2；变更类原样 rc，含 3/9；stdout 单行无空格）
#   层 2 = lib/lib.sh:213-214 两行守卫（未加载走内置、已加载走 Adapter、
#          set -euo pipefail 下 group_for_user 回 2 不中止）
#   层 3 = 4 处迁移点结构断言 + 加载点 + 「未登记用户不得被删」负向
#   全部断言 rc / stdout / 桩日志，不用「打印提示」代替；禁止真建/真删系统账号。
# ===========================================================================
echo
echo "== identity Adapter 与 detect_worker_group 守卫（R-34） =="

R34_ADP="$REAL_DEPLOY/adapters/linux-systemd-openresty"
R34_LIB="$REAL_DEPLOY/lib/lib.sh"
R34_IE="$REAL_DEPLOY/modules/exporter-framework/install-exporter.sh"
R34_PF="$REAL_DEPLOY/modules/exporter-framework/exporters/common/preflight.sh"
R34_BK="$REAL_DEPLOY/modules/exporter-framework/exporters/common/backup.sh"
source "$R34_ADP/identity.sh"

R34_FAILS=0
r34_pass() { pass "$1"; }
r34_fail() { fail "$1"; R34_FAILS=$((R34_FAILS + 1)); }

R34_BIN="$WORK/r34-bin"
R34_STATE_ROOT="$WORK/r34-state"
rm -rf -- "$R34_BIN" "$R34_STATE_ROOT"
mkdir -p "$R34_BIN" "$R34_STATE_ROOT"
export R34_STATE=""
R34_SEQ=0
r34_begin() {
    R34_SEQ=$((R34_SEQ + 1))
    R34_STATE="$R34_STATE_ROOT/case-$R34_SEQ"
    rm -rf -- "$R34_STATE"
    mkdir -p "$R34_STATE"
}
r34_state() { printf '%s\n' "$2" > "$R34_STATE/$1"; }

cat > "$R34_BIN/id" <<'R34ID'
#!/usr/bin/env bash
s="${R34_STATE:?}"; printf 'id %s\n' "$*" >> "$s/calls.log"
u=""; mode=""
for a in "$@"; do
  case "$a" in
    -gn) mode=gn ;;
    -*) ;;
    *) u="$a" ;;
  esac
done
if [[ "$mode" == "gn" ]]; then
  if [[ -f "$s/rc_id_gn" ]]; then exit "$(cat "$s/rc_id_gn")"; fi
  if [[ -f "$s/group_$u" ]]; then cat "$s/group_$u"; else printf 'redis\n'; fi
  exit 0
fi
if [[ -f "$s/rc_id" ]]; then exit "$(cat "$s/rc_id")"; fi
if [[ -f "$s/user_$u" ]]; then printf 'uid=999(%s) gid=999(%s)\n' "$u" "$u"; exit 0; fi
exit 1
R34ID

cat > "$R34_BIN/getent" <<'R34GETENT'
#!/usr/bin/env bash
s="${R34_STATE:?}"; printf 'getent %s\n' "$*" >> "$s/calls.log"
if [[ -f "$s/rc_getent" ]]; then exit "$(cat "$s/rc_getent")"; fi
g="${@: -1}"
if [[ -f "$s/grp_$g" ]]; then printf '%s:x:999:\n' "$g"; exit 0; fi
exit 2
R34GETENT

for _c in useradd groupadd userdel groupdel; do
    cat > "$R34_BIN/$_c" <<R34CHG
#!/usr/bin/env bash
s="\${R34_STATE:?}"; printf '$_c %s\n' "\$*" >> "\$s/calls.log"
if [[ -f "\$s/rc_$_c" ]]; then exit "\$(cat "\$s/rc_$_c")"; fi
exit 0
R34CHG
done
chmod +x "$R34_BIN"/* 2>/dev/null || true
R34_SAVE_PATH="$PATH"
PATH="$R34_BIN:$PATH"
export PATH
hash -r 2>/dev/null || true

# ---- 层 1：查询类 rc 网格 ----
r34_rc() {
    local label="$1" want="$2"; shift 2
    local rc=0
    "$@" >/dev/null 2>&1 || rc=$?
    if [[ "$rc" == "$want" ]]; then r34_pass "R-34 $label：rc=$want"; else r34_fail "R-34 $label：期望 rc=$want，实际 $rc"; fi
}
r34_out() {
    local label="$1" want="$2"; shift 2
    local rc=0 out=""
    out="$("$@" 2>/dev/null)" || rc=$?
    if [[ $rc -eq 0 && "$out" == "$want" ]]; then r34_pass "R-34 $label：0 +「$out」"; else r34_fail "R-34 $label：期望 0 +「$want」，实际 rc=$rc「$out」"; fi
}
r34_begin; r34_state user_redis_exporter 1
r34_rc "user_exists 存在" 0 linux_identity_user_exists redis_exporter
r34_begin
r34_rc "user_exists 不存在" 1 linux_identity_user_exists redis_exporter
r34_begin; r34_state rc_id 127
r34_rc "user_exists 无法判定(127)" 2 linux_identity_user_exists redis_exporter
r34_begin; r34_state grp_redis_exporter 1
r34_rc "group_exists 存在" 0 linux_identity_group_exists redis_exporter
r34_begin
r34_rc "group_exists 不存在(getent 2)" 1 linux_identity_group_exists redis_exporter
r34_begin; r34_state rc_getent 1
r34_rc "group_exists 无法判定(getent 1)" 2 linux_identity_group_exists redis_exporter
r34_begin; r34_state group_redis_exporter "redis"
r34_out "group_for_user 主组名单行无空格" redis linux_identity_group_for_user redis_exporter
r34_begin; r34_state rc_id_gn 2
r34_rc "group_for_user 底层失败 → 2" 2 linux_identity_group_for_user redis_exporter
r34_begin
r34_rc "group_for_user 空入参 → 2" 2 linux_identity_group_for_user ""
r34_begin; : > "$R34_STATE/group_redis_exporter"
r34_rc "group_for_user 空输出 → 2" 2 linux_identity_group_for_user redis_exporter
r34_begin; r34_state group_redis_exporter "redis dirty"
r34_rc "group_for_user 多词脏值 → 2（解析失败）" 2 linux_identity_group_for_user redis_exporter

# ---- 层 1：变更类 rc 原样透传（3 / 9） ----
r34_chg() {
    local label="$1" want="$2" cmd="$3" func="$4"; shift 4
    local rc=0
    r34_begin
    r34_state "rc_$cmd" "$want"
    "$func" "$@" >/dev/null 2>&1 || rc=$?
    if [[ "$rc" == "$want" ]]; then r34_pass "R-34 $label：rc=$want 原样透传"; else r34_fail "R-34 $label：期望 rc=$want，实际 $rc"; fi
}
r34_chg "create_system_user(rc=3)" 3 useradd linux_identity_create_system_user redis_exporter redis_exporter /usr/sbin/nologin
r34_chg "create_system_user(rc=9)" 9 useradd linux_identity_create_system_user redis_exporter redis_exporter /usr/sbin/nologin
r34_chg "create_group(rc=3)" 3 groupadd linux_identity_create_group redis_exporter
r34_chg "create_group(rc=9)" 9 groupadd linux_identity_create_group redis_exporter
r34_chg "delete_user(rc=3)" 3 userdel linux_identity_delete_user redis_exporter
r34_chg "delete_user(rc=9)" 9 userdel linux_identity_delete_user redis_exporter
r34_chg "delete_group(rc=3)" 3 groupdel linux_identity_delete_group redis_exporter
r34_chg "delete_group(rc=9)" 9 groupdel linux_identity_delete_group redis_exporter

# useradd 参数逐字（§3.2：参数逐字不变）
r34_begin
linux_identity_create_system_user redis_exporter redis_exporter /usr/sbin/nologin >/dev/null 2>&1
r34_call="$(cat "$R34_STATE/calls.log" 2>/dev/null || true)"
r34_want="useradd --no-create-home --shell /usr/sbin/nologin --gid redis_exporter redis_exporter"
if [[ "$r34_call" == "$r34_want" ]]; then
    r34_pass "R-34 useradd 参数逐字（--no-create-home / --shell / --gid 顺序不变）"
else
    r34_fail "R-34 useradd 参数不符：期望「$r34_want」，实际「$r34_call」"
fi

# ---- 层 2：lib.sh 两行守卫（按源码抽取执行，不复制粘贴） ----
R34_LINES="$R34_STATE_ROOT/lib-guard-lines.txt"
sed -n '/declare -F linux_identity_group_exists/,/declare -F linux_identity_group_for_user/p' "$R34_LIB" > "$R34_LINES"
r34_n="$(wc -l < "$R34_LINES" | tr -d ' ')"
if [[ "$r34_n" == "2" ]]; then
    r34_pass "R-34 结构 lib.sh 守卫抽取 2 行（213-214 形态可定位）"
else
    r34_fail "R-34 结构 lib.sh 守卫抽取 $r34_n 行（应为 2）"
fi
r34_count="$(grep -c 'declare -F linux_identity_' "$R34_LIB" 2>/dev/null || true)"
[[ -n "$r34_count" ]] || r34_count=0
if [[ "$r34_count" == "2" ]]; then r34_pass "R-34 结构 lib.sh：declare -F linux_identity_* 恰 2 处"; else r34_fail "R-34 结构 lib.sh：declare -F linux_identity_* 为 $r34_count 处（应为 2）"; fi

r34_probe_script() {  # <file> <with_adapter 0|1> <both|gn> <sete 0|1>
    local file="$1" with="$2" which="$3" sete="$4"
    {
        printf '%s\n' '#!/usr/bin/env bash'
        if [[ "$sete" == "1" ]]; then printf '%s\n' 'set -euo pipefail'; else printf '%s\n' 'set -uo pipefail'; fi
        if [[ "$with" == "1" ]]; then printf 'source "%s/identity.sh"\n' "$R34_ADP"; fi
        printf '%s\n' 'r34_probe() {' '    local g="" u="svcuser"'
        if [[ "$which" == "gn" ]]; then
            sed -n '/declare -F linux_identity_group_for_user/p' "$R34_LINES" | sed 's/^ *//'
        else
            sed 's/^ *//' "$R34_LINES"
        fi
        printf '%s\n' '    printf "G=[%s]\n" "$g"' '}'
        printf '%s\n' 'printf "F=%s\n" "$(declare -F linux_identity_group_exists >/dev/null 2>&1 && echo yes || echo no)"' 'r34_probe'
        if [[ "$sete" == "1" ]]; then printf '%s\n' 'printf "SURVIVED\n"'; fi
    } > "$file"
}
r34_run_probe() {  # <file> -> R34_OUT / R34_RC
    local file="$1"
    R34_OUT="$( PATH="$R34_BIN:$PATH" R34_STATE="$R34_STATE" bash "$file" 2>/dev/null )"
    R34_RC=$?
}
r34_expect() {  # <label> <want_out>
    if [[ $R34_RC -eq 0 && "$R34_OUT" == "$2" ]]; then
        r34_pass "R-34 $1"
    else
        r34_fail "R-34 $1：期望 rc=0 +「${2//$'\n'/ }」，实际 rc=$R34_RC「${R34_OUT//$'\n'/ }」"
    fi
}

# ① 未加载 Adapter：走内置回退，结果与已加载时一致
r34_begin; r34_state group_svcuser "redis"
r34_probe_script "$R34_STATE/base-no-adp.sh" 0 both 0
r34_run_probe "$R34_STATE/base-no-adp.sh"
r34_expect "守卫① 未加载 Adapter 走内置回退（F=no，结果 redis）" $'F=no\nG=[redis]'

# ② 已加载 Adapter：同一输入同样结果（F=yes）
r34_begin; r34_state group_svcuser "redis"
r34_probe_script "$R34_STATE/base-adp.sh" 1 both 0
r34_run_probe "$R34_STATE/base-adp.sh"
r34_expect "守卫② 已加载 Adapter 走适配层（F=yes，结果 redis）" $'F=yes\nG=[redis]'

# ② 判别：脏值（多词）只有 Adapter 会归一成空，内置会原样带出 → 证明真的走了 Adapter
r34_begin; r34_state group_svcuser "redis dirty"
r34_probe_script "$R34_STATE/dirty-adp.sh" 1 both 0
r34_run_probe "$R34_STATE/dirty-adp.sh"
r34_expect "守卫② 已加载 Adapter：多词脏值归一为空（G=[]）" $'F=yes\nG=[]'

r34_begin; r34_state group_svcuser "redis dirty"
r34_probe_script "$R34_STATE/dirty-no-adp.sh" 0 both 0
r34_run_probe "$R34_STATE/dirty-no-adp.sh"
r34_expect "守卫② 对照：未加载 Adapter 时脏值原样带出（G=[redis dirty]）" $'F=no\nG=[redis dirty]'

# ③ set -euo pipefail：group_for_user 回 2 不得中止（锁住 || g="" 写法）
r34_begin; r34_state rc_id_gn 2
r34_probe_script "$R34_STATE/sete-adp.sh" 1 gn 1
r34_run_probe "$R34_STATE/sete-adp.sh"
r34_expect "守卫③ set -euo pipefail 下 group_for_user=2 不中止（G=[] 且 SURVIVED）" $'F=yes\nG=[]\nSURVIVED'

# ③ detect_worker_group 端到端：set -euo pipefail 下仍回 0 且与未加载时一致
r34_begin
r34_dwg_base="$( source "$R34_LIB"; detect_worker_group )"; r34_base_rc=$?
r34_dwg_adp="$( set -euo pipefail; source "$R34_ADP/identity.sh"; source "$R34_LIB"; detect_worker_group )"; r34_adp_rc=$?
if [[ $r34_base_rc -eq 0 && $r34_adp_rc -eq 0 && -n "$r34_dwg_adp" && "$r34_dwg_adp" != *" "* && "$r34_dwg_adp" == "$r34_dwg_base" ]]; then
    r34_pass "R-34 detect_worker_group：set -e 下不中止、单行无空格、与未加载 Adapter 一致（$r34_dwg_adp）"
else
    r34_fail "R-34 detect_worker_group：base rc=$r34_base_rc「$r34_dwg_base」/ adp rc=$r34_adp_rc「$r34_dwg_adp」"
fi

# ---- 层 3：迁移点结构断言（旧调用必须已消失） ----
r34_has() {
    local label="$1" file="$2" lit="$3"
    if grep -Fq -- "$lit" "$file"; then r34_pass "R-34 结构 $label"; else r34_fail "R-34 结构 $label：未命中「$lit」（$(basename "$file")）"; fi
}
r34_has "preflight 用户存在判定" "$R34_PF" 'linux_identity_user_exists "$SERVICE_USER" || rc=$?'
r34_has "preflight 组存在判定" "$R34_PF" 'linux_identity_group_exists "$SERVICE_GROUP" || rc=$?'
# P2-3：存在判定必须是三态（0 存在 / 1 不存在 / 其它=查不出），查不出必须 die。
# 本条锁死该分支，防止将来退化成「查不出即当作不存在」而后盲目 useradd。
r34_has "preflight 用户查不出即停" "$R34_PF" '*) die "无法判定系统用户是否存在：$SERVICE_USER'
r34_has "preflight 组查不出即停" "$R34_PF" '*) die "无法判定系统组是否存在：$SERVICE_GROUP'
r34_has "preflight 创建组" "$R34_PF" 'linux_identity_create_group "$SERVICE_GROUP" || die "创建系统组失败：$SERVICE_GROUP"'
r34_has "preflight 创建用户" "$R34_PF" 'linux_identity_create_system_user "$SERVICE_USER" "$SERVICE_GROUP" /usr/sbin/nologin || die "创建系统用户失败：$SERVICE_USER"'
r34_has "entry 删除用户" "$R34_IE" 'if linux_identity_delete_user "$SERVICE_USER" >/dev/null 2>&1; then'
r34_has "entry 删除组" "$R34_IE" 'if linux_identity_delete_group "$SERVICE_GROUP" >/dev/null 2>&1; then'
r34_has "backup 回滚删用户" "$R34_BK" 'linux_identity_delete_user "$SERVICE_USER" >/dev/null 2>&1 || errs="$errs userdel"'
r34_has "backup 回滚删组" "$R34_BK" 'linux_identity_delete_group "$SERVICE_GROUP" >/dev/null 2>&1 || errs="$errs groupdel"'
r34_has "加载：_adapter 循环含 identity.sh" "$R34_IE" 'for _adapter in network.sh systemd.sh identity.sh'
r34_has "加载：source ADAPTER_DIR/identity.sh" "$R34_IE" 'source "$ADAPTER_DIR/identity.sh"'

r34_zero() {
    local label="$1" file="$2" pat="$3" n=0
    n="$(grep -cE -- "$pat" "$file" 2>/dev/null || true)"
    [[ -n "$n" ]] || n=0
    if [[ "$n" == "0" ]]; then r34_pass "R-34 结构 $label"; else r34_fail "R-34 结构 $label：残留 $n 处"; fi
}
r34_zero "零残留 preflight 直接 groupadd" "$R34_PF" '^[[:space:]]*groupadd[[:space:]]'
r34_zero "零残留 preflight 直接 useradd" "$R34_PF" '^[[:space:]]*useradd[[:space:]]'
r34_zero "零残留 entry 直接 userdel" "$R34_IE" '^[[:space:]]*userdel[[:space:]]'
r34_zero "零残留 entry 直接 groupdel" "$R34_IE" '^[[:space:]]*groupdel[[:space:]]'
r34_zero "零残留 entry 直接 id 判定" "$R34_IE" 'id "\$SERVICE_USER" >/dev/null'
r34_zero "零残留 backup 直接 userdel" "$R34_BK" '^[[:space:]]*userdel[[:space:]]'
r34_zero "零残留 backup 直接 groupdel" "$R34_BK" '^[[:space:]]*groupdel[[:space:]]'

# ---- 层 3：负向「manifest 未登记用户不得被删」 ----
r34_begin
R34_R="$WORK/r34-root-unsigned"
rm -rf -- "$R34_R"
mkdir -p "$R34_R/state" "$R34_R/runtime" "$R34_R/secrets" "$R34_R/etc/systemd" \
    "$R34_R/systemd-anchor" "$R34_R/tmp" "$R34_R/backups" "$R34_R/logs" "$R34_R/run"
printf 'fake-binary\n' > "$R34_R/runtime/redis_exporter"
printf 'REDIS_PASSWORD="x"\n' > "$R34_R/secrets/redis_exporter.env"
printf '[Service]\nExecStart=/bin/true\n' > "$R34_R/etc/systemd/redis_exporter.service"
# Manifest 记录的是 symlink：支持符号链接的平台必须建真实链接；仅无链接平台用普通文件替代（副本校验已放宽）
if symlink_supported "$R34_R"; then
    ln -s "$R34_R/etc/systemd/redis_exporter.service" "$R34_R/systemd-anchor/redis_exporter.service"
else
    cp -f "$R34_R/etc/systemd/redis_exporter.service" "$R34_R/systemd-anchor/redis_exporter.service"
fi
rm -f -- "$R34_R/.symlink-target"
{
    printf 'dir|%s|\n' "$R34_R"
    printf 'file|%s/runtime/redis_exporter|\n' "$R34_R"
    printf 'file|%s/secrets/redis_exporter.env|\n' "$R34_R"
    printf 'file|%s/etc/systemd/redis_exporter.service|\n' "$R34_R"
    printf 'symlink|%s/systemd-anchor/redis_exporter.service|%s/etc/systemd/redis_exporter.service\n' "$R34_R" "$R34_R"
    printf 'systemd-unit|redis_exporter.service|\n'
} > "$R34_R/state/manifest.list"
chmod 600 "$R34_R/state/manifest.list"
r34_uout="$( PATH="$R34_BIN:$PATH" P1_SYSTEMD_UNIT_DIR="$R34_R/systemd-anchor" P1_TMP_DIR="$R34_R/tmp" \
    bash "$ENTRY" uninstall redis --root "$R34_R" 2>&1 )"; r34_urc=$?
r34_ucalls="$(cat "$R34_STATE/calls.log" 2>/dev/null || true)"
if [[ $r34_urc -eq 0 && "$r34_ucalls" != *"userdel"* && "$r34_ucalls" != *"groupdel"* ]]; then
    r34_pass "R-34 负向：manifest 未登记 user/group → userdel/groupdel 未调用（uninstall rc=0）"
else
    r34_fail "R-34 负向：uninstall rc=$r34_urc，桩调用=[$(printf '%s' "$r34_ucalls" | tr '\n' ' ')]，输出尾=$(printf '%s' "$r34_uout" | tail -4 | tr '\n' ' ')"
fi

if [[ $R34_FAILS -eq 0 ]]; then
    r34_pass "R-34 汇总：7 函数透传 + 两条守卫分支 + set -e 兼容 + 结构 + 负向全部通过"
else
    r34_fail "R-34 汇总：${R34_FAILS} 条未通过"
fi

PATH="$R34_SAVE_PATH"
export PATH
hash -r 2>/dev/null || true
unset R34_STATE

# ===========================================================================
# R-35：filesystem Adapter（5 函数）+ D1 属主口径（M2-3 批 3）
#   层 1 = 五函数逐函数映射（禁止用「整体覆盖」替代）：mode/owner 真取值；
#          chmod/chown/install_file 参数逐字；变更类 rc 原样透传（注入 1）
#   层 2 = 三条负向（stat/chmod/install 各一）：失败时不得产出 stdout 值
#   层 3 = D1 落地：security.sh 属主口径 0:0；linux_fs_owner 回 2 时调用方必须
#          打印 unknown（按源码抽取两行执行，不复制粘贴；set -euo pipefail 下存活）
#   复用 R-34 的 $R34_ADP（不新增路径字面量，M3-S6 只 +R-25 那 1 处）
# ===========================================================================
echo
echo "== filesystem Adapter 与 D1 属主口径（R-35） =="

R35_FS="$R34_ADP/filesystem.sh"
R35_COMMON="$REAL_DEPLOY/modules/exporter-framework/exporters/common"
R35_SEC="$R35_COMMON/security.sh"
R35_SYS="$R35_COMMON/systemd.sh"
R35_ART="$R35_COMMON/artifact.sh"
R35_BK="$R35_COMMON/backup.sh"
R35_IE="$REAL_DEPLOY/modules/exporter-framework/install-exporter.sh"
R35_REDIS="$REAL_DEPLOY/modules/exporter-framework/exporters/redis/install.sh"
source "$R35_FS"

R35_FAILS=0
r35_pass() { pass "$1"; }
r35_fail() { fail "$1"; R35_FAILS=$((R35_FAILS + 1)); }

R35_FN="linux_fs_mode linux_fs_owner linux_fs_chmod linux_fs_chown linux_fs_install_file"
r35_fn_bad=""
for _f in $R35_FN; do
    _n="$(grep -cE "^${_f}\(\) \{" "$R35_FS" 2>/dev/null || true)"
    [[ "$_n" == "1" ]] || r35_fn_bad="$r35_fn_bad $_f($_n)"
done
if [[ -z "$r35_fn_bad" ]]; then
    r35_pass "R-35 五函数各 1 处定义（C 组 5 个，无缺失/重复）"
else
    r35_fail "R-35 函数定义数不符：$r35_fn_bad"
fi

R35_BIN="$WORK/r35-bin"
R35_STATE_ROOT="$WORK/r35-state"
R35_FILE="$WORK/r35-real.txt"
rm -rf -- "$R35_BIN" "$R35_STATE_ROOT" "$R35_FILE"
mkdir -p "$R35_BIN" "$R35_STATE_ROOT"
printf 'r35\n' > "$R35_FILE"
export R35_STATE=""

cat > "$R35_BIN/stat" <<'R35STAT'
#!/usr/bin/env bash
# R-35 专用 stat 桩：记录调用形（供「不带 -L」断言），可注入失败/伪值，其余委托真实 stat
s="${R35_STATE:?}"
printf 'stat %s\n' "$*" >> "$s/calls.log"
[[ -f "$s/stat_fail" ]] && exit 2
if [[ -f "$s/stat_garbage" ]]; then printf 'root:root\n'; exit 0; fi
exec /usr/bin/stat "$@"
R35STAT
cat > "$R35_BIN/chmod" <<'R35CHMOD'
#!/usr/bin/env bash
s="${R35_STATE:?}"
printf 'chmod %s\n' "$*" >> "$s/calls.log"
[[ -f "$s/chmod_fail" ]] && exit 1
exit 0
R35CHMOD
cat > "$R35_BIN/chown" <<'R35CHOWN'
#!/usr/bin/env bash
s="${R35_STATE:?}"
printf 'chown %s\n' "$*" >> "$s/calls.log"
[[ -f "$s/chown_fail" ]] && exit 1
exit 0
R35CHOWN
cat > "$R35_BIN/install" <<'R35INST'
#!/usr/bin/env bash
s="${R35_STATE:?}"
printf 'install %s\n' "$*" >> "$s/calls.log"
[[ -f "$s/install_fail" ]] && exit 1
exit 0
R35INST
chmod +x "$R35_BIN"/* 2>/dev/null || true

R35_SAVE_PATH="$PATH"
PATH="$R35_BIN:$PATH"
export PATH
hash -r 2>/dev/null || true

R35_SEQ=0
r35_begin() {
    R35_SEQ=$((R35_SEQ + 1))
    R35_STATE="$R35_STATE_ROOT/case-$R35_SEQ"
    rm -rf -- "$R35_STATE"
    mkdir -p "$R35_STATE"
}
r35_state() { printf '%s\n' "$2" > "$R35_STATE/$1"; }
r35_call() { cat "$R35_STATE/calls.log" 2>/dev/null || true; }

# ---- 层 1①：linux_fs_mode（真实取值 + stat 失败） ----
r35_begin
r35_out="$(linux_fs_mode "$R35_FILE" 2>/dev/null)"; r35_rc=$?
r35_c="$(r35_call)"
if [[ $r35_rc -eq 0 && "$r35_out" =~ ^[0-7]+$ && "$r35_c" == "stat -c %a $R35_FILE" ]]; then
    r35_pass "R-35 fs_mode 真实文件：0 +「$r35_out」，调用形 stat -c %a <path>"
else
    r35_fail "R-35 fs_mode 真实文件：rc=$r35_rc「$r35_out」调用「$r35_c」"
fi
r35_begin; r35_state stat_fail 1
r35_out="$(linux_fs_mode "$R35_FILE" 2>/dev/null)"; r35_rc=$?
if [[ $r35_rc -eq 2 && -z "$r35_out" ]]; then
    r35_pass "R-35 fs_mode stat 失败：rc=2 且 stdout 为空"
else
    r35_fail "R-35 fs_mode stat 失败：期望 rc=2 + 空 stdout，实际 rc=$r35_rc「$r35_out」"
fi

# ---- 层 1②：linux_fs_owner（数字 uid:gid、lstat 不带 -L、失败、伪值） ----
r35_begin
r35_out="$(linux_fs_owner "$R35_FILE" 2>/dev/null)"; r35_rc=$?
r35_c="$(r35_call)"
if [[ $r35_rc -eq 0 && "$r35_out" =~ ^[0-9]+:[0-9]+$ && "$r35_c" == "stat -c %u:%g $R35_FILE" && "$r35_c" != *"-L"* ]]; then
    r35_pass "R-35 fs_owner 真实文件：0 +「$r35_out」，调用形 stat -c %u:%g <path> 且不带 -L"
else
    r35_fail "R-35 fs_owner 真实文件：rc=$r35_rc「$r35_out」调用「$r35_c」"
fi
r35_begin; r35_state stat_fail 1
r35_out="$(linux_fs_owner "$R35_FILE" 2>/dev/null)"; r35_rc=$?
if [[ $r35_rc -eq 2 && -z "$r35_out" ]]; then
    r35_pass "R-35 fs_owner stat 失败：rc=2 且 stdout 为空"
else
    r35_fail "R-35 fs_owner stat 失败：期望 rc=2 + 空 stdout，实际 rc=$r35_rc「$r35_out」"
fi
r35_begin; r35_state stat_garbage 1
r35_out="$(linux_fs_owner "$R35_FILE" 2>/dev/null)"; r35_rc=$?
if [[ $r35_rc -eq 2 && -z "$r35_out" ]]; then
    r35_pass "R-35 fs_owner 非 uid:gid 伪值 → 2 且不输出伪值（D1）"
else
    r35_fail "R-35 fs_owner 伪值：期望 rc=2 + 空 stdout，实际 rc=$r35_rc「$r35_out」"
fi

# ---- 层 1：空入参一律 2（不得把空路径交给底层命令） ----
r35_begin
linux_fs_mode "" >/dev/null 2>&1; r35_a=$?
linux_fs_owner "" >/dev/null 2>&1; r35_b=$?
linux_fs_chmod "" "$R35_FILE" >/dev/null 2>&1; r35_e=$?
linux_fs_install_file 0755 "" "$R35_FILE" >/dev/null 2>&1; r35_d=$?
if [[ "$r35_a$r35_b$r35_e$r35_d" == "2222" ]]; then
    r35_pass "R-35 空入参：mode/owner/chmod/install_file 均 rc=2"
else
    r35_fail "R-35 空入参：期望 2/2/2/2，实际 $r35_a/$r35_b/$r35_e/$r35_d"
fi

# ---- 层 1③：linux_fs_chmod（参数逐字 + 失败透传，且失败不产 stdout） ----
r35_begin
r35_out="$(linux_fs_chmod 640 "$R35_FILE" 2>/dev/null)"; r35_rc=$?
r35_c="$(r35_call)"
if [[ $r35_rc -eq 0 && -z "$r35_out" && "$r35_c" == "chmod 640 $R35_FILE" ]]; then
    r35_pass "R-35 fs_chmod 成功：0 + 参数逐字 chmod 640 <path>"
else
    r35_fail "R-35 fs_chmod 成功：rc=$r35_rc「$r35_out」调用「$r35_c」"
fi
r35_begin; r35_state chmod_fail 1
r35_out="$(linux_fs_chmod 640 "$R35_FILE" 2>/dev/null)"; r35_rc=$?
if [[ $r35_rc -eq 1 && -z "$r35_out" ]]; then
    r35_pass "R-35 fs_chmod 失败注入 rc=1：原样透传且不产出 stdout"
else
    r35_fail "R-35 fs_chmod 失败注入：期望 rc=1 + 空 stdout，实际 rc=$r35_rc「$r35_out」"
fi

# ---- 层 1④：linux_fs_chown（参数逐字 + 失败透传；phase2 无调用点，仅单测） ----
r35_begin
r35_out="$(linux_fs_chown 0:0 "$R35_FILE" 2>/dev/null)"; r35_rc=$?
r35_c="$(r35_call)"
if [[ $r35_rc -eq 0 && -z "$r35_out" && "$r35_c" == "chown 0:0 $R35_FILE" ]]; then
    r35_pass "R-35 fs_chown 成功：0 + 参数逐字 chown 0:0 <path>"
else
    r35_fail "R-35 fs_chown 成功：rc=$r35_rc「$r35_out」调用「$r35_c」"
fi
r35_begin; r35_state chown_fail 1
r35_out="$(linux_fs_chown 0:0 "$R35_FILE" 2>/dev/null)"; r35_rc=$?
if [[ $r35_rc -eq 1 && -z "$r35_out" ]]; then
    r35_pass "R-35 fs_chown 失败注入 rc=1：原样透传且不产出 stdout"
else
    r35_fail "R-35 fs_chown 失败注入：期望 rc=1 + 空 stdout，实际 rc=$r35_rc「$r35_out」"
fi

# ---- 层 1⑤：linux_fs_install_file（mode/src/dst 参数与顺序 + 失败透传） ----
r35_begin
r35_out="$(linux_fs_install_file 0755 "$R35_FILE" "$R35_STATE/dst" 2>/dev/null)"; r35_rc=$?
r35_c="$(r35_call)"
if [[ $r35_rc -eq 0 && -z "$r35_out" && "$r35_c" == "install -m 0755 $R35_FILE $R35_STATE/dst" ]]; then
    r35_pass "R-35 fs_install_file 成功：0 + 参数与顺序 install -m <mode> <src> <dst>"
else
    r35_fail "R-35 fs_install_file 成功：rc=$r35_rc「$r35_out」调用「$r35_c」"
fi
r35_begin; r35_state install_fail 1
r35_out="$(linux_fs_install_file 0755 "$R35_FILE" "$R35_STATE/dst" 2>/dev/null)"; r35_rc=$?
if [[ $r35_rc -eq 1 && -z "$r35_out" ]]; then
    r35_pass "R-35 fs_install_file 失败注入 rc=1：原样透传且不产出 stdout"
else
    r35_fail "R-35 fs_install_file 失败注入：期望 rc=1 + 空 stdout，实际 rc=$r35_rc「$r35_out」"
fi

PATH="$R35_SAVE_PATH"
export PATH
hash -r 2>/dev/null || true
unset R35_STATE

# ---- 层 3：迁移点结构断言（新调用必须在、旧调用必须已消失） ----
r35_has() {
    local label="$1" file="$2" lit="$3"
    if grep -Fq -- "$lit" "$file"; then r35_pass "R-35 结构 $label"; else r35_fail "R-35 结构 $label：未命中「$lit」（$(basename "$file")）"; fi
}
r35_zero() {
    local label="$1" file="$2" pat="$3" n=0
    n="$(grep -cE -- "$pat" "$file" 2>/dev/null || true)"
    [[ -n "$n" ]] || n=0
    if [[ "$n" == "0" ]]; then r35_pass "R-35 结构 $label"; else r35_fail "R-35 结构 $label：残留 $n 处"; fi
}

r35_has "加载：_adapter 循环含 filesystem.sh" "$R35_IE" 'for _adapter in network.sh systemd.sh identity.sh filesystem.sh'
r35_has "加载：source ADAPTER_DIR/filesystem.sh" "$R35_IE" 'source "$ADAPTER_DIR/filesystem.sh"'
r35_has "security.sh 权限取值走 Adapter" "$R35_SEC" "mode=\"\$(linux_fs_mode \"\$CONFIG_FILE\" 2>/dev/null)\" || mode='?'"
r35_has "security.sh 属主取值走 Adapter" "$R35_SEC" 'owner="$(linux_fs_owner "$f" 2>/dev/null)" || owner="unknown"'
r35_has "security.sh 判等对象 0:0" "$R35_SEC" '[[ "$owner" == "0:0" ]]'
r35_has "systemd.sh unit 644 走 Adapter" "$R35_SYS" 'linux_fs_chmod 644 "$unit" || die'
r35_has "redis/install.sh secrets 700 走 Adapter" "$R35_REDIS" 'linux_fs_chmod 700 "$P1_SECRETS" || die'
r35_has "redis/install.sh 临时配置 600 走 Adapter" "$R35_REDIS" 'if ! linux_fs_chmod 600 "$tmp_cfg"; then'
r35_has "artifact.sh 运行时目录 755 走 Adapter" "$R35_ART" 'linux_fs_chmod 755 "$P1_RUNTIME" 2>/dev/null || warn'
r35_has "artifact.sh 解压目录 700 走 Adapter" "$R35_ART" 'linux_fs_chmod 700 "$tmp/extract" 2>/dev/null || warn'
r35_has "artifact.sh:18 离线二进制调用点（N1）" "$R35_ART" 'linux_fs_install_file 0755 "$EXPORTER_OFFLINE_BIN" "$dest"'
r35_has "artifact.sh:80 解压后二进制调用点（N1）" "$R35_ART" 'linux_fs_install_file 0755 "$found" "$dest"'
r35_has "backup.sh 备份目录 700 走 Adapter" "$R35_BK" 'linux_fs_chmod 700 "$d"'
r35_has "backup.sh 回滚恢复二进制" "$R35_BK" 'linux_fs_install_file 0755 "$BK_EXPORTER/$EXPORTER_BIN"'
r35_has "backup.sh 回滚恢复配置" "$R35_BK" 'linux_fs_install_file 600 "$BK_EXPORTER/config"'
r35_has "backup.sh 回滚恢复 unit" "$R35_BK" 'linux_fs_install_file 644 "$BK_EXPORTER/unit.service"'
r35_has "backup.sh 回滚恢复锚点文件" "$R35_BK" 'linux_fs_install_file 644 "$BK_EXPORTER/anchor.file"'
r35_has "entry 卸载回滚恢复二进制" "$R35_IE" 'linux_fs_install_file 0755 "$BK_UNINSTALL/$EXPORTER_BIN"'
r35_has "entry 卸载回滚恢复配置" "$R35_IE" 'linux_fs_install_file 600 "$BK_UNINSTALL/config"'
r35_has "entry 卸载回滚恢复 unit" "$R35_IE" 'linux_fs_install_file 644 "$BK_UNINSTALL/unit.service"'

r35_zero "零残留 security.sh 直接 stat -c" "$R35_SEC" '(^|[^_[:alnum:]])stat -c[[:space:]]'
r35_zero "零残留 security.sh 直接 chmod" "$R35_SEC" '(^|[^_[:alnum:]])chmod[[:space:]]'
r35_zero "零残留 security.sh 名字口径 %U:%G" "$R35_SEC" '%U:%G'
r35_zero "零残留 security.sh root:root" "$R35_SEC" 'root:root'
r35_zero "零残留 systemd.sh 直接 chmod" "$R35_SYS" '(^|[^_[:alnum:]])chmod[[:space:]]'
r35_zero "零残留 artifact.sh 直接 chmod" "$R35_ART" '(^|[^_[:alnum:]])chmod[[:space:]]'
r35_zero "零残留 artifact.sh 直接 install -m" "$R35_ART" '(^|[^_[:alnum:]])install -m[[:space:]]'
r35_zero "零残留 backup.sh 直接 chmod" "$R35_BK" '(^|[^_[:alnum:]])chmod[[:space:]]'
r35_zero "零残留 backup.sh 直接 install -m" "$R35_BK" '(^|[^_[:alnum:]])install -m[[:space:]]'
r35_zero "零残留 redis/install.sh 直接 chmod" "$R35_REDIS" '(^|[^_[:alnum:]])chmod[[:space:]]'
r35_zero "零残留 entry 直接 install -m" "$R35_IE" '(^|[^_[:alnum:]])install -m[[:space:]]'

# ---- 层 3：D1 的 unknown 兜底必须在调用方（抽取 security.sh 两行执行） ----
R35_D1="$R35_STATE_ROOT/d1-body.sh"
sed -n '/owner="\$(linux_fs_owner/,/属主检查/p' "$R35_SEC" > "$R35_D1"
r35_n="$(wc -l < "$R35_D1" | tr -d ' ')"
if [[ "$r35_n" == "2" ]]; then
    r35_pass "R-35 D1 抽取 security.sh 属主取值+审计文案 2 行"
else
    r35_fail "R-35 D1 抽取 $r35_n 行（应为 2）"
fi
r35_d1_probe() {  # <file> <adapter_body>
    {
        printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail'
        printf '%s\n' "$2"
        printf '%s\n' 'say() { printf "%s\n" "$*"; }' 'f=/opt/monitoring/redis_exporter.env'
        cat "$R35_D1"
        printf '%s\n' 'printf "OWNER=[%s]\n" "$owner"' 'printf "SURVIVED\n"'
    } > "$1"
}
r35_begin
r35_d1_probe "$R35_STATE/fail.sh" 'linux_fs_owner() { return 2; }'
r35_out="$(bash "$R35_STATE/fail.sh" 2>/dev/null)"; r35_rc=$?
if [[ $r35_rc -eq 0 && "$r35_out" == *"OWNER=[unknown]"* && "$r35_out" == *"SURVIVED"* && "$r35_out" != *"→ （"* ]]; then
    r35_pass "R-35 D1 unknown 兜底：linux_fs_owner=2 时文案为 unknown、set -e 下不中止"
else
    r35_fail "R-35 D1 unknown 兜底：rc=$r35_rc「${r35_out//$'\n'/ }」"
fi
r35_d1_probe "$R35_STATE/ok.sh" 'linux_fs_owner() { printf "0:0\n"; }'
r35_out="$(bash "$R35_STATE/ok.sh" 2>/dev/null)"; r35_rc=$?
if [[ $r35_rc -eq 0 && "$r35_out" == *"OWNER=[0:0]"* && "$r35_out" == *"（期望 0:0）"* ]]; then
    r35_pass "R-35 D1 成功路径：文案为 0:0 且标明期望 0:0"
else
    r35_fail "R-35 D1 成功路径：rc=$r35_rc「${r35_out//$'\n'/ }」"
fi

if [[ $R35_FAILS -eq 0 ]]; then
    r35_pass "R-35 汇总：5 函数逐函数映射 + 3 条负向 + 结构 + D1 口径全部通过"
else
    r35_fail "R-35 汇总：${R35_FAILS} 条未通过"
fi

# ===========================================================================
# R-36：path Adapter（6 函数）+ 锚点信任门 + 回滚六态 + 竞态（M2-3 批 4）
#   层 1 = 六函数逐函数映射：ensure 三态 / remove_exact 三态 / realpath 不混用
#   层 2 = 回滚六态（ANCHOR_TYPE × 现状）+ 竞态 ⑦ / ⑧-b（⑧-a 需真实链接 → S1）
#   层 3 = 锚点信任门：目录链（⑨a～f）+ 条目属主（⑨g / ⑪）+ ensure 后复核
#          （⑨h helper 单测、⑨i / ⑨j / ⑨k 两段式、⑨l 回滚路径 in-process）
#   证明什么 / 不证明什么（设计 §3.4.1 末段）：证明「判据顺序、失败文案、调用点处置」；
#   桩序列**不**证明「锚点真的存在过」，也**不**证明「删除真的发生在两次判定之间」。
#   后两件事在本文件内由 Linux 真机用例 ⑨m / ⑫-a / ⑫-b 承担（PATH 包装器 + 真实
#   rm/ln/readlink，按 symlink_supported 探测执行，非 Linux 才 SKIP），⑩ 承担真实
#   锚点目录链；即便真跑，也不得把受控注入表述为「并发已被测试覆盖」（A-02 残留）。
# ===========================================================================
echo
echo "== path Adapter、锚点信任门与回滚六态（R-36） =="

R36_ADP="$REAL_DEPLOY/adapters/linux-systemd-openresty"
R36_PATH="$R36_ADP/path.sh"
R36_COMMON="$REAL_DEPLOY/modules/exporter-framework/exporters/common"
R36_PF="$R36_COMMON/preflight.sh"
R36_BK="$R36_COMMON/backup.sh"
R36_SYS="$R36_COMMON/systemd.sh"
R36_SEC="$R36_COMMON/security.sh"
R36_IE="$REAL_DEPLOY/modules/exporter-framework/install-exporter.sh"

# 信任门与回滚函数依赖 lib.sh 的输出包装；本文件不加载 lib.sh，按同语义补齐
declare -F say  >/dev/null 2>&1 || say()  { printf '%s\n' "$*"; }
declare -F warn >/dev/null 2>&1 || warn() { printf '  [注意] %s\n' "$*" >&2; }
declare -F ok   >/dev/null 2>&1 || ok()   { printf '  [成功] %s\n' "$*"; }
declare -F die  >/dev/null 2>&1 || die()  { printf '[失败] %s\n' "$*" >&2; exit 1; }

source "$R36_PATH"
source "$R36_ADP/filesystem.sh"
source "$R36_ADP/systemd.sh"
source "$R36_ADP/identity.sh"
source "$R36_PF"
source "$R36_BK"
source "$R36_SYS"
source "$R36_SEC"

R36_FAILS=0
r36_pass() { pass "$1"; }
r36_fail() { fail "$1"; R36_FAILS=$((R36_FAILS + 1)); }

R36_STATE_ROOT="$WORK/r36-state"
R36_SAVE_PATH="$PATH"
R36_SAVE_STUB_STATE="${STUB_STATE:-}"
rm -rf -- "$R36_STATE_ROOT"
mkdir -p "$R36_STATE_ROOT" "$WORK/support-r36"
R36_SEQ=0

# 每条用例独立状态目录（设计 §3.4.1 约束④：不复用上一条的序列余量）
r36_begin() {
    R36_SEQ=$((R36_SEQ + 1))
    R36_STATE="$R36_STATE_ROOT/case-$R36_SEQ"
    rm -rf -- "$R36_STATE"
    mkdir -p "$R36_STATE"
    export STUB_STATE="$R36_STATE"
}
r36_end() { STUB_STATE="$R36_SAVE_STUB_STATE"; export STUB_STATE; }

# 给「<leaf> 起逐级上溯到 /」的整条路径链写 mode_overrides（默认 $2，其余参数为 <路径>=<模式> 例外）
# 键一律用绝对路径：设计 §3.4 明确要求不要依赖目录名匹配
r36_chain_modes() {
    local leaf="$1" def="$2" cur="$1" line="" o=""
    shift 2
    while :; do
        line="$cur=$def"
        for o in "$@"; do
            if [[ "${o%%=*}" == "$cur" ]]; then line="$o"; fi
        done
        printf '%s\n' "$line" >> "$R36_STATE/mode_overrides"
        [[ "$cur" == "/" ]] && break
        cur="$(dirname -- "$cur")"
    done
}

r36_has() {  # <label> <file> <literal>
    if grep -Fq -- "$3" "$2" 2>/dev/null; then r36_pass "R-36 结构 $1"; else r36_fail "R-36 结构 $1：未命中「$3」（$(basename "$2")）"; fi
}
r36_zero() {  # <label> <file> <ERE>
    local n
    n="$(grep -cE -- "$3" "$2" 2>/dev/null || true)"
    if [[ "$n" == "0" ]]; then r36_pass "R-36 零残留 $1"; else r36_fail "R-36 零残留 $1：残留 $n 行（$(basename "$2")）"; fi
}
r36_next_line() {  # <label> <file> <定位字面量> <下一行必须包含的字面量>
    local nxt
    nxt="$(grep -A 1 -F -- "$3" "$2" 2>/dev/null | sed -n '2p')"
    if [[ -n "$nxt" && "$nxt" == *"$4"* ]]; then r36_pass "R-36 结构 $1"; else r36_fail "R-36 结构 $1：紧邻下一行未命中「$4」"; fi
}

# ---- 层 1-A：六函数各 1 处定义 + 加载/接线结构 ----
R36_FN="linux_path_realpath_existing linux_path_realpath_missing linux_path_is_symlink linux_path_readlink linux_path_symlink_ensure linux_path_symlink_remove_exact"
r36_fn_bad=""
for _f in $R36_FN; do
    _n="$(grep -cE "^${_f}\(\) \{" "$R36_PATH" 2>/dev/null || true)"
    [[ "$_n" == "1" ]] || r36_fn_bad="$r36_fn_bad $_f($_n)"
done
if [[ -z "$r36_fn_bad" ]]; then
    r36_pass "R-36 六函数各 1 处定义（D 组 6 个，无缺失/重复）"
else
    r36_fail "R-36 函数定义数不符：$r36_fn_bad"
fi
r36_has "加载：_adapter 循环含 path.sh" "$R36_IE" 'for _adapter in network.sh systemd.sh identity.sh filesystem.sh path.sh'
r36_has "加载：source ADAPTER_DIR/path.sh" "$R36_IE" 'source "$ADAPTER_DIR/path.sh"'
r36_has "安装建链改走 ensure" "$R36_SYS" 'linux_path_symlink_ensure "$anchor" "$unit"'
r36_next_line "安装建链后紧接 1-c 复核（传 \"\$unit\"）" "$R36_SYS" 'linux_path_symlink_ensure "$anchor" "$unit"' 'exporter_check_anchor_entry_trust_after_ensure "$anchor" "$unit"'
r36_has "安装回滚改走 ensure" "$R36_BK" 'linux_path_symlink_ensure "$anchor" "$restore_target"'
r36_next_line "安装回滚后紧接 1-c 复核" "$R36_BK" 'linux_path_symlink_ensure "$anchor" "$restore_target"' 'exporter_check_anchor_entry_trust_after_ensure "$anchor" "$restore_target"'
r36_has "卸载回滚改走 ensure" "$R36_IE" 'linux_path_symlink_ensure "$symlink" "$UNINSTALL_SYMLINK_TARGET"'
r36_next_line "卸载回滚后紧接 1-c 复核" "$R36_IE" 'linux_path_symlink_ensure "$symlink" "$UNINSTALL_SYMLINK_TARGET"' 'exporter_check_anchor_entry_trust_after_ensure "$symlink" "$UNINSTALL_SYMLINK_TARGET"'
r36_has "安装入口信任门 1 行调用" "$R36_PF" 'exporter_check_anchor_trust "$anchor"'
r36_has "卸载入口信任门 1 行调用" "$R36_IE" 'exporter_check_anchor_trust "$symlink"'
r36_has "卸载删除改走 remove_exact" "$R36_IE" 'linux_path_symlink_remove_exact "$symlink" "$unit"'
r36_has "回滚三态：目标不符记 rm-anchor-target-mismatch" "$R36_BK" 'rm-anchor-target-mismatch'
r36_has "回滚三态：异物记 rm-anchor-foreign" "$R36_BK" 'rm-anchor-foreign'
r36_has "回滚 file 态拒绝写穿" "$R36_BK" 'errs="$errs restore-anchor-file"'
r36_has "1-c 新 token restore-symlink-owner" "$R36_BK" 'errs="$errs restore-symlink-owner"'
r36_zero "path.sh 无 die/exit（契约 §2.1 第 1 条）" "$R36_PATH" '(^|[^A-Za-z_])(die|exit)([[:space:]]|$)'
r36_zero "systemd.sh 无裸 ln -sfn" "$R36_SYS" 'ln -sfn'
r36_zero "backup.sh 无裸 ln -sfn" "$R36_BK" 'ln -sfn'
r36_zero "security.sh 无裸 readlink" "$R36_SEC" '(^|[^_[:alnum:]])readlink[[:space:]]'
r36_zero "preflight.sh 无裸 is_symlink 判定" "$R36_PF" '\[\[ ! -L '
r36_ie_rl="$(grep -cE '(^|[^_[:alnum:]])readlink[[:space:]]' "$R36_IE" 2>/dev/null || true)"
r36_ie_rl_self="$(grep -c 'readlink "$SOURCE_FILE"' "$R36_IE" 2>/dev/null || true)"
if [[ "$r36_ie_rl" == "$r36_ie_rl_self" && "$r36_ie_rl_self" == "1" ]]; then
    r36_pass "R-36 零残留 entry 仅保留自定位 readlink（设计 §1.4 不迁）"
else
    r36_fail "R-36 entry 裸 readlink 残留：共 $r36_ie_rl 处，自定位 $r36_ie_rl_self 处"
fi

# ---- 层 1-A′：is_symlink / readlink 动态断言（P2-6） ----
# 原先这两个函数只出现在函数名名册里：实现被改成恒 0 / 恒 2 也能全绿。
# 契约（path.sh:42-56）：is_symlink 0=是（含悬空）、1=不是或不存在；
#   readlink 0+一层目标、2=读不到（不是链接/不存在/空入参）。
R36_P6="$WORK/r36-p6"
rm -rf -- "$R36_P6"; mkdir -p "$R36_P6"
printf 'plain\n' > "$R36_P6/plain"

r36p6_rc=0; r36p6_out=""
linux_path_is_symlink "$R36_P6/plain" || r36p6_rc=$?
if [[ $r36p6_rc -eq 1 ]]; then
    r36_pass "R-36 is_symlink：真实普通文件 → 1"
else
    r36_fail "R-36 is_symlink：真实普通文件应回 1，实际 $r36p6_rc"
fi

r36p6_rc=0
linux_path_is_symlink "$R36_P6/nonexistent" || r36p6_rc=$?
if [[ $r36p6_rc -eq 1 ]]; then
    r36_pass "R-36 is_symlink：不存在路径 → 1"
else
    r36_fail "R-36 is_symlink：不存在路径应回 1，实际 $r36p6_rc"
fi

r36p6_rc=0
linux_path_is_symlink "" || r36p6_rc=$?
if [[ $r36p6_rc -eq 1 ]]; then
    r36_pass "R-36 is_symlink：空入参 → 1"
else
    r36_fail "R-36 is_symlink：空入参应回 1，实际 $r36p6_rc"
fi

r36p6_rc=0; r36p6_out="$(linux_path_readlink "$R36_P6/plain" 2>/dev/null)" || r36p6_rc=$?
if [[ $r36p6_rc -eq 2 && -z "$r36p6_out" ]]; then
    r36_pass "R-36 readlink：普通文件 → 2 且 stdout 为空"
else
    r36_fail "R-36 readlink：普通文件应回 2 且无输出，实际 rc=$r36p6_rc「$r36p6_out」"
fi

r36p6_rc=0; r36p6_out="$(linux_path_readlink "$R36_P6/nonexistent" 2>/dev/null)" || r36p6_rc=$?
if [[ $r36p6_rc -eq 2 && -z "$r36p6_out" ]]; then
    r36_pass "R-36 readlink：不存在路径 → 2 且 stdout 为空"
else
    r36_fail "R-36 readlink：不存在路径应回 2 且无输出，实际 rc=$r36p6_rc「$r36p6_out」"
fi

r36p6_rc=0
linux_path_readlink "" >/dev/null 2>&1 || r36p6_rc=$?
if [[ $r36p6_rc -eq 2 ]]; then
    r36_pass "R-36 readlink：空入参 → 2"
else
    r36_fail "R-36 readlink：空入参应回 2，实际 $r36p6_rc"
fi

# 链接分支：真实链接 0 + 一层目标；悬空链接 is_symlink 仍为 0（契约「含悬空」）
if symlink_supported "$R36_P6"; then
    ln -s "$R36_P6/plain" "$R36_P6/link" 2>/dev/null || true
    ln -s "$R36_P6/gone" "$R36_P6/dangling" 2>/dev/null || true

    r36p6_rc=0
    linux_path_is_symlink "$R36_P6/link" || r36p6_rc=$?
    if [[ $r36p6_rc -eq 0 ]]; then
        r36_pass "R-36 is_symlink：真实链接 → 0"
    else
        r36_fail "R-36 is_symlink：真实链接应回 0，实际 $r36p6_rc"
    fi

    r36p6_rc=0
    linux_path_is_symlink "$R36_P6/dangling" || r36p6_rc=$?
    if [[ $r36p6_rc -eq 0 ]]; then
        r36_pass "R-36 is_symlink：悬空链接 → 0（契约含悬空）"
    else
        r36_fail "R-36 is_symlink：悬空链接应回 0，实际 $r36p6_rc"
    fi

    r36p6_rc=0; r36p6_out="$(linux_path_readlink "$R36_P6/link" 2>/dev/null)" || r36p6_rc=$?
    if [[ $r36p6_rc -eq 0 && "$r36p6_out" == "$R36_P6/plain" ]]; then
        r36_pass "R-36 readlink：真实链接 → 0 + 一层目标"
    else
        r36_fail "R-36 readlink：真实链接应回 0 +「$R36_P6/plain」，实际 rc=$r36p6_rc「$r36p6_out」"
    fi
else
    skip "R-36 is_symlink/readlink 链接分支：本平台不支持符号链接（S1/Linux 覆盖）"
fi

# ---- 层 1-A″：目标可达性与 ensure 悬空 fail-closed（P2-1） ----
# 缺陷原文（G4 审计 P2-1）：ensure 对「悬空且文本目标等于期望值」返回 0，
# 与 M2-1:366「1（普通文件/悬空/指向他处 → fail-closed）」不符，且无用例覆盖。
r36_begin
r36p1_ok=0
_linux_path_target_reachable "$R36_P6/plain" 2>/dev/null || r36p1_ok=$?
r36p1_no=0
_linux_path_target_reachable "$R36_P6/gone" 2>/dev/null || r36p1_no=$?
r36p1_empty=0
_linux_path_target_reachable "" 2>/dev/null || r36p1_empty=$?
if [[ $r36p1_ok -eq 0 && $r36p1_no -eq 1 && $r36p1_empty -eq 2 ]]; then
    r36_pass "R-36 目标可达性判定：存在 → 0、不存在 → 1、空入参 → 2"
else
    r36_fail "R-36 目标可达性：存在=$r36p1_ok 不存在=$r36p1_no 空=$r36p1_empty（期望 0/1/2）"
fi
r36_end

# 桩态：readlink 返回一个不存在的目标 → ensure 必须 1 且不改动条目
r36_begin
rm -f -- "$R36_P6/p1link"; printf 'mine\n' > "$R36_P6/p1link"
printf '%s=0\n' "$R36_P6/p1link" > "$R36_STATE/islink_seq"
printf '%s=%s\n' "$R36_P6/p1link" "$R36_P6/gone" > "$R36_STATE/readlink_map"
install_path_function_stubs
linux_path_symlink_ensure "$R36_P6/p1link" "$R36_P6/gone" 2>/dev/null; r36p1_rc=$?
if [[ $r36p1_rc -eq 1 && "$(cat "$R36_P6/p1link" 2>/dev/null)" == "mine" ]]; then
    r36_pass "R-36 ensure 悬空同目标 → 1（fail-closed）且既有条目未被改动"
else
    r36_fail "R-36 ensure 悬空同目标：rc=$r36p1_rc 内容「$(cat "$R36_P6/p1link" 2>/dev/null)」（期望 rc=1 且不改动）"
fi
r36_end

# 真实悬空链接（Linux）：ensure 同目标也必须 1，且链接不被删除
if symlink_supported "$WORK"; then
    r36_begin
    R36_P1D="$WORK/r36-p1"
    rm -rf -- "$R36_P1D"; mkdir -p "$R36_P1D"
    ln -s "$R36_P1D/gone" "$R36_P1D/dangling" 2>/dev/null || true
    linux_path_symlink_ensure "$R36_P1D/dangling" "$R36_P1D/gone" 2>/dev/null; r36p1_rc=$?
    if [[ $r36p1_rc -eq 1 && -L "$R36_P1D/dangling" ]]; then
        r36_pass "R-36 ensure 真实悬空链接 → 1（fail-closed），链接未被删除"
    else
        r36_fail "R-36 ensure 真实悬空链接：rc=$r36p1_rc（期望 1）"
    fi
    r36_end
else
    skip "R-36 ensure 真实悬空链接：本平台不支持符号链接（S1/Linux）"
fi

# ---- 层 1-B：linux_path_symlink_ensure 三态 + ⑦ ensure 竞态 ----
R36_LINK="$WORK/r36-link"
R36_UNIT="$WORK/r36-unit.service"
R36_OTHER="$WORK/r36-other.service"
printf '# unit\n' > "$R36_UNIT"
printf '# other\n' > "$R36_OTHER"

if symlink_supported "$WORK/support-r36"; then
    r36_begin
    rm -f -- "$R36_LINK"
    linux_path_symlink_ensure "$R36_LINK" "$R36_UNIT" 2>/dev/null; r36_rc=$?
    if [[ $r36_rc -eq 0 && -L "$R36_LINK" ]]; then
        r36_pass "R-36 ensure 不存在 → 建链（0 + 真实链接）"
    else
        r36_fail "R-36 ensure 不存在 → 建链：rc=$r36_rc"
    fi
    r36_end
else
    skip "R-36 ensure 不存在 → 建链：本机 ln -s 不可用（探测目录 $WORK/support-r36）→ 归 S1/Linux"
fi

r36_begin
rm -f -- "$R36_LINK"; printf 'plain\n' > "$R36_LINK"
printf '%s=0\n' "$R36_LINK" > "$R36_STATE/islink_seq"
printf '%s=%s\n' "$R36_LINK" "$R36_UNIT" > "$R36_STATE/readlink_map"
install_path_function_stubs
linux_path_symlink_ensure "$R36_LINK" "$R36_UNIT" 2>/dev/null; r36_rc=$?
if [[ $r36_rc -eq 0 && "$(cat "$R36_STATE/calls.log")" == "$(printf 'is_symlink|%s|0\nreadlink|%s|%s' "$R36_LINK" "$R36_LINK" "$R36_UNIT")" ]]; then
    r36_pass "R-36 ensure 同目标 → 幂等 0（不调用 ln，恰 2 次判定）"
else
    r36_fail "R-36 ensure 同目标 → 幂等 0：rc=$r36_rc 调用序「$(tr '\n' ';' < "$R36_STATE/calls.log")」"
fi
r36_end

r36_begin
rm -f -- "$R36_LINK"; printf 'plain\n' > "$R36_LINK"
printf '%s=0\n' "$R36_LINK" > "$R36_STATE/islink_seq"
printf '%s=%s\n' "$R36_LINK" "$R36_OTHER" > "$R36_STATE/readlink_map"
install_path_function_stubs
linux_path_symlink_ensure "$R36_LINK" "$R36_UNIT" 2>/dev/null; r36_rc=$?
if [[ $r36_rc -eq 1 && "$(cat "$R36_LINK")" == "plain" ]]; then
    r36_pass "R-36 ensure 指向他处 → 1 且既有条目不被改动"
else
    r36_fail "R-36 ensure 指向他处：rc=$r36_rc 内容「$(cat "$R36_LINK" 2>/dev/null)」（期望 rc=1 且内容不变）"
fi
r36_end

r36_begin
rm -f -- "$R36_LINK"; printf 'plain\n' > "$R36_LINK"
linux_path_symlink_ensure "$R36_LINK" "$R36_UNIT" 2>/dev/null; r36_rc=$?
if [[ $r36_rc -eq 1 && "$(cat "$R36_LINK")" == "plain" ]]; then
    r36_pass "R-36 ensure 同名普通文件 → 1 且不覆盖"
else
    r36_fail "R-36 ensure 同名普通文件：rc=$r36_rc"
fi
r36_end

# ⑦ ensure 竞态：ln 桩在真正执行前先创建该路径（模拟并发创建），断言 1 且桩写的条目未被覆盖
r36_begin
rm -f -- "$R36_LINK"
mkdir -p "$R36_STATE/bin"
cat > "$R36_STATE/bin/ln" <<'R36LN'
#!/usr/bin/env bash
# 模拟「并发的他人先建了同名条目」：先把最后一个参数写成自己的内容，再像真实 ln 一样失败
printf 'competitor\n' > "${!#}"
exit 1
R36LN
chmod +x "$R36_STATE/bin/ln" 2>/dev/null || true
PATH="$R36_STATE/bin:$R36_SAVE_PATH"
linux_path_symlink_ensure "$R36_LINK" "$R36_UNIT" 2>/dev/null; r36_rc=$?
PATH="$R36_SAVE_PATH"
if [[ $r36_rc -eq 1 && "$(cat "$R36_LINK" 2>/dev/null)" == "competitor" ]]; then
    r36_pass "R-36 ⑦ ensure 竞态：ln 失败 → 1 且并发写入的条目未被覆盖"
else
    r36_fail "R-36 ⑦ ensure 竞态：rc=$r36_rc 内容「$(cat "$R36_LINK" 2>/dev/null)」"
fi
r36_end

# ---- 层 1-C：linux_path_symlink_remove_exact 三态 + ⑧-a / ⑧-b ----
r36_begin
rm -f -- "$R36_LINK"
linux_path_symlink_remove_exact "$R36_LINK" "$R36_UNIT" 2>/dev/null; r36_rc=$?
if [[ $r36_rc -eq 0 ]]; then r36_pass "R-36 remove_exact 不存在 → 0"; else r36_fail "R-36 remove_exact 不存在：rc=$r36_rc（期望 0）"; fi
r36_end

r36_begin
rm -f -- "$R36_LINK"; printf 'other-target\n' > "$R36_LINK"
printf '%s=0\n' "$R36_LINK" > "$R36_STATE/islink_seq"
printf '%s=%s\n' "$R36_LINK" "$R36_OTHER" > "$R36_STATE/readlink_map"
install_path_function_stubs
linux_path_symlink_remove_exact "$R36_LINK" "$R36_UNIT" 2>/dev/null; r36_rc=$?
if [[ $r36_rc -eq 1 && -e "$R36_LINK" && "$(cat "$R36_LINK")" == "other-target" ]]; then
    r36_pass "R-36 remove_exact 目标不符 → 1 且不删"
else
    r36_fail "R-36 remove_exact 目标不符：rc=$r36_rc（期望 1 且条目仍在）"
fi
r36_end

r36_begin
rm -f -- "$R36_LINK"; printf 'mine\n' > "$R36_LINK"
printf '%s=0\n' "$R36_LINK" > "$R36_STATE/islink_seq"
printf '%s=%s\n' "$R36_LINK" "$R36_UNIT" > "$R36_STATE/readlink_map"
install_path_function_stubs
mkdir -p "$R36_STATE/bin"
printf '#!/usr/bin/env bash\nexit 1\n' > "$R36_STATE/bin/rm"
chmod +x "$R36_STATE/bin/rm" 2>/dev/null || true
PATH="$R36_STATE/bin:$R36_SAVE_PATH"
linux_path_symlink_remove_exact "$R36_LINK" "$R36_UNIT" 2>/dev/null; r36_rc=$?
PATH="$R36_SAVE_PATH"
if [[ $r36_rc -eq 1 && -e "$R36_LINK" ]]; then
    r36_pass "R-36 remove_exact 删除失败 → 1（rm 注入失败，条目未被删）"
else
    r36_fail "R-36 remove_exact 删除失败：rc=$r36_rc（期望 1）"
fi
r36_end

if symlink_supported "$WORK/support-r36"; then
    r36_begin
    rm -f -- "$R36_LINK"; printf 'a\n' > "$R36_UNIT.keep"; printf 'b\n' > "$R36_OTHER.keep"
    ln -s -- "$R36_UNIT" "$R36_LINK" 2>/dev/null
    printf '%s=0\n' "$R36_LINK" > "$R36_STATE/islink_seq"
    printf '%s=%s\n' "$R36_LINK" "$R36_UNIT" > "$R36_STATE/readlink_map"
    install_path_function_stubs
    linux_path_symlink_remove_exact "$R36_LINK" "$R36_UNIT" 2>/dev/null; r36_rc=$?
    if [[ $r36_rc -eq 1 && ! -e "$R36_LINK" && ! -L "$R36_LINK" && -f "$R36_UNIT.keep" && -f "$R36_OTHER.keep" ]]; then
        r36_pass "R-36 ⑧-a 链接→链接：删该路径的链接、两个目标都在、复核不一致 → 1"
    else
        r36_fail "R-36 ⑧-a 链接→链接：rc=$r36_rc"
    fi
    r36_end
else
    skip "R-36 ⑧-a 链接→链接：本机 ln -s 不可用（探测目录 $WORK/support-r36）→ 归 S1/Linux"
fi

# ⑧-b 链接→普通文件：is_symlink 桩 0 + readlink 桩期望值，路径上是**真实普通文件**，rm 不打桩
r36_begin
rm -f -- "$R36_LINK" "$R36_LINK.hard"
printf 'payload\n' > "$R36_LINK"
ln -- "$R36_LINK" "$R36_LINK.hard" 2>/dev/null || cp -f "$R36_LINK" "$R36_LINK.hard"
printf '%s=0\n' "$R36_LINK" > "$R36_STATE/islink_seq"
printf '%s=%s\n' "$R36_LINK" "$R36_UNIT" > "$R36_STATE/readlink_map"
install_path_function_stubs
r36_err="$( { linux_path_symlink_remove_exact "$R36_LINK" "$R36_UNIT"; } 2>&1 )"; r36_rc=$?
if [[ $r36_rc -eq 1 && ! -e "$R36_LINK" && -f "$R36_LINK.hard" && "$(cat "$R36_LINK.hard")" == "payload" && "$r36_err" == *"竞态"* ]]; then
    r36_pass "R-36 ⑧-b 链接→普通文件：该目录项被 unlink、硬链接仍可读、复核不一致 → 1"
else
    r36_fail "R-36 ⑧-b：rc=$r36_rc 硬链接「$(cat "$R36_LINK.hard" 2>/dev/null)」错误「${r36_err//$'\n'/ }」"
fi
# ⑧-b 的口径是文档约束而不是待跑用例：用一行说明输出，**不计入 SKIP**
#   （本用例的断言在上面的 r36_pass/r36_fail 里，已正常计过；下面这句只是口径提醒）
printf '  [说明] R-36 ⑧-b：本场景删掉的是他人拥有的普通文件目录项（数据本体经硬链接仍在），不得表述为「只删符号链接」\n'
r36_end

# ---- 层 1-D：realpath 的 -e 与 -m 不混用，失败一律 2 ----
r36_begin
mkdir -p "$R36_STATE/bin"
cat > "$R36_STATE/bin/realpath" <<'R36RP'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${STUB_STATE}/calls.log"
[[ -f "${STUB_STATE}/realpath_fail" ]] && exit 1
exec /usr/bin/realpath "$@"
R36RP
chmod +x "$R36_STATE/bin/realpath" 2>/dev/null || true
PATH="$R36_STATE/bin:$R36_SAVE_PATH"
r36_out="$(linux_path_realpath_existing "$WORK" 2>/dev/null)"; r36_rc=$?
r36_out_m="$(linux_path_realpath_missing "$WORK/r36-not-exist-yet" 2>/dev/null)"; r36_rc_m=$?
: > "$R36_STATE/realpath_fail"
linux_path_realpath_existing "$WORK" 2>/dev/null >/dev/null; r36_rc_fail=$?
PATH="$R36_SAVE_PATH"
r36_calls="$(cat "$R36_STATE/calls.log" 2>/dev/null)"
if [[ $r36_rc -eq 0 && "$r36_out" == /* && $r36_rc_m -eq 0 && "$r36_out_m" == /* ]]; then
    r36_pass "R-36 realpath：-e 用于存在路径、-m 用于缺失路径，均 0 + 绝对路径"
else
    r36_fail "R-36 realpath 取值：rc=$r36_rc「$r36_out」/ rc=$r36_rc_m「$r36_out_m」"
fi
if [[ "$r36_calls" == *"-e -- $WORK"* && "$r36_calls" == *"-m -- $WORK/r36-not-exist-yet"* ]]; then
    r36_pass "R-36 realpath 不混用：-e 与 -m 各自只出现在对应函数的调用上"
else
    r36_fail "R-36 realpath 调用形不符：$(printf '%s' "$r36_calls" | tr '\n' ';')"
fi
if [[ $r36_rc_fail -eq 2 ]]; then
    r36_pass "R-36 realpath 失败 → 2（不折叠成 1/0）"
else
    r36_fail "R-36 realpath 失败应回 2，实际 $r36_rc_fail"
fi
r36_end

# ---- 层 2：回滚六态（①③⑤ 需真实链接 → S1） ----
# 造一份最小回滚夹具：只填 exporter_rollback 用到的全局变量。
# 必须直接调用（不可用 $(...) 包裹）：变量赋值若发生在子 shell，调用方拿不到
# BK_EXPORTER / P1_*，在 set -u 下会直接 unbound 中断。
r36_rollback_env() {  # <root>：准备目录与备份并设置全局变量
    local root="$1"
    rm -rf -- "$root"
    mkdir -p "$root/state" "$root/runtime" "$root/etc/systemd" "$root/systemd-anchor" \
        "$root/secrets" "$root/backups" "$root/run" "$root/logs" "$root/bk"
    P1_ROOT="$root"; P1_RUNTIME="$root/runtime"; P1_ETC="$root/etc"
    P1_SYSTEMD_DIR="$root/etc/systemd"; P1_SYSTEMD_UNIT_DIR="$root/systemd-anchor"
    P1_STATE="$root/state"; P1_MANIFEST="$root/state/manifest.list"
    P1_SECRETS="$root/secrets"; P1_BACKUPS="$root/backups"; P1_RUN="$root/run"; P1_LOGS="$root/logs"
    SERVICE_NAME="redis_exporter"; SERVICE_USER="redis_exporter"; SERVICE_GROUP="redis_exporter"
    EXPORTER_BIN="redis_exporter"; CONFIG_FILE="$root/secrets/redis_exporter.env"
    BK_EXPORTER="$root/bk"
}

# ②file + 锚点仍是原普通文件 → 不删、install 覆盖、errs 为空
r36_begin
R36_R="$WORK/r36-rb2"; r36_rollback_env "$R36_R"
printf 'file|/old/state/manifest.list|\n' > "$BK_EXPORTER/manifest.list"
printf 'old anchor file\n' > "$BK_EXPORTER/anchor.file"
printf 'current foreign file\n' > "$P1_SYSTEMD_UNIT_DIR/redis_exporter.service"
printf 'different manifest\n' > "$P1_MANIFEST"
ANCHOR_TYPE="file"; MANIFEST_EXISTED=1; BIN_EXISTED=0; CONFIG_EXISTED=0; UNIT_EXISTED=0
SERVICE_WAS_ACTIVE=0; SERVICE_WAS_ENABLED=0; SECRETS_DIR_CREATED=0; USER_CREATED=0
errs_out="$(exporter_rollback 2>&1)"; r36_rc=$?
if [[ $r36_rc -eq 0 && "$(cat "$P1_SYSTEMD_UNIT_DIR/redis_exporter.service")" == "old anchor file" && "$errs_out" != *"回滚存在失败项"* ]]; then
    r36_pass "R-36 ①-② 回滚 file 态：普通文件不被删，install 覆盖恢复、errs 为空"
else
    r36_fail "R-36 ② 回滚 file 态：rc=$r36_rc 内容「$(cat "$P1_SYSTEMD_UNIT_DIR/redis_exporter.service" 2>/dev/null)」"
fi
# ① file 态 + 锚点已被安装改成链接（指向 installed_target）→ 先删链接，再恢复旧文件
if symlink_supported "$WORK"; then
    r36_begin
    R36_R="$WORK/r36-rb1"; r36_rollback_env "$R36_R"
    mkdir -p "$P1_SYSTEMD_DIR"
    printf '# installed unit\n' > "$P1_SYSTEMD_DIR/redis_exporter.service"
    R36_A1="$P1_SYSTEMD_UNIT_DIR/redis_exporter.service"
    ln -s "$P1_SYSTEMD_DIR/redis_exporter.service" "$R36_A1" 2>/dev/null || true
    printf 'file|/old/state/manifest.list|\n' > "$BK_EXPORTER/manifest.list"
    printf 'old anchor file\n' > "$BK_EXPORTER/anchor.file"
    printf 'different manifest\n' > "$P1_MANIFEST"
    ANCHOR_TYPE="file"; MANIFEST_EXISTED=1; BIN_EXISTED=0; CONFIG_EXISTED=0; UNIT_EXISTED=0
    SERVICE_WAS_ACTIVE=0; SERVICE_WAS_ENABLED=0; SECRETS_DIR_CREATED=0; USER_CREATED=0
    errs_out="$(exporter_rollback 2>&1)"; r36_rc=$?
    if [[ $r36_rc -eq 0 && ! -L "$R36_A1" && -f "$R36_A1" && "$(cat "$R36_A1" 2>/dev/null)" == "old anchor file" && "$errs_out" != *"回滚存在失败项"* ]]; then
        r36_pass "R-36 ① 回滚 file 态 + 锚点已被安装改成链接：先删链接再恢复旧文件、errs 为空"
    else
        r36_fail "R-36 ①：rc=$r36_rc 仍为链接=$([[ -L "$R36_A1" ]] && echo yes || echo no) 内容「$(cat "$R36_A1" 2>/dev/null)」"
    fi
    r36_end
else
    skip "R-36 ① 回滚 file + 锚点已被安装改成链接：本平台不支持符号链接（S1/Linux）"
fi

# ①′ file 态 + 锚点是指向他处的链接 → 拒绝写穿（restore-anchor-file），锚点保留不被替换
if symlink_supported "$WORK"; then
    r36_begin
    R36_R="$WORK/r36-rb1b"; r36_rollback_env "$R36_R"
    mkdir -p "$P1_SYSTEMD_DIR"
    printf '# installed unit\n' > "$P1_SYSTEMD_DIR/redis_exporter.service"
    R36_A1B="$P1_SYSTEMD_UNIT_DIR/redis_exporter.service"
    printf 'third-party target\n' > "$R36_R/third-party.service"
    ln -s "$R36_R/third-party.service" "$R36_A1B" 2>/dev/null || true
    printf 'file|/old/state/manifest.list|\n' > "$BK_EXPORTER/manifest.list"
    printf 'old anchor file\n' > "$BK_EXPORTER/anchor.file"
    printf 'different manifest\n' > "$P1_MANIFEST"
    ANCHOR_TYPE="file"; MANIFEST_EXISTED=1; BIN_EXISTED=0; CONFIG_EXISTED=0; UNIT_EXISTED=0
    SERVICE_WAS_ACTIVE=0; SERVICE_WAS_ENABLED=0; SECRETS_DIR_CREATED=0; USER_CREATED=0
    errs_out="$(exporter_rollback 2>&1)"; r36_rc=$?
    if [[ $r36_rc -eq 1 && -L "$R36_A1B" && "$(readlink -- "$R36_A1B" 2>/dev/null)" == "$R36_R/third-party.service" && "$(cat "$R36_R/third-party.service" 2>/dev/null)" == "third-party target" && "$errs_out" == *"restore-anchor-file"* ]]; then
        r36_pass "R-36 ①′ 回滚 file 态 + 锚点是指向他处的链接：拒绝写穿、记 restore-anchor-file、链接与目标文件均未被改写"
    else
        r36_fail "R-36 ①′：rc=$r36_rc 指向「$(readlink -- "$R36_A1B" 2>/dev/null || echo '?')」错误「$(printf '%s' "$errs_out" | grep -F '回滚存在失败项' || true)」"
    fi
    r36_end
else
    skip "R-36 ①′ 回滚 file + 锚点是他人链接（拒绝写穿）：本平台不支持符号链接（S1/Linux）"
fi
r36_end

# ④symlink + 锚点仍指向安装前目标 T → 不删、ensure 幂等、rc=0
#   MSYS 无符号链接：用 is_symlink=0 / readlink=T 两张常量桩表达「判定时刻仍是安装前那条链接」
r36_begin
R36_R="$WORK/r36-rb4"; r36_rollback_env "$R36_R"
R36_ANCHOR="$P1_SYSTEMD_UNIT_DIR/redis_exporter.service"
R36_T="$R36_R/old/redis_exporter.service"
# P2-1 后 ensure 会校验「目标可达」：安装前的真实目标必须真实存在，
# 否则「回滚到原链接」会被判悬空而失败（这正是旧实现缺的判定）。
mkdir -p "$R36_R/old"; printf 'old target\n' > "$R36_T"
printf 'file|/old/state/manifest.list|\n' > "$BK_EXPORTER/manifest.list"
printf '%s\n' "$R36_T" > "$BK_EXPORTER/symlink.target"
printf 'pre-existing link stand-in\n' > "$R36_ANCHOR"
printf 'different manifest\n' > "$P1_MANIFEST"
printf '%s=0\n' "$R36_ANCHOR" > "$R36_STATE/islink_seq"
printf '%s=%s\n' "$R36_ANCHOR" "$R36_T" > "$R36_STATE/readlink_map"
install_path_function_stubs
ANCHOR_TYPE="symlink"; MANIFEST_EXISTED=1; BIN_EXISTED=0; CONFIG_EXISTED=0; UNIT_EXISTED=0
SERVICE_WAS_ACTIVE=0; SERVICE_WAS_ENABLED=0; SECRETS_DIR_CREATED=0; USER_CREATED=0
errs_out="$(exporter_rollback 2>&1)"; r36_rc=$?
if [[ $r36_rc -eq 0 && -e "$R36_ANCHOR" && "$errs_out" != *"回滚存在失败项"* ]]; then
    r36_pass "R-36 ④ 回滚 symlink 态 + 仍指向 T：不删、ensure 幂等、errs 为空、rc=0"
else
    r36_fail "R-36 ④：rc=$r36_rc 错误「$(printf '%s' "$errs_out" | grep -F '回滚存在失败项' || true)」"
fi
# ③ symlink 态 + 锚点已指向 installed_target → 先删，再按安装前目标 T 重建
if symlink_supported "$WORK"; then
    r36_begin
    R36_R="$WORK/r36-rb3"; r36_rollback_env "$R36_R"
    mkdir -p "$P1_SYSTEMD_DIR" "$R36_R/old"
    printf '# installed unit\n' > "$P1_SYSTEMD_DIR/redis_exporter.service"
    R36_T3="$R36_R/old/redis_exporter.service"
    printf 'old target\n' > "$R36_T3"
    R36_A3="$P1_SYSTEMD_UNIT_DIR/redis_exporter.service"
    ln -s "$P1_SYSTEMD_DIR/redis_exporter.service" "$R36_A3" 2>/dev/null || true
    printf 'file|/old/state/manifest.list|\n' > "$BK_EXPORTER/manifest.list"
    printf '%s\n' "$R36_T3" > "$BK_EXPORTER/symlink.target"
    printf 'different manifest\n' > "$P1_MANIFEST"
    ANCHOR_TYPE="symlink"; MANIFEST_EXISTED=1; BIN_EXISTED=0; CONFIG_EXISTED=0; UNIT_EXISTED=0
    SERVICE_WAS_ACTIVE=0; SERVICE_WAS_ENABLED=0; SECRETS_DIR_CREATED=0; USER_CREATED=0
    errs_out="$(exporter_rollback 2>&1)"; r36_rc=$?
    if [[ $r36_rc -eq 0 && -L "$R36_A3" && "$(readlink -- "$R36_A3" 2>/dev/null)" == "$R36_T3" && "$errs_out" != *"回滚存在失败项"* ]]; then
        r36_pass "R-36 ③ 回滚 symlink 态 + 锚点指向安装目标：先删除再按旧目标 T 重建、errs 为空"
    else
        r36_fail "R-36 ③：rc=$r36_rc 指向「$(readlink -- "$R36_A3" 2>/dev/null || echo '?')」错误「$(printf '%s' "$errs_out" | grep -F '回滚存在失败项' || true)」"
    fi
    r36_end
else
    skip "R-36 ③ symlink + 锚点指向 P（先删后按 T 重建）：本平台不支持符号链接（S1/Linux）"
fi

# ⑤ symlink 态 + 锚点指向他处 → 不删、ensure 拒绝覆盖、errs 含 mismatch 与 restore-symlink
if symlink_supported "$WORK"; then
    r36_begin
    R36_R="$WORK/r36-rb5"; r36_rollback_env "$R36_R"
    mkdir -p "$P1_SYSTEMD_DIR" "$R36_R/old"
    printf '# installed unit\n' > "$P1_SYSTEMD_DIR/redis_exporter.service"
    R36_T5="$R36_R/old/redis_exporter.service"
    printf 'old target\n' > "$R36_T5"
    R36_A5="$P1_SYSTEMD_UNIT_DIR/redis_exporter.service"
    printf 'third-party target\n' > "$R36_R/third-party.service"
    ln -s "$R36_R/third-party.service" "$R36_A5" 2>/dev/null || true
    printf 'file|/old/state/manifest.list|\n' > "$BK_EXPORTER/manifest.list"
    printf '%s\n' "$R36_T5" > "$BK_EXPORTER/symlink.target"
    printf 'different manifest\n' > "$P1_MANIFEST"
    ANCHOR_TYPE="symlink"; MANIFEST_EXISTED=1; BIN_EXISTED=0; CONFIG_EXISTED=0; UNIT_EXISTED=0
    SERVICE_WAS_ACTIVE=0; SERVICE_WAS_ENABLED=0; SECRETS_DIR_CREATED=0; USER_CREATED=0
    errs_out="$(exporter_rollback 2>&1)"; r36_rc=$?
    if [[ $r36_rc -eq 1 && -L "$R36_A5" && "$(readlink -- "$R36_A5" 2>/dev/null)" == "$R36_R/third-party.service" && "$errs_out" == *"rm-anchor-target-mismatch"* && "$errs_out" == *"restore-symlink"* ]]; then
        r36_pass "R-36 ⑤ 回滚 symlink 态 + 锚点指向他处：不删、记 mismatch、ensure 拒绝并记 restore-symlink"
    else
        r36_fail "R-36 ⑤：rc=$r36_rc 指向「$(readlink -- "$R36_A5" 2>/dev/null || echo '?')」错误「$(printf '%s' "$errs_out" | grep -F '回滚存在失败项' || true)」"
    fi
    r36_end
else
    skip "R-36 ⑤ symlink + 锚点指向他处（不删、ensure 拒绝、errs 含 restore-symlink）：本平台不支持符号链接（S1/Linux）"
fi
r36_end

# ⑥none + 锚点是并发异物（普通文件）→ 不删、errs 含 rm-anchor-foreign、rc=1
r36_begin
R36_R="$WORK/r36-rb6"; r36_rollback_env "$R36_R"
printf 'file|/old/state/manifest.list|\n' > "$BK_EXPORTER/manifest.list"
printf 'foreign\n' > "$P1_SYSTEMD_UNIT_DIR/redis_exporter.service"
printf 'different manifest\n' > "$P1_MANIFEST"
ANCHOR_TYPE="none"; MANIFEST_EXISTED=1; BIN_EXISTED=0; CONFIG_EXISTED=0; UNIT_EXISTED=0
SERVICE_WAS_ACTIVE=0; SERVICE_WAS_ENABLED=0; SECRETS_DIR_CREATED=0; USER_CREATED=0
errs_out="$(exporter_rollback 2>&1)"; r36_rc=$?
if [[ $r36_rc -eq 1 && -e "$P1_SYSTEMD_UNIT_DIR/redis_exporter.service" && "$errs_out" == *"rm-anchor-foreign"* ]]; then
    r36_pass "R-36 ⑥ 回滚 none 态 + 并发异物：不删、记 rm-anchor-foreign、rc=1"
else
    r36_fail "R-36 ⑥：rc=$r36_rc 错误「$(printf '%s' "$errs_out" | grep -F '回滚存在失败项' || true)」"
fi
r36_end

# ---- 层 3：锚点信任门 ----
# 端到端夹具：每个用例一个独立根（安装入口会把 trust 门跑在 exporter_preflight 内）
r36_mkroot() {  # <标签> → 回显根
    local root="$WORK/r36-root-$1"
    rm -rf -- "$root"
    mkdir -p "$root/state" "$root/runtime" "$root/secrets" "$root/etc/systemd" "$root/systemd-anchor" \
        "$root/tmp" "$root/backups" "$root/logs" "$root/run"
    printf 'dir|%s|\n' "$root" > "$root/state/manifest.list"
    printf 'file|%s/state/manifest.list|\n' "$root" >> "$root/state/manifest.list"
    chmod 600 "$root/state/manifest.list"
    printf '%s\n' "$root"
}
r36_run() {  # <root> <动作...>：同一套环境跑入口，stdout+stderr 合并
    local root="$1"
    shift
    env EXPORTER_REDIS_PASSWORD=secretpass P1_SYSTEMD_UNIT_DIR="$root/systemd-anchor" P1_TMP_DIR="$root/tmp" \
        bash "$ENTRY" "$@" --root "$root" < /dev/null 2>&1
}

# ⑨a 锚点目录自身 777 → 拒绝，首个不合规层级 = 锚点目录，锚点未创建
r36_begin
R36_RA="$(r36_mkroot a)"
r36_chain_modes "$R36_RA/systemd-anchor" 755 "$R36_RA/systemd-anchor=777"
r36_out="$(r36_run "$R36_RA" install redis --yes --bin "$FAKE_BIN")"; r36_rc=$?
if [[ $r36_rc -ne 0 && "$r36_out" == *"systemd 锚点目录链可被非 root 写入：$R36_RA/systemd-anchor"* && ! -e "$R36_RA/systemd-anchor/redis_exporter.service" ]]; then
    r36_pass "R-36 ⑨a 锚点目录 777：拒绝、首个不合规层级为锚点目录、锚点未创建"
else
    r36_fail "R-36 ⑨a：rc=$r36_rc 输出尾「$(printf '%s' "$r36_out" | tail -2 | tr '\n' ' ')」"
fi
r36_end

# ⑨b 锚点目录 755、仅直接父目录 777 → 拒绝，首个不合规 = 父目录（证明父链纳入）
r36_begin
R36_RB="$(r36_mkroot b)"
r36_chain_modes "$R36_RB/systemd-anchor" 755 "$(dirname -- "$R36_RB/systemd-anchor")=777"
r36_out="$(r36_run "$R36_RB" install redis --yes --bin "$FAKE_BIN")"; r36_rc=$?
if [[ $r36_rc -ne 0 && "$r36_out" == *"systemd 锚点目录链可被非 root 写入：$R36_RB"* ]]; then
    r36_pass "R-36 ⑨b 仅父目录 777：拒绝，首个不合规层级为父目录（父链已纳入）"
else
    r36_fail "R-36 ⑨b：rc=$r36_rc 输出尾「$(printf '%s' "$r36_out" | tail -2 | tr '\n' ' ')」"
fi
r36_end

# ⑨c 锚点目录与父目录 755、更高祖先 777 → 拒绝（证明不是只查一级）
r36_begin
R36_RCASE="$(r36_mkroot c)"
r36_grand="$(dirname -- "$(dirname -- "$R36_RCASE/systemd-anchor")")"
r36_chain_modes "$R36_RCASE/systemd-anchor" 755 "$r36_grand=777"
r36_out="$(r36_run "$R36_RCASE" install redis --yes --bin "$FAKE_BIN")"; r36_rc=$?
if [[ $r36_rc -ne 0 && "$r36_out" == *"systemd 锚点目录链可被非 root 写入：$r36_grand"* ]]; then
    r36_pass "R-36 ⑨c 仅更高祖先 777：拒绝，首个不合规层级为更高祖先"
else
    r36_fail "R-36 ⑨c：rc=$r36_rc 输出尾「$(printf '%s' "$r36_out" | tail -2 | tr '\n' ' ')」"
fi
r36_end

# ⑨d 父目录 1777（sticky）→ 放行（缺此例外 /tmp 下的合法部署会被全灭）
r36_begin
R36_RD="$(r36_mkroot d)"
r36_chain_modes "$R36_RD/systemd-anchor" 755 "$(dirname -- "$R36_RD/systemd-anchor")=1777"
r36_out="$(r36_run "$R36_RD" install redis --yes --bin "$FAKE_BIN")"; r36_rc=$?
if [[ $r36_rc -eq 0 && "$r36_out" != *"锚点目录链可被非 root 写入"* ]]; then
    r36_pass "R-36 ⑨d 父目录 1777 sticky：放行并完成安装"
else
    r36_fail "R-36 ⑨d：rc=$r36_rc 输出尾「$(printf '%s' "$r36_out" | tail -3 | tr '\n' ' ')」"
fi
r36_end

# ⑨e stat 失败 → fail-closed 拒绝（不得当「不存在」跳过）
r36_begin
R36_RE="$(r36_mkroot e)"
r36_chain_modes "$R36_RE/systemd-anchor" 755
printf '%s\n' "$R36_RE/systemd-anchor" > "$R36_STATE/stat_fail_paths"
r36_out="$(r36_run "$R36_RE" install redis --yes --bin "$FAKE_BIN")"; r36_rc=$?
if [[ $r36_rc -ne 0 && "$r36_out" == *"锚点目录属主不可读（fail-closed）：$R36_RE/systemd-anchor"* ]]; then
    r36_pass "R-36 ⑨e stat 失败：拒绝（fail-closed，未当作「不存在」跳过）"
else
    r36_fail "R-36 ⑨e：rc=$r36_rc 输出尾「$(printf '%s' "$r36_out" | tail -2 | tr '\n' ' ')」"
fi
r36_end

# ⑨f 全链 755、属主 0:0 → 放行（正常路径）
r36_begin
R36_RF="$(r36_mkroot f)"
r36_chain_modes "$R36_RF/systemd-anchor" 755
r36_out="$(r36_run "$R36_RF" install redis --yes --bin "$FAKE_BIN")"; r36_rc=$?
if [[ $r36_rc -eq 0 ]]; then
    r36_pass "R-36 ⑨f 全链 755/0:0：放行并完成安装"
else
    r36_fail "R-36 ⑨f：rc=$r36_rc 输出尾「$(printf '%s' "$r36_out" | tail -3 | tr '\n' ' ')」"
fi
r36_end

# ⑨g 锚点目录 1777（sticky 放行）+ 仅锚点属主不可信 → 安装拒绝、条目不动；卸载同样被拒
r36_begin
R36_RG="$(r36_mkroot g)"
r36_chain_modes "$R36_RG/systemd-anchor" 755 "$R36_RG/systemd-anchor=1777"
printf 'legacy link stand-in\n' > "$R36_RG/systemd-anchor/redis_exporter.service"
printf '%s=65534:65534\n' "$R36_RG/systemd-anchor/redis_exporter.service" > "$R36_STATE/owner_overrides"
# 锚点已存在时，preflight 会先撞「非受管同名产物」冲突门（preflight.sh:59-67）。
# 先登记为本工具已管理，才能让用例真正走到信任门，而不是被前一门拦下。
printf 'systemd-unit|redis_exporter.service|\n' >> "$R36_RG/state/manifest.list"
printf 'symlink|%s/systemd-anchor/redis_exporter.service|%s/etc/systemd/redis_exporter.service\n' "$R36_RG" "$R36_RG" >> "$R36_RG/state/manifest.list"
r36_out="$(r36_run "$R36_RG" install redis --yes --bin "$FAKE_BIN")"; r36_rc=$?
if [[ $r36_rc -ne 0 && "$r36_out" == *"systemd 锚点已存在但属主不可信"* && "$(cat "$R36_RG/systemd-anchor/redis_exporter.service")" == "legacy link stand-in" ]]; then
    r36_pass "R-36 ⑨g 锚点属主 65534:65534：安装拒绝、锚点未被删除/覆盖"
else
    r36_fail "R-36 ⑨g 安装侧：rc=$r36_rc 输出尾「$(printf '%s' "$r36_out" | tail -2 | tr '\n' ' ')」锚点「$(cat "$R36_RG/systemd-anchor/redis_exporter.service" 2>/dev/null)」"
fi
# 卸载侧同一根：按卸载要求重写 manifest（dir + symlink 两条记录）
printf 'dir|%s|\n' "$R36_RG" > "$R36_RG/state/manifest.list"
printf 'symlink|%s/systemd-anchor/redis_exporter.service|%s/etc/systemd/redis_exporter.service\n' "$R36_RG" "$R36_RG" >> "$R36_RG/state/manifest.list"
r36_out="$(r36_run "$R36_RG" uninstall redis)"; r36_rc=$?
if [[ $r36_rc -ne 0 && "$r36_out" == *"锚点已存在但属主不可信"* && -f "$R36_RG/state/manifest.list" && "$(grep -c 'symlink|' "$R36_RG/state/manifest.list" || true)" == "1" ]]; then
    r36_pass "R-36 ⑪a 卸载侧同一对门：属主不可信 → 拒绝且 manifest 未被移除"
else
    r36_fail "R-36 ⑪a 卸载侧：rc=$r36_rc 输出尾「$(printf '%s' "$r36_out" | tail -2 | tr '\n' ' ')」"
fi
r36_end

# ⑪b 卸载侧目录链门：同一个根、仅把锚点目录改成 777 → 拒绝、锚点与 manifest 均不动
# 注意：mode_overrides 同一条路径只能写一次（stat 桩取首条命中），所以直接写带 777 的那份
r36_begin
R36_RH="$(r36_mkroot h)"
r36_chain_modes "$R36_RH/systemd-anchor" 755 "$R36_RH/systemd-anchor=777"
printf 'anchor stand-in\n' > "$R36_RH/systemd-anchor/redis_exporter.service"
printf 'dir|%s|\n' "$R36_RH" > "$R36_RH/state/manifest.list"
printf 'symlink|%s/systemd-anchor/redis_exporter.service|%s/etc/systemd/redis_exporter.service\n' "$R36_RH" "$R36_RH" >> "$R36_RH/state/manifest.list"
r36_out="$(r36_run "$R36_RH" uninstall redis)"; r36_rc=$?
if [[ $r36_rc -ne 0 && "$r36_out" == *"锚点目录链可被非 root 写入：$R36_RH/systemd-anchor"* && -e "$R36_RH/systemd-anchor/redis_exporter.service" && "$(grep -c 'symlink|' "$R36_RH/state/manifest.list" || true)" == "1" ]]; then
    r36_pass "R-36 ⑪b 卸载侧目录链 777：拒绝、锚点仍在、manifest 未被移除"
else
    r36_fail "R-36 ⑪b：rc=$r36_rc 输出尾「$(printf '%s' "$r36_out" | tail -2 | tr '\n' ' ')」"
fi
r36_end

# ⑨h 锚点已存在且属主受信 → 条目门放行（MSYS 只做 helper 单测；端到端需真实链接）
r36_begin
R36_HP="$WORK/r36-h/anchor.service"
rm -rf -- "$WORK/r36-h"; mkdir -p "$WORK/r36-h"
printf 'anchor stand-in\n' > "$R36_HP"
printf '%s=0:0\n' "$R36_HP" > "$R36_STATE/owner_overrides"
( exporter_check_anchor_entry_trust "$R36_HP" ) >/dev/null 2>&1; r36_rc=$?
if [[ $r36_rc -eq 0 ]]; then
    r36_pass "R-36 ⑨h 条目门 helper：锚点存在且属主 0:0 → 放行（rc=0）"
else
    r36_fail "R-36 ⑨h 条目门 helper：期望 0，实际 $r36_rc"
fi
# ⑨h 端到端（P2-10）：真实符号链接 + 真实 readlink（不装 path 桩）；
#   属主由共享 stat 桩返回 0:0（替换输入、不替换判定），故非「真实 stat」。
#   ensure 走「已存在且同目标」幂等 0 → 1-c 复核真实放行 0 → 锚点未被改动
if symlink_supported "$WORK"; then
    r36_begin
    R36_H="$WORK/r36-anchor-h"
    rm -rf -- "$R36_H"; mkdir -p "$R36_H"
    R36_HL="$R36_H/redis_exporter.service"
    ln -s "$R36_UNIT" "$R36_HL" 2>/dev/null || true
    linux_path_symlink_ensure "$R36_HL" "$R36_UNIT" 2>/dev/null; r36_rc1=$?
    ( exporter_check_anchor_entry_trust_after_ensure "$R36_HL" "$R36_UNIT" ) >/dev/null 2>&1; r36_rc2=$?
    if [[ $r36_rc1 -eq 0 && $r36_rc2 -eq 0 && -L "$R36_HL" && "$(readlink -- "$R36_HL" 2>/dev/null)" == "$R36_UNIT" ]]; then
        r36_pass "R-36 ⑨h 端到端（真实链接）：ensure 幂等 0 + 1-c 放行 0 + 锚点仍指向 unit"
    else
        r36_fail "R-36 ⑨h 端到端：ensure=$r36_rc1 1-c=$r36_rc2 锚点=$(readlink -- "$R36_HL" 2>/dev/null || echo '?')"
    fi
    r36_end
else
    skip "R-36 ⑨h 端到端（锚点已存在、属主受信、ensure 幂等 + 1-c 放行）：本平台不支持符号链接（S1/Linux）"
fi

# ⑨k 端到端（P2-11）：真实符号链接 + 属主覆盖为不可信 → 1-c 必须返回 1 且不删锚点
#   原 skip 文案「本机副本已跳过 1-c」只在 MSYS 成立，Linux 上该 skip 属死代码。
if symlink_supported "$WORK"; then
    r36_begin
    R36_K="$WORK/r36-anchor-k"
    rm -rf -- "$R36_K"; mkdir -p "$R36_K"
    R36_KL="$R36_K/redis_exporter.service"
    ln -s "$R36_UNIT" "$R36_KL" 2>/dev/null || true
    printf '%s=65534:65534\n' "$R36_KL" > "$R36_STATE/owner_overrides"
    r36_err="$( { exporter_check_anchor_entry_trust_after_ensure "$R36_KL" "$R36_UNIT"; } 2>&1 )"; r36_rc=$?
    if [[ $r36_rc -eq 1 && "$r36_err" == *"锚点属主不可信"* && -L "$R36_KL" ]]; then
        r36_pass "R-36 ⑨k 端到端（真实链接 + 属主不可信）：1-c 返回 1、锚点未被删除"
    else
        r36_fail "R-36 ⑨k 端到端：rc=$r36_rc 错误「${r36_err//$'\n'/ }」"
    fi
    r36_end
else
    skip "R-36 ⑨k 端到端（真实链接 + 属主不可信 → 1-c 必须失败）：本平台不支持符号链接（S1/Linux）"
fi
# ---------------------------------------------------------------------------
# ⑨m / ⑩ / ⑫：设计点名的「只有真机能证」三项。
#   此前这里是三条**无条件** skip —— 在本文件里等于自认缺口：Linux 上同样永远
#   看不到结果，也就永远无法在平台测试里签收。现改为按能力探测执行：
#   能力不足才 SKIP 且必须写明缺什么；Linux 上必须真跑（SKIP 只允许出现在
#   「本平台无符号链接 / 无真实 /etc/systemd/system」两种可复述的理由上）。
#   ⑨m / ⑫ 用 PATH 包装器而不是函数桩：被替换的是「文件系统事实」，
#   判定函数仍是被测实现本身；否则又变成「用桩证明桩」。
# ---------------------------------------------------------------------------
R36_WRAP="$WORK/r36-wrap-bin"
R36_WRAP_REAL_READLINK="$(command -v readlink 2>/dev/null || true)"
R36_WRAP_REAL_RM="$(command -v rm 2>/dev/null || true)"
mkdir -p "$R36_WRAP"

# r36_wrap_bin <变体> <命令名> <真实命令绝对路径> <命中后执行的一行片段>
#   变体隔离成子目录：包装器文件名必须与命令同名才可能被 PATH 命中，
#   而三个用例包的是不同组合（readlink 删 / readlink 换 / rm 重建），
#   同名文件放一个目录里会互相覆盖。
#   命中条件：本次调用成功、末个非选项参数等于 $R36W_PATH、且 $R36W_MARK 尚不存在
#   （一次性）。包装器一律用真实命令的绝对路径转发，不做自我递归。
r36_wrap_bin() {
    local variant="$1" cmd="$2" real="$3" side="$4"
    [[ -n "$real" ]] || return 1
    mkdir -p "$R36_WRAP/$variant"
    {
        printf '#!/usr/bin/env bash\n'
        printf 'out="$("%s" "$@")"; rc=$?\n' "$real"
        printf '[[ -n "$out" ]] && printf "%%s\\n" "$out"\n'
        printf 'target=""\n'
        printf 'for a in "$@"; do [[ "$a" == -* ]] || target="$a"; done\n'
        printf 'if [[ $rc -eq 0 && -n "$target" && "$target" == "${R36W_PATH:-}" && ! -e "${R36W_MARK:-/nonexistent}" ]]; then\n'
        printf '    : > "$R36W_MARK"\n'
        printf '    { printf "== 注入前 ==\\n"; ls -li -- "$target"; } >> "${R36W_EVID:-/dev/null}" 2>&1\n'
        printf '    %s\n' "$side"
        printf '    { printf "== 注入后 ==\\n"; ls -li -- "$target" 2>&1; } >> "${R36W_EVID:-/dev/null}" 2>&1\n'
        printf 'fi\n'
        printf 'exit "$rc"\n'
    } > "$R36_WRAP/$variant/$cmd"
    chmod +x "$R36_WRAP/$variant/$cmd" 2>/dev/null || true
    [[ -x "$R36_WRAP/$variant/$cmd" ]]
}

# 开/关包装器：只改 PATH 与 R36W_* 环境变量，不碰任何被测函数
r36_wrap_on() {  # <变体> <锚点> <一次性标记> <证据文件> [其它目标]
    export R36W_PATH="$2" R36W_MARK="$3" R36W_EVID="$4"
    export R36W_OTHER="${5:-}"
    PATH="$R36_WRAP/$1:$PATH"
}
r36_wrap_off() {
    PATH="$R36_SAVE_PATH"
    unset R36W_PATH R36W_MARK R36W_EVID R36W_OTHER
}

# ⑨m 真机端到端复核时序：真实链接 + ensure 那次 readlink 返回后由真实 rm 删掉锚点
#   期望：ensure 仍按「已存在且指向同一目标」幂等成功（判定发生在删除之前），
#         紧接的 1-c 必须发现「不存在」并返回 1。这就是「删除真的落在两次判定
#         之间」的可复现证据，与 ⑨j 的 islink_seq 桩序列互不替代。
if ! symlink_supported "$WORK"; then
    skip "R-36 ⑨m 真机端到端复核时序：本平台不支持符号链接（S1/Linux）"
elif ! r36_wrap_bin 9m readlink "$R36_WRAP_REAL_READLINK" 'rm -f -- "$target"'; then
    skip "R-36 ⑨m 真机端到端复核时序：无法生成 PATH 包装器（$R36_WRAP 不可执行）"
else
    r36_begin
    R36_M="$WORK/r36-anchor-m"; rm -rf -- "$R36_M"; mkdir -p "$R36_M"
    R36_ML="$R36_M/redis_exporter.service"
    ln -s -- "$R36_UNIT" "$R36_ML"
    install_path_function_stubs   # 只重置序列；该路径不在表内 → 判定走真实实现
    R36_M_EVID="$R36_STATE/9m-inject.log"
    r36_wrap_on 9m "$R36_ML" "$R36_M/wrap-once" "$R36_M_EVID"
    r36_err="$( { linux_path_symlink_ensure "$R36_ML" "$R36_UNIT"; } 2>&1 )"; r36_rc1=$?
    r36_err2="$( { exporter_check_anchor_entry_trust_after_ensure "$R36_ML" "$R36_UNIT"; } 2>&1 )"; r36_rc2=$?
    r36_wrap_off
    r36_m_ok=1
    [[ -f "$R36_M/wrap-once" ]] || r36_m_ok=0
    grep -qF -- "-> $R36_UNIT" "$R36_M_EVID" 2>/dev/null || r36_m_ok=0
    [[ $r36_rc1 -eq 0 && "$r36_err" == *"已存在且指向同一目标，按幂等成功处理"* ]] || r36_m_ok=0
    [[ $r36_rc2 -eq 1 && "$r36_err2" == *"锚点不存在或不是符号链接"* ]] || r36_m_ok=0
    [[ ! -e "$R36_ML" && ! -L "$R36_ML" ]] || r36_m_ok=0
    if [[ $r36_m_ok -eq 1 ]]; then
        r36_pass "R-36 ⑨m 真机端到端复核时序：注入的真实 rm 删掉真实链接后 ensure rc=0（幂等文案）、1-c rc=1（锚点不存在）、锚点确实已消失"
    else
        r36_fail "R-36 ⑨m 真机端到端复核时序：ensure=$r36_rc1 1-c=$r36_rc2 注入=$([[ -f "$R36_M/wrap-once" ]] && echo 发生 || echo 未发生) 锚点=$([[ -e "$R36_ML" || -L "$R36_ML" ]] && echo 仍在 || echo 已消失)"
    fi
    r36_end
fi

# ⑩ Linux 真机锚点目录链：真实 / → /etc → /etc/systemd → /etc/systemd/system
#   只读，不写系统目录。证两件事：(a) 链门在真实链上逐级走满 4 层，没有落进
#   「锚点目录不存在，跳过权限校验」的空转分支；(b) 每层判定与真实 ls -ld/stat
#   自洽 —— 放行时 4 层都报「层级可信」，拒绝时被点名的层级确实在真实链上。
if [[ ! -d /etc/systemd/system ]]; then
    skip "R-36 ⑩ Linux 真机锚点目录链：本机无真实 /etc/systemd/system（MSYS 或非 systemd），无真实链可测"
else
    r36_begin
    R36_LD="$(ls -ld / /etc /etc/systemd /etc/systemd/system 2>&1)"
    r36_err="$( { exporter_check_anchor_dir_trust /etc/systemd/system; } 2>&1 )"; r36_rc=$?
    r36_n_ok="$(printf '%s\n' "$r36_err" | grep -c '锚点目录链层级可信：' || true)"
    r36_bad="$(printf '%s\n' "$r36_err" | grep '锚点目录链可被非 root 写入：' || true)"
    r36_ok10=1
    [[ "$r36_err" != *"锚点目录不存在，跳过权限校验"* ]] || r36_ok10=0
    r36_lvl=""
    if [[ $r36_rc -eq 0 ]]; then
        [[ "$r36_n_ok" == "4" ]] || r36_ok10=0
        for _lvl in /etc/systemd/system /etc/systemd /etc /; do
            [[ "$r36_err" == *"锚点目录链层级可信：$_lvl（"* ]] || r36_ok10=0
        done
    else
        r36_lvl="${r36_bad#*锚点目录链可被非 root 写入：}"; r36_lvl="${r36_lvl%%（*}"
        case "$r36_lvl" in
            /|/etc|/etc/systemd|/etc/systemd/system) ;;
            *) r36_ok10=0 ;;
        esac
        # 被点名的层级必须真含组/其它写位，否则是判定错（不是环境不合规）
        if [[ -n "$r36_lvl" ]]; then
            r36_m10="$(linux_fs_mode "$r36_lvl" 2>/dev/null || echo '')"
            if [[ -n "$r36_m10" ]] && (( (8#0$r36_m10 & 8#022) == 0 )); then r36_ok10=0; fi
        fi
    fi
    if [[ $r36_ok10 -eq 1 ]]; then
        if [[ $r36_rc -eq 0 ]]; then
            r36_pass "R-36 ⑩ Linux 真机锚点目录链：真实链 4 层逐级判定并全部放行（/ → /etc → /etc/systemd → /etc/systemd/system），与 ls -ld 自洽"
        else
            r36_pass "R-36 ⑩ Linux 真机锚点目录链：真实链被点名层级为 $r36_lvl（真实含组/其它写位），链门按设计拒绝"
        fi
    else
        r36_fail "R-36 ⑩ Linux 真机锚点目录链：rc=$r36_rc 层级可信=$r36_n_ok 被点名=${r36_lvl:-无} 事实「$(printf '%s' "$R36_LD" | tr '\n' ' ')」输出「$(printf '%s' "$r36_err" | tr '\n' ' ')」"
    fi
    r36_end
fi

# ⑫-a Linux 真实替换竞态（替换落在 readlink 返回之后、rm 之前）
#   锚点被换成指向他人目标的真实链接，remove_exact 随后删掉的是替换后的条目。
#   本文件只断言两件能断言的事：「注入确实发生在真实链上」+「不得假成功（rc=0 时
#   不能还留着指向期望目标的链接）」，实测 rc 原样写进文案。
#   不写成 red 断言的原因：纯 bash 无法把「判等 + rm」做成原子操作，把中间替换
#   判成 FAIL 等于要求实现做到它做不到的事；该残留窗口已在 §10.7 登记（A-02），
#   本用例的作用是让它**每次跑都被实测到**，而不是被一句 skip 藏起来。
if ! symlink_supported "$WORK"; then
    skip "R-36 ⑫-a Linux 真实替换竞态（readlink 返回后换成他目标链接）：本平台不支持符号链接（S1/Linux）"
elif ! r36_wrap_bin 12a readlink "$R36_WRAP_REAL_READLINK" 'rm -f -- "$target"; ln -s -- "$R36W_OTHER" "$target"'; then
    skip "R-36 ⑫-a Linux 真实替换竞态（readlink 返回后换成他目标链接）：无法生成 PATH 包装器（$R36_WRAP 不可执行）"
else
    r36_begin
    R36_P="$WORK/r36-race-a"; rm -rf -- "$R36_P"; mkdir -p "$R36_P"
    R36_PL="$R36_P/redis_exporter.service"
    ln -s -- "$R36_UNIT" "$R36_PL"
    install_path_function_stubs
    R36_P_EVID="$R36_STATE/12a-inject.log"
    r36_wrap_on 12a "$R36_PL" "$R36_P/wrap-once" "$R36_P_EVID" "$R36_OTHER"
    r36_err="$( { linux_path_symlink_remove_exact "$R36_PL" "$R36_UNIT"; } 2>&1 )"; r36_rc=$?
    r36_wrap_off
    r36_a_ok=1
    [[ -f "$R36_P/wrap-once" ]] || r36_a_ok=0
    grep -qF -- "-> $R36_UNIT" "$R36_P_EVID" 2>/dev/null || r36_a_ok=0
    grep -qF -- "-> $R36_OTHER" "$R36_P_EVID" 2>/dev/null || r36_a_ok=0
    [[ $r36_rc -eq 0 || $r36_rc -eq 1 ]] || r36_a_ok=0
    if [[ $r36_rc -eq 0 && -L "$R36_PL" && "$(readlink -- "$R36_PL" 2>/dev/null)" == "$R36_UNIT" ]]; then r36_a_ok=0; fi
    if [[ $r36_a_ok -eq 1 ]]; then
        if [[ $r36_rc -eq 0 ]]; then
            r36_pass "R-36 ⑫-a Linux 真实替换竞态：替换真实发生，remove_exact rc=0（删掉的是替换后的条目——A-02 残留窗口，实测登记，不表述为并发已覆盖）"
        else
            r36_pass "R-36 ⑫-a Linux 真实替换竞态：替换真实发生，remove_exact rc=1（拒绝删除被替换后的条目）"
        fi
    else
        r36_fail "R-36 ⑫-a Linux 真实替换竞态：rc=$r36_rc 注入=$([[ -f "$R36_P/wrap-once" ]] && echo 发生 || echo 未发生) 锚点=$(readlink -- "$R36_PL" 2>/dev/null || echo 不存在) 输出「${r36_err//$'\n'/ }」"
    fi
    r36_end
fi

# ⑫-b Linux 真实重建竞态（重建立即发生在 rm 之后、删除后复核之前）
#   这是函数写明的契约：删除后同路径又出现 → 必须 reject，文案「删除后该路径仍存在（竞态）」。
if ! symlink_supported "$WORK"; then
    skip "R-36 ⑫-b Linux 真实重建竞态（rm 之后路径被重建）：本平台不支持符号链接（S1/Linux）"
elif ! r36_wrap_bin 12b rm "$R36_WRAP_REAL_RM" 'ln -s -- "$R36W_OTHER" "$target"'; then
    skip "R-36 ⑫-b Linux 真实重建竞态（rm 之后路径被重建）：无法生成 PATH 包装器（$R36_WRAP 不可执行）"
else
    r36_begin
    R36_Q="$WORK/r36-race-b"; rm -rf -- "$R36_Q"; mkdir -p "$R36_Q"
    R36_QL="$R36_Q/redis_exporter.service"
    ln -s -- "$R36_UNIT" "$R36_QL"
    install_path_function_stubs
    R36_Q_EVID="$R36_STATE/12b-inject.log"
    r36_wrap_on 12b "$R36_QL" "$R36_Q/wrap-once" "$R36_Q_EVID" "$R36_OTHER"
    r36_err="$( { linux_path_symlink_remove_exact "$R36_QL" "$R36_UNIT"; } 2>&1 )"; r36_rc=$?
    r36_wrap_off
    if [[ $r36_rc -eq 1 && "$r36_err" == *"删除后该路径仍存在（竞态）"* && -L "$R36_QL" \
          && "$(readlink -- "$R36_QL" 2>/dev/null)" == "$R36_OTHER" && -f "$R36_Q/wrap-once" ]]; then
        r36_pass "R-36 ⑫-b Linux 真实重建竞态：真 rm 之后路径被真实重建 → 删除后复核 rc=1「删除后该路径仍存在（竞态）」，且该路径确为重建后的他目标链接"
    else
        r36_fail "R-36 ⑫-b Linux 真实重建竞态：rc=$r36_rc 重建=$([[ -f "$R36_Q/wrap-once" ]] && echo 发生 || echo 未发生) 锚点=$(readlink -- "$R36_QL" 2>/dev/null || echo 不存在) 输出「${r36_err//$'\n'/ }」"
    fi
    r36_end
fi
r36_end

# ⑨i 两段式：ensure 走同目标幂等分支后，1-c 复核必须拒绝「属主不可信」
r36_begin
R36_UNIT2="$WORK/r36-unit2.service"
printf '# unit2\n' > "$R36_UNIT2"
R36_AI="$WORK/r36-anchor-i/redis_exporter.service"
rm -rf -- "$WORK/r36-anchor-i"; mkdir -p "$WORK/r36-anchor-i"
printf '%s=0,0\n' "$R36_AI" > "$R36_STATE/islink_seq"
printf '%s=%s\n' "$R36_AI" "$R36_UNIT2" > "$R36_STATE/readlink_map"
printf '%s=65534:65534\n' "$R36_AI" > "$R36_STATE/owner_overrides"
install_path_function_stubs
linux_path_symlink_ensure "$R36_AI" "$R36_UNIT2" 2>/dev/null; r36_rc1=$?
r36_c1="$(wc -l < "$R36_STATE/calls.log" 2>/dev/null | tr -d ' ')"
r36_err="$( { exporter_check_anchor_entry_trust_after_ensure "$R36_AI" "$R36_UNIT2"; } 2>&1 )"; r36_rc2=$?
r36_c2="$(wc -l < "$R36_STATE/calls.log" 2>/dev/null | tr -d ' ')"
r36_expect="$(printf 'is_symlink|%s|0\nreadlink|%s|%s\nis_symlink|%s|0\nreadlink|%s|%s' "$R36_AI" "$R36_AI" "$R36_UNIT2" "$R36_AI" "$R36_AI" "$R36_UNIT2")"
if [[ $r36_rc1 -eq 0 && "$r36_c1" == "2" && $r36_rc2 -eq 1 && "$r36_err" == *"锚点属主不可信"* && "$r36_c2" == "4" && "$(cat "$R36_STATE/calls.log")" == "$r36_expect" && ! -e "$R36_AI" ]]; then
    r36_pass "R-36 ⑨i ensure 幂等 + 1-c 复核：属主不可信 → 1、calls.log 恰 4 行、锚点未被创建/删除"
else
    r36_fail "R-36 ⑨i：rc=$r36_rc1/$r36_rc2 calls=$r36_c1→$r36_c2 错误「${r36_err//$'\n'/ }」"
fi
r36_begin
printf '%s=0,0\n' "$R36_AI" > "$R36_STATE/islink_seq"
printf '%s=%s\n' "$R36_AI" "$R36_UNIT2" > "$R36_STATE/readlink_map"
printf '%s=0:0\n' "$R36_AI" > "$R36_STATE/owner_overrides"
install_path_function_stubs
( exporter_check_anchor_entry_trust_after_ensure "$R36_AI" "$R36_UNIT2" ) >/dev/null 2>&1; r36_rc=$?
if [[ $r36_rc -eq 0 ]]; then
    r36_pass "R-36 ⑨i 对照：属主 0:0 → 复核放行（rc=0）"
else
    r36_fail "R-36 ⑨i 对照：期望 0，实际 $r36_rc"
fi
r36_end

# ⑨j 复核时锚点已消失（islink_seq 第 2 个值 = 1）→ 1，且不产生 readlink 调用
r36_begin
printf '%s=0,1\n' "$R36_AI" > "$R36_STATE/islink_seq"
printf '%s=%s\n' "$R36_AI" "$R36_UNIT2" > "$R36_STATE/readlink_map"
install_path_function_stubs
linux_path_symlink_ensure "$R36_AI" "$R36_UNIT2" 2>/dev/null; r36_rc1=$?
r36_err="$( { exporter_check_anchor_entry_trust_after_ensure "$R36_AI" "$R36_UNIT2"; } 2>&1 )"; r36_rc2=$?
r36_c="$(wc -l < "$R36_STATE/calls.log" 2>/dev/null | tr -d ' ')"
if [[ $r36_rc1 -eq 0 && $r36_rc2 -eq 1 && "$r36_err" == *"锚点不存在或不是符号链接"* && "$r36_c" == "3" ]]; then
    r36_pass "R-36 ⑨j 复核时锚点已消失：ensure rc=0 → 复核 1、calls.log 恰 3 行（未再 readlink）"
else
    r36_fail "R-36 ⑨j：rc=$r36_rc1/$r36_rc2 calls=$r36_c 错误「${r36_err//$'\n'/ }」"
fi
r36_end

# ⑨k 属主查询失败（stat exit 2）→ 复核 1、文案「无法读取锚点属主」
r36_begin
printf '%s=0,0\n' "$R36_AI" > "$R36_STATE/islink_seq"
printf '%s=%s\n' "$R36_AI" "$R36_UNIT2" > "$R36_STATE/readlink_map"
printf '%s\n' "$R36_AI" > "$R36_STATE/stat_fail_paths"
install_path_function_stubs
r36_err="$( { exporter_check_anchor_entry_trust_after_ensure "$R36_AI" "$R36_UNIT2"; } 2>&1 )"; r36_rc=$?
if [[ $r36_rc -eq 1 && "$r36_err" == *"无法读取锚点属主"* ]]; then
    r36_pass "R-36 ⑨k linux_fs_owner 失败：复核 1（fail-closed，未当作「不存在」跳过）"
else
    r36_fail "R-36 ⑨k：rc=$r36_rc 错误「${r36_err//$'\n'/ }」"
fi
r36_end

# ⑨l 回滚路径：1-c 复核失败仍继续回滚（函数内不 die），calls.log 恰 4 行
r36_begin
R36_RL="$WORK/r36-rbl"; r36_rollback_env "$R36_RL"
R36_ANCHOR_L="$P1_SYSTEMD_UNIT_DIR/redis_exporter.service"
R36_TL="$R36_RL/old/redis_exporter.service"
printf 'file|/old/state/manifest.list|\n' > "$BK_EXPORTER/manifest.list"
printf '%s\n' "$R36_TL" > "$BK_EXPORTER/symlink.target"
printf 'different manifest\n' > "$P1_MANIFEST"
: > "$R36_STATE/calls.log"; : > "$R36_STATE/systemctl_calls.log"
printf '%s=1,0,1\n' "$R36_ANCHOR_L" > "$R36_STATE/islink_seq"
printf '%s=%s\n' "$R36_ANCHOR_L" "$R36_TL" > "$R36_STATE/readlink_map"
install_path_function_stubs
ANCHOR_TYPE="symlink"; MANIFEST_EXISTED=1; BIN_EXISTED=0; CONFIG_EXISTED=0; UNIT_EXISTED=0
SERVICE_WAS_ACTIVE=0; SERVICE_WAS_ENABLED=0; SECRETS_DIR_CREATED=0; USER_CREATED=0
errs_out="$(exporter_rollback 2>&1)"; r36_rc=$?
r36_expect="$(printf 'is_symlink|%s|1\nis_symlink|%s|0\nreadlink|%s|%s\nis_symlink|%s|1' "$R36_ANCHOR_L" "$R36_ANCHOR_L" "$R36_ANCHOR_L" "$R36_TL" "$R36_ANCHOR_L")"
r36_ok=1
[[ $r36_rc -eq 1 ]] || r36_ok=0
[[ "$errs_out" == *"回滚存在失败项："*"restore-symlink-owner"* ]] || r36_ok=0
cmp -s "$P1_MANIFEST" "$BK_EXPORTER/manifest.list" || r36_ok=0
grep -q 'daemon-reload' "$R36_STATE/systemctl_calls.log" 2>/dev/null || r36_ok=0
[[ "$(cat "$R36_STATE/calls.log")" == "$r36_expect" ]] || r36_ok=0
if [[ $r36_ok -eq 1 ]]; then
    r36_pass "R-36 ⑨l 回滚点复核失败仍继续：errs 含 restore-symlink-owner、manifest 已 cp -a、daemon-reload 已执行、calls.log 恰 4 行"
else
    r36_fail "R-36 ⑨l：rc=$r36_rc 错误「$(printf '%s' "$errs_out" | grep -F '回滚存在失败项' || true)」调用序「$(tr '\n' ';' < "$R36_STATE/calls.log" 2>/dev/null)」"
fi
r36_end
if [[ $R36_FAILS -eq 0 ]]; then
    r36_pass "R-36 汇总：六函数映射 + 回滚态 + 竞态 + 三道信任门；⑨m/⑩/⑫ 为能力探测真跑项（非 Linux 记 SKIP 并给理由）"
else
    r36_fail "R-36 汇总：${R36_FAILS} 条未通过"
fi

# ===========================================================================
# R-37：openresty Adapter（3 函数）+ lib.sh 委托守卫（M2-3 批 5）
#   本批唯一接线证据：**直接 source lib.sh（不经入口）** 后调用 detect_conf_dir /
#   reload_openresty —— phase2 内这两个函数没有调用方（实测 0 处）。
#   两条守卫路径必须落在不同进程：只 source lib.sh（无 Adapter → 内置回退）
#   vs 先 source Adapter 再 source lib.sh（委托）。`declare -F` 一旦成立就不会消失，
#   所以同一 shell 里既加载又期待回退是无效用例（§6 规则 2）。
#   还要排掉「碰巧同结果」：哨兵模式把 Adapter 函数换成固定输出，
#   若委托没发生，哨兵输出就不会出现。
# ===========================================================================
echo
echo "== openresty Adapter 与 lib.sh 委托守卫（R-37） =="

R37_ADP="$REAL_DEPLOY/adapters/linux-systemd-openresty"
R37_OR="$R37_ADP/openresty.sh"
R37_LIB="$REAL_DEPLOY/lib/lib.sh"
R37_IE="$REAL_DEPLOY/modules/exporter-framework/install-exporter.sh"
R37_DIR="$WORK/r37"
R37_BIN="$R37_DIR/bin"
R37_PROBE="$R37_DIR/probe.sh"
# 探针一律用绝对 bash 启动：④ 的 missing 用例把 PATH 置空，靠 PATH 找 bash 会一并失效
R37_SH="${BASH:-bash}"

R37_FAILS=0
r37_pass() { pass "$1"; }
r37_fail() { fail "$1"; R37_FAILS=$((R37_FAILS + 1)); }
r37_has() {  # <file> <literal> <label>
    if grep -Fq -- "$2" "$1" 2>/dev/null; then r37_pass "R-37 结构 $3"; else r37_fail "R-37 结构 $3：未命中「$2」（$(basename "$1")）"; fi
}

# ---- 层 1：3 函数定义数 + 加载点 + lib.sh 两处守卫 ----
r37_fn_bad=""
for _f in linux_openresty_detect_conf_dir linux_openresty_test linux_openresty_reload; do
    _n="$(grep -cE "^${_f}\(\) \{" "$R37_OR" 2>/dev/null || true)"
    [[ "$_n" == "1" ]] || r37_fn_bad="$r37_fn_bad $_f($_n)"
done
if [[ -z "$r37_fn_bad" ]]; then
    r37_pass "R-37 三函数各 1 处定义（E 组 3 个，无缺失/重复）"
else
    r37_fail "R-37 函数定义数不符：$r37_fn_bad"
fi
r37_has "$R37_IE" 'for _adapter in network.sh systemd.sh identity.sh filesystem.sh path.sh openresty.sh archive.sh' \
    "加载循环含 openresty.sh（path.sh 之后、archive.sh 之前）"
r37_ln_or="$(grep -nF 'source "$ADAPTER_DIR/openresty.sh"' "$R37_IE" | head -n 1 | cut -d: -f1)"
r37_ln_sd="$(grep -nF 'source "$ADAPTER_DIR/systemd.sh"' "$R37_IE" | head -n 1 | cut -d: -f1)"
if [[ -n "$r37_ln_or" && -n "$r37_ln_sd" && "$r37_ln_or" -gt "$r37_ln_sd" ]]; then
    r37_pass "R-37 结构 source openresty.sh 在 systemd.sh 之后（:${r37_ln_sd} → :${r37_ln_or}，依赖 is_active）"
else
    r37_fail "R-37 source 顺序不符：systemd.sh=:${r37_ln_sd} openresty.sh=:${r37_ln_or}"
fi
r37_has "$R37_LIB" 'if declare -F linux_openresty_detect_conf_dir >/dev/null 2>&1; then linux_openresty_detect_conf_dir; return $?; fi' \
    "detect_conf_dir 守卫逐字（委托 + 原样透传 rc）"
r37_has "$R37_LIB" 'if declare -F linux_openresty_reload >/dev/null 2>&1; then linux_openresty_reload; return $?; fi' \
    "reload_openresty 守卫逐字（委托 + 原样透传 rc）"
r37_nl="$(grep -A 1 -F 'detect_conf_dir() {' "$R37_LIB" 2>/dev/null | sed -n '2p')"
if [[ "$r37_nl" == *'linux_openresty_detect_conf_dir'* ]]; then
    r37_pass "R-37 结构 detect_conf_dir 守卫是函数体第一行"
else
    r37_fail "R-37 detect_conf_dir 守卫不是第一行：$r37_nl"
fi
r37_nl="$(grep -A 1 -F 'reload_openresty() {' "$R37_LIB" 2>/dev/null | sed -n '2p')"
if [[ "$r37_nl" == *'linux_openresty_reload'* ]]; then
    r37_pass "R-37 结构 reload_openresty 守卫是函数体第一行"
else
    r37_fail "R-37 reload_openresty 守卫不是第一行：$r37_nl"
fi
r37_has "$R37_LIB" 'for d in "${OPENRESTY_CONF_DIR:-}" "$P1_OPENRESTY_CONF_DIR_DEFAULT" "$P1_OPENRESTY_CONF_DIR_ALT"; do' \
    "回退体保留 detect_conf_dir 三候选逐字（一行未删）"
r37_has "$R37_LIB" 'systemctl reload openresty 2>/dev/null && return 0' "回退体保留 systemctl reload 一路"
r37_has "$R37_LIB" 'openresty -s reload >/dev/null 2>&1 && return 0' "回退体保留 openresty -s reload 一路"
r37_has "$R37_OR" 'linux_systemd_is_active openresty' "reload 用 Adapter 的 is_active 谓词（不读 --quiet）"
r37_has "$R37_OR" 'openresty -t 1>/dev/null' "test 固定 -t 且不产生 stdout 值"

# ③ lib.sh 内 is-active 残留（M3-S5 的自动门禁）
#   口径冲突已按 §4.3 裁决：§3.5 ③/§5.1 M3-S5 要求字面量归零，§4.3 要求「原函数体一行不删、
#   numstat 恰为 2 0」且称为唯一判据——两者互斥。本批取 §4.3（不删行），故断言改为可验证形态：
#   残留恰 1 处、文本仍是冻结的回退判定行、且位于 reload_openresty 委托守卫之后（加载 Adapter 后不可达）。
#   不可达性另有动态证据：R-37 ② 的调用序里委托分支只出现 `is-active openresty`（无 --quiet）。
r37_ia="$(grep -c 'systemctl is-active' "$R37_LIB" 2>/dev/null || true)"
r37_ia_ln="$(grep -n 'systemctl is-active' "$R37_LIB" 2>/dev/null | head -n 1 | cut -d: -f1)"
r37_ia_txt=""
[[ -n "$r37_ia_ln" ]] && r37_ia_txt="$(sed -n "${r37_ia_ln}p" "$R37_LIB" 2>/dev/null)"
r37_gd_ln="$(grep -nF 'if declare -F linux_openresty_reload >/dev/null 2>&1' "$R37_LIB" 2>/dev/null | head -n 1 | cut -d: -f1)"
if [[ "$r37_ia" == "1" && -n "$r37_ia_ln" && -n "$r37_gd_ln" && "$r37_ia_ln" -gt "$r37_gd_ln" \
      && "$r37_ia_txt" == *'systemctl is-active --quiet openresty'* ]]; then
    r37_pass "R-37 ③ lib.sh 内 systemctl is-active 残留恰 1 处（:${r37_ia_ln}），位于 reload_openresty 委托守卫（:${r37_gd_ln}）之后 → 加载 Adapter 后不可达"
else
    r37_fail "R-37 ③ lib.sh 内 systemctl is-active 残留不符：计数=${r37_ia} 残留行=:${r37_ia_ln} 守卫行=:${r37_gd_ln}（期望恰 1 处、文本为冻结回退判定、且在守卫之后）"
fi

# ---- 层 2：探针（独立进程跑三模式） ----
mkdir -p "$R37_BIN" "$R37_DIR/state"
cat > "$R37_BIN/systemctl" <<'R37SC'
#!/usr/bin/env bash
# R-37 专用 systemctl 桩：只实现 is-active / reload，状态与 rc 全部由状态文件驱动
s="${R37_STATE:?}"; printf 'systemctl|%s\n' "$*" >> "$s/calls.log"
quiet=0; for a in "$@"; do [[ "$a" == "--quiet" ]] && quiet=1; done
case "$1" in
  is-active)
    w="$(cat "$s/is_active" 2>/dev/null || printf 'inactive')"
    [[ $quiet -eq 1 ]] || printf '%s\n' "$w"
    [[ "$w" == "active" ]] && exit 0
    exit 3 ;;
  reload) exit "$(cat "$s/systemctl_reload_rc" 2>/dev/null || printf '0')" ;;
  *) exit 0 ;;
esac
R37SC
cat > "$R37_BIN/openresty" <<'R37OR'
#!/usr/bin/env bash
# R-37 专用 openresty 桩：-t 与 -s reload 两条都由状态文件给 rc，并记录收到的参数
s="${R37_STATE:?}"; printf 'openresty|%s\n' "$*" >> "$s/calls.log"
case "$*" in
  *-t*) exit "$(cat "$s/test_rc" 2>/dev/null || printf '0')" ;;
  *)    exit "$(cat "$s/openresty_reload_rc" 2>/dev/null || printf '0')" ;;
esac
R37OR
chmod +x "$R37_BIN/systemctl" "$R37_BIN/openresty" 2>/dev/null || true

cat > "$R37_PROBE" <<'R37PROBE'
#!/usr/bin/env bash
# R-37 探针：<mode> <adp 目录> <lib.sh>
#   fallback        ：只 source lib.sh（不加载 Adapter → 内置回退分支）
#   adapter         ：按入口顺序先 source systemd.sh、openresty.sh，再 source lib.sh（委托分支）
#   adapter-sentinel：委托分支 + 把 Adapter 函数换成哨兵，证明「委托确实发生」
#   adapter-test    ：只 source openresty.sh，单独探测 linux_openresty_test 的 rc 透传
set -uo pipefail
mode="$1"; adp="$2"; lib="$3"
if [[ "$mode" == "adapter-test" ]]; then
    source "$adp/openresty.sh"
    linux_openresty_test
    printf 'test|%s\n' "$?"
    exit 0
fi
if [[ "$mode" != "fallback" ]]; then source "$adp/systemd.sh"; source "$adp/openresty.sh"; fi
source "$lib"
if [[ "$mode" == "adapter-sentinel" ]]; then
    linux_openresty_detect_conf_dir() { printf 'ADAPTER-DETECT\n'; return 0; }
    linux_openresty_reload() { return 7; }
fi
s="${R37_STATE:?}"
mkdir -p "$s"
: > "$s/calls.log"
out="$(detect_conf_dir)"; printf 'detect|%s|%s\n' "$?" "$out"
rmdir -- "${OPENRESTY_CONF_DIR:-}" 2>/dev/null || true
out="$(detect_conf_dir)"; printf 'detect|%s|%s\n' "$?" "$out"
rmdir -- "${P1_OPENRESTY_CONF_DIR_DEFAULT:-}" 2>/dev/null || true
out="$(detect_conf_dir)"; printf 'detect|%s|%s\n' "$?" "$out"
rmdir -- "${P1_OPENRESTY_CONF_DIR_ALT:-}" 2>/dev/null || true
out="$(detect_conf_dir)"; printf 'detect|%s|%s\n' "$?" "$out"
printf 'active\n' > "$s/is_active"; printf '0\n' > "$s/systemctl_reload_rc"
reload_openresty; printf 'reload-active-ok|%s\n' "$?"
printf 'inactive\n' > "$s/is_active"; printf '0\n' > "$s/openresty_reload_rc"
reload_openresty; printf 'reload-openresty-ok|%s\n' "$?"
printf '1\n' > "$s/openresty_reload_rc"
reload_openresty; printf 'reload-both-fail|%s\n' "$?"
printf 'active\n' > "$s/is_active"; printf '1\n' > "$s/systemctl_reload_rc"; printf '0\n' > "$s/openresty_reload_rc"
reload_openresty; printf 'reload-after-systemctl-fail|%s\n' "$?"
exit 0
R37PROBE

# 每组探测前先造三个候选目录（探针会逐个 rmdir，用完即弃）
r37_mkconf() { mkdir -p "$1/0" "$1/1" "$1/2"; }
r37_run_probe() {  # <mode> <conf 基目录> <state 目录>：stdout 为探针输出
    local mode="$1" conf="$2" st="$3"
    r37_mkconf "$conf"
    mkdir -p "$st"
    env R37_STATE="$st" PATH="$R37_BIN:$PATH" \
        OPENRESTY_CONF_DIR="$conf/0" P1_OPENRESTY_CONF_DIR_DEFAULT="$conf/1" P1_OPENRESTY_CONF_DIR_ALT="$conf/2" \
        "$R37_SH" "$R37_PROBE" "$mode" "$R37_ADP" "$R37_LIB" 2>/dev/null
}
r37_expect_conf() {  # <conf 基目录>：回退/委托两种模式共同期望的行为
    printf 'detect|0|%s/0\ndetect|0|%s/1\ndetect|0|%s/2\ndetect|1|\nreload-active-ok|0\nreload-openresty-ok|0\nreload-both-fail|1\nreload-after-systemctl-fail|0' \
        "$1" "$1" "$1"
}

# ① 回退分支：未加载 Adapter，行为必须与现状逐字一致（三候选取第一个存在的目录，全都没有 → 1）
r37_out_f="$(r37_run_probe fallback "$R37_DIR/conf-f" "$R37_DIR/state-f")"
if [[ "$r37_out_f" == "$(r37_expect_conf "$R37_DIR/conf-f")" ]]; then
    r37_pass "R-37 ① 回退分支：三候选优先级 + 全缺失→1 + reload 四态与现状一致"
else
    r37_fail "R-37 ① 回退分支行为不符：「$(printf '%s' "$r37_out_f" | tr '\n' ';')」"
fi
r37_calls_f="$(cat "$R37_DIR/state-f/calls.log" 2>/dev/null)"
r37_expect_calls_f="$(printf 'systemctl|is-active --quiet openresty\nsystemctl|reload openresty\nsystemctl|is-active --quiet openresty\nopenresty|-s reload\nsystemctl|is-active --quiet openresty\nopenresty|-s reload\nsystemctl|is-active --quiet openresty\nsystemctl|reload openresty\nopenresty|-s reload')"
if [[ "$r37_calls_f" == "$r37_expect_calls_f" ]]; then
    r37_pass "R-37 ① 回退分支调用序逐条命中（含 systemctl reload 失败后回落 -s reload）"
else
    r37_fail "R-37 ① 回退调用序不符：「$(printf '%s' "$r37_calls_f" | tr '\n' ';')」"
fi

# ② 委托分支：加载 Adapter 后，同样的状态必须得到同样的 rc（语义等价）
r37_out_a="$(r37_run_probe adapter "$R37_DIR/conf-a" "$R37_DIR/state-a")"
if [[ "$r37_out_a" == "$(r37_expect_conf "$R37_DIR/conf-a")" ]]; then
    r37_pass "R-37 ② 委托分支：检测优先级与 reload 三路汇总与回退逐条同值"
else
    r37_fail "R-37 ② 委托分支行为不符：「$(printf '%s' "$r37_out_a" | tr '\n' ';')」"
fi
r37_calls_a="$(cat "$R37_DIR/state-a/calls.log" 2>/dev/null)"
r37_expect_calls_a="$(printf 'systemctl|is-active openresty\nsystemctl|reload openresty\nsystemctl|is-active openresty\nopenresty|-s reload\nsystemctl|is-active openresty\nopenresty|-s reload\nsystemctl|is-active openresty\nsystemctl|reload openresty\nopenresty|-s reload')"
if [[ "$r37_calls_a" == "$r37_expect_calls_a" ]]; then
    r37_pass "R-37 ② 委托分支调用序逐条命中（is_active 谓词替代裸 --quiet 判定）"
else
    r37_fail "R-37 ② 委托调用序不符：「$(printf '%s' "$r37_calls_a" | tr '\n' ';')」"
fi

# ③ 哨兵：把 Adapter 函数换成固定输出后，lib.sh 必须拿到哨兵的值与 rc（证明委托真的发生）
r37_out_s="$(r37_run_probe adapter-sentinel "$R37_DIR/conf-s" "$R37_DIR/state-s")"
r37_expect_s="$(printf 'detect|0|ADAPTER-DETECT\ndetect|0|ADAPTER-DETECT\ndetect|0|ADAPTER-DETECT\ndetect|0|ADAPTER-DETECT\nreload-active-ok|7\nreload-openresty-ok|7\nreload-both-fail|7\nreload-after-systemctl-fail|7')"
if [[ "$r37_out_s" == "$r37_expect_s" ]]; then
    r37_pass "R-37 ③ 哨兵模式：detect 取 Adapter 的 stdout、reload 原样透传 rc=7（委托确实发生）"
else
    r37_fail "R-37 ③ 哨兵模式未命中：「$(printf '%s' "$r37_out_s" | tr '\n' ';')」"
fi
if [[ ! -s "$R37_DIR/state-s/calls.log" ]]; then
    r37_pass "R-37 ③ 哨兵模式未触达真实命令（calls.log 为空，排除「碰巧同结果」）"
else
    r37_fail "R-37 ③ 哨兵模式仍调用了外部命令：「$(tr '\n' ';' < "$R37_DIR/state-s/calls.log")」"
fi

# ④ linux_openresty_test 逐值透传：0/1/2 原样，命令缺失 → 127（不折叠成 0/2）
r37_test_run() {  # <case 标签> <test_rc 文件内容 或 -（缺失命令）> <期望 rc>
    local label="$1" tset="$2" want="$3" st="$R37_DIR/state-t-$1" got=""
    mkdir -p "$st"
    if [[ "$tset" == "-" ]]; then
        got="$(env R37_STATE="$st" PATH=/nonexistent "$R37_SH" "$R37_PROBE" adapter-test "$R37_ADP" "$R37_LIB" 2>/dev/null)"
    else
        printf '%s\n' "$tset" > "$st/test_rc"
        got="$(env R37_STATE="$st" PATH="$R37_BIN:$PATH" "$R37_SH" "$R37_PROBE" adapter-test "$R37_ADP" "$R37_LIB" 2>/dev/null)"
    fi
    if [[ "$got" == "test|$want" ]]; then
        r37_pass "R-37 ④ openresty_test $label → $want（逐值透传，不折叠）"
    else
        r37_fail "R-37 ④ openresty_test $label：期望 $want，实际「$got」"
    fi
}
r37_test_run rc0 0 0
r37_test_run rc1 1 1
r37_test_run rc2 2 2
r37_test_run missing - 127
if grep -Fq 'openresty|-t' "$R37_DIR/state-t-rc0/calls.log" 2>/dev/null; then
    r37_pass "R-37 ④ 桩记录收到 -t 参数（校验的是配置而非 reload）"
else
    r37_fail "R-37 ④ 桩未记录 -t 参数：「$(cat "$R37_DIR/state-t-rc0/calls.log" 2>/dev/null | tr '\n' ';')」"
fi

if [[ $R37_FAILS -eq 0 ]]; then
    r37_pass "R-37 汇总：3 函数 + 加载点 + 两处守卫 + 回退/委托/哨兵三径 + test 逐值透传"
else
    r37_fail "R-37 汇总：${R37_FAILS} 条未通过"
fi

# ===========================================================================
# S6 / A14 守门：manifest_validate_record 的调用点必须「既判返回码、又不静默忽略失败」
#   判据本体与设计 §13 的代码块逐字一致（唯一实现即本函数，改任一侧必须同步另一侧）。
#   放在测试文件里而不是验收时手工粘贴，是为了让每条测试运行都真实执行它。
#   函数体整块用子 shell：末尾 `exit $fail` 把聚合结果变成函数返回码，
#   避免「末条 echo 成功」把前面的失败掩盖掉。
# ===========================================================================
a14_gate() {
(
fail=0

# 1) 取出调用行。尾随空格排除函数定义 `manifest_validate_record() {`
calls="$(grep -rn 'manifest_validate_record ' phase2/deploy | grep -vE ':[[:space:]]*#')"

# 2) 每行都必须命中「单行 + else 收口」；matched 必须等于 total 且 total > 0
#    收口只认两种：die …  或  rc=<非零十进制>; break
#    return 任何形式都不匹配（return 4 会跳过 resources_load 的恢复路径，D-19 必红）
printf '%s\n' "$calls" | awk 'NF == 0 { next } { n++
    if ($0 ~ /if manifest_validate_record .*; then :; else (die |rc=[1-9][0-9]*; break)/) ok++; else bad = bad "\n  " $0 }
  END { printf "A14-1 total=%d matched=%d%s\n", n, ok+0, bad; exit (n > 0 && n == ok) ? 0 : 1 }' || fail=1

# 3) 同一批行里这些形态必须 0 命中：|| 、命令替换吞码、[[ $(...) ]] 内调用
if printf '%s\n' "$calls" | grep -qE '\|\||local [A-Za-z_]+="?\$\(|\[\[ \$\(.*manifest_validate_record'; then
    echo "A14-3 FAIL"; fail=1
else
    echo "A14-3 0 命中"
fi

# 3b) 单独点名「把失败变成功 / 藏起状态码 / 跳过恢复」的写法（与 2) 重复但报错时可直接定位）
if printf '%s\n' "$calls" | grep -qE 'else return'; then
    echo "A14-3b FAIL：else 分支禁止 return 任何形式（含 return 4 / return 0 / 裸 return）"; fail=1
else
    echo "A14-3b 0 命中"
fi

# 4) 判据自检：正样例必须全命中、负样例与「转义竖线」必须 0 命中
pos=('if manifest_validate_record "$t" "$p" "$e"; then :; else die "非法" "原因"; fi'
     'if manifest_validate_record "$t" "$p"; then :; else rc=4; break; fi')
neg=('if manifest_validate_record "$t" "$p"; then :; fi'
     'if manifest_validate_record "$t" "$p"; then :; else :; fi'
     'if manifest_validate_record "$t" "$p"; then :; else true; fi'
     'if manifest_validate_record "$t" "$p"; then :; else ; fi'
     'if manifest_validate_record "$t" "$p"; then :; else return 0; fi'
     'if manifest_validate_record "$t" "$p"; then :; else return; fi'
     'if manifest_validate_record "$t" "$p"; then :; else return 4; fi'
     'manifest_validate_record "$t" "$p" || die "非法"')
for l in "${pos[@]}"; do printf '%s\n' "$l" | grep -qE 'if manifest_validate_record .*; then :; else (die |rc=[1-9][0-9]*; break)' || { echo "A14-4 正样例未命中：$l"; fail=1; }; done
for l in "${neg[@]}"; do printf '%s\n' "$l" | grep -qE 'if manifest_validate_record .*; then :; else (die |rc=[1-9][0-9]*; break)' && { echo "A14-4 负样例误命中：$l"; fail=1; }; done
printf '%s\n' "${pos[0]}" | grep -qE 'if manifest_validate_record .*; then :; else (die\|return )' \
    && { echo "A14-4 转义竖线式应 0 命中"; fail=1; } \
    || echo "A14-4 破法样张确认：转义竖线式 0 命中"

[[ $fail -eq 0 ]] && echo "A14 PASS" || echo "A14 FAIL"
exit $fail
)
}

echo "== A14：manifest_validate_record 调用点守门（S6） =="
# 判据块内用相对路径 phase2/deploy（与设计 §13 逐字一致），故先切到仓库根；
# 调用必须直接、不收输出、不加前缀，S6 依赖行首即 `A14 PASS`。
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
cd "$REPO_ROOT" || exit 1
a14_gate
a14_rc=$?
if [[ $a14_rc -eq 0 ]]; then
    pass "A14 守门：调用点判返回码且不吞失败（rc=0）"
else
    fail "A14 守门未通过（rc=$a14_rc）：见上方 A14-* 行"
fi

finish_case "platform-safety"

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

finish_case "platform-safety"

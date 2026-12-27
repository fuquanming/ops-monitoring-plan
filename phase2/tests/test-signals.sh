#!/usr/bin/env bash
# 信号处理测试：安装过程中主进程收到 INT/TERM/HUP 时回滚一次、写审计、退出码 1/3。
# 方法：stub curl 在安装阶段访问本机 metrics 时，通过 /proc 找到安装主进程 PID 并发送信号（测试环境支持 /proc）。
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/lib/test-helpers.sh"

new_workspace >/dev/null
WORK="$TEST_WORKSPACE"
COPY="$WORK/deploy-copy"
prepare_phase2_test_copy "$COPY" "$WORK/support"
ENTRY="$COPY/modules/exporter-framework/install-exporter.sh"
STUB="$WORK/bin"
STATE="$WORK/state"
mkdir -p "$STUB" "$STATE"
install_exporter_stubs "$STUB"
export STUB_STATE="$STATE"
export PATH="$STUB:$PATH"

FAKE_BIN="$WORK/fake-redis-exporter"
printf '#!/bin/sh\necho fake\n' > "$FAKE_BIN"; chmod +x "$FAKE_BIN" 2>/dev/null || true

# curl 桩：首次访问 /metrics 时向安装主进程（当前子 shell 的父进程）发送指定信号
cat > "$STUB/curl" <<'CURLSTUB'
#!/usr/bin/env bash
if [[ "$*" == *"/metrics"* && -n "${SIGNAL_TO_SEND:-}" && ! -f "${STUB_STATE}/signal_sent" ]]; then
    : > "${STUB_STATE}/signal_sent"
    main_pid="$(cat "/proc/${PPID}/ppid" 2>/dev/null || true)"
    [[ -n "$main_pid" ]] && kill -"$SIGNAL_TO_SEND" "$main_pid" 2>/dev/null || true
    sleep 1
fi
if [[ "$*" == *"%{http_code}"* ]]; then echo -n "200"; else echo "redis_up 1"; fi
exit 0
CURLSTUB
chmod +x "$STUB/curl" 2>/dev/null || true

test_signal() {
    local sig="$1"
    local R="$WORK/root-$sig"
    mkdir -p "$R/state" "$R/runtime" "$R/secrets" "$R/etc/systemd" "$R/systemd-anchor" "$R/tmp" "$R/backups" "$R/logs" "$R/run"
    printf 'dir|%s|\n' "$R" > "$R/state/manifest.list"
    printf 'file|%s/state/manifest.list|\n' "$R" >> "$R/state/manifest.list"
    chmod 600 "$R/state/manifest.list"
    rm -f "$STATE"/active_* "$STATE"/enabled_* "$STATE"/user_* "$STATE"/group_* "$STATE/signal_sent"

    local out_file="$WORK/signal-$sig.out" rc
    set +e
    printf '1\n16379\nsecretpass\n' | \
        env SIGNAL_TO_SEND="$sig" P1_SYSTEMD_UNIT_DIR="$R/systemd-anchor" P1_TMP_DIR="$R/tmp" \
        bash "$ENTRY" install redis --root "$R" --bin "$FAKE_BIN" > "$out_file" 2>&1
    rc=$?
    set -e

    local audit="$R/logs/audit.log"
    if [[ $rc -eq 1 || $rc -eq 3 ]]; then
        pass "$sig 信号后退出码为 $rc"
    else
        fail "$sig 信号后退出码异常：$rc（输出：$(tail -4 "$out_file" | tr '\n' ' ')）"
    fi
    if grep -q "failed-rolled-back(signal=$sig)" "$audit" 2>/dev/null || grep -q "failed-rollback-incomplete(signal=$sig)" "$audit" 2>/dev/null; then
        pass "$sig 信号写入审计（含信号名）"
    else
        fail "$sig 信号缺少审计记录"
    fi
    if [[ ! -e "$R/runtime/redis_exporter" && ! -e "$R/secrets/redis_exporter.env" && ! -e "$R/etc/systemd/redis_exporter.service" && ! -e "$R/systemd-anchor/redis_exporter.service" ]]; then
        pass "$sig 信号后本次产物已回滚清理"
    else
        fail "$sig 信号后仍有产物残留"
    fi
    local count
    count="$(grep -cE "failed-(rolled-back|rollback-incomplete)\(signal=$sig\)" "$audit" 2>/dev/null || true)"
    if [[ "$count" == "1" ]]; then
        pass "$sig 信号回滚只执行一次（审计 1 条）"
    else
        fail "$sig 信号回滚次数异常（审计 $count 条）"
    fi
}

for sig in TERM INT HUP; do
    echo "== 信号 $sig =="
    test_signal "$sig"
done

finish_case "signals"

#!/usr/bin/env bash
# 信号处理测试：安装过程中主进程收到 INT/TERM/HUP 时回滚一次、写审计、退出码 1/3。
# 方法（M2-1-T）：stub curl 在安装阶段访问本机 metrics 时，
#   1) 三级探测定位安装主进程 PID（MSYS /proc/<pid>/ppid → Linux /proc/<pid>/status 的 PPid: → ps -o ppid=）；
#   2) 与测试写入的 expected_main_pid 交叉校验，只有一致才发送信号；
#   3) 送达后写证据文件，全失败写失败标记——绝不用 || true 静默。
# 断言 15 条 = 每个信号 5 条（退出码 / 审计 / 产物回滚 / 回滚一次 / 送达证据）。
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

# curl 桩：首次访问 /metrics 时向安装主进程发送指定信号，并留下送达证据。
# 只使用 bash 内建 + cat/awk/ps/kill/sleep（不引入 pgrep/pstree/date 等依赖）。
cat > "$STUB/curl" <<'CURLSTUB'
#!/usr/bin/env bash
ST="${STUB_STATE:-/tmp/phase2-stub-state}"
mkdir -p "$ST" 2>/dev/null || true

probe_attempts=""
probe_pid=""
probe_method=""
check_reason=""

# 三级探测 <pid> 的父进程；成功 0 并写入 probe_pid/probe_method。
# 每一路都必须「命令成功且输出为纯数字且 > 1」，空输出/非数字/0/1 一律视为该路失败。
probe_parent_pid() {
    local pid="$1" raw="" v=""
    probe_attempts=""; probe_pid=""; probe_method=""

    # 1) MSYS：/proc/<pid>/ppid 即父 PID
    raw="$(cat "/proc/$pid/ppid" 2>/dev/null || true)"
    v="${raw//[[:space:]]/}"
    if [[ "$v" =~ ^[0-9]+$ ]] && (( v > 1 )); then
        probe_method="proc-ppid"; probe_pid="$v"; return 0
    fi
    probe_attempts="proc-ppid(${v:-空}) "

    # 2) Linux：/proc/<pid>/status 的 PPid: 行
    raw="$(awk '/^PPid:/{print $2; exit}' "/proc/$pid/status" 2>/dev/null || true)"
    v="${raw//[[:space:]]/}"
    if [[ "$v" =~ ^[0-9]+$ ]] && (( v > 1 )); then
        probe_method="proc-status"; probe_pid="$v"; return 0
    fi
    probe_attempts="${probe_attempts}proc-status(${v:-空}) "

    # 3) 其余 Unix：ps -o ppid=（MSYS 不支持该选项，故排最后）
    raw="$(ps -o ppid= -p "$pid" 2>/dev/null || true)"
    v="${raw//[[:space:]]/}"
    if [[ "$v" =~ ^[0-9]+$ ]] && (( v > 1 )); then
        probe_method="ps-ppid"; probe_pid="$v"; return 0
    fi
    probe_attempts="${probe_attempts}ps-ppid(${v:-空}) "
    return 1
}

# 第 4 项校验的数据来源：轮询读取测试写入的预期主进程 PID。
# 写读竞态：$! 只能在后台启动后取得，预期文件必然晚于子进程创建，故必须轮询（最多 5 秒 = 20 × 0.25s）。
read_expected_pid() {
    local i=0 v=""
    while (( i < 20 )); do
        if [[ -s "$ST/expected_main_pid" ]]; then
            v="$(cat "$ST/expected_main_pid" 2>/dev/null || true)"
            v="${v//[[:space:]]/}"
            if [[ "$v" =~ ^[0-9]+$ ]]; then printf '%s\n' "$v"; return 0; fi
        fi
        sleep 0.25
        i=$((i + 1))
    done
    return 1
}

# 四项校验：1 存活 / 2 非自身·非父·非 1 号 / 3 命令行匹配 / 4 与预期主进程一致。成功 0。
check_candidate() {
    local pid="$1" exp="$2" cmd="" a=""
    local -a argv=()
    check_reason=""

    if ! kill -0 "$pid" 2>/dev/null; then check_reason="候选 PID 不存活：$pid"; return 1; fi
    if (( pid == 1 )); then check_reason="候选 PID 为 1 号进程"; return 1; fi
    if (( pid == $$ )); then check_reason="候选 PID 是桩自身：$pid"; return 1; fi
    if (( pid == PPID )); then check_reason="候选 PID 是桩的父进程：$pid"; return 1; fi

    if [[ -r "/proc/$pid/cmdline" ]]; then
        while IFS= read -r -d '' a; do argv+=("$a"); done < "/proc/$pid/cmdline" 2>/dev/null || true
        cmd="${argv[*]}"
    fi
    [[ -n "$cmd" ]] || cmd="$(ps -o args= -p "$pid" 2>/dev/null || true)"
    if [[ "$cmd" != *install-exporter.sh* || "$cmd" != *install* || "$cmd" != *redis* ]]; then
        check_reason="候选命令行不匹配（实际：${cmd:-空}）"; return 1
    fi

    if [[ -z "$exp" ]]; then check_reason="未读到 expected_main_pid（测试未写入或写入超时）"; return 1; fi
    if [[ "$pid" != "$exp" ]]; then check_reason="候选 $pid 与预期主进程 $exp 不一致（method=$probe_method）"; return 1; fi
    return 0
}

if [[ "$*" == *"/metrics"* && -n "${SIGNAL_TO_SEND:-}" && ! -f "$ST/signal_sent" ]]; then
    : > "$ST/signal_sent" 2>/dev/null || true
    sig="$SIGNAL_TO_SEND"
    exp="$(read_expected_pid || true)"

    if probe_parent_pid "$PPID"; then
        if check_candidate "$probe_pid" "$exp"; then
            if kill -"$sig" "$probe_pid" 2>/dev/null; then
                printf -v now '%(%s)T' -1 2>/dev/null || now=0
                printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
                    "$sig" "$probe_pid" "$probe_method" "$$" "$PPID" "${now:-0}" \
                    > "$ST/signal_delivered_$sig" 2>/dev/null || true
            else
                printf 'kill 失败：sig=%s pid=%s method=%s\n' \
                    "$sig" "$probe_pid" "$probe_method" > "$ST/signal_inject_failed" 2>/dev/null || true
            fi
        else
            printf 'PID 校验失败：%s（候选=%s method=%s 预期=%s 已尝试：%s）\n' \
                "$check_reason" "${probe_pid:-无}" "${probe_method:-无}" "${exp:-无}" \
                "${probe_attempts:-无}" > "$ST/signal_inject_failed" 2>/dev/null || true
        fi
    else
        printf '三级探测全部失败：已尝试 %s（PPID=%s）\n' \
            "${probe_attempts:-无}" "$PPID" > "$ST/signal_inject_failed" 2>/dev/null || true
    fi
    sleep 1
fi

# 注入失败不得改变桩自身的行为（§8.5 第 1 条）：输出与退出码保持原样。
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
    rm -f "$STATE"/active_* "$STATE"/enabled_* "$STATE"/user_* "$STATE"/group_* \
        "$STATE/signal_sent" "$STATE"/signal_delivered_* "$STATE/signal_inject_failed" \
        "$STATE/expected_main_pid"

    # 后台启动 + wait：只有这样才能拿到安装主进程 PID，用于第 4 项交叉校验（§8.4）。
    # 必须先开作业控制（set -m）：非交互 shell 在关闭作业控制时会把后台作业的 SIGINT
    # 置为 SIG_IGN，而「进入 shell 时已被忽略的信号」无法再被 trap 捕获（POSIX），
    # 于是 INT 永远不会进 handle_signal、安装会一路跑完（实测 rc=0，审计无回滚记录）。
    local out_file="$WORK/signal-$sig.out" rc pid
    set +e
    set -m
    printf '1\n16379\nsecretpass\n' | \
        env SIGNAL_TO_SEND="$sig" P1_SYSTEMD_UNIT_DIR="$R/systemd-anchor" P1_TMP_DIR="$R/tmp" \
        bash "$ENTRY" install redis --root "$R" --bin "$FAKE_BIN" > "$out_file" 2>&1 &
    pid=$!
    set +m
    printf '%s\n' "$pid" > "$STATE/expected_main_pid"
    wait "$pid"; rc=$?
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

    # 第 5 条：送达证据存在、第 1 字段是本信号、第 2 字段精确等于启动时记录的 PID，且无失败标记。
    local ev="$STATE/signal_delivered_$sig" ev_sig="" ev_pid="" ev_method=""
    if [[ -f "$ev" ]]; then
        IFS=$'\t' read -r ev_sig ev_pid ev_method _ _ _ < "$ev"
    fi
    if [[ -f "$ev" && "$ev_sig" == "$sig" && "$ev_pid" == "$pid" && ! -f "$STATE/signal_inject_failed" ]]; then
        pass "$sig 送达证据存在、目标一致（method=$ev_method，target=$ev_pid）"
    else
        local why="无失败标记"
        if [[ -f "$STATE/signal_inject_failed" ]]; then
            why="$(cat "$STATE/signal_inject_failed" 2>/dev/null || true)"
        fi
        fail "$sig 送达证据缺失或不一致（期望目标 $pid，证据目标 ${ev_pid:-无}，method ${ev_method:-无}；$why）"
    fi
}

for sig in TERM INT HUP; do
    echo "== 信号 $sig =="
    test_signal "$sig"
done

finish_case "signals"

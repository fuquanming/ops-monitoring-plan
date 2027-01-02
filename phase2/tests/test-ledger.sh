#!/usr/bin/env bash
# M3-3-A 账本层单测（deploy/lib/ledger.sh）
# 覆盖（本地可判部分）：R-103 调用序 / R-109 txn 现场属性 / R-110 目录属性 /
#   R-115 写失败不损旧账本 / R-118 三方身份判据 / R-119 flock 失败关 fd，
#   以及 T-11（审计不可写）、T-12（现场文件被篡改）的本地分支。
# 不在本文件判的：真实 flock 互斥语义以外的 Linux 行为、掉电持久性、Docker 侧任何东西。
set -uo pipefail
# 固定 umask 022（S-33 / 修订05 §8.3）：普通用户常见 umask 002，会让 new_workspace 与
# `mkdir -p "$ROOT/state"` 建出 775 目录，被 §4.7 的父目录链判为"组可写"直接拒绝，
# 于是一整轮用例连锁假 FAIL。那是测试环境不确定，不是产品缺陷——必须在建目录之前压住。
umask 022
# 注意：`deploy/lib/ledger.sh` 载入即 `umask 077`（§4.7 明文），source 之后当前 umask 就是 077。
# 所以"022"必须在这里取一次快照，且只覆盖"source 之前建目录"这段窗口（L-41 判这两点）。
UMASK_AT_START="$(umask)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/lib/test-helpers.sh"

new_workspace >/dev/null
WORK="$TEST_WORKSPACE"
DEPLOY="$WORKROOT_PHASE2_DIR/deploy"

ROOT="$WORK/root"
mkdir -p "$ROOT/state" "$ROOT/logs"
P1_ROOT="$ROOT"
export P1_ROOT
# shellcheck source=/dev/null
source "$DEPLOY/lib/paths.sh"
# shellcheck source=/dev/null
source "$DEPLOY/lib/lib.sh"
# shellcheck source=/dev/null
source "$DEPLOY/lib/ledger.sh"

LED="$P1_STATE/ownership/ledger.v1"
LOCKP="$P1_STATE/ownership/ledger.lock"
TXND="$P1_STATE/ownership/txn"
AUDIT="$P1_AUDIT_LOG"

HAS_FLOCK=1
command -v flock >/dev/null 2>&1 || HAS_FLOCK=0
HAS_PROC=0
[[ -d /proc/self/fd ]] && HAS_PROC=1

# deploy/lib/lib.sh 自带一个只打印不计数的 skip，source 之后会把 test-helpers 的
# 计数版顶掉（E43：SKIP 静默归零，[RESULT] 看上去"全覆盖"）。这里按 helper 语义恢复。
skip() {
    SKIP_COUNT=$((SKIP_COUNT + 1))
    printf '  [SKIP] %s\n' "$*"
}

# 模式位可判性：MSYS/Windows 上 chmod 600 与 chmod 644 可能给出同一 stat 值
# （chmod 不改变可观测模式位），此时 R-110 的模式判据在本地不可判，只能归 Linux 实机。
HAS_MODE=0
_mp="$WORK/.mode-probe"
if : > "$_mp" 2>/dev/null; then
    chmod 600 "$_mp" 2>/dev/null
    if [[ "$(stat -c '%a' "$_mp" 2>/dev/null)" == "600" ]]; then
        chmod 644 "$_mp" 2>/dev/null
        [[ "$(stat -c '%a' "$_mp" 2>/dev/null)" == "644" ]] && HAS_MODE=1
    fi
fi
rm -f -- "$_mp"

re_ledger() { # 每个用例从"空账本"开始（连同锁一起丢掉）
    ledger_unlock
    rm -rf -- "$P1_STATE/ownership"
    rm -f -- "$AUDIT"
}

need_lock() {
    if ! ledger_lock; then
        fail "前置失败：ledger_lock 未能取锁（本机 flock/权限不可用）"
        return 1
    fi
    return 0
}

bad_ledger() { # <heredoc 内容>：写成 600 的合法属主文件，只让解析层判错
    re_ledger
    mkdir -m 700 -p "$TXND"
    printf '%s\n' "$1" > "$LED"
    chmod 600 "$LED"
}

echo "== L-01 锁与目录属性（R-110）=="
re_ledger
if [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-01 本机无 flock，账本锁 fail-closed 分支无法在本地判"
else
    ledger_lock; rc=$?
    if [[ $rc -eq 0 ]]; then pass "L-01 ledger_lock 首次成功（rc=0）"; else fail "L-01 ledger_lock 失败（rc=$rc）"; fi
    assert_eq 700 "$(stat -c '%a' "$P1_STATE/ownership")" "L-01 ownership 目录 700"
    assert_eq 700 "$(stat -c '%a' "$TXND")" "L-01 txn 目录 700"
    assert_eq 600 "$(stat -c '%a' "$LOCKP")" "L-01 ledger.lock 600"
    ledger_unlock
    assert_eq 0 "$LEDGER_HELD" "L-01 ledger_unlock 后 LEDGER_HELD=0"
fi

echo "== L-02 三方身份判据（R-118 的判定核心）=="
A="$WORK/id-a"
B="$WORK/id-b"
printf 'a\n' > "$A"
pre="$(stat -Lc '%d:%i' "$A")"
printf 'b\n' > "$B"
mv -f -- "$B" "$A"          # 路径 A 现在指向"另一个普通文件"，正是外部指出的反例
exec 8>>"$A"
if ledger_fd_is_path 8 "$A"; then
    pass "L-02 两参形式（fd==path）在对象被替换后仍然放过 —— 这就是必须加 pre_id 的原因"
else
    fail "L-02 两参形式意外拒绝（预期放过，用于证明判据不足）"
fi
if ledger_fd_is_path 8 "$A" "$pre"; then
    fail "L-02 三参形式放过了被替换的对象（严重：三方比较未生效）"
else
    pass "L-02 三参形式拒绝：pre_id≠fd≠path 时不许继续"
fi
exec 8>&- || true
rm -f -- "$A"

echo "== L-03 竞争失败：rc=1 + failed-lock + 释放 fd（R-119）=="
re_ledger
if [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-03 本机无 flock，无法构造竞争"
else
    mkdir -m 700 -p "$TXND"
    # 子 shell 必须用 `exec sleep` 自我替换：否则 kill 掉的是外层 shell，真正握着 fd 8 的
    # sleep 变成孤儿继续持锁 3 秒，第二次取锁必然失败——那是测试自己制造的假 FAIL。
    ( exec 8>>"$LOCKP"; flock 8; exec sleep 3 ) & HOLDER=$!
    sleep 1
    ledger_lock; rc=$?
    if [[ $rc -eq 1 ]]; then pass "L-03 竞争失败返回 1（不是 5，也不是崩溃）"; else fail "L-03 竞争返回码错误（rc=$rc，期望 1）"; fi
    if grep -q 'failed-lock' "$AUDIT" 2>/dev/null; then pass "L-03 审计含 failed-lock"; else fail "L-03 审计缺 failed-lock：$(tail -2 "$AUDIT" 2>/dev/null | tr '\n' ' ')"; fi
    kill "$HOLDER" 2>/dev/null || true
    wait "$HOLDER" 2>/dev/null || true
    ledger_lock; rc=$?
    if [[ $rc -eq 0 ]]; then
        pass "L-03 持锁者退出后可再次取锁 —— 失败路径确实关掉了 fd 8（否则自锁死）"
        ledger_unlock
    else
        fail "L-03 再次取锁失败（rc=$rc）：失败路径可能泄漏了 fd"
    fi
fi

echo "== L-04 txn_begin / txn_end（R-109）=="
re_ledger
if [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-04 无 flock，无法在持锁前提下建事务"
else
    need_lock || true
    tid="$(ledger_txn_begin install a_b)"; rc=$?
    if [[ $rc -eq 0 && "$tid" =~ ^txn-[a-z0-9-]{8,40}$ ]]; then
        pass "L-04 txn_begin 成功且 id 合规（$tid）"
    else
        fail "L-04 txn_begin 失败（rc=$rc id=$tid）"
    fi
    assert_eq 600 "$(stat -c '%a' "$TXND/$tid.txn" 2>/dev/null)" "L-04 现场文件 600"
    if grep -q "^TXN|$tid|install|a_b|open|" "$LED" 2>/dev/null; then
        pass "L-04 账本出现 TXN 行且状态 open"
    else
        fail "L-04 账本缺 TXN 行：$(grep '^TXN' "$LED" 2>/dev/null | tr '\n' ' ')"
    fi
    ledger_txn_end "$tid" done; rc=$?
    if [[ $rc -eq 0 ]] && grep -q "^TXN|$tid|install|a_b|done|" "$LED" 2>/dev/null; then
        pass "L-04 txn_end done 推进成功"
    else
        fail "L-04 txn_end 失败（rc=$rc）"
    fi
    assert_file_missing "$TXND/$tid.txn" "L-04 成功收尾后现场文件被删除"
    ledger_unlock
fi

echo "== L-05 put 的前置条件：必须有 open 事务（R-103）=="
re_ledger
if [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-05 无 flock，无法验证持锁前提"
else
    need_lock || true
    tid="$(ledger_txn_begin install a_b)"
    ledger_txn_end "$tid" done >/dev/null
    ledger_put a_b dir /tmp/x stack stack ACTIVE exact '-' 'stack-20260101T000000Z-1' "$tid"; rc=$?
    if [[ $rc -eq 5 ]]; then
        pass "L-05 用已收尾的事务 put → 5（fail-closed，不允许无事务写入）"
    else
        fail "L-05 用已收尾的事务 put 未被拒绝（rc=$rc）"
    fi
    ledger_put a_b dir /tmp/x stack stack ACTIVE exact '-' 'stack-20260101T000000Z-1' txn-20260101t000000z-0000; rc=$?
    if [[ $rc -eq 5 ]]; then
        pass "L-05 用不存在的事务 put → 5"
    else
        fail "L-05 用不存在的事务 put 未被拒绝（rc=$rc）"
    fi
    ledger_unlock
fi

echo "== L-06 put / get 正常路径与 owner REF 自动生成（R-103）=="
TID=""
if [[ $HAS_FLOCK -eq 1 ]]; then
    re_ledger
    need_lock || true
    TID="$(ledger_txn_begin install a_b)"
    ledger_put a_b dir /tmp/x stack stack ACTIVE exact '12:34:0:0:700' 'stack-20260101T000000Z-1' "$TID"; rc=$?
    if [[ $rc -eq 0 ]]; then pass "L-06 带 open 事务的 put 成功"; else fail "L-06 put 失败（rc=$rc）"; fi
    ledger_get a_b; rc=$?
    if [[ $rc -eq 0 && ${#LEDGER_F[@]} -eq 10 ]]; then
        pass "L-06 ledger_get 返回 10 字段"
    else
        fail "L-06 ledger_get 异常（rc=$rc 字段数=${#LEDGER_F[@]}）"
    fi
    assert_eq "ACTIVE" "${LEDGER_F[5]:-}" "L-06 状态字段正确"
    if grep -q '^REF|a_b|stack|owner|active$' "$LED" 2>/dev/null; then
        pass "L-06 owner 型 REF 自动补写（REFS 与 REF 行一致）"
    else
        fail "L-06 缺 owner 型 REF：$(grep '^REF' "$LED" 2>/dev/null | tr '\n' ' ')"
    fi
    ledger_load; rc=$?
    if [[ $rc -eq 0 ]]; then pass "L-06 写出的账本可被自己重新载入（原子写后自校验）"; else fail "L-06 重新载入失败（rc=$rc）"; fi

    echo "== L-07 DELETE 与 TYPE 的组合规则 =="
    ledger_put img_x docker-image 'nginx@sha256:aaa' stack stack PREPARING exact '-' 'stack-20260101T000000Z-1' "$TID"; rc=$?
    if [[ $rc -eq 5 ]]; then pass "L-07 docker-image 配 exact → 5"; else fail "L-07 docker-image 配 exact 未被拒绝（rc=$rc）"; fi
    ledger_put proj_x compose-project phase2-monitor-stack stack stack PREPARING keep '-' 'stack-20260101T000000Z-1' "$TID"; rc=$?
    if [[ $rc -eq 5 ]]; then pass "L-07 compose-project 配 keep → 5"; else fail "L-07 compose-project 配 keep 未被拒绝（rc=$rc）"; fi

    echo "== L-08 状态跃迁表 =="
    ledger_set_state a_b PREPARING; rc=$?
    if [[ $rc -eq 1 ]]; then pass "L-08 ACTIVE→PREPARING 非法跃迁 → 1"; else fail "L-08 非法跃迁未被拒绝（rc=$rc）"; fi
    ledger_set_state a_b DELETING; rc=$?
    if [[ $rc -eq 0 ]]; then pass "L-08 ACTIVE→DELETING 合法 → 0"; else fail "L-08 合法跃迁被拒（rc=$rc）"; fi
    ledger_set_state a_b ERROR '12:34:0:0:700'; rc=$?
    if [[ $rc -eq 0 ]]; then pass "L-08 DELETING→ERROR 合法（删除失败落 ERROR）"; else fail "L-08 DELETING→ERROR 被拒（rc=$rc）"; fi

    echo "== L-09 drop 只允许 PREPARING / ERROR =="
    ledger_drop a_b; rc=$?
    if [[ $rc -eq 0 ]]; then pass "L-09 ERROR 行允许 drop"; else fail "L-09 ERROR 行 drop 被拒（rc=$rc）"; fi
    ledger_put c_d file /tmp/y stack stack ACTIVE exact '1:2:0:0:600:ff' 'stack-20260101T000000Z-1' "$TID"
    ledger_drop c_d; rc=$?
    if [[ $rc -eq 1 ]]; then pass "L-09 ACTIVE 行拒绝 drop"; else fail "L-09 ACTIVE 行 drop 未被拒绝（rc=$rc）"; fi
    ledger_unlock
else
    skip "L-06/L-07/L-08/L-09 无 flock，账本级写路径整体跳过"
fi

echo "== L-10 损坏账本的 7 类拒收（fail-closed）=="
check_bad() { # <label> <content>
    bad_ledger "$2"
    ledger_load; local r=$?
    if [[ $r -eq 5 ]]; then pass "L-10 $1 → load 5"; else fail "L-10 $1 未被拒收（rc=$r）"; fi
}
check_bad "缺版本头" 'RESOURCE|a_b|dir|/tmp/x|stack|stack|ACTIVE|exact|-|stack-20260101T000000Z-1|txn-20260101t000000z-0000'
check_bad "未知版本" "$(printf 'LEDGER_VERSION|2\n')"
check_bad "字段数不符" "$(printf 'LEDGER_VERSION|1\nRESOURCE|a_b|dir|/tmp/x|stack|stack|ACTIVE\n')"
check_bad "REFS 不含 OWNER" "$(printf 'LEDGER_VERSION|1\nTXN|txn-20260101t000000z-0000|install|a_b|open|20260101T000000Z|20260101T000000Z\nRESOURCE|a_b|dir|/tmp/x|stack|other|ACTIVE|exact|-|stack-20260101T000000Z-1|txn-20260101t000000z-0000\nREF|a_b|other|owner|active\n')"
check_bad "REF 悬空" "$(printf 'LEDGER_VERSION|1\nTXN|txn-20260101t000000z-0000|install|a_b|open|20260101T000000Z|20260101T000000Z\nRESOURCE|a_b|dir|/tmp/x|stack|stack|ACTIVE|exact|-|stack-20260101T000000Z-1|txn-20260101t000000z-0000\nREF|a_b|stack|owner|active\nREF|zzz|stack|consumer|active\n')"
check_bad "缺 owner 型 REF" "$(printf 'LEDGER_VERSION|1\nTXN|txn-20260101t000000z-0000|install|a_b|open|20260101T000000Z|20260101T000000Z\nRESOURCE|a_b|dir|/tmp/x|stack|stack|ACTIVE|exact|-|stack-20260101T000000Z-1|txn-20260101t000000z-0000\n')"
check_bad "TXN_ID 无法对应" "$(printf 'LEDGER_VERSION|1\nRESOURCE|a_b|dir|/tmp/x|stack|stack|ACTIVE|exact|-|stack-20260101T000000Z-1|txn-20260101t000000z-0000\nREF|a_b|stack|owner|active\n')"
check_bad "RES_ID 重复" "$(printf 'LEDGER_VERSION|1\nTXN|txn-20260101t000000z-0000|install|a_b|open|20260101T000000Z|20260101T000000Z\nRESOURCE|a_b|dir|/tmp/x|stack|stack|ACTIVE|exact|-|stack-20260101T000000Z-1|txn-20260101t000000z-0000\nREF|a_b|stack|owner|active\nRESOURCE|a_b|dir|/tmp/y|stack|stack|ACTIVE|exact|-|stack-20260101T000000Z-1|txn-20260101t000000z-0000\n')"
check_bad "控制字符" "$(printf 'LEDGER_VERSION|1\nTXN|txn-20260101t000000z-0000|install|a_b|open|20260101T000000Z|20260101T000000Z\nRESOURCE|a_b|dir|/tmp/x\001y|stack|stack|ACTIVE|exact|-|stack-20260101T000000Z-1|txn-20260101t000000z-0000\nREF|a_b|stack|owner|active\n')"

echo "== L-11 写失败不损坏旧账本（R-115 的可判半边）=="
if [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-11 无 flock，无法构造持锁写入"
else
    re_ledger
    need_lock || true
    tid="$(ledger_txn_begin install a_b)"
    ledger_put a_b dir /tmp/x stack stack ACTIVE exact '-' 'stack-20260101T000000Z-1' "$tid"
    before="$(sha256sum "$LED" | cut -d' ' -f1)"
    # 用"目录不可写"模拟 ENOSPC：临时文件建不出来，写入必须失败且旧文件原样
    chmod 500 "$P1_STATE/ownership" 2>/dev/null || true
    probe="$P1_STATE/ownership/.probe.$$"
    if : > "$probe" 2>/dev/null; then
        rm -f -- "$probe"
        chmod 700 "$P1_STATE/ownership"
        skip "L-11 运行身份可无视 500 目录权限（root/MSYS 管理员），无法模拟写失败"
    else
        ledger_set_state a_b DELETING; rc=$?
        chmod 700 "$P1_STATE/ownership"
        if [[ $rc -eq 5 ]]; then pass "L-11 写入失败 → 5（fail-closed）"; else fail "L-11 写入失败未按 5 返回（rc=$rc）"; fi
        assert_eq "$before" "$(sha256sum "$LED" | cut -d' ' -f1)" "L-11 旧账本字节未变"
        leftovers="$(find "$P1_STATE/ownership" -maxdepth 1 -name '.ledger.*' -print 2>/dev/null)"
        if [[ -z "$leftovers" ]]; then pass "L-11 写失败不留 .ledger.* 临时文件"; else fail "L-11 残留临时文件：$leftovers"; fi
        ledger_load; rc=$?
        if [[ $rc -eq 0 ]]; then pass "L-11 失败后旧账本仍可载入"; else fail "L-11 失败后账本不可用（rc=$rc）"; fi
    fi
    ledger_unlock
fi

echo "== L-12 只读探针不创建任何东西（R-71 的账本侧）=="
re_ledger
ledger_probe_readonly; rc=$?
if [[ $rc -eq 1 ]]; then pass "L-12 无账本时 probe 返回 1"; else fail "L-12 无账本时 probe 返回 $rc（期望 1）"; fi
if [[ ! -e "$P1_STATE/ownership" ]]; then
    pass "L-12 probe 未创建 ownership 目录（零写入）"
else
    fail "L-12 probe 创建了 ownership 目录"
fi

echo "== L-13 recover：孤儿现场与 id 不符现场（T-12 本地分支）=="
if [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-13 无 flock，recover 需要持锁"
else
    re_ledger
    need_lock || true
    mkdir -m 700 -p "$TXND"
    orph="$TXND/txn-20260101t000000z-901.txn"
    printf 'TXN_FILE|txn-20260101t000000z-901|install|a_b|open|20260101T000000Z\n' > "$orph"
    chmod 600 "$orph"
    mis="$TXND/txn-20260101t000000z-902.txn"
    printf 'TXN_FILE|txn-20260101t000000z-903|install|a_b|open|20260101T000000Z\n' > "$mis"
    chmod 600 "$mis"
    ledger_recover stack >/dev/null; rc=$?
    if [[ $rc -eq 0 ]]; then pass "L-13 recover 正常返回 0"; else fail "L-13 recover 返回 $rc"; fi
    assert_file_missing "$orph" "L-13 文件名与内容一致的孤儿现场被删除"
    assert_file_exists "$mis" "L-13 文件名与内容不符的现场保留（不凭像不像就删）"
    ledger_unlock
fi

echo "== L-14 recover：缺探测钩子必须 fail-closed =="
if [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-14 无 flock，recover 需要持锁"
else
    re_ledger
    need_lock || true
    tid="$(ledger_txn_begin install a_b)"
    ledger_put a_b dir /tmp/x stack stack PREPARING exact '-' 'stack-20260101T000000Z-1' "$tid"
    unset -f ledger_probe_resource 2>/dev/null || true
    ledger_recover stack >/dev/null; rc=$?
    if [[ $rc -eq 5 ]]; then pass "L-14 无 probe 钩子 → 5（不猜、不动状态）"; else fail "L-14 无 probe 钩子返回 $rc（期望 5）"; fi
    ledger_get a_b
    assert_eq "PREPARING" "${LEDGER_F[5]:-}" "L-14 状态未被擅自推进"
    ledger_unlock
fi

echo "== L-15 ledger_run_ext 关 fd 8/9（R-102 本地可判部分）=="
if [[ $HAS_PROC -eq 0 ]]; then
    skip "L-15 本机无 /proc/self/fd，fd 继承只能在 Linux 实机判"
elif [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-15 无 flock，取不到 fd 8"
else
    re_ledger
    need_lock || true
    out="$(ledger_run_ext bash -c 'for f in 8 9; do [[ -e /proc/self/fd/$f ]] && printf "leak:%s " "$f"; done' 2>/dev/null)"
    ledger_unlock
    if [[ -z "$out" ]]; then
        pass "L-15 外部命令子进程内看不到 fd 8/9"
    else
        fail "L-15 子进程继承了锁 fd：$out"
    fi
fi

echo "== L-16 属性校验器 =="
P="$WORK/attr-probe"
: > "$P"; chmod 600 "$P"
if [[ $HAS_MODE -eq 1 ]]; then
    if ledger_attr_ok "$P" 600; then pass "L-16 600 文件通过 ledger_attr_ok"; else fail "L-16 600 文件未通过（属主/模式判据异常）"; fi
    chmod 644 "$P"
    if ledger_attr_ok "$P" 600; then fail "L-16 644 文件被误判为合规"; else pass "L-16 644 文件被拒"; fi
else
    # 不得计成 PASS：本机 chmod 600/644 后 stat 给同一值，模式这条腿属"未判定"
    skip "L-16 本机 chmod 不改变可观测模式位（600 与 644 同值），R-110 的模式判据只能在 Linux 实机判"
fi
rm -f -- "$P"
if ledger_attr_ok "$P" 600; then fail "L-16 不存在的路径被判合规"; else pass "L-16 不存在的路径被拒（零写入前提）"; fi

# ---------------------------------------------------------------------------
# L-17 / L-18：S-28 自审反例固化（纯内存，无锁无文件，MSYS 也可判）
# ---------------------------------------------------------------------------
echo "== L-17 REFS 校验不得依赖 CWD（S-28 / A-1）=="
G="$WORK/glob-cwd"
mkdir -p "$G"
: > "$G/deploy"; : > "$G/modules"        # 造一个"只含合法模块名"的 CWD：修复前 '*' 会被展开成这些名字
(
    cd "$G" || exit 1
    if _ledger_refs_ok '*' 'deploy'; then
        fail "L-17 REFS='*' 被放行：校验器做了路径名展开（判定结果取决于调用时 CWD）"
    else
        pass "L-17 REFS='*' 被拒，即使 CWD 里有名为 deploy 的合法文件"
    fi
)
(
    cd "$G" || exit 1
    if _ledger_refs_ok 'deploy,modules' 'deploy'; then
        pass "L-17 合法多模块 REFS 仍放行（没有为了堵展开而误杀正常值）"
    else
        fail "L-17 合法 REFS='deploy,modules' 被拒"
    fi
)
rm -rf -- "$G"

echo "== L-18 _ledger_drop_refs 压缩数组且不误伤别的资源（S-28 / A-2）=="
_ledger_reset_arrays
_L_N_REF=0
_ledger_add_ref r1 mod owner
_ledger_add_ref r1 b consumer
_ledger_add_ref r2 mod owner
_ledger_drop_refs r1
if [[ $_L_N_REF -eq 1 && "${_L_REF_RES[0]}" == "r2" && "${_L_REF_MOD[0]}" == "mod" ]]; then
    pass "L-18 drop_refs 删净 r1 的两条 REF、保留 r2、计数归 1"
else
    fail "L-18 drop_refs 结果错误（n=$_L_N_REF，首条=${_L_REF_RES[0]:-} )"
fi
_ledger_drop_refs no_such_res
if [[ $_L_N_REF -eq 1 ]]; then
    pass "L-18 drop_refs 对不存在的资源是空操作（不误删）"
else
    fail "L-18 drop_refs 误删了别的资源（n=$_L_N_REF）"
fi
_ledger_reset_arrays

# ---------------------------------------------------------------------------
# L-19 / L-20：recover 的 DELETING 与钩子三态（S-29 / A-04、A-09）
#   二者的判定都要持锁，MSYS 无 flock 时只能 SKIP，不得计 PASS
# ---------------------------------------------------------------------------
echo "== L-19 recover：DELETING 不得推进 ACTIVE（S-29 / A-04）=="
if [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-19 无 flock，recover 需要持锁"
else
    re_ledger
    need_lock || true
    tid="$(ledger_txn_begin uninstall a_b)"     # op 白名单是 install|uninstall|adopt，写 remove 会 rc=5
    ledger_put a_b dir /tmp/x stack stack PREPARING exact '-' 'stack-20260101T000000Z-1' "$tid" >/dev/null
    ledger_set_state a_b CREATED >/dev/null
    ledger_set_state a_b DELETING >/dev/null
    # 只含 DELETING 的事务必须**不需要** probe 钩子就能报告：删除重试是 C 批的事
    unset -f ledger_probe_resource 2>/dev/null || true
    out="$(ledger_recover stack)"; rc=$?
    if [[ $rc -eq 1 ]]; then pass "L-19 有待重试 DELETING → rc=1"; else fail "L-19 rc=$rc（期望 1，不得报 0）"; fi
    ledger_get a_b
    assert_eq "DELETING" "${LEDGER_F[5]:-}" "L-19 DELETING 未被改写成 ACTIVE"
    case "$out" in
        *DELETING*) pass "L-19 stdout 报告了待重试对象" ;;
        *)          fail "L-19 stdout 未报告 DELETING 行：$out" ;;
    esac
    if ledger_txn_scan | grep -qF -- "$tid"; then
        pass "L-19 事务保持 open（删除未重试成功前不得收尾）"
    else
        fail "L-19 事务被提前收尾，C 批失去重试入口"
    fi
    ledger_unlock
fi

echo "== L-20 recover：钩子三态 0/1/2（S-29 / A-09）=="
if [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-20 无 flock，recover 需要持锁"
else
    for want in 0 1 2; do
        re_ledger
        need_lock || true
        tid="$(ledger_txn_begin install a_b)"
        ledger_put a_b dir /tmp/x stack stack PREPARING exact '-' 'stack-20260101T000000Z-1' "$tid" >/dev/null
        # shellcheck disable=SC2317
        ledger_probe_resource() { return "$want"; }
        ledger_recover stack >/dev/null; rc=$?
        ledger_get a_b
        got="${LEDGER_F[5]:-}"
        case "$want" in
            0) if [[ "$got" == "ACTIVE" && $rc -eq 0 ]]; then pass "L-20 钩子 0（EXISTS_MATCH）→ ACTIVE"; else fail "L-20 钩子 0 得到 $got / rc=$rc"; fi ;;
            1) if [[ "$got" == "ERROR" && $rc -eq 1 ]]; then pass "L-20 钩子 1（EXISTS_FOREIGN）→ ERROR"; else fail "L-20 钩子 1 得到 $got / rc=$rc"; fi ;;
            2) if [[ "$got" == "ERROR" && $rc -eq 1 ]]; then pass "L-20 钩子 2（UNREACHABLE）→ ERROR"; else fail "L-20 钩子 2 得到 $got / rc=$rc"; fi ;;
        esac
        unset -f ledger_probe_resource 2>/dev/null || true
        ledger_unlock
    done
fi

# ---------------------------------------------------------------------------
# L-21…L-27：S-30 独立审计整改（目录身份 fail-closed / 父目录链 / 恢复组合）
#   纯判据（L-21/L-22/L-24）本地可判；涉及锁的（L-23/L-25/L-26/L-27）只能 Linux 判
# ---------------------------------------------------------------------------
echo "== L-21 目录身份缺失必须失败（S-30 / S-01、S-03）=="
_ledger_paths
LEDGER_DIR_ID=""; LEDGER_ST_ID=""
if _ledger_dir_ok; then fail "L-21 两个身份都为空仍被判通过（fail-open）"; else pass "L-21 两个身份都为空 → 拒绝"; fi
LEDGER_DIR_ID="1:2"; LEDGER_ST_ID=""
if _ledger_dir_ok; then fail "L-21 只有 DIR 身份仍被判通过"; else pass "L-21 只有 DIR 身份 → 拒绝"; fi
LEDGER_DIR_ID=""; LEDGER_ST_ID="1:2"
if _ledger_dir_ok; then fail "L-21 只有 STATE 身份仍被判通过"; else pass "L-21 只有 STATE 身份 → 拒绝"; fi
LEDGER_DIR_ID="1:2"; LEDGER_ST_ID="1:2"
if _ledger_dir_ok; then fail "L-21 身份与磁盘真实 inode 不符却被判通过"; else pass "L-21 身份与磁盘不符 → 拒绝"; fi

echo "== L-22 父目录链：他人可写且无 sticky 即不安全（S-30 / S-02）=="
if _ledger_ancestors_ok "$P1_STATE"; then
    pass "L-22 测试工作区父目录链（755 级）被判安全"
else
    fail "L-22 正常 755 父目录链被误拒（会把所有本地用例堵死）"
fi
AN="$WORK/anc-probe"
mkdir -p "$AN/child" 2>/dev/null
chmod 777 "$AN" 2>/dev/null
if [[ "$(stat -c '%a' "$AN" 2>/dev/null)" == "777" ]]; then
    if _ledger_ancestors_ok "$AN/child"; then fail "L-22 777 无 sticky 的父目录被判安全"; else pass "L-22 777 无 sticky → 拒绝"; fi
    chmod 1777 "$AN" 2>/dev/null
    if [[ "$(stat -c '%a' "$AN" 2>/dev/null)" == "1777" ]]; then
        if _ledger_ancestors_ok "$AN/child"; then pass "L-22 1777（sticky）→ 放行"; else fail "L-22 sticky 目录被误拒"; fi
    else
        skip "L-22 本机 chmod 不给 sticky 位，1777 分支只能在 Linux 实机判"
    fi
else
    skip "L-22 本机 chmod 改不了目录模式位，父目录判据只能在 Linux 实机判"
fi
chmod 755 "$AN" 2>/dev/null
rm -rf -- "$AN"

echo "== L-23 释放锁后身份快照必须清空（S-30 / S-05、T-15）=="
LEDGER_HELD=1; LEDGER_DIR_ID="9:9"; LEDGER_ST_ID="9:9"; LEDGER_WRITE_AMBIGUOUS=1
ledger_unlock
assert_eq 0 "$LEDGER_HELD" "L-23 解锁后 LEDGER_HELD=0"
assert_eq "" "${LEDGER_DIR_ID}" "L-23 解锁后 LEDGER_DIR_ID 清空"
assert_eq "" "${LEDGER_ST_ID}" "L-23 解锁后 LEDGER_ST_ID 清空"
assert_eq 0 "$LEDGER_WRITE_AMBIGUOUS" "L-23 解锁后歧义标记清零"

echo "== L-24 锁期间替换目录 → 写入拒绝（S-30 / S-05、T-05、T-06）=="
if [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-24 无 flock，需要真锁才能构造'锁期间被替换'"
else
    re_ledger
    need_lock || true
    tid="$(ledger_txn_begin install a_b)"
    ledger_put a_b dir /tmp/x stack stack PREPARING exact '-' 'stack-20260101T000000Z-1' "$tid" >/dev/null
    mv -- "$P1_STATE/ownership" "$P1_STATE/ownership.old" 2>/dev/null
    # 换成**同内容、不同 inode** 的目录：账本能正常解析、事务也在，唯一变化是 dev:ino，
    # 这样才不会以"事务不存在"（rc=1）提前失败，才能真判到 `_ledger_dir_ok` 这道闸
    cp -a "$P1_STATE/ownership.old" "$P1_STATE/ownership" 2>/dev/null
    ledger_put a_d dir /tmp/z stack stack PREPARING exact '-' 'stack-20260101T000000Z-2' "$tid" >/dev/null 2>&1; rc=$?
    if [[ $rc -eq 5 ]]; then
        pass "L-24 ownership 被替换 → 写入按 rc=5 拒绝"
    else
        fail "L-24 期望 rc=5，实际 rc=$rc"
    fi
    if [[ -s "$AUDIT" ]] && grep -q 'ledger dir-swapped' "$AUDIT"; then
        pass "L-24 审计 dir-swapped 已落盘"
    else
        fail "L-24 缺 dir-swapped 审计"
    fi
    rm -rf -- "$P1_STATE/ownership" 2>/dev/null
    mv -- "$P1_STATE/ownership.old" "$P1_STATE/ownership" 2>/dev/null
    ledger_unlock
fi

echo "== L-25 stat 采集身份失败 → 锁必须返回 5（S-30 / S-06、T-01、T-02）=="
if [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-25 无 flock，身份采集发生在取锁成功之后"
else
    re_ledger
    stat() {                                   # 只让 ownership 目录的 %d:%i 失败，其余透传
        if [[ "${1:-}" == "-c" && "${2:-}" == "%d:%i" && "${3:-}" == */ownership ]]; then
            return 1
        fi
        command stat "$@"
    }
    ledger_lock; rc=$?
    unset -f stat 2>/dev/null || true
    if [[ $rc -eq 5 ]]; then pass "L-25 取不到 ownership 身份 → rc=5"; else fail "L-25 rc=$rc（期望 5）"; fi
    assert_eq 0 "$LEDGER_HELD" "L-25 身份采集失败后不得留下半持锁状态"
    assert_eq "" "${LEDGER_DIR_ID}" "L-25 采集失败不得写入 DIR 身份"
    [[ -s "$AUDIT" ]] && grep -q 'ledger dir-id' "$AUDIT" && pass "L-25 审计 dir-id 已落盘" || fail "L-25 缺 dir-id 审计"
    ledger_unlock
fi

echo "== L-26 CREATED 三态恢复（S-30 / S-12、T-09、T-10）=="
if [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-26 无 flock，recover 需要持锁"
else
    for want in 0 1 2; do
        re_ledger
        need_lock || true
        tid="$(ledger_txn_begin install a_b)"
        ledger_put a_b dir /tmp/x stack stack PREPARING exact '-' 'stack-20260101T000000Z-1' "$tid" >/dev/null
        ledger_set_state a_b CREATED >/dev/null
        ledger_probe_resource() { return "$want"; }
        ledger_recover stack >/dev/null; rc=$?
        ledger_get a_b
        got="${LEDGER_F[5]:-}"
        case "$want" in
            0) if [[ "$got" == "ACTIVE" && $rc -eq 0 ]]; then pass "L-26 CREATED + MATCH → ACTIVE"; else fail "L-26 CREATED/0 得到 $got / rc=$rc"; fi ;;
            *) if [[ "$got" == "ERROR" && $rc -eq 1 ]]; then pass "L-26 CREATED + $want → ERROR"; else fail "L-26 CREATED/$want 得到 $got / rc=$rc"; fi ;;
        esac
        unset -f ledger_probe_resource 2>/dev/null || true
        ledger_unlock
    done
fi

echo "== L-27 混合 DELETING + PREPARING 的同事务（S-30 / S-12、T-11）=="
if [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-27 无 flock，recover 需要持锁"
else
    re_ledger
    need_lock || true
    tid="$(ledger_txn_begin uninstall a_b)"
    ledger_put a_b dir /tmp/x stack stack PREPARING exact '-' 'stack-20260101T000000Z-1' "$tid" >/dev/null
    ledger_put a_c dir /tmp/y stack stack PREPARING exact '-' 'stack-20260101T000000Z-2' "$tid" >/dev/null
    ledger_set_state a_c CREATED >/dev/null
    ledger_set_state a_c DELETING >/dev/null
    ledger_probe_resource() { return 1; }      # a_b → FOREIGN
    out="$(ledger_recover stack)"; rc=$?
    ledger_get a_b; got_b="${LEDGER_F[5]:-}"
    ledger_get a_c; got_c="${LEDGER_F[5]:-}"
    assert_eq "ERROR" "$got_b" "L-27 同事务里 PREPARING + FOREIGN → ERROR"
    assert_eq "DELETING" "$got_c" "L-27 同事务里 DELETING 不被改写"
    if ledger_txn_scan | grep -qF -- "$tid"; then pass "L-27 混合事务保持 open（等 C 批删除重试）"; else fail "L-27 混合事务被提前收尾"; fi
    if [[ $rc -eq 1 ]]; then pass "L-27 rc=1（有 ERROR 与待重试项）"; else fail "L-27 rc=$rc（期望 1）"; fi
    unset -f ledger_probe_resource 2>/dev/null || true
    ledger_unlock
fi

# ---------------------------------------------------------------------------
# L-28…L-31：S-31 独立审计整改（父目录属主 / txn_end 残留 / 歧义不得重读）
# ---------------------------------------------------------------------------
echo "== L-28 父目录属主必须可信（S-31 / S-01、T-01、T-02）=="
AU="$WORK/anc-owner"
mkdir -p "$AU/child" 2>/dev/null
stat() {                                   # 只把该目录的 %u 换成外部 UID，其余透传
    if [[ "${1:-}" == "-c" && "${2:-}" == "%u" && "${3:-}" == "$AU" ]]; then printf '424242\n'; return 0; fi
    command stat "$@"
}
if _ledger_ancestors_ok "$AU/child"; then fail "L-28 不可信属主的 755 父目录被判安全"; else pass "L-28 不可信属主 755 → 拒绝"; fi
stat() {                                   # 再叠加 1777：sticky 不得抵消属主不可信
    if [[ "${1:-}" == "-c" && "${2:-}" == "%u" && "${3:-}" == "$AU" ]]; then printf '424242\n'; return 0; fi
    if [[ "${1:-}" == "-c" && "${2:-}" == "%a" && "${3:-}" == "$AU" ]]; then printf '1777\n'; return 0; fi
    command stat "$@"
}
if _ledger_ancestors_ok "$AU/child"; then fail "L-28 不可信属主的 sticky 父目录被判安全"; else pass "L-28 不可信属主 + 1777 → 仍拒绝"; fi
stat() {                                   # 属主换成当前 UID：应放行（防止修过头把本机也堵死）
    if [[ "${1:-}" == "-c" && "${2:-}" == "%u" && "${3:-}" == "$AU" ]]; then printf '%s\n' "$(id -u)"; return 0; fi
    command stat "$@"
}
if _ledger_ancestors_ok "$AU/child"; then pass "L-28 属主=当前 UID + 755 → 放行"; else fail "L-28 可信属主被误拒"; fi
unset -f stat 2>/dev/null || true
rm -rf -- "$AU"

echo "== L-29 state 目录身份采集失败 → 锁必须返回 5（S-31 / T-04）=="
if [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-29 无 flock，身份采集发生在取锁成功之后"
else
    re_ledger
    stat() {
        if [[ "${1:-}" == "-c" && "${2:-}" == "%d:%i" && "${3:-}" == */state ]]; then return 1; fi
        command stat "$@"
    }
    ledger_lock; rc=$?
    unset -f stat 2>/dev/null || true
    if [[ $rc -eq 5 ]]; then pass "L-29 取不到 state 身份 → rc=5"; else fail "L-29 rc=$rc（期望 5）"; fi
    assert_eq 0 "$LEDGER_HELD" "L-29 采集失败后不得留下半持锁状态"
    assert_eq "" "${LEDGER_ST_ID}" "L-29 采集失败不得写入 STATE 身份"
    ledger_unlock
fi

echo "== L-30 txn_end 现场删除失败必须报告（S-31 / S-11、T-07）=="
if [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-30 无 flock，txn_end 需要持锁"
else
    re_ledger
    need_lock || true
    tid="$(ledger_txn_begin install a_b)"
    rm() { return 1; }                      # 让现场文件删不掉
    ledger_txn_end "$tid" done; rc=$?
    unset -f rm 2>/dev/null || true
    if [[ $rc -eq 1 ]]; then pass "L-30 现场删不掉 → rc=1（不再谎报 0）"; else fail "L-30 rc=$rc（期望 1）"; fi
    [[ -s "$AUDIT" ]] && grep -q 'ledger txn-file-rm' "$AUDIT" && pass "L-30 审计 txn-file-rm 已落盘" || fail "L-30 缺 txn-file-rm 审计"
    ledger_unlock
fi

echo "== L-31 写盘歧义时禁止按路径重读（S-31 / S-12）=="
_ledger_paths
mkdir -p "$LEDGER_DIR" 2>/dev/null
printf 'LEDGER_VERSION|1\n' > "$LEDGER_FILE" 2>/dev/null
_L_VER=99
LEDGER_WRITE_AMBIGUOUS=1
_ledger_discard
if [[ "${_L_VER}" -eq 0 ]]; then
    pass "L-31 歧义状态下 discard 清空内存、未重读路径"
else
    fail "L-31 歧义状态下仍按路径重读（_L_VER=$_L_VER）"
fi
LEDGER_WRITE_AMBIGUOUS=0
_L_VER=1
_ledger_discard
if [[ "${_L_VER}" -eq 1 ]]; then
    pass "L-31 非歧义状态仍按路径重读（正常失败路径未被削弱）"
else
    fail "L-31 非歧义状态反而没重读（_L_VER=$_L_VER）"
fi
rm -f -- "$LEDGER_FILE" 2>/dev/null
_ledger_reset_arrays

# ---------------------------------------------------------------------------
# L-32…L-34：S-32 独立审计（写盘歧义后的删除 / 恢复返回码降级）
#   这三条是**分支级**用例：手工置 LEDGER_HELD=1 + 采集身份，只验证"失败语义"，
#   不替代锁用例（真锁语义由 L-01 / L-24 / L-25 覆盖，且本机为 SKIP）。
# ---------------------------------------------------------------------------
save_fn()    { declare -f "$1" > "$WORK/fn-$1.sh" 2>/dev/null; }
restore_fn() {
    unset -f "$1" 2>/dev/null || true
    if [[ -s "$WORK/fn-$1.sh" ]]; then . "$WORK/fn-$1.sh"; fi
}
manual_hold() {                       # 只为分支用例造"已持锁"状态
    re_ledger
    mkdir -m 700 -p "$TXND" 2>/dev/null
    _ledger_paths
    LEDGER_HELD=1
    LEDGER_DIR_ID="$(stat -c '%d:%i' "$LEDGER_DIR" 2>/dev/null)"
    LEDGER_ST_ID="$(stat -c '%d:%i' "$LEDGER_ST" 2>/dev/null)"
    LEDGER_WRITE_AMBIGUOUS=0
}
release_manual() {
    LEDGER_HELD=0; LEDGER_DIR_ID=""; LEDGER_ST_ID=""; LEDGER_WRITE_AMBIGUOUS=0
}

echo "== L-32 写盘歧义时 txn_begin 不得按路径删现场（S-32 / P1-B、T-32）=="
save_fn _ledger_write
manual_hold
_ledger_write() { LEDGER_WRITE_AMBIGUOUS=1; return 1; }      # 模拟"mv 已执行、写后身份复核失败"
before="$(ls "$TXND"/*.txn 2>/dev/null | wc -l)"
ledger_txn_begin install a_b >/dev/null; rc=$?
after="$(ls "$TXND"/*.txn 2>/dev/null | wc -l)"
restore_fn _ledger_write
if [[ $rc -eq 5 ]]; then pass "L-32 歧义写失败 → rc=5"; else fail "L-32 rc=$rc（期望 5）"; fi
if [[ "$after" -eq "$((before + 1))" ]]; then
    pass "L-32 现场文件被保留（歧义时不得盲删）"
else
    fail "L-32 现场被删/未创建：before=$before after=$after"
fi
if [[ -s "$AUDIT" ]] && grep -q 'ledger txn-ambiguous-keep' "$AUDIT"; then
    pass "L-32 审计 txn-ambiguous-keep 已落盘"
else
    fail "L-32 缺 txn-ambiguous-keep 审计"
fi
release_manual

echo "== L-33 recover 必须把 txn_end 的 5 原样上报（S-32 / P1-A、T-33）=="
save_fn ledger_txn_end
manual_hold
tid="$(ledger_txn_begin install a_b)"
ledger_put a_b dir /tmp/x stack stack PREPARING exact '-' 'stack-20260101T000000Z-1' "$tid" >/dev/null
ledger_set_state a_b ACTIVE >/dev/null
ledger_txn_end() { return 5; }                               # 账本写失败/不可用
ledger_recover stack >/dev/null; rc=$?
restore_fn ledger_txn_end
if [[ $rc -eq 5 ]]; then pass "L-33 txn_end=5 → recover=5（未降级成 1）"; else fail "L-33 recover=$rc（期望 5）"; fi
if [[ -s "$AUDIT" ]] && grep -q 'ledger txn-end-fatal' "$AUDIT"; then
    pass "L-33 审计 txn-end-fatal 已落盘"
else
    fail "L-33 缺 txn-end-fatal 审计"
fi
release_manual

echo "== L-34 recover 对 txn_end 的 1 只报待处理（S-32 / P1-A、T-34）=="
save_fn ledger_txn_end
manual_hold
tid="$(ledger_txn_begin install a_b)"
ledger_put a_b dir /tmp/x stack stack PREPARING exact '-' 'stack-20260101T000000Z-1' "$tid" >/dev/null
ledger_set_state a_b ACTIVE >/dev/null
ledger_txn_end() { return 1; }                               # 状态已落盘、现场残留
ledger_recover stack >/dev/null; rc=$?
restore_fn ledger_txn_end
if [[ $rc -eq 1 ]]; then pass "L-34 txn_end=1 → recover=1（待处理）"; else fail "L-34 recover=$rc（期望 1）"; fi
release_manual

# ---------------------------------------------------------------------------
# L-35…L-37：S-32 自审追加（同一类缺陷的其余落点）
#   "路径上有东西就删" 属于同一族错误：删现场必须同时证明目录身份 + 属性 + 文件内 id。
# ---------------------------------------------------------------------------
echo "== L-35 txn_end 现场内容不是本事务 → 不得删（S-32 自审）=="
manual_hold
tid="$(ledger_txn_begin install a_b)"
f="$TXND/$tid.txn"
printf 'TXN_FILE|txn-other-00000000-0|install|a_b|open|2026-01-01T00:00:00Z\n' > "$f"   # 名字对、内容不是自己的
ledger_txn_end "$tid" done >/dev/null; rc=$?
if [[ $rc -eq 1 ]]; then pass "L-35 内容不符 → rc=1（不谎报 0）"; else fail "L-35 rc=$rc（期望 1）"; fi
if [[ -e "$f" ]]; then pass "L-35 现场被保留（不凭文件名就删）"; else fail "L-35 现场被误删"; fi
[[ -s "$AUDIT" ]] && grep -q 'ledger txn-file-unsafe' "$AUDIT" && pass "L-35 审计 txn-file-unsafe 已落盘" || fail "L-35 缺 txn-file-unsafe 审计"
rm -f -- "$f" 2>/dev/null
release_manual

echo "== L-36 非歧义写失败仍必须清掉自己的现场（S-32 自审：防修过头）=="
save_fn _ledger_write
manual_hold
_ledger_write() { LEDGER_WRITE_AMBIGUOUS=0; return 1; }   # 失败但落点是确定的
ledger_txn_begin install a_b >/dev/null; rc=$?
restore_fn _ledger_write
left="$(ls "$TXND"/*.txn 2>/dev/null | wc -l)"
if [[ $rc -eq 5 ]]; then pass "L-36 非歧义写失败 → rc=5"; else fail "L-36 rc=$rc（期望 5）"; fi
if [[ "${left:-0}" -eq 0 ]]; then pass "L-36 自己的现场被清掉（正常路径未被削弱）"; else fail "L-36 残留 $left 个现场"; fi
release_manual

echo "== L-37 recover 动手前必须复核目录身份（S-32 自审）=="
manual_hold
tid="$(ledger_txn_begin install a_b)"
f="$TXND/$tid.txn"
LEDGER_DIR_ID="1:1"                                       # 模拟"持锁期间目录被换"
ledger_recover stack >/dev/null; rc=$?
if [[ $rc -eq 5 ]]; then pass "L-37 目录身份不符 → recover=5"; else fail "L-37 recover=$rc（期望 5）"; fi
if [[ -e "$f" ]]; then pass "L-37 身份不符时不动现场"; else fail "L-37 身份不符仍删了现场"; fi
[[ -s "$AUDIT" ]] && grep -q 'ledger dir-swapped' "$AUDIT" && pass "L-37 审计 dir-swapped 已落盘" || fail "L-37 缺 dir-swapped 审计"
rm -f -- "$f" 2>/dev/null
release_manual

echo "== L-38 悬空符号链接不得被当成\"不存在\"（S-34 / 修订05 P2-02）=="
manual_hold
dangle="$TXND/txn-20260101t000000z-911.txn"
if ln -s "$WORK/no-such-target" "$dangle" 2>/dev/null; then
    _ledger_txn_cleanup "$dangle" "txn-20260101t000000z-911" "txn-dangle-rm" "txn-dangle-keep"; rc=$?
    if [[ $rc -eq 2 ]]; then pass "L-38 悬空链接 → 2（证明不了归属，拒删；不是 0=本来就没有，也不是 1=删失败）"; else fail "L-38 rc=$rc（期望 2）"; fi
    if [[ -L "$dangle" ]]; then pass "L-38 链接本身未被删/未被改写"; else fail "L-38 链接被删或被替换"; fi
    if grep -q 'ledger txn-dangle-keep' "$AUDIT" 2>/dev/null; then pass "L-38 审计 txn-dangle-keep 已落盘"; else fail "L-38 缺 txn-dangle-keep 审计（异常现场被静默略过）"; fi
    rm -f -- "$dangle"
else
    skip "L-38 本机无法创建符号链接（MSYS/Linux 之外的环境）"
fi
release_manual

echo "== L-39 recover 必须审计并保留悬空符号链接（S-34 / 修订05 P2-02）=="
if [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-39 无 flock，recover 需要持锁"
else
    manual_hold
    dangle="$TXND/txn-20260101t000000z-912.txn"
    if ln -s "$WORK/no-such-target" "$dangle" 2>/dev/null; then
        ledger_recover stack >/dev/null 2>&1; rc=$?
        if [[ $rc -eq 0 ]]; then pass "L-39 recover 返回 0（悬空链接不算待处理事务）"; else fail "L-39 recover=$rc（期望 0）"; fi
        if [[ -L "$dangle" ]]; then pass "L-39 悬空链接被保留"; else fail "L-39 悬空链接被删"; fi
        if grep -q 'ledger txn-file-unsafe' "$AUDIT" 2>/dev/null; then pass "L-39 审计 txn-file-unsafe 已落盘"; else fail "L-39 缺 txn-file-unsafe 审计（被 continue 静默跳过）"; fi
        rm -f -- "$dangle"
    else
        skip "L-39 本机无法创建符号链接"
    fi
    release_manual
fi

echo "== L-40 recover 的孤儿删除必须走统一清理入口（S-34 / 修订05 P2-01）=="
manual_hold
orph="$TXND/txn-20260101t000000z-913.txn"
printf 'TXN_FILE|txn-20260101t000000z-913|install|a_b|open|20260101T000000Z\n' > "$orph"
chmod 600 "$orph" 2>/dev/null
calls="$WORK/txn-cleanup-calls.txt"
: > "$calls"
save_fn _ledger_txn_cleanup
_ledger_txn_cleanup() { printf '%s\t%s\n' "$1" "$2" >> "$calls"; return 0; }
ledger_recover stack >/dev/null 2>&1
restore_fn _ledger_txn_cleanup
if grep -qF "$orph" "$calls" 2>/dev/null; then
    pass "L-40 孤儿现场经 _ledger_txn_cleanup 处理（不再直连 rm）"
else
    fail "L-40 孤儿现场绕过了统一清理入口"
fi
rm -f -- "$orph"
release_manual

echo "== L-41 测试固定 umask 022（S-34 / 修订05 §8.3）=="
if [[ "$UMASK_AT_START" == "0022" ]]; then pass "L-41 建目录前 umask=0022（不依赖调用方环境）"; else fail "L-41 建目录前 umask=$UMASK_AT_START（期望 0022）"; fi
if [[ $HAS_MODE -eq 1 ]]; then
    # 要保的不是"恰好 755"，而是"父目录链看到的那件事"：§4.7 只拒"组/他人可写"（775/777）。
    # 700 也合规（harness 可能把工作区收紧到 700）；真正要抓的反例是 umask 002 建出的 775。
    _l41bad=""
    for _l41d in "$ROOT" "$ROOT/state"; do
        _l41m="$(stat -c '%a' "$_l41d" 2>/dev/null)"
        if [[ -z "$_l41m" ]]; then _l41bad="$_l41bad$_l41d:? "; continue; fi
        (( 8#$_l41m & 8#022 )) && _l41bad="$_l41bad$_l41d:$_l41m "
    done
    if [[ -z "$_l41bad" ]]; then pass "L-41 工作区目录无组/他人写位（775 会让父目录链拒绝整轮）"; else fail "L-41 工作区目录可被组/他人写：$_l41bad"; fi
else
    skip "L-41 本机模式位不可判（MSYS），工作区目录模式只能 Linux 实机判"
fi


echo "== L-42 A-11：DELETING 仅能经快照匹配的成功出口清账（S-50）=="
if [[ $HAS_FLOCK -eq 0 ]]; then
    skip "L-42 本机无 flock，无法验证持锁删除出口"
else
    manual_hold
    tid_a11="$(ledger_txn_begin uninstall a_b)"
    ledger_put a_b docker-network monitoring stack stack PREPARING exact network-id-123 session-20270102 "$tid_a11"
    ledger_set_state a_b ACTIVE
    ledger_set_state a_b DELETING
    tid_other="$(ledger_txn_begin install x_y)"
    ledger_put x_y dir "$WORK/other" stack stack ACTIVE exact "1:2:755:0:0" session-other-20270102 "$tid_other"
    cp -- "$LEDGER_FILE" "$WORK/a11-before-ledger"

    ledger_drop a_b; a11_drop_rc=$?
    if [[ $a11_drop_rc -eq 1 ]] && cmp -s "$LEDGER_FILE" "$WORK/a11-before-ledger"; then
        pass "L-42 原 ledger_drop 拒绝 DELETING，账本字节不变"
    else
        fail "L-42 原 ledger_drop 不应清理 DELETING（rc=$a11_drop_rc）"
    fi

    ledger_drop_deleted a_b docker-network monitoring wrong-identity session-20270102; a11_bad_ident_rc=$?
    if [[ $a11_bad_ident_rc -eq 1 ]] && cmp -s "$LEDGER_FILE" "$WORK/a11-before-ledger"; then
        pass "L-42 删除出口拒绝 identity 快照不符，账本字节不变"
    else
        fail "L-42 identity 快照不符未被拒绝（rc=$a11_bad_ident_rc）"
    fi

    ledger_drop_deleted a_b docker-network wrong-name network-id-123 session-20270102; a11_bad_name_rc=$?
    if [[ $a11_bad_name_rc -eq 1 ]] && cmp -s "$LEDGER_FILE" "$WORK/a11-before-ledger"; then
        pass "L-42 删除出口拒绝 name 快照不符，账本字节不变"
    else
        fail "L-42 name 快照不符未被拒绝（rc=$a11_bad_name_rc）"
    fi

    ledger_drop_deleted a_b docker-network monitoring network-id-123 wrong-session; a11_bad_session_rc=$?
    if [[ $a11_bad_session_rc -eq 1 ]] && cmp -s "$LEDGER_FILE" "$WORK/a11-before-ledger"; then
        pass "L-42 删除出口拒绝 session 快照不符，账本字节不变"
    else
        fail "L-42 session 快照不符未被拒绝（rc=$a11_bad_session_rc）"
    fi

    ledger_drop_deleted a_b docker-image monitoring network-id-123 session-20270102; a11_bad_type_rc=$?
    if [[ $a11_bad_type_rc -eq 1 ]] && cmp -s "$LEDGER_FILE" "$WORK/a11-before-ledger"; then
        pass "L-42 删除出口拒绝 type 快照不符，账本字节不变"
    else
        fail "L-42 type 快照不符未被拒绝（rc=$a11_bad_type_rc）"
    fi

    ledger_drop_deleted a_b docker-network monitoring network-id-123 session-20270102; a11_good_rc=$?
    if [[ $a11_good_rc -eq 0 ]]; then
        pass "L-42 匹配的 DELETING 快照通过专用成功出口"
    else
        fail "L-42 合法 DELETING 快照被拒绝（rc=$a11_good_rc）"
    fi
    ledger_get a_b; a11_gone_rc=$?
    ledger_get x_y; a11_other_rc=$?
    if [[ $a11_gone_rc -eq 1 && $a11_other_rc -eq 0 ]]; then
        pass "L-42 只移除目标资源，其他资源仍存在"
    else
        fail "L-42 资源行结果错误（目标 rc=$a11_gone_rc，其他 rc=$a11_other_rc）"
    fi
    ledger_load
    if ! _ledger_has_ref a_b stack owner && _ledger_has_ref x_y stack owner; then
        pass "L-42 只删除目标 REF 行，其他 REF 保留"
    else
        fail "L-42 REF 行删除范围错误"
    fi
    if [[ "$(_ledger_find_txn "$tid_a11")" != "" && "${_L_TXN_STATE[$(_ledger_find_txn "$tid_a11")]:-}" == "open" ]]; then
        pass "L-42 drop_deleted 不结束事务，TXN 仍为 open"
    else
        fail "L-42 drop_deleted 意外结束或删除 TXN"
    fi
    ledger_drop_deleted a_b; a11_short_rc=$?
    ledger_drop_deleted a_b docker-network monitoring - session-20270102; a11_placeholder_rc=$?
    if [[ $a11_short_rc -eq 5 && $a11_placeholder_rc -eq 5 ]]; then
        pass "L-42 缺参与占位快照均 fail-closed 返回 5"
    else
        fail "L-42 缺参/占位快照返回错误（缺参=$a11_short_rc，占位=$a11_placeholder_rc）"
    fi
    ledger_txn_end "$tid_a11" done
    ledger_txn_end "$tid_other" done
    release_manual
    ledger_drop_deleted a_b docker-network monitoring network-id-123 session-20270102; a11_unlocked_rc=$?
    if [[ $a11_unlocked_rc -eq 5 ]]; then
        pass "L-42 未持锁调用删除出口返回 5"
    else
        fail "L-42 未持锁调用返回 $a11_unlocked_rc（期望 5）"
    fi
fi

finish_case "ledger"

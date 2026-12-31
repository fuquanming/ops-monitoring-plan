#!/usr/bin/env bash
# 纯 Bash + GNU tar 归档安全校验测试（不依赖任何额外语言运行时）
# 说明：fixture 用系统 tar/ln/mkfifo 生成；Windows 等环境无法创建 symlink/hardlink/device 时记录 SKIP 原因，不伪报通过。
set -uo pipefail
unset -f rm rmdir 2>/dev/null || true
unset BASH_ENV 2>/dev/null || true
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
DEPLOY="$(cd "$SCRIPT_DIR/../deploy" && pwd -P)"
source "$DEPLOY/adapters/linux-systemd-openresty/archive.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/lib/workroot.sh"

PASS=0
FAIL=0
SKIP=0
pass() { PASS=$((PASS+1)); printf '  [PASS] %s\n' "$*"; }
fail() { FAIL=$((FAIL+1)); printf '  [FAIL] %s\n' "$*" >&2; }
skip() { SKIP=$((SKIP+1)); printf '  [SKIP] %s\n' "$*"; }

# 设备节点能力探针：<能创建> 与 <能删除> 必须同时成立。
#   为什么不能只看 mknod 返回值：MSYS 下 mknod 返回 0，实际生成的是带只读属性的
#   `chardev.lnk`，`rm`/`rmdir` 一律 Operation not permitted。这种节点一旦落在
#   测试工作根里，本组必然以 rc=20 退出并遗留 `.tar-test.*`，还会连带让
#   platform-safety 的 A42（依赖本组 rc=0 与「无残留工作区」）失败。
#   安全约束（固定路径会带来复用/符号链接跟随/root 误删风险，故全部禁止）：
#     1) 只认本进程新建的唯一目录：mktemp -d + umask 077，不复用任何已存在路径；
#     2) 不 -L 跟随、不清理他人内容，只删自己创建的 node 与自己创建的目录；
#     3) MSYS/CYGWIN 直接判否，连节点都不创建（该平台 mknod 语义即 .lnk 模拟，
#        判否是确定结论，不需要用一次"造了再删不掉"去证明）；
#     4) 探针目录落 OS 临时目录而非工作根：判否时不会污染工作根，也不会让本组 rc≠0。
#   已知限制：探针与真正夹具不在同一文件系统。本组的退出清理本身就要求 `rm` 在
#   工作根可用，探针只用来判定"这台机器的 mknod 语义是否可清理"；两者结论一致时
#   用例才执行，见设计文档 §8.1。
device_node_usable() {
    local old_umask dir node rc=1
    case "$(uname -s 2>/dev/null || printf 'unknown')" in
        MSYS*|MINGW*|CYGWIN*) return 1 ;;
    esac
    old_umask="$(umask)"
    umask 077
    dir="$(mktemp -d "${TMPDIR:-/tmp}/.phase2-tar-devprobe.XXXXXX" 2>/dev/null)"
    if [[ -z "$dir" || ! -d "$dir" ]]; then
        umask "$old_umask"
        return 1
    fi
    node="$dir/chardev"
    if mknod "$node" c 1 3 2>/dev/null && rm -f "$node" 2>/dev/null; then
        rc=0
    fi
    if [[ -e "$node" || -L "$node" ]]; then
        printf '[提示] 设备节点探针残留（本机 mknod 产物不可删除）：%s\n' "$node" >&2
    fi
    rmdir "$dir" 2>/dev/null || true
    umask "$old_umask"
    return "$rc"
}

# 取锁 → 建目录 → 装 trap → 登记（顺序不可换：锁早于建区防启动清理互删，trap 早于登记防无人回收）
WORKROOT_CANON="$(workroot_require)" || exit $?
WR="$WORKROOT_CANON"
workroot_lock || exit $?
TMP="$(mktemp -d "$WR/.tar-test.XXXXXX")" || {
    printf '[失败] 无法创建临时目录：%s/.tar-test.XXXXXX\n' "$WR" >&2
    workroot_unlock
    exit 12
}
trap 'trap_rc=$?
      unset -f rm rmdir 2>/dev/null
      workroot_script_exit "$TMP" "$trap_rc"' EXIT
owned_dir_register "$TMP" || {
    rc=$?
    printf '[失败] 临时目录登记失败（rc=%s），已尽力清理\n' "$rc" >&2
    printf '[失败] 临时目录未清理，请人工删除：%s\n' "$TMP" >&2
    exit "$rc"
}

SRC="$TMP/src"
mkdir -p "$SRC/redis_exporter-v1"
printf '#!/bin/sh\necho fake-redis-exporter\n' > "$SRC/redis_exporter-v1/redis_exporter"
chmod +x "$SRC/redis_exporter-v1/redis_exporter" 2>/dev/null || true
printf 'license text\n' > "$SRC/redis_exporter-v1/LICENSE"
chmod 644 "$SRC/redis_exporter-v1/LICENSE"

make_archive() {
    local name="$1"; shift
    tar "$@" -czf "$TMP/$name" -C "$SRC" ${EXTRA_TAR_ARGS:-}
}

run_expect_fail() {
    local name="$1" archive="$2" expected="$3"
    local outdir="$TMP/out-$name" out_file="$TMP/out-$name.txt" rc
    rm -rf "$outdir"; mkdir -p "$outdir"; chmod 700 "$outdir" 2>/dev/null || true
    adapter_archive_validate_and_extract "$archive" "$outdir" "redis_exporter" > "$out_file" 2>&1; rc=$?
    local out; out="$(cat "$out_file" 2>/dev/null || true)"
    if [[ $rc -ne 0 && "$out" == *"$expected"* ]]; then
        pass "$name 被拒绝（$expected）"
    else
        fail "$name 未被正确拒绝（rc=$rc，输出：$(printf '%s' "$out" | tr '\n' ' ')）"
    fi
}

# 1) 合法归档（含目录、二进制、LICENSE）
tar -czf "$TMP/valid.tar.gz" -C "$SRC" redis_exporter-v1
mkdir -p "$TMP/out-valid"; chmod 700 "$TMP/out-valid" 2>/dev/null || true
adapter_archive_validate_and_extract "$TMP/valid.tar.gz" "$TMP/out-valid" "redis_exporter" > "$TMP/valid.out" 2>&1; rc=$?
out="$(cat "$TMP/valid.out" 2>/dev/null || true)"
if [[ $rc -eq 0 && -n "${ARCHIVE_EXTRACTED_BIN:-}" && -f "$ARCHIVE_EXTRACTED_BIN" && ! -L "$ARCHIVE_EXTRACTED_BIN" && "$ARCHIVE_EXTRACTED_BIN" == "$TMP/out-valid/redis_exporter-v1/redis_exporter" ]]; then
    pass "合法归档通过并只提取目标二进制"
else
    fail "合法归档校验失败（rc=$rc，输出：$(printf '%s' "$out" | tr '\n' ' ')）"
fi

# 2) 重复成员（--hard-dereference 强制存成两个普通文件，避免被 tar 自动合并为硬链接）
tar --hard-dereference -czf "$TMP/dup.tar.gz" -C "$SRC" redis_exporter-v1/LICENSE redis_exporter-v1/LICENSE
run_expect_fail "重复成员" "$TMP/dup.tar.gz" "重复"

# 3) 绝对路径
tar -czPf "$TMP/abs.tar.gz" "$SRC/redis_exporter-v1/LICENSE"
run_expect_fail "绝对路径" "$TMP/abs.tar.gz" "绝对路径"

# 4) .. 路径穿越
mkdir -p "$SRC/a" "$SRC/b"; printf 'x\n' > "$SRC/b/file"
( cd "$SRC/a" && tar -czPf "$TMP/dotdot.tar.gz" ../b/file ) 2>/dev/null || true
if [[ -f "$TMP/dotdot.tar.gz" ]]; then
    run_expect_fail ".. 路径穿越" "$TMP/dotdot.tar.gz" ".."
else
    skip "当前 tar 无法构造 .. 路径穿越 fixture"
fi

# 5) PAX 长路径（合法，应通过）
LONG="redis_exporter-v1/$(printf 'a%.0s' $(seq 1 120))/redis_exporter"
mkdir -p "$SRC/$(dirname "$LONG")"
cp "$SRC/redis_exporter-v1/redis_exporter" "$SRC/$LONG"
tar --format=pax -czf "$TMP/long.tar.gz" -C "$SRC" "$LONG"
mkdir -p "$TMP/out-long"; chmod 700 "$TMP/out-long" 2>/dev/null || true
adapter_archive_validate_and_extract "$TMP/long.tar.gz" "$TMP/out-long" "redis_exporter" > "$TMP/long.out" 2>&1; rc=$?
out="$(cat "$TMP/long.out" 2>/dev/null || true)"
if [[ $rc -eq 0 && -n "${ARCHIVE_EXTRACTED_BIN:-}" && -f "$ARCHIVE_EXTRACTED_BIN" ]]; then
    pass "PAX/GNU longname 合法长路径通过"
else
    fail "PAX 长路径被误拒（rc=$rc，输出：$(printf '%s' "$out" | tr '\n' ' ')）"
fi

# 5b) 恶意 PAX/GNU longname：最终生效路径含 ..（超长路径触发 PAX/GNU longname 扩展头）
BADLONG_DIR="$(printf 'b%.0s' $(seq 1 120))"
mkdir -p "$SRC/a" "$SRC/$BADLONG_DIR"
printf 'x\n' > "$SRC/$BADLONG_DIR/file"
( cd "$SRC/a" && tar --format=pax -czPf "$TMP/pax-bad.tar.gz" "../$BADLONG_DIR/file" ) 2>/dev/null || true
if [[ -f "$TMP/pax-bad.tar.gz" ]]; then
    run_expect_fail "恶意 PAX 长路径(..)" "$TMP/pax-bad.tar.gz" ".."
else
    skip "当前 tar 无法构造恶意 PAX 长路径 fixture"
fi
( cd "$SRC/a" && tar --format=gnu -czPf "$TMP/gnu-bad.tar.gz" "../$BADLONG_DIR/file" ) 2>/dev/null || true
if [[ -f "$TMP/gnu-bad.tar.gz" ]]; then
    run_expect_fail "恶意 GNU longname(..)" "$TMP/gnu-bad.tar.gz" ".."
else
    skip "当前 tar 无法构造恶意 GNU longname fixture"
fi

# 6) FIFO 特殊成员
if mkfifo "$SRC/pipe1" 2>/dev/null; then
    tar -czf "$TMP/fifo.tar.gz" -C "$SRC" pipe1
    run_expect_fail "FIFO 特殊成员" "$TMP/fifo.tar.gz" "类型"
else
    skip "当前环境无法创建 FIFO（mkfifo 不可用），未验证"
fi

# 7) 符号链接成员（需要真实 symlink 能力）
if ln -s redis_exporter-v1/redis_exporter "$SRC/linkbin" 2>/dev/null && [[ -L "$SRC/linkbin" ]]; then
    tar -czf "$TMP/symlink.tar.gz" -C "$SRC" linkbin
    run_expect_fail "符号链接成员" "$TMP/symlink.tar.gz" "类型"
    rm -f "$SRC/linkbin"
else
    skip "当前环境不支持真实符号链接（ln -s 失败），symlink 成员拒绝未在本地验证；目标 Linux 必须执行"
fi

# 8) 硬链接成员
if ln "$SRC/redis_exporter-v1/LICENSE" "$SRC/hardlic" 2>/dev/null; then
    tar -czf "$TMP/hardlink.tar.gz" -C "$SRC" redis_exporter-v1/LICENSE hardlic
    run_expect_fail "硬链接成员" "$TMP/hardlink.tar.gz" "类型"
    rm -f "$SRC/hardlic"
else
    skip "当前环境不支持硬链接（ln 失败），hardlink 成员拒绝未在本地验证；目标 Linux 必须执行"
fi

# 9) 设备特殊文件（需要特权/内核支持；无权限或节点不可删除则显式 SKIP）
if ! device_node_usable; then
    skip "当前环境 mknod 不可用或其产物不可删除（MSYS 以只读 .lnk 模拟），设备成员拒绝未本地验证；目标 Linux 必须验证"
elif mknod "$SRC/chardev" c 1 3 2>/dev/null; then
    tar -czf "$TMP/device.tar.gz" -C "$SRC" chardev
    run_expect_fail "字符设备成员" "$TMP/device.tar.gz" "类型"
    rm -f "$SRC/chardev"
else
    skip "当前环境无权限创建字符设备（mknod 失败），设备成员拒绝未本地验证；目标 Linux 必须验证"
fi

echo
printf 'tar-safety：PASS=%d FAIL=%d SKIP=%d\n' "$PASS" "$FAIL" "$SKIP"
[[ $FAIL -eq 0 ]]

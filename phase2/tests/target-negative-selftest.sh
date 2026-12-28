#!/usr/bin/env bash
# =============================================================================
# 目标 Linux 负向安全自检（只写 /tmp，不触碰 /opt/monitoring 与真实 systemd）
# 覆盖：
#   1) 真实 symlink 恶意归档成员拒绝
#   2) 根目录 symlink（--root 指向符号链接）拒绝
#   3) GNU tar PAX / GNU longname 恶意长路径归档拒绝
# 依赖：Bash、GNU tar、gzip、GNU coreutils（mktemp/ln/find/rm/rmdir 等；不依赖 realpath）
# 用法：
#   bash target-negative-selftest.sh [deploy目录]
#   默认：优先使用脚本所在仓库的 ../deploy；否则尝试 /home/deploy
#   目标机示例：bash target-negative-selftest.sh /home/deploy
# 退出码：0=全部 PASS；1=存在 FAIL 或 SKIP（目标 Linux 应 FAIL=0 且 SKIP=0）
# =============================================================================
set -uo pipefail
unset -f rm rmdir 2>/dev/null || true
unset BASH_ENV 2>/dev/null || true

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
if [[ -n "${1:-}" ]]; then
    DEPLOY_DIR="$1"
elif [[ -d "$SCRIPT_DIR/../deploy/adapters/linux-systemd-openresty" ]]; then
    DEPLOY_DIR="$(cd "$SCRIPT_DIR/../deploy" && pwd -P)"
elif [[ -d "/home/deploy/adapters/linux-systemd-openresty" ]]; then
    DEPLOY_DIR="/home/deploy"
else
    printf '[失败] 未找到 deploy 目录；用法：bash %s <deploy目录>\n' "$0" >&2
    exit 1
fi
ARCHIVE_SH="$DEPLOY_DIR/adapters/linux-systemd-openresty/archive.sh"
PLATFORM_CTL="$DEPLOY_DIR/platform-ctl.sh"
[[ -f "$ARCHIVE_SH" && -f "$PLATFORM_CTL" ]] || {
    printf '[失败] deploy 目录不完整：%s\n' "$DEPLOY_DIR" >&2
    exit 1
}

# shellcheck source=/dev/null
source "$ARCHIVE_SH"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/lib/workroot.sh"

PASS=0
FAIL=0
SKIP=0
pass() { PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$*"; }
fail() { FAIL=$((FAIL + 1)); printf '  [FAIL] %s\n' "$*" >&2; }
skip() { SKIP=$((SKIP + 1)); printf '  [SKIP] %s\n' "$*"; }

# 取锁 → 建目录 → 装 trap → 登记（与 test-tar-safety.sh 同构）
WORKROOT_CANON="$(workroot_require)" || { printf '[失败] 工作根不可用\n' >&2; exit $?; }
WR="$WORKROOT_CANON"
workroot_lock || exit $?
TMP="$(mktemp -d "$WR/negative-selftest.XXXXXX")" || {
    printf '[失败] 无法创建临时目录：%s/negative-selftest.XXXXXX\n' "$WR" >&2
    workroot_unlock
    exit 12
}
trap 'rc=$?
      unset -f rm rmdir 2>/dev/null
      workroot_script_exit "$TMP" "$rc"' EXIT
owned_dir_register "$TMP" || {
    rc=$?
    printf '[失败] 临时目录登记失败（rc=%s），已尽力清理\n' "$rc" >&2
    printf '[失败] 临时目录未清理，请人工删除：%s\n' "$TMP" >&2
    exit "$rc"
}

printf '目标机负向安全自检\n'
printf '  deploy 目录：%s\n' "$DEPLOY_DIR"
printf '  临时目录：%s（结束后自动清理）\n' "$TMP"
printf '  系统：%s\n' "$(uname -srm 2>/dev/null || echo unknown)"
printf '  GNU tar：%s\n' "$(tar --version 2>/dev/null | head -n 1 || echo unknown)"

SRC="$TMP/src"
mkdir -p "$SRC/redis_exporter-v1"
printf '#!/bin/sh\necho fake-redis-exporter\n' > "$SRC/redis_exporter-v1/redis_exporter"
chmod +x "$SRC/redis_exporter-v1/redis_exporter" 2>/dev/null || true

run_archive_expect_fail() {
    local name="$1" archive="$2" expected="$3"
    local outdir="$TMP/out-$name" out_file="$TMP/out-$name.txt" rc out
    rm -rf "$outdir"
    mkdir -p "$outdir"
    chmod 700 "$outdir" 2>/dev/null || true
    adapter_archive_validate_and_extract "$archive" "$outdir" "redis_exporter" > "$out_file" 2>&1
    rc=$?
    out="$(cat "$out_file" 2>/dev/null || true)"
    if [[ $rc -ne 0 && "$out" == *"$expected"* ]]; then
        pass "$name 被拒绝（$expected）"
    else
        fail "$name 未被正确拒绝（rc=$rc，输出：$(printf '%s' "$out" | tr '\n' ' ')）"
    fi
    if [[ -n "$(find "$outdir" -mindepth 1 -print -quit 2>/dev/null)" ]]; then
        fail "$name 被拒绝后解压目录仍有残留文件：$outdir"
    else
        pass "$name 被拒绝后未解压任何文件"
    fi
}

echo
echo "== 1) 真实 symlink 恶意归档成员 =="
if ln -s /etc/passwd "$SRC/evil_link" 2>/dev/null && [[ -L "$SRC/evil_link" ]]; then
    tar -czf "$TMP/symlink.tar.gz" -C "$SRC" redis_exporter-v1/redis_exporter evil_link
    run_archive_expect_fail "symlink 恶意归档" "$TMP/symlink.tar.gz" "类型"
    rm -f "$SRC/evil_link"
else
    skip "当前环境无法创建真实符号链接（目标 Linux 应可创建并 PASS）"
fi

echo
echo "== 2) 根目录 symlink（--root 指向符号链接） =="
REAL_ROOT="$TMP/real-root"
LINK_ROOT="$TMP/root-link"
mkdir -p "$REAL_ROOT"
if ln -s "$REAL_ROOT" "$LINK_ROOT" 2>/dev/null && [[ -L "$LINK_ROOT" ]]; then
    out_file="$TMP/root-symlink.out"
    bash "$PLATFORM_CTL" exporter install redis --root "$LINK_ROOT" --dry-run < /dev/null > "$out_file" 2>&1
    rc=$?
    out="$(cat "$out_file" 2>/dev/null || true)"
    if [[ $rc -ne 0 && "$out" == *"非法或危险"* ]]; then
        pass "根目录 symlink 被拒绝（--root 非法或危险）"
    else
        fail "根目录 symlink 未被正确拒绝（rc=$rc，输出：$(printf '%s' "$out" | tr '\n' ' ')）"
    fi
    if [[ -z "$(find "$REAL_ROOT" -mindepth 1 -print -quit 2>/dev/null)" ]]; then
        pass "根目录 symlink 拒绝后链接目标目录未被写入"
    else
        fail "根目录 symlink 拒绝后链接目标目录出现文件：$REAL_ROOT"
    fi
else
    skip "当前环境无法创建目录符号链接（目标 Linux 应可创建并 PASS）"
fi

echo
echo "== 3) GNU tar PAX / GNU longname 恶意长路径归档 =="
BADLONG_DIR="$(printf 'b%.0s' {1..120})"
mkdir -p "$SRC/a" "$SRC/$BADLONG_DIR"
printf 'x\n' > "$SRC/$BADLONG_DIR/file"
if ( cd "$SRC/a" && tar --format=pax -czPf "$TMP/pax-bad.tar.gz" "../$BADLONG_DIR/file" ) 2>/dev/null && [[ -f "$TMP/pax-bad.tar.gz" ]]; then
    run_archive_expect_fail "恶意 PAX 长路径(..)" "$TMP/pax-bad.tar.gz" ".."
else
    fail "无法构造恶意 PAX 长路径归档 fixture"
fi
if ( cd "$SRC/a" && tar --format=gnu -czPf "$TMP/gnu-bad.tar.gz" "../$BADLONG_DIR/file" ) 2>/dev/null && [[ -f "$TMP/gnu-bad.tar.gz" ]]; then
    run_archive_expect_fail "恶意 GNU longname(..)" "$TMP/gnu-bad.tar.gz" ".."
else
    fail "无法构造恶意 GNU longname 归档 fixture"
fi

echo
printf 'negative-selftest：PASS=%d FAIL=%d SKIP=%d\n' "$PASS" "$FAIL" "$SKIP"
if [[ $FAIL -eq 0 && $SKIP -eq 0 ]]; then
    printf '结果：全部 PASS（目标机负向安全自检通过）\n'
    exit 0
fi
printf '结果：存在 FAIL 或 SKIP（目标 Linux 应 FAIL=0 且 SKIP=0）\n' >&2
exit 1

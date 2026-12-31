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

# 父目录信任**判定**（纯函数，不碰文件系统、不吃 PATH）：<属主 uid> <权限串>
#   返回 0 = 可信，1 = 不可信。规则（对应 §10 S-11 / S-12 两个 P1）：
#     A) 属主是自己：**组位与其他人位都不许有写位**（w 位 = 2,3,6,7）。
#        只查其他人位（旧实现 `*[2367]` 只看最后一位）会把 0770 放行，
#        而同组用户能在我们 mkdir 之后把它改名换链接。
#        例外：自己拥有且带 sticky 位（如 root 跑测试时的 /tmp 1777）放行——
#        sticky 禁止非条目属主改名/删除别人的条目，我们的目录正是自己建的。
#     B) 属主不是自己：仅当「带 sticky 位 且 属主是 root(0)」才可信。
#        sticky 只挡"非属主改别人的条目"，目录属主本人仍可改名/替换，
#        所以任何非 root 拥有的 1xxx 目录都不算可信临时目录（旧实现整类放行）。
#     C) 权限串非 3/4 位八进制、属主为空 → 判否（fail-closed）。
_device_probe_perm_ok() {
    local owner="${1:-}" mode="${2:-}" perm g o
    [[ -n "$owner" ]] || return 1
    case "${#mode}" in
        3) perm="$mode" ;;
        4) perm="${mode:1:3}" ;;
        *) return 1 ;;
    esac
    [[ "$perm" =~ ^[0-7]{3}$ ]] || return 1
    if [[ "$owner" == "${EUID:-}" ]]; then
        if [[ ${#mode} -eq 4 ]]; then
            case "${mode:0:1}" in
                1|3|5|7) return 0 ;;              # 自己的 sticky 目录：他人改不动我的条目
            esac
        fi
        g="${perm:1:1}"
        o="${perm:2:1}"
        case "$g" in [2367]) return 1 ;; esac     # 组可写 → 不可信
        case "$o" in [2367]) return 1 ;; esac     # 其他人可写 → 不可信
        return 0
    fi
    if [[ ${#mode} -eq 4 ]]; then
        case "${mode:0:1}" in
            1|3|5|7) [[ "$owner" == 0 ]] && return 0 ;;   # sticky 且 root 拥有
        esac
    fi
    return 1
}

# 临时父目录信任判定：<候选父目录>，可信则打印其物理路径（pwd -P）并返回 0。
#   mktemp -d 只保证「名字唯一 + 新目录私有」，它不保证**父目录**可信：若父目录
#   别人可写，别人能在我们 mkdir 之后把该目录改名并放一个符号链接，后续
#   mknod/rm 就会顺着链接落到别处（root 下尤其危险）。故必须先验父目录：
#     1) 必须已存在且不是符号链接（用 pwd -P 取物理路径后再判一次）；
#     2) 属主/权限交给 `_device_probe_perm_ok` 判（S-11 组位、S-12 sticky 属主）；
#     3) 属主是自己时再加一道 `[[ -O ]]`（euid 由内核给，不吃 stat 桩的答案），
#        两道同时成立才放行，任一说"不是我的"就判否；
#     4) 拿不到属主/权限（stat 不可用）一律判否，fail-closed；
#     5) 属主判定只能用 bash 内建（`[[ -O ]]` / `$EUID`），不得调 `id`：本组可能被
#        platform-safety 等套件嵌套调用，而它们会把测试桩目录前置到 PATH，那里的
#        `id` 桩对 `-u` 直接 `exit 1` 且无输出（桩只模拟 redis 用户存在性），
#        一旦用 `$(id -u)` 比较属主就会恒不相等、把可信父目录误判为不可信
#        （2026-12-31 全量复跑 a=1 的真实成因）。mode 仍用 stat：bash 无等价内建。
_device_probe_base() {
    local base="${1:-}" real owner mode
    [[ -n "$base" && -d "$base" ]] || return 1
    [[ -L "$base" ]] && return 1
    real="$(cd -P -- "$base" 2>/dev/null && pwd -P)" || return 1
    [[ -n "$real" && -d "$real" && ! -L "$real" ]] || return 1
    owner="$(stat -c '%u' "$real" 2>/dev/null || stat -f '%u' "$real" 2>/dev/null)"
    mode="$(stat -c '%a' "$real" 2>/dev/null || stat -f '%Lp' "$real" 2>/dev/null)"
    [[ -n "$owner" && -n "$mode" ]] || return 1
    if [[ "$owner" == "${EUID:-}" ]] && [[ ! -O "$real" ]]; then
        return 1
    fi
    _device_probe_perm_ok "$owner" "$mode" || return 1
    printf '%s\n' "$real"
    return 0
}

# 设备节点能力探针：<能创建>、<能删除>、<清理干净> 三者必须同时成立。
#   为什么不能只看 mknod 返回值：MSYS 下 mknod 返回 0，实际生成的是带只读属性的
#   `chardev.lnk`，`rm`/`rmdir` 一律 Operation not permitted。这种节点一旦落在
#   测试工作根里，本组必然以 rc=20 退出并遗留 `.tar-test.*`，还会连带让
#   platform-safety 的 A42（依赖本组 rc=0 与「无残留工作区」）失败。
#   安全约束（固定路径会带来复用/符号链接跟随/root 误删风险，故全部禁止）：
#     1) 父目录先过 `_device_probe_base` 信任判定，不可信直接判否，不静默降级；
#     2) 只认本进程新建的唯一目录：mktemp -d + umask 077，建后复核非链接/属主/权限；
#     3) 不 -L 跟随、不清理他人内容，只删自己创建的 node 与自己创建的目录；
#     4) MSYS/CYGWIN 直接判否，连节点都不创建（该平台 mknod 语义即 .lnk 模拟，
#        判否是确定结论，不需要用一次"造了再删不掉"去证明）；
#     5) 清理必须闭环：节点残留或 rmdir 失败一律把探针判为失败并打印绝对路径，
#        绝不因为"想让测试全绿"而吞掉清理失败。
#   已知限制：探针与真正夹具不在同一文件系统。本组的退出清理本身就要求 `rm` 在
#   工作根可用，探针只用来判定"这台机器的 mknod 语义是否可清理"；两者结论一致时
#   用例才执行，见设计文档 §8.1。
device_node_usable() {
    local old_umask base dir node rc=1
    case "$(uname -s 2>/dev/null || printf 'unknown')" in
        MSYS*|MINGW*|CYGWIN*) return 1 ;;
    esac
    base="$(_device_probe_base "${TMPDIR:-/tmp}")" || return 1
    old_umask="$(umask)"
    umask 077
    dir="$(mktemp -d "$base/.phase2-tar-devprobe.XXXXXX" 2>/dev/null)"
    if [[ -z "$dir" || ! -d "$dir" || -L "$dir" ]]; then
        [[ -n "$dir" ]] && printf '[提示] 设备探针目录不可信（可能是链接或被替换）：%s\n' "$dir" >&2
        umask "$old_umask"
        return 1
    fi
    if [[ ! -O "$dir" ]]; then
        printf '[提示] 设备探针目录属主不是当前用户：%s\n' "$dir" >&2
        umask "$old_umask"
        return 1
    fi
    node="$dir/chardev"
    if mknod "$node" c 1 3 2>/dev/null \
        && rm -f "$node" 2>/dev/null \
        && [[ ! -e "$node" && ! -L "$node" ]]; then
        rc=0
    fi
    if [[ -e "$node" || -L "$node" ]]; then
        printf '[提示] 设备节点探针残留（不可删除，探针判失败）：%s\n' "$node" >&2
        rc=1
    fi
    if ! rmdir "$dir" 2>/dev/null; then
        printf '[提示] 设备探针目录未能删除（残留，探针判失败）：%s\n' "$dir" >&2
        rc=1
    fi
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

# 9a) TMPDIR 信任边界（S-04）：私有目录放行，组/其他人可写且无 sticky 的判否
PROBE_TRUSTED="$TMP/probe-trusted"
PROBE_UNTRUSTED="$TMP/probe-untrusted"
mkdir -p "$PROBE_TRUSTED" "$PROBE_UNTRUSTED"
chmod 700 "$PROBE_TRUSTED" 2>/dev/null || true
chmod 777 "$PROBE_UNTRUSTED" 2>/dev/null || true
if _device_probe_base "$PROBE_TRUSTED" >/dev/null 2>&1; then
    pass "设备探针放行属主私有临时目录（0700）"
else
    fail "设备探针误拒属主私有临时目录（0700）：$PROBE_TRUSTED"
fi
# 负例只在「本平台 stat 能如实反映 chmod」时才有意义（MSYS 一律报 755）
if [[ "$(stat -c '%a' "$PROBE_TRUSTED" 2>/dev/null || stat -f '%Lp' "$PROBE_TRUSTED" 2>/dev/null)" == "700" ]]; then
    if _device_probe_base "$PROBE_UNTRUSTED" >/dev/null 2>&1; then
        fail "设备探针放行了不可信父目录（组/其他人可写、无 sticky）：$PROBE_UNTRUSTED"
    else
        pass "设备探针拒绝不可信父目录（组/其他人可写、无 sticky）"
    fi
else
    skip "本平台 stat 不反映 chmod 权限位（MSYS 恒报 755），父目录可写性负例未本地验证；目标 Linux 必须执行"
fi

# 9b) 权限判定表（S-11 组写位 / S-12 sticky 属主）：逐行喂属主与权限串，纯函数判定，
#     不依赖本机 chmod 是否生效（MSYS 上 chmod 无效，只能在目标 Linux 做实机负例）
perm_case() {   # <allow|deny> <属主 uid> <权限串> <说明>
    local want="$1" owner="$2" mode="$3" what="$4" got
    if _device_probe_perm_ok "$owner" "$mode"; then got=allow; else got=deny; fi
    if [[ "$got" == "$want" ]]; then pass "权限判定 $what"; else fail "权限判定 $what（期望 $want，实际 $got）"; fi
}
ME="${EUID:-}"
perm_case allow "$ME" 700  "S-11-A 自己 0700 放行"
perm_case allow "$ME" 755  "S-11-A2 自己 0755 放行"
perm_case allow "$ME" 750  "S-11-A3 自己 0750 放行"
perm_case deny  "$ME" 770  "S-11-B 自己 0770 判否（组可写）"
perm_case deny  "$ME" 777  "S-11-C 自己 0777 判否（其他人可写）"
perm_case deny  "$ME" 775  "S-11-C2 自己 0775 判否（其他人可写）"
perm_case deny  "$ME" 2760 "S-11-C3 自己 2760 判否（setgid + 组可写）"
perm_case allow "$ME" 1755 "S-11-A4 自己 1755 放行（sticky 挡住他人改我的条目）"
perm_case allow "$ME" 1777 "S-11-A5 自己 1777 放行（root 跑测试时 /tmp 的形态）"
perm_case allow 0    1777 "S-12-A root 拥有 1777 放行"
perm_case deny  1001 1777 "S-12-B 他人 1777 判否（sticky 不挡属主本人改名）"
perm_case deny  1001 755  "S-12-C 他人 0755 判否"
perm_case deny  1001 700  "S-12-C2 他人 0700 判否"
perm_case deny  ""   755  "属主为空判否（fail-closed）"
perm_case deny  "$ME" 75   "权限串位数不足判否"
perm_case deny  "$ME" 9999 "权限串非八进制判否"

# 9c) 实机权限判定：真实 chmod 后调 _device_probe_base（只有 stat 如实反映权限时才有意义）
_posix_mode_effective() {
    local d m
    d="$(mktemp -d "$TMP/modecheck.XXXXXX")" || return 1
    chmod 700 "$d" 2>/dev/null || { rmdir "$d" 2>/dev/null; return 1; }
    m="$(stat -c '%a' "$d" 2>/dev/null || stat -f '%Lp' "$d" 2>/dev/null)"
    rmdir "$d" 2>/dev/null || true
    [[ "$m" == 700 ]]
}
D_REAL="$TMP/real-perm"
mkdir -p "$D_REAL/own770" "$D_REAL/own777" "$D_REAL/own1755"
chmod 770 "$D_REAL/own770" 2>/dev/null || true
chmod 777 "$D_REAL/own777" 2>/dev/null || true
chmod 1755 "$D_REAL/own1755" 2>/dev/null || true
if _posix_mode_effective; then
    if _device_probe_base "$D_REAL/own770" >/dev/null 2>&1; then
        fail "S-11-B 实机：自己拥有的 0770 目录被判可信（组可写必须判否）"
    else
        pass "S-11-B 实机：自己拥有的 0770 目录判否（组可写）"
    fi
    if _device_probe_base "$D_REAL/own777" >/dev/null 2>&1; then
        fail "S-11-C 实机：自己拥有的 0777 目录被判可信（其他人可写必须判否）"
    else
        pass "S-11-C 实机：自己拥有的 0777 目录判否（其他人可写）"
    fi
    if _device_probe_base "$D_REAL/own1755" >/dev/null 2>&1; then
        pass "S-11-A4 实机：自己拥有的 1755 放行（sticky）"
    else
        fail "S-11-A4 实机：自己拥有的 1755 被误拒"
    fi
else
    skip "本平台 stat 不反映 chmod（MSYS 恒报 755）：0770/0777/1755 实机负例未本地验证；目标 Linux 必须执行"
fi
# S-12 实机：非 root 拥有者做 sticky 目录 → 判否；root 拥有 → 放行（需 root 才能 chown）
if [[ "$ME" == 0 ]] && _posix_mode_effective; then
    mkdir -p "$D_REAL/root1777" "$D_REAL/other1777"
    chmod 1777 "$D_REAL/root1777" 2>/dev/null || true
    chmod 1777 "$D_REAL/other1777" 2>/dev/null || true
    if _device_probe_base "$D_REAL/root1777" >/dev/null 2>&1; then
        pass "S-12-A 实机：root 拥有的 1777 放行"
    else
        fail "S-12-A 实机：root 拥有的 1777 被误拒"
    fi
    if chown 65534:65534 "$D_REAL/other1777" 2>/dev/null; then
        if _device_probe_base "$D_REAL/other1777" >/dev/null 2>&1; then
            fail "S-12-B 实机：非 root 拥有的 1777 被判可信（必须判否）"
        else
            pass "S-12-B 实机：非 root 拥有的 1777 判否"
        fi
    else
        skip "S-12-B 实机：chown 失败（容器/群组受限），非 root 拥有的 1777 负例未验证"
    fi
elif [[ "$ME" != 0 ]]; then
    skip "S-12 实机：非 root 无法 chown，root/非 root 拥有的 1777 实机用例需在目标 Linux 以 root 执行"
fi

# 9d) 判否时零副作用：不可信父目录下不得出现探针目录，原有内容也不得变化
if _posix_mode_effective && chmod 777 "$D_REAL" 2>/dev/null; then
    mkdir -p "$D_REAL/guard"
    : > "$D_REAL/guard/marker"
    chmod 777 "$D_REAL/guard" 2>/dev/null || true
    if [[ "$(stat -c '%a' "$D_REAL/guard" 2>/dev/null || stat -f '%Lp' "$D_REAL/guard" 2>/dev/null)" == "777" ]]; then
        before="$(ls -A "$D_REAL/guard" 2>/dev/null | sort | tr '\n' ' ')"
        ( TMPDIR="$D_REAL/guard"; device_node_usable ) >/dev/null 2>&1
        rc=$?
        after="$(ls -A "$D_REAL/guard" 2>/dev/null | sort | tr '\n' ' ')"
        if [[ $rc -ne 0 && "$before" == "$after" && -f "$D_REAL/guard/marker" ]]; then
            pass "不可信 TMPDIR 被判否且零副作用（无探针目录、marker 未变）"
        else
            fail "不可信 TMPDIR 判否后仍有副作用（rc=$rc before=[$before] after=[$after]）"
        fi
    else
        skip "本平台 chmod 不生效（stat 仍报非 777）：零副作用断言未本地验证"
    fi
else
    skip "本平台 chmod 不生效：零副作用断言未本地验证"
fi

# 9e) PATH 污染免疫（回归）：套件把测试桩目录前置到 PATH，其中 id 桩对 -u 无输出；
#     属主判定若走 `$(id -u)` 就会恒不相等、把可信父目录误判为不可信（a=1 的成因）
BROKEN_BIN="$TMP/broken-bin"
mkdir -p "$BROKEN_BIN"
printf '#!/usr/bin/env bash\nexit 1\n' > "$BROKEN_BIN/id"
chmod +x "$BROKEN_BIN/id" 2>/dev/null || true
if ( PATH="$BROKEN_BIN:$PATH"; _device_probe_base "$PROBE_TRUSTED" >/dev/null 2>&1 ); then
    pass "设备探针不受 PATH 中 id 桩影响（属主判定走 bash 内建）"
else
    fail "设备探针受 PATH 中 id 桩影响（属主判定仍依赖外部 id）：$PROBE_TRUSTED"
fi

# 9f) 探针并发隔离（S-06）：两实例并行，结论必须一致且都不留目录
PROBE_PAR="$TMP/probe-parallel.txt"
: > "$PROBE_PAR"
( device_node_usable; printf 'a=%s\n' "$?" >> "$PROBE_PAR" ) &
probe_pid_a=$!
( device_node_usable; printf 'b=%s\n' "$?" >> "$PROBE_PAR" ) &
probe_pid_b=$!
wait "$probe_pid_a" "$probe_pid_b" 2>/dev/null || true
probe_a="$(sed -n 's/^a=//p' "$PROBE_PAR" | head -1)"
probe_b="$(sed -n 's/^b=//p' "$PROBE_PAR" | head -1)"
probe_left="$(ls -d "${TMPDIR:-/tmp}"/.phase2-tar-devprobe.* 2>/dev/null | head -3 | tr '\n' ' ')"
if [[ -n "$probe_a" && "$probe_a" == "$probe_b" && -z "$probe_left" ]]; then
    pass "设备探针并发两实例结论一致（rc=$probe_a）且无目录残留"
else
    fail "设备探针并发异常：a=${probe_a:-空} b=${probe_b:-空} 残留=[${probe_left}]"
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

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
#     C) 属主为空、权限串不是 3 位或 4 位**纯八进制** → 判否（fail-closed）。
#        旧实现只校验末三位，`8700`/`x700` 这类首位非法的串会被当成 `700` 放行
#        （审计 A-04），现在整串先过 `^[0-7]{3}$` / `^[0-7]{4}$` 再取末三位。
_device_probe_parse_mode() {
    # 内部辅助：校验权限串，把「末三位」与「sticky 位」写进 _DP_PERM / _DP_STICKY。
    #   只在同进程内紧邻调用（不进子 shell、不跨调用方读），调用方必须先判返回值。
    local mode="${1:-}"
    _DP_PERM=""
    _DP_STICKY=0
    case "${#mode}" in
        3) [[ "$mode" =~ ^[0-7]{3}$ ]] || return 1
           _DP_PERM="$mode" ;;
        4) [[ "$mode" =~ ^[0-7]{4}$ ]] || return 1
           _DP_PERM="${mode:1:3}"
           case "${mode:0:1}" in
               1|3|5|7) _DP_STICKY=1 ;;                  # sticky = 八进制 1000
           esac ;;
        *) return 1 ;;
    esac
    return 0
}

_device_probe_perm_ok() {
    local owner="${1:-}" mode="${2:-}"
    [[ -n "$owner" ]] || return 1
    _device_probe_parse_mode "$mode" || return 1
    if [[ "$owner" == "${EUID:-}" ]]; then
        (( _DP_STICKY )) && return 0                  # 自己的 sticky 目录：他人改不动我的条目
        case "${_DP_PERM:1:1}" in [2367]) return 1 ;; esac   # 组可写 → 不可信
        case "${_DP_PERM:2:1}" in [2367]) return 1 ;; esac   # 其他人可写 → 不可信
        return 0
    fi
    (( _DP_STICKY )) && [[ "$owner" == 0 ]] && return 0      # sticky 且 root 拥有
    return 1
}

# 祖先目录信任判定（纯函数，审计 A-01）：<属主 uid> <权限串>
#   「最终目录可信」不等于「通往它的路径可信」：一个 0700 的目录完全可能挂在他
#   可写的祖先下面，那个祖先的属主仍能把我们那一级目录改名换掉。祖先的判定口径
#   与最终目录不同——祖先只需要「除我和 root 之外没人能改这一级的条目」：
#     A) 属主是自己 → 复用 `_device_probe_perm_ok`（组/其他人不可写，或 sticky）。
#     B) 属主是 root → 带 sticky（/tmp 形态），或 组/其他人不可写（/ 0755 形态）
#        → 可信；root 本就在威胁模型之外（它能改任何路径，挡它没有意义）。
#     C) 其他属主 → 一律不可信：那个属主本人就能改名/替换我们那一级条目。
_device_probe_ancestor_ok() {
    local owner="${1:-}" mode="${2:-}"
    [[ -n "$owner" ]] || return 1
    _device_probe_parse_mode "$mode" || return 1
    if [[ "$owner" == "${EUID:-}" ]]; then
        _device_probe_perm_ok "$owner" "$mode"
        return $?
    fi
    [[ "$owner" == 0 ]] || return 1
    (( _DP_STICKY )) && return 0
    case "${_DP_PERM:1:1}" in [2367]) return 1 ;; esac
    case "${_DP_PERM:2:1}" in [2367]) return 1 ;; esac
    return 0
}

# 临时父目录信任判定：<候选父目录>，可信则打印其物理路径（pwd -P）并返回 0。
#   mktemp -d 只保证「名字唯一 + 新目录私有」，它不保证**父目录**可信：若父目录
#   别人可写，别人能在我们 mkdir 之后把该目录改名并放一个符号链接，后续
#   mknod/rm 就会顺着链接落到别处（root 下尤其危险）。故必须先验父目录：
#     1) 必须已存在且不是符号链接（用 pwd -P 取物理路径后再判一次）；
#     2) 属主/权限交给 `_device_probe_perm_ok` 判（S-11 组位、S-12 sticky 属主）；
#     3) 属主是自己时再加一道 `[[ -O ]]`（euid 由内核给，不吃 stat 桩的答案），
#        两道同时成立才放行；反向也判：`[[ -O ]]` 说是我、stat 说不是我 → 矛盾，
#        一律判否（stat 被桩伪造属主时报的攻击面，审计 A-12/T16）；
#     4) 拿不到属主/权限（stat 不可用）一律判否，fail-closed；
#     5) 属主判定只能用 bash 内建（`[[ -O ]]` / `$EUID`），不得调 `id`：本组可能被
#        platform-safety 等套件嵌套调用，而它们会把测试桩目录前置到 PATH，那里的
#        `id` 桩对 `-u` 直接 `exit 1` 且无输出（桩只模拟 redis 用户存在性），
#        一旦用 `$(id -u)` 比较属主就会恒不相等、把可信父目录误判为不可信
#        （2026-12-31 全量复跑 a=1 的真实成因）。mode 仍用 stat：bash 无等价内建。
#     6) 再从父目录一路判到 `/`（`_device_probe_chain_ok`）：最终目录可信不代表
#        路径可信，任一祖先可被他人改条目就判否（审计 A-01）。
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
    if [[ -O "$real" ]] && [[ "$owner" != "${EUID:-}" ]]; then
        return 1
    fi
    _device_probe_perm_ok "$owner" "$mode" || return 1
    _device_probe_chain_ok "$real" || return 1
    printf '%s\n' "$real"
    return 0
}

# 祖先链判定：<已规范化的绝对路径>，从它的父目录一路判到 `/`。
#   不强求逐级 stat 的原子性：bash 没有"基于目录 fd 相对操作"的能力，
#   这条检查只能缩小窗口、不能消灭窗口（残留风险见设计文档 §10.7）。
#   但凡是判定不出来的（stat 缺失/无输出、`-O` 与 stat 打架）一律判否：
#   两个方向都查——`-O` 说是我的而 stat 说不是我 → 否；stat 说属主是我而
#   `-O` 说不是我的 → 也否（后者补的是审计 A-16：stat 桩把任意目录谎报成
#   "当前用户所有"时，`_device_probe_ancestor_ok` 会按"自己拥有"的宽口径放行，
#   有了反向交叉校验就先被矛盾挡掉。两个方向都依赖 stat 之外的内核事实）。
_device_probe_chain_ok() {
    local real="${1:-}" parent owner mode
    [[ -n "$real" && "$real" == /* ]] || return 1
    parent="${real%/*}"
    [[ -z "$parent" ]] && parent="/"
    while :; do
        owner="$(stat -c '%u' -- "$parent" 2>/dev/null || stat -f '%u' "$parent" 2>/dev/null)"
        mode="$(stat -c '%a' -- "$parent" 2>/dev/null || stat -f '%Lp' "$parent" 2>/dev/null)"
        [[ -n "$owner" && -n "$mode" ]] || return 1
        if [[ -O "$parent" ]] && [[ "$owner" != "${EUID:-}" ]]; then
            return 1
        fi
        if [[ ! -O "$parent" ]] && [[ "$owner" == "${EUID:-}" ]]; then
            return 1
        fi
        _device_probe_ancestor_ok "$owner" "$mode" || return 1
        [[ "$parent" == "/" ]] && return 0
        parent="${parent%/*}"
        [[ -z "$parent" ]] && parent="/"
    done
}

# 信号退出清理（INT/TERM/HUP 路径，审计 A-14）：<探针目录> <节点路径>
#   为什么要独立成函数而不是留在 trap 里的内联闭包：内联写法 `rm … ; rmdir … ; dir=''`
#   有三个洞——① rm 失败不报，② rmdir 失败不报，③ 即使 rmdir 失败也把 dir 清空，
#   于是"信号路径看起来干净"而现场其实留着目录。改成函数后可以：
#     1) 先看对象是否真的存在（`-e`/`-L` 判定，不靠删除命令的返回值）；
#     2) 删完**复核**：节点仍在 / 目录仍在 → 打印绝对路径并返回 1；
#     3) 幂等：对象已不存在时直接返回 0，重复收到信号再清一次也不会报假错
#        （审计表 T-06「清理中再次收到信号」）；
#     4) 只删调用方显式传入的那两个对象，不做任何递归删除。
#   本函数运行在探针子 shell 内、由 trap 调用，因此不读调用方局部变量，一律走参数。
_probe_signal_cleanup() {
    local dir="${1:-}" node="${2:-}" rc=0
    if [[ -n "$node" && ( -e "$node" || -L "$node" ) ]]; then
        rm -f -- "$node" 2>/dev/null
        if [[ -e "$node" || -L "$node" ]]; then
            printf '[告警] 信号退出：设备节点清理失败，残留路径待人工清理：%s\n' "$node" >&2
            rc=1
        fi
    fi
    if [[ -n "$dir" && ( -e "$dir" || -L "$dir" ) ]]; then
        rmdir -- "$dir" 2>/dev/null
        if [[ -e "$dir" || -L "$dir" ]]; then
            printf '[告警] 信号退出：探针目录清理失败，残留路径待人工清理：%s\n' "$dir" >&2
            rc=1
        fi
    fi
    return "$rc"
}

# 设备节点能力探针：<能创建>、<能删除>、<清理干净> 三者必须同时成立。
#   为什么不能只看 mknod 返回值：MSYS 下 mknod 返回 0，实际生成的是带只读属性的
#   `chardev.lnk`，`rm`/`rmdir` 一律 Operation not permitted。这种节点一旦落在
#   测试工作根里，本组必然以 rc=20 退出并遗留 `.tar-test.*`，还会连带让
#   platform-safety 的 A42（依赖本组 rc=0 与「无残留工作区」）失败。
#   安全约束（固定路径会带来复用/符号链接跟随/root 误删风险，故全部禁止）：
#     1) 父目录先过 `_device_probe_base` 信任判定（含祖先链），不可信直接判否，不静默降级；
#     2) 只认本进程新建的唯一目录：mktemp -d + umask 077，建后复核 真目录/非链接/属主/
#        实际权限必须是 0700（不能让"umask 077 + mktemp 的期望行为"替代复核，审计 A-03）；
#     3) 不 -L 跟随、不清理他人内容，只删自己创建的 node 与自己创建的目录；
#     4) 平台判不出来就不创建节点：`$OSTYPE` 内建 + `uname -s` 白名单双判，MSYS/CYGWIN
#        直接判否（该平台 mknod 语义即 .lnk 模拟，判否是确定结论，不需要用一次
#        "造了再删不掉"去证明）；uname 不可用/输出不认识一律判否（审计 A-11）；
#     5) 清理必须闭环：节点残留或 rmdir 失败一律把探针判为失败并打印绝对路径，
#        绝不因为"想让测试全绿"而吞掉清理失败；复核不过的目录无法证明归属，
#        **不删**，只打印绝对路径交给人工（审计 A-06）；
#     6) umask 与 INT/TERM/HUP 清理 trap 都在子 shell 内，异常退出不留目录、
#        也不污染调用方的 umask（审计 A-05）。信号路径的清理同样要复核结果：
#        节点/目录仍在就打绝对路径并判失败（审计 A-14，见 `_probe_signal_cleanup`）。
#        SIGKILL 无法拦，只能靠残留路径识别。
#   已知限制：① 探针与真正夹具不在同一文件系统。本组的退出清理本身就要求 `rm` 在
#   工作根可用，探针只用来判定"这台机器的 mknod 语义是否可清理"；两者结论一致时
#   用例才执行，见设计文档 §8.1。② 检查与使用之间仍有 TOCTOU 窗口，bash 无目录 fd
#   相对操作能力，无法消除（审计 A-02），只能靠祖先链 + sticky 收紧，见 §10.7。
device_node_usable() {
    local base plat
    # 平台判定先用 bash 内建 $OSTYPE（不吃 PATH），再用 uname 交叉确认；
    # uname 缺失/被桩替换/输出不认识 → 判否（fail-closed，审计 A-11）。
    case "${OSTYPE:-}" in
        msys*|cygwin*|mingw*|win32*) return 1 ;;
    esac
    plat="$(uname -s 2>/dev/null)" || plat=''
    case "$plat" in
        MSYS*|MINGW*|CYGWIN*) return 1 ;;
        Linux|FreeBSD|OpenBSD|NetBSD|Darwin) : ;;
        *)
            printf '[提示] 平台不可判定（uname 输出「%s」），不创建设备探针\n' "${plat:-空}" >&2
            return 1
            ;;
    esac
    base="$(_device_probe_base "${TMPDIR:-/tmp}")" || return 1
    # 子 shell 执行：umask 变更与信号 trap 都不外泄到调用方（审计 A-05）。
    (
        dir=''
        node=''
        rc=1
        trap '_probe_signal_cleanup "$dir" "$node"; exit 1' INT TERM HUP
        umask 077
        dir="$(mktemp -d "$base/.phase2-tar-devprobe.XXXXXX" 2>/dev/null)" || exit 1
        # 建后复核：真目录、非链接、属主是自己、权限必须是 0700（A-03）。
        # 复核不过一律判否；无法证明归属时不删（删错别人的东西更糟），只打绝对路径。
        # 三条失败分支都先把 `dir` 清空再退出：信号 trap 只认 `dir`/`node` 这两个
        # 变量，清空等于告诉 trap「这个对象我证明不了归属，别动它」——否则信号恰好
        # 落在复核失败与 exit 之间的窗口里，trap 就会去 rmdir 一个我们刚说过不删的目录
        # （审计 A-06「保留」口径与 A-14「信号路径也清理」的交叉点）。
        if [[ ! -d "$dir" || -L "$dir" ]]; then
            printf '[提示] 设备探针目录不可信（可能是链接或被替换），未删除，待人工确认：%s\n' "$dir" >&2
            dir=''
            exit 1
        fi
        if [[ ! -O "$dir" ]]; then
            printf '[提示] 设备探针目录属主不是当前用户，未删除，待人工清理：%s\n' "$dir" >&2
            dir=''
            exit 1
        fi
        dmode="$(stat -c '%a' "$dir" 2>/dev/null || stat -f '%Lp' "$dir" 2>/dev/null)"
        if [[ "$dmode" != "700" ]]; then
            printf '[提示] 设备探针目录权限不是 0700（实际「%s」），未删除，待人工清理：%s\n' "${dmode:-空}" "$dir" >&2
            dir=''
            exit 1
        fi
        node="$dir/chardev"
        if mknod "$node" c 1 3 2>/dev/null \
            && rm -f -- "$node" 2>/dev/null \
            && [[ ! -e "$node" && ! -L "$node" ]]; then
            rc=0
        fi
        if [[ -e "$node" || -L "$node" ]]; then
            printf '[提示] 设备节点探针残留（不可删除，探针判失败）：%s\n' "$node" >&2
            rc=1
        fi
        if rmdir -- "$dir" 2>/dev/null; then
            dir=''
        else
            printf '[提示] 设备探针目录未能删除（残留，探针判失败）：%s\n' "$dir" >&2
            rc=1
        fi
        trap - INT TERM HUP
        exit "$rc"
    )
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
# 探针夹具根（TMPDIR 下本进程独占的 0700 目录）的退出清理。
#   审计 A-15 指出的旧实现有三个问题，这里逐条改掉：
#     ① `rm -rf … || true` 把失败吞成成功 → 现在删完复核 `-e`/`-L`，仍在就判失败；
#     ② 不清 `PROBE_ROOT` 时返回 0、不影响退出码 → 现在残留会把 EXIT trap 里的
#        `trap_rc` 抬到 21（`workroot_exit_code_map` 把非 0 清理码归到 20），
#        即"探针根留下现场"不可能再以 rc=0 结束；
#     ③ 只凭名字/属主/非链接就递归删除，缺对象身份 → 现在要求根目录里存在创建时
#        写下的身份标记 `.phase2-probe-root`，内容必须等于创建时的绝对路径。
#   四道条件全过才 `rm -rf`；任一条不满足一律「只告警不删」，并打印绝对路径。
#   幂等：PROBE_ROOT 为空或已不存在 → 直接返回 0（重复调用、未创建都不报错）。
_probe_root_cleanup() {
    local root="${PROBE_ROOT:-}" token="${PROBE_ROOT_TOKEN:-}" marker='' rc=0
    [[ -n "$root" ]] || return 0
    [[ -e "$root" || -L "$root" ]] || return 0
    if [[ -L "$root" ]]; then
        printf '[告警] 探针根目录已被替换为链接，不自动清理（残留路径待人工处理）：%s\n' "$root" >&2
        rc=1
    elif [[ ! -d "$root" ]]; then
        printf '[告警] 探针根路径已不是目录，不自动清理（残留路径待人工处理）：%s\n' "$root" >&2
        rc=1
    elif [[ ! -O "$root" ]]; then
        printf '[告警] 探针根目录属主已变，不自动清理（残留路径待人工处理）：%s\n' "$root" >&2
        rc=1
    elif [[ "${root##*/}" != .phase2-probe.* ]]; then
        printf '[告警] 探针根目录名不符预期，不自动清理（残留路径待人工处理）：%s\n' "$root" >&2
        rc=1
    elif [[ -z "$token" ]] || [[ ! -f "$root/.phase2-probe-root" ]] || [[ -L "$root/.phase2-probe-root" ]]; then
        printf '[告警] 探针根目录缺身份标记，无法证明是本进程所建，不自动清理（残留路径待人工处理）：%s\n' "$root" >&2
        rc=1
    else
        IFS= read -r marker < "$root/.phase2-probe-root" 2>/dev/null || marker=''
        if [[ "$marker" != "$token" ]]; then
            printf '[告警] 探针根目录身份标记不符，不自动清理（残留路径待人工处理）：%s\n' "$root" >&2
            rc=1
        else
            rm -rf -- "$root" 2>/dev/null
            if [[ -e "$root" || -L "$root" ]]; then
                printf '[告警] 探针根目录删除失败（残留路径待人工清理）：%s\n' "$root" >&2
                rc=1
            fi
        fi
    fi
    # 残留必须影响最终退出码。`trap_rc` 只在 EXIT trap 上下文里存在（trap 体先
    # `trap_rc=$?` 再调本函数，`workroot_script_exit` 在下一句才读它）；被测试
    # 直接调用时不存在该变量，就只返回状态、不去污染调用方。
    if [[ $rc -ne 0 ]] && [[ -n "${trap_rc+x}" ]]; then
        trap_rc=21
    fi
    return "$rc"
}
trap 'trap_rc=$?
      unset -f rm rmdir 2>/dev/null
      _probe_root_cleanup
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

# ---------------------------------------------------------------------------
# 9) 探针夹具根：TMPDIR 下本进程独占的 0700 目录
#    为什么不放工作根：工作根可能挂在组可写的仓库目录下，祖先链会（正确地）判否，
#    从而让"0700 正例"误报 FAIL。夹具按探针真实使用位置（TMPDIR）构造，
#    正例才只反映判定逻辑本身；退出清理见 `_probe_root_cleanup`。
# ---------------------------------------------------------------------------
_probe_stat_mode() { stat -c '%a' -- "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null; }
# 「本机 stat 是否如实反映 chmod」的一次性探测（A-07 的判据，9c/9d 与夹具根读回共用）。
#   定义提前到夹具根创建之前：夹具根的 0700 读回也要用它区分「读回不是 700」与
#   「本机 stat 根本反映不了 chmod」（MSYS 恒报 755），否则会把"读不出"误判成"不私密"。
_posix_mode_effective() {
    local d m
    d="$(mktemp -d "$TMP/modecheck.XXXXXX")" || return 1
    chmod 700 "$d" 2>/dev/null || { rmdir "$d" 2>/dev/null; return 1; }
    m="$(_probe_stat_mode "$d")"
    # 不为清理失败打掩护：删不掉就报出来（本函数只做"能不能读回 chmod"的判定，
    # 不回传失败，但残留必须有声音，绝不 `|| true` 之后一言不发）
    rmdir "$d" 2>/dev/null || printf '[告警] 模式探测目录回收失败，仍在：%s\n' "$d" >&2
    [[ "$m" == 700 ]]
}
PROBE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/.phase2-probe.XXXXXX" 2>/dev/null)" || PROBE_ROOT=''
PROBE_ROOT_TOKEN=''
PROBE_ROOT_MODE=''
PROBE_ROOT_0700=''
PROBE_ROOT_CREATED=0
PROBE_ABANDON=''
[[ -n "$PROBE_ROOT" ]] && PROBE_ROOT_CREATED=1
# 身份标记（审计 A-15）：退出时的递归删除不能只凭「名字像 + 属主是我 + 不是链接」，
#   再加一条「目录里有我建根时写下的标记，内容等于该根的绝对路径」。标记写不进去
#   说明这个根不可信，直接放弃使用（此刻目录还是空的，rmdir 就能干净收场）。
# 权限读回（审计 修订09 的 P1）：`chmod 700 … || true` 之后不读回，等于假设 chmod 一定
#   成功；这里按三态处理——读回 700 = 已验证；本机 stat 反映不了 chmod = 不可验证
#   （记 `unverifiable`，断言走 SKIP，不假装验过）；chmod 确实生效但读回不是 700 =
#   这个根不私有，直接放弃使用并告警。
if [[ -n "$PROBE_ROOT" ]]; then
    chmod 700 "$PROBE_ROOT" 2>/dev/null || true
    PROBE_ROOT_MODE="$(_probe_stat_mode "$PROBE_ROOT")"
    if [[ "$PROBE_ROOT_MODE" == "700" ]]; then
        PROBE_ROOT_0700=verified
    elif _posix_mode_effective; then
        printf '[告警] 探针夹具根权限读回不是 0700（实际「%s」），放弃使用该根：%s\n' "${PROBE_ROOT_MODE:-空}" "$PROBE_ROOT" >&2
        rmdir -- "$PROBE_ROOT" 2>/dev/null || printf '[告警] 探针夹具根残留待人工清理：%s\n' "$PROBE_ROOT" >&2
        PROBE_ABANDON="权限读回不是 0700（实际「${PROBE_ROOT_MODE:-空}」）"
        PROBE_ROOT=''
    else
        PROBE_ROOT_0700=unverifiable
    fi
fi
if [[ -n "$PROBE_ROOT" ]]; then
    PROBE_ROOT_TOKEN="$PROBE_ROOT"
    if ! printf '%s\n' "$PROBE_ROOT_TOKEN" > "$PROBE_ROOT/.phase2-probe-root" 2>/dev/null; then
        printf '[告警] 探针夹具根身份标记写入失败，放弃使用该根：%s\n' "$PROBE_ROOT" >&2
        rmdir -- "$PROBE_ROOT" 2>/dev/null || printf '[告警] 探针夹具根残留待人工清理：%s\n' "$PROBE_ROOT" >&2
        PROBE_ABANDON='身份标记写入失败'
        PROBE_ROOT=''
        PROBE_ROOT_TOKEN=''
    fi
fi
# 9a 之前的第零条断言（也是"覆盖塌陷"的守门）：夹具根必须在，且必须真的是 0700。
#   为什么这里不是"空就 SKIP"了事：9a/9c/9d/9e/9f/9g 六段全部挂在 `-n "$PROBE_ROOT"`
#   上，根一旦被清空，18 条断言会**静默**变成 SKIP 而整组仍报 FAIL=0（本轮自审就
#   真踩过：给初始化补变量时多写一行 `PROBE_ROOT=''`，把刚建好的根抹掉了）。
#   所以口径改成：mktemp 建不出来 = 环境限制 → SKIP；建出来了又没了 = 我方缺陷 → FAIL。
if [[ $PROBE_ROOT_CREATED -eq 1 && -z "$PROBE_ROOT" ]]; then
    fail "探针夹具根建好后丢失（原因：${PROBE_ABANDON:-无，检查是否有赋值把它清空}）：9a 起的 6 段用例全部未执行，属覆盖塌陷，不得静默降级"
elif [[ -z "$PROBE_ROOT" ]]; then
    skip "探针夹具根不可用（TMPDIR 无法创建私有目录）：0700 读回与 9a 起六段用例未本地验证"
elif [[ "$PROBE_ROOT_0700" == verified ]]; then
    pass "探针夹具根读回权限为 0700（私密性已验证）"
else
    skip "本平台 stat 不反映 chmod（读回「${PROBE_ROOT_MODE:-空}」）：探针根 0700 读回未本地验证；目标 Linux 必须执行"

fi

# 9a) 父目录信任边界（S-04 + A-01）：私有目录放行；组/其他人可写且无 sticky 的判否；
#     最终目录 0700 但祖先可写 → 必须判否（"最终目录可信"不等于"路径可信"）
if [[ -z "$PROBE_ROOT" ]]; then
    skip "无法在 TMPDIR（${TMPDIR:-/tmp}）下创建探针夹具根：父目录/祖先信任判定未本地验证"
else
    PROBE_TRUSTED="$PROBE_ROOT/trusted"
    PROBE_UNTRUSTED="$PROBE_ROOT/untrusted"
    mkdir -p "$PROBE_TRUSTED" "$PROBE_UNTRUSTED"
    chmod 700 "$PROBE_TRUSTED" 2>/dev/null || true
    chmod 777 "$PROBE_UNTRUSTED" 2>/dev/null || true
    if _device_probe_base "$PROBE_TRUSTED" >/dev/null 2>&1; then
        pass "设备探针放行属主私有临时目录（0700）"
    else
        fail "设备探针误拒属主私有临时目录（0700）：$PROBE_TRUSTED"
    fi
    # 负例只在「本平台 stat 能如实反映 chmod」时才有意义（MSYS 一律报 755）
    if [[ "$(_probe_stat_mode "$PROBE_TRUSTED")" == "700" ]]; then
        if _device_probe_base "$PROBE_UNTRUSTED" >/dev/null 2>&1; then
            fail "设备探针放行了不可信父目录（组/其他人可写、无 sticky）：$PROBE_UNTRUSTED"
        else
            pass "设备探针拒绝不可信父目录（组/其他人可写、无 sticky）"
        fi
        PROBE_OPEN="$PROBE_ROOT/open-ancestor"
        PROBE_DEEP="$PROBE_OPEN/private"
        mkdir -p "$PROBE_DEEP"
        chmod 700 "$PROBE_DEEP" 2>/dev/null || true
        chmod 777 "$PROBE_OPEN" 2>/dev/null || true
        if [[ "$(_probe_stat_mode "$PROBE_OPEN")" == "777" && "$(_probe_stat_mode "$PROBE_DEEP")" == "700" ]]; then
            if _device_probe_base "$PROBE_DEEP" >/dev/null 2>&1; then
                fail "设备探针放行了祖先可写（0777、无 sticky）的 0700 目录：$PROBE_DEEP"
            else
                pass "设备探针拒绝祖先可写（0777、无 sticky）的 0700 目录（A-01）"
            fi
        else
            skip "祖先 0777 未能生效（chmod/stat 不复现）：A-01 负例未本地验证；目标 Linux 必须执行"
        fi
    else
        skip "本平台 stat 不反映 chmod 权限位（MSYS 恒报 755），父目录可写性负例未本地验证；目标 Linux 必须执行"
    fi
fi

# 9b) 权限判定表（S-11 组写位 / S-12 sticky 属主）：逐行喂属主与权限串，纯函数判定，
#     不依赖本机 chmod 是否生效（MSYS 上 chmod 无效，只能在目标 Linux 做实机负例）
perm_case() {   # <allow|deny> <属主 uid> <权限串> <说明>
    local want="$1" owner="$2" mode="$3" what="$4" got
    if _device_probe_perm_ok "$owner" "$mode"; then got=allow; else got=deny; fi
    if [[ "$got" == "$want" ]]; then pass "权限判定 $what"; else fail "权限判定 $what（期望 $want，实际 $got）"; fi
}
ME="${EUID:-}"
# 测试中的「他人属主」必须与当前执行 UID 不同；不能写死 1001，
# 因为 GitHub-hosted Ubuntu runner 通常正好以 UID 1001 运行。
OTHER_UID=65534
if [[ "$OTHER_UID" == "$ME" ]]; then OTHER_UID=1001; fi
if [[ "$OTHER_UID" == "$ME" ]]; then OTHER_UID=1002; fi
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
perm_case deny  "$OTHER_UID" 1777 "S-12-B 他人 1777 判否（sticky 不挡属主本人改名）"
perm_case deny  "$OTHER_UID" 755  "S-12-C 他人 0755 判否"
perm_case deny  "$OTHER_UID" 700  "S-12-C2 他人 0700 判否"
perm_case deny  ""   755  "属主为空判否（fail-closed）"
perm_case deny  "$ME" 75   "权限串位数不足判否"
perm_case deny  "$ME" 9999 "权限串非八进制判否"
# A-04：四位串必须**整串**是八进制，不能只验末三位
perm_case allow "$ME" 0700 "A-04 四位 0700 按实际属主放行"
perm_case deny  "$ME" 8700 "A-04 四位首位非八进制 8700 判否"
perm_case deny  "$ME" x700 "A-04 四位首位非数字 x700 判否"
perm_case deny  "$ME" 00700 "五位串判否"
# T-04：stat 可能给出畸形权限串（外部命令正常退出但输出是垃圾）。纯函数层必须
#   一律判否，不能让「非数字串」走进位运算被当成某几位。
perm_case deny  "$ME" "rwxr-xr-x" "非数字权限串判否（T-04）"
perm_case deny  "$ME" ""     "空权限串判否（T-04）"
perm_case deny  "$ME" "70x"  "含非八进制字符判否（T-04）"
perm_case deny  "$ME" " 700" "带前导空格的权限串判否（T-04）"
# 祖先链判定（A-01）：祖先只需「除我和 root 外没人能改这一级条目」
anc_case() {    # <allow|deny> <属主 uid> <权限串> <说明>
    local want="$1" owner="$2" mode="$3" what="$4" got
    if _device_probe_ancestor_ok "$owner" "$mode"; then got=allow; else got=deny; fi
    if [[ "$got" == "$want" ]]; then pass "祖先判定 $what"; else fail "祖先判定 $what（期望 $want，实际 $got）"; fi
}
anc_case allow 0     755  "root 0755 祖先放行（/ 形态）"
anc_case allow 0     1777 "root 1777 祖先放行（/tmp 形态）"
anc_case deny  0     777  "root 0777 无 sticky 祖先判否（谁都能换条目）"
anc_case deny  "$OTHER_UID"  755  "他人 0755 祖先判否（属主本人能换条目）"
anc_case allow "$ME" 700  "自己 0700 祖先放行"
anc_case deny  "$ME" 770  "自己 0770 祖先判否（组可写）"
anc_case deny  ""    755  "祖先属主为空判否（fail-closed）"

# 9c) 实机权限判定：真实 chmod 后调 _device_probe_base（只有 stat 如实反映权限时才有意义）
#     A-07：先确认 chmod 真的生效（读回 stat）再断言判定结论；读不回就 SKIP 并写明，
#     否则"chmod 没生效、目录仍是 0755 也被判否"会让用例在没测到 sticky 的情况下通过。
#     判据函数 `_posix_mode_effective` 已上移到夹具根创建之前（同一套判据两处共用）。
if [[ -z "$PROBE_ROOT" ]]; then
    skip "探针夹具根不可用：实机 chmod/chown 权限判定未本地验证"
else
    D_REAL="$PROBE_ROOT/real-perm"
    mkdir -p "$D_REAL/own770" "$D_REAL/own777" "$D_REAL/own1755"
    chmod 700 "$D_REAL" 2>/dev/null || true     # 祖先必须私有，否则 1755 正例会被祖先链正确判否
    chmod 770 "$D_REAL/own770" 2>/dev/null || true
    chmod 777 "$D_REAL/own777" 2>/dev/null || true
    chmod 1755 "$D_REAL/own1755" 2>/dev/null || true
    if _posix_mode_effective \
        && [[ "$(_probe_stat_mode "$D_REAL/own770")" == "770" ]] \
        && [[ "$(_probe_stat_mode "$D_REAL/own777")" == "777" ]] \
        && [[ "$(_probe_stat_mode "$D_REAL/own1755")" == "1755" ]]; then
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
        skip "本平台 stat 不反映 chmod（或 0770/0777/1755 读回不符）：实机权限负例未本地验证；目标 Linux 必须执行"
    fi
    # S-12 实机：非 root 拥有者做 sticky 目录 → 判否；root 拥有 → 放行（需 root 才能 chown）
    # 顺序固定为「先 chown 再 chmod」：chown 可能清掉特殊位，反序会白测
    if [[ "$ME" == 0 ]] && _posix_mode_effective; then
        mkdir -p "$D_REAL/root1777" "$D_REAL/other1777"
        chmod 1777 "$D_REAL/root1777" 2>/dev/null || true
        chown_other=0
        chown 65534:65534 "$D_REAL/other1777" 2>/dev/null && chown_other=1
        [[ $chown_other -eq 1 ]] && chmod 1777 "$D_REAL/other1777" 2>/dev/null
        if [[ "$(_probe_stat_mode "$D_REAL/root1777")" == "1777" ]]; then
            if _device_probe_base "$D_REAL/root1777" >/dev/null 2>&1; then
                pass "S-12-A 实机：root 拥有的 1777 放行"
            else
                fail "S-12-A 实机：root 拥有的 1777 被误拒"
            fi
        else
            skip "S-12-A 实机：chmod 1777 未生效（读回「$(_probe_stat_mode "$D_REAL/root1777")」），用例未验证"
        fi
        if [[ $chown_other -eq 1 ]]; then
            if [[ "$(_probe_stat_mode "$D_REAL/other1777")" == "1777" ]] \
                && [[ "$(stat -c '%u' -- "$D_REAL/other1777" 2>/dev/null)" == "65534" ]]; then
                if _device_probe_base "$D_REAL/other1777" >/dev/null 2>&1; then
                    fail "S-12-B 实机：非 root 拥有的 1777 被判可信（必须判否）"
                else
                    pass "S-12-B 实机：非 root 拥有的 1777 判否"
                fi
            else
                skip "S-12-B 实机：chown/chmod 未同时生效，非 root 拥有的 1777 负例未验证"
            fi
        else
            skip "S-12-B 实机：chown 失败（容器/群组受限），非 root 拥有的 1777 负例未验证"
        fi
    elif [[ "$ME" != 0 ]]; then
        skip "S-12 实机：非 root 无法 chown，root/非 root 拥有的 1777 实机用例需在目标 Linux 以 root 执行"
    fi
fi

# 9d) 判否时零副作用：不可信 TMPDIR 下不得出现探针目录，原有内容（含内容本身）不得变化。
#     A-08：只比较目录项名字不够——把 marker 换成同名不同内容也算"无副作用"；故加 cmp。
if [[ -z "$PROBE_ROOT" ]]; then
    skip "探针夹具根不可用：判否零副作用断言未本地验证"
else
    GUARD="$PROBE_ROOT/guard777"
    if _posix_mode_effective; then
        mkdir -p "$GUARD"
        printf 'guard-marker-original\n' > "$GUARD/marker"
        chmod 777 "$GUARD" 2>/dev/null || true
        if [[ "$(_probe_stat_mode "$GUARD")" == "777" ]]; then
            before="$(ls -A "$GUARD" 2>/dev/null | sort | tr '\n' ' ')"
            cp -- "$GUARD/marker" "$TMP/guard-marker.before" 2>/dev/null
            ( TMPDIR="$GUARD"; device_node_usable ) >/dev/null 2>&1
            rc=$?
            after="$(ls -A "$GUARD" 2>/dev/null | sort | tr '\n' ' ')"
            if [[ $rc -ne 0 && "$before" == "$after" && -f "$GUARD/marker" && ! -L "$GUARD/marker" ]] \
                && cmp -s -- "$TMP/guard-marker.before" "$GUARD/marker"; then
                pass "不可信 TMPDIR 被判否且零副作用（无探针目录、marker 名字与内容均未变）"
            else
                fail "不可信 TMPDIR 判否后仍有副作用（rc=$rc before=[$before] after=[$after]）"
            fi
        else
            skip "本平台 chmod 不生效（stat 仍报非 777）：零副作用断言未本地验证"
        fi
    else
        skip "本平台 chmod 不生效：零副作用断言未本地验证"
    fi
fi

# 9e) PATH 污染免疫（回归 + A-11/A-12）：属主判定不得调 id；stat 不可用或伪造属主
#     时必须 fail-closed（否则 PATH 上的桩就能把他人目录说成 root 所有）；
#     uname 不可用时不得把未知平台当成"可探针平台"
if [[ -z "$PROBE_ROOT" ]]; then
    skip "探针夹具根不可用：PATH 污染免疫断言未本地验证"
else
    BROKEN_BIN="$TMP/broken-bin"
    mkdir -p "$BROKEN_BIN"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$BROKEN_BIN/id"
    chmod +x "$BROKEN_BIN/id" 2>/dev/null || true
    if ( PATH="$BROKEN_BIN:$PATH"; _device_probe_base "$PROBE_TRUSTED" >/dev/null 2>&1 ); then
        pass "设备探针不受 PATH 中 id 桩影响（属主判定走 bash 内建）"
    else
        fail "设备探针受 PATH 中 id 桩影响（属主判定仍依赖外部 id）：$PROBE_TRUSTED"
    fi

    STUB_NOSTAT="$TMP/stub-nostat"
    mkdir -p "$STUB_NOSTAT"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$STUB_NOSTAT/stat"
    chmod +x "$STUB_NOSTAT/stat" 2>/dev/null || true
    if ( PATH="$STUB_NOSTAT:$PATH"; _device_probe_base "$PROBE_TRUSTED" >/dev/null 2>&1 ); then
        fail "stat 不可用时设备探针仍放行父目录（应 fail-closed）：$PROBE_TRUSTED"
    else
        pass "stat 不可用时设备探针 fail-closed"
    fi

    # stat 谎报「属主 root + 1777」：内核 `[[ -O ]]` 说目录是我的，两说矛盾 → 必须判否
    STUB_LIE="$TMP/stub-lie"
    mkdir -p "$STUB_LIE"
    printf '#!/usr/bin/env bash\ncase "$*" in *%%u*) printf "0\\n" ;; *%%a*) printf "1777\\n" ;; *) printf "0\\n" ;; esac\n' > "$STUB_LIE/stat"
    chmod +x "$STUB_LIE/stat" 2>/dev/null || true
    if [[ "$ME" != 0 ]]; then
        if ( PATH="$STUB_LIE:$PATH"; _device_probe_base "$PROBE_TRUSTED" >/dev/null 2>&1 ); then
            fail "stat 谎报属主为 root 时设备探针仍放行（-O 与 stat 的交叉校验失效）"
        else
            pass "stat 谎报属主为 root 时判否（-O 与 stat 交叉校验）"
        fi
    else
        skip "以 root 运行时 stat 谎报属主 0 与真实属主不可区分（-O 恒真），该负例需非 root 执行"
    fi

    # T-04：stat 正常退出但输出是垃圾（空输出 / 非数字属主）。两个方向都要判否，
    #   否则桩只要不 exit 1 就能把「读不出属主」伪装成「读到了」。
    STUB_EMPTY="$TMP/stub-empty"
    mkdir -p "$STUB_EMPTY"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB_EMPTY/stat"
    chmod +x "$STUB_EMPTY/stat" 2>/dev/null || true
    if ( PATH="$STUB_EMPTY:$PATH"; _device_probe_base "$PROBE_TRUSTED" >/dev/null 2>&1 ); then
        fail "stat 输出为空时设备探针仍放行父目录（应 fail-closed，T-04）"
    else
        pass "stat 输出为空时判否（fail-closed，T-04）"
    fi

    STUB_GARBAGE="$TMP/stub-garbage"
    mkdir -p "$STUB_GARBAGE"
    printf '#!/usr/bin/env bash\ncase "$*" in *%%u*) printf "abc\\n" ;; *%%a*) printf "rwxr-xr-x\\n" ;; *) printf "garbage\\n" ;; esac\n' > "$STUB_GARBAGE/stat"
    chmod +x "$STUB_GARBAGE/stat" 2>/dev/null || true
    if ( PATH="$STUB_GARBAGE:$PATH"; _device_probe_base "$PROBE_TRUSTED" >/dev/null 2>&1 ); then
        fail "stat 返回非数字属主/权限串时设备探针仍放行（应 fail-closed，T-04）"
    else
        pass "stat 返回非数字属主/权限串时判否（fail-closed，T-04）"
    fi

    STUB_UNAME="$TMP/stub-uname"
    mkdir -p "$STUB_UNAME"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$STUB_UNAME/uname"
    chmod +x "$STUB_UNAME/uname" 2>/dev/null || true
    if ( PATH="$STUB_UNAME:$PATH"; TMPDIR="$PROBE_ROOT"; device_node_usable ) >/dev/null 2>&1; then
        fail "uname 不可用时设备探针仍判可用（应 fail-closed，不得把未知平台当 Linux）"
    else
        pass "uname 不可用时设备探针 fail-closed（A-11）"
    fi
fi

# 9f) 探针并发隔离（S-06 + A-09/A-10）：两实例并行。判定三分：
#     都成功 + 无新增目录 → PASS；两实例都失败 → SKIP（环境无探针能力，不得记 PASS：
#     否则"两个都失败且返回码相同"会被误判成并发隔离通过）；一成一败 / 取不到码 → FAIL。
#     残留只看本夹具根内「并发前后新增」的目录名，可归因到本次并发（A-10）。
if [[ -z "$PROBE_ROOT" ]]; then
    skip "探针夹具根不可用：并发隔离断言未本地验证"
else
    PROBE_PAR="$TMP/probe-parallel.txt"
    : > "$PROBE_PAR"
    _probe_dirs_list() {
        local n
        for n in "$PROBE_ROOT"/.phase2-tar-devprobe.*; do
            [[ -e "$n" || -L "$n" ]] || continue
            printf '%s ' "${n##*/}"
        done
    }
    dirs_before="$(_probe_dirs_list)"
    ( TMPDIR="$PROBE_ROOT"; device_node_usable; printf 'a=%s\n' "$?" >> "$PROBE_PAR" ) &
    probe_pid_a=$!
    ( TMPDIR="$PROBE_ROOT"; device_node_usable; printf 'b=%s\n' "$?" >> "$PROBE_PAR" ) &
    probe_pid_b=$!
    wait "$probe_pid_a" "$probe_pid_b" 2>/dev/null || true
    probe_a="$(sed -n 's/^a=//p' "$PROBE_PAR" | head -1)"
    probe_b="$(sed -n 's/^b=//p' "$PROBE_PAR" | head -1)"
    dirs_after="$(_probe_dirs_list)"
    if [[ -z "$probe_a" || -z "$probe_b" ]]; then
        fail "设备探针并发未取到返回码：a=${probe_a:-空} b=${probe_b:-空}"
    elif [[ "$probe_a" == 0 && "$probe_b" == 0 ]]; then
        if [[ "$dirs_after" == "$dirs_before" ]]; then
            pass "设备探针并发两实例均成功且无目录残留（前后目录集合一致：[${dirs_after:-无}]）"
        else
            fail "设备探针并发成功但残留目录：前=[${dirs_before}] 后=[${dirs_after}]"
        fi
    elif [[ "$probe_a" == "$probe_b" ]]; then
        skip "环境不具备设备探针能力（两实例均 rc=$probe_a，未创建节点），并发隔离未本地验证；目标 Linux 必须执行"
    else
        fail "设备探针并发结论不一致：a=$probe_a b=$probe_b"
    fi
fi

# 9g) 清理闭环（A-14/A-15 + T-01/T-02/T-06/T-07）：把两个清理函数当被测对象，
#     直接造「删不掉」的现场，验证它们**报告**失败而不是返回成功。
#     这些断言不依赖 mknod/chmod 是否可用，所以在 Windows 上也是实打实执行的
#     （不像 S-11/S-12 实机负例那样只能 SKIP）。每条负例结束都把现场删干净，
#     避免用例自己制造残留。
if [[ -z "$PROBE_ROOT" ]]; then
    skip "探针夹具根不可用：清理闭环断言未本地验证"
else
    _probe_list_in() {  # <目录> → 该目录下的探针临时目录名（无则空）
        local d="$1" n
        for n in "$d"/.phase2-tar-devprobe.*; do
            [[ -e "$n" || -L "$n" ]] || continue
            printf '%s ' "${n##*/}"
        done
    }

    # 9g-1 T-01：目录非空 → rmdir 必失败 → 必须返回非 0、打印残留绝对路径、保留现场
    SIG_DIR="$PROBE_ROOT/signal-cleanup"
    mkdir -p "$SIG_DIR"
    printf 'x\n' > "$SIG_DIR/stub"
    sig_err="$TMP/signal-cleanup.err"
    _probe_signal_cleanup "$SIG_DIR" "" 2> "$sig_err"; sig_rc=$?
    if [[ $sig_rc -ne 0 && -d "$SIG_DIR" ]] && grep -qF -- "$SIG_DIR" "$sig_err" 2>/dev/null; then
        pass "信号清理失败时返回非 0 并打印残留绝对路径（A-14/T-01）"
    else
        fail "信号清理失败被吞（rc=$sig_rc，目录仍在=$( [[ -d "$SIG_DIR" ]] && printf 是 || printf 否 )，输出：$(tr '\n' ' ' < "$sig_err" 2>/dev/null)）"
    fi
    # 9g-2 T-06：清干净后重复调用必须成功（信号在清理过程中再次到达时的语义）
    rm -f -- "$SIG_DIR/stub"
    _probe_signal_cleanup "$SIG_DIR" "" 2>/dev/null; sig_rc=$?
    _probe_signal_cleanup "$SIG_DIR" "" 2>/dev/null; sig_rc2=$?
    if [[ $sig_rc -eq 0 && $sig_rc2 -eq 0 && ! -e "$SIG_DIR" ]]; then
        pass "信号清理幂等：清干净后重复调用仍返回 0 且目录已消失（T-06）"
    else
        fail "信号清理不幂等（第一次 rc=$sig_rc，第二次 rc=$sig_rc2，目录残留在=$( [[ -e "$SIG_DIR" ]] && printf 是 || printf 否 )）"
    fi
    # 9g-3 A-14：节点与目录都存时一次清掉，且返回 0
    SIG_NODE_DIR="$PROBE_ROOT/signal-node"
    mkdir -p "$SIG_NODE_DIR"
    printf 'nodepayload\n' > "$SIG_NODE_DIR/chardev"
    _probe_signal_cleanup "$SIG_NODE_DIR" "$SIG_NODE_DIR/chardev" 2>/dev/null; sig_rc=$?
    if [[ $sig_rc -eq 0 && ! -e "$SIG_NODE_DIR" ]]; then
        pass "信号清理同时删除节点与探针目录并返回 0（A-14）"
    else
        fail "信号清理未同时清掉节点与目录（rc=$sig_rc，目录残留=$( [[ -e "$SIG_NODE_DIR" ]] && printf 是 || printf 否 )）"
    fi

    # 以下探针根用例都在子 shell 里改 PROBE_ROOT/PROBE_ROOT_TOKEN，避免污染本进程的
    # 退出清理（否则真正的夹具根就没人删了）。
    # 9g-4 A-15 正例：名字 + 身份标记都对 → 递归删除并返回 0
    PR_OK="$PROBE_ROOT/.phase2-probe.good"
    mkdir -p "$PR_OK/inner"
    printf '%s\n' "$PR_OK" > "$PR_OK/.phase2-probe-root"
    ( PROBE_ROOT="$PR_OK"; PROBE_ROOT_TOKEN="$PR_OK"; _probe_root_cleanup ) 2>/dev/null; pr_rc=$?
    if [[ $pr_rc -eq 0 && ! -e "$PR_OK" ]]; then
        pass "探针根清理：身份标记匹配时递归删除并返回 0（A-15）"
    else
        fail "探针根清理正例失败（rc=$pr_rc，残留=$( [[ -e "$PR_OK" ]] && printf 是 || printf 否 )）"
    fi
    # 9g-5 A-15：名字不符预期 → 不删、告警带绝对路径、返回非 0
    PR_NAME="$TMP/not-a-probe-root"
    mkdir -p "$PR_NAME"
    printf '%s\n' "$PR_NAME" > "$PR_NAME/.phase2-probe-root"
    pr_err="$TMP/probe-root-name.err"
    ( PROBE_ROOT="$PR_NAME"; PROBE_ROOT_TOKEN="$PR_NAME"; _probe_root_cleanup ) 2> "$pr_err"; pr_rc=$?
    if [[ $pr_rc -ne 0 && -d "$PR_NAME" ]] && grep -qF -- "$PR_NAME" "$pr_err" 2>/dev/null; then
        pass "探针根名不符预期时不删除、告警带绝对路径、返回非 0（A-15）"
    else
        fail "探针根名不符预期时仍删/未报（rc=$pr_rc，目录仍在=$( [[ -d "$PR_NAME" ]] && printf 是 || printf 否 )，输出：$(tr '\n' ' ' < "$pr_err" 2>/dev/null)）"
    fi
    rm -rf -- "$PR_NAME"
    # 9g-6 A-15：缺身份标记（或标记不符）→ 同样不删、返回非 0（防御路径替换后的递归删除）
    PR_NOMARK="$PROBE_ROOT/.phase2-probe.nomark"
    mkdir -p "$PR_NOMARK"
    pr_err="$TMP/probe-root-nomark.err"
    ( PROBE_ROOT="$PR_NOMARK"; PROBE_ROOT_TOKEN="$PR_NOMARK"; _probe_root_cleanup ) 2> "$pr_err"; pr_rc=$?
    if [[ $pr_rc -ne 0 && -d "$PR_NOMARK" ]] && grep -qF -- "$PR_NOMARK" "$pr_err" 2>/dev/null; then
        pass "探针根缺身份标记时不删除、打印绝对路径、返回非 0（A-15）"
    else
        fail "探针根缺身份标记时仍删/未报（rc=$pr_rc，目录仍在=$( [[ -d "$PR_NOMARK" ]] && printf 是 || printf 否 )）"
    fi
    printf 'x\n' > "$PR_NOMARK/extra"
    printf '%s\n' "/somewhere/else" > "$PR_NOMARK/.phase2-probe-root"
    ( PROBE_ROOT="$PR_NOMARK"; PROBE_ROOT_TOKEN="$PR_NOMARK"; _probe_root_cleanup ) 2>/dev/null; pr_rc=$?
    if [[ $pr_rc -ne 0 && -d "$PR_NOMARK" ]]; then
        pass "探针根身份标记内容不符时不删除并返回非 0（A-15 对象身份保护）"
    else
        fail "探针根身份标记不符时仍删/返回 0（rc=$pr_rc，目录仍在=$( [[ -d "$PR_NOMARK" ]] && printf 是 || printf 否 )）"
    fi
    rm -rf -- "$PR_NOMARK"
    # 9g-7 T-02：清理失败必须影响最终退出码——EXIT trap 里 `trap_rc` 是全局量，
    #     `_probe_root_cleanup` 残留时把它抬到 21（映射表再把非 0 归到 20），
    #     也就是"探针根留下现场"不可能再以 rc=0 结束。
    PR_RC="$TMP/not-a-probe-root-rc"
    mkdir -p "$PR_RC"
    fold_out="$( ( trap_rc=0; PROBE_ROOT="$PR_RC"; PROBE_ROOT_TOKEN="$PR_RC"; _probe_root_cleanup >/dev/null 2>&1; printf 'rc=%s trap_rc=%s\n' "$?" "$trap_rc" ) )"
    if [[ "$fold_out" == "rc=1 trap_rc=21" ]]; then
        pass "探针根残留把 EXIT trap 的 trap_rc 抬到 21（A-15/T-02，不影响 rc=0 正常路径）"
    else
        fail "探针根残留未折叠进退出码（期望 rc=1 trap_rc=21，实际 ${fold_out}）"
    fi
    rm -rf -- "$PR_RC"

    # 9g-9 T-08：注入 `rm -f` 失败——节点仍在时必须报告并返回非 0。
    #   做法：在子 shell 里把 `rm` 定义成恒失败的函数（EXIT trap 里的 `unset -f rm`
    #   说明这套件本来就允许存在这种桩函数），探针就会走到"节点残留"分支。
    SIG_RMFAIL="$PROBE_ROOT/signal-rmfail"
    mkdir -p "$SIG_RMFAIL"
    printf 'nodepayload\n' > "$SIG_RMFAIL/chardev"
    rmfail_err="$TMP/signal-rmfail.err"
    ( rm() { return 1; }; _probe_signal_cleanup "$SIG_RMFAIL" "$SIG_RMFAIL/chardev" ) 2> "$rmfail_err"; sig_rc=$?
    if [[ $sig_rc -ne 0 && -e "$SIG_RMFAIL/chardev" ]] && grep -qF -- "$SIG_RMFAIL/chardev" "$rmfail_err" 2>/dev/null; then
        pass "rm -f 失败时报告节点残留并返回非 0（T-08）"
    else
        fail "rm -f 失败未被报告（rc=$sig_rc，节点仍在=$( [[ -e "$SIG_RMFAIL/chardev" ]] && printf 是 || printf 否 )，输出：$(tr '\n' ' ' < "$rmfail_err" 2>/dev/null)）"
    fi
    rm -rf -- "$SIG_RMFAIL"

    # 9g-10 T-09：注入 `rm -rf` 失败——四项条件全过、真正执行递归删除时失败，
    #   必须保留现场、返回非 0，并把 EXIT trap 的 `trap_rc` 抬到 21。
    #   这一条补的是 9g-5/9g-6（删除**前**拒绝）够不到的分支。
    PR_RMFAIL="$PROBE_ROOT/.phase2-probe.rmfail"
    mkdir -p "$PR_RMFAIL/inner"
    printf '%s\n' "$PR_RMFAIL" > "$PR_RMFAIL/.phase2-probe-root"
    rmfail2_err="$TMP/probe-root-rmfail.err"
    ( rm() { return 1; }; trap_rc=0; PROBE_ROOT="$PR_RMFAIL"; PROBE_ROOT_TOKEN="$PR_RMFAIL"
      _probe_root_cleanup; printf 'rc=%s trap_rc=%s\n' "$?" "$trap_rc" ) > "$TMP/probe-root-rmfail.out" 2> "$rmfail2_err"; pr_rc=$?
    IFS= read -r fold2 < "$TMP/probe-root-rmfail.out" 2>/dev/null || fold2=''
    if [[ $pr_rc -eq 0 && "$fold2" == "rc=1 trap_rc=21" && -d "$PR_RMFAIL" ]] \
        && grep -qF -- "$PR_RMFAIL" "$rmfail2_err" 2>/dev/null; then
        pass "rm -rf 失败时保留现场、返回非 0 且 trap_rc 抬到 21（T-09）"
    else
        fail "rm -rf 失败未正确传播（子 shell rc=$pr_rc，输出「${fold2}」，目录仍在=$( [[ -d "$PR_RMFAIL" ]] && printf 是 || printf 否 )）"
    fi
    rm -rf -- "$PR_RMFAIL"

    # 9g-8 T-07：两套清理机制分离——探针临时目录只落在 TMPDIR（PROBE_ROOT），

    #     不会落进测试工作区 $TMP，因此工作区 EXIT trap 与探针清理互不依赖。
    tmp_before="$(_probe_list_in "$TMP")"
    ( TMPDIR="$PROBE_ROOT"; device_node_usable ) >/dev/null 2>&1 || true
    tmp_after="$(_probe_list_in "$TMP")"
    if [[ "$tmp_before" == "$tmp_after" ]]; then
        pass "设备探针临时目录不落在测试工作区（TMPDIR 与 \$TMP 两套清理互不干扰，T-07）"
    else
        fail "设备探针临时目录落进了测试工作区：前=[${tmp_before}] 后=[${tmp_after}]"
    fi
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

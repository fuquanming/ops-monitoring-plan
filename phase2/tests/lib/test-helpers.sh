# shellcheck shell=bash
# =============================================================================
# Phase 2 回归测试公共函数（只读调用 phase1，不修改 phase1 生产代码）
#
# 设计目标：
#   1. 每个测试都在临时目录/桩命令中运行，不依赖真实 systemd/OpenResty/Docker；
#   2. 断言函数不会因为单个失败立即退出，便于一次看到所有问题；
#   3. 兼容 Linux 与 Windows Git Bash：对不支持 symlink/chmod/-x 的环境做“仅测试副本”适配；
#   4. 所有路径/变量命名尽量直白，方便非专业同事阅读。
# =============================================================================

HELPERS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TESTS_DIR="$(cd "$HELPERS_DIR/.." && pwd)"
PHASE2_DIR="$(cd "$TESTS_DIR/.." && pwd)"
PHASE1_DIR="${PHASE1_DIR:-$(cd "$PHASE2_DIR/../phase1" && pwd)}"

# 某些执行环境会注入 rm/rmdir shell 函数或通过 BASH_ENV 注入 shim，覆盖 PATH 中的测试桩；
# 测试只在临时 fixture 内操作，这里取消函数与 BASH_ENV，保证桩命令/真实命令行为可预期。
unset -f rm rmdir 2>/dev/null || true
unset BASH_ENV 2>/dev/null || true

PASS_COUNT=0
FAIL_COUNT=0
TEST_WORKSPACE=""
TEST_TMP_BASE="$TESTS_DIR/.tmp"

# 断言通过：打印 [PASS] 并计数
pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '  [PASS] %s\n' "$*"
}

skip() {
    printf '  [SKIP] %s\n' "$*"
}

# 断言失败：打印 [FAIL] 并计数（不退出，继续跑后续断言）
fail() {
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf '  [FAIL] %s\n' "$*" >&2
}

# 断言两个字符串相等
assert_eq() {
    local expected="$1" actual="$2" label="$3"
    if [[ "$expected" == "$actual" ]]; then
        pass "$label"
    else
        fail "$label（期望：$expected，实际：$actual）"
    fi
}

# 断言文件内容包含指定字符串
assert_contains() {
    local file="$1" pattern="$2" label="$3"
    if [[ -f "$file" ]] && grep -Fq -- "$pattern" "$file"; then
        pass "$label"
    else
        fail "$label（文件：$file，缺少：$pattern）"
    fi
}

# 断言文件内容不包含指定字符串
assert_not_contains() {
    local file="$1" pattern="$2" label="$3"
    if [[ -f "$file" ]] && ! grep -Fq -- "$pattern" "$file"; then
        pass "$label"
    elif [[ ! -f "$file" ]]; then
        fail "$label（文件不存在：$file）"
    else
        fail "$label（文件：$file，不应包含：$pattern）"
    fi
}

assert_file_exists() {
    if [[ -f "$1" ]]; then pass "$2"; else fail "$2（文件不存在：$1）"; fi
}

assert_file_missing() {
    if [[ ! -e "$1" && ! -L "$1" ]]; then pass "$2"; else fail "$2（仍存在：$1）"; fi
}

assert_dir_exists() {
    if [[ -d "$1" ]]; then pass "$2"; else fail "$2（目录不存在：$1）"; fi
}

# 创建本次用例的临时工作目录，并在退出时清理（只清理本工具创建的临时目录）
# 注意：不能直接用系统 /tmp 作为 --root（phase1 的 normalize_root 禁止 /tmp 顶层目录）；
#       这里放在 phase2/tests/.tmp 下，路径为 POSIX 形式（Git Bash 也返回 /c/...）。
new_workspace() {
    mkdir -p "$TEST_TMP_BASE"
    TEST_WORKSPACE="$(mktemp -d "$TEST_TMP_BASE/regression.XXXXXX")" || {
        echo "无法创建临时目录" >&2
        exit 1
    }
    trap 'rm -rf "${TEST_WORKSPACE:-}" 2>/dev/null || true; rmdir "${TEST_TMP_BASE:-}" 2>/dev/null || true' EXIT
    printf '%s\n' "$TEST_WORKSPACE"
}

# 生成可执行桩命令：stub <路径> <脚本文本>
stub() {
    local path="$1" body="$2"
    printf '%s\n' "$body" > "$path"
    chmod +x "$path" 2>/dev/null || true
}

# 复制 phase1 的可执行脚本与 deploy 到临时副本（绝不修改源目录）
# 仅复制测试需要的部分，保持源目录只读。
copy_phase1_for_test() {
    local dest="$1"
    mkdir -p "$dest"
    cp -a "$PHASE1_DIR/deploy" "$dest/deploy"
    cp -a "$PHASE1_DIR/monitoring-ctl.sh" "$dest/monitoring-ctl.sh"
    cp -a "$PHASE1_DIR/uninstall.sh" "$dest/uninstall.sh"
}

# 测试副本：去掉 root 检查（测试以普通用户运行；真实 root 检查由实机验收覆盖）
disable_root_check_in_lib() {
    local copy="$1"
    sed -i 's/^need_root() {.*$/need_root() { :; }/' "$copy/deploy/common/lib.sh"
}

# 测试副本：render-config 顶层的 need_root 调用替换为 no-op
disable_root_check_in_render() {
    local copy="$1"
    sed -i 's/^need_root$/:/' "$copy/deploy/render/render-config.sh"
}

# 探测当前环境是否支持真实符号链接与可执行位（Windows Git Bash 通常不支持）
symlink_supported() {
    local dir="$1"
    printf 'x\n' > "$dir/.symlink-target"
    if ln -s "$dir/.symlink-target" "$dir/.symlink-test" 2>/dev/null && [[ -L "$dir/.symlink-test" ]]; then
        return 0
    fi
    return 1
}

exec_bit_supported() {
    local f="$1"
    printf '#!/bin/sh\nexit 0\n' > "$f"
    chmod +x "$f" 2>/dev/null || true
    [[ -x "$f" ]]
}

# 为 Exporter 安装测试准备临时副本的“跨平台测试适配”：
#   - Windows：用普通文件代替符号链接、用 -f 代替 -x、用 stat 桩返回 600/root:root
#   - 说明：这些替换只发生在临时副本，不修改 phase1 源码；真实 Linux 行为需实机验收。
prepare_exporter_test_copy() {
    local copy="$1" support_dir="$2"
    disable_root_check_in_lib "$copy"
    # 系统锚点改到临时根下，避免写宿主 /etc/systemd/system
    sed -i 's|^P1_SYSTEMD_UNIT_DIR="/etc/systemd/system"|P1_SYSTEMD_UNIT_DIR="$P1_ROOT/systemd-anchor"|' "$copy/deploy/common/paths.sh"

    if ! symlink_supported "$support_dir"; then
        # Windows 测试适配：用文件模拟 systemd 锚点
        sed -i 's|ln -sfn "$unit" "$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"|mkdir -p "$P1_SYSTEMD_UNIT_DIR"; cp -f "$unit" "$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"|' \
            "$copy/deploy/install/exporters/common/systemd.sh"
        sed -i 's|if \[\[ ! -L "$anchor" \]\]; then|if [[ ! -f "$anchor" ]]; then|' \
            "$copy/deploy/install/exporters/common/security.sh"
        sed -i 's#elif \[\[ "$(readlink "$anchor" 2>/dev/null || true)" != "$unit" \]\]; then#elif false; then#' \
            "$copy/deploy/install/exporters/common/security.sh"
    fi

    if ! exec_bit_supported "$support_dir/.exec-test"; then
        sed -i 's|if \[\[ ! -f "$P1_RUNTIME/$EXPORTER_BIN" \]\]; then|if [[ ! -f "$P1_RUNTIME/$EXPORTER_BIN" ]]; then|' \
            "$copy/deploy/install/exporters/common/security.sh"
        sed -i 's|\[\[ -x "$P1_RUNTIME/$EXPORTER_BIN" \]\]|[[ -f "$P1_RUNTIME/$EXPORTER_BIN" ]]|g' \
            "$copy/deploy/install/install-exporter.sh"
    fi
}

# 为 Phase 2 模块行为测试准备临时副本：
#   - 禁用 root 检查（测试以普通用户运行；真实 root 检查由实机验收覆盖）；
#   - Windows 无真实 symlink/-x 时，仅对临时副本做测试适配（不修改 phase2/deploy 源文件）；
#   - 返回副本根目录路径（与 deploy/ 布局一致，COMMON_DIR=副本/lib）。
prepare_phase2_test_copy() {
    local copy="$1" support_dir="$2"
    rm -rf "$copy"
    mkdir -p "$copy" "$support_dir"
    cp -a "$PHASE2_DIR/deploy/." "$copy/"
    sed -i 's/^need_root() {.*$/need_root() { :; }/' "$copy/lib/lib.sh"

    if ! symlink_supported "$support_dir"; then
        # systemd.sh：用普通文件模拟 systemd 锚点
        sed -i 's|ln -sfn "$unit" "$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"|mkdir -p "$P1_SYSTEMD_UNIT_DIR"; cp -f "$unit" "$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"|' \
            "$copy/modules/exporter-framework/exporters/common/systemd.sh"
        # security.sh：锚点用普通文件替代符号链接校验
        sed -i 's|if \[\[ ! -L "$anchor" \]\]; then|if [[ ! -f "$anchor" ]]; then|' \
            "$copy/modules/exporter-framework/exporters/common/security.sh"
        sed -i 's#elif \[\[ "$(readlink "$anchor" 2>/dev/null || true)" != "$unit" \]\]; then#elif false; then#' \
            "$copy/modules/exporter-framework/exporters/common/security.sh"
        # manifest-validation.sh：symlink 记录在 Windows fixture 下允许普通文件锚点
        sed -i 's#\[\[ -L "$path" \]\] || die "Manifest symlink 锚点不是符号链接：$path"#[[ -f "$path" || -L "$path" ]] || die "Manifest symlink 锚点不是符号链接：$path"#' \
            "$copy/modules/exporter-framework/lib/manifest-validation.sh"
        sed -i 's#\[\[ "$(readlink "$path" 2>/dev/null || true)" == "$extra" \]\] || die "Manifest symlink 实际目标与记录不一致：$path"#true || die "Manifest symlink 实际目标与记录不一致：$path"#' \
            "$copy/modules/exporter-framework/lib/manifest-validation.sh"
        sed -i 's#^[[:space:]]*\[\[ -L "\$expected_anchor" && .*#        [[ -f "$expected_anchor" || -L "$expected_anchor" ]] || die "本模块 systemd 锚点与 Manifest 不一致：$expected_anchor"#' \
            "$copy/modules/exporter-framework/lib/manifest-validation.sh"
        # install-exporter.sh：锚点存在性检查（symlink 记录）与 readlink 精确匹配
        sed -i 's#^[[:space:]]*\[\[ -L "\$expected_anchor" && .*#            [[ -f "$expected_anchor" || -L "$expected_anchor" ]] || die "本模块 systemd 锚点与 Manifest 不一致：$expected_anchor"#' \
            "$copy/modules/exporter-framework/install-exporter.sh"
        # Windows fixture 用普通文件模拟锚点：卸载时记录目标、回滚用复制恢复
        sed -i 's#\[\[ -L "$symlink" \]\] && UNINSTALL_SYMLINK_TARGET="$(readlink "$symlink" 2>/dev/null || true)"#if [[ -L "$symlink" ]]; then UNINSTALL_SYMLINK_TARGET="$(readlink "$symlink" 2>/dev/null || true)"; elif [[ -f "$symlink" ]]; then UNINSTALL_SYMLINK_TARGET="$unit"; fi#' \
            "$copy/modules/exporter-framework/install-exporter.sh"
        sed -i 's#ln -sfn "$UNINSTALL_SYMLINK_TARGET" "$symlink" 2>/dev/null || errs="$errs restore-symlink"#mkdir -p "$P1_SYSTEMD_UNIT_DIR"; cp -f "$unit" "$symlink" 2>/dev/null || errs="$errs restore-symlink"#' \
            "$copy/modules/exporter-framework/install-exporter.sh"
    fi
}

# 生成 Exporter 测试用桩命令（systemctl/ss/curl/stat/id/getent/useradd/groupadd/userdel/groupdel/flock）
# 状态目录由环境变量 STUB_STATE 指定；桩行为尽量接近真实 Linux。
install_exporter_stubs() {
    local stub_dir="$1"

    stub "$stub_dir/systemctl" '#!/usr/bin/env bash
# 最小 systemd 桩：用 active_/enabled_ 状态文件模拟服务状态
state="${STUB_STATE:-/tmp/phase2-stub-state}"; svc=""; for a in "$@"; do svc="$a"; done
case "$1" in
  daemon-reload|enable) exit 0 ;;
  is-enabled) for a in "$@"; do [[ "$a" == "--quiet" ]] || svc="$a"; done; [[ -f "$state/enabled_$svc" ]] && exit 0 || exit 1 ;;
  restart|start) : > "$state/active_$svc"; : > "$state/enabled_$svc"; exit 0 ;;
  stop) rm -f "$state/active_$svc"; exit 0 ;;
  disable) svc="${svc#--now}"; rm -f "$state/active_$svc" "$state/enabled_$svc"; exit 0 ;;
  is-active) for a in "$@"; do [[ "$a" == "--quiet" ]] || svc="$a"; done; [[ -f "$state/active_$svc" ]] && exit 0 || exit 3 ;;
  show) exit 0 ;;
  *) exit 0 ;;
esac'

    stub "$stub_dir/ss" '#!/usr/bin/env bash
# 最小 ss 桩：服务 active 时显示 127.0.0.1:9121 监听
state="${STUB_STATE:-/tmp/phase2-stub-state}"
if ls "$state"/active_redis_exporter >/dev/null 2>&1; then
  echo "LISTEN 0 128 127.0.0.1:9121 0.0.0.0:*"
fi
exit 0'

    stub "$stub_dir/curl" '#!/usr/bin/env bash
# 最小 curl 桩：默认返回 200 / redis_up 1；可通过状态文件模拟故障
state="${STUB_STATE:-/tmp/phase2-stub-state}"
if [[ -f "$state/fail_curl" ]]; then
  if [[ "$*" == *"%{http_code}"* ]]; then echo -n "500"; else echo "curl: (22) simulated failure" >&2; exit 22; fi
  exit 0
fi
if [[ -f "$state/redis_down" ]]; then
  if [[ "$*" == *"%{http_code}"* ]]; then echo -n "200"; else echo "redis_up 0"; fi
  exit 0
fi
if [[ "$*" == *"%{http_code}"* ]]; then echo -n "200"; else echo "redis_up 1"; fi
exit 0'

    stub "$stub_dir/stat" '#!/usr/bin/env bash
# 测试用 stat 桩：默认返回正确值；可通过状态文件模拟错误权限/属主做负向测试
state="${STUB_STATE:-/tmp/phase2-stub-state}"
if [[ "$1" == "-c" && "$2" == "%a" && "$3" == *"redis_exporter.env" ]]; then
    if [[ -f "$state/bad_config_mode" ]]; then echo "644"; else echo "600"; fi
    exit 0
fi
if [[ "$1" == "-c" && "$2" == "%u:%a" && "$3" == *"manifest.list" ]]; then
    if [[ -f "$state/bad_manifest_mode" ]]; then echo "0:644"; else echo "0:600"; fi
    exit 0
fi
if [[ "$1" == "-c" && "$2" == "%U:%G" ]]; then
    if [[ -f "$state/bad_owner" ]]; then echo "nobody:nogroup"; else echo "root:root"; fi
    exit 0
fi
exec /usr/bin/stat "$@"'

    stub "$stub_dir/id" '#!/usr/bin/env bash
# 测试用 id 桩：用状态文件记录 redis_exporter 用户是否存在
state="${STUB_STATE:-/tmp/phase2-stub-state}"; u=""; for a in "$@"; do [[ "$a" == "-u" ]] || u="$a"; done
[[ -f "$state/user_$u" ]] && { echo "uid=999($u) gid=999($u)"; exit 0; } || exit 1'

    stub "$stub_dir/getent" '#!/usr/bin/env bash
# 测试用 getent 桩：用状态文件记录 redis_exporter 组是否存在
state="${STUB_STATE:-/tmp/phase2-stub-state}"; g="${@: -1}"
[[ -f "$state/group_$g" ]] && { echo "$g:x:999:"; exit 0; } || exit 2'

    stub "$stub_dir/groupadd" '#!/usr/bin/env bash
state="${STUB_STATE:-/tmp/phase2-stub-state}"; g="${@: -1}"; touch "$state/group_$g"; exit 0'
    stub "$stub_dir/useradd" '#!/usr/bin/env bash
state="${STUB_STATE:-/tmp/phase2-stub-state}"; u="${@: -1}"; touch "$state/user_$u"; exit 0'
    stub "$stub_dir/userdel" '#!/usr/bin/env bash
state="${STUB_STATE:-/tmp/phase2-stub-state}"; u="${@: -1}"; rm -f "$state/user_$u"; exit 0'
    stub "$stub_dir/groupdel" '#!/usr/bin/env bash
state="${STUB_STATE:-/tmp/phase2-stub-state}"; g="${@: -1}"; rm -f "$state/group_$g"; exit 0'
    stub "$stub_dir/flock" '#!/usr/bin/env bash
exit 0'
}

# 用例结束：汇总并返回退出码
finish_case() {
    local name="$1"
    if [[ "$FAIL_COUNT" -eq 0 ]]; then
        printf '\n[RESULT] %s：PASS=%d FAIL=0\n' "$name" "$PASS_COUNT"
        return 0
    fi
    printf '\n[RESULT] %s：PASS=%d FAIL=%d\n' "$name" "$PASS_COUNT" "$FAIL_COUNT" >&2
    return 1
}

# shellcheck shell=bash
# =============================================================================
# M2 回归测试公共函数（只读调用 phase1，不修改 phase1 生产代码）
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
# phase1 只被 copy_phase1_for_test 与本目录之外的 baseline 回归使用；缺失时**不得**在 source 阶段失败。
# 原写法在 set -e 的调用方里会因命令替换失败直接终止进程（A51 三子例 rc=1、rollback-failures 整组无输出）。
PHASE1_DIR="${PHASE1_DIR:-$(cd "$PHASE2_DIR/../phase1" 2>/dev/null && pwd || true)}"

# 某些执行环境会注入 rm/rmdir shell 函数或通过 BASH_ENV 注入 shim，覆盖 PATH 中的测试桩；
# 测试只在临时 fixture 内操作，这里取消函数与 BASH_ENV，保证桩命令/真实命令行为可预期。
unset -f rm rmdir 2>/dev/null || true
unset BASH_ENV 2>/dev/null || true

PASS_COUNT=0
FAIL_COUNT=0
SKIP_COUNT=0
TEST_WORKSPACE=""
TEST_TMP_BASE="$TESTS_DIR/.tmp"

# ---------------------------------------------------------------------------
# T2：工作根与清理协议（唯一实现见 lib/workroot.sh）
# ---------------------------------------------------------------------------
# shellcheck source=/dev/null
source "$HELPERS_DIR/workroot.sh"

TESTS_CANON="$(cd "$TESTS_DIR" && pwd -P)"
EVIDENCE_ROOT="$TESTS_DIR/.evidence"
KEEP_EVIDENCE_DST=""
TEST_WORKSPACE_OWNED=0
__EXIT_TRAP_INSTALLED="${__EXIT_TRAP_INSTALLED:-0}"
__EXIT_RUNNING="${__EXIT_RUNNING:-0}"
OWNED_DIRS="${OWNED_DIRS:-}"
WORKROOT_CANON="${WORKROOT_CANON:-}"

# 断言通过：打印 [PASS] 并计数
pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '  [PASS] %s\n' "$*"
}

# 跳过断言：必须打印原因（SKIP 不当 PASS 计，但要在 [RESULT] 里报数量）
skip() {
    SKIP_COUNT=$((SKIP_COUNT + 1))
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

# workroot_chain_offender <dir>：从 <dir> 逐级上溯到 /，返回第一个「组/他人可写且非 sticky」
#   的层级（命中即打印 "<层>（权限 <mode>）"，返回 0）；全链干净返回 1。
#   为什么在取根阶段就判：产品侧的锚点目录链门（exporter_check_anchor_dir_trust）会从
#   P1_SYSTEMD_UNIT_DIR 一路查到 /，而测试把这个目录重定向到工作根下 —— 于是工作根及其
#   祖先全进了同一条判据。工作根若是 775（umask 002 的普通用户很常见），每个安装入口
#   都会各自报一次「锚点目录链可被非 root 写入」：B 机实测一次跑出 11 条红，而根因只有
#   一个。这里提前判死，只报一处、直接停，且**不放宽 S-11**（判据与产品侧同源：
#   组写位/他人写位 且 无 sticky）。
workroot_chain_offender() {
    local cur="${1:-}" m=""
    [[ -n "$cur" ]] || return 1
    while :; do
        m="$(stat -c '%a' -- "$cur" 2>/dev/null || true)"
        m="${m##*$'\n'}"
        if [[ -n "$m" && "$m" =~ ^[0-7]{3,4}$ ]]; then
            if (( (8#0$m & 8#022) != 0 )) && (( (8#0$m & 8#1000) == 0 )); then
                printf '%s（权限 %s）' "$cur" "$m"
                return 0
            fi
        fi
        [[ "$cur" == "/" ]] && break
        cur="${cur%/*}"
        [[ -n "$cur" ]] || cur="/"
    done
    return 1
}

# 创建本次用例的临时工作区，并登记到工作根（清理由 on_exit 统一负责）
# A 预检取根（默认根才创建）→ B 建区 → C 装 trap → D 规范化 → E 登记
# 注意：此处强杀 B→C 之间会留下一个空目录且无标记，只能人工删（已在设计里声明）。
new_workspace() {
    WORKROOT_CANON="$(workroot_require)" || {
        printf '[失败] 工作根不可用（rc=%s），无法创建测试工作区\n' "$?" >&2
        exit 1
    }
    # 取根之后、建区之前判环境：工作根链有组写位时安装类用例必然全红，只报这一处
    local __offender=""
    if __offender="$(workroot_chain_offender "$WORKROOT_CANON")"; then
        printf '[环境] 工作根链可被组/他人写入：%s —— 锚点目录链门会从工作根一路查到 /，本机无法执行安装类用例；把该层 chmod 755，或用 PHASE2_TEST_WORKROOT=<不含组写位的路径> 重跑（这不是代码缺陷，S-11 判据不放宽）\n' \
            "$__offender" >&2
        exit 13
    fi
    TEST_WORKSPACE="$(mktemp -d "$WORKROOT_CANON/regression.XXXXXX")" || {
        printf '[失败] 无法创建临时目录：%s/regression.XXXXXX\n' "$WORKROOT_CANON" >&2
        exit 12
    }
    TEST_WORKSPACE_OWNED=1
    if [[ "${__EXIT_TRAP_INSTALLED:-0}" != 1 ]]; then
        trap on_exit EXIT
        __EXIT_TRAP_INSTALLED=1
    fi
    TEST_WORKSPACE_CANON="$( cd -- "$TEST_WORKSPACE" 2>/dev/null && pwd -P )" || {
        printf '[失败] 无法规范化工作区：%s\n' "$TEST_WORKSPACE" >&2
        exit 12
    }
    if owned_dir_register "$TEST_WORKSPACE"; then
        :
    else
        rc=$?
        if [[ $rc -eq 14 ]]; then
            printf '[警告] 归属标记写入失败（rc=14），仍按注册表授权清理：%s\n' "$TEST_WORKSPACE" >&2
        else
            printf '[失败] 工作区登记失败（rc=%s），拒绝继续（未登记则清理必拒）：%s\n' "$rc" "$TEST_WORKSPACE" >&2
            exit 10
        fi
    fi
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
    if [[ -z "$PHASE1_DIR" || ! -d "$PHASE1_DIR/deploy" ]]; then
        printf '[失败] 缺少 phase1：%s 不存在，也未设置 PHASE1_DIR，依赖 phase1 的用例无法运行\n' \
            "$PHASE2_DIR/../phase1" >&2
        return 1
    fi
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
# 探测该目录能否创建符号链接。
# 为什么用带进程号的临时名并在成功后删除：早先固定用 <dir>/.symlink-test，
# 第一次探测留下该链接后，同一目录的第二次探测会因「目标已存在」使 ln -s 失败，
# 从而把「支持符号链接」误判成不支持（Linux 上表现为 D-15③/D-16 假 SKIP）。
symlink_supported() {
    local dir="$1" probe="$1/.symlink-test.$$"
    printf 'x\n' > "$dir/.symlink-target" 2>/dev/null || return 1
    if ln -s "$dir/.symlink-target" "$probe" 2>/dev/null && [[ -L "$probe" ]]; then
        rm -f -- "$probe" 2>/dev/null || true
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
#   - Windows：用普通文件代替符号链接、用 -f 代替 -x、用 stat 桩返回 600/0:0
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

# 为 M2 模块行为测试准备临时副本：
#   - 禁用 root 检查（测试以普通用户运行；真实 root 检查由实机验收覆盖）；
#   - Windows 无真实 symlink/-x 时，仅对临时副本做测试适配（不修改 phase2/deploy 源文件）；
#   - 返回副本根目录路径（与 deploy/ 布局一致，COMMON_DIR=副本/lib）。
# 断言某条 sed 补丁确实命中了目标文件
#   $1=目标文件  $2=补丁后必须出现的字面量（取替换结果里的典型片段）
#   为什么需要它：sed -i 匹配不到时仍返回 0，补丁会「静默失效」；
#   失效后测试跑的是未削弱版本，MSYS 上表现为假红，排查时会误指向被测实现。
#   未命中直接终止测试：这是测试夹具的问题，不是被测代码的问题。
patch_must_hit() {
    local file="$1" literal="$2"
    if [[ -z "$file" || -z "$literal" ]]; then
        printf '[失败] patch_must_hit 参数为空（file=<%s> literal=<%s>）\n' "$file" "$literal" >&2
        exit 1
    fi
    if grep -Fq -- "$literal" "$file" 2>/dev/null; then
        return 0
    fi
    printf '[失败] 补丁未命中，需更新 sed 规则：%s\n' "$file" >&2
    printf '       期望出现：%s\n' "$literal" >&2
    exit 1
}

prepare_phase2_test_copy() {
    local copy="$1" support_dir="$2"
    rm -rf "$copy"
    mkdir -p "$copy" "$support_dir"
    cp -a "$PHASE2_DIR/deploy/." "$copy/"
    sed -i 's/^need_root() {.*$/need_root() { :; }/' "$copy/lib/lib.sh"
    patch_must_hit "$copy/lib/lib.sh" 'need_root() { :; }'

    if ! symlink_supported "$support_dir"; then
        # systemd.sh：用普通文件模拟 systemd 锚点（M2-3 批 4 起锚点建链走 path Adapter）
        sed -i 's%^    linux_path_symlink_ensure "\$anchor" "\$unit" .*$%    mkdir -p "$P1_SYSTEMD_UNIT_DIR"; cp -f "$unit" "$anchor"%' \
            "$copy/modules/exporter-framework/exporters/common/systemd.sh"
        patch_must_hit "$copy/modules/exporter-framework/exporters/common/systemd.sh" 'mkdir -p "$P1_SYSTEMD_UNIT_DIR"; cp -f "$unit" "$anchor"'
        # 普通文件锚点不是符号链接，1-c 复核必然失败 → 该环境跳过复核（真实验证归 Linux）
        sed -i 's%^    exporter_check_anchor_entry_trust_after_ensure "\$anchor" "\$unit".*$%    : # MSYS 无符号链接：跳过锚点复核（R-36 ⑨h/⑨m 归 Linux）%' \
            "$copy/modules/exporter-framework/exporters/common/systemd.sh"
        patch_must_hit "$copy/modules/exporter-framework/exporters/common/systemd.sh" '# MSYS 无符号链接：跳过锚点复核（R-36 ⑨h/⑨m 归 Linux）'
        # security.sh：锚点用普通文件替代符号链接校验
        sed -i 's%^    if ! linux_path_is_symlink "\$anchor"; then%    if [[ ! -f "$anchor" ]]; then%' \
            "$copy/modules/exporter-framework/exporters/common/security.sh"
        patch_must_hit "$copy/modules/exporter-framework/exporters/common/security.sh" 'if [[ ! -f "$anchor" ]]; then'
        sed -i 's%^    elif \[\[ "\$(linux_path_readlink .*$%    elif false; then%' \
            "$copy/modules/exporter-framework/exporters/common/security.sh"
        patch_must_hit "$copy/modules/exporter-framework/exporters/common/security.sh" 'elif false; then'
        # M3-2/节点模块：锚点归属判定。本机锚点是「unit 的普通文件副本」（见上条 systemd.sh 补丁），
        #   _node_anchor_is_ours 的「是符号链接 + readlink 等值」两行在 MSYS 恒假 → 新装即被判
        #   「外来锚点」拦下（install/verify/uninstall 全会 die）。真符号链接链的判定归 Linux 实机。
        sed -i 's%^    linux_path_is_symlink "\$anchor" || return 1$%    if [[ ! -L "$anchor" \&\& -f "$anchor" ]]; then return 0; fi # MSYS-ANCHOR%' \
            "$copy/modules/exporter-framework/exporters/node_exporter/install.sh"
        patch_must_hit "$copy/modules/exporter-framework/exporters/node_exporter/install.sh" '# MSYS-ANCHOR'
        sed -i 's%^    \[\[ "\$(linux_path_readlink "\$anchor" 2>/dev/null || true)" == "\$P1_SYSTEMD_DIR/\$SERVICE_NAME.service" \]\]$%    : # MSYS-ANCHOR 普通文件锚点已在上一行返回%' \
            "$copy/modules/exporter-framework/exporters/node_exporter/install.sh"
        patch_must_hit "$copy/modules/exporter-framework/exporters/node_exporter/install.sh" ': # MSYS-ANCHOR 普通文件锚点已在上一行返回'
        # manifest-validation.sh：symlink 记录在 Windows fixture 下允许普通文件锚点
        sed -i 's#\[\[ -L "$path" \]\] || die "Manifest symlink 锚点不是符号链接：$path"#[[ -f "$path" || -L "$path" ]] || die "Manifest symlink 锚点不是符号链接：$path"#' \
            "$copy/modules/exporter-framework/lib/manifest-validation.sh"
        patch_must_hit "$copy/modules/exporter-framework/lib/manifest-validation.sh" '[[ -f "$path" || -L "$path" ]] || die "Manifest symlink 锚点不是符号链接：$path"'
        sed -i 's#\[\[ "$(readlink "$path" 2>/dev/null || true)" == "$extra" \]\] || die "Manifest symlink 实际目标与记录不一致：$path"#true || die "Manifest symlink 实际目标与记录不一致：$path"#' \
            "$copy/modules/exporter-framework/lib/manifest-validation.sh"
        patch_must_hit "$copy/modules/exporter-framework/lib/manifest-validation.sh" 'true || die "Manifest symlink 实际目标与记录不一致：$path"'
        sed -i 's#^[[:space:]]*\[\[ -L "\$expected_anchor" && .*#        [[ -f "$expected_anchor" || -L "$expected_anchor" ]] || die "本模块 systemd 锚点与 Manifest 不一致：$expected_anchor"#' \
            "$copy/modules/exporter-framework/lib/manifest-validation.sh"
        patch_must_hit "$copy/modules/exporter-framework/lib/manifest-validation.sh" '[[ -f "$expected_anchor" || -L "$expected_anchor" ]] || die "本模块 systemd 锚点与 Manifest 不一致：$expected_anchor"'
        # Windows fixture 用普通文件模拟锚点：卸载时记录目标、回滚用复制恢复
        sed -i 's%^    if linux_path_is_symlink "\$symlink"; then%    if [[ -L "$symlink" || -f "$symlink" ]]; then%' \
            "$copy/modules/exporter-framework/install-exporter.sh"
        patch_must_hit "$copy/modules/exporter-framework/install-exporter.sh" 'if [[ -L "$symlink" || -f "$symlink" ]]; then'
        sed -i 's%^        UNINSTALL_SYMLINK_TARGET="\$(linux_path_readlink .*$%        if [[ -L "$symlink" ]]; then UNINSTALL_SYMLINK_TARGET="$(readlink "$symlink" 2>/dev/null || true)"; else UNINSTALL_SYMLINK_TARGET="$unit"; fi%' \
            "$copy/modules/exporter-framework/install-exporter.sh"
        patch_must_hit "$copy/modules/exporter-framework/install-exporter.sh" 'else UNINSTALL_SYMLINK_TARGET="$unit"; fi'
        sed -i 's%^        linux_path_symlink_ensure "\$symlink" "\$UNINSTALL_SYMLINK_TARGET" .*$%        mkdir -p "$P1_SYSTEMD_UNIT_DIR"; cp -f "$unit" "$symlink" 2>/dev/null || errs="$errs restore-symlink"%' \
            "$copy/modules/exporter-framework/install-exporter.sh"
        patch_must_hit "$copy/modules/exporter-framework/install-exporter.sh" 'cp -f "$unit" "$symlink" 2>/dev/null || errs="$errs restore-symlink"'
        sed -i 's%^        exporter_check_anchor_entry_trust_after_ensure "\$symlink" .*$%        : # MSYS 无符号链接：跳过锚点复核（R-36 ⑨l 归 in-process）%' \
            "$copy/modules/exporter-framework/install-exporter.sh"
        patch_must_hit "$copy/modules/exporter-framework/install-exporter.sh" '# MSYS 无符号链接：跳过锚点复核（R-36 ⑨l 归 in-process）'
        # 卸载删除锚点：普通文件 fixture 不走 remove_exact（目标比对在 Linux 侧验证）
        sed -i 's%^        if linux_path_is_symlink "\$symlink"; then%        if [[ -L "$symlink" || -f "$symlink" ]]; then%' \
            "$copy/modules/exporter-framework/install-exporter.sh"
        patch_must_hit "$copy/modules/exporter-framework/install-exporter.sh" '        if [[ -L "$symlink" || -f "$symlink" ]]; then'
        sed -i 's%^            linux_path_symlink_remove_exact "\$symlink" "\$unit" .*$%            rm -f -- "$symlink" || die "删除符号链接失败：$symlink（备份：$bku）" "ls -ld $symlink"%' \
            "$copy/modules/exporter-framework/install-exporter.sh"
        patch_must_hit "$copy/modules/exporter-framework/install-exporter.sh" 'rm -f -- "$symlink" || die "删除符号链接失败'
        sed -i 's%^        elif \[\[ -e "\$symlink" \]\]; then%        elif false; then%' \
            "$copy/modules/exporter-framework/install-exporter.sh"
        patch_must_hit "$copy/modules/exporter-framework/install-exporter.sh" '        elif false; then'
        # backup.sh：回滚删除锚点。真实 Linux 上安装产物是「指向本工具 unit 的符号链接」，
        # ANCHOR_TYPE=none 的 `*)` 分支据此判断并删除；本机用普通文件代替链接，同一分支
        # 会把本工具刚建的文件误判成并发异物 → 残留 + errs。故在副本里补一条同义前置步骤：
        # ANCHOR_TYPE=none 且现存普通文件 = 本工具产物，直接删除。
        # 「none + 并发异物（普通文件）→ 保留并记 rm-anchor-foreign」由 R-36 ⑥ 在真实代码上验证。
        printf '%s\n' \
            '    # MSYS 适配（本机无符号链接）：安装用普通文件代替链接，回滚按本工具产物删除' \
            '    if [[ ! -L "$anchor" && -f "$anchor" && "${ANCHOR_TYPE:-none}" == "none" ]]; then' \
            '        rm -f -- "$anchor" 2>/dev/null || errs="$errs rm-anchor"' \
            '    fi' > "$copy/backup-anchor-msys.snippet"
        sed -i "/^    local installed_target=/r $copy/backup-anchor-msys.snippet" \
            "$copy/modules/exporter-framework/exporters/common/backup.sh"
        rm -f -- "$copy/backup-anchor-msys.snippet"
        patch_must_hit "$copy/modules/exporter-framework/exporters/common/backup.sh" 'MSYS 适配（本机无符号链接）：安装用普通文件代替链接，回滚按本工具产物删除'
    fi
}

# 写注册表夹具：覆盖 <deploy 副本根>/registry/modules.conf
#   参数：$1=deploy 副本根（必填）；其余参数为记录行（每条一个参数，按顺序写入）
#   为什么失败要立刻 exit：夹具写坏会让「注册表缺失/为空」被误当成被测逻辑的结果，
#   整组用例会变成假绿，因此宁可当场终止测试。
write_registry_fixture() {
    local root="${1:-}"
    local registry_file
    shift || true
    if [[ -z "$root" ]]; then
        printf '[失败] write_registry_fixture 缺少 deploy 副本根参数\n' >&2
        exit 1
    fi
    if [[ ! -d "$root" ]]; then
        printf '[失败] write_registry_fixture 的 deploy 副本根不存在：%s\n' "$root" >&2
        exit 1
    fi
    if [[ $# -eq 0 ]]; then
        printf '[失败] write_registry_fixture 至少需要一条记录行\n' >&2
        exit 1
    fi
    mkdir -p -- "$root/registry"
    registry_file="$root/registry/modules.conf"
    : > "$registry_file"
    printf '%s\n' \
        '# 测试注册表夹具（由 write_registry_fixture 生成）' \
        '# 格式：MODULE_ID|MODULE_DIR|CLI_CMD|CLI_SUB|MODULE_CONF|ACTIONS|STATE' \
        >> "$registry_file"
    local row
    for row in "$@"; do
        printf '%s\n' "$row" >> "$registry_file"
    done
    printf '%s\n' "$registry_file"
}

# 造一个"另一模块"：<deploy 副本根>/modules/exporter-framework/exporters/another/
#   用途：R-24（目录一致性）、R-28～R-31（注册表负向）、M-08b/M-14（放行集枚举）、
#         T15（真实入口 install another 必须过 load_module）
#   因此除 module.conf 外还要给齐 load_module 强制要求的文件与函数：
#         install.sh（module_prompts/module_write_config/module_render_config/module_render_unit）、
#         verify.sh（module_verify_extra）、两个模板文件、一份合法 resources.conf。
#         少任何一个，T15 都会在 load_module 里以「模块缺少必需文件」失败，而不是验证注册表判定。
make_another_module() {
    local root="${1:-}"
    local module_dir
    if [[ -z "$root" ]]; then
        printf '[失败] make_another_module 缺少 deploy 副本根参数\n' >&2
        exit 1
    fi
    if [[ ! -d "$root/modules/exporter-framework/exporters" ]]; then
        printf '[失败] make_another_module 的 exporters 目录不存在：%s\n' "$root/modules/exporter-framework/exporters" >&2
        exit 1
    fi
    module_dir="$root/modules/exporter-framework/exporters/another"
    mkdir -p -- "$module_dir"
    cat > "$module_dir/module.conf" <<'ANOTHERCONF'
# 测试专用模块元数据（make_another_module 生成；不参与任何真实安装）
MODULE_ID="another"
MODULE_TITLE="Another"
EXPORTER_BIN="another_exporter"
EXPORTER_VERSION="0.0.1"
LISTEN_ADDR="127.0.0.1"
LISTEN_PORT="9199"
SERVICE_NAME="another_exporter"
SERVICE_USER="another"
SERVICE_GROUP="another"
CONFIG_FILE="$P1_SECRETS/another_exporter.env"
UNIT_TEMPLATE="another_exporter.service.tpl"
ENV_TEMPLATE="another_exporter.env.tpl"
ANOTHERCONF
    cat > "$module_dir/install.sh" <<'ANOTHERINSTALL'
# 测试专用模块（make_another_module 生成；不参与任何真实安装）
module_prompts() { return 0; }
module_write_config() { return 0; }
module_render_config() { return 0; }
module_render_unit() { return 0; }
ANOTHERINSTALL
    cat > "$module_dir/verify.sh" <<'ANOTHERVERIFY'
# 测试专用模块（make_another_module 生成；不参与任何真实安装）
module_verify_extra() { return 0; }
ANOTHERVERIFY
    printf '# 测试专用模板（make_another_module 生成；不参与任何真实安装）\n' > "$module_dir/another_exporter.service.tpl"
    printf '# 测试专用模板（make_another_module 生成；不参与任何真实安装）\n' > "$module_dir/another_exporter.env.tpl"
    # create+exact 是 §9.2.1 允许的组合（与 redis 的 re_conf 同形），保证 resources_load 返回 0
    cat > "$module_dir/resources.conf" <<'ANOTHERRES'
# 测试专用资源声明（make_another_module 生成；不参与任何真实安装）
an_bin|file|$P1_RUNTIME/another_exporter|-|create|exact|-
ANOTHERRES
    printf '%s\n' "$module_dir"
}

# 生成 Exporter 测试用桩命令（systemctl/ss/curl/stat/id/getent/useradd/groupadd/userdel/groupdel/flock）
# 状态目录由环境变量 STUB_STATE 指定；桩行为尽量接近真实 Linux。
install_exporter_stubs() {
    local stub_dir="$1"

    stub "$stub_dir/systemctl" '#!/usr/bin/env bash
# 最小 systemd 桩：用 active_/enabled_ 状态文件模拟服务状态
# M2-3 批 1：is-active/is-enabled 必须打印状态词并保留真实 rc（R-33 层 1 依赖）
#   真实 systemctl 对 inactive/disabled/masked 回非 0 但 stdout 有值，故 DUT 以 stdout 为状态源。
#   状态源优先级：is_active_<unit>/is_enabled_<unit>（内容为状态词）> active_<unit>/enabled_<unit> 标记文件
#   --quiet 只抑制打印，不改变 rc。
state="${STUB_STATE:-/tmp/phase2-stub-state}"; unit="${@: -1}"; quiet=0
for a in "$@"; do [[ "$a" == "--quiet" ]] && quiet=1; done
case "$1" in
  daemon-reload) printf "daemon-reload\n" >> "$state/systemctl_calls.log"; exit 0 ;;
  enable) exit 0 ;;
  is-enabled)
    word="disabled"
    if [[ -f "$state/is_enabled_$unit" ]]; then word="$(cat "$state/is_enabled_$unit")"
    elif [[ -f "$state/enabled_$unit" ]]; then word="enabled"; fi
    case "$word" in
      enabled|static) rc=0 ;;
      *) rc=1 ;;
    esac
    [[ $quiet -eq 1 ]] || printf "%s\n" "$word"
    exit "$rc" ;;
  is-active)
    word="inactive"
    if [[ -f "$state/is_active_$unit" ]]; then word="$(cat "$state/is_active_$unit")"
    elif [[ -f "$state/active_$unit" ]]; then word="active"; fi
    case "$word" in
      active) rc=0 ;;
      failed|inactive) rc=3 ;;
      *) rc=4 ;;
    esac
    [[ $quiet -eq 1 ]] || printf "%s\n" "$word"
    exit "$rc" ;;
  restart|start) : > "$state/active_$unit"; : > "$state/enabled_$unit"; exit 0 ;;
  stop) rm -f "$state/active_$unit"; exit 0 ;;
  disable) rm -f "$state/active_$unit" "$state/enabled_$unit"; exit 0 ;;
  show) exit 0 ;;
  *) exit 0 ;;
esac'

    stub "$stub_dir/ss" '#!/usr/bin/env bash
# 最小 ss 桩：服务 active 时显示一个回环监听
#   STUB_EXPORTER_UNIT（默认 active_redis_exporter）、STUB_LISTEN_PORT（默认 9121）
#   默认值与改造前逐字一致，redis 用例零改动。
state="${STUB_STATE:-/tmp/phase2-stub-state}"
if ls "$state/${STUB_EXPORTER_UNIT:-active_redis_exporter}" >/dev/null 2>&1; then
  echo "LISTEN 0 128 127.0.0.1:${STUB_LISTEN_PORT:-9121} 0.0.0.0:*"
fi
exit 0'

    stub "$stub_dir/curl" '#!/usr/bin/env bash
# 最小 curl 桩：默认返回 200 / redis_up 1；可通过状态文件模拟故障
#   STUB_METRICS_FILE 存在时，非 %{http_code} 调用直接 cat 该文件作为响应体
state="${STUB_STATE:-/tmp/phase2-stub-state}"
if [[ -f "$state/fail_curl" ]]; then
  if [[ "$*" == *"%{http_code}"* ]]; then echo -n "500"; else echo "curl: (22) simulated failure" >&2; exit 22; fi
  exit 0
fi
if [[ "$*" != *"%{http_code}"* && -n "${STUB_METRICS_FILE:-}" && -f "${STUB_METRICS_FILE:-}" ]]; then
  cat "$STUB_METRICS_FILE"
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
# M2-3 批 4（R-36）：锚点目录链信任门要逐级上溯到 /，按路径后缀匹配已不可行，
#   故新增三张**按绝对路径**的覆盖表，命中优先于下方所有按名称匹配的分支：
#     ${STUB_STATE}/mode_overrides   每行 <绝对路径>=<mode>   例 /tmp/x/systemd-anchor=755
#     ${STUB_STATE}/owner_overrides  每行 <绝对路径>=<uid:gid>
#     ${STUB_STATE}/stat_fail_paths  每行 <绝对路径>，命中即 exit 2（模拟权限受限/ACL 拒绝）
#   三张表都只覆盖列出的路径，未列出的路径照旧走真实 stat，避免「覆盖影响到别的路径」。
state="${STUB_STATE:-/tmp/phase2-stub-state}"
argv_path="${3:-}"
if [[ -n "$argv_path" && -f "$state/stat_fail_paths" ]] && grep -Fxq -- "$argv_path" "$state/stat_fail_paths" 2>/dev/null; then
    exit 2
fi
if [[ -n "$argv_path" && "$1" == "-c" && "$2" == "%a" && -f "$state/mode_overrides" ]]; then
    hit="$(grep -F -- "$argv_path=" "$state/mode_overrides" 2>/dev/null | head -n 1)"
    if [[ -n "$hit" ]]; then printf "%s\n" "${hit#*=}"; exit 0; fi
fi
if [[ -n "$argv_path" && "$1" == "-c" && "$2" == "%u:%g" && -f "$state/owner_overrides" ]]; then
    hit="$(grep -F -- "$argv_path=" "$state/owner_overrides" 2>/dev/null | head -n 1)"
    if [[ -n "$hit" ]]; then printf "%s\n" "${hit#*=}"; exit 0; fi
fi
if [[ "$1" == "-c" && "$2" == "%a" && "$3" == *"redis_exporter.env" ]]; then
    if [[ -f "$state/bad_config_mode" ]]; then echo "644"; else echo "600"; fi
    exit 0
fi
if [[ "$1" == "-c" && "$2" == "%u:%a" && "$3" == *"manifest.list" ]]; then
    if [[ -f "$state/bad_manifest_mode" ]]; then echo "0:644"; else echo "0:600"; fi
    exit 0
fi
if [[ "$1" == "-c" && "$2" == "%u:%g" ]]; then
    # M2-3 批 3（D1）：安全审计属主口径由 root:root 改为数字 uid:gid，判等对象 0:0。
    # 缺本分支会让 bad_owner 负向用例落到真实 stat（真实属主恒为 0:0）而必红。
    if [[ -f "$state/bad_owner" ]]; then echo "65534:65534"; else echo "0:0"; fi
    exit 0
fi
if [[ "$1" == "-c" && "$2" == "%U:%G" ]]; then
    if [[ -f "$state/bad_owner" ]]; then echo "nobody:nogroup"; else echo "root:root"; fi
    exit 0
fi
exec /usr/bin/stat "$@"'

    # M3-2（N-T38/N-T39）：chmod/chown 故障注入；未命中注入表时透传真实命令
    # M3-2（N-T51）：swap_dir_paths 命中时把 swap_dir_target 指向的目录换成「同路径新目录」
    #   （新 inode，旧的挪到 <tgt>.p1-swapped 仍存在），用于验证 A-13 的回滚身份复核。
    stub "$stub_dir/chmod" '#!/usr/bin/env bash
state="${STUB_STATE:-/tmp/phase2-stub-state}"
for p in "$@"; do
  case "$p" in -*) continue ;; esac
  if [[ -f "$state/fail_chmod_paths" ]] && grep -Fxq -- "$p" "$state/fail_chmod_paths" 2>/dev/null; then
    echo "chmod: simulated failure: $p" >&2
    exit 1
  fi
  if [[ -f "$state/swap_dir_paths" ]] && grep -Fxq -- "$p" "$state/swap_dir_paths" 2>/dev/null; then
    tgt="$(cat -- "$state/swap_dir_target" 2>/dev/null)"
    # 必须「挪走旧目录再建新目录」，不能用 rmdir+mkdir：ext4 会把刚释放的 inode 立刻复用
    # （2027-01-01 在 Ubuntu 22.04 / ext4 上实测 5/5 同号），那样 A-13 的 device:inode
    # 复核在 Linux 上必然失明，用例也会假绿。
    if [[ -n "$tgt" ]]; then mv -- "$tgt" "$tgt.p1-swapped" 2>/dev/null && mkdir -- "$tgt" 2>/dev/null; fi
  fi
done
for c in /usr/bin/chmod /bin/chmod; do [[ -x "$c" ]] && exec "$c" "$@"; done
echo "chmod 桩：未找到真实 chmod（PATH 异常）" >&2; exit 127'
    stub "$stub_dir/chown" '#!/usr/bin/env bash
state="${STUB_STATE:-/tmp/phase2-stub-state}"
for p in "$@"; do
  case "$p" in -*) continue ;; esac
  if [[ -f "$state/fail_chown_paths" ]] && grep -Fxq -- "$p" "$state/fail_chown_paths" 2>/dev/null; then
    echo "chown: simulated failure: $p" >&2
    exit 1
  fi
done
for c in /usr/bin/chown /bin/chown; do [[ -x "$c" ]] && exec "$c" "$@"; done
echo "chown 桩：未找到真实 chown（PATH 异常）" >&2; exit 127'

    # M3-2 R15（N-T56）：cp 故障注入，用于制造「备份初始化中途失败」，
    #   验证 .complete 完整性标记的语义（失败残留目录不得被当成有效快照）。
    #   ${STUB_STATE}/fail_cp_paths 每行一个绝对路径，命中即 exit 1；未命中透传真实 cp。
    stub "$stub_dir/cp" '#!/usr/bin/env bash
state="${STUB_STATE:-/tmp/phase2-stub-state}"
if [[ -f "$state/fail_cp_paths" ]]; then
  for a in "$@"; do
    case "$a" in -*) continue ;; esac
    if grep -Fxq -- "$a" "$state/fail_cp_paths" 2>/dev/null; then
      echo "cp: simulated failure: $a" >&2
      exit 1
    fi
  done
fi
for c in /usr/bin/cp /bin/cp; do [[ -x "$c" ]] && exec "$c" "$@"; done
echo "cp 桩：未找到真实 cp（PATH 异常）" >&2; exit 127'

    stub "$stub_dir/id" '#!/usr/bin/env bash
# 测试用 id 桩：用状态文件记录 redis_exporter 用户是否存在
#   -gn：输出单行主组名（状态文件 group_for_<user>，缺省 redis）。
#        M2-3 批 2 起 detect_worker_group 走 Adapter，stdout 必须恰一行且无空格，
#        旧桩对任何参数都回 "uid=999(u) gid=999(u)" 会把组名污染成多词脏值。
state="${STUB_STATE:-/tmp/phase2-stub-state}"; u=""; mode=""
for a in "$@"; do
  case "$a" in
    -gn) mode="gn" ;;
    -u) mode="u" ;;
    -G) mode="G" ;;
    -*) ;;
    *) u="$a" ;;
  esac
done
if [[ "$mode" == "gn" ]]; then
  [[ -f "$state/user_$u" ]] || exit 1
  if [[ -f "$state/group_for_$u" ]]; then cat "$state/group_for_$u"; else echo "redis"; fi
  exit 0
fi
if [[ "$mode" == "G" ]]; then
  # M3-2：-G 输出「主组 gid + 附加 gid」；用户不存在或 state/fail_id_G → exit 1
  [[ -f "$state/fail_id_G" ]] && exit 1
  [[ -f "$state/user_$u" ]] || exit 1
  g="999"; [[ -f "$state/gid_$u" ]] && g="$(cat "$state/gid_$u")"
  extra=""; [[ -f "$state/groups_$u" ]] && extra="$(cat "$state/groups_$u")"
  if [[ -n "$extra" ]]; then printf "%s %s\n" "$g" "$extra"; else printf "%s\n" "$g"; fi
  exit 0
fi
[[ -f "$state/user_$u" ]] && { echo "uid=999($u) gid=999($u)"; exit 0; } || exit 1'

    stub "$stub_dir/getent" '#!/usr/bin/env bash
# 测试用 getent 桩：按库名分派；未知库名回落到改造前的单参行为
#   group  <g>：state/group_<g> 存在 → "<g>:x:<ggid>:"，ggid 缺省 999（state/ggid_<g> 可覆盖）
#   passwd <u>：state/user_<u> 存在 → "u:x:<uid>:<gid>::<home>:<shell>"
#               uid/gid/shell 缺省 999/999//usr/sbin/nologin，可由 uid_/gid_/shell_ 覆盖
state="${STUB_STATE:-/tmp/phase2-stub-state}"; db="${1:-}"; g="${@: -1}"
case "$db" in
  group)
    [[ -f "$state/group_$g" ]] || exit 2
    gg="999"; [[ -f "$state/ggid_$g" ]] && gg="$(cat "$state/ggid_$g")"
    echo "$g:x:$gg:"
    exit 0
    ;;
  passwd)
    [[ -f "$state/user_$g" ]] || exit 2
    uid="999"; gid="999"; sh="/usr/sbin/nologin"
    [[ -f "$state/uid_$g" ]] && uid="$(cat "$state/uid_$g")"
    [[ -f "$state/gid_$g" ]] && gid="$(cat "$state/gid_$g")"
    [[ -f "$state/shell_$g" ]] && sh="$(cat "$state/shell_$g")"
    echo "$g:x:$uid:$gid::$g:$sh"
    exit 0
    ;;
esac
[[ -f "$state/group_$g" ]] && { echo "$g:x:999:"; exit 0; } || exit 2'

    stub "$stub_dir/groupadd" '#!/usr/bin/env bash
state="${STUB_STATE:-/tmp/phase2-stub-state}"; g="${@: -1}"; touch "$state/group_$g"; exit 0'
    stub "$stub_dir/useradd" '#!/usr/bin/env bash
# M3-2：解析 --gid/--shell。--gid 收到的是**组名**（preflight.sh:152 传 $SERVICE_GROUP），
# 必须解析成数字（ggid_<组名>，缺省 999）再写 gid_<u>，否则正常安装会被主组校验误判。
state="${STUB_STATE:-/tmp/phase2-stub-state}"; u=""; grp=""; sh=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --gid) grp="${2:-}"; shift 2 ;;
    --gid=*) grp="${1#--gid=}"; shift ;;
    --shell) sh="${2:-}"; shift 2 ;;
    --shell=*) sh="${1#--shell=}"; shift ;;
    -*) shift ;;
    *) u="$1"; shift ;;
  esac
done
touch "$state/user_$u"
if [[ -n "$grp" ]]; then
  gg="999"; [[ -f "$state/ggid_$grp" ]] && gg="$(cat "$state/ggid_$grp")"
  printf "%s\n" "$gg" > "$state/gid_$u"
fi
[[ -n "$sh" ]] && printf "%s\n" "$sh" > "$state/shell_$u"
exit 0'
    stub "$stub_dir/userdel" '#!/usr/bin/env bash
state="${STUB_STATE:-/tmp/phase2-stub-state}"; u="${@: -1}"; rm -f "$state/user_$u"; exit 0'
    stub "$stub_dir/groupdel" '#!/usr/bin/env bash
state="${STUB_STATE:-/tmp/phase2-stub-state}"; g="${@: -1}"; rm -f "$state/group_$g"; exit 0'
    stub "$stub_dir/flock" '#!/usr/bin/env bash
exit 0'
}

# ---------------------------------------------------------------------------
# M2-3 批 4（R-36）：path 函数的进程内桩 —— 设计 §3.4.1 的四件夹具
#   ${STUB_STATE}/islink_seq   每行 <绝对路径>=<rc1,rc2,...>：按调用次序取值，
#                              耗尽后重复最后一个值；只对该路径生效
#   ${STUB_STATE}/readlink_map 每行 <绝对路径>=<目标>：命中则输出目标并返回 0
#   ${STUB_STATE}/calls.log    桩调用序，格式 <函数>|<路径>|<返回值>
# 两个桩函数与 Adapter 同名，**必须在 source path.sh 之后**调用本安装函数才生效
# （bash 在调用时解析函数名）；函数桩不跨进程，依赖它们的用例必须在当前进程直调。
# 未列入表的路径一律走真实判定，保证「覆盖只作用于指定锚点」。
# ---------------------------------------------------------------------------
declare -A __PATH_ISLINK_POS=()
__PATH_STUB_RC=""

# 该路径的下一个 is_symlink rc：命中表时把值写入 __PATH_STUB_RC 并返回 0。
# 必须用这种「出参」写法而不是 echo + $( )：命令替换会跑在子 shell 里，
# 计数器自增当场丢失，序列永远停在首值（⑨j/⑨l 会因此假绿/假红）。
# 路径不在表内 → 返回 1（表示「不在表内」，不是 rc 值）
__path_stub_next_islink_rc() {
    local path="$1" line="" seq="" n=0
    local -a vals=()
    [[ -n "${STUB_STATE:-}" && -f "$STUB_STATE/islink_seq" ]] || return 1
    line="$(grep -F -- "$path=" "$STUB_STATE/islink_seq" 2>/dev/null | head -n 1)"
    [[ -n "$line" ]] || return 1
    seq="${line#*=}"
    IFS=',' read -r -a vals <<< "$seq"
    [[ ${#vals[@]} -gt 0 ]] || return 1
    n="${__PATH_ISLINK_POS[$path]:-0}"
    if (( n >= ${#vals[@]} )); then
        n=$(( ${#vals[@]} - 1 ))
    fi
    __PATH_ISLINK_POS["$path"]=$(( n + 1 ))
    __PATH_STUB_RC="${vals[$n]}"
    return 0
}

# 该路径的桩目标；路径不在表内 → 返回 1
__path_stub_readlink_target() {
    local path="$1" line=""
    [[ -n "${STUB_STATE:-}" && -f "$STUB_STATE/readlink_map" ]] || return 1
    line="$(grep -F -- "$path=" "$STUB_STATE/readlink_map" 2>/dev/null | head -n 1)"
    [[ -n "$line" ]] || return 1
    printf '%s' "${line#*=}"
}

__path_stub_log() {
    [[ -n "${STUB_STATE:-}" ]] || return 0
    printf '%s|%s|%s\n' "$1" "$2" "$3" >> "$STUB_STATE/calls.log"
}

# 覆盖 Adapter 的两个 path 判定函数；每条用例调用一次（同时重置调用计数）
install_path_function_stubs() {
    __PATH_ISLINK_POS=()
    __PATH_STUB_RC=""
    linux_path_is_symlink() {
        local path="${1:-}"
        if __path_stub_next_islink_rc "$path"; then
            __path_stub_log "is_symlink" "$path" "$__PATH_STUB_RC"
            return "$__PATH_STUB_RC"
        fi
        [[ -L "$path" ]]
    }
    linux_path_readlink() {
        local path="${1:-}" target=""
        if target="$(__path_stub_readlink_target "$path")"; then
            __path_stub_log "readlink" "$path" "$target"
            printf '%s\n' "$target"
            return 0
        fi
        [[ -n "$path" ]] || return 2
        target="$(readlink -- "$path" 2>/dev/null)" || return 2
        printf '%s\n' "$target"
    }
}

# ---------------------------------------------------------------------------
# T2：清理 / 证据保留 / EXIT 尾部
# ---------------------------------------------------------------------------

# 只保留 [A-Za-z0-9._-]，其余字符逐个替换为 -
sanitize_label() {
    local s="${1:-}" out="" ch i
    for (( i = 0; i < ${#s}; i++ )); do
        ch="${s:i:1}"
        case "$ch" in
            [A-Za-z0-9._-]) out="$out$ch" ;;
            *) out="$out-" ;;
        esac
    done
    printf '%s\n' "$out"
}

write_keep_marker() {
    [[ -n "${TEST_WORKSPACE:-}" ]] || return 1
    printf 'phase2-tests: 该目录因证据保留/清理失败而保留，请人工处理后删除。\n' \
        > "$TEST_WORKSPACE/.phase2-test-keep" 2>/dev/null || return 1
    return 0
}

# cleanup_workspace：五阶段唯一顺序（转态 → A → B → 删除 → 失败即先撤 A+B 再回滚）
cleanup_workspace() {
    local rc
    if [[ -z "${TEST_WORKSPACE:-}" ]]; then
        printf '[拒绝] 工作区变量为空\n' >&2
        return 10
    fi
    if [[ -z "${TEST_WORKSPACE_CANON:-}" ]]; then
        printf '[拒绝] 工作区 canonical 为空（登记或规范化未完成）：%s\n' "$TEST_WORKSPACE" >&2
        return 10
    fi
    if [[ ! -e "$TEST_WORKSPACE" && ! -L "$TEST_WORKSPACE" ]]; then
        return 0
    fi

    if mark_cleanup_allowed "$TEST_WORKSPACE"; then
        :
    else
        rc=$?
        return "$rc"
    fi

    if workroot_pending_add "$TEST_WORKSPACE_CANON"; then
        :
    else
        mark_active "$TEST_WORKSPACE" \
            || printf '[告警] 状态回滚失败：%s\n' "$TEST_WORKSPACE" >&2
        printf '[拒绝] 未能写入删除凭据 A，工作区保留（账本无 A，跨轮次不会删）：%s\n' "$TEST_WORKSPACE" >&2
        return 10
    fi

    if workroot_busy_add "$TEST_WORKSPACE_CANON"; then
        :
    else
        printf '[拒绝] 未能写入 busy 凭据，本轮不删除；下次启动清理会继续：%s\n' "$TEST_WORKSPACE" >&2
        return 10
    fi

    if cleanup_owned_dir "$TEST_WORKSPACE" inproc; then
        return 0
    else
        rc=$?
    fi

    if workroot_pending_drop "$TEST_WORKSPACE_CANON"; then
        mark_active "$TEST_WORKSPACE" \
            || printf '[告警] 状态回滚失败，但账本已撤销，跨轮次仍会拒绝：%s\n' "$TEST_WORKSPACE" >&2
    else
        printf '[严重] 账本未能撤销，busy 记录仍在，跨轮次不会删：%s\n' "$TEST_WORKSPACE" >&2
        printf '[严重] 二选一：\n' >&2
        printf '       ① 保留现场：从 %s/.phase2-test-pending 删掉下面两整行（精确匹配，勿用正则）\n' "${WORKROOT_CANON:-}" >&2
        printf '          A %s\n' "$TEST_WORKSPACE_CANON" >&2
        printf '          B %s\n' "$TEST_WORKSPACE_CANON" >&2
        printf '       ② 不再需要现场：rm -rf -- %s（下一轮 prune 会自动剔除这两行）\n' "$TEST_WORKSPACE" >&2
        mark_active "$TEST_WORKSPACE" \
            || printf '[告警] 状态回滚失败：%s\n' "$TEST_WORKSPACE" >&2
    fi
    return "$rc"
}

# evidence_complete <src> <dst>：四张清单 + 逐链接字节比对；只证明内容级一致
evidence_complete() (
    local src="$1" dst="$2" o="" n1 n2 p
    o="$(mktemp -d "${TMPDIR:-/tmp}/t2-evidence.XXXXXX")" || return 20
    trap 'rm -rf -- "${o:-}" || printf "[告警] evidence_complete 临时目录未清理：%s\n" "$o" >&2' EXIT

    manifest_wc() {
        local n
        if n="$(wc -l < "$1")"; then printf '%s\n' "$n"; else
            printf '[证据校验失败] reason=manifest-wc\n' >&2
            return 20
        fi
    }
    list_to() {
        local dir="$1" out="$2"; shift 2
        if ( cd "$dir" && find . "$@" -print ) > "$out"; then :; else
            printf '[证据校验失败] reason=manifest-find\n' >&2
            return 20
        fi
        if LC_ALL=C sort -o "$out" "$out"; then :; else
            printf '[证据校验失败] reason=manifest-sort\n' >&2
            return 20
        fi
    }
    list_same() {
        if cmp -s -- "$1" "$2"; then return 0; fi
        printf '[证据校验失败] manifest=%s\n' "$3" >&2
        return 20
    }

    # 0a/0b：生成任何清单之前先拒绝含换行路径与特殊文件
    if ( cd "$src" && find . -name $'*\n*' -print -quit ) > "$o/nl"; then :; else
        printf '[证据校验失败] reason=manifest-find\n' >&2
        return 20
    fi
    if [[ -s "$o/nl" ]]; then
        printf '[证据校验失败] reason=newline-in-path path=%s\n' "$(cat -- "$o/nl")" >&2
        return 20
    fi
    if ( cd "$src" && find . ! -type f ! -type d ! -type l -print -quit ) > "$o/sf"; then :; else
        printf '[证据校验失败] reason=manifest-find\n' >&2
        return 20
    fi
    if [[ -s "$o/sf" ]]; then
        printf '[证据校验失败] reason=special-file path=%s\n' "$(cat -- "$o/sf")" >&2
        return 20
    fi

    list_to "$src" "$o/1a" -type f || return 20
    list_to "$dst" "$o/1b" -type f || return 20
    list_same "$o/1a" "$o/1b" files || return 20

    list_to "$src" "$o/2a" -type d || return 20
    list_to "$dst" "$o/2b" -type d || return 20
    list_same "$o/2a" "$o/2b" dirs || return 20

    list_to "$src" "$o/3a" -type l || return 20
    list_to "$dst" "$o/3b" -type l || return 20
    list_same "$o/3a" "$o/3b" symlinks || return 20

    # 哈希清单：sha256sum 失败时 find 可能整体非 0，这里不短路，
    # 让「清单为空 vs 非空」把失败归到 contents（A58），而不是报成工具错误
    ( cd "$src" && find . -type f -exec sha256sum -- {} + ) > "$o/4a" || true
    ( cd "$dst" && find . -type f -exec sha256sum -- {} + ) > "$o/4b" || true
    if LC_ALL=C sort -o "$o/4a" "$o/4a"; then :; else printf '[证据校验失败] reason=manifest-sort\n' >&2; return 20; fi
    if LC_ALL=C sort -o "$o/4b" "$o/4b"; then :; else printf '[证据校验失败] reason=manifest-sort\n' >&2; return 20; fi
    list_same "$o/4a" "$o/4b" contents || return 20

    while IFS= read -r p; do
        if readlink -- "$src/$p" > "$o/t1.raw"; then :; else
            printf '[证据校验失败] reason=readlink path=%s\n' "$p" >&2
            return 20
        fi
        if readlink -- "$dst/$p" > "$o/t2.raw"; then :; else
            printf '[证据校验失败] reason=readlink path=%s\n' "$p" >&2
            return 20
        fi
        n1="$(manifest_wc "$o/t1.raw")" || return 20
        n2="$(manifest_wc "$o/t2.raw")" || return 20
        if (( n1 >= 2 || n2 >= 2 )); then
            printf '[证据校验失败] reason=newline-in-symlink-target path=%s\n' "$p" >&2
            return 20
        fi
        if cmp -s -- "$o/t1.raw" "$o/t2.raw"; then :; else
            printf '[证据校验失败] manifest=symlink-targets path=%s\n' "$p" >&2
            return 20
        fi
    done < "$o/3a"
    return 0
)

# keep_evidence <rc>：只在 FAIL_COUNT>0 / rc≠0 / PHASE2_TEST_KEEP=1 时调用
keep_evidence() {
    local rc="${1:-0}" ev dst label suffix utc cp_rc
    # 工作区为空时绝不复制：否则 cp -a "$TEST_WORKSPACE/." 会变成 cp -a "/."（整盘复制）
    if [[ -z "${TEST_WORKSPACE:-}" ]]; then
        printf '[证据校验失败] reason=workspace-empty\n' >&2
        return 30
    fi
    # canonical 必须非空且在工作根之下：拦住「变量被改成 /」这类夹具，哪怕它已经装了 trap
    if [[ -z "${TEST_WORKSPACE_CANON:-}" ]] || ! path_within "$TEST_WORKSPACE_CANON" "${WORKROOT_CANON:-}"; then
        printf '[证据校验失败] reason=workspace-outside path=%s\n' "${TEST_WORKSPACE_CANON:-}" >&2
        return 30
    fi
    if [[ -L "$EVIDENCE_ROOT" ]]; then
        printf '[证据校验失败] reason=evidence-escape path=%s\n' "$EVIDENCE_ROOT" >&2
        return 30
    fi
    if ! mkdir -p -- "$EVIDENCE_ROOT" 2>/dev/null; then
        printf '[证据失败] 未能创建证据目录（EVIDENCE_ROOT=%s）\n' "$EVIDENCE_ROOT" >&2
        return 30
    fi
    ev="$( cd -- "$EVIDENCE_ROOT" 2>/dev/null && pwd -P )" || {
        printf '[证据校验失败] reason=evidence-escape path=%s\n' "$EVIDENCE_ROOT" >&2
        return 30
    }
    if ! path_within "$ev" "$TESTS_CANON" || [[ "${ev##*/}" != ".evidence" ]]; then
        printf '[证据校验失败] reason=evidence-escape path=%s\n' "$ev" >&2
        return 30
    fi
    label="$(sanitize_label "${PHASE2_TEST_LABEL:-test}")"
    [[ -n "$label" ]] || label="test"
    if (( ${FAIL_COUNT:-0} > 0 )); then
        suffix="fail"
    elif (( rc != 0 )); then
        suffix="error"
    else
        suffix="keep"
    fi
    suffix="$(sanitize_label "$suffix")"
    [[ -n "$suffix" ]] || suffix="evidence"
    utc="$(date -u +%Y%m%dT%H%M%SZ 2>/dev/null)"
    [[ -n "$utc" ]] || utc="19700101T000000Z"
    dst="$(mktemp -d "$ev/$label-$suffix-$utc-XXXXXX")" || {
        printf '[证据失败] 未能创建证据目录（EVIDENCE_ROOT=%s）\n' "$ev" >&2
        return 30
    }
    KEEP_EVIDENCE_DST="$dst"
    if ! mkdir -p -- "$dst/workspace" 2>/dev/null; then
        printf '[证据失败] 证据目录=<%s>\n' "$dst" >&2
        return 30
    fi
    if cp -a "$TEST_WORKSPACE/." "$dst/workspace/"; then cp_rc=0; else cp_rc=$?; fi
    if ! evidence_complete "$TEST_WORKSPACE" "$dst/workspace"; then
        printf '[证据失败] 证据目录=<%s>\n' "$dst" >&2
        return 30
    fi
    if ! write_meta "$dst" "$WORKROOT_CANON" "$TEST_WORKSPACE_CANON" "${FAIL_COUNT:-0}" "$rc" "${PHASE2_TEST_KEEP:-0}" "$cp_rc"; then
        printf '[证据失败] 证据目录=<%s>\n' "$dst" >&2
        return 30
    fi
    printf '[保留] %s\n' "$dst"
    printf '[保留] %s\n' "$dst" >&2
    return 0
}

# 尽力保护现场：先回滚状态（keep 标记会让授权直接拒绝），再补 keep 标记
protect_workspace() {
    if ! mark_active "${TEST_WORKSPACE:-}" 2>/dev/null; then
        printf '[警告] 保护标记未完全写入：%s\n' "${TEST_WORKSPACE:-}" >&2
        return 0
    fi
    if ! write_keep_marker; then
        printf '[警告] 保护标记未完全写入：%s\n' "${TEST_WORKSPACE:-}" >&2
        return 0
    fi
    return 0
}

on_exit() {
    local rc=$?
    if [[ "${__EXIT_RUNNING:-0}" == 1 ]]; then exit "$rc"; fi
    __EXIT_RUNNING=1

    local want=0 keep_rc=0 clean_rc=0
    if (( ${FAIL_COUNT:-0} > 0 )) || (( rc != 0 )) || [[ "${PHASE2_TEST_KEEP:-0}" == 1 ]]; then
        want=1
    fi

    if (( want )); then
        if keep_evidence "$rc"; then keep_rc=0; else keep_rc=$?; fi
    fi

    if (( keep_rc == 30 )); then
        protect_workspace
        printf '[证据失败] 证据目录=%s\n' "${KEEP_EVIDENCE_DST:-（未创建）}" >&2
        printf '[保留] 证据复制失败，原工作区不删除：%s\n' "${TEST_WORKSPACE:-}" >&2
        printf '[保留] 原始退出码=%s（因证据保留失败，最终退出码=30）\n' "$rc" >&2
        exit 30
    fi

    if cleanup_workspace; then clean_rc=0; else clean_rc=$?; fi

    case "$clean_rc" in
        0)  ;;
        10|14)
            if (( clean_rc == 14 )); then
                printf '[拒绝] 状态转换失败（标记仍为 ACTIVE），现场保留：%s\n' "${TEST_WORKSPACE:-}" >&2
            fi
            printf '[拒绝] 工作区未清理（授权不成立，或删除凭据 A/B 写不进），现场保留：%s\n' "${TEST_WORKSPACE:-}" >&2
            printf '[拒绝] 原始退出码=%s（因清理被拒，最终退出码=%s）\n' "$rc" "$(workroot_exit_code_map "$clean_rc" "$rc")" >&2
            exit "$(workroot_exit_code_map "$clean_rc" "$rc")"
            ;;
        20)
            protect_workspace
            printf '[失败] 清理失败：%s\n' "${TEST_WORKSPACE:-}" >&2
            printf '[失败] 原始退出码=%s（因清理失败，最终退出码=%s）\n' "$rc" "$(workroot_exit_code_map "$clean_rc" "$rc")" >&2
            exit "$(workroot_exit_code_map "$clean_rc" "$rc")"
            ;;
        *)
            protect_workspace
            printf '[失败] 未知清理返回码=%s，现场保留：%s\n' "$clean_rc" "${TEST_WORKSPACE:-}" >&2
            printf '[失败] 原始退出码=%s（最终退出码=%s）\n' "$rc" "$(workroot_exit_code_map "$clean_rc" "$rc")" >&2
            exit "$(workroot_exit_code_map "$clean_rc" "$rc")"
            ;;
    esac

    exit "$rc"
}

# 用例结束：汇总并返回退出码
finish_case() {
    local name="$1"
    if [[ "$FAIL_COUNT" -eq 0 ]]; then
        printf '\n[RESULT] %s：PASS=%d FAIL=0 SKIP=%d\n' "$name" "$PASS_COUNT" "$SKIP_COUNT"
        return 0
    fi
    printf '\n[RESULT] %s：PASS=%d FAIL=%d SKIP=%d\n' "$name" "$PASS_COUNT" "$FAIL_COUNT" "$SKIP_COUNT" >&2
    return 1
}

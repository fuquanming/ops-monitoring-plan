#!/usr/bin/env bash
# =============================================================================
# A10 Linux 实机取证（M2-2）
#
# 用途：在一台 Linux 主机上取证 A10 的三项事实，任一项不成立即 A10 不能判通过：
#   阶段1 环境：Linux、非 root、依赖命令齐全
#   阶段2 夹具：tests/lib/test-helpers.sh 的 prepare_phase2_test_copy 在 Linux 上
#               没有施加削弱补丁——7 条严格字面量仍在、6 条削弱字面量不存在
#   阶段3 全量：七组 FAIL=0 且每组 SKIP=0（符号链接/chmod 用例必须真跑）
#   阶段4 负控（--negative，非 A10 判据）：强制施加削弱补丁后测试必须变红
#
# 用法：bash A10-linux-evidence.sh [--negative]
# 退出码：0 全部通过；1 有判红项；2 前置条件不满足；64 用法错误
# 依赖：Linux、bash 4.3+、GNU coreutils（cp/sed/grep/mktemp/tar/sha256sum）
#
# 位置：默认按「脚本位于 <仓库根>/phase2/docs/temp/M2-2/」推导仓库根；
#   若脚本被拷到别处，用环境变量指定：A10_PROJECT_ROOT=/path/to/ops-monitoring-plan bash ...
#
# 为什么必须非 root：R-03/R-29/M-12/D-15④ 断言「chmod 000 后非 root 读不到」；
#   root 有 DAC_OVERRIDE，chmod 000 对它无效，这几条必然失真。
# 为什么 MSYS 的结果不算数：MSYS 不支持符号链接、chmod 不生效，削弱补丁正好在那里生效，
#   所以 MSYS 上的全绿不构成 A10 通过。
# =============================================================================

set -uo pipefail
unset -f rm rmdir 2>/dev/null || true
unset BASH_ENV 2>/dev/null || true

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="${A10_PROJECT_ROOT:-$(cd "$SCRIPT_DIR/../../../.." && pwd -P)}"
PHASE2_DIR="$PROJECT_ROOT/phase2"

FAILED=0
WORK=""
NEGATIVE=0

# 判红统一出口：必须同时说清「原因/查哪里/怎么修」，否则现场无法定位
report_fail() {
    FAILED=1
    printf '[判红] %s\n' "$1" >&2
    printf '  原因：%s\n' "$2" >&2
    printf '  查哪里：%s\n' "$3" >&2
    printf '  怎么修：%s\n' "$4" >&2
}

report_ok() {
    printf '[通过] %s\n' "$1"
}

cleanup() {
    if [[ -n "$WORK" && -d "$WORK" ]]; then
        rm -rf "$WORK"
    fi
}
trap cleanup EXIT

# 阶段2失败时 WORK 可能未建立；阶段3/4 都要往里写日志，这里兜底建一次
ensure_work() {
    if [[ -z "$WORK" || ! -d "$WORK" ]]; then
        WORK="$(mktemp -d "${TMPDIR:-/tmp}/a10-evidence.XXXXXX")" || {
            printf '[判红] 临时目录不可用：mktemp 失败（$TMPDIR=%s）\n' "${TMPDIR:-/tmp}" >&2
            printf '  怎么修：确认 $TMPDIR 可写、未满，再重跑\n' >&2
            return 1
        }
    fi
    return 0
}

parse_args() {
    local arg
    for arg in "$@"; do
        case "$arg" in
            --negative) NEGATIVE=1 ;;
            -h|--help)
                printf '用法：bash A10-linux-evidence.sh [--negative]\n'
                exit 0
                ;;
            *)
                printf '用法错误：不认识的参数 %s\n' "$arg" >&2
                printf ' 原因：本脚本只接受 --negative\n' >&2
                printf ' 怎么修：bash A10-linux-evidence.sh [--negative]\n' >&2
                exit 64
                ;;
        esac
    done
}

# 阶段1：环境前提。不满足就直接退出 2，继续跑只会得到失真的结论
phase_environment() {
    local cmd
    if [[ "$(uname -s)" != "Linux" ]]; then
        report_fail "阶段1 平台" \
            "当前内核不是 Linux（uname -s 输出 $(uname -s)）" \
            "在目标 Linux 主机上执行 uname -s" \
            "换到 Linux 主机重跑；MSYS/Windows 上得到的结论不计入 A10"
        return 1
    fi
    for cmd in cp sed grep mktemp tar sha256sum; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            report_fail "阶段1 依赖" \
                "缺少命令 $cmd" \
                "command -v $cmd" \
                "安装对应软件包（coreutils/tar）后重跑"
            return 1
        fi
    done
    if [[ "$(id -u)" -eq 0 ]]; then
        report_fail "阶段1 身份" \
            "当前以 root 运行（id -u = 0），chmod 000 对 root 无效" \
            "id -u；确认是否用了 sudo 或登录的是 root" \
            "改用普通用户重跑：该用户需能读 $PHASE2_DIR 并写入 \$TMPDIR"
        return 1
    fi
    if [[ ! -f "$PHASE2_DIR/tests/run-tests.sh" ]]; then
        report_fail "阶段1 目录" \
            "找不到 $PHASE2_DIR/tests/run-tests.sh" \
            "确认本脚本仍放在 phase2/docs/temp/M2-2/ 下，且 phase2 目录完整" \
            "把脚本放回原位置，或按实际路径调整 PROJECT_ROOT"
        return 1
    fi
    report_ok "阶段1 环境：Linux / 非 root / 依赖齐全"
}

# 严格字面量：Linux 上补丁不应生效，这些片段必须原样存在
expect_strict_present() {
    local copy="$1" file="$2" literal="$3"
    if ! grep -Fq -- "$literal" "$copy/$file" 2>/dev/null; then
        report_fail "阶段2 严格字面量缺失" \
            "在夹具副本的 $file 里找不到：$literal" \
            "$copy/$file" \
            "确认 prepare_phase2_test_copy 在 Linux 上走了原生分支（symlink_supported 应为真）"
        return 1
    fi
    return 0
}

# 削弱字面量：Linux 上必须一条都不出现
expect_weakened_absent() {
    local copy="$1" file="$2" literal="$3"
    if grep -Fq -- "$literal" "$copy/$file" 2>/dev/null; then
        report_fail "阶段2 发现削弱补丁" \
            "夹具副本的 $file 里出现了削弱片段：$literal" \
            "$copy/$file；以及 tests/lib/test-helpers.sh 的 symlink_supported 分支" \
            "说明该主机被判定为不支持符号链接，这与 A10 的前提冲突；先查 ln -s 是否可用"
        return 1
    fi
    return 0
}

phase_fixture_not_weakened() {
    local ok=0
    # shellcheck source=/dev/null
    source "$PHASE2_DIR/tests/lib/test-helpers.sh"
    WORK="$(mktemp -d "${TMPDIR:-/tmp}/a10-evidence.XXXXXX")" || {
        report_fail "阶段2 临时目录" "mktemp 创建临时目录失败" "\$TMPDIR=${TMPDIR:-/tmp}" \
            "确认 \$TMPDIR 可写且未满"
        return 1
    }
    local copy="$WORK/deploy" support="$WORK/support"
    prepare_phase2_test_copy "$copy" "$support" || {
        report_fail "阶段2 夹具" "prepare_phase2_test_copy 执行失败" "tests/lib/test-helpers.sh:243" \
            "先单独跑 bash phase2/tests/test-manifest.sh 看夹具报错原文"
        return 1
    }

    local security="modules/exporter-framework/exporters/common/security.sh"
    local validation="modules/exporter-framework/lib/manifest-validation.sh"
    local entry="modules/exporter-framework/install-exporter.sh"
    local systemd="modules/exporter-framework/exporters/common/systemd.sh"

    expect_strict_present "$copy" "$security" 'if [[ ! -L "$anchor" ]]; then' || ok=1
    expect_strict_present "$copy" "$security" 'elif [[ "$(readlink "$anchor" 2>/dev/null || true)" != "$unit" ]]; then' || ok=1
    expect_strict_present "$copy" "$validation" '[[ -L "$path" ]] || die "Manifest symlink 锚点不是符号链接：$path"' || ok=1
    expect_strict_present "$copy" "$validation" '[[ "$(readlink "$path" 2>/dev/null || true)" == "$extra" ]] || die "Manifest symlink 实际目标与记录不一致：$path"' || ok=1
    expect_strict_present "$copy" "$validation" '[[ -L "$expected_anchor" && "$(readlink "$expected_anchor" 2>/dev/null || true)" == "$expected_unit" ]]' || ok=1
    expect_strict_present "$copy" "$systemd" 'ln -sfn "$unit" "$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"' || ok=1
    expect_strict_present "$copy" "$entry" '[[ -L "$symlink" ]] && UNINSTALL_SYMLINK_TARGET="$(readlink "$symlink" 2>/dev/null || true)"' || ok=1
    expect_strict_present "$copy" "$entry" 'ln -sfn "$UNINSTALL_SYMLINK_TARGET" "$symlink" 2>/dev/null || errs="$errs restore-symlink"' || ok=1

    expect_weakened_absent "$copy" "$security" 'elif false; then' || ok=1
    expect_weakened_absent "$copy" "$validation" 'true || die "Manifest symlink 实际目标与记录不一致' || ok=1
    expect_weakened_absent "$copy" "$validation" '[[ -f "$path" || -L "$path" ]] || die "Manifest symlink' || ok=1
    expect_weakened_absent "$copy" "$validation" '[[ -f "$expected_anchor" || -L "$expected_anchor" ]]' || ok=1
    expect_weakened_absent "$copy" "$systemd" 'cp -f "$unit" "$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service"' || ok=1
    expect_weakened_absent "$copy" "$entry" 'elif [[ -f "$symlink" ]]; then UNINSTALL_SYMLINK_TARGET="$unit"; fi' || ok=1
    expect_weakened_absent "$copy" "$entry" 'cp -f "$unit" "$symlink" 2>/dev/null || errs="$errs restore-symlink"' || ok=1

    if [[ $ok -eq 0 ]]; then
        report_ok "阶段2 夹具：8 条严格校验原样保留，7 条削弱/适配补丁均未施加"
        return 0
    fi
    return 1
}

# 阶段3：七组全量。判据不是「rc=0」一条，还要每组 SKIP=0
phase_full_suite() {
    local ok=0 line count=0 rc
    ensure_work || return 1
    local log="$WORK/run-tests.log"
    printf '\n===== 阶段3：running bash phase2/tests/run-tests.sh（预计 10-20 分钟）=====\n'
    ( cd "$PROJECT_ROOT" && bash phase2/tests/run-tests.sh ) 2>&1 | tee "$log"
    rc="${PIPESTATUS[0]}"
    # 临时目录退出时会被删，日志必须另存一份，否则判红后无法复查是哪条 SKIP/FAIL
    A10_LOG_FILE="${A10_LOG:-${TMPDIR:-/tmp}/a10-run-tests.log}"
    if cp -f "$log" "$A10_LOG_FILE" 2>/dev/null; then
        printf '[留档] 全量输出已另存：%s\n' "$A10_LOG_FILE"
    else
        printf '[告警] 日志另存失败，复查请用：%s（脚本退出后即删除）\n' "$log" >&2
    fi
    if [[ $rc -ne 0 ]]; then
        report_fail "阶段3 退出码" "run-tests.sh 退出码 $rc（期望 0）" "$log 末尾的「测试组失败」行" \
            "按失败组的 [FAIL] 原文定位；这是真实缺陷，不得改判据绕过"
        ok=1
    fi
    while IFS= read -r line; do
        count=$((count + 1))
        case "$line" in
            *FAIL=0*) ;;
            *)
                report_fail "阶段3 FAIL" "该组存在失败：$line" "$log" \
                    "按该组 [FAIL] 原文定位并修复后重跑"
                ok=1
                ;;
        esac
        case "$line" in
            *SKIP=0*) ;;
            *)
                report_fail "阶段3 SKIP" "该组仍有 SKIP（Linux 上必须真跑）：$line" "$log 中同组 [SKIP] 行" \
                    "SKIP 说明环境仍缺能力（符号链接/chmod）；修好环境后重跑，不得把 SKIP 记成 PASS"
                ok=1
                ;;
        esac
    done < <(grep -F '[RESULT]' "$log")
    if [[ $count -lt 6 ]]; then
        report_fail "阶段3 计数" "只解析到 $count 条 [RESULT]（期望 6 条；tar-safety 不输出该行）" "$log" \
            "测试可能中途退出；看日志里最后一个「测试组」标题"
        ok=1
    fi
    # SKIP 是判红依据，必须当场把每一条连同原因打出来，不能只报计数
    if grep -qF '[SKIP]' "$log"; then
        printf '\n---- 本次全部 SKIP（判红依据，逐条都需判断是不是环境能力缺失）----\n' >&2
        grep -F '[SKIP]' "$log" >&2
        printf '------------------------------------------------------------------\n' >&2
    fi
    if [[ $ok -eq 0 ]]; then
        report_ok "阶段3 全量：6 条 [RESULT] 全部 FAIL=0 且 SKIP=0"
        return 0
    fi
    return 1
}

# 阶段4：负控。强制施加削弱补丁后，测试必须变红；全绿说明这些校验没被测到
phase_negative_control() {
    local neg helpers rc log fail_seen=0
    ensure_work || return 1
    neg="$WORK/phase2-neg"
    if ! cp -a "$PHASE2_DIR/." "$neg" 2>/dev/null; then
        report_fail "阶段4 复制" "复制 phase2 到 $neg 失败" "\$TMPDIR 剩余空间、$PHASE2_DIR 可读性" \
            "清理 \$TMPDIR 后重跑 --negative"
        return 1
    fi
    # 上一轮的工作根/证据目录带标记与凭据，复制后会干扰新的取根校验，先剔除
    rm -rf "$neg/tests/.tmp" "$neg/tests/.evidence"
    helpers="$neg/tests/lib/test-helpers.sh"
    if [[ "$(grep -cF 'if ! symlink_supported "$support_dir"; then' "$helpers")" -ne 2 ]]; then
        report_fail "阶段4 定位" "在 test-helpers.sh 里找不到 2 处 symlink_supported 分支" "$helpers" \
            "夹具实现已变更，需同步更新本脚本的负控逻辑"
        return 1
    fi
    sed -i 's|if ! symlink_supported "$support_dir"; then|if true; then|' "$helpers"
    if [[ "$(grep -cF 'if true; then' "$helpers")" -ne 2 ]]; then
        report_fail "阶段4 施加" "负控补丁未命中（sed 静默失效）" "$helpers" \
            "确认上面的 sed 模式与被改文件逐字一致"
        return 1
    fi

    for rc in test-platform-safety test-exporter-framework; do
        log="$WORK/neg-$rc.log"
        printf '\n===== 阶段4：削弱补丁下运行 %s =====\n' "$rc"
        ( cd "$neg/tests" && bash "${rc}.sh" ) >"$log" 2>&1
        if grep -qF '[FAIL]' "$log"; then
            fail_seen=1
            printf '[通过] 阶段4 %s：削弱后出现 [FAIL]，共 %s 条\n' \
                "$rc" "$(grep -cF '[FAIL]' "$log")"
        else
            printf '[注意] 阶段4 %s：削弱后仍无 [FAIL]（该组可能不覆盖符号链接校验）\n' "$rc"
        fi
    done
    if [[ $fail_seen -eq 1 ]]; then
        report_ok "阶段4 负控：削弱补丁被测试捕获（红用例清单见上方日志）"
        return 0
    fi
    report_fail "阶段4 负控" "强制施加削弱补丁后两组全绿，说明这些校验没有任何用例覆盖" \
        "\$WORK/neg-*.log（脚本退出后已被清理，重跑时加 --negative 并保留输出）" \
        "补 A4/A7/D-16 一类符号链接断言；这是测试缺口，不是环境问题"
    return 1
}

parse_args "$@"

printf 'A10 取证根：%s\n' "$PHASE2_DIR"
printf '执行身份：uid=%s 主机：%s\n\n' "$(id -u)" "$(uname -n)"

phase_environment || exit 2
phase_fixture_not_weakened || FAILED=1
phase_full_suite || FAILED=1
if [[ $NEGATIVE -eq 1 ]]; then
    phase_negative_control || FAILED=1
fi

printf '\n==============================================================\n'
if [[ $FAILED -eq 0 ]]; then
    printf 'A10 RESULT: PASS（阶段1-3 全通过'
    [[ $NEGATIVE -eq 1 ]] && printf '，负控已捕获削弱'
    printf '）\n'
    printf '请把本段完整输出连同 `git rev-parse HEAD` 一起留档，作为 A10 证据。\n'
    exit 0
fi
printf 'A10 RESULT: FAIL（存在判红项，A10 不通过）\n'
printf '按上方每条 [判红] 的「查哪里 / 怎么修」处理后重跑本脚本。\n'
exit 1

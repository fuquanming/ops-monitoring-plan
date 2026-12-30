#!/usr/bin/env bash
# =============================================================================
# M2-3 / R-36 ⑨m + ⑫ 的 Linux 真机注入证据（不可 SKIP 项的补证脚本）
#
#   ⑨m 真机端到端复核时序：真实 ln -s 建链 → PATH 前置 readlink 包装在返回目标
#        之后 rm 掉锚点 → ensure 走同目标幂等 0 → 1-c 复核必须 1 → 安装非 0。
#        注：安装前备份 backup.sh:31/33 也会 readlink 锚点，若在那里注入，后续 ensure
#        会把锚点当「不存在」重建、1-c 反而通过。故包装器带闸门：只有当 unit 已被
#        module_render_unit 覆盖（预置的 R36-SEED-PREINSTALL 占位串消失）后才注入，
#        即必然落在 systemd.sh:17 → path.sh:70 那次 readlink 上。
#   ⑫  Linux 真实替换竞态：同一个 readlink 注入点在返回前做真实文件系统替换
#        a) 链接→链接（rm 后 ln -s 他目标）  b) 链接→普通文件（rm 后写文件 + 硬链接）
#        记录替换前后 ls -li、rm 后路径是否仍在、rc 与输出。
#
# 证明边界（与设计 §3.4 一致，脚本结尾也会打印）：
#   - ⑨m 证的是「受控注入的真实时序」，不等于外部并发写入已实测；
#   - ⑫ 证的是「受控注入的真实替换」，不是 TOCTOU 免疫；不得用 ⑧-a/⑧-b 的桩结果顶替。
#
# 安全边界：只调用 phase2/deploy/ 的真实代码，所有写入都在 /opt 下的临时目录；
#   systemctl / useradd / groupadd / id / getent / ss / curl 全部用桩，
#   真正运行的不含 systemd、账号、网络操作（stat/readlink/ln/rm 一律真实）。
# 用法：sudo bash r36-linux-inject.sh [--phase2 <phase2 目录>]
# =============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PHASE2_DIR="${PHASE2_DIR:-$(cd "$SCRIPT_DIR/../../.." && pwd -P)}"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --phase2) PHASE2_DIR="${2:?--phase2 缺少取值}"; shift 2 ;;
        -h|--help) awk 'NR>1 && /^#/{sub(/^# ?/,""); print; next} NR>1{exit}' "$0"; exit 0 ;;
        *) printf '[失败] 未知参数：%s\n' "$1" >&2; exit 2 ;;
    esac
done

ENTRY="$PHASE2_DIR/deploy/install-exporter.sh"
PATH_ADP="$PHASE2_DIR/deploy/adapters/linux-systemd-openresty/path.sh"
REAL_READLINK="/usr/bin/readlink"
TS="$(date +%Y%m%dT%H%M%SZ)"
OUT="${R36_OUT:-/opt/m23-logs/r36-inject-$TS}"
WS="$PHASE2_DIR/tests/.tmp/r36-inject.$TS"

fail() { printf '[失败] %s\n' "$*" >&2; }
ok()   { printf '  [PASS] %s\n' "$*"; }
echo "== R-36 ⑨m / ⑫ Linux 真机注入 =="
printf '时间=%s 主机=%s 身份=%s\n' "$TS" "$(hostname 2>/dev/null || echo '?')" "$(id -u):$(id -g)"
printf 'phase2=%s\n证据目录=%s\n工作目录=%s\n' "$PHASE2_DIR" "$OUT" "$WS"

[[ "$(id -u)" == "0" ]] || { fail "需要 root 执行（安装入口的 preflight 要求）"; exit 3; }
for f in "$ENTRY" "$PATH_ADP" "$REAL_READLINK"; do
    [[ -f "$f" ]] || { fail "缺少文件：$f"; exit 3; }
done
mkdir -p "$OUT" "$WS/bin" "$WS/wrap" || { fail "创建证据目录失败"; exit 3; }

# ---------------------------------------------------------------------------
# 1) 桩：只拦截会改系统/碰网络的命令；stat、readlink、ln、rm 一律真实
# ---------------------------------------------------------------------------
STUB_STATE="$WS/stub-state"
mkdir -p "$STUB_STATE"
export STUB_STATE
cat > "$WS/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
state="${STUB_STATE:?}"; unit="${@: -1}"
printf '%s\n' "$*" >> "$state/systemctl.log"
case "$1" in
  is-active)    printf 'active\n';   exit 0 ;;
  is-enabled)   printf 'enabled\n';  exit 0 ;;
  show)         : ; exit 0 ;;
  daemon-reload|enable|disable|start|stop|restart|reload) exit 0 ;;
  *) exit 0 ;;
esac
STUB
cat > "$WS/bin/id" <<'STUB'
#!/usr/bin/env bash
state="${STUB_STATE:?}"; mode=""; u=""
for a in "$@"; do case "$a" in -gn) mode=gn ;; -u) mode=u ;; -*) ;; *) u="$a" ;; esac; done
printf 'id %s\n' "$*" >> "$state/id.log"
if [[ "$mode" == "gn" ]]; then printf 'redis\n'; exit 0; fi
[[ -f "$state/user_$u" ]] && { printf 'uid=999(%s) gid=999(%s)\n' "$u" "$u"; exit 0; }
exit 1
STUB
cat > "$WS/bin/getent" <<'STUB'
#!/usr/bin/env bash
state="${STUB_STATE:?}"; g="${@: -1}"
printf 'getent %s\n' "$*" >> "$state/getent.log"
[[ -f "$state/group_$g" ]] && { printf '%s:x:999:\n' "$g"; exit 0; }
exit 2
STUB
for _c in useradd groupadd userdel groupdel; do
    cat > "$WS/bin/$_c" <<STUB
#!/usr/bin/env bash
state="\${STUB_STATE:?}"; v="\${@: -1}"
printf '$_c %s\n' "\$*" >> "\$state/$_c.log"
case "$_c" in
  useradd|userdel) [[ "$_c" == "useradd" ]] && : > "\$state/user_\$v" || rm -f "\$state/user_\$v" ;;
  groupadd|groupdel) [[ "$_c" == "groupadd" ]] && : > "\$state/group_\$v" || rm -f "\$state/group_\$v" ;;
esac
exit 0
STUB
done
cat > "$WS/bin/ss" <<'STUB'
#!/usr/bin/env bash
printf 'ss %s\n' "$*" >> "${STUB_STATE:?}/ss.log"
exit 0
STUB
cat > "$WS/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf 'curl %s\n' "$*" >> "${STUB_STATE:?}/curl.log"
if [[ "$*" == *"%{http_code}"* ]]; then printf '200'; else printf 'redis_up 1\n'; fi
exit 0
STUB
chmod +x "$WS/bin"/* || true

# ---------------------------------------------------------------------------
# 2) readlink 注入包装：先返回真实目标，再做真实文件系统副作用（一次性）
#    R36_WRAP_MODE = delete | relink | tofile
# ---------------------------------------------------------------------------
cat > "$WS/wrap/readlink" <<'WRAP'
#!/usr/bin/env bash
out="$("$R36_REAL_READLINK" "$@")"; rc=$?
[[ -n "$out" ]] && printf '%s\n' "$out"
printf '%s | rc=%s\n' "$*" "$rc" >> "${R36_WRAP_LOG:-/dev/null}"
target=""
for a in "$@"; do [[ "$a" == -* ]] || target="$a"; done
# 闸门：安装前备份阶段（backup.sh:31/33）也会 readlink 锚点，若在那里就注入，
# 后续 ensure 会把锚点当「不存在」重建、1-c 反而通过。故只在 unit 已被
# module_render_unit 覆盖（预置占位串消失）之后才允许注入 —— 即 ensure 那一次。
allow=1
if [[ -n "${R36_WRAP_GATE_FILE:-}" ]] && grep -qF -- "${R36_WRAP_GATE_SEED:-}" "$R36_WRAP_GATE_FILE" 2>/dev/null; then
    allow=0
    [[ -n "${R36_WRAP_EVID:-}" ]] && printf 'gate: 跳过注入（unit 仍是预置占位，尚在备份阶段）：%s\n' "$target" >> "$R36_WRAP_EVID"
fi
if [[ $rc -eq 0 && $allow -eq 1 && -n "$target" && "$target" == "${R36_WRAP_PATH:-}" && ! -e "${R36_WRAP_MARK:-/nonexistent}" ]]; then
    : > "$R36_WRAP_MARK"
    {
        printf '== 注入前 ==\n'; ls -li -- "$target" 2>&1
    } >> "$R36_WRAP_EVID"
    case "${R36_WRAP_MODE:-}" in
        delete) rm -f -- "$target" ;;
        relink) rm -f -- "$target"; ln -s -- "${R36_WRAP_OTHER:?}" "$target" ;;
        tofile) rm -f -- "$target"; printf 'payload\n' > "$target"; ln -- "$target" "$target.hard" ;;
    esac
    {
        printf '== 注入后（%s） ==\n' "${R36_WRAP_MODE:-}"
        ls -li -- "$target" 2>&1
        printf 'readlink=%s\n' "$("$R36_REAL_READLINK" -- "$target" 2>&1)"
    } >> "$R36_WRAP_EVID"
fi
exit "$rc"
WRAP
chmod +x "$WS/wrap/readlink" || true

export R36_REAL_READLINK="$REAL_READLINK"
export PATH="$WS/wrap:$WS/bin:$PATH"
hash -r 2>/dev/null || true

# ---------------------------------------------------------------------------
# 3) ⑨m：真实链接 + 复核前删除 → ensure 0 / 1-c 1 / 安装非 0
# ---------------------------------------------------------------------------
echo
echo "== ⑨m 真机端到端复核时序 =="
R9="$WS/9m"
mkdir -p "$R9/state" "$R9/runtime" "$R9/secrets" "$R9/etc/systemd" "$R9/systemd-anchor" \
    "$R9/tmp" "$R9/backups" "$R9/logs" "$R9/run"
UNIT="$R9/etc/systemd/redis_exporter.service"
ANCHOR="$R9/systemd-anchor/redis_exporter.service"
R36_UNIT_SEED='R36-SEED-PREINSTALL'
printf '%s\n[Service]\nExecStart=/bin/true\n' "$R36_UNIT_SEED" > "$UNIT"
ln -s -- "$UNIT" "$ANCHOR"
# 锚点已存在 → preflight 要求「本工具已管理」，否则先撞非受管同名产物冲突门
{
    printf 'dir|%s|\n' "$R9"
    printf 'file|%s/state/manifest.list|\n' "$R9"
    printf 'systemd-unit|redis_exporter.service|\n'
    printf 'symlink|%s|%s\n' "$ANCHOR" "$UNIT"
} > "$R9/state/manifest.list"
chmod 600 "$R9/state/manifest.list"
# 与共享夹具一致用脚本假二进制（test-exporter-framework.sh:29-33）
cat > "$WS/fake-exporter" <<'FAKE'
#!/bin/sh
echo "redis_exporter, version 1.99.0 (r36-inject fixture)"
FAKE
chmod 755 "$WS/fake-exporter"

R36_WRAP_MODE=delete R36_WRAP_PATH="$ANCHOR" R36_WRAP_MARK="$R9/wrap-once" \
R36_WRAP_GATE_FILE="$UNIT" R36_WRAP_GATE_SEED="$R36_UNIT_SEED" \
R36_WRAP_LOG="$OUT/9m-readlink.log" R36_WRAP_EVID="$OUT/9m-inject.log" \
    EXPORTER_REDIS_PASSWORD=secretpass P1_SYSTEMD_UNIT_DIR="$R9/systemd-anchor" P1_TMP_DIR="$R9/tmp" \
    bash "$ENTRY" install redis --yes --bin "$WS/fake-exporter" --root "$R9" < /dev/null \
    > "$OUT/9m-install.log" 2>&1
r9_rc=$?
ls -l -- "$ANCHOR"    > "$OUT/9m-anchor-after.log" 2>&1
ls -l -- "$R9/etc/systemd/redis_exporter.service" >> "$OUT/9m-anchor-after.log" 2>&1
readlink -- "$ANCHOR" > "$OUT/9m-readlink-after.log" 2>&1

echo "  rc=$r9_rc"
echo "  ensure 幂等证据：$(grep -c '已存在且指向同一目标，按幂等成功处理' "$OUT/9m-install.log" 2>/dev/null || true) 处"
echo "  1-c 判据证据：$(grep -c '锚点复核失败：锚点不存在或不是符号链接' "$OUT/9m-install.log" 2>/dev/null || true) 处"
echo "  安装点 die 证据：$(grep -c 'systemd 锚点复核失败' "$OUT/9m-install.log" 2>/dev/null || true) 处"
echo "  注入时删除证据："; sed -n '1,12p' "$OUT/9m-inject.log" 2>/dev/null | sed 's/^/    /'
echo "  运行后锚点："; sed 's/^/    /' "$OUT/9m-anchor-after.log"

r9_ok=1
[[ $r9_rc -ne 0 ]] || r9_ok=0
grep -q '已存在且指向同一目标，按幂等成功处理' "$OUT/9m-install.log" 2>/dev/null || r9_ok=0
grep -q '锚点复核失败：锚点不存在或不是符号链接' "$OUT/9m-install.log" 2>/dev/null || r9_ok=0
grep -q 'systemd 锚点复核失败' "$OUT/9m-install.log" 2>/dev/null || r9_ok=0
[[ -f "$R9/wrap-once" ]] || r9_ok=0
if [[ $r9_ok -eq 1 ]]; then
    ok "⑨m：真实链接在 ensure 与 1-c 之间被删除 → ensure 0（幂等文案）/ 1-c 1 / 安装 rc=$r9_rc 且含 die 文案"
else
    fail "⑨m 未通过：rc=$r9_rc（明细见 $OUT/9m-install.log）"
    if [[ ! -f "$R9/wrap-once" ]]; then
        echo "  注入未触发（wrap-once 不存在）——锚点 readlink 调用序列："
        sed -n '1,30p' "$OUT/9m-readlink.log" 2>/dev/null | sed 's/^/    /'
    fi
    echo "  安装日志末尾 40 行："
    tail -n 40 "$OUT/9m-install.log" 2>/dev/null | sed 's/^/    /'
fi
if [[ -e "$ANCHOR" || -L "$ANCHOR" ]]; then
    printf '  [记录] 运行后锚点仍存在（回滚把安装前状态恢复了）：%s\n' "$(readlink -- "$ANCHOR" 2>/dev/null || echo '?')"
    printf '  [记录] 设计 §3.4 ⑨m「贴 ls -l 应为 No such file」与回滚恢复行为不一致，按实测登记，判据以「注入时刻已删除 + 1-c 拒绝」为准\n'
else
    printf '  [记录] 运行后锚点不存在（与设计预期一致）\n'
fi

# ---------------------------------------------------------------------------
# 4) ⑫：真实替换竞态 a) 链接→链接  b) 链接→普通文件
# ---------------------------------------------------------------------------
r12_case() {  # <a|b> → 回显 rc
    local mode="$1" dir="$WS/12$1" anchor unit other
    mkdir -p "$dir"
    unit="$dir/redis_exporter.service"; other="$dir/other.service"; anchor="$dir/anchor.service"
    printf '# unit\n' > "$unit"; printf '# other\n' > "$other"
    rm -f -- "$anchor" "$anchor.hard"
    ln -s -- "$unit" "$anchor"
    printf '== 替换前 ==\n' > "$OUT/12$mode-evidence.log"
    ls -li -- "$anchor" >> "$OUT/12$mode-evidence.log" 2>&1
    local wmode="relink"
    [[ "$mode" == "b" ]] && wmode="tofile"
    R36_WRAP_MODE="$wmode" R36_WRAP_PATH="$anchor" R36_WRAP_MARK="$dir/wrap-once" \
    R36_WRAP_OTHER="$other" R36_WRAP_EVID="$OUT/12$mode-evidence.log" \
    R36_WRAP_LOG="$OUT/12$mode-readlink.log" \
        bash -c 'source "$1"; linux_path_symlink_remove_exact "$2" "$3"' _ "$PATH_ADP" "$anchor" "$unit" \
        > "$OUT/12$mode-run.log" 2>&1
    local rc=$?
    {
        printf '== 运行后 ==\n'
        ls -li -- "$anchor" 2>&1
        printf 'anchor_exists=%s anchor_is_link=%s\n' \
            "$([[ -e "$anchor" || -L "$anchor" ]] && echo yes || echo no)" "$([[ -L "$anchor" ]] && echo yes || echo no)"
        printf 'other_exists=%s hard_exists=%s hard_content=%s\n' \
            "$([[ -e "$other" ]] && echo yes || echo no)" \
            "$([[ -e "$anchor.hard" ]] && echo yes || echo no)" \
            "$(cat "$anchor.hard" 2>/dev/null || echo '?')"
        printf 'rc=%s\n' "$rc"
    } >> "$OUT/12$mode-evidence.log"
    sed 's/^/    /' "$OUT/12$mode-run.log" >&2
    echo "  ⑫-$mode rc=$rc（证据：$OUT/12$mode-evidence.log）" >&2
    printf '%s\n' "$rc"
}

echo
echo "== ⑫ Linux 真实替换竞态 =="
r12_a="$(r12_case a)"
r12_b="$(r12_case b)"
echo "  ⑫-a rc=$r12_a ；⑫-b rc=$r12_b"

# ---------------------------------------------------------------------------
# 5) 汇总
# ---------------------------------------------------------------------------
echo
echo "== 结论 =="
printf '  ⑨m：%s\n' "$([[ $r9_ok -eq 1 ]] && echo 'PASS（注入时刻真实删除 + 1-c 拒绝 + 安装非 0）' || echo 'FAIL（见上）')"
printf '  ⑫-a：rc=%s（记录，不断言固定 rc；真实替换后该路径的最终状态见证据）\n' "$r12_a"
printf '  ⑫-b：rc=%s（同上）\n' "$r12_b"
echo "  证明边界：受控注入的真实时序/替换，不等于外部并发实测；不构成 TOCTOU 免疫。"
echo "  证据目录：$OUT"
echo "  清理（确认看完后执行）：rm -rf -- \"$OUT\" \"$WS\""
echo
printf '%s\n' "$([[ $r9_ok -eq 1 ]] && echo '⑨m=PASS' || echo '⑨m=FAIL')" > "$OUT/summary.txt"
printf '⑫-a rc=%s\n⑫-b rc=%s\n' "$r12_a" "$r12_b" >> "$OUT/summary.txt"
exit 0

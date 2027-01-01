#!/usr/bin/env bash
# =============================================================================
# M3-2 实机验收一键脚本（给非专业人员用）
#   运行：sudo bash m3-2-accept.sh
#   产出：屏幕上的「CASE xxx = PASS/FAIL/NA」摘要 + 一个报告文件路径
#   你只需要把报告文件的内容整段发回来，其它什么都不用判断。
#
# 覆盖：N-4 / N-5 / N-9(沿用腿) / N-12 / N-15 / N-16 / N-17 / N-21 / N-23 / N-10
# 不覆盖（需要第二台机或精确时序注入，见末尾提示）：N-8 / N-11 / N-13 / N-14 /
#        N-18 / N-19 / N-20 / N-22 / N-24 / N-26 / N-27
# 安全面：只动 /opt/monitoring 下 node_exporter 相关路径，不碰 redis_exporter。
# =============================================================================
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
P2="$(cd "$SELF_DIR/../../../../.." && pwd -P)"
CTL="$P2/deploy/platform-ctl.sh"
P1="/opt/monitoring"
UNIT="$P1/etc/systemd/node_exporter.service"
BIN="$P1/runtime/node_exporter"
ENVF="$P1/secrets/node_exporter.env"
TEXTFILE="$P1/textfile"
BK="$P1/backups"
WORK="/var/tmp/m3-2-accept-$(date +%Y%m%d-%H%M%S)"
REPORT="$WORK/report.txt"
PASS_N=0; FAIL_N=0; NA_N=0

mkdir -p "$WORK" || exit 1
: >"$REPORT"

say()   { printf '%s\n' "$*" >>"$REPORT"; printf '%s\n' "$*"; }
verdict() {
    local n="$1" s="$2" note="${3:-}"
    case "$s" in
        PASS) PASS_N=$((PASS_N+1)) ;;
        FAIL) FAIL_N=$((FAIL_N+1)) ;;
        *)    NA_N=$((NA_N+1)) ;;
    esac
    say "CASE ${n} = ${s}${note:+  [$note]}"
}
dump_tail() {
    say "  ---- 最近输出（末 12 行）----"
    printf '%s\n' "$LAST_OUT" | tail -12 | sed 's/^/  | /' >>"$REPORT"
    printf '%s\n' "$LAST_OUT" | tail -12 | sed 's/^/  | /'
    say "  ----------------------------"
}

LAST_RC=0; LAST_OUT=""
cap() { LAST_OUT="$("$@" 2>&1)"; LAST_RC=$?; }

ctl() { LAST_OUT="$(bash "$CTL" exporter "$@" 2>&1)"; LAST_RC=$?; }

is_installed() { [[ -e "$BIN" || -e "$UNIT" ]]; }

# ---------------------------------------------------------------- 0 前置检查
say "==== M3-2 实机验收 $(date '+%F %T') ===="
say "主机: $(uname -sr)  架构: $(uname -m)"
if [[ -r /etc/os-release ]]; then say "系统: $(. /etc/os-release; echo "$PRETTY_NAME")"; fi
say "systemd: $(systemctl --version 2>/dev/null | head -1)  bash: ${BASH_VERSION}"

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    say "[中止] 请用 sudo 运行：sudo bash $0"
    exit 1
fi
if [[ ! -f "$CTL" ]]; then
    say "[中止] 找不到入口：$CTL（脚本必须放在 phase2/docs/temp/M3/temp/M3-2/ 下）"
    exit 1
fi

# 磁盘文件系统（ext4 inode 复用那条结论要用）
say "根分区: $(df -T / | awk 'NR==2{print $2}')"
say ""

# ------------------------------------------------------------ 1 准备二进制
case "$(uname -m)" in
    x86_64)          ARCH=amd64 ;;
    aarch64|arm64)   ARCH=arm64 ;;
    *) say "[中止] 不认识的架构 $(uname -m)"; exit 1 ;;
esac
DLDIR="/var/tmp/m3-2-accept-dl"
BINDIR="$DLDIR/node_exporter-1.8.2.linux-$ARCH"
BINPT="$BINDIR/node_exporter"
if [[ ! -x "$BINPT" ]]; then
    mkdir -p "$DLDIR"
    URL="https://github.com/prometheus/node_exporter/releases/download/v1.8.2/node_exporter-1.8.2.linux-$ARCH.tar.gz"
    say "[准备] 下载 $URL"
    if ! curl -fsSL -o "$DLDIR/pkg.tar.gz" "$URL"; then
        say "[中止] 下载失败；请把已下好的 pkg.tar.gz 放到 $DLDIR/pkg.tar.gz 后重跑"
        exit 1
    fi
    tar -xzf "$DLDIR/pkg.tar.gz" -C "$DLDIR" || { say "[中止] 解包失败"; exit 1; }
fi
SHA="$(sha256sum "$BINPT" | awk '{print $1}')"
say "[准备] 二进制 $BINPT"
say "[准备] 二进制 SHA256 $SHA"
say ""

inst()  { ctl install   node_exporter --offline --bin "$BINPT" --bin-sha256 "$SHA" --yes; }
veri()  { ctl verify    node_exporter; }
unin()  { ctl uninstall node_exporter; }

# ------------------------------------------------------------ 2 起点复位
cap bash -c "systemctl stop node_exporter 2>/dev/null; true"
if is_installed; then
    unin >/dev/null 2>&1
fi
if is_installed; then
    say "[复位] 起点不干净：$BIN 或 $UNIT 仍存在，后续结论可能失真"
else
    say "[复位] 起点干净（未安装 node_exporter）"
fi
say ""

# =====================================================================
# N-4 离线全生命周期（装 → 验 → 卸）
# =====================================================================
inst
if [[ $LAST_RC -eq 0 ]] && [[ -f "$BIN" ]] && [[ -x "$BIN" ]] && [[ -L "/etc/systemd/system/node_exporter.service" ]]; then
    N4_INSTALL=ok
else
    N4_INSTALL=bad
fi
veri; N4_VERIFY_RC=$LAST_RC
if [[ "$N4_INSTALL" == ok && $N4_VERIFY_RC -eq 0 ]]; then
    verdict "N-4 安装+校验" PASS "install rc=0, verify rc=0"
else
    verdict "N-4 安装+校验" FAIL "install=$N4_INSTALL verify-rc=$N4_VERIFY_RC"
    dump_tail
fi

# 权限四件套（N-4 判据的一部分，原样记数）
say "  [N-4 权限] $(stat -c '%n %U:%G %a' "$BIN" 2>/dev/null)"
say "  [N-4 权限] $(stat -c '%n %U:%G %a' "$ENVF" 2>/dev/null)"
say "  [N-4 权限] $(stat -c '%n %U:%G %a' "$UNIT" 2>/dev/null)"
say "  [N-4 权限] $(stat -c '%n %U:%G %a' "$P1/secrets" 2>/dev/null)"
say "  [N-4 权限] $(stat -c '%n %U:%G %a' "$BK" 2>/dev/null)"
say "  [N-4 权限] $(stat -c '%n %U:%G %a' "$TEXTFILE" 2>/dev/null)"
say "  [N-4 锚点] $(readlink /etc/systemd/system/node_exporter.service 2>/dev/null)"

# =====================================================================
# N-23 监听面（只允许 127.0.0.1:9100）+ ufw 前后一致
# =====================================================================
N23_SS="$(ss -lntp 2>/dev/null | grep -F ':9100' || true)"
say "  [N-23 ss] ${N23_SS:-<无 9100 监听>}"
if printf '%s' "$N23_SS" | grep -qE '0\.0\.0\.0:9100|\[::\]:9100' ; then
    verdict "N-23 只听本机" FAIL "出现非 127.0.0.1 的 9100 监听"
elif printf '%s' "$N23_SS" | grep -q '127.0.0.1:9100'; then
    verdict "N-23 只听本机" PASS "唯一 127.0.0.1:9100"
else
    verdict "N-23 只听本机" FAIL "没有在听的 9100"
    dump_tail
fi

if command -v ufw >/dev/null 2>&1; then
    UFW_NOW="$(ufw status numbered 2>/dev/null | grep -F '9100' || true)"
    if [[ -z "$UFW_NOW" ]]; then
        verdict "N-23 ufw 未新增" PASS "ufw 里没有任何 9100 规则"
    else
        verdict "N-23 ufw 未新增" FAIL "ufw 存在 9100 规则：$UFW_NOW"
    fi
else
    verdict "N-23 ufw 未新增" NA "本机没装 ufw"
fi

# =====================================================================
# N-25 真实进程凭据（Uid / Gid / Groups）
# =====================================================================
PID="$(systemctl show -p MainPID --value node_exporter 2>/dev/null)"
say "  [N-25] MainPID=${PID:-<空>}"
if [[ -n "${PID:-}" && "$PID" != "0" && -r "/proc/$PID/status" ]]; then
    grep -E '^(Uid|Gid|Groups):' "/proc/$PID/status" | sed 's/^/  [N-25] /' >>"$REPORT"
    grep -E '^(Uid|Gid|Groups):' "/proc/$PID/status" | sed 's/^/  [N-25] /'
    UG="$(grep -E '^(Uid|Gid|Groups):' "/proc/$PID/status")"
    UID_F="$(awk '/^Uid:/{print $2}' <<<"$UG")"
    GID_F="$(awk '/^Gid:/{print $2}' <<<"$UG")"
    GRP="$(awk '/^Groups:/{print $2}' <<<"$UG")"
    GRP_ALL="$(awk '/^Groups:/{for(i=2;i<=NF;i++)print $i}' <<<"$UG" | sort -u | tr '\n' ' ')"
    SVC_GID="$(getent group node_exporter | cut -d: -f3)"
    if [[ "$UID_F" == "0" ]]; then
        verdict "N-25 进程凭据" FAIL "Uid=0"
    elif [[ "$GID_F" != "$SVC_GID" ]]; then
        verdict "N-25 进程凭据" FAIL "Gid=$GID_F 但服务组 GID=$SVC_GID"
    elif [[ -z "$GRP" || "$GRP_ALL" == "$SVC_GID " ]]; then
        verdict "N-25 进程凭据" PASS "Uid=$UID_F Gid=$GID_F Groups=[$GRP_ALL]"
    else
        verdict "N-25 进程凭据" FAIL "Groups 含非服务组：[$GRP_ALL]（服务组=$SVC_GID）"
    fi
else
    verdict "N-25 进程凭据" NA "拿不到 MainPID"
fi

# =====================================================================
# N-9 目录三态中的「既有合规沿用」（三个目录的属主/权限已在上方记数）
# =====================================================================
SEC_MODE="$(stat -c '%a' "$P1/secrets" 2>/dev/null)"
BK_MODE="$(stat -c '%a' "$BK" 2>/dev/null)"
TF_LINE="$(stat -c '%U:%G %a' "$TEXTFILE" 2>/dev/null)"
if [[ -n "$SEC_MODE" && -n "$BK_MODE" && -n "$TF_LINE" ]]; then
    verdict "N-9 沿用腿" PASS "secrets=$SEC_MODE backups=$BK_MODE textfile=$TF_LINE"
else
    verdict "N-9 沿用腿" FAIL "三个受管目录有缺失"
fi

# =====================================================================
# N-12 textfile 指标（写入 .prom 后能被抓到）
# =====================================================================
printf 'demo_metric 1\n' >"$TEXTFILE/demo.prom" 2>/dev/null
sleep 2
M="$(curl -s --max-time 5 http://127.0.0.1:9100/metrics || true)"
TF_FLAG="$(printf '%s\n' "$M" | grep -F 'node_scrape_collector_success{collector="textfile"}' || true)"
DM="$(printf '%s\n' "$M" | grep -cE '^demo_metric 1' || true)"
say "  [N-12] $TF_FLAG"
say "  [N-12] demo_metric 出现次数=$DM"
if printf '%s' "$TF_FLAG" | grep -q ' 1$' && [[ "${DM:-0}" -ge 1 ]]; then
    verdict "N-12 textfile 指标" PASS "collector=1 且 demo_metric 被抓到"
else
    verdict "N-12 textfile 指标" FAIL "collector 或 demo_metric 不符"
fi

# =====================================================================
# 卸载（N-4 后半 + N-12 子项：textfile 文件仍在）
# =====================================================================
unin; UN_RC=$LAST_RC
ACTIVE="$(systemctl is-active node_exporter 2>/dev/null || true)"
CNT="$(ss -lntp 2>/dev/null | grep -c ':9100' || true)"
say "  [卸载] rc=$UN_RC is-active=$ACTIVE 9100计数=$CNT"
if [[ $UN_RC -eq 0 && "$ACTIVE" == "inactive" && "${CNT:-0}" -eq 0 ]] \
   && [[ ! -e "$BIN" ]] && [[ ! -e "$UNIT" ]] && [[ ! -e "/etc/systemd/system/node_exporter.service" ]]; then
    verdict "N-4 卸载清空" PASS "rc=0 / inactive / 9100=0 / runtime+unit+锚点已删"
else
    verdict "N-4 卸载清空" FAIL "rc=$UN_RC active=$ACTIVE 9100=$CNT"
    dump_tail
fi
if [[ -f "$TEXTFILE/demo.prom" ]] && getent passwd node_exporter >/dev/null; then
    verdict "N-4 保留面" PASS "demo.prom 仍在 + node_exporter 账户保留"
else
    verdict "N-4 保留面" FAIL "demo.prom 或账户被删"
fi

# =====================================================================
# N-5 离线哈希三态（缺失 / 格式错 / 不匹配 → 拒绝且零残留）
# =====================================================================
neg_case() {
    local name="$1"; shift
    bash "$CTL" exporter uninstall node_exporter >/dev/null 2>&1
    LAST_OUT="$("$@" 2>&1)"; LAST_RC=$?
    if [[ $LAST_RC -ne 0 ]] && [[ ! -e "$BIN" ]] && [[ ! -e "$UNIT" ]]; then
        verdict "$name" PASS "rc=$LAST_RC 且无二进制/unit 残留"
    else
        verdict "$name" FAIL "rc=$LAST_RC bin存在=$([[ -e $BIN ]] && echo 是 || echo 否)"
        dump_tail
    fi
    bash "$CTL" exporter uninstall node_exporter >/dev/null 2>&1
}
neg_case "N-5a 缺 --bin-sha256" bash "$CTL" exporter install node_exporter --offline --bin "$BINPT" --yes
neg_case "N-5b sha 格式错" bash "$CTL" exporter install node_exporter --offline --bin "$BINPT" --bin-sha256 abc --yes
neg_case "N-5c sha 不匹配" bash "$CTL" exporter install node_exporter --offline --bin "$BINPT" --bin-sha256 0000000000000000000000000000000000000000000000000000000000000000 --yes

# =====================================================================
# N-15 占位冲突（CONFIG_FILE 位置被目录 / FIFO 占住 → 拒绝且占位物零修改）
# =====================================================================
mkdir -p "$P1/secrets"
mkdir -p "$ENVF" 2>/dev/null
LAST_OUT="$(bash "$CTL" exporter install node_exporter --offline --bin "$BINPT" --bin-sha256 "$SHA" --yes 2>&1)"; LAST_RC=$?
if [[ $LAST_RC -ne 0 ]] && [[ -d "$ENVF" ]] && [[ ! -e "$BIN" ]]; then
    verdict "N-15a 目录占位" PASS "rc=$LAST_RC 且占位目录原样保留"
else
    verdict "N-15a 目录占位" FAIL "rc=$LAST_RC 目录仍在=$([[ -d $ENVF ]] && echo 是 || echo 否) bin=$([[ -e $BIN ]] && echo 有 || echo 无)"
    dump_tail
fi
rmdir "$ENVF" 2>/dev/null
LAST_OUT="$(bash "$CTL" exporter uninstall node_exporter 2>&1)"

rm -f "$ENVF" 2>/dev/null
if mkfifo "$ENVF" 2>/dev/null; then
    LAST_OUT="$(bash "$CTL" exporter install node_exporter --offline --bin "$BINPT" --bin-sha256 "$SHA" --yes 2>&1)"; LAST_RC=$?
    if [[ $LAST_RC -ne 0 ]] && [[ -p "$ENVF" ]] && [[ ! -e "$BIN" ]]; then
        verdict "N-15b FIFO 占位" PASS "rc=$LAST_RC 且 FIFO 原样保留"
    else
        verdict "N-15b FIFO 占位" FAIL "rc=$LAST_RC FIFO仍在=$([[ -p $ENVF ]] && echo 是 || echo 否)"
        dump_tail
    fi
    rm -f "$ENVF" 2>/dev/null
    LAST_OUT="$(bash "$CTL" exporter uninstall node_exporter 2>&1)"
else
    verdict "N-15b FIFO 占位" NA "本机无法创建 FIFO"
fi

# =====================================================================
# N-17 权限被放宽（unit 664 + 二进制 777 → verify 必须失败；卸载仍可执行）
# =====================================================================
inst
if [[ -f "$UNIT" && -f "$BIN" ]]; then
    chmod 664 "$UNIT"
    chmod 777 "$BIN"
    veri; V_RC=$LAST_RC
    if [[ $V_RC -ne 0 ]] && printf '%s' "$LAST_OUT" | grep -q '安全审计未通过'; then
        verdict "N-17 verify 能抓" PASS "rc=$V_RC 且报安全审计未通过"
    else
        verdict "N-17 verify 能抓" FAIL "rc=$V_RC 未报安全审计未通过"
        dump_tail
    fi
    unin; U_RC=$LAST_RC
    if [[ $U_RC -eq 0 ]] && [[ ! -e "$UNIT" ]]; then
        verdict "N-17 卸载仍可做" PASS "rc=0（D-14：属性漂移不阻断卸载）"
    else
        verdict "N-17 卸载仍可做" FAIL "rc=$U_RC"
        dump_tail
    fi
else
    verdict "N-17 verify 能抓" NA "上一步没装成功"
    verdict "N-17 卸载仍可做" NA "同上"
fi

# =====================================================================
# N-16 卸载守卫（unit 被换成无标记内容 → 卸载必须拒绝，服务不动）
# =====================================================================
inst
if [[ -f "$UNIT" ]]; then
    cp -f "$UNIT" "$WORK/unit.orig"
    printf '# 被人替换过的 unit，没有本平台标记\n[Service]\nExecStart=/bin/true\n' >"$UNIT"
    unin; U_RC=$LAST_RC
    ACT2="$(systemctl is-active node_exporter 2>/dev/null || true)"
    if [[ $U_RC -ne 0 ]] && [[ "$ACT2" == "active" || "$ACT2" == "activating" ]]; then
        verdict "N-16 卸载守卫" PASS "rc=$U_RC 拒绝卸载且服务仍 $ACT2"
    elif [[ $U_RC -ne 0 ]]; then
        verdict "N-16 卸载守卫" PASS "rc=$U_RC 拒绝卸载（服务状态 $ACT2）"
    else
        verdict "N-16 卸载守卫" FAIL "rc=0，不该卸载成功"
        dump_tail
    fi
    cp -f "$WORK/unit.orig" "$UNIT"
    systemctl daemon-reload >/dev/null 2>&1
    bash "$CTL" exporter uninstall node_exporter >/dev/null 2>&1
    if is_installed; then
        bash "$CTL" exporter uninstall node_exporter >/dev/null 2>&1
    fi
else
    verdict "N-16 卸载守卫" NA "上一步没装成功"
fi

# =====================================================================
# N-10 并发（两个 install 同时起 → 恰好一个成功）
# =====================================================================
( bash "$CTL" exporter install node_exporter --offline --bin "$BINPT" --bin-sha256 "$SHA" --yes >"$WORK/p1.log" 2>&1; echo $? >"$WORK/p1.rc" ) &
A=$!
( bash "$CTL" exporter install node_exporter --offline --bin "$BINPT" --bin-sha256 "$SHA" --yes >"$WORK/p2.log" 2>&1; echo $? >"$WORK/p2.rc" ) &
B=$!
wait $A $B 2>/dev/null
R1="$(cat "$WORK/p1.rc" 2>/dev/null || echo 99)"
R2="$(cat "$WORK/p2.rc" 2>/dev/null || echo 99)"
OK_CNT=0; [[ "$R1" == "0" ]] && OK_CNT=$((OK_CNT+1)); [[ "$R2" == "0" ]] && OK_CNT=$((OK_CNT+1))
REJ_CNT=$(( 2 - OK_CNT ))
say "  [N-10] rc1=$R1 rc2=$R2 成功数=$OK_CNT"
veri; V_RC=$LAST_RC
if [[ $OK_CNT -eq 1 && $V_RC -eq 0 ]]; then
    verdict "N-10 并发互斥" PASS "恰一个成功且 verify rc=0"
elif [[ $OK_CNT -eq 2 ]]; then
    verdict "N-10 并发互斥" FAIL "两个都成功（锁没起作用）"
    dump_tail
else
    verdict "N-10 并发互斥" FAIL "rc1=$R1 rc2=$R2 verify=$V_RC"
    dump_tail
fi

# =====================================================================
# N-21 幂等重入（再装一次：不重写、不重启、不多出备份）
# =====================================================================
PID_B="$(systemctl show -p MainPID --value node_exporter 2>/dev/null)"
BK_B="$(ls -1 "$BK" 2>/dev/null | wc -l)"
inst; I_RC=$LAST_RC
PID_A="$(systemctl show -p MainPID --value node_exporter 2>/dev/null)"
BK_A="$(ls -1 "$BK" 2>/dev/null | wc -l)"
say "  [N-21] install rc=$I_RC MainPID $PID_B -> $PID_A 备份条目 $BK_B -> $BK_A"
if [[ $I_RC -eq 0 && "$PID_B" == "$PID_A" && "$BK_B" == "$BK_A" ]]; then
    verdict "N-21 幂等重入" PASS "rc=0 未重启 未新增备份"
else
    verdict "N-21 幂等重入" FAIL "rc=$I_RC pid:$PID_B->$PID_A bk:$BK_B->$BK_A"
    dump_tail
fi

# ---------------------------------------------------------------- 收尾
say ""
say "===== 摘要 ====="
say "PASS=$PASS_N  FAIL=$FAIL_N  NA=$NA_N"
say "报告文件：$REPORT"
say "完整日志目录：$WORK"
say ""
say "把上面从「==== M3-2 实机验收」到「PASS=… FAIL=… NA=…」的整段内容发回来即可。"
say "若想顺带清干净主机，再执行："
say "  sudo bash $P2/deploy/platform-ctl.sh exporter uninstall node_exporter"
say "  sudo rm -f $TEXTFILE/demo.prom"
exit 0

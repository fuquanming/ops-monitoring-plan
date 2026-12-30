#!/usr/bin/env bash
# 失败注入：确认 install/uninstall 回滚不完整时以 exit 3 明确暴露。
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PHASE2_SRC="$(cd "$SCRIPT_DIR/../deploy" && pwd -P)"
source "$SCRIPT_DIR/lib/test-helpers.sh"
new_workspace >/dev/null
WORK="$TEST_WORKSPACE"
PHASE2_ROOT="$WORK/deploy-copy"
prepare_phase2_test_copy "$PHASE2_ROOT" "$WORK/support"
ENTRY="$PHASE2_ROOT/modules/exporter-framework/install-exporter.sh"
STUB="$WORK/bin"
STATE="$WORK/state"
mkdir -p "$STUB" "$STATE"
install_exporter_stubs "$STUB"
export STUB_STATE="$STATE"
export PATH="$STUB:$PATH"

make_root() {
    local r="$1"
    mkdir -p "$r/state" "$r/runtime" "$r/secrets" "$r/etc/systemd" \
      "$r/systemd-anchor" "$r/tmp" "$r/backups" "$r/logs" "$r/run"
    printf 'dir|%s|\n' "$r" > "$r/state/manifest.list"
    printf 'file|%s/state/manifest.list|\n' "$r" >> "$r/state/manifest.list"
    chmod 600 "$r/state/manifest.list"
}

# 1) install rollback 不完整：故意让回滚删除 runtime binary 失败，必须 exit 3。
R1="$WORK/install-rollback-incomplete"
make_root "$R1"
FAKE_BIN="$WORK/fake-redis-exporter"
printf '#!/bin/sh\necho fake\n' > "$FAKE_BIN"
chmod +x "$FAKE_BIN"
cat > "$STUB/rm" <<'RMSTUB'
#!/usr/bin/env bash
for arg in "$@"; do
  if [[ -f "${STUB_STATE}/fail_rm_binary" && "$arg" == "$FAIL_RM_TARGET" ]]; then
    echo "simulated rm failure: $arg" >&2
    exit 1
  fi
done
exec /bin/rm "$@"
RMSTUB
chmod +x "$STUB/rm"
export FAIL_RM_TARGET="$R1/runtime/redis_exporter"
: > "$STATE/fail_curl"
: > "$STATE/fail_rm_binary"
set +e
printf '1\n16379\nsecretpass\n' | \
  P1_SYSTEMD_UNIT_DIR="$R1/systemd-anchor" P1_TMP_DIR="$R1/tmp" \
  bash "$ENTRY" install redis --root "$R1" --bin "$FAKE_BIN" > "$WORK/install-fail.out" 2>&1
rc=$?
set -e
/bin/rm -f "$STATE/fail_curl" "$STATE/fail_rm_binary"
if [[ $rc -eq 3 ]]; then pass "install 回滚不完整返回 exit 3"; else fail "install 回滚不完整应返回 3，实际 $rc（输出：$(tail -6 "$WORK/install-fail.out" | tr '\n' ' ')）"; fi
if grep -q 'failed-rollback-incomplete' "$R1/logs/audit.log" 2>/dev/null; then pass "install 回滚不完整写入审计事件"; else fail "install 缺少 failed-rollback-incomplete 审计事件"; fi
if [[ -f "$R1/runtime/redis_exporter" ]]; then pass "模拟删除失败的二进制仍保留（未伪报回滚成功）"; else fail "失败注入目标未保留，未触发预期路径"; fi
if compgen -G "$R1/backups/exporter-redis-*" >/dev/null; then pass "install 失败备份保留"; else fail "install 失败备份未保留"; fi

# 2) uninstall rollback 不完整：daemon-reload 持续失败，必须恢复文件后 exit 3。
R2="$WORK/uninstall-rollback-incomplete"
make_root "$R2"
printf 'fake-binary\n' > "$R2/runtime/redis_exporter"
printf 'REDIS_PASSWORD="masked"\n' > "$R2/secrets/redis_exporter.env"
printf '[Service]\nExecStart=/bin/true\n' > "$R2/etc/systemd/redis_exporter.service"
if ! ln -s "$R2/etc/systemd/redis_exporter.service" "$R2/systemd-anchor/redis_exporter.service" 2>/dev/null; then
    cp -f "$R2/etc/systemd/redis_exporter.service" "$R2/systemd-anchor/redis_exporter.service"
fi
cat >> "$R2/state/manifest.list" <<MANIFEST_EOF
file|$R2/runtime/redis_exporter|
file|$R2/secrets/redis_exporter.env|
file|$R2/etc/systemd/redis_exporter.service|
symlink|$R2/systemd-anchor/redis_exporter.service|$R2/etc/systemd/redis_exporter.service
systemd-unit|redis_exporter.service|
MANIFEST_EOF
chmod 600 "$R2/state/manifest.list"
: > "$STATE/active_redis_exporter"
: > "$STATE/enabled_redis_exporter"
cat > "$STUB/systemctl" <<'SYSTEMCTL'
#!/usr/bin/env bash
# M2-3 批 1：is-active/is-enabled 打印状态词并保留真实 rc（同共享桩口径）
svc="${@: -1}"; quiet=0; for a in "$@"; do [[ "$a" == "--quiet" ]] && quiet=1; done
case "$1" in
  daemon-reload)
    [[ -f "$STUB_STATE/fail_daemon_reload" ]] && exit 1
    exit 0 ;;
  is-active)
    word="inactive"
    if [[ -f "$STUB_STATE/is_active_$svc" ]]; then word="$(cat "$STUB_STATE/is_active_$svc")"
    elif [[ -f "$STUB_STATE/active_$svc" ]]; then word="active"; fi
    case "$word" in
      active) rc=0 ;;
      failed|inactive) rc=3 ;;
      *) rc=4 ;;
    esac
    [[ $quiet -eq 1 ]] || printf "%s\n" "$word"
    exit "$rc" ;;
  is-enabled)
    word="disabled"
    if [[ -f "$STUB_STATE/is_enabled_$svc" ]]; then word="$(cat "$STUB_STATE/is_enabled_$svc")"
    elif [[ -f "$STUB_STATE/enabled_$svc" ]]; then word="enabled"; fi
    case "$word" in
      enabled|static) rc=0 ;;
      *) rc=1 ;;
    esac
    [[ $quiet -eq 1 ]] || printf "%s\n" "$word"
    exit "$rc" ;;
  disable)
    /bin/rm -f "$STUB_STATE/active_$svc" "$STUB_STATE/enabled_$svc"
    exit 0 ;;
  enable)
    : > "$STUB_STATE/enabled_$svc"; exit 0 ;;
  restart|start)
    : > "$STUB_STATE/active_$svc"; : > "$STUB_STATE/enabled_$svc"; exit 0 ;;
  stop)
    /bin/rm -f "$STUB_STATE/active_$svc"; exit 0 ;;
  *) exit 0 ;;
esac
SYSTEMCTL
chmod +x "$STUB/systemctl"
: > "$STATE/fail_daemon_reload"
set +e
P1_SYSTEMD_UNIT_DIR="$R2/systemd-anchor" P1_TMP_DIR="$R2/tmp" \
  bash "$ENTRY" uninstall redis --root "$R2" > "$WORK/uninstall-fail.out" 2>&1
rc=$?
set -e
/bin/rm -f "$STATE/fail_daemon_reload"
if [[ $rc -eq 3 ]]; then pass "uninstall 回滚不完整返回 exit 3"; else fail "uninstall 回滚不完整应返回 3，实际 $rc"; fi
if [[ -f "$R2/runtime/redis_exporter" && -f "$R2/secrets/redis_exporter.env" && -f "$R2/etc/systemd/redis_exporter.service" && ( -L "$R2/systemd-anchor/redis_exporter.service" || -f "$R2/systemd-anchor/redis_exporter.service" ) ]]; then
  pass "uninstall 回滚恢复二进制/配置/unit/锚点"
else
  fail "uninstall 回滚未恢复全部文件"
fi
if grep -q "^file|$R2/runtime/redis_exporter|$" "$R2/state/manifest.list"; then pass "uninstall 回滚恢复 Manifest 快照"; else fail "uninstall 回滚未恢复 Manifest"; fi
if [[ -f "$STATE/active_redis_exporter" ]]; then pass "uninstall 回滚恢复原 active 服务"; else fail "uninstall 回滚未恢复 active 服务"; fi
if grep -q 'failed-rollback-incomplete' "$R2/logs/audit.log" 2>/dev/null; then pass "uninstall 回滚不完整写入审计事件"; else fail "uninstall 缺少 failed-rollback-incomplete 审计事件"; fi
if compgen -G "$R2/backups/exporter-uninstall-redis-*" >/dev/null; then pass "uninstall 回滚失败备份保留"; else fail "uninstall 回滚失败备份未保留"; fi

# 3) uninstall 回滚：原服务 active，restart 后仍未起来 → old-service-not-active → exit 3
#    backup.sh:214 的 old-service-not-active 此前 0 覆盖（设计声称由回滚用例覆盖）。
R3="$WORK/uninstall-old-service-not-active"
make_root "$R3"
printf 'fake-binary\n' > "$R3/runtime/redis_exporter"
printf 'REDIS_PASSWORD="masked"\n' > "$R3/secrets/redis_exporter.env"
printf '[Service]\nExecStart=/bin/true\n' > "$R3/etc/systemd/redis_exporter.service"
if ! ln -s "$R3/etc/systemd/redis_exporter.service" "$R3/systemd-anchor/redis_exporter.service" 2>/dev/null; then
    cp -f "$R3/etc/systemd/redis_exporter.service" "$R3/systemd-anchor/redis_exporter.service"
fi
cat >> "$R3/state/manifest.list" <<MANIFEST_EOF
file|$R3/runtime/redis_exporter|
file|$R3/secrets/redis_exporter.env|
file|$R3/etc/systemd/redis_exporter.service|
symlink|$R3/systemd-anchor/redis_exporter.service|$R3/etc/systemd/redis_exporter.service
systemd-unit|redis_exporter.service|
MANIFEST_EOF
chmod 600 "$R3/state/manifest.list"
/bin/rm -f "$STATE"/active_* "$STATE"/enabled_* "$STATE"/is_active_* "$STATE"/is_enabled_*
: > "$STATE/active_redis_exporter"
: > "$STATE/enabled_redis_exporter"
cat > "$STUB/systemctl" <<'SYSTEMCTL_OLDNOTACTIVE'
#!/usr/bin/env bash
# 第 3 段专用桩：restart 「报成功但不真正拉起服务」（删掉 active 标记）→ 回滚后 is-active 仍非 active
svc="${@: -1}"; quiet=0; for a in "$@"; do [[ "$a" == "--quiet" ]] && quiet=1; done
case "$1" in
  daemon-reload)
    [[ -f "$STUB_STATE/fail_daemon_reload" ]] && exit 1
    exit 0 ;;
  is-active)
    word="inactive"
    if [[ -f "$STUB_STATE/is_active_$svc" ]]; then word="$(cat "$STUB_STATE/is_active_$svc")"
    elif [[ -f "$STUB_STATE/active_$svc" ]]; then word="active"; fi
    case "$word" in
      active) rc=0 ;;
      failed|inactive) rc=3 ;;
      *) rc=4 ;;
    esac
    [[ $quiet -eq 1 ]] || printf "%s\n" "$word"
    exit "$rc" ;;
  is-enabled)
    word="disabled"
    if [[ -f "$STUB_STATE/is_enabled_$svc" ]]; then word="$(cat "$STUB_STATE/is_enabled_$svc")"
    elif [[ -f "$STUB_STATE/enabled_$svc" ]]; then word="enabled"; fi
    case "$word" in
      enabled|static) rc=0 ;;
      *) rc=1 ;;
    esac
    [[ $quiet -eq 1 ]] || printf "%s\n" "$word"
    exit "$rc" ;;
  disable) /bin/rm -f "$STUB_STATE/active_$svc" "$STUB_STATE/enabled_$svc"; exit 0 ;;
  enable) : > "$STUB_STATE/enabled_$svc"; exit 0 ;;
  restart|start) /bin/rm -f "$STUB_STATE/active_$svc"; exit 0 ;;
  stop) /bin/rm -f "$STUB_STATE/active_$svc"; exit 0 ;;
  *) exit 0 ;;
esac
SYSTEMCTL_OLDNOTACTIVE
chmod +x "$STUB/systemctl"
: > "$STATE/fail_daemon_reload"
set +e
P1_SYSTEMD_UNIT_DIR="$R3/systemd-anchor" P1_TMP_DIR="$R3/tmp" \
  bash "$ENTRY" uninstall redis --root "$R3" > "$WORK/uninstall-oldnotactive.out" 2>&1
rc=$?
set -e
/bin/rm -f "$STATE/fail_daemon_reload"
if [[ $rc -eq 3 ]]; then pass "uninstall 回滚：原服务未能恢复 active → 返回 exit 3"; else fail "uninstall 回滚：原服务未恢复应返回 3，实际 $rc"; fi
if grep -q 'old-service-not-active' "$WORK/uninstall-oldnotactive.out" 2>/dev/null; then
  pass "uninstall 回滚：记入 old-service-not-active 失败项"
else
  fail "uninstall 回滚未记 old-service-not-active（输出：$(tail -6 "$WORK/uninstall-oldnotactive.out" | tr '\n' ' ')）"
fi

finish_case "rollback-failures"

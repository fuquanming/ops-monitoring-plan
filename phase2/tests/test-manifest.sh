#!/usr/bin/env bash
# Manifest 安全校验测试：混合 Manifest 卸载、根目录记录兼容、损坏/越界 fail-closed、缺失函数 fail-fast
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/lib/test-helpers.sh"

new_workspace >/dev/null
WORK="$TEST_WORKSPACE"
COPY="$WORK/deploy-copy"
prepare_phase2_test_copy "$COPY" "$WORK/support"
ENTRY="$COPY/modules/exporter-framework/install-exporter.sh"
STUB="$WORK/bin"
STATE="$WORK/state"
mkdir -p "$STUB" "$STATE"
install_exporter_stubs "$STUB"
export STUB_STATE="$STATE"
export PATH="$STUB:$PATH"

make_root() {
    local r="$1"
    mkdir -p "$r/state" "$r/runtime" "$r/secrets" "$r/etc/systemd" \
        "$r/systemd-anchor" "$r/tmp" "$r/backups" "$r/logs" "$r/run" \
        "$r/other-module-dir"
    printf 'dir|%s|\n' "$r" > "$r/state/manifest.list"
    chmod 600 "$r/state/manifest.list"
}

make_anchor() {
    local unit="$1" anchor="$2"
    if ! ln -s "$unit" "$anchor" 2>/dev/null; then
        cp -f "$unit" "$anchor"
    fi
}

run_uninstall() {
    local root="$1"
    env P1_SYSTEMD_UNIT_DIR="$root/systemd-anchor" P1_TMP_DIR="$root/tmp" \
        bash "$ENTRY" uninstall redis --root "$root" --yes 2>&1
}

FAKE_BIN="$WORK/fake-redis-exporter"
printf '#!/bin/sh\necho fake\n' > "$FAKE_BIN"; chmod +x "$FAKE_BIN" 2>/dev/null || true

echo "== 全新根目录 install → uninstall 闭环（根记录自动写入） =="
RF="$WORK/fresh-root"
rm -f "$STATE"/active_* "$STATE"/enabled_* "$STATE"/user_* "$STATE"/group_*
mkdir -p "$RF/systemd-anchor" "$RF/tmp"
out="$(env EXPORTER_REDIS_PASSWORD=secretpass P1_SYSTEMD_UNIT_DIR="$RF/systemd-anchor" P1_TMP_DIR="$RF/tmp" \
    bash "$ENTRY" install redis --yes --bin "$FAKE_BIN" --root "$RF" < /dev/null 2>&1)"; rc=$?
if [[ $rc -eq 0 ]]; then pass "全新根目录非交互安装返回 0"; else fail "全新根目录安装失败（rc=$rc）：$(printf '%s' "$out" | tail -4 | tr '\n' ' ')"; fi
if grep -qxF "dir|$RF|" "$RF/state/manifest.list" 2>/dev/null; then pass "全新根目录安装自动写入 dir|P1_ROOT| 根记录"; else fail "全新根目录安装缺少根记录"; fi
out="$(run_uninstall "$RF")"; rc=$?
if [[ $rc -eq 0 && ! -e "$RF/runtime/redis_exporter" && ! -e "$RF/secrets/redis_exporter.env" && ! -e "$RF/etc/systemd/redis_exporter.service" ]]; then
    pass "全新根目录安装后卸载成功（不再因缺根记录失败）"
else
    fail "全新根目录卸载失败（rc=$rc）：$(printf '%s' "$out" | tail -4 | tr '\n' ' ')"
fi

echo "== 混合 Manifest：只删本模块记录，保留其他模块合法记录 =="
R="$WORK/mixed-root"
make_root "$R"
printf 'binary\n' > "$R/runtime/redis_exporter"
printf 'secret=masked\n' > "$R/secrets/redis_exporter.env"
printf '[Service]\n' > "$R/etc/systemd/redis_exporter.service"
make_anchor "$R/etc/systemd/redis_exporter.service" "$R/systemd-anchor/redis_exporter.service"
printf 'other-file\n' > "$R/etc/other-file"
# 其他模块根外 symlink 锚点（链接路径在 $P1_ROOT 外、目标在根内）：合法且不得被误拒/误删
printf 'other-target\n' > "$R/etc/other-target"
cat > "$R/state/manifest.list" <<EOF
dir|$R|
dir|$R/runtime|
dir|$R/secrets|
dir|$R/etc|
dir|$R/etc/systemd|
dir|$R/other-module-dir|
file|$R/runtime/redis_exporter|
file|$R/secrets/redis_exporter.env|
file|$R/etc/systemd/redis_exporter.service|
file|$R/etc/other-file|
file|$R/etc/other-target|
symlink|$R/systemd-anchor/redis_exporter.service|$R/etc/systemd/redis_exporter.service
symlink|$WORK/external-systemd/node_exporter.service|$R/etc/other-target
systemd-unit|redis_exporter.service|
systemd-unit|node_exporter.service|
user|redis_exporter|
group|redis_exporter|
ufw|allow from 192.168.1.3 to any port 9091 proto tcp|
iptables|nat POSTROUTING -s 172.31.240.0/24 -d 172.31.240.0/24 -j ACCEPT|
docker-image|prom/prometheus:v2.53.1|
docker-network|monitoring|created
cron|monitoring-cert-expiry|
EOF
chmod 600 "$R/state/manifest.list"
out="$(run_uninstall "$R")"; rc=$?
if [[ $rc -eq 0 ]]; then pass "混合 Manifest 卸载返回 0"; else fail "混合 Manifest 卸载失败（rc=$rc）：$(printf '%s' "$out" | tail -4 | tr '\n' ' ')"; fi
if [[ ! -e "$R/runtime/redis_exporter" && ! -e "$R/secrets/redis_exporter.env" && ! -e "$R/etc/systemd/redis_exporter.service" && ! -e "$R/systemd-anchor/redis_exporter.service" ]]; then
    pass "本模块文件/unit/锚点已删除"
else
    fail "本模块产物残留"
fi
for keep in '^ufw|' '^iptables|' '^docker-image|' '^docker-network|' '^cron|' '^systemd-unit|node_exporter.service|' "^file|$R/etc/other-file|" "^symlink|$WORK/external-systemd/node_exporter.service|$R/etc/other-target$"; do
    if grep -qE "$keep" "$R/state/manifest.list"; then pass "保留其他模块记录：$keep"; else fail "误删其他模块记录：$keep"; fi
done
if ! grep -q 'redis' "$R/state/manifest.list"; then pass "本模块 Manifest 记录已移除"; else fail "本模块 Manifest 记录残留"; fi

echo "== 根目录 Manifest 兼容（正/负向） =="
R2="$WORK/root-missing"
make_root "$R2"
# 覆盖为“没有根目录记录”的清单（只保留一条 file 记录）
printf 'file|%s/runtime/redis_exporter|\n' "$R2" > "$R2/state/manifest.list"
chmod 600 "$R2/state/manifest.list"
out="$(run_uninstall "$R2")"; rc=$?
if [[ $rc -ne 0 && "$out" == *"根目录记录"* ]]; then pass "缺少根目录记录 fail-closed"; else fail "缺少根目录记录未被拒绝（rc=$rc）"; fi
if ! compgen -G "$R2/backups/exporter-uninstall-redis-*" >/dev/null; then pass "根记录缺失时未创建卸载备份/未删除"; else fail "根记录缺失时仍进入备份阶段"; fi

R3="$WORK/root-dup"
make_root "$R3"
printf 'dir|%s|\n' "$R3" >> "$R3/state/manifest.list"
out="$(run_uninstall "$R3")"; rc=$?
if [[ $rc -ne 0 && "$out" == *"重复记录"* ]]; then pass "重复根目录记录 fail-closed"; else fail "重复根目录记录未被拒绝（rc=$rc）：$(printf '%s' "$out" | tail -2 | tr '\n' ' ')"; fi

R4="$WORK/path-escape"
make_root "$R4"
printf 'file|/tmp/evil-exporter|\n' >> "$R4/state/manifest.list"
out="$(run_uninstall "$R4")"; rc=$?
if [[ $rc -ne 0 && "$out" == *"严格位于安装根目录下"* ]]; then pass "file 越界路径 fail-closed"; else fail "file 越界未被拒绝（rc=$rc）：$(printf '%s' "$out" | tail -2 | tr '\n' ' ')"; fi

R5="$WORK/symlink-escape"
make_root "$R5"
printf 'symlink|%s/systemd-anchor/x.service|/etc/passwd\n' "$R5" >> "$R5/state/manifest.list"
out="$(run_uninstall "$R5")"; rc=$?
if [[ $rc -ne 0 && "$out" == *"目标不在安装根目录内"* ]]; then pass "symlink 目标越界 fail-closed"; else fail "symlink 目标越界未被拒绝（rc=$rc）：$(printf '%s' "$out" | tail -2 | tr '\n' ' ')"; fi

R5B="$WORK/anchor-wrong-target"
make_root "$R5B"
printf 'symlink|%s/systemd-anchor/redis_exporter.service|%s/etc/other-file\n' "$R5B" "$R5B" >> "$R5B/state/manifest.list"
out="$(run_uninstall "$R5B")"; rc=$?
if [[ $rc -ne 0 && "$out" == *"本模块 systemd 锚点必须指向"* ]]; then
    pass "本模块锚点记录指向其他目标 fail-closed"
else
    fail "本模块锚点错误目标未被拒绝（rc=$rc）：$(printf '%s' "$out" | tail -2 | tr '\n' ' ')"
fi

R6="$WORK/root-symlink"
mkdir -p "$WORK/real-root/state" "$WORK/real-root/tmp"
printf 'dir|%s|\n' "$R6" > "$WORK/real-root/state/manifest.list"
if ln -s "$WORK/real-root" "$R6" 2>/dev/null && [[ -L "$R6" ]]; then
    out="$(run_uninstall "$R6")"; rc=$?
    if [[ $rc -ne 0 ]]; then pass "根目录为符号链接 fail-closed"; else fail "根目录符号链接未被拒绝"; fi
else
    skip "当前环境无法创建符号链接，根目录符号链接场景未本地验证"
fi

echo "== 损坏 Manifest 在备份/删除前失败 =="
R7="$WORK/corrupt"
make_root "$R7"
printf 'bad|line|without|extra\n' >> "$R7/state/manifest.list"
out="$(run_uninstall "$R7")"; rc=$?
if [[ $rc -ne 0 && "$out" == *"恰好包含两个"* ]] && ! compgen -G "$R7/backups/exporter-uninstall-redis-*" >/dev/null; then
    pass "损坏行 fail-closed 且未进入备份/删除"
else
    fail "损坏 Manifest 行为不符（rc=$rc）：$(printf '%s' "$out" | tail -3 | tr '\n' ' ')"
fi

echo "== 缺少必需模块函数：加载阶段 fail-fast =="
BADCOPY="$WORK/bad-copy"
cp -a "$COPY" "$BADCOPY"
sed -i '/^module_verify_extra() {/,/^}/d' "$BADCOPY/modules/exporter-framework/exporters/redis/verify.sh"
RB="$WORK/missing-fn-root"
mkdir -p "$RB/systemd" "$RB/tmp"
out="$(env P1_SYSTEMD_UNIT_DIR="$RB/systemd" P1_TMP_DIR="$RB/tmp" \
    bash "$BADCOPY/modules/exporter-framework/install-exporter.sh" verify redis --root "$RB" 2>&1)"; rc=$?
if [[ $rc -eq 1 && "$out" == *"module_verify_extra"* && ! -d "$RB/logs" ]]; then
    pass "缺失 module_verify_extra 在加载阶段报具体函数名并退出"
else
    fail "缺失函数 fail-fast 不符（rc=$rc）：$(printf '%s' "$out" | tail -3 | tr '\n' ' ')"
fi

finish_case "manifest"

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

# ===========================================================================
# M 段（M-01～M-08b、M-11、M-13）：记录级校验器、放行集、作用域
#   M-01 = 上面既有用例全部保持绿（本段不重复断言）
#   M-02～M-05 走真实入口 install-exporter.sh uninstall；M-06 起直调校验器
#   直调方式：子进程里最小的上下文（paths.sh + 本文件自动补载 registry/allowlist），
#   每个用例一个干净进程，避免放行集在用例之间互相污染。
# ===========================================================================
echo "== M 段：记录级校验器与放行集 =="

MVLIB="$COPY/modules/exporter-framework/lib/manifest-validation.sh"
MV_ROOT="$WORK/mv-root"
mkdir -p "$MV_ROOT/sub" "$MV_ROOT/state" "$MV_ROOT/tmp"
printf 'x\n' > "$MV_ROOT/a.txt"
printf 'dir|%s|\n' "$MV_ROOT" > "$MV_ROOT/state/manifest.list"
chmod 600 "$MV_ROOT/state/manifest.list"
if ln -s "$MV_ROOT/a.txt" "$MV_ROOT/link" 2>/dev/null; then MV_LINK_OK=1; else MV_LINK_OK=0; fi

# m_check <deploy 副本> <标签> <期望rc> <type> <path> <extra>
m_check() {
    local copy="$1" label="$2" want="$3" type="$4" path="$5" extra="$6"
    local out rc
    out="$( ROOT="$MV_ROOT" MVCOPY="$copy" T="$type" P="$path" E="$extra" bash -c '
set -u
die() { printf "[失败] %s\n" "${1:-}" >&2; exit 1; }
say() { :; }; ok() { :; }; warn() { :; }
source "$MVCOPY/lib/paths.sh"
export P1_ROOT="$ROOT"
source "$MVCOPY/modules/exporter-framework/lib/manifest-validation.sh"
MV_ROOT_REAL="$(realpath -e "$P1_ROOT")" || exit 91
MV_SCOPE=manifest
manifest_allowlists_load >/dev/null || exit 92
manifest_validate_record "$T" "$P" "$E"' 2>&1 )"
    rc=$?
    if [[ "$rc" == "$want" ]]; then
        pass "$label"
    else
        fail "$label（期望 rc=$want，实际 rc=$rc）：$(printf '%s' "$out" | tail -1)"
    fi
}

# m_raw <deploy 副本> <标签> <期望rc> <脚本体>（脚本体里可直接用 manifest_* 与 MV_*）
m_raw() {
    local copy="$1" label="$2" want="$3" body="$4"
    local out rc
    out="$( ROOT="$MV_ROOT" MVCOPY="$copy" bash -c '
set -u
die() { printf "[失败] %s\n" "${1:-}" >&2; exit 1; }
say() { :; }; ok() { :; }; warn() { :; }
source "$MVCOPY/lib/paths.sh"
export P1_ROOT="$ROOT"
source "$MVCOPY/modules/exporter-framework/lib/manifest-validation.sh"
MV_ROOT_REAL="$(realpath -e "$P1_ROOT")"
'"$body" 2>&1 )"
    rc=$?
    if [[ "$rc" == "$want" ]]; then
        pass "$label"
    else
        fail "$label（期望 rc=$want，实际 rc=$rc）：$(printf '%s' "$out" | tail -1)"
    fi
}

# 真实入口卸载（指定 deploy 副本）：M-02～M-05 用
run_uninstall_at() {
    local copy="$1" root="$2"
    env P1_SYSTEMD_UNIT_DIR="$root/systemd-anchor" P1_TMP_DIR="$root/tmp" \
        bash "$copy/modules/exporter-framework/install-exporter.sh" uninstall redis --root "$root" --yes 2>&1
}

# 造一个"已安装 redis"的隔离根：文件齐全 + Manifest 记录齐全（校验能走到白名单那一步）
m_root_with_redis() {
    local root="$1"
    make_root "$root"
    printf 'binary\n' > "$root/runtime/redis_exporter"
    printf 'secret=masked\n' > "$root/secrets/redis_exporter.env"
    printf '[Service]\n' > "$root/etc/systemd/redis_exporter.service"
    make_anchor "$root/etc/systemd/redis_exporter.service" "$root/systemd-anchor/redis_exporter.service"
    cat > "$root/state/manifest.list" <<EOF
dir|$root|
dir|$root/runtime|
dir|$root/secrets|
dir|$root/etc|
dir|$root/etc/systemd|
file|$root/runtime/redis_exporter|
file|$root/secrets/redis_exporter.env|
file|$root/etc/systemd/redis_exporter.service|
symlink|$root/systemd-anchor/redis_exporter.service|$root/etc/systemd/redis_exporter.service
systemd-unit|redis_exporter.service|
user|redis_exporter|
group|redis_exporter|
EOF
    chmod 600 "$root/state/manifest.list"
}

# M-02：注册表缺失 → 卸载必须失败且不删任何文件
M2COPY="$WORK/m02-copy"
rm -rf "$M2COPY"
cp -a "$COPY" "$M2COPY"
rm -f "$M2COPY/registry/modules.conf"
M2ROOT="$WORK/m02-root"
m_root_with_redis "$M2ROOT"
out="$(run_uninstall_at "$M2COPY" "$M2ROOT")"; rc=$?
if [[ $rc -ne 0 && "$out" == *"registry rc=60"* && -e "$M2ROOT/runtime/redis_exporter" ]]; then
    pass 'M-02 注册表缺失 → 卸载失败且未删文件'
else
    fail "M-02 注册表缺失行为不符（rc=$rc）：$(printf '%s' "$out" | tail -3 | tr '\n' ' ')"
fi

# M-03：把 redis 行改成 reserved → 走入口直接卸载（绕过 75），必须落在 Manifest 白名单
M3COPY="$WORK/m03-copy"
rm -rf "$M3COPY"
cp -a "$COPY" "$M3COPY"
write_registry_fixture "$M3COPY" \
    'exporter|modules/exporter-framework|exporter|-|-|list|enabled' \
    'redis|modules/exporter-framework/exporters/redis|exporter|redis|modules/exporter-framework/exporters/redis/module.conf|install,verify,uninstall|reserved' >/dev/null
M3ROOT="$WORK/m03-root"
m_root_with_redis "$M3ROOT"
out="$(run_uninstall_at "$M3COPY" "$M3ROOT")"; rc=$?
if [[ $rc -ne 0 && "$out" == *"systemd-unit 不在内置白名单"* && -e "$M3ROOT/runtime/redis_exporter" ]]; then
    pass 'M-03 reserved 行不参与放行集 → 卸载失败且未删文件'
else
    fail "M-03 reserved 行行为不符（rc=$rc）：$(printf '%s' "$out" | tail -3 | tr '\n' ' ')"
fi

# M-04：注册表删掉 redis 行，但目录里 module.conf 还在 → 证明不再扫目录
M4COPY="$WORK/m04-copy"
rm -rf "$M4COPY"
cp -a "$COPY" "$M4COPY"
write_registry_fixture "$M4COPY" \
    'exporter|modules/exporter-framework|exporter|-|-|list|enabled' >/dev/null
M4ROOT="$WORK/m04-root"
m_root_with_redis "$M4ROOT"
out="$(run_uninstall_at "$M4COPY" "$M4ROOT")"; rc=$?
if [[ $rc -ne 0 && "$out" == *"systemd-unit 不在内置白名单"* && -e "$M4ROOT/runtime/redis_exporter" ]]; then
    pass 'M-04 删掉注册表行后不再按目录扫描 → 卸载失败'
else
    fail "M-04 目录扫描未注销（rc=$rc）：$(printf '%s' "$out" | tail -3 | tr '\n' ' ')"
fi

# M-05：目录里存在未登记的 ghost 模块，Manifest 出现 ghost 记录 → 必须拒绝
M5COPY="$WORK/m05-copy"
rm -rf "$M5COPY"
cp -a "$COPY" "$M5COPY"
mkdir -p "$M5COPY/modules/exporter-framework/exporters/ghost"
cat > "$M5COPY/modules/exporter-framework/exporters/ghost/module.conf" <<'GHOSTCONF'
MODULE_ID="ghost"
SERVICE_NAME="ghost_exporter"
SERVICE_USER="ghost"
SERVICE_GROUP="ghost"
GHOSTCONF
M5ROOT="$WORK/m05-root"
m_root_with_redis "$M5ROOT"
printf 'systemd-unit|ghost_exporter.service|\n' >> "$M5ROOT/state/manifest.list"
out="$(run_uninstall_at "$M5COPY" "$M5ROOT")"; rc=$?
if [[ $rc -ne 0 && "$out" == *"Manifest systemd-unit 不在内置白名单：ghost_exporter.service"* ]]; then
    pass 'M-05 未登记模块的 systemd-unit 记录被拒绝（不再扫目录放行）'
else
    fail "M-05 ghost 记录未被拒绝（rc=$rc）：$(printf '%s' "$out" | tail -3 | tr '\n' ' ')"
fi

# M-06：11 类记录各 1 正 1 负（每条只判 0/1）
m_check "$COPY" 'M-06 file 正例'  0 file "$MV_ROOT/a.txt" ''
m_check "$COPY" 'M-06 file 负例（越界）' 1 file '/tmp/evil-exporter' ''
m_check "$COPY" 'M-06 dir 正例'   0 dir "$MV_ROOT/sub" ''
m_check "$COPY" 'M-06 dir 负例（含 ..）' 1 dir "$MV_ROOT/../etc" ''
if [[ "$MV_LINK_OK" == "1" ]]; then
    m_check "$COPY" 'M-06 symlink 正例' 0 symlink "$MV_ROOT/link" "$MV_ROOT/a.txt"
else
    skip 'M-06 symlink 正例（本机无法创建符号链接；Linux 实机必须真跑）'
fi
m_check "$COPY" 'M-06 symlink 负例（目标越界）' 1 symlink "$MV_ROOT/link" '/etc/passwd'
m_check "$COPY" 'M-06 systemd-unit 正例' 0 systemd-unit 'node_exporter.service' ''
m_check "$COPY" 'M-06 systemd-unit 负例' 1 systemd-unit 'evil_exporter.service' ''
m_check "$COPY" 'M-06 user 正例'  0 user 'node_exporter' ''
m_check "$COPY" 'M-06 user 负例'  1 user 'evil' ''
m_check "$COPY" 'M-06 group 正例' 0 group 'node_exporter' ''
m_check "$COPY" 'M-06 group 负例' 1 group 'evil' ''
m_check "$COPY" 'M-06 ufw 正例'   0 ufw 'allow from 192.168.1.3 to any port 9091 proto tcp' ''
m_check "$COPY" 'M-06 ufw 负例'   1 ufw 'allow from any' ''
m_check "$COPY" 'M-06 iptables 正例' 0 iptables 'nat POSTROUTING -s 172.31.240.0/24 -j ACCEPT' ''
m_check "$COPY" 'M-06 iptables 负例' 1 iptables 'nat PREROUTING -j ACCEPT' ''
m_check "$COPY" 'M-06 docker-image 正例' 0 docker-image 'prom/prometheus:v2.53.1' ''
m_check "$COPY" 'M-06 docker-image 负例' 1 docker-image 'bad image!' ''
m_check "$COPY" 'M-06 docker-network 正例' 0 docker-network 'monitoring' 'created'
m_check "$COPY" 'M-06 docker-network 负例' 1 docker-network 'bad net' 'created'
m_check "$COPY" 'M-06 cron 正例'  0 cron 'monitoring-cert-expiry' ''
m_check "$COPY" 'M-06 cron 负例'  1 cron 'bad name' ''
m_check "$COPY" 'M-06 未知类型负例' 1 bad 'x' 'y'

# M-07：未载入放行集 / 作用域非法
m_raw "$COPY" 'M-07 未载入放行集 → 1' 1 '
MV_SCOPE=manifest
manifest_validate_record file "$P1_ROOT/a.txt" ""'
m_raw "$COPY" 'M-07 作用域非法 → 1' 1 '
MV_SCOPE=bogus
manifest_allowlists_load >/dev/null
manifest_validate_record file "$P1_ROOT/a.txt" ""'

# M-08：放行集 ①–⑦（夹具 = deploy-copy + 生产 2 行 + another 行）
M8COPY="$WORK/m8-copy"
rm -rf "$M8COPY"
cp -a "$COPY" "$M8COPY"
make_another_module "$M8COPY" >/dev/null
write_registry_fixture "$M8COPY" \
    'exporter|modules/exporter-framework|exporter|-|-|list|enabled' \
    'redis|modules/exporter-framework/exporters/redis|exporter|redis|modules/exporter-framework/exporters/redis/module.conf|install,verify,uninstall|enabled' \
    'another|modules/exporter-framework/exporters/another|exporter|another|modules/exporter-framework/exporters/another/module.conf|install|enabled' >/dev/null
m_check "$M8COPY" 'M-08① node_exporter.service 放行' 0 systemd-unit 'node_exporter.service' ''
m_check "$M8COPY" 'M-08② monitoring-nat-exclude.service 放行' 0 systemd-unit 'monitoring-nat-exclude.service' ''
m_check "$M8COPY" 'M-08③ user node_exporter 放行' 0 user 'node_exporter' ''
m_check "$M8COPY" 'M-08④ group node_exporter 放行' 0 group 'node_exporter' ''
m_check "$M8COPY" 'M-08⑤ evil_exporter.service 拒绝' 1 systemd-unit 'evil_exporter.service' ''
m_check "$M8COPY" 'M-08⑥ user evil 拒绝' 1 user 'evil' ''
m_check "$M8COPY" 'M-08⑦ group evil 拒绝' 1 group 'evil' ''

# M-08b：换夹具（注册表删掉 redis 行），redis_exporter.service 必须转拒绝
M8BCOPY="$WORK/m8b-copy"
rm -rf "$M8BCOPY"
cp -a "$COPY" "$M8BCOPY"
write_registry_fixture "$M8BCOPY" \
    'exporter|modules/exporter-framework|exporter|-|-|list|enabled' >/dev/null
m_check "$M8BCOPY" 'M-08b 删掉 redis 行后 redis_exporter.service 拒绝' 1 systemd-unit 'redis_exporter.service' ''

# M-11：关联数组类型与带点号键
m_raw "$COPY" 'M-11 放行集是关联数组且带点号键可命中' 0 '
MV_SCOPE=manifest
manifest_allowlists_load >/dev/null
declare -p MANIFEST_ALLOW_UNITS | grep -Fq -- "-A"
[ -n "${MANIFEST_ALLOW_UNITS[monitoring-nat-exclude.service]:-}" ]
declare -p MANIFEST_ALLOW_UNITS | grep -Fq -- "monitoring-nat-exclude.service"'

# M-13：空作用域 / 只读预检误用
m_raw "$COPY" 'M-13 空作用域 → 1' 1 '
MV_SCOPE=""
manifest_allowlists_load >/dev/null
manifest_validate_record file "$P1_ROOT/a.txt" ""'
m_raw "$COPY" 'M-13 MV_NOFS=1 配 manifest 作用域 → 1' 1 '
MV_SCOPE=manifest
MV_NOFS=1
manifest_allowlists_load >/dev/null
manifest_validate_record file "$P1_ROOT/a.txt" ""'

# M-09 / M-10：资源放行集与 Manifest 放行集物理隔离（P1-03、A11）
#   夹具必须去掉注册表里的 redis 行：只有 Manifest 侧看不到 redis_exporter.service，
#   「manifest 作用域仍拒绝它」才有区分度——若两边都含这个名字，串写也测不出来。
MVR_ROOT="$WORK/mvr-root"
MVR_COPY="$WORK/deploy-copy-res"
mkdir -p "$MVR_ROOT/runtime" "$MVR_ROOT/secrets" "$MVR_ROOT/etc/systemd" \
    "$MVR_ROOT/systemd-anchor" "$MVR_ROOT/state"
rm -rf "$MVR_COPY"
cp -a "$COPY" "$MVR_COPY"
write_registry_fixture "$MVR_COPY" \
    'exporter|modules/exporter-framework|exporter|-|-|list|enabled' >/dev/null
MVR_REDIS="$MVR_COPY/modules/exporter-framework/exporters/redis"

# m_res <标签> <期望rc> <脚本体>：额外加载 resources.sh，锚点目录用 $ROOT/systemd-anchor
m_res() {
    local label="$1" want="$2" body="$3"
    local out rc
    out="$( ROOT="$MVR_ROOT" MVCOPY="$MVR_COPY" bash -c '
set -u
die() { printf "[失败] %s\n" "${1:-}" >&2; exit 1; }
say() { :; }; ok() { :; }; warn() { printf "[注意] %s\n" "${1:-}" >&2; }
# P1_ROOT 必须在 source paths.sh 之前导出：派生的 P1_RUNTIME/P1_SECRETS 等在加载时就算好了
export P1_ROOT="$ROOT"
source "$MVCOPY/lib/paths.sh"
P1_SYSTEMD_UNIT_DIR="$ROOT/systemd-anchor"
source "$MVCOPY/modules/exporter-framework/lib/manifest-validation.sh"
source "$MVCOPY/lib/resources.sh"
MV_ROOT_REAL="$(realpath -e "$P1_ROOT")"
'"$body" 2>&1 )"
    rc=$?
    if [[ "$rc" == "$want" ]]; then
        pass "$label"
    else
        fail "$label（期望 rc=$want，实际 rc=$rc）：$(printf '%s' "$out" | tail -2 | tr '\n' ' ')"
    fi
}

# M-09：两次快照逐字节相同；且 manifest 作用域仍拒绝 redis_exporter.service（资源侧已放行）
m_res 'M-09 resources_load 前后 MANIFEST_ALLOW_* 逐字节相同，且 manifest 作用域仍拒绝 redis_exporter.service' 1 '
manifest_allowlists_load >/dev/null || exit 92
before="$(declare -p MANIFEST_ALLOW_UNITS MANIFEST_ALLOW_USERS MANIFEST_ALLOW_GROUPS MANIFEST_ALLOW_LOADED 2>&1)"
resources_load "$MVCOPY/modules/exporter-framework/exporters/redis" redis >/dev/null || exit 93
after="$(declare -p MANIFEST_ALLOW_UNITS MANIFEST_ALLOW_USERS MANIFEST_ALLOW_GROUPS MANIFEST_ALLOW_LOADED 2>&1)"
if [[ "$before" != "$after" ]]; then
    printf "快照不同：%s / %s\n" "$before" "$after" >&2
    exit 94
fi
[[ -n "${RES_ALLOW_UNITS[redis_exporter.service]:-}" ]] || { printf "资源侧未收到自身名字\n" >&2; exit 95; }
MV_SCOPE=manifest
MV_NOFS=0
manifest_validate_record systemd-unit redis_exporter.service ""'

# M-10：交替调用互不污染（正序与反序各一条 manifest、一条 resource）
m_res 'M-10① 正序：manifest 作用域拒绝 redis_exporter.service' 1 '
manifest_allowlists_load >/dev/null || exit 92
resources_load "$MVCOPY/modules/exporter-framework/exporters/redis" redis >/dev/null || exit 93
MV_SCOPE=manifest
MV_NOFS=0
manifest_validate_record systemd-unit redis_exporter.service ""'
m_res 'M-10② 正序：resource 作用域放行 redis_exporter.service' 0 '
manifest_allowlists_load >/dev/null || exit 92
resources_load "$MVCOPY/modules/exporter-framework/exporters/redis" redis >/dev/null || exit 93
MV_SCOPE=resource
MV_NOFS=1
manifest_validate_record systemd-unit redis_exporter.service ""'
m_res 'M-10③ 反序：resource 作用域仍放行 redis_exporter.service' 0 '
resources_load "$MVCOPY/modules/exporter-framework/exporters/redis" redis >/dev/null || exit 93
manifest_allowlists_load >/dev/null || exit 92
MV_SCOPE=resource
MV_NOFS=1
manifest_validate_record systemd-unit redis_exporter.service ""'
m_res 'M-10④ 反序：manifest 作用域仍拒绝 redis_exporter.service' 1 '
resources_load "$MVCOPY/modules/exporter-framework/exporters/redis" redis >/dev/null || exit 93
manifest_allowlists_load >/dev/null || exit 92
MV_SCOPE=manifest
MV_NOFS=0
manifest_validate_record systemd-unit redis_exporter.service ""'

# M-12：module.conf 不可读 → 入口在 source 之前就拒绝（§9.6 (a)）
#   为什么走入口而不是直调资源库：这条断言的是「预检发生在 source 之前」，
#   只有真实入口的 load_module 才能覆盖；直调 resources_load 看不到这个分支。
M12_ROOT="$WORK/m12-root"
make_root "$M12_ROOT"
M12_CONF="$COPY/modules/exporter-framework/exporters/redis/module.conf"
chmod 000 "$M12_CONF" 2>/dev/null || true
if [[ -r "$M12_CONF" ]]; then
    skip "M-12 module.conf chmod 000 后入口拒绝（当前环境 chmod 000 未生效：uid=$(id -u 2>/dev/null || printf unknown) 的 DAC 覆盖或权限模拟；Linux 非 root 必须命中）"
else
    out="$( env P1_SYSTEMD_UNIT_DIR="$M12_ROOT/systemd-anchor" P1_TMP_DIR="$M12_ROOT/tmp" \
        bash "$ENTRY" install redis --yes --root "$M12_ROOT" 2>&1 )"; rc=$?
    if [[ $rc -eq 1 && "$out" == *"模块元数据不可读"* && ! -e "$M12_ROOT/runtime/redis_exporter" ]]; then
        pass "M-12 module.conf 不可读 → 1、提示模块元数据不可读、不写入"
    else
        fail "M-12 期望 rc=1 且含提示，实际 rc=$rc：$(printf '%s' "$out" | tail -3 | tr '\n' ' ')"
    fi
fi
chmod 644 "$M12_CONF" 2>/dev/null || true

# M-14：another（ACTIONS=install，无 uninstall）仍进 Manifest 放行集，且不阻碍 redis 卸载
#   枚举不按 ACTIONS 过滤：放行集回答「这个名字能不能被登记/删除」，
#   与「本模块此刻能不能执行某动作」是两件事（§8.3 冻结 1）。
M14_COPY="$WORK/m14-deploy-copy"
# 必须走 prepare_phase2_test_copy：它负责把 need_root 置空并做跨平台适配，
# 直接 cp 真实 deploy 会让本用例停在「需要 root」，测不到白名单枚举。
prepare_phase2_test_copy "$M14_COPY" "$WORK/m14-support"
make_another_module "$M14_COPY" >/dev/null
write_registry_fixture "$M14_COPY" \
    'exporter|modules/exporter-framework|exporter|-|-|list|enabled' \
    'redis|modules/exporter-framework/exporters/redis|exporter|redis|modules/exporter-framework/exporters/redis/module.conf|install,verify,uninstall|enabled' \
    'another|modules/exporter-framework/exporters/another|exporter|another|modules/exporter-framework/exporters/another/module.conf|install|enabled' >/dev/null
M14_ENTRY="$M14_COPY/modules/exporter-framework/install-exporter.sh"
M14_ROOT="$WORK/m14-root"
make_root "$M14_ROOT"
out="$( env EXPORTER_REDIS_PASSWORD=secretpass \
    P1_SYSTEMD_UNIT_DIR="$M14_ROOT/systemd-anchor" P1_TMP_DIR="$M14_ROOT/tmp" \
    bash "$M14_ENTRY" install redis --yes --bin "$FAKE_BIN" --root "$M14_ROOT" 2>&1 )"; rc=$?
if [[ $rc -eq 0 ]]; then
    pass "M-14 前置：redis 安装成功"
else
    fail "M-14 前置安装失败（rc=$rc）：$(printf '%s' "$out" | tail -3 | tr '\n' ' ')"
fi
m14_probe="$( ROOT="$M14_ROOT" MVCOPY="$M14_COPY" bash -c '
set -u
die() { printf "[失败] %s\n" "${1:-}" >&2; exit 1; }
say() { :; }; ok() { :; }; warn() { :; }
source "$MVCOPY/lib/paths.sh"
export P1_ROOT="$ROOT"
source "$MVCOPY/lib/registry.sh"
source "$MVCOPY/lib/allowlist.sh"
source "$MVCOPY/modules/exporter-framework/lib/manifest-validation.sh"
manifest_allowlists_load >/dev/null 2>&1 || exit 92
if [[ -n "${MANIFEST_ALLOW_UNITS[another_exporter.service]:-}" ]]; then echo "HAS=1"; else echo "HAS=0"; fi' 2>&1 )"
if [[ "$m14_probe" == *"HAS=1"* ]]; then
    pass "M-14 another_exporter.service 在 Manifest 放行集内（不按 ACTIONS 过滤）"
else
    fail "M-14 放行集缺 another_exporter.service：$(printf '%s' "$m14_probe" | tail -2 | tr '\n' ' ')"
fi
out="$( env P1_SYSTEMD_UNIT_DIR="$M14_ROOT/systemd-anchor" P1_TMP_DIR="$M14_ROOT/tmp" \
    bash "$M14_ENTRY" uninstall redis --root "$M14_ROOT" --yes 2>&1 )"; rc=$?
if [[ $rc -eq 0 && ! -e "$M14_ROOT/runtime/redis_exporter" ]]; then
    pass "M-14 another 行不阻碍 redis 卸载（rc=0 且二进制已删）"
else
    fail "M-14 redis 卸载失败（rc=$rc）：$(printf '%s' "$out" | tail -3 | tr '\n' ' ')"
fi

finish_case "manifest"

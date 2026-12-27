#!/usr/bin/env bash
# 在线安装端到端测试（桩下载源 + 本地合法归档 + GNU tar 校验；不依赖额外语言运行时）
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
ROOT="$WORK/root"
mkdir -p "$STUB" "$STATE" "$ROOT/state" "$ROOT/runtime" "$ROOT/secrets" "$ROOT/etc/systemd" "$ROOT/systemd-anchor" "$ROOT/tmp" "$ROOT/backups" "$ROOT/logs" "$ROOT/run"
install_exporter_stubs "$STUB"
export STUB_STATE="$STATE"
export PATH="$STUB:$PATH"

# 构造合法在线归档（含目标二进制 + LICENSE）
ARCH_SRC="$WORK/archive-src/redis_exporter-v1"
mkdir -p "$ARCH_SRC"
printf '#!/bin/sh\necho online-fake-redis-exporter\n' > "$ARCH_SRC/redis_exporter"
chmod +x "$ARCH_SRC/redis_exporter" 2>/dev/null || true
printf 'license\n' > "$ARCH_SRC/LICENSE"
chmod 644 "$ARCH_SRC/LICENSE"
TARBALL="$WORK/redis_exporter-v1.100.0.linux-amd64.tar.gz"
tar -czf "$TARBALL" -C "$WORK/archive-src" redis_exporter-v1
TAR_SHA="$(sha256sum "$TARBALL" | awk '{print $1}')"

# 测试副本 module.conf 指向桩下载源 + 本地归档 SHA（只改临时副本）
MODCONF="$COPY/modules/exporter-framework/exporters/redis/module.conf"
sed -i "s#^DOWNLOAD_URL_AMD64=.*#DOWNLOAD_URL_AMD64=\"https://downloads.example.test/redis_exporter-v1.100.0.linux-amd64.tar.gz\"#" "$MODCONF"
sed -i "s#^DOWNLOAD_SHA256_AMD64=.*#DOWNLOAD_SHA256_AMD64=\"$TAR_SHA\"#" "$MODCONF"

CURL_LOG="$WORK/curl.log"
export CURL_LOG TARBALL
cat > "$STUB/curl" <<'CURLSTUB'
#!/usr/bin/env bash
echo "$*" >> "$CURL_LOG"
if [[ "$*" == *"downloads.example.test"* ]]; then
    if [[ "$*" == *" -I"* || "$*" == *"-fsSIL"* || "$*" == *"-fsSI"* ]]; then
        exit 0
    fi
    if [[ "$*" == *" -o "* ]]; then
        out=""; prev=""
        for a in "$@"; do
            [[ "$prev" == "-o" ]] && out="$a"
            prev="$a"
        done
        [[ -n "$out" ]] && cp "$TARBALL" "$out" && exit 0
        exit 22
    fi
fi
if [[ "$*" == *"%{http_code}"* ]]; then echo -n "200"; else echo "redis_up 1"; fi
exit 0
CURLSTUB
chmod +x "$STUB/curl" 2>/dev/null || true

printf 'dir|%s|\n' "$ROOT" > "$ROOT/state/manifest.list"
printf 'file|%s/state/manifest.list|\n' "$ROOT" >> "$ROOT/state/manifest.list"
chmod 600 "$ROOT/state/manifest.list"

echo "== --auto：下载源可达 → 在线安装 =="
out="$(printf '1\n16379\nsecretpass\n' | env P1_SYSTEMD_UNIT_DIR="$ROOT/systemd-anchor" P1_TMP_DIR="$ROOT/tmp" \
    bash "$ENTRY" install redis --auto --root "$ROOT" 2>&1)"; rc=$?
if [[ $rc -eq 0 ]]; then pass "自动模式在线安装返回 0"; else fail "自动模式在线安装失败（rc=$rc）：$(printf '%s' "$out" | tail -5 | tr '\n' ' ')"; fi
if [[ "$out" == *"自动检测：下载源可达"* && "$out" == *"使用在线安装"* ]]; then pass "输出显示自动检测选择在线模式"; else fail "缺少自动模式提示"; fi
if [[ -f "$ROOT/runtime/redis_exporter" && -f "$ROOT/secrets/redis_exporter.env" && -f "$ROOT/etc/systemd/redis_exporter.service" ]]; then
    pass "在线安装生成 runtime/config/unit"
else
    fail "在线安装产物缺失"
fi
if grep -q 'source=download' "$ROOT/logs"/evidence-exporter-install-*.txt 2>/dev/null; then pass "evidence 记录 source=download"; else fail "evidence 未记录在线来源"; fi
if grep -q 'exporter:probe' "$ROOT/logs"/evidence-exporter-install-*.txt 2>/dev/null && \
   grep -q '下载源探测' "$ROOT/logs"/exporter-install-*.log 2>/dev/null; then
    pass "下载源探测结果/耗时写入日志与 evidence"
else
    fail "下载源探测未写入日志/evidence"
fi
if grep -q 'downloads.example.test' "$CURL_LOG"; then pass "在线模式确实进行了下载源探测/下载"; else fail "在线模式未调用下载源"; fi
if [[ ! -e "$ROOT/tmp"/phase1-exporter-redis.* ]]; then pass "下载临时目录已清理"; else fail "下载临时目录残留"; fi

echo "== 在线归档 SHA256 不匹配时拒绝 =="
R2="$WORK/root-badsha"
mkdir -p "$R2/state" "$R2/runtime" "$R2/secrets" "$R2/etc/systemd" "$R2/systemd-anchor" "$R2/tmp" "$R2/backups" "$R2/logs" "$R2/run"
printf 'dir|%s|\n' "$R2" > "$R2/state/manifest.list"
printf 'file|%s/state/manifest.list|\n' "$R2" >> "$R2/state/manifest.list"
chmod 600 "$R2/state/manifest.list"
sed -i 's#^DOWNLOAD_SHA256_AMD64=.*#DOWNLOAD_SHA256_AMD64="0000000000000000000000000000000000000000000000000000000000000000"#' "$MODCONF"
rm -f "$STATE"/active_* "$STATE"/enabled_* "$STATE"/user_* "$STATE"/group_*
out="$(printf '1\n16379\nsecretpass\n' | env P1_SYSTEMD_UNIT_DIR="$R2/systemd-anchor" P1_TMP_DIR="$R2/tmp" \
    bash "$ENTRY" install redis --auto --root "$R2" 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"SHA256 校验失败"* ]]; then pass "SHA256 不匹配 fail-closed"; else fail "SHA256 不匹配行为不符（rc=$rc）：$(printf '%s' "$out" | tail -4 | tr '\n' ' ')"; fi
if [[ ! -e "$R2/runtime/redis_exporter" ]]; then pass "SHA256 失败未安装二进制"; else fail "SHA256 失败仍残留二进制"; fi

finish_case "online-install"

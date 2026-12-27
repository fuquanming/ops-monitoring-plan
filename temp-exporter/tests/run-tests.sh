#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ENTRY="$HERE/deploy/modules/exporter-framework/install-exporter.sh"
TMP_BASE="$(mktemp -d "$HERE/.test-tmp.XXXXXX")"
cleanup(){ rm -rf "$TMP_BASE"; }
trap cleanup EXIT

echo "[1/7] bash syntax"
find "$HERE" -type f -name '*.sh' -print0 | xargs -0 -n1 bash -n
echo "PASS"

echo "[2/7] COMMON_DIR independent of CWD"
(cd /tmp && bash "$ENTRY" list | grep -q 'redis_exporter')
echo "PASS"

echo "[3/7] dry-run fixture isolation"
R="$TMP_BASE/dry-root"
mkdir -p "$R/systemd" "$R/tmp" "$TMP_BASE/bin"
cat > "$TMP_BASE/bin/systemctl" <<'EOF'
#!/bin/sh
case "$1" in show) exit 0 ;; is-active|is-enabled) exit 1 ;; *) exit 0 ;; esac
EOF
cat > "$TMP_BASE/bin/ss" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$TMP_BASE/bin/getent" <<'EOF'
#!/bin/sh
exit 2
EOF
cat > "$TMP_BASE/bin/curl" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$TMP_BASE/bin/useradd" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$TMP_BASE/bin/groupadd" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$TMP_BASE/bin/flock" <<'EOF'
#!/bin/sh
exit 0
EOF
REAL_STAT="$(command -v stat)"
cat > "$TMP_BASE/bin/stat" <<EOF
#!/bin/sh
case "\$*" in *manifest.list*) echo 0:600 ;; *) exec "$REAL_STAT" "\$@" ;; esac
EOF
chmod +x "$TMP_BASE/bin/"*
printf '1\n16379\n' | env PATH="$TMP_BASE/bin:$PATH" \
  P1_SYSTEMD_UNIT_DIR="$R/systemd" P1_TMP_DIR="$R/tmp" \
  bash "$ENTRY" --root "$R" --dry-run install redis > "$TMP_BASE/dry.out"
grep -q '\[DRY-RUN\]' "$TMP_BASE/dry.out"
[[ ! -e "$R/runtime" && ! -e "$R/secrets" && ! -e "$R/state" && ! -e "$R/logs" && ! -e "$R/run" ]]
echo "PASS"

echo "[4/7] mixed Manifest uninstall preserves other modules"
R="$TMP_BASE/mixed-root"
mkdir -p "$R/runtime" "$R/secrets" "$R/etc/systemd" "$R/state" "$R/logs" "$R/backups" "$R/run" "$R/systemd-anchor" "$R/tmp" "$R/other-module-dir"
printf 'binary' > "$R/runtime/redis_exporter"
printf 'secret=masked\n' > "$R/secrets/redis_exporter.env"
printf '[Service]\n' > "$R/etc/systemd/redis_exporter.service"
printf 'other' > "$R/etc/other-file"
ln -s "$R/etc/systemd/redis_exporter.service" "$R/systemd-anchor/redis_exporter.service"
cat > "$R/state/manifest.list" <<EOF
dir|$R|
dir|$R/runtime|
dir|$R/secrets|
dir|$R/etc|
dir|$R/etc/systemd|
file|$R/runtime/redis_exporter|
file|$R/secrets/redis_exporter.env|
file|$R/etc/systemd/redis_exporter.service|
symlink|$R/systemd-anchor/redis_exporter.service|$R/etc/systemd/redis_exporter.service
systemd-unit|redis_exporter.service|
user|redis_exporter|
group|redis_exporter|
ufw|allow from 192.168.1.3 to any port 9091 proto tcp|
iptables|nat POSTROUTING -s 172.31.240.0/24 -d 172.31.240.0/24 -j ACCEPT|
docker-image|prom/prometheus:v2.53.1|
docker-network|monitoring|created
cron|monitoring-cert-expiry|
dir|$R/other-module-dir|
file|$R/etc/other-file|
systemd-unit|node_exporter.service|
EOF
chmod 600 "$R/state/manifest.list"
cat > "$TMP_BASE/bin/id" <<'EOF'
#!/bin/sh
[ "$1" = "-u" ] && { echo 0; exit 0; }
exit 1
EOF
cat > "$TMP_BASE/bin/userdel" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$TMP_BASE/bin/groupdel" <<'EOF'
#!/bin/sh
exit 0
EOF
env PATH="$TMP_BASE/bin:$PATH" P1_SYSTEMD_UNIT_DIR="$R/systemd-anchor" P1_TMP_DIR="$R/tmp" \
  bash "$ENTRY" --root "$R" --yes uninstall redis > "$TMP_BASE/uninstall.out" 2>&1
[[ ! -e "$R/runtime/redis_exporter" && ! -e "$R/secrets/redis_exporter.env" && ! -e "$R/systemd-anchor/redis_exporter.service" ]]
grep -q '^ufw|' "$R/state/manifest.list"
grep -q '^iptables|' "$R/state/manifest.list"
grep -q '^docker-image|' "$R/state/manifest.list"
grep -q '^docker-network|' "$R/state/manifest.list"
grep -q '^cron|' "$R/state/manifest.list"
grep -q "^file|$R/etc/other-file|" "$R/state/manifest.list"
grep -q '^systemd-unit|node_exporter.service|' "$R/state/manifest.list"
echo "PASS"

echo "[5/7] corrupted Manifest fails before backup/deletion"
R="$TMP_BASE/corrupt-root"
mkdir -p "$R/state" "$R/systemd-anchor" "$R/tmp"
printf 'dir|%s|\ndir|%s|\n' "$R" "$R" > "$R/state/manifest.list"
chmod 600 "$R/state/manifest.list"
set +e
env PATH="$TMP_BASE/bin:$PATH" P1_SYSTEMD_UNIT_DIR="$R/systemd-anchor" P1_TMP_DIR="$R/tmp" \
  bash "$ENTRY" --root "$R" --yes uninstall redis > "$TMP_BASE/corrupt.out" 2>&1
rc=$?
set -e
[[ $rc -eq 1 ]]
grep -q '重复记录' "$TMP_BASE/corrupt.out"
[[ ! -d "$R/backups" ]]
echo "PASS"

echo "[6/7] missing required module function fails during load"
COPY="$TMP_BASE/phase2-copy"
mkdir -p "$COPY/lib" "$COPY/modules"
cp -a "$HERE/deploy/lib/." "$COPY/lib/"
cp -a "$HERE/deploy/modules/exporter-framework" "$COPY/modules/"
sed -i '/^module_verify_extra() {/,/^}/d' "$COPY/modules/exporter-framework/exporters/redis/verify.sh"
R="$TMP_BASE/missing-fn-root"
mkdir -p "$R/systemd" "$R/tmp"
set +e
P1_SYSTEMD_UNIT_DIR="$R/systemd" P1_TMP_DIR="$R/tmp" \
  bash "$COPY/modules/exporter-framework/install-exporter.sh" --root "$R" verify redis > "$TMP_BASE/missing-fn.out" 2>&1
rc=$?
set -e
[[ $rc -eq 1 ]]
grep -q 'module_verify_extra' "$TMP_BASE/missing-fn.out"
[[ ! -d "$R/logs" ]]
echo "PASS"

echo "[7/7] tar archive safety"
"$HERE/tests/test-tar-safety.sh"
echo "PASS"

echo "[8/9] Exporter Framework 28 项行为回归（Phase 2 实现）"
PHASE1_DIR="$HERE" bash "$HERE/tests/test-exporter-framework-phase2.sh"

echo "[9/9] install/uninstall 回滚不完整 exit 3 失败注入"
PHASE1_DIR="$HERE" bash "$HERE/tests/test-rollback-failures.sh"

echo "ALL TESTS PASS"

#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ART="$HERE/deploy/modules/exporter-framework/exporters/common/artifact.sh"
TMP="$(mktemp -d "$HERE/.tar-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
awk '/^import os, sys, tarfile, posixpath, shutil$/{on=1} /^PY$/{on=0} on{print}' "$ART" > "$TMP/check.py"
[[ -s "$TMP/check.py" ]]

python3 - "$TMP" <<'PY'
import io, os, sys, tarfile
base=sys.argv[1]
def make(name, members, fmt=tarfile.PAX_FORMAT):
    p=os.path.join(base,name)
    with tarfile.open(p,'w:gz',format=fmt) as tf:
        for m,data in members:
            if isinstance(data,bytes):
                tf.addfile(m,io.BytesIO(data))
            else:
                tf.addfile(m)
    return p
def reg(name, mode=0o755, data=b'bin', pax=None):
    m=tarfile.TarInfo(name); m.mode=mode; m.size=len(data)
    if pax: m.pax_headers=pax
    return m,data
def directory(name):
    m=tarfile.TarInfo(name); m.type=tarfile.DIRTYPE
    return m,None
def special(name, typ):
    m=tarfile.TarInfo(name); m.type=typ
    return m,None
make('valid.tar.gz',[directory('redis_exporter-v1/'),reg('redis_exporter-v1/redis_exporter'),reg('redis_exporter-v1/LICENSE',0o644,b'license')])
make('absolute.tar.gz',[reg('/redis_exporter')])
make('traversal.tar.gz',[reg('../redis_exporter')])
make('nested-traversal.tar.gz',[reg('dir/../redis_exporter')])
m=tarfile.TarInfo('redis_exporter'); m.type=tarfile.SYMTYPE; m.linkname='/etc/passwd'
make('symlink.tar.gz',[(m,None)])
m=tarfile.TarInfo('redis_exporter'); m.type=tarfile.LNKTYPE; m.linkname='target'
make('hardlink.tar.gz',[(m,None)])
make('fifo.tar.gz',[special('pipe',tarfile.FIFOTYPE)])
make('device.tar.gz',[special('device',tarfile.CHRTYPE)])
make('duplicate.tar.gz',[reg('redis_exporter'),reg('redis_exporter')])
m=tarfile.TarInfo('safe-name'); m.mode=0o755; m.size=3; m.pax_headers={'path':'../redis_exporter'}
make('pax-traversal.tar.gz',[(m,b'bin')])
make('gnu-long-traversal.tar.gz',[reg(('x'*110)+'/../redis_exporter')],fmt=tarfile.GNU_FORMAT)
# Safe long PAX path should still be accepted and target basename recognized.
longdir='a'*110
make('pax-long-safe.tar.gz',[reg(longdir+'/redis_exporter')])
PY

mkdir "$TMP/out"
python3 "$TMP/check.py" "$TMP/valid.tar.gz" "$TMP/out" redis_exporter
[[ -f "$TMP/out/redis_exporter" && ! -L "$TMP/out/redis_exporter" ]]
for f in absolute traversal nested-traversal symlink hardlink fifo device duplicate pax-traversal gnu-long-traversal; do
  mkdir -p "$TMP/out-$f"
  if python3 "$TMP/check.py" "$TMP/$f.tar.gz" "$TMP/out-$f" redis_exporter >/dev/null 2>&1; then
    echo "FAIL: $f archive accepted" >&2; exit 1
  fi
done
mkdir "$TMP/out-pax-long-safe"
python3 "$TMP/check.py" "$TMP/pax-long-safe.tar.gz" "$TMP/out-pax-long-safe" redis_exporter
[[ -f "$TMP/out-pax-long-safe/redis_exporter" ]]
echo "tar safety fixtures: PASS (10 malicious rejected; valid and safe PAX long path accepted)"

# shellcheck shell=bash
# Exporter 二进制获取：固定版本下载 + SHA256，或 --bin 离线文件；只安装到 $P1_RUNTIME/<bin>

exporter_install_binary() {
    local dest="$P1_RUNTIME/$EXPORTER_BIN" url sha tmp got
    mkdir -p "$P1_RUNTIME" || die "创建运行时目录失败：$P1_RUNTIME" "ls -ld $P1_ROOT"
    chmod 755 "$P1_RUNTIME" 2>/dev/null || true
    if [[ -n "${EXPORTER_OFFLINE_BIN:-}" ]]; then
        [[ -f "$EXPORTER_OFFLINE_BIN" ]] || die "--bin 文件不存在：$EXPORTER_OFFLINE_BIN" "ls -l $EXPORTER_OFFLINE_BIN"
        install -m 0755 "$EXPORTER_OFFLINE_BIN" "$dest" || die "安装 Exporter 二进制失败：$dest" "ls -ld $P1_RUNTIME"
        EXPORTER_BIN_SHA="$(sha256sum "$dest" | awk '{print $1}')"
        if [[ -n "${EXPORTER_BIN_SHA_EXPECTED:-}" && "$EXPORTER_BIN_SHA" != "$EXPORTER_BIN_SHA_EXPECTED" ]]; then
            rm -f "$dest"
            die "离线二进制 SHA256 校验失败（期望 $EXPORTER_BIN_SHA_EXPECTED 实际 $EXPORTER_BIN_SHA）" "sha256sum $EXPORTER_OFFLINE_BIN" "确认离线文件来源/哈希后重试"
        fi
        manifest_add file "$dest"
        ok "已从离线文件安装 $EXPORTER_BIN（sha256=${EXPORTER_BIN_SHA}）"
        return 0
    fi
    local arch_var_url="DOWNLOAD_URL_${EXPORTER_ARCH^^}" arch_var_sha="DOWNLOAD_SHA256_${EXPORTER_ARCH^^}"
    url="${!arch_var_url:-}"; sha="${!arch_var_sha:-}"
    if [[ -z "$url" || -z "$sha" ]]; then
        die "模块 ${MODULE_ID} 未配置 ${EXPORTER_ARCH} 下载地址/SHA256，且未提供 --bin 离线文件（拒绝无校验下载）" "检查 deploy/install/exporters/${MODULE_ID}/module.conf 或使用 --bin" "现场确认固定版本与 SHA256 后填写，或下载二进制后用 --bin 安装"
    fi
    tmp="$(mktemp -d "$P1_TMP_DIR/phase1-exporter-${MODULE_ID}.XXXXXX")" || die "创建下载临时目录失败" "df -h $P1_TMP_DIR"
    EXPORTER_TMP_DIR="$tmp"
    say "  [执行] 下载 $EXPORTER_BIN v${EXPORTER_VERSION}（${EXPORTER_ARCH}）"
    curl -fsSL --connect-timeout 15 --max-time 300 --retry 2 --retry-delay 3 -o "$tmp/pkg.tar.gz" "$url" || die "下载 Exporter 失败（可能无外网/超时）：$url" "curl -I --max-time 15 $url" "离线：下载二进制后使用 --bin <路径>（可配 --bin-sha256）"
    got="$(sha256sum "$tmp/pkg.tar.gz" | awk '{print $1}')"
    [[ "$got" == "$sha" ]] || die "SHA256 校验失败（期望 $sha 实际 $got）" "sha256sum $tmp/pkg.tar.gz" "确认版本/架构/SHA256 或改用可信离线文件"
    mkdir -m 700 "$tmp/extract"
    # 使用 Python tarfile 解析 PAX/GNU longname 后的最终成员名；只提取目标二进制。
    # archive 位于 0700 临时目录，检查与提取在同一进程内完成，避免检查/解压竞态。
    python3 - "$tmp/pkg.tar.gz" "$tmp/extract" "$EXPORTER_BIN" <<'PY' || die "Exporter 压缩包结构不安全或缺少目标二进制" "检查归档成员类型、路径、重复项及 PAX/GNU longname"
import os, sys, tarfile, posixpath, shutil
archive, outdir, wanted = sys.argv[1:4]
seen = set()
target = None
with tarfile.open(archive, "r:gz") as tf:
    members = tf.getmembers()
    for m in members:
        name = m.name
        if not name or name.startswith("/") or "\\" in name:
            raise SystemExit("unsafe absolute/empty/backslash member")
        if ".." in name.split("/"):
            raise SystemExit("path traversal component")
        norm = posixpath.normpath(name)
        if norm in ("", ".", "..") or norm.startswith("../") or "/../" in ("/" + norm + "/"):
            raise SystemExit("path traversal member")
        if norm in seen:
            raise SystemExit("duplicate member path")
        seen.add(norm)
        if not (m.isdir() or m.isreg()):
            raise SystemExit("unsupported member type")
        if m.isreg() and os.path.basename(norm) == wanted:
            if target is not None:
                raise SystemExit("multiple exporter binaries")
            target = m
        elif m.isreg() and (m.mode & 0o111):
            raise SystemExit("unexpected executable member")
    if target is None:
        raise SystemExit("target binary not found")
    # 不调用 extractall；仅将目标普通文件流式写入受控目录。
    out = os.path.join(outdir, wanted)
    src = tf.extractfile(target)
    if src is None:
        raise SystemExit("cannot read target binary")
    fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "wb") as dst:
        shutil.copyfileobj(src, dst)
    src.close()
    if os.path.islink(out) or not os.path.isfile(out):
        raise SystemExit("extracted target is not a regular file")
    if os.path.realpath(out) != os.path.realpath(outdir) + os.sep + wanted:
        raise SystemExit("extracted target escaped extraction directory")
PY
    found="$tmp/extract/$EXPORTER_BIN"
    [[ -f "$found" && ! -L "$found" ]] || die "解压后目标二进制不是普通文件：$found"
    install -m 0755 "$found" "$dest" || die "安装 Exporter 二进制失败：$dest" "ls -ld $P1_RUNTIME"
    EXPORTER_BIN_SHA="$(sha256sum "$dest" | awk '{print $1}')"
    manifest_add file "$dest"
    rm -rf "$tmp" 2>/dev/null || true
    EXPORTER_TMP_DIR=""
    ok "已安装 $EXPORTER_BIN v${EXPORTER_VERSION}（SHA256 校验通过）"
}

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
    tmp="$(mktemp -d /tmp/phase1-exporter-${MODULE_ID}.XXXXXX)" || die "创建下载临时目录失败" "df -h /tmp"
    EXPORTER_TMP_DIR="$tmp"
    say "  [执行] 下载 $EXPORTER_BIN v${EXPORTER_VERSION}（${EXPORTER_ARCH}）"
    curl -fsSL --connect-timeout 15 --max-time 300 --retry 2 --retry-delay 3 -o "$tmp/pkg.tar.gz" "$url" || die "下载 Exporter 失败（可能无外网/超时）：$url" "curl -I --max-time 15 $url" "离线：下载二进制后使用 --bin <路径>（可配 --bin-sha256）"
    got="$(sha256sum "$tmp/pkg.tar.gz" | awk '{print $1}')"
    [[ "$got" == "$sha" ]] || die "SHA256 校验失败（期望 $sha 实际 $got）" "sha256sum $tmp/pkg.tar.gz" "确认版本/架构/SHA256 或改用可信离线文件"
    if tar -tzf "$tmp/pkg.tar.gz" | grep -Eq '(^/|(^|/)\.\.(/|$))'; then
        die "Exporter 压缩包包含不安全路径（绝对路径/..），拒绝解压" "tar tzf $tmp/pkg.tar.gz" "使用可信官方发布包或离线 --bin"
    fi
    if tar -tvzf "$tmp/pkg.tar.gz" | grep -q '^l'; then
        die "Exporter 压缩包包含符号链接，拒绝解压" "tar tvzf $tmp/pkg.tar.gz" "使用可信官方发布包或离线 --bin"
    fi
    tar -xzf "$tmp/pkg.tar.gz" -C "$tmp" || die "解压 Exporter 失败" "tar tzf $tmp/pkg.tar.gz"
    local found
    found="$(find "$tmp" -type f -name "$EXPORTER_BIN" | head -1 || true)"
    [[ -n "$found" && -f "$found" ]] || die "压缩包中未找到 $EXPORTER_BIN" "tar tzf $tmp/pkg.tar.gz" "检查模块下载包/二进制名"
    install -m 0755 "$found" "$dest" || die "安装 Exporter 二进制失败：$dest" "ls -ld $P1_RUNTIME"
    EXPORTER_BIN_SHA="$(sha256sum "$dest" | awk '{print $1}')"
    manifest_add file "$dest"
    rm -rf "$tmp" 2>/dev/null || true
    EXPORTER_TMP_DIR=""
    ok "已安装 $EXPORTER_BIN v${EXPORTER_VERSION}（SHA256 校验通过）"
}

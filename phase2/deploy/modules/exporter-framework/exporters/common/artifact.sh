# shellcheck shell=bash
# Exporter 二进制获取：固定版本在线下载 + SHA256，或 --bin 离线文件；只安装到 $P1_RUNTIME/<bin>
# 在线归档校验由 adapters/linux-systemd-openresty/archive.sh 完成（纯 Bash + GNU tar，不依赖额外语言运行时）。

exporter_install_binary() {
    local dest="$P1_RUNTIME/$EXPORTER_BIN"
    local url sha tmp got found

    say "  [执行] 创建/确认运行时目录：$P1_RUNTIME（权限 755）"
    mkdir -p "$P1_RUNTIME" || die "创建运行时目录失败：$P1_RUNTIME" "ls -ld $P1_ROOT"
    linux_fs_chmod 755 "$P1_RUNTIME" 2>/dev/null || warn "设置运行时目录权限 755 失败（继续）：$P1_RUNTIME"
    say "  [执行] 运行时目录就绪：$P1_RUNTIME"

    # ---------- 离线 --bin 路径（不联网、不依赖 tar/GNU tar） ----------
    if [[ -n "${EXPORTER_OFFLINE_BIN:-}" ]]; then
        [[ -f "$EXPORTER_OFFLINE_BIN" ]] || die "--bin 文件不存在：$EXPORTER_OFFLINE_BIN" "ls -l $EXPORTER_OFFLINE_BIN"
        say "  [执行] 使用离线二进制：$EXPORTER_OFFLINE_BIN"
        linux_fs_install_file 0755 "$EXPORTER_OFFLINE_BIN" "$dest" || die "安装 Exporter 二进制失败：$dest" "ls -ld $P1_RUNTIME"
        say "  [执行] 已复制二进制到：$dest"
        EXPORTER_BIN_SHA="$(sha256sum "$dest" | awk '{print $1}')"
        say "  [校验] 离线二进制 SHA256：$EXPORTER_BIN_SHA"
        if [[ -n "${EXPORTER_BIN_SHA_EXPECTED:-}" && "$EXPORTER_BIN_SHA" != "$EXPORTER_BIN_SHA_EXPECTED" ]]; then
            say "  [清理] SHA256 不一致，删除已复制二进制：$dest"
            rm -f "$dest" 2>/dev/null || true
            die "离线二进制 SHA256 校验失败（期望 $EXPORTER_BIN_SHA_EXPECTED 实际 $EXPORTER_BIN_SHA）" \
                "sha256sum $EXPORTER_OFFLINE_BIN" "确认离线文件来源/哈希后重试"
        fi
        if [[ -n "${EXPORTER_BIN_SHA_EXPECTED:-}" ]]; then
            say "  [校验] 离线二进制 SHA256 与 --bin-sha256 一致"
        else
            say "  [说明] 未提供 --bin-sha256，已记录实际 SHA256（建议离线场景显式校验）"
        fi
        manifest_add file "$dest"
        say "  [记录] manifest 登记文件：$dest"
        ok "已从离线文件安装 $EXPORTER_BIN（sha256=${EXPORTER_BIN_SHA}）"
        return 0
    fi

    # ---------- 在线下载路径（固定版本 + SHA256 + GNU tar 安全校验） ----------
    local arch_var_url="DOWNLOAD_URL_${EXPORTER_ARCH^^}"
    local arch_var_sha="DOWNLOAD_SHA256_${EXPORTER_ARCH^^}"
    url="${!arch_var_url:-}"
    sha="${!arch_var_sha:-}"

    if [[ -z "$url" || -z "$sha" ]]; then
        die "模块 ${MODULE_ID} 未配置 ${EXPORTER_ARCH} 下载地址/SHA256，且未提供 --bin 离线文件（拒绝无校验下载）" \
            "检查 deploy/modules/exporter-framework/exporters/${MODULE_ID}/module.conf 或使用 --offline --bin" \
            "现场确认固定版本与 SHA256 后填写，或下载二进制后用 --bin 安装"
    fi

    local tmp_dir="${P1_TMP_DIR:-/tmp}"
    tmp="$(mktemp -d "$tmp_dir/phase1-exporter-${MODULE_ID}.XXXXXX")" || die "创建下载临时目录失败" "df -h $tmp_dir"
    EXPORTER_TMP_DIR="$tmp"

    say "  [执行] 下载 $EXPORTER_BIN v${EXPORTER_VERSION}（${EXPORTER_ARCH}）"
    say "  [下载] URL：$url"
    say "  [下载] 临时目录：$tmp（成功后自动清理）"
    curl --noproxy '*' -fsSL --connect-timeout 15 --max-time 300 --retry 2 --retry-delay 3 \
        -o "$tmp/pkg.tar.gz" "$url" || die "下载 Exporter 失败（可能无外网/超时）：$url" \
        "curl -I --max-time 15 $url" "离线：下载二进制后使用 --offline --bin <路径>（可配 --bin-sha256）"
    say "  [下载] 已保存：$tmp/pkg.tar.gz"

    got="$(sha256sum "$tmp/pkg.tar.gz" | awk '{print $1}')"
    say "  [校验] 压缩包 SHA256：$got"
    [[ "$got" == "$sha" ]] || die "SHA256 校验失败（期望 $sha 实际 $got）" \
        "sha256sum $tmp/pkg.tar.gz" "确认版本/架构/SHA256 或改用可信离线文件"
    say "  [校验] 压缩包 SHA256 校验通过"

    mkdir -p "$tmp/extract" || die "创建解压目录失败：$tmp/extract" "ls -ld $tmp"
    linux_fs_chmod 700 "$tmp/extract" 2>/dev/null || warn "设置解压目录权限 700 失败（继续）：$tmp/extract"
    say "  [执行] 解压临时目录：$tmp/extract"
    adapter_archive_validate_and_extract "$tmp/pkg.tar.gz" "$tmp/extract" "$EXPORTER_BIN" || \
        die "Exporter 压缩包结构不安全或缺少目标二进制（已拒绝在线安装）" \
            "检查归档成员类型/路径/重复项；或改用离线 --offline --bin <可信二进制>" \
            "在线安装已 fail-closed，未修改系统"

    found="$ARCHIVE_EXTRACTED_BIN"
    [[ -n "$found" && -f "$found" && ! -L "$found" ]] || die "解压后目标二进制不是普通文件：${found:-空}" "检查归档内容"
    say "  [执行] 安装目标二进制：$found → $dest"
    linux_fs_install_file 0755 "$found" "$dest" || die "安装 Exporter 二进制失败：$dest" "ls -ld $P1_RUNTIME"
    EXPORTER_BIN_SHA="$(sha256sum "$dest" | awk '{print $1}')"
    say "  [校验] 已安装二进制 SHA256：$EXPORTER_BIN_SHA"
    manifest_add file "$dest"
    say "  [记录] manifest 登记文件：$dest"
    if rm -rf "$tmp" 2>/dev/null; then
        say "  [清理] 已删除临时下载目录：$tmp"
    else
        warn "清理临时下载目录失败，请人工检查：$tmp"
    fi
    EXPORTER_TMP_DIR=""
    ok "已安装 $EXPORTER_BIN v${EXPORTER_VERSION}（SHA256 校验通过）"
}

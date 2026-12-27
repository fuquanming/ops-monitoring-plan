# shellcheck shell=bash
# Redis 专属 uninstall 扩展（无额外资源；文件/服务/用户/组按 manifest 清理）

module_uninstall_extra() {
    say "  [卸载] 执行 Redis Exporter 专属清理：无额外资源"
    info "Redis Exporter 卸载仅清理本工具安装产物；不修改 Redis 配置/服务"
}

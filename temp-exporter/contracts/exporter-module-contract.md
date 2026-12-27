# Exporter 模块契约（首个优先抽取模块）

> 对应 `../phase1/deploy/install/install-exporter.sh` 与 `exporters/` 现有实现；`phase2/` 抽取时保持行为兼容，后续新 Exporter 只加组件文件夹。

## 1. 目录结构

```text
modules/exporter-framework/
├── install-exporter.sh          # 独立总入口：list/install/verify/uninstall
└── exporters/
    ├── common/                  # 公共能力（预检查/获取与校验/备份回滚/安全审计/systemd）
    └── <component>/             # 每组件独立维护
        ├── module.conf          # 版本/下载地址/SHA256/监听端口/用户/服务名/配置路径/模板名
        ├── install.sh           # 组件交互、配置渲染、unit 渲染（module_prompts/module_write_config/module_render_unit）
        ├── verify.sh            # 组件校验扩展（module_verify_extra/module_security_extra）
        ├── uninstall.sh         # 组件卸载扩展
        ├── <service>.service.tpl
        └── <env>.env.tpl
```

## 2. 总入口契约

- 命令：`list`、`install <组件> [--bin <离线二进制>] [--bin-sha256 <期望值>]`、`verify <组件>`、`uninstall <组件>`；全局 `--root`、`--dry-run`、`--yes`。
- 组件名白名单正则：`^[a-z][a-z0-9_-]{1,31}$`；只从 `exporters/<组件>/` 加载，禁止路径穿越。
- 不直接改 `monitoring-ctl.sh` 逻辑；`monitoring-ctl.sh` 只调用总入口。
- 安装产物全部在 `/opt/monitoring`（或 `--root`）：
  - `runtime/<exporter>`（0755 root:root）
  - `secrets/<config>.env`（600 root:root；不进 argv/unit ExecStart/日志/evidence/inventory）
  - `etc/systemd/<service>.service`（644）+ `/etc/systemd/system/<service>.service` 符号链接
  - 专用用户/组（如 `<component>_exporter`）、manifest 记录
- Exporter 只监听 `127.0.0.1:<port>`；不得 `0.0.0.0`/内网地址。

## 3. 安装/回滚/卸载要求

- **预检查**：非本工具 manifest 管理的同名二进制/配置/unit/锚点/active 服务/vendor unit/已启用服务 → fail-closed 拒绝覆盖；锚点必须是本工具符号链接。
- **获取二进制**：固定版本 + 下载 URL + SHA256（在线默认）或 `--bin` 离线（可选 `--bin-sha256` 校验）；下载超时/校验失败 fail-closed；tar 包拒绝绝对路径/`..`/符号链接成员。
- **备份**：旧二进制/配置/unit/锚点（普通文件或符号链接）/manifest 快照 + 旧服务 active/enabled 状态；备份失败即停止。
- **回滚**：任一步失败自动停止/禁用本次新建服务，恢复旧文件/锚点/manifest，删除本次新建用户/组，按原 active/enabled 恢复旧服务，写审计；不完整需明确报告。
- **安全审计**：配置 600/root:root、二进制/unit 属主 root:root、unit 四项加固、锚点 readlink 指向正确、仅监听 127.0.0.1、本机 `/metrics` 200、组件校验（如 Redis `redis_up == 1`）、日志/证据不含密码。
- **幂等**：仅当 manifest 完整、安全审计/组件校验通过且（离线时）SHA 一致才跳过；否则备份后重装。
- **卸载**：仅删 manifest 登记且属本工具管理的产物；仅 manifest 登记 systemd-unit 时才停用服务；卸载前备份失败即停止；失败从备份恢复；不修改中间件配置/服务。

## 4. 新增组件步骤

1. 在 `exporters/<component>/` 新建 `module.conf/install.sh/verify.sh/uninstall.sh` 与模板；
2. 确认固定版本/各架构下载 URL/SHA256 或准备离线二进制；
3. 声明监听端口/用户/服务名/配置路径/模板名；
4. 通过 `install-exporter.sh list`、`install/verify`、失败回滚/卸载边界测试；
5. 更新 `packs/` 对应看板/告警与契约测试；不修改总入口其他组件逻辑。

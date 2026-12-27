# 模块生命周期与资源所有权契约

> 所有 `phase2/modules/*`、`phase2/adapters/*`、`phase2/packs/*` 必须遵守；目标是可独立安装/升级/卸载/回滚，且不互相破坏。

## 1. 标准生命周期

每个模块的变更命令必须按以下顺序执行，任一步失败进入回滚/补偿：

1. **预检查（Preflight）**
   - 运行环境（OS/权限/依赖命令/端口/服务状态/已有产物是否本工具管理）；
   - 非本工具管理的同名服务/文件/锚点 → **fail-closed 拒绝覆盖**；
   - 参数/清单/契约校验（字段、标签、路由、端口、允许路径、安全不变量）。
2. **校验（Validate）**
   - 候选配置在临时目录/候选清单中 dry-run（render-config/promtool/JSON/schema/契约测试）；
   - 校验失败不写任何正式文件。
3. **备份（Backup）**
   - 备份现有文件/配置/unit/锚点/manifest 快照/旧服务 active+enabled 状态；
   - 备份失败即停止，不修改受管文件；保留备份路径供回滚/审计。
4. **执行（Apply）**
   - 原子替换/写入；通过 Adapter 执行平台动作（systemd/权限/网关 reload 等）；
   - 不直接调用其他模块内部函数，只通过契约/CLI/文件接口。
5. **验收（Verify）**
   - 本机功能/安全审计（监听仅 127.0.0.1、配置 600/root:root、unit 加固、/metrics 200、关键指标如 `redis_up=1`）；
   - 监控侧 targets/rules/看板/告警检查（如适用）。
6. **回滚（Rollback）**
   - 失败时恢复旧文件/配置/unit/锚点/manifest 快照/用户组/旧服务状态；
   - 无法完整回滚时必须明确报“回滚不完整 + 备份路径”，不得静默成功。
7. **审计（Audit）**
   - 记录操作者/主机/模块/版本/结果/备份/校验值；凭据脱敏。

## 2. 资源所有权规则

| 资源 | 所有者 | 规则 |
|---|---|---|
| `/opt/monitoring` 根及子目录 | 平台安装基础模块 | 子模块只在约定子路径写自己的产物；共享目录（`secrets/`、`state/`、`backups/`、`logs/`）只追加，不随意 chmod/chown 整目录 |
| `state/manifest.list` | 安装/卸载基础模块 | 模块通过公共 manifest API 登记自己创建的文件/用户/组/systemd 单元/符号链接；卸载只删 manifest 中登记且白名单允许的项 |
| 9443 网关配置与 `routes/*.conf` | `gateway-9443` 模块 | 其他模块只提供路由意图（host/port/route/upstream/health），由 gateway/render 统一生成；禁止手写覆盖 |
| 规则/看板/模板资产 | `packs/` 资产包 | 受管资产由版本化同步；非受管手工文件保留不删；同名冲突 fail-closed |
| Exporter 用户/组/systemd 单元 | 对应 Exporter 模块 | 名称由 module.conf 声明；安装/卸载只操作本模块登记项；非受管同名服务拒绝覆盖 |
| Poll/同步配置 | `sync-poll` 模块（未来） | 只写本机范围 inventory/视图；不覆盖 secrets；与手动同步共用校验/备份/回滚/审计 |
| Docker 网络/容器/镜像 | `monitor-host-base` 模块 | compose 管理；不随意删除被其他容器引用的镜像/网络 |

## 3. 兼容与迁移规则

- **旧入口兼容**：`phase1/monitoring-ctl.sh` 的既有子命令/参数/输出语义在迁移期保留；`phase2/` 模块通过薄 wrapper 调用，禁止改变旧行为后才补测试。
- **数据兼容**：inventory 字段/标签/路由命名/manifest 格式/受管规则状态清单保持兼容；新增可选字段必须向后兼容（如第 9 列 `health_path`）。
- **新旧对照**：每个抽取模块先对同一输入跑 `phase1/` 与 `phase2/`，比较输出文件/目标/路由/退出码/备份行为；差异必须显式评审。
- **版本化**：模块/契约/资产包带版本；升级有迁移说明/回滚路径；不兼容变更必须提升版本并提供迁移工具。
- **不混改**：重构提交不夹带新功能；新功能（性能告警/业务监控/Poll 等）作为独立模块/阶段，带独立契约与测试。

## 4. 跨平台 Adapter 契约（接口要求）

Adapter 只封装 OS/运行形态差异，不承载业务语义；至少提供以下能力：

- 服务安装/启动/停止/重启/启用状态查询/状态验证；
- 文件权限/属主/目录创建/安全校验（Linux mode/root:root；Windows ACL；K8s Secret/ConfigMap）；
- 网关/路由渲染与校验/reload（Linux OpenResty；Windows Nginx/IIS；K8s Ingress/ServiceMonitor）；
- 监听地址/端口/本机自测校验；
- 用户/组或等效身份管理；
- 备份/恢复钩子与审计信息。

**当前只实现 Linux Adapter（systemd/OpenResty/ufw/Docker）；Windows/K8s 先设计接口与能力矩阵，不提前投入实现。** 跨平台不得假设相同路径、服务管理器、权限模型或 9443 实现形态。

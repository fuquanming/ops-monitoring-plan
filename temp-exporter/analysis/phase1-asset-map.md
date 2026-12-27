# Phase 1 代码资产地图（只读分析）

> 分析对象：`../phase1/`（当前生产基线，阶段一/二/三已落地）
> 分析方式：只读查看代码/脚本/模板/文档；**未修改 `phase1/` 任何文件**
> 用途：为 `phase2/` 重构确定模块边界、依赖、复用价值与抽取顺序。

## 1. 总览

`phase1/` 是一个“**安装包 + 控制脚本 + 配置模板 + 监控资产**”的单体结构：

- 顶层入口：`install.sh`、`uninstall.sh`、`monitoring-ctl.sh`、`jvm-batch-add.sh`、`pack.sh`；
- 运行代码：`deploy/` 下按能力分目录（common / certs / install / render / monitor / ops / probe / uninstall / inventory）；
- 管理脚本只在安装包内，服务器不保留；安装产物在 `/opt/monitoring`（系统锚点除外）。

脚本规模（只读统计，不含 docs）：

| 文件/组 | 行数 | 角色 |
|---|---:|---|
| `monitoring-ctl.sh` | 1508 | 控制面大脚本：20 个子命令（见第 2.1 节） |
| `deploy/render/render-config.sh` | 770 | 清单校验 + targets/路由/规则/Prometheus 配置渲染 |
| `deploy/uninstall/uninstall-core.sh` | 533 | 基于 manifest 的精确卸载/残留检查 |
| `deploy/ops/verify.sh` | 483 | 一键体检（必须文件/服务/安全/规则/中间件 targets） |
| `jvm-batch-add.sh` | 295 | 批量解析 SpringBoot yml 并调用 `monitoring-ctl.sh jvm-add` |
| `deploy/install/install-exporter.sh` | 271 | 独立 Exporter 安装总入口（框架） |
| `install.sh` | 244 | 阶段一/二/三安装总入口（按角色） |
| `deploy/install/install-monitor-stack.sh` | 170 | 监控栈部署/刷新（Prometheus/Grafana/Alertmanager/Blackbox） |
| `deploy/install/install-gateway.sh` | 137 | 9443 mTLS 网关渲染/reload |
| `deploy/install/install-certs.sh` | 136 | CA 签发 / 本机证书部署 |
| `deploy/install/clean.sh` | 105 | 清理临时文件/旧日志/旧备份 |
| `deploy/install/install-agent.sh` | 99 | node_exporter 安装 + 证书到期 cron |
| `deploy/install/install-ui.sh` | 95 | 9091 页面入口 |
| `deploy/probe/probe-monitoring.sh` | 94 | 外部探活 cron 脚本（独立运行） |
| `deploy/common/*.sh` | 471 | 公共库：paths/lib/manifest/evidence/load-config |
| `deploy/install/exporters/**` | ~250 | Exporter 公共能力 + Redis 模块 |
| `deploy/certs/*.sh` | 148 | CA/服务端/客户端证书签发 + 证书到期脚本 |
| `deploy/monitor/*` | 配置文件 | compose/告警规则/Blackbox/钉钉/8 个 Grafana 看板 |
| `deploy/inventory/*.example` | 示例 | hosts/jvm/middleware/services/prod.env |

## 2. 资产清单与职责

### 2.1 控制面入口

| 资产 | 代码位置 | 职责/事实 |
|---|---|---|
| `monitoring-ctl.sh` | `phase1/monitoring-ctl.sh:151-1502` | 子命令：`verify`(151)、`status`(156)、`local-status`(179)、`render`(234)、`apply`(239)、`host-add`(273)、`jvm-add`(311)、`middleware-add`(389)、`item-offline`(573)、`host-offline`(814)、`inventory-export`(1048)、`inventory-merge`(1066)、`inventory-export-view`(1200)、`inventory-apply-view`(1257)、`inventory-push`(1352，已禁用)、`host-ip-set`(1360)、`refresh`(1393)、`nat-ensure`(1481)、`backup`(1496)、`clean`(1502) |
| `install.sh` | `phase1/install.sh` | 安装/清理入口；按 `hosts.tsv`/IP 识别角色；调用 install-certs → install-agent →（monitor）install-monitor-stack/gateway/render/ui → verify → clean；`--clean/--clean-only/--dry-run/--yes` |
| `uninstall.sh` | `phase1/uninstall.sh` | 薄包装，`exec uninstall-core.sh` |
| `jvm-batch-add.sh` | `phase1/jvm-batch-add.sh` | 解析 SpringBoot yml + vars，逐条通过 stdin 调 `monitoring-ctl.sh jvm-add --yes`；`--dry-run`/`--emit` |
| `pack.sh` | `phase1/pack.sh` | 可选加密打包（openssl AES-256-CBC） |

### 2.2 公共库

| 资产 | 代码位置 | 职责 |
|---|---|---|
| `paths.sh` | `phase1/deploy/common/paths.sh` | 唯一路径定义：`P1_ROOT=/opt/monitoring`、runtime/etc/tls/secrets/state/logs/backups 等 |
| `lib.sh` | `phase1/deploy/common/lib.sh` | 日志/确认/校验/锁/审计/模板渲染/备份/端口校验等 |
| `manifest.sh` | `phase1/deploy/common/manifest.sh` | `manifest.list` 增/删/查（安装产物“购物小票”） |
| `evidence.sh` | `phase1/deploy/common/evidence.sh` | 证据记录（过滤凭据关键字） |
| `load-config.sh` | `phase1/deploy/common/load-config.sh` | 从 `prod.env` 读取配置（不 source） |

### 2.3 证书/TLS

| 资产 | 代码位置 | 职责/复用性 |
|---|---|---|
| `cert-expiry-textfile.sh` | `phase1/deploy/certs/cert-expiry-textfile.sh:1-44` | **独立运行**（不依赖安装包，仅 openssl/date）；扫描本机 `*.crt` 输出到期指标；可优先独立复用 |
| `init-ca.sh` / `issue-server.sh` / `issue-client.sh` | `phase1/deploy/certs/` | 内部 CA 与服务端/客户端证书签发；依赖目录约定与脚本 |
| `install-certs.sh` | `phase1/deploy/install/install-certs.sh` | CA 签发/证书部署；host/monitor 依赖 `/root/phase1-certs-<name>.tar.gz`（`:95-99`） |

### 2.4 安装/网关/监控栈/清理

| 资产 | 代码位置 | 职责/耦合点 |
|---|---|---|
| `install-agent.sh` | `phase1/deploy/install/install-agent.sh` | node_exporter 安装到 `$P1_RUNTIME/node_exporter`、systemd 锚点、证书到期 cron；依赖 paths/manifest/systemd |
| `install-gateway.sh` | `phase1/deploy/install/install-gateway.sh` | 渲染 9443 OpenResty 配置、安全断言、备份/回滚、reload；Linux/OpenResty 绑定 |
| `install-monitor-stack.sh` | `phase1/deploy/install/install-monitor-stack.sh` | 复制 compose/alerts/blackbox/dashboards、secrets 初始化/沿用、最小证书目录、render-config、compose up、blackbox 重启、自检 |
| `install-ui.sh` | `phase1/deploy/install/install-ui.sh` | 9091 页面入口（htpasswd/模板/reload/401 自检） |
| `install-probe.sh` / `probe-monitoring.sh` | `phase1/deploy/install/install-probe.sh`、`deploy/probe/probe-monitoring.sh` | 探活主机 cron + 外部探活脚本（独立运行、不依赖安装包） |
| `clean.sh` | `phase1/deploy/install/clean.sh` | 清理 `/tmp` 临时目录、证书包、旧日志(保留 20)/旧备份(保留 10)；不删运行必需文件与 state |

### 2.5 清单与渲染

| 资产 | 代码位置 | 职责/耦合点 |
|---|---|---|
| inventory 示例 | `phase1/deploy/inventory/{hosts,jvm,middleware,services}.tsv.example`、`prod.env.example` | 数据契约来源；`services.tsv` 为预留（无 blackbox-* 采集 job） |
| `render-config.sh` | `phase1/deploy/render/render-config.sh` | 校验标签/路由/端口/主机；生成 `targets/{node,jvm,jvm-health,middleware,middleware-health,blackbox-*}.json`、`prometheus.yml`、`rules/*` 受管同步、`routes/*.conf`；备份/回滚/热加载/规则所有权 |
| 模板 | `phase1/deploy/render/templates/` | 9443 网关、node_exporter unit、prometheus.yml、route-jvm/route-middleware/route-middleware-health、9091 UI |

### 2.6 监控资产

| 资产 | 代码位置 | 现状 |
|---|---|---|
| 告警规则 | `phase1/deploy/monitor/alerts.yml`、`rules/jvm.yml`、`rules/middleware.yml` | 主机容量/自监控告警 + JVM/中间件可用性告警；JVM 性能规则仍是注释（`rules/jvm.yml:59-99`）；中间件性能告警未启用（`rules/middleware.yml:13-33` 仅可用性） |
| Alertmanager/Blackbox/钉钉 | `alertmanager.yml`、`blackbox.yml`、`dingtalk-config.yml.tpl` | 按 severity 路由、NodeDown 抑制、DingTalk；Blackbox 有 `http_2xx_mtls/http_2xx/tcp_connect`（无 cert 模块） |
| 看板 | `grafana/dashboards/*.json`（8 个） | hosts/overview/jvm/middleware + Redis/RabbitMQ/Nacos/xxl-job；变量用 `query_result` |
| compose | `deploy/monitor/docker-compose.yml` | Prometheus/Alertmanager/Grafana/Blackbox/webhook-dingtalk；单实例 |

### 2.7 运维/卸载

| 资产 | 代码位置 | 职责/耦合点 |
|---|---|---|
| `verify.sh` | `phase1/deploy/ops/verify.sh` | 必须文件/锚点/服务/安全基线/规则加载/中间件 targets/health UP；依赖真实主机/容器状态 |
| `backup.sh` | `phase1/deploy/ops/backup.sh` | 配置打包到 `backups/conf-<ts>.tar.gz`（600），保留 10 份；无 restore 子命令 |
| `uninstall-core.sh` | `phase1/deploy/uninstall/uninstall-core.sh` | manifest 校验、白名单用户/组/systemd 单元、按 manifest 精确删除、残留检查、证据/日志写 `/tmp` |

### 2.8 Exporter 框架（当前最模块化资产）

| 资产 | 代码位置 | 职责/复用性 |
|---|---|---|
| `install-exporter.sh` | `phase1/deploy/install/install-exporter.sh` | 独立总入口 `list/install/verify/uninstall`；`--bin/--bin-sha256/--dry-run/--yes` |
| `exporters/common/*` | `preflight.sh`、`artifact.sh`、`backup.sh`、`security.sh`、`systemd.sh` | 公共预检查/获取+SHA256/备份回滚/安全审计/systemd |
| `exporters/redis/*` | `module.conf`、`install.sh`、`verify.sh`、`uninstall.sh`、templates | Redis 组件模块（v1.100.0 在线/离线、`redis_up=1`、只监听 127.0.0.1:9121） |

## 3. 复用/拆解评级与 Phase 2 模块映射

| Phase 1 资产 | 独立性/复用性 | 风险/耦合 | 建议 Phase 2 模块 | 抽取优先级 |
|---|---|---|---|---|
| Exporter 框架（总入口+common+组件目录） | **高**（已分层） | 依赖 `common/{paths,lib,manifest,evidence}` 与 `/opt/monitoring` 约定 | `modules/exporter-framework/` | **1（最先）** |
| `cert-expiry-textfile.sh` | **高**（声明独立运行） | 仅 openssl/date；Linux cron 形态 | `packs/` 或 `modules/cert-expiry/` | 1 |
| rules / dashboards / blackbox / templates | 中-高（资产独立） | 依赖 job/标签/指标契约；Grafana 版本需实机验证 | `packs/` 资产包 | 1 |
| `deploy/common/*` 公共库 | 高（所有脚本依赖） | 改动影响全部脚本/卸载/回滚；需契约测试 | `lib/` | 2 |
| `render-config.sh` + inventory 校验 | 高（核心引擎） | 770 行，标签/路由/规则所有权/回滚/热加载全在此；改坏影响全站 | `modules/inventory-render/` | 2 |
| `install-gateway.sh` + 路由模板 | 中（Linux/OpenResty 绑定） | 需 Adapter 抽象（OpenResty→未来 Nginx/IIS/K8s Ingress） | `modules/gateway-9443/` + `adapters/linux-systemd-openresty/` | 2 |
| `install-agent.sh` / `install-monitor-stack.sh` / `install-ui.sh` / `install-probe.sh` | 中（基础部署） | 角色/证书/Docker/路径/系统服务强绑定 | `modules/monitored-host-base/`、`monitor-host-base/` | 3 |
| `monitoring-ctl.sh` 子命令 | 中（运维能力） | 1508 行单文件共享全局/函数；拆分需兼容 wrapper + 回归 | `modules/jvm-add/`、`middleware-add/`、`offline-sync/`（旧 ctl 薄 wrapper） | 3 |
| `jvm-batch-add.sh` | 中（批量入口） | 依赖 jvm-add 交互；存在占位符/幂等/`--dry-run --emit` 等缺口 | `modules/jvm-add/` 子能力 | 3 |
| `uninstall-core.sh` / `clean.sh` / `backup.sh` | 中（生命周期） | 依赖 manifest/`/opt/monitoring`；需共享资源所有权 | `lib/` + `monitor-host-base`/`monitored-host-base` 生命周期 | 2-3 |
| `services.tsv` + Blackbox 通用探测 | 预留（无采集 job/告警/看板） | 不能直接启用（需 9443 代理路径设计） | `packs/`/未来 `services-probe` 模块 | 后续（不当前抽） |

## 4. 关键结论

1. **不是“全部都要重写”**：Exporter 框架、cert-expiry、资产包已经接近可独立复用；公共库/render 引擎需要“先契约测试再抽”；ctl/安装编排最后拆。
2. **Phase 1 的核心耦合点**：`/opt/monitoring` 路径约定 + `manifest.list` + `common/lib.sh` 全局函数 + Linux systemd/OpenResty/Docker；跨平台复用必须经 `adapters/` 隔离。
3. **当前最优先 Phase 0**：本资产地图 + 契约文档 + `phase2/tests/` 回归基线；基线全绿后再开始 Phase 1 抽取 `exporter-framework`。
4. **不要先动**：`monitoring-ctl.sh` 大拆、`install.sh` 编排重写、`services.tsv` 旧 Blackbox 启用、Redis 控制面。

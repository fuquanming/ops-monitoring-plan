# 模块扩展规范（阶段二/三及后续主题）

| 项 | 值 |
|---|---|
| 版本 | v1.0（2026-12-20） |
| 用途 | 说明如何在不改动核心文档/脚本的情况下增加 JVM、中间件、xxl-job、其他服务模块 |

## 1. 核心与模块边界

- **核心（阶段一已冻结）**：`docs/00~06`、三台 OpenResty 统一入口、TLS/mTLS、变量清单、主机监控与监控自身。后续只修缺陷，不为单个业务加特例。
- **模块（每个主题独立目录/文档）**：
  - `docs/modules/<topic>.md`：范围、输入清单、路由/指标/告警/验收/回滚；
  - inventory 清单：`deploy/inventory/<env>.<topic>.tsv`（一行一个目标；环境变量为 `deploy/inventory/<env>.env`）；
  - OpenResty：由清单渲染固定路径（禁止手写重复 location）；
  - Prometheus：模块 job 片段 + 告警规则片段；
  - 验收：模块验收项（编号独立）。

## 2. 模块必须满足的安全约束

1. 只通过目标所在服务器的 OpenResty 9443（或 SERVER3 本机网关）访问；不直连 JVM 业务端口/Exporter 后端。
2. 固定上游、固定路径、只读/必要方法、只允许 GET/HEAD（日志采集等写通道必须单独端口+单独证书+最小路径）。
3. mTLS 客户端证书按身份授权；不信任客户端自报 Header。
4. 无凭据进入 URL/日志/仓库；凭据文件最小权限。
5. 新增目标 = 清单加行 + 重新渲染；不新增核心脚本逻辑/不写死 IP/端口/应用数量。

## 3. 阶段二（JVM 业务 Java）预留接口

- 文档：`docs/modules/jvm.md`（待写）；
- 清单：`deploy/inventory/<env>.jvm.tsv`：应用名、主机角色、应用端口、OpenResty 固定路径、TLS 证书/标签；
- OpenResty 路由：`/metrics/jvm/<app>` → `127.0.0.1:<appPort>/actuator/prometheus`；`/health/jvm/<app>` → `/actuator/health`；
- 应用侧：`micrometer-registry-prometheus`、`management.endpoints.web.exposure.include=health,info,prometheus`、`health.show-details=never`、管理端口优先 127.0.0.1（不改业务端口）；
- Prometheus：`jvm-micrometer` job 走 SERVER1:9443 固定路径；不再保留 SERVER3 直连 JVM 端口；
- 告警：JVM 指标抓取失败、Health 失败、GC/堆/线程按现场指标校准。

## 4. 阶段三（中间件）预留接口

- 文档：`docs/modules/middleware.md`、`docs/modules/xxl-job.md`（待写）；
- 原则：Nacos/RabbitMQ/xxl-job 调度中心（SERVER2）经 SERVER2 OpenResty 固定路径；Redis/xxl-job 执行器（SERVER1）经 SERVER1 OpenResty 固定路径；每个主题独立清单行；
- xxl-job 模块包含：调度中心健康（`/health/xxl-job`）、非法调度 A/B/C 检测（只读 DB + 白名单 + 执行器防火墙/accessToken/拒绝日志告警），白名单路径 `deploy/inventory/<env>.xxljob.allowlist.tsv`；
- 中间件 Exporter 先按“本机回环部署 + OpenResty 固定路径”设计，不向 SERVER3 直接开放中间件端口。

## 5. 新增模块清单模板

- `docs/modules/<topic>.md` 必须包含：范围、输入变量/清单字段、OpenResty 路由、Prometheus job、告警规则、安全约束、验收测试、回滚步骤、现场核实项。
- 每个模块独立评审/验收留档后，再进入下一模块。

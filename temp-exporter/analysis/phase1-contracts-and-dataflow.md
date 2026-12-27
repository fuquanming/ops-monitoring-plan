# Phase 1 契约与数据流（事实梳理）

> 来源：`../phase1/` 当前代码与模板；只读梳理，用于 Phase 2 契约冻结与回归测试基线。

## 1. 清单（Inventory）契约

### 1.1 `hosts.tsv`

列（`deploy/render/render-config.sh` 读取；示例见 `deploy/inventory/hosts.tsv.example`）：

```text
name  role(host|monitor|ca)  ip  gateway_port  cert_cn  san_ip  enabled  [tags...]
```

- 必须恰好 1 个 `role=monitor` 且 `enabled=true`（render-config END 校验）。
- `name` 用于 inventory 关联、路由文件命名、systemd/日志标签。

### 1.2 `jvm.tsv`

列：`app  host  port  route_path  labels  enabled  [upstream_host]`

- `labels` 仅允许 `env/tier/team`；`env` 必填（`dev|test|prod`）；`tier` 可选（`gateway|backend|batch|other`）；`team` 可选（`^[a-z][a-z0-9_-]{1,31}$`）。
- 禁止覆盖系统标签 `app/host/__metrics_path__`；`upstream_host` 默认 `127.0.0.1`。
- 生成：`targets/jvm.json`（job `jvm`）、`targets/jvm-health.json`（job `jvm-health`，经 Blackbox `http_2xx_mtls`）；路由 `route-jvm.conf.tpl`（指标+health 两个 location）。

### 1.3 `middleware.tsv`（阶段三）

列（`deploy/inventory/middleware.tsv.example`、`render-config.sh`）：

```text
name  host  port  route_path  upstream_path  labels  enabled  [upstream_host]  [health_path]
```

- `labels` 仅允许 `component/env/tier/team`；`component`、`env` 必填；禁止覆盖 `name/host/__metrics_path__`。
- 路由命名约定：指标默认 `/metrics/mw/<component>`；健康路由 `/health/mw/<name>`（`health_path` 非空时生成）。
- 保留路径：`/metrics/node`、`/health/jvm/*`、`/health/mw/*` 禁止作为指标 `route_path`。
- 生成：
  - `targets/middleware.json`（job `middleware`；标签含 name/host/component/env/tier/team；`__metrics_path__=route_path`）；
  - `targets/middleware-health.json`（job `middleware-health`；目标 `https://<host>:9443/health/mw/<name>`，`health_path` 为空不生成）；
  - 路由文件 `routes/middleware-<name>.conf`（指标 location + 可选 health location；mTLS+CN+GET）。
- 默认上游：`upstream_host` 用户选 `127.0.0.1` 或内网 IP；Exporter 场景填 `127.0.0.1`。

### 1.4 `services.tsv`（预留，未启用）

列：`job(blackbox-tcp|blackbox-http|blackbox-cert)  name  target  host  enabled`

- `render-config.sh` 已校验并生成 `targets/blackbox-{tcp,http,cert}.json`；
- **当前 `prometheus.yml.tpl` 无对应采集 job**（只有 `blackbox` 自身 + `middleware-health` + `jvm-health`），无告警/看板/verify 检查；`services.tsv.example` 保持无启用行；启用前必须先设计 9443 代理路径/探测语义。

### 1.5 `prod.env`

- 监控配置来源（不 source，`load-config.sh` 读取）；含 SERVER 角色 IP、Docker 网络/网关、端口、探活主机等；旧 `SERVER*_IP` 行需与 `hosts.tsv` 一致（`sync_legacy_env_ip`）。

## 2. 数据流（文字版）

```text
目标机（Linux）：
  node_exporter（127.0.0.1:9100）──┐
  JVM 应用 /actuator/prometheus ──┤ 本机 OpenResty 9443（mTLS+CN+GET）
  Redis Exporter（127.0.0.1:9121）─┤   ├─ /metrics/node
  Nacos / RabbitMQ / xxl-job ─────┘   ├─ /metrics/jvm/<app> + /health/jvm/<app>
                                      ├─ /metrics/mw/<name> + /health/mw/<name>
                                      └─ 路由来自 inventory → render-config --apply --host <host>
监控主机（SERVER3）：
  inventory TSV → render-config → targets/*.json + prometheus.yml + rules/*
  Prometheus ──(HTTPS mTLS 9443)──► 各目标机
  Prometheus ──► Alertmanager ──► webhook-dingtalk ──► 钉钉
  Blackbox ◄── Prometheus /probe（http_2xx_mtls）── 健康探测
  Grafana ◄── Prometheus 查询（看板变量 query_result）
运维控制：
  monitoring-ctl.sh：add/offline/sync/apply/refresh/verify/backup/clean
  install.sh / uninstall.sh：安装/卸载（manifest 精确记录）
```

## 3. 规则/看板契约

- **受管规则**：包内 `deploy/monitor/rules/*.yml` → 宿主机 `/opt/monitoring/etc/prometheus/rules/`；`state/prometheus-rules-managed.list` 记录文件名+sha256；render-config 负责校验/备份/原子替换/删除/回滚/SIGHUP 热加载+API 验证。
- **非受管规则**：宿主机手工 `.yml` 不删除、不修改，显式加入 `rule_files`；与包内同名 fail-closed；卸载保留并提示。
- **告警**：`alerts.yml`（主机/自监控：NodeDown/DiskFull/DiskWillFillIn4h/ClockDrift/InodeLow/FdExhaust/MemLow/SuspiciousSilence/BlackboxDown/NodeTargetsMissing/MonitorComponentDown/InternalCertExpiringSoon）；`rules/jvm.yml`（JvmTargetDown/JvmHealthFail + 注释性能模板）；`rules/middleware.yml`（MiddlewareTargetDown P1/MiddlewareHealthFail P2，无 `absent()`）。
- **Alertmanager**：`group_by: ['alertname','host']`，P0 独立 receiver，P2 降频；NodeDown 抑制同 host P1/P2。
- **看板**：`grafana/dashboards/*.json` 使用 `query_result` 变量（env/host/component/name/detail_name），动态加载/卸载；资产依赖标签/指标名契约（部分指标名待实机核对）。

## 4. 生命周期/安全契约

- **安装/更新**：预检查 → 校验（候选 dry-run/promtool）→ 备份 → 写入 → 启动/重载 → 自检/安全审计 → 失败回滚 → 审计/evidence。
- **manifest**：`state/manifest.list` 记录 file/dir/symlink/user/group/systemd-unit/ufw/docker-*；卸载按清单+白名单精确删除；`uninstall-core.sh` 支持 `*_exporter` 白名单（从包内 `module.conf` 读取）。
- **Exporter 契约**：只监听 `127.0.0.1`；配置 600/root:root；不覆盖非受管同名服务/锚点；安装失败自动回滚；卸载前备份、失败恢复；不修改中间件配置/不重启中间件；固定版本+SHA256 或离线 `--bin`（可选 `--bin-sha256`）。
- **同步契约**：当前无 SSH/SCP；SERVER3 为全局权威源；目标机通过 `inventory-export` 单行 patch / `inventory-export-view` host view 人工同步；`inventory-push` 已禁用；Poll 为后续方向，手动同步长期保留。

# 10 · 阶段二 JVM 监控方案

> 文档状态：**草案（第 5 步独立只读审计完成：初审 2 P1/8 P2 已修复并独立复审通过，P3 已处理/记录；待第 6 步实机验收；不构成 GO）**
> 适用范围：`output/ops-monitoring-plan/phase1/`（旧版 `output/ops-monitoring-plan/deploy/` 不在本次范围）
> 依据：`docs/temp/archive/阶段二说明.md`、`docs/temp/archive/阶段二设计思路.md`、`docs/temp/阶段二1-回复.md`、`docs/temp/10-阶段二-JVM监控-回复.md`、`docs/temp/10-阶段二-JVM监控-回复-ai-回复.md`、`docs/temp/10-阶段二-JVM监控-回复-ai-回复2.md`，以及对 phase1 当前真实代码的只读核对
> 状态标记：`[已核对]` = 已对照当前代码确认；`[已确认]` = 已人工拍板；`[待确认]` = 需人工拍板；`[待实机验证]` = 本机无 Docker/OpenResty/Grafana，需在第 6 步生产验收确认；`[待本地验证]` = 第 4 步本地静态/模拟验证；`[待现场只读核查]` = 本环境无法访问监控服务器，需现场只读命令输出后回填

---

## 1. 目标、范围与原则

### 1.1 目标

在阶段一（主机监控 + 监控栈自身）基础上，交付完整的阶段二 JVM 监控：

1. JVM 指标采集（`/actuator/prometheus`，现有 `jvm` job 继续使用）；
2. JVM 健康检查（`/actuator/health`，经 9443 mTLS 网关 + Blackbox Exporter 独立探测）；
3. 一个动态 Grafana 看板 `jvm.json`：总览 Row（Repeat）+ 详情 Row（单选 `detail_app`），新增/下线 App 不改 Dashboard JSON、不重启 Grafana；
4. JVM 告警规则（可用性告警先启用，性能告警 14 天基线后校准）；
5. 标签规范（`env` 必填，`tier`/`team` 选填，禁止覆盖 `app`/`host`）；
6. rules 文件纳入自动部署/校验/备份/回滚/热加载；
7. **动态加载必须同时支持动态卸载**：App 下线后 targets、健康探测、告警、看板变量/Repeat 面板都能自动消失或恢复；
8. 阶段二文档、验收用例、回滚方案、基线校准流程。

### 1.2 不在本期范围

- 中间件/xxl-job/RDS/外部探测（阶段三）；
- 旧版 `output/ops-monitoring-plan/deploy/` 的任何修改；
- 直接操作生产服务器（生产部署与验收在第 6 步，需审计通过后另行安排）；
- 改变阶段一安全基线（Prometheus `web.enable-admin-api=false`、`web.enable-lifecycle=false` 保持关闭；不新增宿主机监听端口；不恢复主机间 SSH/SCP）。

### 1.3 设计原则（沿用阶段一约束）

- 所有安装产物在 `/opt/monitoring`（可用 `--root` 覆盖）；管理脚本只在安装包，服务器不保留；
- 不静默处理：失败必须给出原因、查哪里、证据；dry-run 不落盘；
- 不依赖 `python3`；脚本/配置统一 LF；
- 动态调整只改 inventory + `apply`，不手工改 `routes/*.conf`、`targets/*.json`；
- 被监控主机与监控主机之间不直连 SSH/SCP，仍用 `inventory-export`/`inventory-merge`/`inventory-export-view`/`inventory-apply-view` 手动同步；
- 修改必须提供文件路径、原因、影响范围、验证方法、回滚方案。

---

## 2. 设计决策摘要

| 编号 | 决策 | 结论 | 状态 |
|---|---|---|---|
| 1 | Health 是否本期纳入 | **是，本期纳入**。`/actuator/prometheus` 由 Prometheus 采集；`/actuator/health` 由 Blackbox Exporter 经 9443 mTLS 探测；新增 `jvm-health` job、`targets/jvm-health.json`、`JvmHealthFail` 告警 | `[已核对]` 可行，实现细节见第 6 节 |
| 2 | Grafana 看板 | 一个 `jvm.json`，内部两个 Row：Row 1 总览（Repeat `app`），Row 2 详情（单选 `detail_app`）；变量 `env`/`host`/`app`/`detail_app` | `[已核对]` 可行；变量写法见 7.2 |
| 3 | 标签规范 | `app`/`host` 系统保留且必填；`env` 必填（`dev`/`test`/`prod`）；`tier` 选填（`gateway`/`backend`/`batch`/`other`）；`team` 选填（`^[a-z][a-z0-9_-]{1,31}$`）；JVM `labels` 仅允许 `env`/`tier`/`team`，禁止覆盖 `app`/`host`；`jvm-add` 增加 env 提示与校验；middleware 保持现有规则 | `[已确认]` Q1–Q4；现场如有 `uat`/`staging` 先核实实际清单再决定；见 5.3 |
| 4 | rules 部署 | 纳入自动部署：`render-config.sh` 从安装包 `deploy/monitor/rules/*.yml` 同步受管规则到 `/opt/monitoring/etc/prometheus/rules/`，参与 promtool 校验、备份、原子更新、回滚、manifest、变更检测；变更后优先 SIGHUP 热加载并验证 `/api/v1/rules`；**Q5：非受管手工 `.yml` 不自动删除，先备份/列差异/识别归属，采用状态清单所有权边界** | `[已确认]` Q5 方向见 9.1；`[已实现]` 第 3 步完成；第 5 步审计修复见 14.9；`[待实机验证]` SIGHUP/API 验证 |
| 5 | 正式文档位置 | `docs/10-阶段二-JVM监控.md`（本文件）；两份 temp 原始文档移入 `docs/temp/archive/` 并注明“已被 docs/10 取代”，不删除原始内容，待正式验收后再决定清理（第 3 步执行） | `[已确认]` Q7 |
| 6 | 动态卸载 | 与动态加载同等要求：监控侧 targets/健康 targets/告警/看板变量与 Repeat 面板自动移除；目标主机 OpenResty 路由按现有手动同步流程清理 | `[已确认]`；`[已核对]` 需修正 Grafana 变量查询，见 7.2/10.4 |

---

## 3. 现状与真实代码核对结论

### 3.1 已具备

- `jvm.tsv` 解析、`jvm-add`、`/metrics/jvm/<app>` 路由、`job="jvm"` file_sd、`upstream_host` 支持均已存在：
  - `deploy/render/render-config.sh:170-189`（jvm 清单校验）、`:255-261`（按主机生成 `jvm-<app>.conf`）；
  - `deploy/render/templates/route-jvm.conf.tpl:2-10`（仅 `/metrics/jvm/<app>` → `/actuator/prometheus`）；
  - `deploy/render/templates/prometheus.yml.tpl:50-59`（`jvm` job，mTLS，`targets/jvm.json`，30 秒 file_sd）；
  - `monitoring-ctl.sh:311-340`（`jvm-add`）；
  - `monitoring-ctl.sh:399-637`（`item-offline`，含备份、回滚、校验 `jvm.json` 移除）。
- `item-offline` / `host-offline` / `inventory-export` / `inventory-merge` / `inventory-export-view` / `inventory-apply-view` 已实现并通过阶段一审计。
- Grafana provisioning：`deploy/monitor/grafana/provisioning/dashboards/default.yml`（30 秒扫描 `/var/lib/grafana/dashboards`，`disableDeletion: true`，`allowUiUpdates: false`）；`install-monitor-stack.sh:27-29` 每次安装/`refresh` 会复制 dashboards；`monitoring-ctl.sh:1240` 的 `refresh` 在监控主机会调用 `install-monitor-stack.sh`。
- 告警链路：`prometheus.yml.tpl:15-19` 已有 `alerting` 指向 `alertmanager:9093`；`deploy/monitor/alerts.yml` 为阶段一主机/监控自身规则；`deploy/monitor/alertmanager.yml:15-41` 按 `alertname/host` 分组，P1 默认、P2 降频，NodeDown 抑制同主机 P1/P2。

### 3.2 当前缺口（必须在本期补齐）

| 缺口 | 代码证据 | 影响 |
|---|---|---|
| 无 JVM 看板 | `deploy/monitor/grafana/dashboards/` 仅有 `hosts.json`、`overview.json` | Grafana 看不到 JVM 指标 |
| 无 JVM 告警规则 | `deploy/monitor/alerts.yml` 无 `job="jvm"` 规则；无 `rules/` 目录 | 应用宕机/健康失败无告警 |
| 无 health 路由/探测 | `route-jvm.conf.tpl` 只有 `/metrics/jvm/<app>`；`blackbox.yml:5-22` 无 mTLS 模块；`docker-compose.yml:124-126` blackbox 未挂证书目录（且 `$P1_TLS` 含 OpenResty `server.key`，不可整体挂载）；`prometheus.yml.tpl` 无 `jvm-health` job | `/actuator/health` 未纳入监控 |
| rules 无法自动部署 | `render-config.sh:274-278` 只扫描宿主机 `$P1_PROM_DIR/rules` 生成 `rule_files`；`install-monitor-stack.sh:24-32` 不复制 `deploy/monitor/rules/`；`render-config.sh:368-410` 不备份/不写入/不回滚 rules；`main_changed`（`:383-385`）只看 `prometheus.yml`/`alerts.yml` | 规则放安装包不会生效；仅改规则内容不会触发加载 |
| 配置更新靠重启 | `render-config.sh:398-406` 使用 `docker compose restart prometheus`；`docker-compose.yml:21-29` 未启用 lifecycle API（安全基线 `verify.sh:172-175` 强制 false） | 规则更新会重启 Prometheus；应改用 SIGHUP 热加载 |
| 标签可覆盖基础标签 | `render-config.sh:95-127` 的 `build_labels` 在 `:118` 允许 `labels` 覆盖 `app`/`host`；重复键静默后者覆盖前者（`:109-110`）；无 `env` 必填/允许值校验 | 标签错乱会导致看板/告警/路由不一致 |
| `jvm-add` 无 env/tier/team 提示 | `monitoring-ctl.sh:311-340` 仅自由填写 `labels` | 无法保证标签规范落地 |
| 动态卸载不完整 | `monitoring-ctl.sh:611-616` 只校验 `jvm.json`，未校验新增的 `jvm-health.json`；`label_values` 按看板时间范围查询会残留已下线 app | 下线后健康 target 可能残留、看板变量/Repeat 面板长时间不消失 |
| blackbox 配置不重载 | `install-monitor-stack.sh` 仅 `docker compose up -d`；后续只改 `blackbox.yml` 内容不会触发重载/重建 | 修改 mTLS 模块后不生效 |

---

## 4. 总体架构与数据流

### 4.1 指标采集链路（已有，保持）

```text
应用（Spring Boot，upstream_host:admin_port）
  └─ /actuator/prometheus
        ▲ HTTP（本机/内网）
SERVER1 OpenResty 9443（mTLS，CN=prometheus，仅 GET）
  └─ location = /metrics/jvm/<app> → http://<upstream_host>:<admin_port>/actuator/prometheus
        ▲ HTTPS + 客户端证书（ca.crt / prometheus.crt / prometheus.key）
SERVER3 Prometheus（job="jvm"）
  └─ file_sd targets/jvm.json（app/host/env[/tier/team]、__metrics_path__=/metrics/jvm/<app>）
```

### 4.2 健康检查链路（本期新增）

```text
应用（Spring Boot，upstream_host:admin_port）
  └─ /actuator/health
        ▲ HTTP
SERVER1 OpenResty 9443（mTLS，CN=prometheus，仅 GET）
  └─ location = /health/jvm/<app> → http://<upstream_host>:<admin_port>/actuator/health
        ▲ HTTPS + 客户端证书（Blackbox 容器挂载最小证书目录 /opt/monitoring/etc/blackbox/tls，仅 ca.crt/prometheus.crt/prometheus.key）
SERVER3 Blackbox Exporter（container blackbox:9115，模块 http_2xx_mtls）
  └─ GET /probe?module=http_2xx_mtls&target=https://<host>:9443/health/jvm/<app>
        ▲ HTTP（Docker 内部网络 monitoring）
SERVER3 Prometheus（job="jvm-health"，metrics_path=/probe）
  └─ file_sd targets/jvm-health.json（targets=[blackbox:9115]，__param_target=健康 URL，app/host/env 标签）
  └─ 结果指标 probe_success / probe_duration_seconds
```

说明：
- 不新增宿主机监听端口；Blackbox 仍只在 Docker 内部网络，不发布到宿主机（`docker-compose.yml:126`）。
- Blackbox 访问 SERVER1:9443 的源地址为 SERVER3 出口 IP，沿用现有 `allow from <SERVER3_IP> to 9443` 规则，无需新增 ufw。
- Blackbox 容器需要读取 Prometheus 客户端证书（`ca.crt`、`prometheus.crt`、`prometheus.key`），安全影响见第 14 节。

### 4.3 告警链路（已有，扩展规则）

```text
Prometheus rules/jvm.yml（jvm-availability / jvm-baseline）
  → Alertmanager（group_by: alertname, host；NodeDown 抑制同主机 P1/P2）
  → webhook-dingtalk（P1 默认机器人 / P2 降频）
```

---

## 5. 应用接入规范

### 5.1 应用侧要求

1. 依赖：Spring Boot Actuator + Micrometer Prometheus Registry；暴露 `health,prometheus` 端点；
2. `/actuator/prometheus` 提供标准 Micrometer 指标（名称以实际输出为准，见 5.5）；
3. `/actuator/health` 返回健康状态：
   - 正常时 HTTP **200**，响应体顶层 `status` 为 `UP`；
   - 异常时 HTTP **503**（Spring Boot 默认 `DOWN`/`OUT_OF_SERVICE` → 503；若应用自定义过 `management.endpoint.health.status.http-mapping` 必须确认仍为 503，或明确接受 body 检测，见 6.4）；
   - `management.endpoint.health.show-details=never`（默认），不得向探测端泄露数据库/中间件组件明细；
   - Health 包含哪些组件由应用决定；Health DOWN 不等于业务完全不可用，告警文案需注明“查看应用健康组件”；
4. 管理端口可绑定 `127.0.0.1` 或内网 IP；绑定内网 IP 时在 `jvm.tsv` 的 `upstream_host` 填该 IP；监控不修改/不代管上游主机 ufw；
5. 应用新增/修改无需改监控安装包，只需走第 10 节流程。

### 5.2 `jvm.tsv` 字段与校验

列保持兼容（6 列或 7 列，不新增列，避免破坏 `inventory-export/merge/view` 格式）：

```text
app	host	admin_port	route_path	labels	enabled	[upstream_host]
```

| 列 | 校验规则（现有 + 新增） | 状态 |
|---|---|---|
| `app` | `^[A-Za-z0-9_-]+$`；启用行中全局唯一 | 现有 `render-config.sh:177-179` |
| `host` | 必须是 `hosts.tsv` 中启用主机 | 现有 `render-config.sh:180` |
| `admin_port` | 1–65535 | 现有 `render-config.sh:181` |
| `route_path` | 以 `/` 开头，仅 `[A-Za-z0-9_./-]`，不含 `..`，启用行中唯一；**新增禁止**等于 `/metrics/node` 或以 `/health/jvm/` 开头（避免与固定 health 路由冲突） | 现有 `:182-184`；新增校验 `[待本地验证]` |
| `labels` | 格式 `k=v;k2=v2`；**JVM 仅允许** `env`、`tier`、`team`；禁止重复键；禁止 `app`/`host`（基础标签）及 `__` 前缀；`env` 必填；允许值见 5.3 | 现有 `:95-127`；新增校验 `[待本地验证]` |
| `enabled` | `true`/`false`；`false` 行跳过且不参与 targets/路由（动态卸载基础） | 现有 `render-config.sh:173-176` |
| `upstream_host` | 可选第 7 列，默认 `127.0.0.1`；IPv4 | 现有 `render-config.sh:174-175` |

**注意**：校验仅对 `enabled=true` 行生效（与现有代码一致，`render-config.sh:176` 先跳过禁用行）；禁用行保留历史内容，不阻塞 apply。

### 5.3 标签规范（Q1–Q4 `[已确认]`）

| 标签 | 必填 | 说明 | 允许值/格式（已确认） | 状态 |
|---|---|---|---|---|
| `app` | 是 | 唯一应用标识（系统生成，来自第 1 列） | `^[A-Za-z0-9_-]+$` | `[已核对]` |
| `host` | 是 | 所在主机（系统生成，来自第 2 列） | `hosts.tsv` 主机名 | `[已核对]` |
| `env` | **是** | 环境标识 | 暂定枚举：`dev`、`test`、`prod`（Q1；现场如存在 `uat`/`staging`，先核实实际清单再决定是否加入，不预先扩大范围） | `[已确认]` |
| `tier` | 否 | 应用层级 | 枚举：`gateway`、`backend`、`batch`、`other`（Q2） | `[已确认]` |
| `team` | 否 | 责任团队 | `^[a-z][a-z0-9_-]{1,31}$`（2–32 位小写字母/数字/`_`/`-`）（Q3） | `[已确认]` |

实现约定：
- 基础标签（`app`/`host`/`__metrics_path__`）由程序生成，`labels` 字段不得覆盖（Q4：JVM 的 `labels` 仅允许 `env`、`tier`、`team`；middleware 保持现有规则，不新增白名单限制）；
- `env` 在 `labels` 中填写，解析后输出为 target 标签 `env`；`tier`/`team` 同理输出（仅填写时出现）；
- **空值约定**：`tier`/`team` 未确认或无明确归属时**省略该键**，不要写 `tier=-` / `team=-` 之类的占位值；整个 `labels` 字段为 `-` 仅表示“无任何标签”，但启用 JVM 行因 `env` 必填，不能为 `-`；
- `jvm-add` 交互顺序调整为：`app` → `host` → `admin_port` → `upstream_host` → `route_path` → `env`（必填+允许值校验）→ `tier`（可空；空则省略；有值则允许值校验）→ `team`（可空；空则省略；有值则格式校验）→ 组装 `labels`（仅包含有值的键，顺序 `env[;tier][;team]`）；
- 手工编辑 `jvm.tsv` 同样受 `render-config.sh` 校验约束，非法时输出 `[清单错误] jvm.tsv:行号 ...` 且不修改任何文件；
- 示例更新：`deploy/inventory/jvm.tsv.example` 注释行改为带 `env`（必填）与可选 `tier`/`team` 的示例；
- **Q8 现场证据已取得，但 `env`/`tier`/`team` 取值未人工确认前不得修改现有 `jvm.tsv`**：`gateway` 行现有 `labels=-`（无 env/tier/team），具体取值待确认，见 5.4/14.6。

### 5.4 现有数据迁移前置（Q8 现场证据已取得，`env`/`tier`/`team` 待人工确认）

**现场只读核查结果（SERVER3，2026-12-23 回传，已证实）**：

| 项目 | 现场输出（摘要） | 结论 |
|---|---|---|
| `jvm.tsv` 文件 | `-rw-r--r-- 1 root root 623 Dec 23 16:16 /opt/monitoring/etc/inventory/jvm.tsv` | 存在 |
| `gateway` 行 | `line=7 NF=7`：`col1=[gateway]`、`col2=[server1]`、`col3=[8080]`、`col4=[/metrics/jvm/gateway]`、`col5=[-]`、`col6=[true]`、`col7=[192.168.1.2]` | `labels=-`（**无 `env`/`tier`/`team`**）；`enabled=true`；`admin_port=8080`；`upstream_host=192.168.1.2` |
| `hosts.tsv` server1 行 | `line=5`：`server1	host	192.168.1.2	9443	server1	192.168.1.2	true` | server1 IP `192.168.1.2`，gateway_port `9443`，SAN `192.168.1.2`，启用 |
| `targets/jvm.json` | `targets: ["192.168.1.2:9443"]`；`labels: {"app":"gateway","host":"server1","__metrics_path__":"/metrics/jvm/gateway"}` | 当前 target 仅含 `app`/`host`/`__metrics_path__`，无 `env`/`tier`/`team` |
| Prometheus 查询 | `up{job="jvm",app="gateway"}` 值为 `1`；series 标签仅 `app=gateway, host=server1, instance=192.168.1.2:9443, job=jvm` | 采集 UP；当前无 `env`/`tier`/`team` 标签 |

**状态与门禁**：
- **已证实**：现有 `gateway` 行字段与标签如上；当前 target/Prometheus 标签无 `env`/`tier`/`team`；采集 `up=1`；
- **取值方式（已明确）**：`env`/`tier`/`team` 具体取值由人工在添加/填写 `jvm.tsv` 时决定，**不作为代码实施前置门禁**；`env` 必填（`dev`/`test`/`prod`），`tier`/`team` 确认后填写、不确定或无归属就留空省略；现场是否存在 `uat`/`staging` 清单项需另行核实；**不推断、不代填**；
- **未执行**：本轮未修改现有 `jvm.tsv`、未生成迁移 patch；
- **升级影响**：新校验要求启用 JVM 行必须带 `env`；当前第 7 行 `labels=-`，升级后首次 `apply` 会报 `[清单错误] jvm.tsv:7` 并拒绝写入（fail-closed），因此迁移（由人工填写 `env` 后）必须先于新包 apply；填写后先 `apply --dry-run` 校验。

**后续处理顺序（人工确认实际值后直接填写 `jvm.tsv`，最简单稳妥）**：
1. 人工确认实际值：`env` 必填（`dev`/`test`/`prod` 之一）；`tier`/`team` 确认后填写，不确定/无明确归属就**留空（省略该键）**，不需要为可选标签编造值；
2. 备份 `/opt/monitoring/etc/inventory/jvm.tsv` 后，直接编辑第 7 行 `labels` 列（第 5 列）：仅写 `env=<确认值>`，如有确认的 `tier`/`team` 追加 `;tier=<值>` / `;team=<值>`；**不要写 `team=-` 占位**。仅格式示例（**不代表 gateway 实际属性，未确认前不得填写**）：
   ```text
   env=prod
   env=prod;tier=gateway
   env=prod;tier=gateway;team=ops
   ```
   对应整行格式（字段用 Tab 分隔，端口/route_path/upstream_host 保持现场值不变）：
   ```text
   gateway	server1	8080	/metrics/jvm/gateway	env=<已确认值>[;tier=<已确认值>][;team=<已确认值>]	true	192.168.1.2
   ```
3. 填写后先执行只读预览校验：`sudo bash /tmp/phase1/monitoring-ctl.sh apply --dry-run`（确认 `jvm.tsv` 校验通过、不修改任何文件/不重启），再考虑正式 `apply`；
4. 如使用现有单行同步流程也可：`inventory-export`/`inventory-merge --replace`（自动备份到 `backups/pre-inventory-merge-*`），但直接编辑 + 先 dry-run 是最简方式；**当前不生成任何迁移 patch，不修改现有清单**。

### 5.5 指标名与版本差异（`[待实机验证]`）

Micrometer 不同版本指标名/标签可能略有差异，实施和验收时以应用实际 `/actuator/prometheus` 输出为准：

- 内存：`jvm_memory_used_bytes{area="heap|nonheap",id="..."}`、`jvm_memory_max_bytes`（**可能为 `-1`**，表示未设上限，看板/规则必须过滤 `> 0`）；
- GC：`jvm_gc_pause_seconds_count`、`jvm_gc_pause_seconds_sum`，标签可能有 `action`/`cause`/`gc`，`action` 取值随版本/GC 类型不同（如 `end of major GC`、`end of GC pause`），Full GC 规则需实测确认；
- 线程：`jvm_threads_live_threads`、`jvm_threads_daemon_threads`、`jvm_threads_peak_threads`；
- 类加载：`jvm_classes_loaded_classes`；
- 进程：`process_cpu_usage`（0–1 比值，不是百分比）、`process_uptime_seconds`、`process_open_fds`。

---

## 6. Health 监控设计

### 6.1 路由（`deploy/render/templates/route-jvm.conf.tpl`）

在同一 `jvm-<app>.conf` 中增加第二个固定 location，与指标路由同文件生成/删除：

```nginx
location = @@ROUTE_PATH@@ {
    if ($ssl_client_verify != "SUCCESS") { return 403; }
    if ($ssl_client_s_dn !~ "(^|,)CN=@@CLIENT_CN@@(,|$)") { return 403; }
    limit_except GET { deny all; }
    proxy_pass http://@@UPSTREAM_HOST@@:@@ADMIN_PORT@@/actuator/prometheus;
    proxy_connect_timeout 5s;
    proxy_read_timeout 15s;
    proxy_buffering off;
}
location = /health/jvm/@@APP@@ {
    if ($ssl_client_verify != "SUCCESS") { return 403; }
    if ($ssl_client_s_dn !~ "(^|,)CN=@@CLIENT_CN@@(,|$)") { return 403; }
    limit_except GET { deny all; }
    proxy_pass http://@@UPSTREAM_HOST@@:@@ADMIN_PORT@@/actuator/health;
    proxy_connect_timeout 5s;
    proxy_read_timeout 15s;
}
```

- 9443 网关已有 `include @@ROUTES_DIR@@/*.conf;`（`gateway-9443.conf.tpl:50`），无需改网关模板；
- health 路径固定 `/health/jvm/<app>`，不新增 `jvm.tsv` 列；
- `render-config.sh` 校验 `route_path` 不得与 `/metrics/node` 或 `/health/jvm/*` 冲突（见 5.2）；
- 路由文件随 `jvm-<app>.conf` 一起生成/删除；目标主机清理仍按现有 `inventory-export-view` + `inventory-apply-view` + `apply --host <host>` 流程（`monitoring-ctl.sh` 现有提示）。

### 6.2 Blackbox mTLS 模块与证书挂载

`deploy/monitor/blackbox.yml` 新增模块（保留现有 `http_2xx`/`tcp_connect` 供阶段三使用）：

```yaml
  http_2xx_mtls:
    prober: http
    timeout: 5s
    http:
      valid_http_versions: ["HTTP/1.1", "HTTP/2.0"]
      valid_status_codes: [200]
      method: GET
      follow_redirects: false
      preferred_ip_protocol: ip4
      ip_protocol_fallback: false
      tls_config:
        ca_file: /etc/blackbox_exporter/tls/ca.crt
        cert_file: /etc/blackbox_exporter/tls/prometheus.crt
        key_file: /etc/blackbox_exporter/tls/prometheus.key
      fail_if_body_matches_regexp:
        - '"status"\s*:\s*"(DOWN|OUT_OF_SERVICE)"'
```

`deploy/monitor/docker-compose.yml` 的 `blackbox` 与 `prometheus` 服务均改为挂载**最小证书目录**（**不挂载整个 `../../tls`**）：

```yaml
      # blackbox
      - ../../etc/blackbox/tls:/etc/blackbox_exporter/tls:ro
      # prometheus
      - ../../etc/prometheus/tls:/etc/prometheus-tls:ro
```

**最小证书目录设计（响应风险 1 + 第 5 步审计 P1-1/P2-4）**：
- **先确认现有 `$P1_TLS`（`/opt/monitoring/tls`）内容**（`deploy/install/install-certs.sh:124-133` 已核对）：包含 `ca.crt`(644)、`server.crt`(644)、`server.key`(600)，监控主机另有 `prometheus.crt`(644)、`prometheus.key`(600)。其中 `server.key` 是 OpenResty 9443 服务端私钥，**不能整体挂载给 Blackbox 或 Prometheus**；
- 新增两个独立最小目录（`deploy/common/paths.sh` 定义 `P1_BLACKBOX_TLS="$P1_BLACKBOX_DIR/tls"`、`P1_PROM_TLS="$P1_PROM_DIR/tls"`），**各自只包含**：
  - `ca.crt`（644）
  - `prometheus.crt`（644）
  - `prometheus.key`（600）
  - 目录权限 700 root:root；不包含 `server.crt`/`server.key`/`ca.key` 或任何其他条目；
- **创建/同步**：`install-monitor-stack.sh` 对两个目录执行 `chmod 700`、校验无白名单外条目（发现即 fail-closed，不自动删除）、仅复制上述 3 个文件（`install -m 644/600`）；源文件缺失时 `die` 明确报错；`manifest_add dir/file` 记录；`refresh` 时重新复制（证书轮换后同步）；文件内容变化时按下方说明重启 blackbox；
- 容器内可见范围仅对应最小目录的 3 个文件；`verify.sh` 增加检查：两个目录/文件/权限正确、目录无额外条目（含 `server.key`/`server.crt` 等）、compose 挂载路径为最小目录而非整个 `tls/`、运行中 `docker inspect` Mounts 未挂载 `$P1_TLS` 整体；
- 实机验收需检查 `docker inspect blackbox`/`prometheus` 的 Mounts 与容器内文件列表，确认未挂载 `$P1_TLS` 整体、无 `server.key`（FT-42）。

说明：
- `tls_config` 与 `fail_if_body_matches_regexp` 在 `prom/blackbox-exporter:v0.25.0` 的支持情况 `[待实机验证]`（第 6 步用容器启动 + 实际探测确认；若不支持 body 正则，则仅依赖 HTTP 503 状态码，并在应用侧确认 status mapping）；
- 容器默认 root、`cap_drop: [ALL]`，可读取 600 的 `prometheus.key`；最小目录仅暴露 Prometheus 客户端证书与 CA，不暴露 OpenResty 服务端私钥；剩余风险见第 14 节；
- blackbox 配置内容变化不会自动被运行中容器读取（bind mount 内容变化不触发容器重建）：`install-monitor-stack.sh` 需在复制 `blackbox.yml` 前记录旧哈希，复制后若内容变化且容器原本在运行，则在 `docker compose up -d` 后执行重载/重启（优先尝试 `docker kill -s HUP blackbox`，`[待实机验证]` v0.25.0 是否支持；不支持则 `docker compose restart blackbox`），并在 `verify.sh`/验收中确认 `up{job="blackbox"} == 1` 与 `probe_success` 恢复。`JvmHealthFail` 的 `for: 2m` 用于容忍短暂重载抖动。

### 6.3 Prometheus `jvm-health` job 与 targets

`deploy/render/templates/prometheus.yml.tpl` 新增：

```yaml
  # JVM 健康检查：Prometheus → blackbox /probe（mTLS）→ 各主机 9443 /health/jvm/<app>
  - job_name: jvm-health
    metrics_path: /probe
    params:
      module: [http_2xx_mtls]
    file_sd_configs:
      - files: ['/etc/prometheus/targets/jvm-health.json']
        refresh_interval: 30s
    relabel_configs:
      - source_labels: [__address__]
        target_label: __param_target
      - source_labels: [__param_target]
        target_label: instance
      - target_label: __address__
        replacement: blackbox:9115
```

`render-config.sh` 从 `jvm.tsv` 启用行同时生成 `targets/jvm-health.json`（与 `jvm.json` 同一轮渲染，保证同步增删）：

```json
[
  {
    "targets": ["https://server1:9443/health/jvm/gateway"],
    "labels": {"app":"gateway","host":"server1","env":"prod","tier":"gateway"}
  }
]
```

- URL 中主机地址取自 `hosts.tsv` 的 `target_of(host)`（与现有 `jvm` job 一致：监控主机用 SAN，业务主机用 IP）和该主机 `gateway_port`；
- 标签与 `targets/jvm.json` 保持一致（`app`/`host`/`env`/可选 `tier`/`team`），便于看板/告警按同一维度关联；
- Prometheus 只访问 `blackbox:9115`（HTTP），mTLS 客户端证书由 Blackbox 提供；
- `render-config.sh` 的 dry-run 摘要需输出 `jvm-health=N`（`[待本地验证]`）。

### 6.4 状态码与响应体要求（`[待实机验证]`）

- 正常：经 9443 mTLS 网关 `curl` `/health/jvm/<app>` 返回 **200**，body 仅含聚合状态（如 `{"status":"UP"}`），不含数据库/中间件组件明细；
- 异常：应用 Health 为 DOWN/OUT_OF_SERVICE 时返回 **503**（Spring Boot 默认映射；若应用自定义映射返回 200，则依赖 `fail_if_body_matches_regexp` 检测 body 中的 `DOWN`/`OUT_OF_SERVICE`）；
- 验收时必须在测试环境或维护窗口模拟 DOWN（如停止依赖组件或使用测试应用）验证 503/body 检测能触发 `probe_success=0` 与 `JvmHealthFail`；生产环境只验证正常 200 与 body 不含组件明细，避免影响业务。

### 6.5 健康检查的告警与验证

- 告警：`probe_success{job="jvm-health"} == 0`（`JvmHealthFail`，见第 8 节）；
- `verify.sh` 新增（仅当存在启用 JVM 行时执行）：`targets/jvm-health.json` 存在且 JSON 合法（现有 targets JSON 检查循环 `verify.sh:184-197` 会自动覆盖）；Prometheus `probe_success{job="jvm-health"}` 与启用 JVM 数量一致且为 1（轮询等待，类似 node targets 检查 `verify.sh:199-222`）；规则组已加载（见 9.5）；
- 动态卸载：`item-offline jvm <app>` 校验 `jvm-health.json` 中该 app 已消失（`monitoring-ctl.sh` 新增），失败回滚；见第 10 节。

---

## 7. Grafana 看板设计

### 7.1 文件与加载

- 新增 `deploy/monitor/grafana/dashboards/jvm.json`：`uid: "et-jvm"`，`title: "ET 监控 · JVM"`，`schemaVersion: 39`，`editable: false`，`refresh: "30s"`，`time: now-6h ~ now`，`datasource.uid: "prometheus"`（与 `hosts.json`/`overview.json` 风格一致）；
- 通过现有 provisioning 自动加载（`default.yml`：`updateIntervalSeconds: 30`，`allowUiUpdates: false`，`disableDeletion: true`）；
- 首次新增文件需随安装包上传并执行 `refresh`（监控主机 `refresh` → `install-monitor-stack.sh` 复制 dashboards，`monitoring-ctl.sh:1240`），Grafana 30 秒内自动加载，无需重启 Grafana；
- 新增/下线 App **不需要**修改 `jvm.json`。

### 7.2 变量（支持动态加载与动态卸载）

**关键修正**：`label_values(up{job="jvm"}, app)` 按看板时间范围查询，已下线 app 的 `up` 序列在 TSDB 中仍存在，变量选项/Repeat 面板会残留数小时，不满足动态卸载。改用 Grafana **即时查询** `query_result(...)` + 正则提取（查询在“当前时刻”执行，target 移除/序列 stale 后即消失）：

| 变量 | 类型 | 查询 | 正则 | 选项 | 说明 |
|---|---|---|---|---|---|
| `env` | query | `query_result(count by (env) (up{job="jvm"}))` | `/env="([^"]+)"/` | multi=true, includeAll=true, allValue=`.*`, refresh=2, sort=1 | 环境筛选 |
| `host` | query | `query_result(count by (host) (up{job="jvm",env=~"$env"}))` | `/host="([^"]+)"/` | multi=true, includeAll=true, allValue=`.*`, refresh=2, sort=1 | 服务器筛选（依赖 env） |
| `app` | query | `query_result(count by (app) (up{job="jvm",env=~"$env",host=~"$host"}))` | `/app="([^"]+)"/` | multi=true, includeAll=true, allValue=`.*`, refresh=2, sort=1 | 总览 Repeat 与筛选（依赖 env/host） |
| `detail_app` | query | `query_result(count by (app) (up{job="jvm",env=~"$env",host=~"$host"}))` | `/app="([^"]+)"/` | multi=false, includeAll=false, refresh=2, sort=1 | 详情 Row 单选应用（依赖 env/host） |

说明与 `[待实机验证]`：
- Grafana 11.1.4 的 `query_result` 变量返回形如 `{app="gateway"} 1`，正则捕获组提取 app 值；`allValue: ".*"` 确保 All 与 PromQL `=~` 配合；
- 变量 `refresh: 2`（时间范围变化时刷新）与看板 `refresh: "30s"` 自动刷新联动需在实机确认；若自动刷新不触发变量刷新，验收时以“刷新页面/切换时间范围”为准并在第 6 步确认是否调整 `refresh` 设置；
- 变量查询均为即时查询，不再受看板时间范围历史序列影响；target 从 file_sd 移除后，序列 stale/超过 5 分钟 lookback 即从变量消失（通常 ≤30–60 秒，最坏约 5 分钟）；
- 如果某 app 被手动勾选后下线，Grafana 可能保留旧选中值直到变量刷新/切回 All；验收需覆盖默认 All 与手动勾选两种场景；
- 不使用 `label_values`，避免残留。

### 7.3 Row 1：JVM 应用总览（Repeat `app`）

- Row 标题 `JVM 应用总览`（`type: "row"`，`collapsed: false`）；
- 顶部汇总（不 Repeat）：
  - `JVM 应用数`：`count(up{job="jvm",env=~"$env",host=~"$host"})`（stat）；
  - `JVM 抓取 UP 数`：`count(up{job="jvm",env=~"$env",host=~"$host"} == 1)`（stat）；
  - `JVM 健康 UP 数`：`count(probe_success{job="jvm-health",env=~"$env",host=~"$host"} == 1)`（stat）；
  - `JVM 健康失败数`：`count(probe_success{job="jvm-health",env=~"$env",host=~"$host"} == 0)`（stat，阈值 0 绿 / >0 红）。
- 以下面板设置 `repeat: "app"`、`repeatDirection: "h"`、`maxPerRow: 3`（布局可在第 6 步微调），标题带 `$app`（如 `抓取状态 · $app`），查询统一带 `job="jvm"`、`env=~"$env"`、`host=~"$host"`、`app=~"$app"`：

| 面板 | 类型 | 查询示例 | 说明 |
|---|---|---|---|
| 抓取状态 | stat | `up{job="jvm",env=~"$env",host=~"$host",app=~"$app"}` | 1 绿 / 0 红 |
| 健康检查 | stat | `probe_success{job="jvm-health",env=~"$env",host=~"$host",app=~"$app"}` | 1 绿 / 0 红 |
| Heap 使用率 | timeseries/gauge | `sum by (app) (jvm_memory_used_bytes{job="jvm",...,app=~"$app",area="heap"}) / clamp_min(sum by (app) (jvm_memory_max_bytes{job="jvm",...,app=~"$app",area="heap"} > 0), 1)` | 单位 percentunit；`max_bytes=-1` 已由 `> 0` 过滤 |
| GC 时间占比 | timeseries | `sum by (app) (rate(jvm_gc_pause_seconds_sum{job="jvm",...,app=~"$app"}[5m]))` | 秒/秒，显示为百分比；GC 停顿占比 |
| 线程数 | timeseries | `max by (app) (jvm_threads_live_threads{job="jvm",...,app=~"$app"})` | 存活线程 |
| 进程 CPU | timeseries | `max by (app) (process_cpu_usage{job="jvm",...,app=~"$app"})` | 0–1 比值，单位 percentunit |
| 运行时间 | stat | `max by (app) (process_uptime_seconds{job="jvm",...,app=~"$app"})` | 单位 s |

### 7.4 Row 2：JVM 应用详情（单选 `detail_app`）

- Row 标题 `JVM 应用详情`（`type: "row"`，`collapsed: false`）；
- 所有查询带 `job="jvm"`、`env=~"$env"`、`host=~"$host"`、`app="$detail_app"`（health 查询用 `job="jvm-health"`）；标题/图例标注 `$detail_app`：

| 面板 | 类型 | 查询示例 | 说明 |
|---|---|---|---|
| 抓取/健康状态 | stat | `up{job="jvm",app="$detail_app"}`、`probe_success{job="jvm-health",app="$detail_app"}` | 1 绿 / 0 红 |
| 堆内存（按 pool） | timeseries | `jvm_memory_used_bytes{job="jvm",app="$detail_app",area="heap"}`（图例 `{{id}}`）；上限：`jvm_memory_max_bytes{job="jvm",app="$detail_app",area="heap"} > 0`（图例 `{{id}} max`） | 趋势 |
| 非堆内存 | timeseries | `jvm_memory_used_bytes{job="jvm",app="$detail_app",area="nonheap"}`（图例 `{{id}}`） | 趋势 |
| GC 次数/耗时 | timeseries | `sum by (action) (rate(jvm_gc_pause_seconds_count{job="jvm",app="$detail_app"}[5m]))`；`sum by (action) (rate(jvm_gc_pause_seconds_sum{job="jvm",app="$detail_app"}[5m]))` | `action` 取值以实际指标为准 |
| 线程 | timeseries | `jvm_threads_live_threads{job="jvm",app="$detail_app"}`、`jvm_threads_daemon_threads{...}`、`jvm_threads_peak_threads{...}` | 图例按指标名 |
| 进程 CPU | timeseries | `process_cpu_usage{job="jvm",app="$detail_app"}` | percentunit |
| 运行时间 | stat/timeseries | `process_uptime_seconds{job="jvm",app="$detail_app"}` | 重启观察 |
| 类加载 | timeseries | `jvm_classes_loaded_classes{job="jvm",app="$detail_app"}` | |
| 打开句柄 | timeseries | `process_open_fds{job="jvm",app="$detail_app"}` | |
| Health 探测耗时 | timeseries | `probe_duration_seconds{job="jvm-health",app="$detail_app"}` | 可选 |

### 7.5 动态加载/卸载行为

- **新增 app**：Prometheus 抓到 `up{job="jvm",app="<新app>"}` → 看板变量即时查询发现新 app → 总览 Repeat 面板自动出现；详情变量 `detail_app` 选项自动增加；**不改 Dashboard JSON、不重启 Grafana**；
- **下线 app**：`item-offline` 后 file_sd 移除 target → `up`/`probe_success` 序列 stale → 变量即时查询不再返回该 app → 总览 Repeat 面板与详情选项自动消失；告警 `JvmTargetDown`/`JvmHealthFail` 自动恢复；
- 若看板当前时间范围停留在历史区间，变量仍按“当前时刻”即时查询，不因历史序列残留；若用户手动选中了已下线 app，切回 All 或刷新变量即可（`[待实机验证]`）；
- 以上行为在第 6 步用真实 Grafana 验证；本机仅做 JSON 语法/结构静态校验。

---

## 8. 告警与基线设计

### 8.1 规则文件

新增 `deploy/monitor/rules/jvm.yml`（受管规则目录，见第 9 节），包含两个启用的规则组：

```yaml
groups:
  - name: jvm-availability
    rules:
      - alert: JvmTargetDown
        expr: up{job="jvm"} == 0
        for: 1m
        labels:
          severity: P1
        annotations:
          summary: "JVM 应用 {{ $labels.app }}（{{ $labels.host }}）指标采集失败"
          impact: "Prometheus 无法抓取该应用的 JVM 指标，容量与故障判断失真"
          action: "1) 检查应用进程与端口 2) 检查本机 9443 路由 jvm-<app>.conf 与 OpenResty 3) 查看 Prometheus targets 与 OpenResty 9443 访问/错误日志"
          owner: "运维"
      - alert: JvmHealthFail
        expr: probe_success{job="jvm-health"} == 0
        for: 2m
        labels:
          severity: P2
        annotations:
          summary: "JVM 应用 {{ $labels.app }}（{{ $labels.host }}）健康检查失败"
          impact: "应用 /actuator/health 返回非 200 或状态为 DOWN，可能依赖组件异常"
          action: "1) 通过 9443 mTLS 网关请求 /health/jvm/<app> 查看状态码 2) 检查应用健康组件（数据库/缓存等）3) 确认应用日志与依赖状态"
          owner: "运维"
  - name: jvm-baseline
    rules:
      - record: jvm:heap_used:ratio
        expr: sum by (app, host, env) (jvm_memory_used_bytes{job="jvm",area="heap"}) / clamp_min(sum by (app, host, env) (jvm_memory_max_bytes{job="jvm",area="heap"} > 0), 1)
      - record: jvm:gc_pause:ratio
        expr: sum by (app, host, env) (rate(jvm_gc_pause_seconds_sum{job="jvm"}[5m]))
      - record: jvm:gc_count:rate
        expr: sum by (app, host, env) (rate(jvm_gc_pause_seconds_count{job="jvm"}[5m]))
      - record: jvm:threads:live
        expr: max by (app, host, env) (jvm_threads_live_threads{job="jvm"})
      - record: jvm:cpu:ratio
        expr: max by (app, host, env) (process_cpu_usage{job="jvm"})
```

说明：
- 可用性告警只用 `up{job="jvm"} == 0` 与 `probe_success{job="jvm-health"} == 0`，**不使用 `absent()`**（全部 JVM 合法下线后 `absent` 会持续误报）；
- `JvmTargetDown` 与 `JvmHealthFail` 是两个独立信号（指标接口异常 vs 应用健康异常），不互相抑制；两者同时触发时 Alertmanager 按 `alertname` 分组分别通知，符合设计思路中的四象限；
- `JvmHealthFail` 的 `for: 2m` 用于容忍 blackbox 重载/重启的短暂抖动；**首期 `severity` 暂定 P2（Q6 已确认）**，Alertmanager 现有 P2 路由降频（`repeat_interval: 12h`）；待确认核心业务不可用的场景后，再决定是否升级 P1；
- 告警标签包含 `app`/`host`/`env`（来自 target 标签），Alertmanager 现有 `group_by: ['alertname', 'host']` 与 NodeDown 抑制（equal `host`）可直接工作，无需改 `alertmanager.yml`。

### 8.2 性能告警（14 天基线后启用，`[待确认]`）

本期不启用性能告警，仅记录基线（`jvm-baseline`）；14 天后按实际数据校准阈值，再新增 `deploy/monitor/rules/jvm-performance.yml`（或取消注释示例）并 `apply`。建议规则模板（阈值均为示例，禁止直接用于生产）：

| 告警 | 表达式示例 | 初始建议 | 备注 |
|---|---|---|---|
| `JvmHeapHigh` | `jvm:heap_used:ratio > 0.85` | for 10m，P2 | 阈值按 14 天 P95 校准；`max_bytes=-1` 已处理 |
| `JvmGcPauseHigh` | `jvm:gc_pause:ratio > 0.10` | for 10m，P2 | 10% 时间在 GC 为示例 |
| `JvmFullGcSeen` | `increase(jvm_gc_pause_seconds_count{job="jvm",action=~".*major GC.*"}[10m]) > 0` | for 0m，P2 | `action`/`cause` 取值需按实际指标确认 |
| `JvmThreadsHigh` | `jvm:threads:live > <基线阈值>` | for 10m，P2 | 按 14 天峰值 + 余量 |
| `JvmCpuHigh` | `jvm:cpu:ratio > 0.85` | for 10m，P2 | `process_cpu_usage` 为 0–1 比值 |

基线校准流程：
1. 上线后保持 `jvm-baseline` recording rules 运行至少 14 天；
2. 在 Prometheus/Grafana 查询各 recording 指标的 P50/P95/P99 与峰值，记录到本文档附录或运维记录；
3. 确定阈值与 `for` 后新增性能规则文件，`apply` 自动部署并热加载；
4. 观察 1 周误报率，必要时回调阈值（每次变更走 apply + 审计/备份）。

---

## 9. rules 部署与热加载

### 9.1 规则文件归属边界与同步语义（Q5 已确认方向，现场规则盘点待只读核查）

**Q5 结论**：不接受未经核实就自动删除宿主机包外的手工 `.yml` 文件；先备份、列出差异、识别文件归属，再确定清理方案。项目管理的 rules 采用镜像同步，但必须有明确的所有权边界和回滚能力。代码层方案审计结论与 6 项控制点见 14.6；第 3 步已实现，第 5 步独立审计发现见 14.9（已修复并复测）。

**所有权模型（第 3 步实现）**
- **受管规则（项目所有）**：安装包 `deploy/monitor/rules/*.yml`；安装/apply 写入 `/opt/monitoring/etc/prometheus/rules/`，并在 `/opt/monitoring/state/prometheus-rules-managed.list`（600）记录受管文件名与 sha256（状态文件随备份、回滚、卸载管理）；
- **非受管规则（人工所有）**：宿主机 `rules/` 中不在受管状态清单内的 `*.yml`。apply **不删除、不修改**；apply 前完整备份现有 `rules/` 目录与状态文件；在 apply 输出与 evidence（如已设置）列出文件名与 sha256；`rule_files` 仍显式包含这些非受管文件（保持原有加载行为，不静默丢弃），由 promtool 一并校验；校验失败则 apply 失败且不写任何文件；
- **同名冲突 fail-closed**：包内规则文件名（如 `jvm.yml`）与宿主机非受管文件同名时，apply 拒绝执行，列出差异与处理指引（**不自动备份/覆盖/删除，不写任何文件**），要求人工决定：备份后移出/改名，或确认纳入安装包管理；
- **受管镜像同步**：包内新增/修改的受管文件原子替换（先备份旧目录）；只有状态清单中记录为受管、且包内已不存在的文件才删除（先备份）；受管文件若被手工修改（sha256 与状态清单不一致）会先告警提示“将按安装包覆盖（apply 前会备份）”；非受管文件永不被镜像逻辑删除；
- **回滚**：apply 前把整个 `rules/`、状态文件与 manifest 备份到 `$BK_P/`；失败时只恢复受管规则文件（不触碰非受管规则）与状态清单/manifest，并恢复 `prometheus.yml`/`alerts.yml`/`targets`；任何恢复失败会明确报“回滚不完整+备份路径”；回滚后再次 SIGHUP 并验证旧配置加载完成日志；
- **卸载保护（响应风险 3：父目录递归删除）**：当前 `uninstall-core.sh:291-304` 对 manifest 的 `dir` 项使用 `rm -rf` 递归删除（`$P1_PROM_DIR` 也在 manifest 中），会连带删除 `rules/` 下的非受管文件；第 3 步必须修改 `uninstall-core.sh`：
  - 卸载前先把受管状态清单复制到 `/tmp`（与 manifest 副本 `:75-80` 同思路），识别受管/非受管规则；
  - 文件阶段只删除受管状态清单内的规则文件及 manifest 记录文件；**非受管规则不删不改**；
  - **目录阶段保护父目录**：若 `rules/` 仍有非受管文件，不得对 `$P1_PROM_DIR`、其任何祖先目录或 `$P1_ROOT` 执行 `rm -rf`；只对空目录自底向上 `rmdir`，非空保留；不得出现“规则文件本身受保护，但后续目录级 `rm -rf` 把父目录连同非受管文件删除”；
  - 输出明确列出 `[人工保留]` 非受管规则文件与保留目录；残留检查区分“本版受管残留”和“人工保留项”，不谎报残留 0；`--dry-run` 显示保留计划；
  - **完整流程模拟验证**（不只是单独测试删除函数）：在模拟根目录放入非受管规则，按 `apply → refresh → item-offline → uninstall` 全流程验证文件始终保留、字节/哈希不变、卸载后父目录与文件仍在且输出提示明确（FT-40）；受管文件与状态文件纳入 manifest/清理；
- **文档**：`docs/04` 规则入口改为“项目规则改安装包 `deploy/monitor/rules/` 后 apply；人工自定义规则放在宿主机 `rules/` 属非受管文件，不自动删除但需自行确认 promtool 校验/加载与归属，建议与运维确认后再放置”。

**当前本地包与服务器规则归属盘点（只读，已证实）**
- 本地安装包当前已有 `deploy/monitor/rules/jvm.yml`（作为唯一受管规则）；
- **SERVER3 现场只读核查结果（2026-12-23 回传）**：
  - `/opt/monitoring/etc/prometheus/rules` **不存在**（`ls: cannot access ...: No such file or directory`），无任何 `.yml` 规则文件（`find`/`sha256sum` 无输出）；
  - `prometheus.yml` 的 `rule_files` 仅 `- /etc/prometheus/alerts.yml`（11-13 行），未引用 `rules/`；
  - `/opt/monitoring/state/` 仅有 `manifest.list`、`nat-no-snat.list`、`ufw-rules.list`、`version.json`；`prometheus-rules-managed.list` 不存在；
  - `manifest.list` 中无 rules 记录（`grep 'rules'` 唯一命中 `83:file|/opt/monitoring/state/ufw-rules.list|`，是 ufw 规则记录文件，不是 Prometheus rules）；
- **结论**：当前现场无人工规则文件、无受管状态清单、无 rules 目录/manifest 记录；**当前无需清理或迁移任何现有规则**；第 3 步首次 apply 将创建 `rules/` 并写入受管 `jvm.yml`；
- 非受管规则保护逻辑仍需按 9.1/9.2 实现并经 FT-40 测试（面向今后可能出现的人工规则），不能因当前为空而省略。

### 9.2 `render-config.sh` 流程（修改点）

1. **staging 与归属识别**：读取 `$P1_PKG_MONITOR/rules/*.yml`（目录缺失/无 `.yml` 时报错，不静默）复制到 `$T/rules/`；读取现有受管状态文件 `$P1_STATE/prometheus-rules-managed.list`（若不存在视为空），识别宿主机 `$P1_PROM_DIR/rules/*.yml` 中受管/非受管文件；
2. **冲突与差异检查**：
   - 包内文件名与宿主机非受管文件同名 → fail-closed：列出包内/宿主机差异与处理指引，**不修改/不覆盖/不删除任何文件，不写状态清单**（不自动备份，备份由人工或后续流程处理）；
   - 非受管文件保留不动，在输出中列出文件名与 sha256，并写入 evidence（如已设置）；`rule_files` 由“staging 受管文件 + 现有非受管文件”共同显式生成（按文件名排序），不扫描/不遗漏；
   - 受管文件被手工修改（sha256 与状态清单不一致）→ 输出 `[注意]` 并备份后按安装包覆盖；
3. **rule_files 渲染**：使用上述显式文件列表生成 `/etc/prometheus/rules/<basename>` 传入模板（不再只扫描宿主机目录，避免首次安装目录为空导致规则漏挂）；
4. **promtool 校验（规则加载范围全覆盖，强制门禁）**：把 `$T/rules` 与现有非受管规则复制到 `$T/pcheck/rules`，用 `promtool check config`（宿主机或容器）校验主配置与全部规则文件（包括原有 `alerts.yml`、staging 受管规则、现有非受管规则）；**任一文件语法错误 → promtool 失败 → apply 退出非 0、不写任何文件、不热加载，旧规则继续生效，不得错误报告成功**；**缺少 promtool 且本地无 `prom/prometheus:v2.53.1` 镜像时直接 die 拒绝写入**（不再 warn 后继续）；`install-monitor-stack.sh` 首次安装会先预拉取 Prometheus 镜像用于校验；
5. **apply 备份**：`$BK_P` 增加 `rules/` 与 `prometheus-rules-managed.list` 备份；备份现有 `$P1_PROM_DIR/rules` 全部内容（目录不存在则记录为空）；
6. **变更检测**：`main_changed=1` 条件增加“staging 受管规则/状态清单/宿主机规则集合与现有不一致”；`prometheus.yml` 变化也自然包含规则文件列表变化；
7. **原子写入（只动受管文件）**：
   - 创建 `$P1_PROM_DIR/rules`（`mkdir -p`）；
   - 仅删除“状态清单记录为受管、且包内已不存在”的文件（先备份）；非受管文件不删除；
   - 每个 staging 受管规则文件用同目录临时文件 + `chmod 644` + `mv -f` 原子替换；
   - 状态文件用临时文件 + `mv -f` 原子更新（记录受管文件名 + sha256）；
   - 任一步失败调用 `restore_prom` 恢复 `prometheus.yml`/`alerts.yml`/`targets`/`rules`/状态文件（`restore_prom` 增加规则目录与状态文件恢复）；
8. **manifest**：每个受管规则文件 `manifest_add file "$P1_PROM_DIR/rules/<file>"`、状态文件 `manifest_add file "$P1_STATE/prometheus-rules-managed.list"`；`rules/` 目录可由 manifest 记录，但卸载时由 `uninstall-core.sh` 按受管状态清单处理（只删受管文件；存在非受管文件时保留目录及必要父目录并提示，不递归删除），见 9.1；
9. **dry-run**：输出受管规则清单、非受管规则清单、同名冲突（如有）与 `Prometheus 规则：$P1_PROM_DIR/rules/*.yml`，不写任何文件。

### 9.3 SIGHUP 热加载与验证（`[待实机验证]`）

- 现状：Prometheus 安全基线要求 `web.enable-lifecycle=false`（`verify.sh:172-175`），不能使用 HTTP `/-/reload`；改用 SIGHUP 热加载（不改变安全基线、不重启容器）：
  1. 仅当 Prometheus 容器正在运行（`docker ps --format '{{.Names}}' | grep -qx prometheus`）时执行 `docker kill -s HUP prometheus`；
  2. 轮询验证（如最多 15 秒）：
     - 从 staging 规则文件解析期望的 group 名称（`- name:`）与 alert/record 名称，查询 `curl --noproxy '*' -fsS -m 5 http://127.0.0.1:9090/api/v1/rules`，确认期望 group/rule 出现；
     - 结合 `docker logs --since <发送信号时间> prometheus` 检查是否出现配置加载完成日志（如 `Completed loading of configuration file`），并检测加载错误日志（如 `Error loading config`/`Error reloading config`）；
  3. 若验证失败：`restore_prom` 恢复备份文件 → 再次 SIGHUP 恢复旧配置 → 再次验证旧规则已加载 → `die` 输出错误/证据（`docker logs --tail 50 prometheus`、`/api/v1/rules`）；不得留下“新文件已写但未加载”的不一致状态；
  4. 容器未运行（首次安装/安装阶段）：只写入文件并提示“容器启动后生效”，由 `install-monitor-stack.sh` 的 `docker compose up -d` 与容器内 promtool 复验（`:113-119`）保证；
  5. 只有在 SIGHUP 无法送达或验证失败且回滚后仍无法恢复等确实必要时，才回退 `docker compose restart prometheus`（并同样失败回滚）；正常路径不重启。
- `alerts.yml`/`prometheus.yml` 变化同样走 SIGHUP（替代现有 `render-config.sh:398-406` 的重启逻辑），规则/告警更新不再中断 Prometheus。

### 9.4 与 install/refresh/verify 联动

- `install-monitor-stack.sh` 在安装时调用 `render-config.sh --apply --skip-routes`（现有流程），因此 rules 同步由 `render-config.sh --apply` 统一完成（不重复写第二份逻辑）；安装顺序中 render 先于 `docker compose up -d`，容器首次启动即加载新规则；
- `install-monitor-stack.sh` 负责 `blackbox.yml` 复制与“变化后重载/重启 blackbox”（见 6.2），以及 compose 变更后的容器重建；
- `monitoring-ctl.sh refresh` 在监控主机依次调用 `install-monitor-stack.sh`、`install-gateway.sh`、`render-config.sh --apply --host`、`install-ui.sh`（`monitoring-ctl.sh:1240-1244`），因此规则/看板/blackbox 变更随 `refresh` 生效；
- `monitoring-ctl.sh apply` 走 `render-config.sh --apply`，规则变更自动热加载；
- `deploy/ops/verify.sh` 新增（监控主机）：
  - 规则文件存在检查：`/opt/monitoring/etc/prometheus/rules/jvm.yml` 存在；受管状态清单 `state/prometheus-rules-managed.list` 存在且其中每个受管文件存在；`prometheus.yml` 的 `rule_files` 声明的每个路径反向检查存在；
  - **规则加载范围检查（响应风险 2）**：从 `/opt/monitoring/etc/prometheus/alerts.yml` 与 `rules/*.yml`（含受管与非受管）动态解析期望 group/规则名称，查询 `/api/v1/rules` 确认全部已加载：原有 `alerts.yml` 的组（`hard`、`baseline`）、受管规则组（如 `jvm-availability`、`jvm-baseline`）、非受管规则组均须出现；缺任一 → FAIL 并列出缺失名称与对应文件；
  - 启用 JVM 行时检查 `up{job="jvm"}` 与 `probe_success{job="jvm-health"}` 的 UP 数量与启用 JVM 行数一致（轮询等待，失败给出查哪里）；无启用 JVM 行时检查 `jvm.json`/`jvm-health.json` 若存在则不应含 app；
  - 无启用 JVM 行时跳过 JVM/health UP 检查，但规则加载检查仍执行，保证阶段一无 JVM 场景 verify 仍全部 PASS；

---

## 10. 动态新增/卸载操作闭环

### 10.1 新增 App

1. 应用所在主机上传 phase1 安装包；
2. `sudo bash /tmp/phase1/monitoring-ctl.sh jvm-add`（输入 app/host/端口/upstream_host/route_path/env/tier/team；本机即目标主机时按提示执行本机路由生成/reload）；
3. 导出单行 patch：
   ```bash
   sudo bash /tmp/phase1/monitoring-ctl.sh inventory-export jvm <app> > /tmp/patch-jvm-<app>.tsv
   ```
4. 经堡垒机/运维平台把 patch 传到监控主机；
5. 监控主机合并：
   ```bash
   sudo bash /tmp/phase1/monitoring-ctl.sh inventory-merge jvm /tmp/patch-jvm-<app>.tsv
   ```
   合并自动校验、备份、写审计/evidence 并 apply（targets/jvm.json + targets/jvm-health.json 原子更新，30 秒内生效）；
6. 若目标主机尚未有该路由：监控主机 `inventory-export-view <host> --out ...` → 堡垒机 → 目标主机 `inventory-apply-view ...` → `apply --host <host>`；
7. 验收：
   - Prometheus `up{job="jvm",app="<app>"} == 1`、`probe_success{job="jvm-health",app="<app>"} == 1`；
   - Grafana `ET 监控 · JVM` 变量/总览 Repeat 面板自动出现 `<app>`（无需改 JSON/重启 Grafana）。

### 10.2 下线 App（动态卸载）

1. 监控主机预览并执行：
   ```bash
   sudo bash /tmp/phase1/monitoring-ctl.sh item-offline jvm <app> --dry-run
   sudo bash /tmp/phase1/monitoring-ctl.sh item-offline jvm <app> --yes
   ```
   命令将 `jvm.tsv` 该行 `enabled` 置 `false`，备份，apply；校验 `targets/jvm.json` **与 `targets/jvm-health.json`** 均不再包含该 app（不满足则回滚）；
2. 监控侧自动生效（30 秒内）：
   - `up{job="jvm"}`、`probe_success{job="jvm-health"}` 该 app 序列 stale；
   - `JvmTargetDown` / `JvmHealthFail` 恢复（resolve 通知按现有 `send_resolved: true`）；
   - Grafana 变量即时查询不再返回该 app，总览 Repeat 面板与详情 `detail_app` 选项消失；
3. 目标主机路由清理（手动同步，监控主机不会远程改目标机）：
   - 监控主机 `inventory-export-view <host> --out /tmp/inventory-view-<host>.tar.gz`；
   - 经堡垒机/运维平台传到目标主机，执行 `inventory-apply-view`；
   - 目标主机 `apply --host <host>` 删除 `routes/jvm-<app>.conf`（指标 + health 两个 location 一并删除）并 reload OpenResty；
4. 恢复：把 `jvm.tsv` 该行 `enabled` 改回 `true` 后 apply（目标主机同步视图并 `apply --host`），或重新 `jvm-add`。

### 10.3 主机下线

`host-offline <host>` 会联动把 `jvm.tsv` 中该主机所有启用行 `enabled=false` 并 apply → 监控侧所有该主机 JVM targets/健康 targets 移除、告警恢复、看板变量/面板消失；目标主机若仍在线，按 `inventory-export-view` + `inventory-apply-view` + `apply --host` 清理路由；永久退服走 `uninstall.sh`（docs/04 3.6）。

### 10.4 时效与边界

| 动作 | 监控侧自动时效 | 目标主机路由 | 说明 |
|---|---|---|---|
| 新增 app | targets 文件立即写入；Prometheus file_sd ≤30s；看板变量/面板 ≤30s 刷新后出现（最长约 5 分钟 stale 窗口不适用于新增） | `jvm-add` 自动或 view+`apply --host` | 不改 Dashboard/规则 |
| 下线 app | targets 立即移除；Prometheus ≤30s 停止抓取并写 stale；变量/面板随即时查询与刷新消失（通常 ≤30–60s，最坏约 5 分钟 lookback）；告警 `for` 后恢复 | 需手动 view+`apply --host` | 监控主机不能远程改目标机 |
| 主机下线 | 同下线 app（全部行禁用） | 需手动 view+`apply --host` 或卸载 | 沿用阶段一流程 |

**边界**：动态卸载的“看板变量/Repeat 面板消失”依赖 Grafana 11.1.4 的 `query_result` 即时查询与刷新行为，`[待实机验证]`；若实机发现变量刷新不随看板自动刷新，需在第 6 步调整变量 `refresh` 配置或验收方式（例如验收以手动刷新变量为准），不得因此退回 `label_values`（会失去动态卸载）。

---

## 11. 修改清单（第 3 步实施内容）

> 所有修改均在 `output/ops-monitoring-plan/phase1/` 内；旧版 `output/ops-monitoring-plan/deploy/` 不动；文件保持 LF；不引入 `python3` 依赖。

| # | 文件 | 修改原因 | 影响范围 | 验证方法 | 回滚方案 | 状态 |
|---|---|---|---|---|---|---|
| 1 | `deploy/render/render-config.sh` | 新增：JVM 标签校验（禁止覆盖 `app`/`host`、禁止重复键、JVM 仅允许 `env/tier/team`、`env` 必填及 `dev/test/prod`、`tier`/`team` 校验、可选标签留空省略）；`route_path` 禁止 `/metrics/node` 与 `/health/jvm/*`；生成 `targets/jvm-health.json`；从安装包 `deploy/monitor/rules/*.yml` staging/归属识别/状态清单/冲突 fail-closed/非受管保留并显式加入 `rule_files`/校验/备份/原子写/回滚/manifest/变更检测；`rule_files` 覆盖 `alerts.yml` + 受管规则 + 非受管规则，任一语法错误 promtool 失败不写文件；SIGHUP 热加载 + `/api/v1/rules` 验证 | 所有 `apply`/`refresh`/`install`/`item-offline`/`inventory-merge` 调用路径；现有未带 `env` 的启用 JVM 行会校验失败（须先完成 Q8 并迁移）；middleware 基础标签不可被 labels 覆盖，middleware 自定义键不变 | `bash -n`；dry-run 输出（含受管/非受管/冲突/rule_files 清单）；模拟 inventory 校验（缺 env/覆盖 app/非法 tier/route 冲突）；模拟 rules 写入/保留非受管/回滚/非法规则拒绝（第 4 步） | 恢复旧版 `render-config.sh`（安装包保留副本）；已写配置用 `backups/prom-*` 恢复；规则目录与状态文件备份恢复 | `[待本地验证]` |
| 2 | `deploy/render/templates/route-jvm.conf.tpl` | 增加 `/health/jvm/@@APP@@` location → `/actuator/health`（同样 mTLS/CN/GET） | 所有 JVM 路由文件（每 app 一个）；OpenResty reload | dry-run 生成内容检查；实机 `openresty -t` 与 mTLS curl | 旧模板 + `apply --host` 重新生成路由；备份在 `backups/routes-*` | `[待实机验证]` |
| 3 | `deploy/render/templates/prometheus.yml.tpl` | 新增 `jvm-health` job（`/probe`，`http_2xx_mtls`，relabel 到 `blackbox:9115`） | Prometheus 主配置变化 → 触发热加载；新增 job 采集 | promtool check config；dry-run 渲染；实机 targets/probe | 旧模板 + apply 热加载恢复 | `[待实机验证]` |
| 4 | `deploy/monitor/blackbox.yml` | 新增 `http_2xx_mtls`（客户端证书 + `valid_status_codes: [200]` + body DOWN 检测） | Blackbox 探测行为；阶段三模块不受影响 | 实机容器启动、`/probe` 手工验证、`probe_success` | 旧 blackbox.yml + 重启 blackbox | `[待实机验证]` |
| 5 | `deploy/monitor/docker-compose.yml` + `deploy/common/paths.sh` | blackbox 挂载**最小证书目录** `../../etc/blackbox/tls:/etc/blackbox_exporter/tls:ro`（仅 ca.crt/prometheus.crt/prometheus.key，不挂载整个 `tls/`、不暴露 `server.key`）；paths.sh 定义 `P1_BLACKBOX_TLS` | compose 变化 → 首次 refresh 重建 blackbox；证书暴露范围最小化 | `bash -n`；实机 `docker compose config -q`；容器内文件列表与 `docker inspect` Mounts 检查（无 server.key） | 旧 compose/paths + `docker compose up -d` | `[待本地验证]`（语法）；`[待实机验证]` |
| 6 | `deploy/monitor/rules/jvm.yml`（新增） | JVM 可用性告警（`JvmTargetDown` P1、`JvmHealthFail` **P2**）+ 基线 recording rules（性能告警仅文档模板，14 天后启用） | Prometheus 规则加载；告警发送 | promtool 校验、`/api/v1/rules` 检查、实机告警验收 | 删除该文件/恢复旧 rules 备份后 apply（SIGHUP） | `[待本地验证]`（YAML/promtool）；`[待实机验证]`（告警） |
| 7 | `deploy/monitor/grafana/dashboards/jvm.json`（新增） | 阶段二 JVM 看板：变量（即时查询）+ 两个 Row（Repeat/详情） | Grafana 自动加载新看板；不影响 hosts/overview | JSON 语法/结构检查；实机 Grafana 加载/变量/Repeat/卸载验收 | 从安装包和 `/opt/monitoring/etc/grafana/dashboards` 移除 `jvm.json`（`disableDeletion: true` 下 Grafana 可能保留已加载看板，需 API/UI 删除或确认，`[待实机验证]`） | `[待本地验证]`（JSON）；`[待实机验证]`（Grafana） |
| 8 | `deploy/install/install-monitor-stack.sh` | 创建最小证书目录 `$P1_BLACKBOX_TLS`（700）并从 `$P1_TLS` 仅复制 `ca.crt`(644)、`prometheus.crt`(644)、`prometheus.key`(600)，缺失源文件报错、manifest 记录、refresh 同步；`blackbox.yml` 复制前后哈希比较，内容变化且容器原本运行则 reload/restart blackbox；规则同步由 render-config 统一完成 | 安装/refresh 行为；最小证书目录只暴露客户端证书与 CA（不暴露 `server.key`）；blackbox 重载短暂抖动 | `bash -n`；实机 refresh 后检查目录/权限/文件清单（无 `server.key`）、`docker inspect` Mounts、`up{job="blackbox"}==1` | 恢复旧脚本；删除最小证书目录并恢复旧 compose/按旧流程重装 | `[待本地验证]`（语法）；`[待实机验证]` |
| 9 | `monitoring-ctl.sh` | `jvm-add` 增加 env/tier/team 提示、允许值/格式校验并组装 labels；`item-offline` 增加校验 `jvm-health.json` 移除（失败回滚）；相关提示文案更新 | `jvm-add` 交互变化（不兼容旧自由 labels 输入）；`item-offline` 更严格 | `bash -n`；本地模拟交互/非交互测试（第 4 步） | 恢复旧脚本 | `[待本地验证]` |
| 10 | `deploy/ops/verify.sh` | 规则文件存在检查；**规则加载范围检查**：从 `alerts.yml`、受管规则、非受管 `rules/*.yml` 解析期望 group，核对 `/api/v1/rules` 全部加载（原有 `hard`/`baseline`、`jvm-availability`/`jvm-baseline`、非受管组）；启用 JVM 行时检查 `up{job="jvm"}`、`probe_success{job="jvm-health"}` 数量与 UP；无 JVM 行时跳过 JVM/health 但保留规则检查；**最小证书目录检查**：目录/文件/权限、无 `server.key`、compose 挂载为 `etc/blackbox/tls` | 监控主机 verify 输出增加；阶段一无 JVM 场景保持 PASS | `bash -n`；本地/实机 verify；模拟缺失 group/多余 server.key 报 FAIL | 恢复旧脚本 | `[待实机验证]` |
| 11 | `deploy/inventory/jvm.tsv.example` | 更新示例/注释为 `env` 必填 + `tier`/`team` 选填格式 | 新安装默认示例 | 文本检查/LF | 恢复旧示例 | `[待本地验证]` |
| 12 | `deploy/uninstall/uninstall-core.sh` | Q5 卸载保护（含父目录）：先复制状态清单到 /tmp；文件阶段只删受管规则与 manifest 文件，非受管不删不改；**目录阶段**若 `rules/` 仍有非受管文件，禁止对 `$P1_PROM_DIR`、祖先目录、`$P1_ROOT` 执行 `rm -rf`，只对空目录自底向上 `rmdir`；输出 `[人工保留]` 清单，残留区分受管残留与人工保留项（不谎报残留 0）；dry-run 显示保留计划 | 卸载行为；非受管规则及必要父目录不被误删；有非受管文件时明确列出人工保留项 | `bash -n`；**完整流程模拟**（临时根目录 + manifest 含 `$P1_PROM_DIR` + 非受管规则）：apply→refresh→item-offline→uninstall dry-run/实跑，核对文件字节/哈希不变、父目录保留、受管文件已删、输出提示；另测无人工规则时残留 0（第 4 步） | 恢复旧脚本 | `[待本地验证]` |
| 13 | `docs/10-阶段二-JVM监控.md`（本文件） | 正式阶段二方案；Q1–Q8 状态与证据回填 | 文档 | Markdown/LF 检查 | 删除/恢复 | `[已确认]` Q7 文档位置 |
| 14 | `docs/00`、`docs/04`、`docs/06`、`docs/07`、`docs/01`、`README.md` | 更新范围说明、JVM 接入/标签/规则归属/热加载/动态卸载说明、新增 FT 用例、文档索引；`docs/04` 规则入口改为受管规则 + 非受管归属说明 | 文档一致性 | Markdown/LF 检查 | 恢复旧文档 | `[待本地验证]` |
| 15 | `docs/temp/阶段二说明.md`、`docs/temp/阶段二设计思路.md` | 按 Q7 移入 `docs/temp/archive/`，注明“已被 `docs/10-阶段二-JVM监控.md` 取代”，不删除原始内容（第 3 步执行） | 历史文档保留 | 文件存在性/LF 检查 | 移回/移除说明 | `[已确认]` Q7 |

**实施前置门禁**：Q8 标签取值由人工填写时决定，不再阻塞代码实施；Q5 现场 rules 盘点已完成（当前无 `rules/` 目录/文件），保护逻辑已按第 3 步清单实现，待第 4 步本地验证与第 5 步独立审计。升级后首次 `apply` 前必须先由人工填写现有 `gateway` 行的 `env`（`tier`/`team` 可选）并 `apply --dry-run` 校验（不得绕过校验或先改生产清单）。

不修改：`output/ops-monitoring-plan/deploy/`（旧版）、阶段一已有主机告警/overview/hosts 面板、Alertmanager 路由与抑制（除非后续确认需要新增抑制）。

---

## 12. 验收测试计划（新增到 `docs/07`）

| 编号 | 验收项 | 操作 | 期望结果 / 证据 | 状态 |
|---|---|---|---|---|
| FT-32 | 阶段二标签校验与路由/健康 targets 生成 | `jvm.tsv` 分别构造缺 `env`、`labels` 含 `app=...`、非法 `tier`、`route_path=/health/jvm/x`；`apply --dry-run`/`apply`；再构造合法行 | 非法时输出 `[清单错误] jvm.tsv:<行号> ...`，不修改任何文件；合法时生成 `routes/jvm-<app>.conf`（含 `/metrics/jvm/<app>` 与 `/health/jvm/<app>` 两个 location）、`targets/jvm.json` 与 `targets/jvm-health.json`（含 app/host/env） | `[待本地验证]` + 实机 |
| FT-33 | 阶段二 Health 探测与告警 | 监控主机验证 `probe_success{job="jvm-health",app="gateway"} == 1`；经 9443 mTLS `curl` `/health/jvm/gateway` 正常 200 且 body 无组件明细；测试环境/维护窗口模拟 DOWN 验证 503/body 检测 | 正常 `probe_success=1`；异常 `probe_success=0` 并触发 `JvmHealthFail`（P2）钉钉告警（含 app/host）；恢复后 resolve；body 不含敏感组件信息 | `[待实机验证]` |
| FT-34 | 阶段二 JVM 看板与变量 | 登录 Grafana 打开 `ET 监控 · JVM` | `env`/`host`/`app`/`detail_app` 变量自动出现 `gateway`；Row 1 汇总与 Repeat 面板显示 UP/健康/Heap/GC/线程/CPU/运行时间；Row 2 选 `detail_app=gateway` 显示堆/非堆/GC/线程/CPU/运行时间/类加载/句柄/health 耗时；无 Dashboard JSON 手工修改 | `[待实机验证]` |
| FT-35 | 阶段二动态新增 App | 按 10.1 新增第二个 JVM app（jvm-add → export → 堡垒机 → merge → 目标机 view/apply） | `up{job="jvm",app="<new>"}==1`、`probe_success{job="jvm-health",app="<new>"}==1`；Grafana 变量与 Repeat 面板自动出现新 app；未改 Dashboard JSON、未重启 Grafana/Prometheus | `[待实机验证]` |
| FT-36 | 阶段二动态卸载 App | 监控主机 `item-offline jvm <app> --dry-run` 后 `--yes`；目标机按提示 view/apply | `jvm.tsv` 该行 `enabled=false`；`targets/jvm.json` 与 `targets/jvm-health.json` 中该 app 消失；`up`/`probe_success` 序列消失、相关告警恢复；Grafana 变量/Repeat 面板在刷新后消失（All 与手动勾选两种场景均验证）；目标机路由文件删除；备份/audit/evidence 生成；非监控主机调用被拒绝 | `[待实机验证]` |
| FT-37 | 阶段二 rules 部署/热加载/回滚 | `apply` 后检查 `/opt/monitoring/etc/prometheus/rules/jvm.yml`、`/opt/monitoring/state/prometheus-rules-managed.list`、`curl 127.0.0.1:9090/api/v1/rules`、Prometheus 容器 `StartedAt`；修改规则内容后再次 apply；构造非法规则 apply；模拟 reload 失败 | 受管规则文件同步且备份/审计/evidence/状态清单完整；`/api/v1/rules` 出现 `jvm-availability`/`jvm-baseline`；规则变更经 SIGHUP 热加载，容器 `StartedAt` 不变；非法规则被 promtool 拒绝且旧文件不变；reload 失败自动回滚并恢复旧规则与状态清单；dry-run 不写文件 | `[待本地验证]`（静态/模拟）+ `[待实机验证]` |
| FT-38 | 阶段二 blackbox mTLS/配置重载 | 检查 `docker compose config -q`、blackbox 容器内 `/etc/blackbox_exporter/tls/` 文件；修改 `blackbox.yml` 后 `refresh` | compose 合法；容器内仅 `ca.crt`/`prometheus.crt`/`prometheus.key` 存在；refresh 后 blackbox 重载/重启且 `up{job="blackbox"}==1`；`probe_success{job="jvm-health"}` 恢复，不产生持续误告警 | `[待实机验证]` |
| FT-39 | 阶段一回归/兼容 | 无启用 JVM 行时执行 `monitoring-ctl.sh verify`；检查阶段一 FT-01..FT-31 | 无 JVM 行时 verify 不因 JVM 检查失败且全部 PASS；阶段一用例不回退；无 `python3` 依赖；所有脚本/配置 LF | `[待本地验证]` + `[待实机验证]` |
| FT-40 | 阶段二 rules 文件归属边界、全生命周期保留与卸载保护（Q5） | 在宿主机 `rules/` 放置非受管手工 `test-manual.yml`（含唯一 group/alert，与包内不重名）后依次执行：`apply --dry-run` → `apply` → `refresh` → `item-offline`（任选/测试项）→ `uninstall --dry-run` → `uninstall`；另放置与包内同名的非受管 `jvm.yml` 后 `apply`；并模拟写入/reload 失败 | 全流程中 `test-manual.yml` 始终保留（字节/哈希/mtime 不变）、输出/审计/evidence 列出、`rule_files` 显式包含；`apply`/`refresh`/`item-offline` 后 `/api/v1/rules` 仍包含其 group；同名冲突 apply 拒绝且不写任何文件（输出差异/处理提示）；卸载只删受管状态清单文件，**父目录（`$P1_PROM_DIR` 等）不被递归删除**，文件与必要目录保留并明确提示（不静默删除、不谎报残留 0）；回滚恢复目录与状态清单；无人工规则时卸载全清残留 0 | `[待本地验证]` + `[待实机验证]` |
| FT-41 | 阶段二 Prometheus 规则加载范围与语法错误拒绝 | 同时存在 `alerts.yml`、受管 `rules/jvm.yml`、非受管 `rules/test-manual.yml`；`apply` 后查询 `/api/v1/rules`；再分别把受管/非受管/`alerts.yml` 构造语法错误后 `apply --dry-run`/`apply` | `/api/v1/rules` 同时包含 `alerts.yml` 的 `hard`/`baseline`、受管 `jvm-availability`/`jvm-baseline`、非受管规则组；`verify.sh` 全量核对通过；任一规则文件语法错误时 promtool 失败、apply 退出非 0、不写任何文件、不热加载、旧规则保持加载且不报告成功 | `[待本地验证]` + `[待实机验证]` |
| FT-42 | 阶段二 Blackbox/Prometheus 最小证书目录与挂载范围 | 检查 `/opt/monitoring/etc/blackbox/tls/` 与 `/opt/monitoring/etc/prometheus/tls/` 权限/清单；`docker inspect blackbox` 与 `prometheus` 的 Mounts；容器内文件列表；对比 `$P1_TLS` 文件清单 | 两个目录均 700；仅 `ca.crt`(644)、`prometheus.crt`(644)、`prometheus.key`(600)，**无 `server.crt`/`server.key`/`ca.key` 或额外条目**；compose 只挂载对应最小目录，未挂载整个 `tls/`；运行容器 Mounts 与容器内可见范围一致；`refresh` 后证书同步且权限不变 | `[待本地验证]`（脚本/静态）+ `[待实机验证]` |

---

## 13. 回滚方案

### 13.1 部署前准备

- 保留旧安装包副本（`phase1/` 当前版本）与服务器 `/opt/monitoring` 配置备份（现有 `deploy/ops/backup.sh` 会打包 `etc/tls/state/secrets` 到 `backups/conf-*.tar.gz`，600）；
- 记录当前 `jvm.tsv`、`rules/`（如有，含非受管文件清单与哈希）、受管状态文件（如有）、`blackbox.yml`、`docker-compose.yml`、Grafana dashboards 内容哈希；
- 按 14.5 完成 Q8 只读核查，确认 `gateway` 行现有字段/标签与 `rules/` 现场情况后再制定变更 patch。

### 13.2 回滚步骤（按触发原因）

1. **规则/配置异常**（如 SIGHUP 后规则未加载、告警误报）：
   - 新包 `apply` 失败会自动回滚到 `backups/prom-*`（含 `rules/` 与受管状态清单备份；非受管规则未被改动）；
   - 若已生效需人工回退：恢复旧 `render-config.sh`/模板/`blackbox.yml`/`docker-compose.yml`/受管 `rules` 与状态文件，重新 `apply`（旧规则内容经 SIGHUP 恢复；`blackbox.yml`/compose 恢复后 `refresh` 或 `docker compose up -d` 重建）；非受管手工规则始终保留、由人工处置；
2. **Health 探测误报**（如 blackbox mTLS/状态码异常导致 `JvmHealthFail` 持续触发）：
   - 回退 `blackbox.yml`/compose/prometheus 模板并 `apply`/`refresh`（health 探测随 `jvm.tsv` 启用行生成，不单独保留）；必要时在维护窗口临时静默并记录；
   - 恢复后确认 `probe_success` 正常；
3. **Grafana 看板/变量问题**（如 `query_result` 在实机不工作）：
   - 回退 `jvm.json`（从安装包与 `/opt/monitoring/etc/grafana/dashboards` 移除），Grafana provisioning `disableDeletion: true` 可能保留已加载看板，需在 Grafana UI/API 删除或调整 provisioning；不涉及数据与告警；
   - 变量查询修复后重新下发；
4. **标签校验阻塞现有 apply**：
   - 按 5.4 与 Q8 核查结果修正现有 `jvm.tsv`（补 `env` 及已确认的 `tier`/`team`）后重跑；不绕过校验；未经核实不得修改现有清单；
5. **全量回滚**：
   - 恢复旧安装包并 `apply`/`refresh`；从 `backups/conf-*.tar.gz` 恢复配置（必要时）；Prometheus TSDB 数据无需清理（历史序列保留，不影响回滚后运行）；卸载用现有 `uninstall.sh`。

### 13.3 回滚后验证

- `monitoring-ctl.sh verify` 通过（无 JVM 行时 JVM 检查跳过）；
- `up{job="node"}` 正常、阶段一告警正常；
- `/api/v1/rules` 与当前文件一致；Grafana 无异常看板/变量错误；
- 写审计与证据（沿用现有 `audit_log`/`evidence_add`）。

---

## 14. 风险、待确认事项与验证状态

### 14.1 待确认事项状态更新（Q1–Q8）

| 编号 | 事项 | 确认/当前状态 | 落实要点 |
|---|---|---|---|
| Q1 | `env` 允许值集合 | **已确认（暂定）**：`dev`、`test`、`prod`；现场如存在 `uat`/`staging`，先核实实际清单再决定是否加入，不预先扩大范围 | `render-config.sh` 校验、`jvm-add` 提示、看板变量 |
| Q2 | `tier` 允许值集合 | **已确认**：`gateway`、`backend`、`batch`、`other` | 同上 |
| Q3 | `team` 格式 | **已确认**：`^[a-z][a-z0-9_-]{1,31}$` | 同上 |
| Q4 | JVM `labels` 白名单 | **已确认**：JVM 仅允许 `env`/`tier`/`team`，禁止覆盖系统生成的 `app`/`host`；middleware 保持现有规则 | 防止标签膨胀/错乱 |
| Q5 | rules 文件归属边界 | **现场盘点已完成（已证实）**：SERVER3 无 `rules/` 目录、无规则文件、无受管状态清单、manifest 无 rules 记录（见 14.6 C）；**第 3 步已实现，第 4 步本地验证通过，第 5 步独立审计发现 P1/P2 已修复并复测（见 14.9）**；待独立复审与第 6 步实机验证（FT-40/41/42） | `render-config.sh`、`uninstall-core.sh`、`docs/04`；FT-40/FT-41/FT-42 |
| Q6 | `JvmHealthFail` 级别 | **已确认**：首期暂定 **P2**；确认核心业务不可用场景后再决定是否升级 P1 | `deploy/monitor/rules/jvm.yml`；FT-33 |
| Q7 | temp 文档处理 | **已确认**：两份 temp 文档移入 `docs/temp/archive/`，注明已由 `docs/10-阶段二-JVM监控.md` 取代，不删除原始内容（第 3 步执行） | 文档归档 |
| Q8 | 现有监控主机 `gateway` 行字段/现有标签及 `env`/`tier`/`team` 取值 | **现场证据已取得并回填（见 5.4/14.6 A）**：`gateway` 行 7 列、`labels=-`、`up=1`；现有标签无 `env`/`tier`/`team`；**取值由人工在填写 `jvm.tsv` 时决定，不推断、不作为代码实施前置门禁**；本轮未修改清单、未生成迁移 patch；升级后首次 `apply` 前由人工填写 `env`（`tier`/`team` 可选留空省略，不写 `team=-`）并先 `apply --dry-run` | 人工填写后 dry-run 校验；代码实施不阻塞 |

### 14.2 待实机验证（第 6 步）

- Grafana 11.1.4：`query_result` 变量正则提取、`allValue: ".*"`、变量 `refresh: 2` 与看板自动刷新联动、Repeat 面板新增/消失、`disableDeletion: true` 下删除 dashboard 的行为；
- Prometheus：SIGHUP 热加载、`/api/v1/rules` 与日志确认、失败回滚恢复、`prometheus.yml` 规则列表变化后的加载；
- Blackbox v0.25.0：`tls_config` + `fail_if_body_matches_regexp` 配置支持、SIGHUP 是否支持（否则重启）、容器内证书读取、`/probe` 结果；最小证书目录挂载范围（仅 ca/prometheus cert/key，无 `server.key`，`docker inspect` Mounts 核对）；
- Health 端点：正常 200、异常 503/body 检测、body 不含组件明细；
- Micrometer 实际指标名/标签（GC `action`、`jvm_memory_max_bytes` 的 `-1`）；
- OpenResty 9443 新 health location 的 `openresty -t` 与 mTLS 行为；
- blackbox 重载/重启期间 `JvmHealthFail` 不误报（`for: 2m`）。

### 14.3 待本地验证（第 4 步）

- `bash -n` 所有修改脚本；
- JSON/YAML 语法与结构（`jvm.json`、`rules/jvm.yml`、`blackbox.yml`、compose）；
- `render-config.sh --dry-run` 输出 targets（含 `jvm-health`）、规则列表、路由内容；
- 模拟清单校验（缺 env/覆盖 app/重复键/非法 tier/route 冲突）；
- 模拟 rules 备份/回滚与 `main_changed` 判断（在不依赖真实 Docker/Prometheus 的范围内，必要时用替身命令）；
- 规则加载范围与语法错误拒绝测试（`alerts.yml` + 受管 + 非受管；非法规则不写文件，FT-41）；
- 完整流程模拟（临时根目录）：非受管规则在 `apply → refresh → item-offline → uninstall` 后保留且父目录不被 `rm -rf`（FT-40）；最小证书目录生成/权限/无 `server.key`（FT-42）；
- 文档 LF 与 Markdown 检查。

### 14.4 风险

- **Blackbox/Prometheus 证书暴露（已按风险 1 + 审计 P1-1/P2-4 收敛）**：不挂载整个 `/opt/monitoring/tls`（其中含 OpenResty `server.key`），改为两个最小目录 `etc/blackbox/tls/` 与 `etc/prometheus/tls/`，仅含 `ca.crt`/`prometheus.crt`/`prometheus.key`；仍存在客户端证书暴露风险（容器被攻破可冒充 Prometheus 访问各主机 9443），与 Prometheus 容器同级信任，需在 `docs/09`/方案中记录，容器保持 `cap_drop: [ALL]`、不发布端口，`verify.sh` 检查目录无额外条目并核对运行容器 Mounts；
- **动态卸载时效**：Grafana 变量刷新依赖前端刷新周期与 Prometheus stale/lookback，最坏约 5 分钟；目标主机路由需人工 view+apply；
- **标签校验升级**：现有 `jvm.tsv` 未带 `env` 会导致 apply 失败（fail-closed），部署前必须按 5.4 迁移；
- **健康状态码依赖应用配置**：若应用自定义健康状态映射，需用 body 检测或调整应用配置；
- **Micrometer 版本差异**：规则/面板查询需按实机指标校准；
- **rules 归属边界**：受管规则按状态清单镜像；非受管手工 `.yml` 不自动删除，保留并显式加入 `rule_files`（若与包内同名则 apply fail-closed）；需按 9.1/FT-40 验证并在 `docs/04` 说明；
- **性能告警未启用**：14 天内只有可用性告警，Heap/GC/线程/CPU 依赖基线后再开启。

### 14.5 Q8 只读核查命令与 Q5 规则文件归属盘点（Q8/Q5 现场输出均已回填，保留命令供复核）

> 说明：本环境无法访问监控服务器，以下命令需由现场人员只读执行（**只读，不修改任何文件**；文件权限不足时可在命令前加 `sudo`，仍保持只读）。**Q8 的 A 部分与 Q5 的 B 部分输出均已于 2026-12-23 回传，证据见 5.4、9.1、14.6；Q5 现场结论为无 `rules/` 目录/文件/状态清单。** 命令保留供后续复核，不作为本轮执行要求。

**A. Q8：监控主机（SERVER3）`gateway` 行完整字段与现有标签**

```bash
# 1) inventory 文件权限与 gateway 行（cat -A 把 Tab 显示为 ^I）
ls -l /opt/monitoring/etc/inventory/jvm.tsv
grep -n '^gateway' /opt/monitoring/etc/inventory/jvm.tsv | cat -A
awk -F'\t' '$1=="gateway"{printf "line=%d NF=%d\n", NR, NF; for(i=1;i<=NF;i++) printf "  col%d=[%s]\n", i, $i}' /opt/monitoring/etc/inventory/jvm.tsv

# 2) hosts.tsv 中 server1 行（确认 IP / gateway_port，供 health URL 使用）
grep -n '^server1' /opt/monitoring/etc/inventory/hosts.tsv | cat -A

# 3) 当前生成的 jvm target 标签（权威生成结果）
cat /opt/monitoring/etc/prometheus/targets/jvm.json

# 4) Prometheus 当前 up 值与序列标签（只读查询）
curl -sG http://127.0.0.1:9090/api/v1/query --data-urlencode 'query=up{job="jvm",app="gateway"}'
curl -sG http://127.0.0.1:9090/api/v1/series --data-urlencode 'match[]=up{job="jvm",app="gateway"}'
```

可选：在 SERVER1 只读确认应用侧现状（不修改应用/配置；`<upstream_host>:<admin_port>` 用上面 jvm.tsv 实际值替换，若应用只监听回环则在 SERVER1 上用 `127.0.0.1:<admin_port>`）：

```bash
grep -n '^gateway' /opt/monitoring/etc/inventory/jvm.tsv | cat -A
cat /opt/monitoring/etc/openresty/routes/jvm-gateway.conf
curl -sS -m 5 -o - -w '\nHTTP %{http_code}\n' http://<upstream_host>:<admin_port>/actuator/health
```

**B. Q5：监控主机（SERVER3）现有 rules 目录与归属盘点**

```bash
# 1) rules 目录是否存在与文件清单（文件名/大小/修改时间/哈希）
ls -la /opt/monitoring/etc/prometheus/rules 2>&1
find /opt/monitoring/etc/prometheus/rules -maxdepth 1 -type f -printf '%f\t%s\t%TY-%Tm-%Td %TH:%TM\t%p\n' 2>/dev/null
find /opt/monitoring/etc/prometheus/rules -maxdepth 1 -type f -name '*.yml' -exec sha256sum {} + 2>/dev/null

# 2) 当前 prometheus.yml 引用的 rule_files（判断手工文件是否被加载）
grep -n -A10 '^rule_files:' /opt/monitoring/etc/prometheus/prometheus.yml

# 3) 现有受管状态文件 / manifest 中的 rules 记录（当前代码尚未创建状态文件，预期不存在）
ls -l /opt/monitoring/state/ 2>/dev/null
cat /opt/monitoring/state/prometheus-rules-managed.list 2>&1
grep -n 'rules' /opt/monitoring/state/manifest.list 2>/dev/null

# 4) 查看现有规则文件内容片段（判断归属/用途；只读）
for f in /opt/monitoring/etc/prometheus/rules/*.yml; do
  [ -f "$f" ] && { echo "===== $f ====="; head -40 "$f"; }
done
```

**C. 回填模板（Q8）**

```text
- 监控主机 jvm.tsv gateway 行：line=? NF=?
  col1 app=? / col2 host=? / col3 admin_port=? / col4 route_path=?
  col5 labels=? / col6 enabled=? / col7 upstream_host=?（无第 7 列时注明）
- 现有标签（targets/jvm.json 或 Prometheus series）：app=? host=? env=? tier=? team=?
- up{job="jvm",app="gateway"} 当前值：?
- 拟用 env/tier/team（人工确认）：env=?（dev/test/prod） tier=? team=?
- 是否需要修改现有清单：是/否；如需要：patch 内容、备份位置、执行人/时间：
```

**D. 回填模板（Q5 规则归属清单）**

```text
- rules 目录是否存在：是/否
- 现有 *.yml 清单（文件名 | 大小 | mtime | sha256 | 归属[受管/非受管手工] | 是否被当前 rule_files 引用 | 是否与包内 jvm.yml 同名冲突）
- state/prometheus-rules-managed.list：不存在 / 内容
- manifest.list 中 rules 相关记录：无 / 内容
- 处置建议（人工确认，未经确认不删除）：保留为人工规则 / 移出或改名 / 纳入安装包管理
```

### 14.6 Q8 现场证据与 Q5 方案审计结论（2026-12-23）

#### A. Q8 现场证据（已证实，已回填 5.4）

- `jvm.tsv`：`line=7 NF=7`，`gateway	server1	8080	/metrics/jvm/gateway	-	true	192.168.1.2`；`labels=-`，无 `env`/`tier`/`team`；
- `hosts.tsv`：`server1	host	192.168.1.2	9443	server1	192.168.1.2	true`；
- `targets/jvm.json`：`targets=["192.168.1.2:9443"]`，`labels={"app":"gateway","host":"server1","__metrics_path__":"/metrics/jvm/gateway"}`；
- Prometheus：`up{job="jvm",app="gateway"}=1`，series 标签仅 `app`/`host`/`instance`/`job`。

**证据分级**：
- **已证实**：上述现场输出；现有 `gateway` 行与 target 标签缺 `env`/`tier`/`team`；采集 UP；新校验下当前行会触发 `[清单错误] jvm.tsv:7`；
- **推断**：无（不依据历史笔记推断 `env`/`tier`/`team`）；
- **待确认**：`env`/`tier`/`team` 人工取值；现场是否存在 `uat`/`staging` 清单项；
- **未执行**：未修改 `jvm.tsv`、未生成迁移 patch、未进入第 3 步；Q8 不判定完成。

#### B. Q5 方案审计（只读代码审计；未实现、未测试，不构成最终批准）

**结论（第 5 步审计时的历史代码快照；修复见 14.9）**：当时代码不具备 rules 受管/非受管保护能力；9.1/9.2 的方案在代码层可行，但存在 **3 个必须修改点**（`render-config.sh` 的 rules/状态清单管理与恢复、`uninstall-core.sh` 的非受管文件保护、manifest/目录递归删除风险），必须实现并经测试与独立审计后才能判定 Q5 通过。Q5 现场 rules 盘点已完成（见下 C，当前无 rules 目录/文件/状态清单）；第 3 步已实现，第 5 步审计发现的 P1/P2 已修复并复测（14.9）。

| 关注点 | 当前代码事实（已证实） | 必须实现的控制点 | 验证/测试要求（第 4/5 步） |
|---|---|---|---|
| 1. 现有 rules 文件完整保留 | 当前安装包无 `deploy/monitor/rules/`；`render-config.sh:274-278` 仅在宿主机 `rules/` 存在时扫描；`install-monitor-stack.sh:24-32` 不复制 rules；现场是否存在 rules 文件待 Q5 B 输出 | apply 前完整备份 `rules/` 与状态文件；受管文件按状态清单识别；只删除“状态清单内且包内已移除”的受管文件；非受管文件不删不改；同名冲突 fail-closed；dry-run 列出受管/非受管/冲突 | FT-40：放置非受管 `test-manual.yml`，apply 前后文件内容/哈希/权限不变；备份可恢复 |
| 2. 非受管规则继续参与加载 | 旧逻辑 `rule_files` 来自宿主机 `rules/*.yml`（`render-config.sh:275-276`）；若新逻辑只列包内文件，非受管规则会静默失效 | `rule_files` = `alerts.yml` + staging 受管文件 + 现有非受管 `*.yml` 显式合并（排序去重）；promtool 校验全部；apply 后 `/api/v1/rules` 核对原有 `hard`/`baseline`、受管 `jvm-availability`/`jvm-baseline`、非受管规则组；`verify.sh` 同步全量检查；任一规则文件语法错误必须失败且不写文件 | FT-40/FT-41：人工规则含唯一 group/alert，apply/refresh/item-offline 后 `/api/v1/rules` 持续出现；受管/非受管/`alerts.yml` 分别构造语法错误均 apply 非 0 且不写任何文件、旧规则保持加载 |
| 3. 同名冲突安全阻止 apply | 当前无冲突检查；直接镜像会覆盖同名人工文件；`apply` 现有逻辑会写 `prometheus.yml`/`alerts.yml`/`targets` | 在写任何配置/状态文件前比较包内 basename 与宿主机非受管 basename；冲突时退出非 0，输出包内/宿主机差异与处理指引；不删除/不覆盖/不改 targets/prometheus.yml/rules/state | 放置非受管 `jvm.yml` 后 apply：退出非 0；`rules/`、`prometheus.yml`、`alerts.yml`、`targets/`、状态清单哈希与 mtime 均不变；报错含文件名/差异/处理提示 |
| 4. apply 失败完整恢复 | `render-config.sh:377-382` 的 `restore_prom` 只恢复 targets/prometheus.yml/alerts.yml，无 rules/状态清单；`:383-385` 的 `main_changed` 不含 rules | 备份 `$BK_P/rules/` 与状态文件（记录原本是否存在）；`restore_prom` 恢复 rules 目录、状态文件、prometheus.yml/alerts.yml/targets；原本不存在的新建文件/目录在回滚时删除；覆盖写入失败、校验失败、SIGHUP reload 验证失败；reload 失败时恢复后再 SIGHUP 旧配置；写 audit/evidence | 模拟写入失败/非法规则/reload 失败：回滚前后受管+非受管 rules、状态清单、prometheus.yml/alerts.yml/targets 哈希完全一致；原本无 rules/state 场景也能清理干净 |
| 5. uninstall 保留非受管文件及必要目录 | `uninstall-core.sh:128` 的 `RM` 使用 `rm -rf`；`:291-304` 先删 manifest file 再倒序删 manifest dir；manifest 含 `$P1_PROM_DIR`（`install-monitor-stack.sh:31`、`render-config.sh:397`）→ 会递归删除 rules 下非受管文件；`TMP_MANIFEST` 仅复制 manifest（`:75-80`），未复制状态清单；残留检查 `:320-334` 只看 `$P1_ROOT` 顶层 | 卸载前将状态清单复制到 /tmp；识别非受管规则；只删受管规则文件；存在非受管文件时跳过 `$P1_PROM_DIR` 及必要父目录的递归删除，保留文件与目录；输出 `[人工保留]` 清单；残留结果明确区分受管残留与人工保留项（不谎报残留 0）；dry-run 显示保留计划 | **完整流程模拟**（临时根目录 + manifest 含 `$P1_PROM_DIR` + 非受管规则）：apply→refresh→item-offline→uninstall dry-run/实跑；文件与必要父目录保留且字节/哈希不变，输出明确提示；无人工规则时卸载仍全清、残留 0；不只测单独函数 |
| 6. manifest 与卸载逻辑误删风险 | manifest 仅记录路径，无所有权信息；`manifest_add dir "$P1_PROM_DIR"` 已存在；若新增 `manifest_add dir "$P1_PROM_DIR/rules"` 会被 `RM` 递归删除；卸载校验只检查路径边界；`--keep-*` 不覆盖 rules | 受管规则文件与状态文件按 `file` 记录；rules 目录不依赖普通 `dir` 递归删除；`uninstall-core.sh` 显式保护 `$P1_PROM_DIR/rules` 及其父目录链（`$P1_PROM_DIR` 等）：存在非受管文件时不得对父目录执行 `rm -rf`，仅空目录 `rmdir`；状态清单先复制到 /tmp 再处理；文档说明 `--keep-*` 与人工规则保留语义；`item-offline`/`inventory-merge` 回滚调用 render-config 时遵循同一 rules 冲突/恢复逻辑并保留证据 | 检查 manifest 行、卸载 dry-run/实跑、残留输出、`--keep-*` 组合；模拟 `$P1_PROM_DIR` 在 manifest 且含非受管规则时不会误删；验证后续目录级删除不会删掉已保留文件 |

#### C. Q5 现场 rules 证据（已证实，2026-12-23 回传）

| 检查项 | 现场输出（摘要） | 结论 |
|---|---|---|
| `/opt/monitoring/etc/prometheus/rules` | `ls: cannot access '/opt/monitoring/etc/prometheus/rules': No such file or directory`；`find`/`sha256sum` 无输出；`for` 循环无输出 | 目录不存在，无任何规则文件（受管或人工） |
| `prometheus.yml` 的 `rule_files` | 第 11-13 行：`rule_files:` 仅 `- /etc/prometheus/alerts.yml` | 当前未引用 `rules/` 下任何文件 |
| `/opt/monitoring/state/` | `manifest.list`（3900）、`nat-no-snat.list`、`ufw-rules.list`、`version.json` | `prometheus-rules-managed.list` 不存在 |
| `manifest.list` 中 rules 记录 | `grep -n 'rules'` 仅命中 `83:file|/opt/monitoring/state/ufw-rules.list|` | 无 Prometheus rules 相关 manifest 记录；第 83 行是 ufw 规则记录文件，不是规则文件 |

**Q5 证据分级**：
- **已证实**：上述现场输出（当前无 `rules/` 目录、无规则文件、无受管状态清单、manifest 无 rules 记录、`rule_files` 仅 `alerts.yml`）；上述代码行号与现有删除/回滚路径；
- **推断**：无（不因当前为空而假设今后没有人工规则；保护逻辑仍需实现）；
- **待确认**：第 3 步实现后的测试与独立审计结果；
- **当前状态**：Q5 现场盘点完成（当前无现有规则需要清理/迁移）；第 3 步实现、第 4 步本地验证、第 5 步独立审计 P1/P2 修复并复测（14.9）；待独立复审与第 6 步实机验证。

### 14.7 用户反馈风险澄清与新增验收场景（2026-12-23）

针对实施清单的三个前置风险，已核对当前代码并更新方案如下：

| 风险 | 当前代码事实（已证实） | 澄清后的设计 | 对应测试 |
|---|---|---|---|
| 1. Blackbox TLS 证书挂载范围 | `deploy/install/install-certs.sh:124-133`：`$P1_TLS`（`/opt/monitoring/tls`）含 `ca.crt`、`server.crt`、`server.key`（OpenResty 服务端私钥），监控主机另有 `prometheus.crt`、`prometheus.key`；整体挂载会把 `server.key` 暴露给 blackbox，不可接受 | 新增独立最小目录 `$P1_ROOT/etc/blackbox/tls/`（`P1_BLACKBOX_TLS`，目录 700），仅放 `ca.crt`(644)、`prometheus.crt`(644)、`prometheus.key`(600)；compose 只挂载 `../../etc/blackbox/tls:/etc/blackbox_exporter/tls:ro`；`install-monitor-stack.sh` 负责创建/复制/刷新/manifest；`verify.sh` 检查文件/权限/无 `server.key`/挂载路径；详见 6.2 | FT-38、FT-42 |
| 2. Prometheus 规则加载范围 | 现有 `rule_files` 仅 `alerts.yml`；旧 `render-config.sh:274-278` 扫描宿主机 `rules/`；新方案若只列包内规则会导致非受管规则静默失效或错误报告成功 | `rule_files` 显式包含 `alerts.yml` + 受管规则 + 非受管规则；promtool 校验全部；任一文件（含 `alerts.yml`）语法错误时 apply 非 0、不写任何文件、不热加载、旧规则继续生效；`verify.sh` 从本地文件解析全部期望 group 并核对 `/api/v1/rules`；详见 9.2/9.4 | FT-37、FT-41 |
| 3. uninstall 父目录递归删除保护 | `uninstall-core.sh:128` 的 `RM` 为 `rm -rf`；`:291-304` 按 manifest 删除 dir；manifest 含 `$P1_PROM_DIR`（`install-monitor-stack.sh:31`、`render-config.sh:397`）→ 即使单独保护规则文件，后续目录级删除仍可能删除父目录与非受管文件；`:75-80` 只复制 manifest，未复制状态清单 | 卸载前复制状态清单到 /tmp；文件阶段只删受管规则；目录阶段若存在非受管规则，禁止对 `$P1_PROM_DIR`、祖先目录、`$P1_ROOT` 执行 `rm -rf`，只对空目录自底向上 `rmdir`；保留文件与必要目录并输出 `[人工保留]` 清单；残留区分受管残留与人工保留项；必须做**完整卸载流程模拟**而非只测函数；详见 9.1/第 11 节第 12 项 | FT-40（含 apply→refresh→item-offline→uninstall 全流程） |

**Q5 重点验收场景（已加入 FT-40）**：人工在 `rules/` 放入非受管规则（含唯一 group/alert），依次执行 `apply`、`refresh`、`item-offline`、`uninstall`，验证：
- 该文件在每一步后始终保留（字节/哈希/mtime 不变）；
- `apply`/`refresh`/`item-offline` 后该规则仍被 Prometheus 加载（`/api/v1/rules` 包含其 group）；
- `uninstall` 后文件及必要父目录保留（未被父目录 `rm -rf` 删除），输出明确列出人工保留项；
- 同名冲突时 `apply` 拒绝且不修改任何文件。

**Q8 标签填写方式（已确认原则，取值仍待人工确认）**：
- 人工确认实际值后**直接填写到 `jvm.tsv`**（最简单稳妥）；`env` 必填；`tier`/`team` 确认后填写，不确定或无明确归属就留空省略（不写 `team=-`）；
- 仅格式示例（不代表 gateway 实际属性）：`env=prod`、`env=prod;tier=gateway`、`env=prod;tier=gateway;team=ops`；
- 填写前备份 `jvm.tsv`，填写后先 `apply --dry-run` 检查清单校验通过，再考虑正式实施；当前不修改清单、不生成迁移 patch。

### 14.8 第 4 步本地验证结果（2026-12-23，只读/临时目录模拟，不触碰生产）

**环境限制**：本机 Windows Git Bash，非 root（uid 197609），无 Docker/promtool/OpenResty/systemd/Grafana/jq；因此 apply/卸载/回滚模拟使用临时包副本与临时根目录，并对 `need_root`/`p1_lock` 做仅测试用的绕过，另用桩命令 `flock`/`promtool`/`docker` 触发分支；所有临时目录已清理，未修改生产或现有清单。真实系统行为仍需第 6 步实机验证。

| 测试项 | 结果 | 说明 |
|---|---|---|
| `bash -n` 全部脚本 | PASS（25/25） | 含 `render-config.sh`、`monitoring-ctl.sh`、`install-monitor-stack.sh`、`verify.sh`、`uninstall-core.sh` 等 |
| JSON 解析 | PASS | `jvm.json`、`hosts.json`、`overview.json` |
| YAML/配置结构静态检查 | PASS（按静态断言） | `blackbox.yml` 含 `http_2xx_mtls` 与 TLS 路径；compose 仅挂载 `etc/blackbox/tls`；`rules/jvm.yml` 含 `jvm-availability`/`jvm-baseline`、`JvmHealthFail` 为 P2、活动规则无 `absent(`、无 Tab；本机无 YAML/promtool 解析器，语法实机校验待第 6 步 |
| 标签/路由 dry-run | PASS（16/16） | 合法 `env=prod;tier=gateway`、`env=dev;tier=other;team=ops` 通过；缺 `env`、覆盖 `app`/`host`、重复键、非法 `tier`/`team`、未知键、空值、`route=/metrics/node`、`route=/health/jvm/gateway` 均报 `[清单错误] jvm.tsv:1`；middleware 自定义 labels 仍允许且禁止覆盖 `name`；非受管规则 dry-run 识别并加入 `rule_files`；同名冲突 dry-run 拒绝 |
| 首次 apply（模拟根） | PASS | 写入 `rules/jvm.yml`、`state/prometheus-rules-managed.list`、`prometheus.yml`（含 `alerts.yml` + `rules/jvm.yml`、`jvm-health` job）、`targets/jvm.json`、`targets/jvm-health.json`（含 URL/env/tier）、manifest 记录受管文件与状态清单 |
| 路由模板渲染（`--host server1`） | PASS | `jvm-gateway.conf` 同时含 `/metrics/jvm/gateway` 与 `/health/jvm/gateway`（proxy 到 `/actuator/health`） |
| 非受管规则保留与加载 | PASS | 第二次 apply 后 `test-manual.yml` 字节不变、显式加入 `rule_files`、不写入受管状态清单/manifest |
| 受管规则新增/移除 | PASS | 新增受管文件写入并加入 `rule_files`；从包内移除后宿主机文件被删且移出 `rule_files`，非受管规则保留 |
| 同名冲突 fail-closed | PASS | 宿主机非受管 `jvm.yml` 时 apply 非 0，所有现有文件哈希不变、未创建状态清单 |
| promtool 失败不写文件 | PASS | 桩 promtool 失败时 apply 非 0、有明确报错、未创建 `etc/prometheus`；桩 promtool 通过时正常写入 |
| SIGHUP reload 失败回滚 | PASS | 桩 docker 使热加载报错：apply 非 0，`rules`（受管+非受管）、状态清单、`prometheus.yml`、`alerts.yml`、`targets` 全部恢复为 apply 前哈希 |
| `item-offline jvm gateway`（模拟根） | PASS | 行 `enabled=false`；`targets/jvm.json` 与 `targets/jvm-health.json` 均移除 gateway；生成备份与审计 |
| 卸载 dry-run / 实跑（含非受管规则） | PASS | dry-run 显示保留计划；实跑保留 `test-manual.yml`（字节不变）及父目录，删除受管规则/状态清单/Prometheus 配置；输出 `[人工保留]` 与“人工保留非受管规则文件 1 个”；受管残留 0 |
| 无人工规则卸载 | PASS | 全清、安装根删除、`本版残留 0 项` |
| `jvm-add --dry-run` | PASS | 生成 `labels=env=prod;tier=gateway`（未填 team 时省略）；非法 env 被拒绝 |
| LF 检查 / 文档归档 | PASS | 所有文本文件无 CRLF；两份 temp 文档已在 `docs/temp/archive/` 并注明取代 |

**第 4 步顺带修复**：`render-config.sh` 在 `set -e/pipefail` 下，`promtool check config ... | tail -20; die ...` 与 `openresty -t ... | tail -20; restore_routes; die ...` 可能因管道非 0 提前退出而跳过报错/回滚；已改为 `if ! ...; then ... | tail -20 || true; die/restore ...`，并已由上述 promtool 失败测试验证。

**本地未覆盖/待第 6 步实机验证**：真实 promtool/Prometheus SIGHUP/`/api/v1/rules`、Blackbox v0.25.0 配置/mTLS/`/probe`、OpenResty `openresty -t` 与 health 路由、Grafana 11.1.4 `query_result`/Repeat/动态卸载、`install-monitor-stack.sh` 最小证书目录复制与 blackbox 重启、`verify.sh` 实机检查、health 异常 503/body 检测、Micrometer 实际指标名/标签。

### 14.9 第 5 步独立只读审计结论与修复（2026-12-23）

独立只读审计报告结论：**存在 2 项 P1、8 项 P2、5 项 P3**，已按 P1/P2 全部修复并复测；P3 中可落地的已处理/记录。审计与修复明细如下（修复文件涉及 `render-config.sh`、`install-monitor-stack.sh`、`verify.sh`、`uninstall-core.sh`、`monitoring-ctl.sh`、`paths.sh`、`docker-compose.yml`、相关 docs）：

| 编号 | 审计发现（摘要） | 修复措施 | 复测/状态 |
|---|---|---|---|
| P1-1 | Prometheus 容器仍整体挂载 `../../tls`，暴露 OpenResty `server.key` | 新增 `P1_PROM_TLS="$P1_PROM_DIR/tls"` 最小目录；compose 改为 `../../etc/prometheus/tls:/etc/prometheus-tls:ro`；`install-monitor-stack.sh` 仅复制 `ca.crt`/`prometheus.crt`/`prometheus.key` 并校验白名单；`verify.sh` 检查目录/权限/无额外条目/运行容器 Mounts | 已修复；`bash -n` 通过；实机容器挂载检查待第 6 步（FT-42） |
| P1-2 | promtool 不可用时仅 `warn` 后继续写入，违反“语法错误失败不写文件” | `render-config.sh` 在 `validated=0` 时直接 `die` 拒绝写入；`install-monitor-stack.sh` 首次安装前预拉取 `prom/prometheus:v2.53.1` 镜像用于校验；修正 host promtool 失败路径的 `pipefail` 提前退出问题 | 已修复；无 promtool 场景测试拒绝写入；桩 promtool 失败测试明确报错且不创建 `etc/prometheus` |
| P2-1 | SIGHUP 验证仅查 group 名且 3 秒兜底，存在误报成功 | 解析 group + alert/record 全部名称并核对 `/api/v1/rules`；必须出现 `Completed loading of configuration file` 且无加载错误才成功，移除 3 秒兜底；按行读取名称避免分词 | 已修复；桩 docker/curl 成功路径测试通过（全部名称校验）；reload 失败路径测试通过 |
| P2-2 | `restore_prom` 失败只 warn、宣称已回滚；回滚先删全部 rules 会临时删除非受管规则；恢复后不验证旧配置加载 | 重写 `restore_prom`：只按受管文件名原子恢复/删除受管文件，不触碰非受管；失败收集后 `die` 报告“回滚不完整+备份路径”；新增 manifest 备份/恢复；恢复后 SIGHUP 并验证完成日志；失败时明确报告未验证成功 | 已修复；reload 失败测试确认哈希全量一致且旧配置重新加载验证通过；不完整回滚路径报错文案已区分 |
| P2-3 | 卸载残留检查跳过保留顶层目录，可能漏报其它残留；有保留规则时仍输出“本版残留 0 项/ok” | 残留检查改为递归逐项白名单（仅 `--keep-*` 目录、非受管规则文件及其祖先目录允许），其它任何残留均报 `[残留]`；保留文件卸载后复核存在与哈希；输出区分“受管残留 N 项；人工保留非受管规则文件 M 个（未删除）”；审计结果 `ok-preserved-rules=M` | 已修复；stray 文件被捕获（非 0）；保留场景输出“受管残留 0 项；人工保留…1 个”；无人工规则仍“本版残留 0 项” |
| P2-4 | 最小证书目录未强制仅三文件、安装不清理额外密钥；verify 仅查两个文件名且不查运行容器 | `install-monitor-stack.sh` 对两个最小目录 `chmod 700`、白名单外条目 fail-closed（不自动删）；`verify.sh` 白名单遍历目录（含 symlink）、检查运行中 blackbox/prometheus Mounts 未挂 `$P1_TLS` 整体 | 已修复；静态检查通过；运行容器 Mounts 待第 6 步（FT-42） |
| P2-5 | verify 未显式校验受管规则文件存在，也未反向校验 `prometheus.yml` 声明的 `rule_files` 是否存在 | `verify.sh` 增加 `state/prometheus-rules-managed.list`、`rules/jvm.yml` 与状态清单中每个受管文件存在检查；解析 `rule_files:` 逐条映射宿主机路径并检查存在 | 已修复；`bash -n` 通过；实机 verify 待第 6 步 |
| P2-6 | 固定路径限制只覆盖 JVM；middleware 可占 `/metrics/node` 或 `/health/jvm/*`；自动 health 路由未登记 `seen_route` | awk 中 JVM 自动 `/health/jvm/<app>` 加入 `seen_route`；middleware `route_path` 同样禁止 `/metrics/node` 与 `/health/jvm/*`；`middleware-add` 交互校验同步增加 | 已修复；dry-run 测试确认 middleware `/metrics/node`、`/health/jvm/foo` 均被拒绝 |
| P2-7 | `jvm-add` 先写 `jvm.tsv` 再 apply，无预校验/失败回滚 | `jvm-add` 在临时 inventory 副本写入候选行并 `render-config --dry-run` 预校验，失败不写 `jvm.tsv`；备份路径保留，apply 失败自动恢复 `jvm.tsv` 并写审计 | 已修复；跨行路由冲突场景测试确认预校验失败且 `jvm.tsv` 未写 |
| P2-8 | 规则文件名未做白名单，可能破坏 YAML/manifest | 对包内规则、受管状态清单、宿主机非受管规则 basename 强制 `^[A-Za-z0-9_.-]+\.yml$`，不合法 fail-closed（不写文件） | 已修复；静态检查与现有测试通过 |
| P3-1 | verify 无 JVM 行时未检查 targets 残留/无 `jvm.json` 检查；`-e` 未覆盖悬空链接；组解析简单 | 启用 JVM 时同时检查 `jvm.json` 与 `jvm-health.json`；无启用行时检查若存在则不含 app；最小证书目录改为白名单遍历（覆盖 symlink）；组解析保留受控缩进匹配并扩展规则名称校验 | 已部分处理；实机 verify 待第 6 步 |
| P3-2 | 非受管规则内容变化不触发 `main_changed` | 存在非受管规则时保守将 `rules_changed=1`，apply 触发一次 SIGHUP 热加载并验证 | 已修复（有非受管规则时 apply 会热加载一次） |
| P3-3 | manifest 未随规则删除/回滚清理 | apply 前备份 manifest 并在 `restore_prom` 恢复；删除旧受管规则时 `manifest_remove` 清理对应记录 | 已修复 |
| P3-4 | 卸载临时副本在确认前创建，取消/失败时部分未清理 | `cleanup_tmp` 在未完成时清理 `TMP_UFW/TMP_NAT/TMP_RULES_STATE`（保留 manifest 副本并提示）；完整副本清理仍由完成路径处理 | 已部分处理 |
| P3-5 | 文档部分过期/与代码不一致 | 更新 6.2、9.1、9.2、9.4、14.4、14.9、FT-42、docs/00/01/04/09 等；历史快照保留说明 | 已更新 |

**第 5 步复测结果（临时根/桩命令模拟）**：
- `bash -n` 修改脚本通过；`jvm.json` JSON 解析通过；
- 无 promtool/docker 时 `render-config` fail-closed 拒绝写入；有桩 promtool 时合法 dry-run 通过；
- middleware `/metrics/node`、`/health/jvm/foo` 被拒绝；`jvm-add` 跨行路由冲突预校验失败且未写 `jvm.tsv`；
- SIGHUP 成功路径：桩 docker 完成日志 + 桩 curl API 返回全部 group/规则名称，apply 成功且提示“SIGHUP 热加载并验证”；
- SIGHUP 失败路径：apply 非 0，`rules`（受管+非受管）、状态清单、`prometheus.yml`、`alerts.yml`、`targets` 哈希全量恢复，旧配置重新加载验证通过；
- 卸载：保留非受管规则场景输出“受管残留 0 项；人工保留非受管规则文件 1 个（未删除）”、文件字节不变、审计 `ok-preserved-rules=1`；保留目录下 stray 文件被报告 `[残留]` 且退出非 0；无人工规则仍全清、`本版残留 0 项`；
- 注：本机无 promtool/Docker/OpenResty/Grafana，以上为本地模拟；真实容器挂载、SIGHUP、blackbox、verify、Grafana 行为仍待第 6 步实机验证。

**独立复审结论（第 5 步）**：**通过**。2 项 P1、8 项 P2 均确认修复正确，无新 P1/P2；P3 已处理（规则 basename 禁止前导 `-` 并给 grep 加 `--`、最小证书目录符号链接 fail-closed、jvm-add 非 monitor 主机预校验参数、manifest 备份缺失计入回滚失败、文档表述同步等），其余 P3（manifest_remove 失败即 die、middleware-add 无预校验/回滚、verify 细节健壮性、非受管规则存在时每次 apply 保守 SIGHUP）记录为已知边界/后续改进。详见复审报告（本轮只读审计）。

---

## 15. 实施步骤与出口条件

1. 第 1 步（已完成）：依据当前真实代码核对设计（只读）；
2. 第 2 步（已完成）：输出正式方案；Q1–Q7 已确认并回填；Q8 现场证据已回填（5.4/14.6 A），标签取值由人工填写时决定（不推断、不作为实施前置门禁）；Q5 现场 rules 盘点已完成（9.1/14.6 C），方案审计（代码层）已完成并列出控制点（14.6 B），补充风险澄清见 14.7；
3. 第 3 步（已完成）：按第 11 节修改脚本、模板、配置、文档；执行 Q7 归档（不删除原始内容）；
4. 第 4 步（已完成）：本地静态检查、配置生成、清单校验与回滚模拟；结果见 14.8（本地通过项与环境限制均已列明）；
5. 第 5 步（已完成）：独立只读审计 → 修复 P1/P2 → 独立只读复审通过（14.9）；P1/P2 全部修复，无新 P1/P2；P3 已处理/记录；
6. 第 6 步：审计通过后，才安排生产环境部署与验收（执行第 12 节 FT-32..FT-42 与阶段一回归）；在此之前**不判定 GO**。

---

## 16. 文档维护

- 本文件为阶段二正式方案；`docs/temp/阶段二说明.md`、`docs/temp/阶段二设计思路.md` 已按 Q7 移入 `docs/temp/archive/` 并在 `docs/temp/archive/README.md` 注明“已被 `docs/10-阶段二-JVM监控.md` 取代”（保留原文，不直接删除），待正式验收后再决定清理；
- 后续阶段二实现变更、基线阈值校准结果、实机验证记录、Q8/Q5 现场只读核查输出、风险澄清与验收结果应回写本文件（特别是 5.4、9.1、14.1、14.2、14.5、14.6、14.7 与 8.2 阈值表）。

---

## 17. 部署与升级步骤（第 6 步执行手册）

> 说明：阶段一/二通用安装命令见 `README.md`、`docs/01-安装流程与必须文件清单.md`；日常 JVM 新增/下线见 `docs/04` 3.2/3.7 与本文第 10 节；回滚见第 13 节。以下为**现有阶段一环境升级到阶段二**的具体步骤（假设安装包上传到 `/home/ops-monitoring-plan`，实际路径按现场替换；旧版 `output/ops-monitoring-plan/deploy/` 不动）。
>
> **原则**：只通过安装包脚本操作；先备份、先 dry-run、失败有原因/证据；不手工改 `routes/*.conf`/`targets/*.json`；不恢复主机间 SSH/SCP。

### 17.1 升级前准备

1. **上传新安装包**：将更新后的 `phase1/` 上传到需要执行 `apply/refresh` 的机器：
   - 监控主机 SERVER3（必须）：`/home/ops-monitoring-plan/`（保持 LF；若从 Windows 文本上传被转 CRLF，按 README 换行提示先 `sed -i 's/\r$//'` 或用二进制方式上传）；
   - JVM 所在主机 SERVER1（必须，用于更新 `/health/jvm/<app>` 路由模板）：同样上传到 `/home/ops-monitoring-plan/`；
   - 其他被监控主机（如 SERVER2）：若后续要在该机执行 `apply/refresh` 或有 JVM 应用，也上传新包；纯主机/中间件且暂不 refresh 的机器不影响本次 JVM 上线。
2. **备份**（只读准备，不修改业务）：
   ```bash
   # SERVER3（监控主机）
   sudo bash /home/ops-monitoring-plan/monitoring-ctl.sh backup
   sudo cp -a /opt/monitoring/etc/inventory/jvm.tsv \
     /opt/monitoring/backups/jvm.tsv.pre-phase2-$(date +%Y%m%d-%H%M%S)

   # SERVER1（JVM 应用主机）
   sudo cp -a /opt/monitoring/etc/inventory/jvm.tsv \
     /opt/monitoring/backups/jvm.tsv.pre-phase2-$(date +%Y%m%d-%H%M%S)
   ```
3. **确认前置条件**：
   - 应用已暴露 `/actuator/prometheus` 与 `/actuator/health`（正常 200；DOWN 应为 503 且 `show-details=never`）；
   - 监控主机可拉取 `prom/prometheus:v2.53.1`（`install-monitor-stack.sh` 首次会预拉取用于 promtool 强制校验；离线环境先 `docker load` 该镜像）；
   - 当前 SERVER3 无既有 `rules/` 文件（2026-12-23 已只读确认；若后续现场新增了人工规则，升级前先按 9.1 确认归属，不要直接覆盖/删除）；
   - 应用主机 ufw 已允许监控主机访问 9443（沿用阶段一规则，无需新增端口）。

### 17.2 更新 `jvm.tsv` 标签（必须，否则新校验会拒绝）

现有 `gateway` 行 `labels` 为 `-`，新校验要求启用 JVM 行必须有 `env`。由人工确认实际值后**直接填写**（不要写 `team=-`；`tier`/`team` 不确定就省略）：

- 监控主机 SERVER3：`/opt/monitoring/etc/inventory/jvm.tsv` 的 `gateway` 行（第 7 行）`labels` 列改为例如 `env=prod` 或 `env=prod;tier=gateway`（仅格式示例，按实际确认值填写；`env` 必须是 `dev|test|prod` 之一；`tier` 可选 `gateway|backend|batch|other`；`team` 可选且需匹配 `^[a-z][a-z0-9_-]{1,31}$`）；
- 应用主机 SERVER1：本机 `/opt/monitoring/etc/inventory/jvm.tsv` 的对应行也填相同 `env`/`tier`/`team`（因为 `apply --host server1` 会校验本机清单；若只改监控主机，可改用 17.4 的 host view 下发流程覆盖本机清单）。

填写后先 dry-run（在对应机器执行；`apply --dry-run` 不写文件、不 reload/重启）：
```bash
# SERVER1
sudo bash /home/ops-monitoring-plan/monitoring-ctl.sh apply --dry-run

# SERVER3
sudo bash /home/ops-monitoring-plan/monitoring-ctl.sh apply --dry-run
```
期望：无 `[清单错误]`、dry-run 正常输出；若报 `[清单错误] jvm.tsv:<行号>` 按提示修正后再继续。

### 17.3 升级应用主机路由（SERVER1，建议先做）

```bash
# SERVER1：生成含 /metrics/jvm/gateway 与 /health/jvm/gateway 的新路由并 reload OpenResty
sudo bash /home/ops-monitoring-plan/monitoring-ctl.sh apply --host server1
# 可选只读验证：
cat /opt/monitoring/etc/openresty/routes/jvm-gateway.conf   # 应同时含两个 location
sudo bash /home/ops-monitoring-plan/monitoring-ctl.sh local-status
```
> 若 SERVER1 本机没有更新 `jvm.tsv` 标签，可跳过本步，改为先完成 17.4 监控主机刷新后按 17.4 的 host view 流程下发到 SERVER1 再 `apply --host server1`。

### 17.4 升级监控主机（SERVER3）

`refresh` 会依次执行 `install-monitor-stack.sh`（预拉取镜像、复制 `jvm.json`/`blackbox.yml`/compose、创建最小证书目录、render-config 校验规则并热加载、compose up）、`install-gateway.sh`、监控主机路由渲染、`install-ui.sh`；`apply` 仅渲染 Prometheus 配置/targets/规则，**首次升级必须用 `refresh` 才能把新看板/blackbox 配置/最小证书目录部署到位**。

```bash
# 预览（不修改）
sudo bash /home/ops-monitoring-plan/monitoring-ctl.sh refresh --dry-run

# 实跑升级（需要 root；会校验 promtool、热加载 Prometheus、创建 etc/blackbox/tls 与 etc/prometheus/tls）
sudo bash /home/ops-monitoring-plan/monitoring-ctl.sh refresh
```
说明：
- `refresh` 内 `install-monitor-stack.sh` 调用的 `render-config --apply --skip-routes` 会校验 `alerts.yml` + `rules/jvm.yml`（+ 现场非受管规则），promtool 不通过则失败不写文件；
- Prometheus 配置/规则有变化时优先 SIGHUP 热加载并验证完成日志与 `/api/v1/rules`，失败自动回滚；仅在必要/失败时重启；
- `blackbox.yml` 或最小证书目录内容变化且 blackbox 原本运行时，`install-monitor-stack.sh` 会重启 blackbox；
- `compose` 变更（Prometheus 挂载改为最小证书目录）会由 `docker compose up -d` 重建对应容器；
- 若 `refresh` 失败：按输出“查哪里/证据”排查，配置/规则已自动回滚（或明确提示回滚不完整及备份路径）；修复后重跑 `refresh`。

### 17.5 如采用 host view 同步 SERVER1 清单（替代 17.2/17.3 的手工填写）

```bash
# SERVER3：导出 server1 本机视图（只含 server1 行）
sudo bash /home/ops-monitoring-plan/monitoring-ctl.sh inventory-export-view server1 --out /tmp/inventory-view-server1.tar.gz
# 经堡垒机/运维平台传到 SERVER1 后（root 属主）：
sudo bash /home/ops-monitoring-plan/monitoring-ctl.sh inventory-apply-view /tmp/inventory-view-server1.tar.gz
sudo bash /home/ops-monitoring-plan/monitoring-ctl.sh apply --host server1
```
> 监控主机仍为全局唯一权威源；不得整文件覆盖监控主机 inventory，不得使用已禁用的 `inventory-push`。

### 17.6 部署后验证（第 6 步验收入口）

```bash
# SERVER3：体检（含规则加载范围、jvm/jvm-health targets UP、最小证书目录/挂载、阶段一回归项）
sudo bash /home/ops-monitoring-plan/monitoring-ctl.sh verify

# 只读确认（按需）
curl -s http://127.0.0.1:9090/api/v1/query --data-urlencode 'query=up{job="jvm"}'
curl -s http://127.0.0.1:9090/api/v1/query --data-urlencode 'query=probe_success{job="jvm-health"}'
curl -s http://127.0.0.1:9090/api/v1/rules | grep -o '"name":"jvm-[^"]*"'
docker inspect -f '{{range .Mounts}}{{.Source}} -> {{.Destination}}{{"\n"}}{{end}}' blackbox prometheus
ls -la /opt/monitoring/etc/blackbox/tls /opt/monitoring/etc/prometheus/tls
```
- 浏览器访问 Grafana（`https://<入口>/monitoring/grafana/`）→ `ET 监控 · JVM`：变量 `env/host/app/detail_app` 出现 `gateway`，总览/详情面板有数据；
- 按 `docs/07` FT-32～FT-42 执行阶段二验收（健康异常 503 在测试/维护窗口验证；动态新增/下线与卸载保护见 FT-35/36/40）；
- 验收证据与结果回填本文件 14.2/14.8/14.9 及验收记录。

### 17.7 全新安装（非升级场景）

按 `docs/01` 第 1 节执行：证书机 `install.sh --role ca` → 监控主机 `install.sh --role monitor --name server3` → 业务主机 `install.sh --role host --name server1` 等 → 监控主机 `monitoring-ctl.sh verify`。`install.sh` 已自动包含阶段二的规则/看板/最小证书目录/预拉取校验；随后按 `docs/04` 3.2 添加 JVM 应用并执行 `verify`。

### 17.8 升级失败/回滚

- 配置/规则/目标回滚：见第 13 节；`apply`/`refresh` 失败会自动回滚并保留 `backups/prom-*`；
- 如需整体退回旧安装包：恢复旧版 `phase1/` 上传包，在对应主机重新执行 `refresh`（监控主机）与 `apply --host <host>`（应用主机）；`jvm.tsv` 备份在 `backups/jvm.tsv.pre-phase2-*`（注意旧版代码不校验 `env`，回退后现有行仍可用）；
- 升级后 `verify` 失败时优先检查：`jvm.tsv` 是否已填 `env`、是否执行过 `refresh`（最小证书目录/新看板未部署会导致 verify FAIL）、promtool 镜像是否可用、`/health/jvm/<app>` 路由是否已在 SERVER1 apply、blackbox 日志与 `probe_success`。

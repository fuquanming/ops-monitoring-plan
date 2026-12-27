# 独立复核审计 · `docs/00-阶段一-监控安全架构总览.md`

| 项 | 值 |
|---|---|
| 审计对象 | `docs/00-阶段一-监控安全架构总览.md`（v1.0 / 2026-12-20，68 行，下称 **00**）及其断言的实现物 |
| 审计日期 | 2026-12-21 |
| 审计性质 | **只读**独立复核：未修改 00 与任何被审脚本/配置，本文件为新增 |
| 方法 | 逐条断言→定位实现物→`文件:行号` 取证；文档链接/表格/代码块自检；`bash -n` 不重复执行（前次审计已覆盖） |
| 结论 | **文档可用，但"仓库实现已完成"不成立**：存在 2 处会导致 `docs/07` 验收必失败的未联调断点（D-01、D-02），以及 10 项文档准确性问题 |

## 0. 结论摘要

| 维度 | 结论 |
|---|---|
| 架构描述正确性 | 端口、IP、角色、mTLS、告警链路、网络子网等 **18 项核心事实全部与实现一致**（见 §4） |
| 可执行性 | **NO-GO**：00:24-26 的人工访问链路在仓库默认配置下不通（D-01）；所依赖的操作说明仍停留在"Docker 发布 9091 + nginx 容器"旧架构（D-02） |
| 文档地图 | 12 个相对链接全部可达；但地图漏收 `docs/阶段一-实施入口.md`（仅 banner 提及）与 1276 行主设计文档（D-11） |
| 是否可作验收依据 | 修改 D-01/D-02 后方可作为 `docs/07` 的架构基线；否则 FT-P1-25 无法通过且原因易被误判 |

## 1. 审计范围

已逐条核对的断言来源：00:14-18（阶段目标）、00:22-37（目标架构图）、00:41-46（安全基线）、00:50-62（文档地图）、00:66-68（扩展原则）。

取证实现物：`deploy/openresty/templates/*.tpl`、`deploy/openresty/install-*.sh`、`deploy/server3-monitor/docker-compose.yml`、`deploy/server3-monitor/prometheus/*.yml`、`deploy/server1-openresty/monitoring.conf`、`deploy/server1-2-agent/install-agent.sh`、`deploy/server2-external-probe/probe-monitoring.sh`、`deploy/certs/*.sh`、`deploy/inventory/prod.env.example`。

## 2. 高优先级发现

### D-01（P1）人工访问链路在默认配置下不通：导航页绝对链接 + 未文档化的 `MONITOR_BASE_URL`

00:24-26 声明链路：`浏览器 → SERVER1 OpenResty 8443 TLS → SERVER3 OpenResty 9091（Basic Auth + 源限制）→ 127.0.0.1:3000 Grafana / 9090 Prometheus / 9093 Alertmanager`。

证据（两个独立断点）：

1. **导航页链接不带 `/monitoring/` 前缀**：`deploy/openresty/templates/openresty-s3-ui-9091.conf.tpl:84-86` 输出 `href="/grafana/"`、`/prometheus/`、`/alertmanager/`；而 SERVER1 只配置了 `location /monitoring/`（`deploy/server1-openresty/monitoring.conf:47-48`）与 `location = /`（`deploy/server1-openresty/monitoring.conf:69-73`），没有 `/grafana/` 等 location。经 `https://<SERVER1>:8443/monitoring/` 打开导航页后，点击任一链接会解析为 `https://<SERVER1>:8443/grafana/` → **404**。
2. **`MONITOR_BASE_URL` 未在阶段一文档中出现**：Prometheus/Alertmanager `--web.external-url` 与 Grafana `GF_SERVER_ROOT_URL` 的默认值都是 `http://192.168.1.3:9091`（`deploy/server3-monitor/docker-compose.yml:50`、`:78`、`:111`），`.env` 模板默认为空（`deploy/server3-monitor/.env.example:15`）。按 Grafana 默认行为，登录跳转会指向 `http://192.168.1.3:9091/grafana/login`（需 V-1 实测确认），而 9091 的 allow 列表只有 SERVER1/2/3 与 127.0.0.1（`deploy/openresty/templates/openresty-s3-ui-9091.conf.tpl:24-28`），**办公终端浏览器会被 403**。该前置条件只在 `deploy/README.md:375` 与 `deploy/server1-openresty/README.md:55` 出现，00~07 全文无此变量（已 `grep -rn MONITOR_BASE_URL` 确认）。

影响：`docs/07-阶段一验收测试计划.md:52`（FT-P1-25「弹出 Basic Auth → 进入导航页；Grafana/Prometheus/Alertmanager 均可打开」）在仓库当前配置下**不可能通过**（导航页链接 404 为纯静态结论；Grafana 403 依赖 V-1 实测）；现场易误判为 Basic Auth 或 allow 规则问题。

修复方向：① 00 §3 安全基线补一条"必须设置 `MONITOR_BASE_URL=https://<SERVER1>:8443/monitoring` 并重启监控栈"；② 导航页改为相对链接或由模板变量注入前缀；③ 07 FT-P1-25 增加"浏览器不在 SERVER1 上"的前置说明。

### D-02（P1）9091 架构描述跨文档矛盾：00 已更新，操作说明仍是旧架构

| 文档 | 表述 | 证据 |
|---|---|---|
| 00（正确） | "9091 为宿主机 OpenResty 监听（**不再是 Docker 发布端口**），由 ufw + OpenResty allow/deny + Basic Auth 保护" | 00:42 |
| `deploy/README.md`（过时） | "9091 是 docker 发布端口，**ufw / iptables INPUT 拦不住**"；要求改 `nginx/default.conf` 后 `docker compose restart nginx` | `deploy/README.md:376-377` |
| `deploy/server1-openresty/README.md`（过时） | 同上前提，并给出 `-p 192.168.1.3:9091:80` 与 `docker-ip-acl.sh add monitoring-9091 192.168.1.3 9091 192.168.1.2` | `deploy/server1-openresty/README.md:68-70`、`:96-99` |
| 实现（新架构） | compose 已无 `nginx` 服务、无 9091 端口发布；9091 由宿主 OpenResty 提供 | `deploy/server3-monitor/docker-compose.yml:16-17`、`:217-218`、`:223-229`；`deploy/openresty/install-s3-ui.sh:149-158` |
| 02（新架构） | ufw 直接放行 SERVER1/SERVER2 → 9091 | `docs/02-网络与防火墙设计.md:31-35` |

影响：按 `deploy/README.md:377` 操作会执行 `docker compose restart nginx`——**该服务已不存在，命令失败**；`docker-ip-acl.sh add monitoring-9091 ...` 也失去意义（无 DNAT 发布端口）。运维排障时会被引向错误的过滤点（DOCKER-USER vs 宿主 OpenResty + ufw）。

修复方向：把 `deploy/README.md` §11.3、`deploy/server1-openresty/README.md` §3.1-§3.2 改写为"9091 已迁至宿主 OpenResty，用 ufw + OpenResty allow/deny，nginx 容器与 docker-ip-acl 方案作废"，并回链 00/02。

> 未展开：`deploy/README.md` §11 其余步骤（TEST-PLAN ST-03 等）未逐行核对，仅确认上述 3 处与本审计直接相关的表述。

### D-03（P2）`deploy/inventory/<env>/` 目录与实际单文件 `prod.env` 不一致

- 00:18 "所有环境差异……放入 `deploy/inventory/<env>/`"；00:67 "`deploy/inventory/<env>/` 是唯一环境事实来源"。
- 实际：`deploy/inventory/` 只有 `prod.env.example` 一个文件（无 `<env>/` 子目录）；落地约定是"复制为 `deploy/inventory/prod.env`"（`docs/01-资产端口与变量清单.md:46`、`:65`），操作入口同样如此（`docs/阶段一-实施入口.md:45`）。
- `docs/modules/README.md:13` 又写成 `deploy/inventory/<env>/<topic>.tsv`，三处口径不一。

影响：读文档找"环境目录"会落空；后续阶段二/三的 TSV 清单究竟放 `inventory/` 还是 `inventory/<env>/` 无定论。

修复方向：统一为 `deploy/inventory/<env>.env`（单文件）并在 modules 规范中改为 `deploy/inventory/<env>.<topic>.tsv`，或真正建 `deploy/inventory/prod/` 目录。

## 3. 中低优先级发现

| ID | 级别 | 发现 | 证据 | 建议 |
|---|---|---|---|---|
| D-04 | P2 | 00:58 称 07 含"记录表"，实际 07 只有"命令/预期"列，无执行人/日期/输出留档表 | 00:58；`docs/07-阶段一验收测试计划.md:7`（原则要求记录）、`:66`（要求留档），全文无表格模板 | 07 增加逐项记录表（编号/命令/输出摘要/日期/执行人/结论） |
| D-05 | P2 | 00:44 把 SERVER2 装 OpenResty 写成既成事实；01 明确为 PENDING；04:81 的"按现场文档安装"指向不存在的文档 | 00:44；`docs/01-资产端口与变量清单.md:37`；`docs/04-OpenResty统一监控入口设计.md:14`、`:81` | 00:44 改为"SERVER2 现场确认后安装"；补一页 OpenResty 固定版本安装步骤，或删除悬空引用 |
| D-06 | P3 | 00:42 的 9091 允许来源不完整：遗漏本机与 SERVER3 自身；也未提 `/healthz` | 00:42；`deploy/openresty/templates/openresty-s3-ui-9091.conf.tpl:24-28`（含 SERVER3_IP、127.0.0.1）；`deploy/openresty/templates/openresty-gateway-9443.conf.tpl:47-53`；`docs/01-资产端口与变量清单.md:27`、`docs/04-OpenResty统一监控入口设计.md:31` | 00:42 补"本机（127.0.0.1/SERVER3）" |
| D-07 | P3 | 00:46 "先 `openresty -t`、备份、再 reload"顺序与实际不符 | 00:46；`deploy/openresty/install-host-gateway.sh:115`（备份）→`:117`（安装）→`:119`（-t）→`:143`（reload）；`deploy/openresty/install-s3-ui.sh:126`→`:130`→`:149-158`→`:163` | 改为"备份→渲染→`openresty -t` 通过→reload，失败自动回滚" |
| D-08 | P3 | 00:15 的"网络、磁盘 IO"在交付物中无看板/告警落地 | 00:15；`deploy/server3-monitor/grafana/dashboards/*.json` 无 `node_network_*`/`node_disk_*`（`grep` 0 命中）；`deploy/server3-monitor/prometheus/alerts.yml:287` 仅 Swap 的 recording rule | 明确"采集存在但未建面板/规则"，或补面板与 IO 规则 |
| D-09 | P3 | 00:43 "不开放 JVM、Exporter 直连"未标注旧 job 例外 | 00:43；`deploy/server3-monitor/prometheus/prometheus.yml:97-120`（blackbox-app-tcp 仍直连 `192.168.1.2:8080` 等）；`docs/05-Prometheus采集与告警规范.md:17`；`archive/AUDIT-monitoring-phase1_2026-12-20.md:45`（E-5） | 00:43 加"（旧 job 除外，见 05 §1）" |
| D-10 | P3 | 00:7 "三台 Ubuntu 24.04"无仓库证据 | 00:7；全文无 OS/OpenResty 版本记录（04:81 仅要求固定版本，无清单） | 记录现场 `lsb_release -a`/`openresty -V` 到 01 资产清单 |
| D-11 | P3 | 文档地图漏收实施入口与主设计文档；未标注工作笔记性质 | 00:10（仅 banner 提 `阶段一-实施入口.md`）、00:52-62；`docs/生产监控安全架构设计 V1.0.md`（1276 行）未入图；`docs/1.txt`、`docs/now.md` 被 01:39-42 当 FACT 来源 | 地图增"实施入口""主设计（仅参考）""工作笔记（非规范）"三类 |
| D-12 | P3 | 00:7 状态行未体现 NO-GO 与本地验证结论 | 00:7 vs `README.md:11`（明确 NO-GO）、`archive/AUDIT-monitoring-phase1_2026-12-20.md:9` | 状态行改为"本地静态验证通过；生产 NO-GO，待 07 现场验收" |

## 4. 已核对正确项（证据）

| 断言 | 实现证据 | 结论 |
|---|---|---|
| 三台 IP/角色 192.168.1.2/1/3 | `deploy/inventory/prod.env.example:7-9` | 一致 |
| 9443 mTLS 入口（S1/S2 绑本机 IP，S3 绑 Docker 网关） | `deploy/openresty/templates/openresty-gateway-9443.conf.tpl:8`、`:12-16`、`deploy/openresty/install-host-gateway.sh:55-60`、`deploy/server3-monitor/prometheus/prometheus.yml:72-93` | 一致 |
| allow 源：S1/S2 仅 SERVER3；S3 仅 Docker 子网 | `deploy/openresty/install-host-gateway.sh:66-71`、`deploy/openresty/templates/openresty-gateway-9443.conf.tpl:22-24` | 一致 |
| 固定路径 + 只 GET + CN 校验 | `deploy/openresty/templates/openresty-gateway-9443.conf.tpl:36-44` | 一致（`limit_except GET` 实际放行 GET/HEAD，04:24 已写 GET/HEAD） |
| 9091 Basic Auth + allow/deny + `/_probe/*` 仅 SERVER2 且 `auth_basic off` | `deploy/openresty/templates/openresty-s3-ui-9091.conf.tpl:19-28`、`:51-77` | 一致 |
| 9091 不再是 Docker 发布端口 | `deploy/server3-monitor/docker-compose.yml:16-17`、`:217-218`；无 9091 `ports:` | 一致（D-02 是操作文档未同步） |
| 监控容器清单 prometheus/alertmanager/grafana/blackbox/cadvisor | `deploy/server3-monitor/docker-compose.yml:39`、`:68`、`:93`、`:153`、`:173` | 一致（另有 webhook-dingtalk:132，00:29 未列，非缺陷） |
| 3000/9090/9093 只绑 127.0.0.1 | `deploy/server3-monitor/docker-compose.yml:59`、`:84`、`:122` | 一致 |
| 固定子网 172.31.240.0/24、网关 .1 | `deploy/server3-monitor/docker-compose.yml:228-229`；`deploy/inventory/prod.env.example:19-20` | 一致 |
| 告警链路 Prometheus → Alertmanager → webhook-dingtalk → 钉钉 | `deploy/server3-monitor/alertmanager/alertmanager.yml:73-81`；`deploy/server3-monitor/docker-compose.yml:132-134` | 一致 |
| 告警规则 NodeDown / MonitorComponentDown / InternalCertExpiringSoon / SuspiciousSilence | `deploy/server3-monitor/prometheus/alerts.yml:20`、`:240`、`:251`、`:101` | 一致 |
| 90 天证书 + 30 天到期告警 | `deploy/certs/issue-server.sh:18`、`deploy/certs/issue-client.sh:18`、`deploy/server3-monitor/prometheus/alerts.yml:251-252` | 一致（CA 为 3650 天，见 `deploy/certs/init-ca.sh:14`；03:23 "所有证书 90 天"表述不严谨，属 03 的问题） |
| node_exporter 只绑 127.0.0.1:9100 | `deploy/server1-2-agent/install-agent.sh:21` | 一致 |
| SERVER2 独立探活仅 200 算健康、连续 3 次失败直连钉钉 | `deploy/server2-external-probe/probe-monitoring.sh:96`、`:26`、`:112-118` | 一致 |
| 备份 → `openresty -t` → reload，失败回滚 | `deploy/openresty/install-host-gateway.sh:115-143`；`deploy/openresty/install-s3-ui.sh:126-163` | 一致 |
| 仓库无私钥 | `find . -name '*.key'` 0 命中 | 一致 |
| 12 个相对链接 | 全部 `os.path.exists` 为真 | 一致 |
| 00 自身 Markdown 结构 | 代码块 2 个且闭合；表格列数一致 | 通过 |

## 5. 现场实测清单（本机无法验证）

| 编号 | 项 | 命令 | 期望 |
|---|---|---|---|
| V-1 | Grafana 经 SERVER1 的跳转基址（D-01） | 浏览器打开 `https://<SERVER1>:8443/monitoring/grafana/`，看 `Location` | 含 `:8443/monitoring/`，不含 `192.168.1.3:9091` |
| V-2 | 9091 导航页链接（D-01） | 打开 `https://<SERVER1>:8443/monitoring/`，点三个链接 | 均 200，无 404 |
| V-3 | 宿主 OpenResty 9091 下 ufw 是否真的生效（D-02） | 从非授权终端 `curl -m 3 http://192.168.1.3:9091/grafana/` | 403/超时 |
| V-4 | `$ssl_client_s_dn` 分隔符与 CN 正则 | `error_log` 观察 + 用错误 CN 证书访问 | 正确 CN 200，错误 CN 403（若 DN 形如 `CN=x, O=y` 需修正 `deploy/openresty/templates/openresty-gateway-9443.conf.tpl:38` 正则） |
| V-5 | SERVER3 网关 9443 只绑 172.31.240.1 | `ss -lntp \| grep 9443` | 无 `0.0.0.0:9443`、无 `192.168.1.3:9443` |
| V-6 | 三台 `job=node` UP | Prometheus `/api/v1/targets` | 3/3 UP |

## 6. 整改 Gate

| 优先级 | 事项 | 完成判据 |
|---|---|---|
| P1 | 修 D-01（补 `MONITOR_BASE_URL` 必做项 + 导航页链接） | V-1、V-2 通过；07 FT-P1-25 可执行 |
| P1 | 修 D-02（同步 `deploy/README.md`、`server1-openresty/README.md` 到宿主 OpenResty 架构） | 文档不再出现 `docker compose restart nginx` 与 `9091:80` 发布描述 |
| P2 | 修 D-03/D-04/D-05 | inventory 路径单一；07 有记录表；00:44 与 01:37 口径一致 |
| P3 | D-06~D-12 | 按表逐条修订 |

> **整改状态（2026-12-21 清理轮）**：本文 D-01~D-12 已在清理/整改中关闭，证据见 [AUDIT-phase1-cleanup_2026-12-21.md](AUDIT-phase1-cleanup_2026-12-21.md) §2；本文保留首次审计结论作为历史过程记录（其中引用的旧文档/旧路径已按清理要求删除或重写）。

## 7. 只读声明

- 未修改 00 及任何被审文档/脚本/配置；本轮仅新增本审计文件。
- 所有"需现场确认"项已在 §5 单列，未把本地静态推断当作实测结论。

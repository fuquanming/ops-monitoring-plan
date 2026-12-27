# 独立复核与审计 · 阶段一清理（只留阶段一文档/脚本）+ 自旋修复

| 项 | 值 |
|---|---|
| 日期 | 2026-12-21 |
| 范围 | `output/ops-monitoring-plan` 全目录清理；`docs/`、`deploy/`、`archive/`、`README.md`；并闭合既有审计 D-01~D-12 与入口审计遗留项 |
| 方法 | 清理 → 自查（文件清单/引用/链接/语法/YAML/模板 dry-run/审计条款逐项）→ 独立复核发现问题 → 自修复 → 再验证；循环直到无未关闭项 |
| 最终结论 | **文档/脚本层面 PASS（清理与整改完成、静态/隔离验证通过）；生产仍 NO-GO（待按 `docs/07` 现场验收）** |

## 1. 清理范围（删除/合并）

### 1.1 已删除的非阶段一内容

| 类别 | 删除项 |
|---|---|
| 顶层旧规划/审计/安全/测试/运行文档 | `PLAN.md`、`AUDIT.md`、`AUDIT-INDEPENDENT.md`、`SECURITY.md`、`TEST-PLAN.md`、`RUNBOOK.md`、`DINGTALK-SETUP.md`、`GITEE-UPLOAD.md` |
| docker-ip-acl 旧交付物 | `docker-ip-acl.sh`、`docker-ip-acl-apply.sh`、`docker-ip-acl-白话说明.md`、`DESIGN-docker-ip-acl.md`、`AUDIT-docker-ip-acl.md` 及 archive 内 4 份旧审计 |
| docs 旧文档/草稿 | `docs/1.txt`、`docs/now.md`、`docs/temp.md`、`docs/生产监控安全架构设计 V1.0.md`、`docs/监控系统-初稿1.md`、`docs/监控系统-初稿1-补充.md` |
| archive 旧文档 | `archive/BACKLOG.md`、`DEPLOY-AUDIT.md`、`READINESS.md` 及 docker-ip-acl 历史审计 |
| deploy 旧/非阶段一脚本与配置 | `deploy/UPGRADE.md`、`deploy/uninstall/`、`deploy/server3-monitor/{xxl-job-metrics.sh,pin-digests.sh,restore.sh}`、`deploy/server3-monitor/nginx/default.conf`、`deploy/server3-monitor/grafana/dashboards/apps.json` |

### 1.2 合并/重写为阶段一入口与索引

| 文件 | 处理 |
|---|---|
| `README.md` | 重写为阶段一专用索引（入口、目录、安全基线、NO-GO 状态），不再保留旧规划大文档 |
| `deploy/README.md` | 重写为阶段一文件分工/执行顺序/注意事项；删除旧 nginx 9091/DOCKER-USER 方案描述（修复 D-02） |
| `deploy/server1-openresty/README.md` | 重写为“现有 8443 保留 + 9443 由 openresty 脚本维护”，删除旧 9091 Docker/ACL 描述（修复 D-02） |
| `archive/README.md` | 重写为阶段一审计索引 |
| `deploy/server3-monitor/.env.example` | 默认写入阶段一 `MONITOR_BASE_URL=https://192.168.1.2:8443/monitoring`，移除旧文档引用（修复 D-01） |

### 1.3 保留的运行时配置（阶段一监控栈必需，非“旧文档/旧脚本”）

`deploy/server3-monitor/` 下：`docker-compose.yml`、`prometheus/{prometheus.yml,alerts.yml}`、`alertmanager/alertmanager.yml`、`blackbox/blackbox.yml`、`dingtalk/config.yml.tpl`、`grafana/provisioning/*`、`grafana/dashboards/{hosts.json,overview.json}`、`.env.example`、`install.sh`、`verify.sh`、`backup.sh`。  
说明：`overview.json` 仍含旧应用/RDS 面板（阶段一旧 job 保留期间可用），后续阶段二/三再清理；不属于旧文档/旧脚本。

## 2. 已闭合的既有审计项

### 2.1 `AUDIT-doc00-phase1-overview_2026-12-21.md`（D-01~D-12）

| 编号 | 整改结果 | 证据 |
|---|---|---|
| D-01 | 导航页改相对链接；`.env.example` 默认 `MONITOR_BASE_URL`；入口文档 §3 增加设置步骤；00/07 写明必须设置与验证 | `deploy/openresty/templates/openresty-s3-ui-9091.conf.tpl:84-86`（`href="grafana/"` 等）；`deploy/server3-monitor/.env.example:16`；`docs/阶段一-实施入口.md:157-165,243`；`docs/00:47`；`docs/07:52` |
| D-02 | 重写 `deploy/README.md` 与 `deploy/server1-openresty/README.md`，删除旧 9091 Docker/nginx/DOCKER-USER 方案；保留文档不再出现 `docker compose restart nginx`/`9091:80`/旧 ACL 描述 | 旧描述 grep 仅剩 `docs/01` 中“DOCKER-USER 链存在”事实（已改为不引用旧工具名）；两份 README 已重写 |
| D-03 | inventory 口径统一为 `deploy/inventory/<env>.env` 与 `<env>.<topic>.tsv` | `docs/00`、`docs/01`、`docs/modules/README.md` 已统一；`deploy/inventory/prod.env.example` |
| D-04 | `docs/07` 增加 FT-P1-01~30 执行记录表（编号/日期/执行人/命令/输出摘要/结论） | `docs/07` §7 |
| D-05 | `docs/00` 改为 SERVER2 现场确认/未装则安装；`docs/04` 明确 OPENRESTY 固定版本安装前提，删除悬空“现场文档”引用 | `docs/00` 安全基线；`docs/04` §3 要求 |
| D-06 | `docs/00` 9091 允许来源补本机（127.0.0.1/SERVER3） | `docs/00` 安全基线 |
| D-07 | `docs/00` 变更顺序改为“备份→渲染→`openresty -t`+include 校验→reload，失败回滚” | `docs/00` 安全基线；脚本行为一致 |
| D-08 | `docs/00` 目标注明网络/IO 指标可采集、面板/告警后续补充 | `docs/00` §1 |
| D-09 | `docs/00` 直连限制补充“旧应用/中间件 job 例外，见 05 §1” | `docs/00` §3 |
| D-10 | `docs/00` 去掉未核实的 Ubuntu 24.04；`docs/01` 增加 OS/OpenResty 版本 PENDING | `docs/00` 状态表；`docs/01` 事实表 |
| D-11 | `docs/00` 文档地图补入实施入口与审计；删除旧主设计/笔记后地图无悬空项 | `docs/00` §4 |
| D-12 | `docs/00` 状态改为“实现完成、本地验证通过；生产 NO-GO 待 07 验收” | `docs/00` 状态行 |

### 2.2 `AUDIT-phase1-entry_2026-12-20.md` 相关

- 入口文档已在上一轮修订 v1.1（SERVER3 node_exporter、顺序、证书 scp、真实备份/cron、Prometheus 查询、check-security 定位等）；
- 本轮又补充了 `MONITOR_BASE_URL` 设置步骤与人工入口验证（D-01）；脚本 `install-s3-ui.sh`/`install-host-gateway.sh` 已保留上轮修复（先校验后停 nginx、include 校验、失败回滚）。

## 3. 本轮独立复核发现的额外问题与自修复（自旋）

| 编号 | 发现 | 修复 |
|---|---|---|
| C-01 | `deploy/README.md` 一处笔误“6091→9091” | 已改为 9091 |
| C-02 | `deploy/server3-monitor/docker-compose.yml` / `prometheus.yml` / `alerts.yml` / `install.sh` / `backup.sh` / `verify.sh` 仍有旧 RUNBOOK/SECURITY/TEST-PLAN/nginx/default.conf/xxl-job-metrics.sh 引用 | 已逐处改为阶段一文档或现状说明；无旧脚本引用 |
| C-03 | 删除后留下空目录 `deploy/uninstall`、`deploy/server3-monitor/nginx` | 已删除空目录 |
| C-04 | `archive/README.md` 链接的清理审计文件尚未创建（链接检查报 1 处 BROKEN） | 创建本文档后重新链接检查通过 |
| C-05 | `docs/06` 回滚仍写“恢复原 `nginx/default.conf`”（仓库内已删除该文件） | 改为从备份目录 `/var/backups/monitoring-phase1/s3-nginx-*` 恢复旧完整 nginx 目录/compose |
| C-06 | `docs/01` 仍引用已删除的 `1.txt`/`now.md` | 改为“现场记录”，并注明工作草稿已清理 |
| C-07 | `.env.example` 仍引用已删除 `DINGTALK-SETUP.md`、`server1-openresty/README.md` 旧说明 | 已内联钉钉取法、更新注释 |
| C-08 | `docs/01` 仍含旧 ACL 工具名 `DOCKER-IP-ACL-A` | 改为“DOCKER-USER 链存在（原有容器端口 ACL 规则）” |
| C-09 | 旧看板 `grafana/dashboards/apps.json` 属应用/外部依赖（阶段二/旧），不属于阶段一 | 已删除；保留 `hosts.json` 与 `overview.json`（overview 含旧面板，阶段一旧 job 保留期间可用） |

## 4. 自验结果（清理/修复后）

| 检查 | 结果 |
|---|---|
| 遗留 `deploy/**/*.sh` 共 14 个 `bash -n` | **PASS（0 失败）** |
| YAML 解析：compose / prometheus / alerts / alertmanager / blackbox / grafana provisioning（7 文件） | **PASS** |
| 模板 dry-run（server1/2/3 gateway + S3 UI） | **PASS**：S1/S2 listen 本机 IP:9443 allow SERVER3；S3 172.31.240.1:9443 allow 172.31.240.0/24；UI 9091 allow .2/.1/.3/127，`_probe` 仅 .2，导航页相对链接 `href="grafana/"` 等 |
| `prod.env.example` 需命令获取项 | 已附命令：SERVER IP（ip 命令）、Docker 网络 subnet/gateway（docker network inspect）、端口占用确认（ss）、TLS 目录/证书/客户端 CN（ls/openssl）、MONITOR_DIR/htpasswd/worker 组、OPENRESTY_CONF_DIR（openresty -V + grep include）、CERT_EXPIRY_TEXTFILE（grep node_exporter.service） |
| 文档相对链接检查（README/docs/deploy README/archive/audits） | **PASS（无断链）** |
| 旧文档/旧脚本引用扫描（运行文件，排除历史审计） | 无旧文件引用；仅剩正常备份文件名 `/root/ufw-before-phase1.txt` 等 |
| 空目录 | 无 |

## 5. 残留风险/未闭环（需现场或后续阶段）

1. **生产现场验收未执行**：三台目标机尚未按 `docs/07` 执行 FT-P1-01~30 并留档，阶段一生产仍 **NO-GO**。
2. **OpenResty/systemd 真实环境未验证**：本轮只在本地做语法/YAML/dry-run/模板校验；`install-s3-ui.sh` 的 `openresty -T` include 检查、失败回滚、真实 nginx 停启需现场验证。
3. **`check-security.sh` 能力边界**：仅基础自动检查；错 CN、TLS 1.0/1.1、ufw 来源、监听地址仍需按 `docs/07` 手工验证。
4. **旧 job/旧面板保留**：prometheus.yml/alerts.yml 中旧应用/中间件/RDS/外部/xxl-job 规则与 `overview.json` 旧面板按阶段一约定暂留，阶段二/三迁移清理。
5. **历史审计文档**：`archive/AUDIT-doc00...` 等保留首次审计结论作为过程记录；其指出的 D-01~D-12 已在本轮关闭（见 §2）。

## 6. 结论

- 清理与自旋修复完成：目录只保留阶段一文档、脚本及必要运行时配置；
- 自验全部通过，文档链接无断链，`prod.env.example` 已补全需命令获取项的取值命令；
- 阶段一生产状态不变：**实现完成、待现场按 `docs/07` 验收（NO-GO）**。

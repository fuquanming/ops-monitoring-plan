# 独立审计记录 · 监控安全阶段一（监控自身 + 三台主机）

| 项 | 值 |
|---|---|
| 审计日期 | 2026-12-20 |
| 审计对象 | 阶段一文档（`docs/00~07`、`docs/modules/*`）与 `deploy/` 相关脚本/配置 |
| 审计性质 | 只读独立复核 + 独立审计（基于仓库事实与本地可执行验证） |
| 范围 | 监控系统自身 + 三台服务器主机监控 + SERVER3 宿主机 OpenResty 替代原 nginx；不含 JVM（阶段二）、中间件（阶段三）、ES/Kibana/Jenkins/filebeat（后续） |
| 结论 | **仓库实现通过（静态 + 本地验证）；生产 NO-GO：待按 `docs/07-阶段一验收测试计划.md` 在三台目标机验收留档** |

## 1. 交付物清单（已核对存在）

| 类别 | 文件 |
|---|---|
| 文档 | `docs/00-阶段一-监控安全架构总览.md`、`01-资产端口与变量清单.md`、`02-网络与防火墙设计.md`、`03-TLS-mTLS证书与身份授权.md`、`04-OpenResty统一监控入口设计.md`、`05-Prometheus采集与告警规范.md`、`06-安全检测变更备份恢复.md`、`07-阶段一验收测试计划.md`、`docs/modules/{host-monitoring,monitoring-self,README}.md` |
| 清单/公共库 | `deploy/inventory/prod.env.example`、`deploy/common/lib.sh` |
| 证书 | `deploy/certs/{init-ca,issue-server,issue-client,cert-expiry-textfile}.sh` |
| OpenResty | `deploy/openresty/templates/{openresty-gateway-9443,openresty-s3-ui-9091}.conf.tpl`、`install-host-gateway.sh`、`install-s3-ui.sh`、`check-security.sh`、`backup-config.sh` |
| 监控栈配置 | `deploy/server3-monitor/docker-compose.yml`、`prometheus/prometheus.yml`、`prometheus/alerts.yml`、`install.sh`、`verify.sh`、`backup.sh`、`nginx/default.conf`（标记废弃） |
| 探活/agent | `deploy/server1-2-agent/install-agent.sh`、`deploy/server2-external-probe/probe-monitoring.sh` |
| 索引 | `README.md`（v37）、`deploy/README.md` 顶部阶段一说明 |

## 2. 本地验证证据（已执行）

| 验证 | 结果 |
|---|---|
| 全部 `deploy/**/*.sh` 共 18 个脚本 `bash -n` | **PASS（0 失败）** |
| `prometheus.yml` / `alerts.yml` / `docker-compose.yml` YAML 解析 | **PASS**（PyYAML 解析无错误） |
| 证书脚本（WSL 临时目录实测）：`init-ca.sh` → `issue-server.sh`（SAN IP/EKU serverAuth）→ `issue-client.sh`（EKU clientAuth）→ `openssl verify` | **PASS** |
| `cert-expiry-textfile.sh` 实测生成 `monitoring_tls_cert_expiry_timestamp_seconds{host=...,cert=...}` | **PASS** |
| 模板 dry-run：SERVER1 `192.168.1.2:9443` allow `192.168.1.3`；SERVER2 `192.168.1.1:9443` allow `192.168.1.3`；SERVER3 `172.31.240.1:9443` allow `172.31.240.0/24`；均 `ssl_verify_client on`、仅 `/metrics/node` 与 `/healthz`、仅 GET | **PASS** |
| SERVER3 UI 模板 dry-run：`192.168.1.3:9091` Basic Auth、allow `.2/.1/.3/127` deny all；`/_probe/*` 仅允许 `192.168.1.1` 且 `auth_basic off`、仅 GET、固定本机健康上游 | **PASS** |
| `probe-monitoring.sh` 本地 HTTP stub 实测：三路径 200 → `OK: 3/3`；三路径 403 → `FAIL(1/3)` 且退出非 0 | **PASS** |
| 文档相对链接检查（README/deploy README/docs 共 19 文件） | **PASS（无断链）** |
| 文档残留错误关键字（`HostDown`/`告罋`/`监听说`/`0901`） | **无** |

## 3. 独立复核发现与残余风险

| 编号 | 级别 | 发现/风险 | 说明与建议 |
|---|---|---|---|
| E-1 | 阻断验收 | **尚未在真实目标机执行**：OpenResty 配置 `openresty -t`/reload、systemd、真实 ufw、Docker 网络重建、Prometheus 真实 mTLS 校验、SERVER3 管理入口由 nginx 切换为 OpenResty、真实钉钉告警均未验证 | 严格按 `docs/07` FT-P1-01~30 现场验收并留档；未通过前生产 NO-GO |
| E-2 | P1 | **固定 Docker 网络子网变更需重建**：compose 改为 `172.31.240.0/24`（网关 `172.31.240.1`）；若现场已有 `monitoring` 网络/其他容器，需维护窗口重建或调整 inventory 使用实际网关 | 已在 `docs/02` 给出重建命令与风险；不确定时不要强改子网，改为记录实际网关并同步 Prometheus target 与 SERVER3 服务端证书 SAN |
| E-3 | P1 | **SERVER1 复用现有 OpenResty 同进程风险**（用户已接受）：新增 9443 与业务/8443 共用 master/worker；配置错误/高并发可能影响业务 | 只新增独立 `monitoring-9443.conf`；变更前备份、`openresty -t` 必过；禁止改业务配置；`docs/02/06` 已列回滚；现场先测业务与 8443 正常 |
| E-4 | P1 | **`install-s3-ui.sh` worker 组探测是启发式**：htpasswd 需 OpenResty worker 可读；脚本优先解析 nginx.conf 的 `user`，否则选 `www-data`/`nobody`；不匹配会导致 Basic Auth 500 | 现场执行后必须验证 `curl -I http://192.168.1.3:9091/grafana/` 返回 401（非 500）；不匹配用 `--ui-group` 指定；`verify.sh` 已检查 640 权限 |
| E-5 | P1 | **阶段一未迁移旧 job**：`prometheus.yml` 中应用 TCP/health、xxl-job、RDS、external、cert 等 job 仍直连/保留；阶段一仅改 `node` job 与监控自身 | 属于阶段一范围外（阶段二/三处理）；文档已声明，不得把阶段一当作完整安全迁移验收；旧 job 不中断 |
| E-6 | P1 | **`check-security.sh` 未对真实 OpenResty 运行**：本环境无 openresty，仅完成 `bash -n`；且脚本只自动测“错误 CA 证书”，未自动测“同 CA 错误 CN” | 现场按 `docs/07` 执行脚本，并手工用错误 CN 证书验证被拒；`openresty -t` 是否通过由目标机验证 |
| E-7 | P2 | **备份覆盖有限**：`backup.sh` 已加入 `/opt/monitoring/tls`；新增 `backup-config.sh` 备份本机 OpenResty 配置/服务端证书/htpasswd（排除 CA 根私钥），但未做加密（tar 600 + 警告）；未做自动异地备份 | 现场按 `docs/06` 加密归档/离线保存；CA 根私钥离线；定期做恢复演练 |
| E-8 | P2 | **旧 ufw 9100 放行规则不会自动删除**：`install-agent.sh` 改为不新增 9100 放行，但旧规则需 `--cleanup-old-ufw`；node_exporter 已只绑 127.0.0.1，外部实际不可达 | 现场执行 `--cleanup-old-ufw` 清理并核对 `ufw status verbose`；卸载脚本对缺失/空状态文件已安全跳过 |
| E-9 | P2 | **OpenResty 版本/安装依赖未自动固定**：SERVER2/3 脚本要求已安装 openresty，不自动下载；未记录现场版本/CVE | 现场按文档固定版本安装并记录 `openresty -V`；纳入后续补丁管理 |
| E-10 | P2 | **SERVER3 9091 仍为内网 HTTP**（由 SERVER1 OpenResty 8443 TLS 终结） | 阶段一保持现有行为；documents 已声明；若要求全链路 TLS 再为 9091 配内部证书并由 SERVER1 改 `https://` 代理（后续增强） |
| E-11 | P2 | **阶段一验收脚本没有自动覆盖真实 OpenResty/ufw 场景**；`verify.sh` 为监控栈自检，不能替代 `docs/07` | 必须现场按 `docs/07` 逐项执行并记录输出 |

## 4. 审计结论

- **交付物与本地验证：通过**（脚本语法、YAML、证书脚本实测、模板渲染、探活逻辑、文档链接一致；无发现阻断性代码缺陷）。
- **生产可用性：NO-GO**，原因仅剩真实目标机验收未执行（E-1），以及现场需确认的网络/worker 组/旧规则清理等事项（E-2~E-4、E-8~E-9）。
- 阶段一现场验收通过并留档后，才进入**阶段二 JVM 业务 Java 指标**，再进入**阶段三中间件**；每个主题按 `docs/modules/README.md` 独立模块扩展。

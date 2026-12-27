# 模块：monitoring-self（阶段一 · 监控系统自身）

| 项 | 值 |
|---|---|
| 版本 | v1.0（2026-12-20） |
| 状态 | 阶段一已实现（待现场验收） |
| 依赖核心 | `docs/02/03/04/05/06` |

## 1. 范围

- 监控栈容器自身：Prometheus、Alertmanager、Grafana、Blackbox、cAdvisor；
- 监控前端入口：SERVER3 宿主机 OpenResty 9091（替代原 nginx 容器）+ SERVER1 OpenResty 8443；
- 采集路径：`prometheus`、`alertmanager`、`grafana`、`cadvisor` 走 Docker 内部网络（阶段一不变）；
- 告警链路与独立发现：Prometheus → Alertmanager → webhook-dingtalk → 钉钉；SERVER2 `probe-monitoring.sh` 探 `/_probe/*` 真实 200；
- 证书到期：`monitoring_tls_cert_expiry_timestamp_seconds` + `InternalCertExpiringSoon`；
- 安全基线：admin API/lifecycle 关闭；管理端口只绑 127.0.0.1；入口 Basic Auth + 源限制；容器资源限制/日志轮转保留。

## 2. 实现物

| 文件 | 说明 |
|---|---|
| `deploy/server3-monitor/docker-compose.yml` | 移除 nginx 服务；固定 `monitoring` 网络子网/网关；Prometheus 挂载 `/opt/monitoring/tls` 只读 |
| `deploy/openresty/install-s3-ui.sh` + `openresty-s3-ui-9091.conf.tpl` | 宿主 OpenResty 9091 替代 nginx（Grafana/Prometheus/Alertmanager + `/_probe/*`） |
| `deploy/server3-monitor/prometheus/prometheus.yml` | 新增 `grafana`/`cadvisor` 自监控 job；其余自监控保留 |
| `deploy/server3-monitor/prometheus/alerts.yml` | 新增 `MonitorComponentDown`、`InternalCertExpiringSoon`（保留现有告警） |
| `deploy/server2-external-probe/probe-monitoring.sh` | 改走 `http://SERVER3:9091/_probe/*`，仅 HTTP 200 算健康；不再把 401/403 当健康 |
| `deploy/server3-monitor/verify.sh` | 检查 OpenResty 服务/入口/htpasswd 权限；兼容 nginx 已移除 |
| `deploy/certs/cert-expiry-textfile.sh` | 证书到期指标 |

## 3. 阶段一验收

见 `docs/07-阶段一验收测试计划.md` FT-P1-21~30：
- 容器全部 running、无 nginx 容器；
- `prometheus/alertmanager/grafana/cadvisor/node` manager UP；
- 入口 `9091` 经 SERVER1 8443 正常、Basic Auth 生效；
- 外部探活正常/故障/恢复/钉钉验证；
- 告警链路实际送达；admin API 关闭；回滚演练通过。

## 4. 扩展说明

- 后续新增监控组件/告警规则：在对应模块文档与告警片段增加，不修改本模块安全基线；
- 若阶段二/三要让 Prometheus 采集外部服务，统一走各机 OpenResty 固定路径，不改变本模块内部 Docker 采集方式；
- ES/Kibana/Jenkins 监控属于后续主题，不在阶段一范围。

# 05 · Prometheus 采集与告警规范（阶段一）

| 项 | 值 |
|---|---|
| 版本 | v1.0（2026-12-20） |
| 状态 | 阶段一配置已写入 `deploy/server3-monitor/prometheus/`，待现场验收 |

## 1. 阶段一采集清单

| job | 目标/路径 | 方式 | 说明 |
|---|---|---|---|
| `prometheus` | `localhost:9090/metrics` | Docker 内部 | 自监控（不变） |
| `alertmanager` | `alertmanager:9093/metrics` | Docker 内部 | 自监控 + 静默告警（不变） |
| `grafana` | `grafana:3000/metrics` | Docker 内部 | 阶段一自监控新增 |
| `cadvisor` | `cadvisor:8080/metrics` | Docker 内部 | 阶段一自监控启用（原注释） |
| `node` | `https://192.168.1.2:9443/metrics/node`、`https://192.168.1.1:9443/metrics/node`、`https://<DOCKER_GW_IP>:9443/metrics/node` | HTTPS + mTLS | 三台主机指标；labels 保持 `host/role` |
| 现有 `blackbox-*` / 应用 / xxljob / RDS / external / cert job | 保持不变 | 现有机制 | **阶段一不中断、不迁移**；阶段二/三替换其目标并去掉直连 |

> 阶段一不新增 JVM、Nacos、RabbitMQ、Redis、ES、Kibana、Jenkins 指标 job；这些在后续模块中按清单加入。

## 2. 主机指标覆盖（node_exporter）

node_exporter 只监听 `127.0.0.1:9100`，由本机 OpenResty 代理 `/metrics/node`。指标至少覆盖：
CPU、Load、内存、Swap、磁盘空间/inode/IO、文件句柄、网络、运行时间、时钟偏移；textfile collector 目录保留（后续主题可写）。

阶段一告警（沿用 `alerts.yml` 现有主机规则 + 新增自监控/证书规则）：

| 告警 | 表达式/依据 | 说明 |
|---|---|---|
| `NodeDown`（现有） | `up{job="node"} == 0` | 主机指标不可达（可能是 OpenResty/mTLS/node_exporter 故障） |
| 根分区空间/inode/内存/句柄/时钟（现有） | 现有规则 | 继续生效 |
| `MonitorComponentDown`（新增） | `up{job=~"prometheus\|alertmanager\|grafana\|cadvisor"} == 0` | 监控组件自身不可用 |
| `InternalCertExpiringSoon`（新增） | `monitoring_tls_cert_expiry_timestamp_seconds - time() < 30*24*3600` | 90 天证书提前 30 天提醒 |
| `SuspiciousSilence`（现有） | 现有规则 | 静默异常 |
| 告警链路 | 外部探活 `probe-monitoring.sh` 真实 200 判定 | SERVER2 独立发现 |

## 3. 配置要点

`prometheus.yml` 的 `node` job（完整片段见文件）：

```yaml
  - job_name: node
    scheme: https
    metrics_path: /metrics/node
    tls_config:
      ca_file: /etc/prometheus-tls/ca.crt
      cert_file: /etc/prometheus-tls/prometheus.crt
      key_file: /etc/prometheus-tls/prometheus.key
    static_configs:
      - targets: ['192.168.1.2:9443']
        labels: {host: server1, role: business}
      - targets: ['192.168.1.1:9443']
        labels: {host: server2, role: middleware}
      - targets: ['172.31.240.1:9443']
        labels: {host: server3, role: monitor}
```

- 证书文件由 `deploy/certs/` 生成，复制到 `/opt/monitoring/tls/`（600/644），compose 以只读方式挂载到 Prometheus 的 `/etc/prometheus-tls`（不能挂在 `/etc/prometheus/tls`：`/etc/prometheus` 本身是只读挂载，容器启动时在只读挂载内创建挂载点会报 `read-only file system`）。
- 服务端证书 SAN 必须包含目标 IP（SERVER1/2 的 IP、SERVER3 的 Docker 网关 IP）。
- 不使用 `insecure_skip_verify`；mTLS 证书错误会导致 `up=0`，需在验收时区分是网络/OpenResty/证书哪类故障。

## 4. 告警链路与自监控

- 正常链路不变：Prometheus → Alertmanager → webhook-dingtalk → 钉钉。
- Alertmanager 路由（dingtalk-default / dingtalk-p0）、静默、告警分组保持现有配置。
- 外部探活改走 SERVER3 OpenResty `/_probe/*`（真实 200 才算健康；不再把 401/403 当健康）；连续 3 次失败由 SERVER2 直连钉钉。
- 监控栈自身健康：Prometheus `/api/v1/targets` 中 `prometheus/alertmanager/grafana/cadvisor/node` UP；规则加载无错误；admin API 关闭；入口 Basic Auth 401；OpenResty 9443 mTLS 可访问。

## 5. 验收（详见 07）

- `prometheus.yml` 被 Prometheus 正确加载；`node` job 3 个 target UP；
- 新增自监控 job 与告警规则无加载错误；
- `MonitorComponentDown`、`InternalCertExpiringSoon` 测试触发（可用测试时间/阈值验证）；
- 外部探活：停一个后端容器/OpenResty → SERVER2 探活应失败并触发钉钉；恢复后收到恢复通知；
- 直连 9100/无证书访问 9443 失败。

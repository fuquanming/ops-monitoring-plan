# 模块：host-monitoring（阶段一 · 主机监控）

| 项 | 值 |
|---|---|
| 版本 | v1.0（2026-12-20） |
| 状态 | 阶段一已实现（待现场验收） |
| 依赖核心 | `docs/01`（变量）、`docs/02`（网络）、`docs/03`（mTLS）、`docs/04`（OpenResty）、`docs/05`（Prometheus） |

## 1. 范围

- 三台服务器主机指标采集：CPU、Load、内存、Swap、磁盘/inode/IO、文件句柄、网络、运行时间、时钟偏移。
- node_exporter 只监听本机回环 `127.0.0.1:9100`；由本机 OpenResty `/metrics/node` 暴露；SERVER3 通过 OpenResty 9443 mTLS 采集。
- 不含 JVM、中间件、ES/Kibana/Jenkins 指标（后续模块）。

## 2. 输入（inventory 变量）

- `SERVER1_IP` / `SERVER2_IP` / `SERVER3_IP`
- `NODE_EXPORTER_PORT=9100`
- `MONITOR_HTTPS_PORT=9443`
- `DOCKER_GW_IP`（SERVER3 网关监听地址）
- 证书路径 `TLS_DIR`
- 三台 host 标签与角色（server1/business、server2/middleware、server3/monitor）

## 3. 实现物

| 文件 | 说明 |
|---|---|
| `deploy/server1-2-agent/install-agent.sh` | 安装 node_exporter；默认只绑 `127.0.0.1`；不再放行 9100 入站；`--cleanup-old-ufw` 清理旧 9100 放行规则 |
| `deploy/openresty/install-host-gateway.sh` + 模板 | 渲染 `/metrics/node` 固定路径 mTLS 入口（S1/S2/S3 网关） |
| `deploy/server3-monitor/prometheus/prometheus.yml` 的 `node` job | 三台 target 走 `https://<host>:9443/metrics/node` + mTLS |
| `deploy/server3-monitor/prometheus/alerts.yml` | 沿用 NodeDown、磁盘/inode/内存/句柄/时钟规则 |
| `deploy/certs/cert-expiry-textfile.sh` | 每台证书到期 textfile 指标 |

## 4. 验收

见 `docs/07-阶段一验收测试计划.md` FT-P1-07~20（直连 9100 失败、mTLS 成功/失败、三台 `job=node` UP、主机指标存在、重启恢复、业务无影响）。

## 5. 扩展：增加新主机（后续）

1. inventory 增加该主机 IP/角色/证书 SAN；签发服务端证书；
2. 在该主机安装 node_exporter（脚本参数化 `--bind-address 127.0.0.1`）；
3. 在该主机安装 OpenResty 并执行 `install-host-gateway.sh`（同一模板）；
4. 在 `prometheus.yml` 的 `node` job 增加 target（或后续改为清单渲染）；
5. 执行同编号验收（直连失败、mTLS 成功、指标 UP）。

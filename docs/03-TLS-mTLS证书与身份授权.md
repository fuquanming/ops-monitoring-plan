# 03 · TLS / mTLS 证书与身份授权（阶段一）

| 项 | 值 |
|---|---|
| 版本 | v1.0（2026-12-20） |
| 状态 | 目标设计（脚本：`deploy/certs/`） |

## 1. 证书角色（阶段一只需这些）

| 证书 | 持有位置 | CN | 用途 |
|---|---|---|---|
| 内部 CA | 离线保存 CA 私钥；各机只放 CA 证书 | `monitoring-ca` | 签发并验证所有服务端/客户端证书 |
| SERVER1 Server Cert | SERVER1 | `server1` | OpenResty 9443 服务端身份（SAN 含 `IP:192.168.1.2`） |
| SERVER2 Server Cert | SERVER2 | `server2` | OpenResty 9443 服务端身份（SAN 含 `IP:192.168.1.1`） |
| SERVER3 Server Cert | SERVER3 | `server3` | OpenResty 9443 网关身份（SAN 含 `IP:<DOCKER_GW_IP>`） |
| Prometheus Client Cert | SERVER3 `/opt/monitoring/tls/`（挂载到 Prometheus 容器） | `prometheus` | Prometheus 抓取各机 9443 的 mTLS 客户端身份 |

> 阶段二/三需要时再签发 Blackbox 客户端证书、证书扩展模块；阶段一不提前铺开。

## 2. 基本要求

- 内部 CA 私钥**离线保存**，不放在三台生产服务器、不进入在线备份、不进 Git。
- 服务端/客户端证书有效期 **90 天**，提前 **30 天**提醒/换证；签发时记录 CN/SAN/到期时间；内部 CA 默认 10 年（3650 天），单独离线管理（不受 90 天轮换约束，但应纳入年度巡检）。
- 服务端证书 SAN：使用 IP 访问就写 `IP:<地址>`（当前 Prometheus targets 用 IP）；EKU `serverAuth`。
- 客户端证书 EKU `clientAuth`；Prometheus 证书 CN 固定为 `prometheus`，OpenResty 按 CN + CA 校验后只授权 `/metrics/node`。
- 最低 TLS 1.2，优先 TLS 1.3；禁止 `insecure_skip_verify`；不信任自签跳过校验。
- 私钥权限：`600 root:root`；证书 `644`；目录 `750`/`755`；日志/脚本不输出私钥/密码。
- 撤销策略（阶段一）：**短期证书（90 天）+ 提前换证 + Basic Auth 附加密码**；不实现 CRL/OCSP。若证书丢失，立即换发新证并替换部署，同时改 Basic Auth 密码（缩短窗口）。后续若需要“立即吊销”，再加 CRL 黑名单（比 OCSP 简单）。

## 3. 脚本（`deploy/certs/`）

```bash
# 1) 在安全位置初始化内部 CA（只执行一次；CA 私钥离线保存）
sudo bash deploy/certs/init-ca.sh --ca-dir /root/monitoring-ca --cn monitoring-ca

# 2) 签发服务端证书（在 CA 所在机器/安全环境执行；把证书私钥安全分发到目标机）
sudo bash deploy/certs/issue-server.sh --ca-dir /root/monitoring-ca \
  --name server1 --cn server1 --san-ip 192.168.1.2 --out-dir ./out/server1

# 3) 签发 Prometheus 客户端证书
sudo bash deploy/certs/issue-client.sh --ca-dir /root/monitoring-ca \
  --name prometheus --cn prometheus --out-dir ./out/prometheus
```

证书落盘约定（目标机 `/etc/monitoring-tls`）：

```text
/etc/monitoring-tls/
├── ca.crt
├── server.crt / server.key        # 本机 OpenResty 服务端
└── prometheus.crt / prometheus.key # 仅 SERVER3 需要（同时复制到 /opt/monitoring/tls/ 供 Prometheus 容器挂载）
```

## 4. OpenResty / Prometheus 配置位置

- OpenResty 9443（SERVER1/2/3 网关）：
  - `ssl_certificate /etc/monitoring-tls/server.crt;`
  - `ssl_certificate_key /etc/monitoring-tls/server.key;`
  - `ssl_client_certificate /etc/monitoring-tls/ca.crt; ssl_verify_client on;`
  - 路径授权：`$ssl_client_s_dn` 必须包含 `CN=prometheus`（变量 `PROMETHEUS_CLIENT_CN`）。
- Prometheus（`prometheus.yml` 的 `node` job）：
  - `scheme: https`
  - `tls_config.ca_file=/etc/prometheus-tls/ca.crt`
  - `cert_file=/etc/prometheus-tls/prometheus.crt`
  - `key_file=/etc/prometheus-tls/prometheus.key`
- 证书到期监控：`deploy/certs/cert-expiry-textfile.sh` 在每台主机写 textfile 指标（`monitoring_tls_cert_expiry_timestamp_seconds`），告警规则在 `alerts.yml`。

## 5. 换证流程与验收

1. 提前 30 天由告警/巡检发现到期；
2. 用脚本签发新证书（CN/SAN 不变）；
3. 先替换 SERVER1/2 服务端证书并 `openresty -t` + reload，再替换 Prometheus 客户端证书并重载/重启 Prometheus，最后替换 SERVER3 服务端证书；
4. 按 07 验收：mTLS 成功、错误/无证书被拒、到期指标更新。
5. 回滚：保留旧证书文件备份，逐机恢复并 reload。

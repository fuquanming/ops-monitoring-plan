# 04 · OpenResty 统一监控入口设计（阶段一）

| 项 | 值 |
|---|---|
| 版本 | v1.0（2026-12-20） |
| 状态 | 目标设计（模板/脚本在 `deploy/openresty/`） |
| 安装方式 | **宿主机 systemd 运行 OpenResty**（不用 Docker 容器版；理由：需直接访问本机 127.0.0.1 服务与 Docker 网关，便于 ufw 和统一运维） |

## 1. 三台 OpenResty 的职责

| 服务器 | 监听地址:端口 | 复用/新装 | 代理目标（固定本机上游） |
|---|---|---|---|
| SERVER1 | `192.168.1.2:9443` + `127.0.0.1:9443`（回环） | 复用现有 OpenResty（新增独立配置文件，**同进程风险已接受**；不得改现有业务/8443 规则） | `127.0.0.1:9100/metrics`（`/metrics/node`） |
| SERVER2 | `192.168.1.1:9443` + `127.0.0.1:9443`（回环） | 现场确认；没有则安装宿主机 OpenResty | `127.0.0.1:9100/metrics`（`/metrics/node`） |
| SERVER3 | `192.168.1.3:9091` | 新装宿主机 OpenResty，**替代原 nginx 容器** | `/grafana/`→`127.0.0.1:3000/`；`/prometheus/`→`127.0.0.1:9090/`；`/alertmanager/`→`127.0.0.1:9093/`；`/_probe/*`→固定健康接口 |
| SERVER3 | `<DOCKER_GW_IP>:9443` + `127.0.0.1:9443` | 同一 OpenResty 进程 | `127.0.0.1:9100/metrics`（`/metrics/node`）；**绑 Docker 网关 IP 与 127.0.0.1 回环（仅本机自检），不绑 192.168.1.3、不对局域网开放** |

## 2. 固定路径与安全约束

### SERVER1 / SERVER2（9443 主机指标入口）

- 只允许 `SERVER3_IP` 来源，另允许本机回环 `127.0.0.1`（`allow 192.168.1.3; allow 127.0.0.1; deny all;`；127.0.0.1 仅供本机自检/排障，仍需 mTLS+CN）。
- mTLS：`ssl_verify_client on`；`ssl_client_certificate /etc/monitoring-tls/ca.crt`；客户端 CN 必须为 `prometheus`（`PROMETHEUS_CLIENT_CN`）。
- 路径：`location = /metrics/node` 固定反代 `http://127.0.0.1:9100/metrics`；只允许 `GET`/`HEAD`；其它路径 `return 404;`。
- 不动态代理、不接受参数指定目标、不记录 Authorization/私钥；合理超时（连接 5s/读取 15s）；限速（阶段一默认 10r/s，burst 20）。
- `location = /healthz` 可返回固定 200（需 mTLS + CN）；注意它的 `return 200` 在 rewrite 阶段执行，早于 `allow/deny` 与 `limit_except GET`，**不校验来源 IP、也不限制请求方法（POST 也返回 200）**，因此不能用来验证来源限制（来源限制请用 `/metrics/node` 验证）；不暴露版本号（`server_tokens off;`）。

### SERVER3 9091（管理页面入口，替代 nginx）

- 仅 `192.168.1.3:9091` 明文 HTTP（外层由 SERVER1 OpenResty 8443 做 TLS 终结；仅内网 SERVER1↔SERVER3 跳）。若后续要求全链路 TLS，可再在 9091 配 TLS（阶段一保持与现有 SERVER1 `proxy_pass http://192.168.1.3:9091/;` 兼容）。
- `auth_basic "monitoring"` + `auth_basic_user_file`（由原 `nginx/.htpasswd` 迁移）；`allow SERVER1; allow SERVER2; allow 127.0.0.1; allow SERVER3; deny all;`。
- 保留原路径：`/grafana/`、`/prometheus/`、`/alertmanager/`、`/` 导航页；其它 404。
- 外部探活专用路径（无 Basic Auth，仅允许 SERVER2 IP）：
  - `location = /_probe/prometheus` → `http://127.0.0.1:9090/-/healthy`
  - `location = /_probe/alertmanager` → `http://127.0.0.1:9093/-/healthy`
  - `location = /_probe/grafana` → `http://127.0.0.1:3000/api/health`
  - 每个 location 明确 `allow SERVER2_IP; deny all; auth_basic off;`；只 GET；不暴露其它后端。
- 不暴露容器内部其它端口；不代理任意 upstream。

### SERVER3 `<DOCKER_GW_IP>:9443`（本机指标网关）

- 绑 Docker 网关 IP（由固定 compose 网络提供）与 127.0.0.1 回环（本机自检用，源地址 127.0.0.1 被 `allow 127.0.0.1` 放行、不经过 Docker MASQUERADE；仍需 mTLS+CN），不绑 0.0.0.0/192.168.1.3。
- 方案 A：`install-host-gateway.sh --role server3` 幂等添加 `iptables -t nat -I POSTROUTING 1 -s <监控子网> -d <监控子网> -j ACCEPT`（记录在 `/etc/monitoring-phase1/nat-no-snat.list`，卸载时删除），避免宿主机直连 `DOCKER_GW_IP:9443` 因走 `lo` 命中 Docker MASQUERADE 被改写源地址。
- mTLS 同 9443；固定路径 `/metrics/node` → `http://127.0.0.1:9100/metrics`。
- 仅 Docker 子网内 Prometheus 容器可达；ufw 允许 docker 子网到该端口。

### 登录入口与账号密码（SERVER1 8443 → SERVER3 9091）

- 浏览器入口：`https://<SERVER1_IP>:8443/monitoring/`（SERVER1 的 8443 为**手工配置**，模板见 `deploy/server1-openresty/monitoring.conf`，脚本不自动安装；8443 只做 TLS 终结与反代，**不做 Basic Auth**）。
- 认证在 SERVER3 9091：用户名默认 `ops`（`HTPASSWD_USER`）；密码为 SERVER3 安装时设置的监控入口口令（`openssl passwd -apr1` 哈希存 `/etc/monitoring-openresty/htpasswd`，安装源文件 `/opt/monitoring/nginx/.htpasswd`）；不是 root 密码，也不是 Grafana 密码。
- 密码错误/忘记：在 SERVER3 重置 `/etc/monitoring-openresty/htpasswd` 并同步 `/opt/monitoring/nginx/.htpasswd`，完整步骤见 `docs/阶段一-实施入口.md` §6.1。

## 3. 模板与安装脚本

```text
deploy/openresty/
├── templates/
│   ├── openresty-gateway-9443.conf.tpl   # SERVER1/2 与 SERVER3 网关共用模板（变量替换）
│   └── openresty-s3-ui-9091.conf.tpl     # SERVER3 管理入口模板
├── install-host-gateway.sh               # 渲染并安装 9443 配置（备份→openresty -t→reload）
├── install-s3-ui.sh                      # 安装 SERVER3 9091 UI 入口，迁移 htpasswd，停用 nginx 容器
└── check-security.sh                     # OpenResty 安全检测（只读）
```

使用方式（示例）：

```bash
# 宿主机已有 OpenResty 的配置目录（按现场实际路径传 --conf-dir）
sudo bash deploy/openresty/install-host-gateway.sh \
  --env-file deploy/inventory/prod.env \
  --role server1 --bind-ip 192.168.1.2 \
  --conf-dir /usr/local/openresty/nginx/conf/conf.d

sudo bash deploy/openresty/install-host-gateway.sh \
  --env-file deploy/inventory/prod.env \
  --role server2 --bind-ip 192.168.1.1 \
  --conf-dir /etc/openresty/conf.d

# SERVER3：先替换管理入口（会先备份并校验 openresty -t，再停旧 nginx），再装 gateway
sudo bash deploy/openresty/install-s3-ui.sh --env-file deploy/inventory/prod.env
sudo bash deploy/openresty/install-host-gateway.sh \
  --env-file deploy/inventory/prod.env \
  --role server3 --bind-ip "$DOCKER_GW_IP" \
  --conf-dir /etc/openresty/conf.d
```

要求：
- 脚本先检查 `openresty` 命令存在；SERVER2/3 若未安装，先按现场软件源安装**固定版本**宿主机 OpenResty（官方包/内部仓库均可，禁止下载未知二进制），并确认 `command -v openresty`、`openresty -t`、systemd 服务可用；安装脚本不自动下载 OpenResty。
- 每次变更前备份原配置文件；`openresty -t` 不通过不 reload；失败可回滚备份。
- SERVER1 复用现有进程：只新增独立文件（建议命名 `monitoring-9443.conf`），不修改现有业务/8443 配置。

## 4. SERVER3 替代原 nginx 的迁移步骤

1. 备份 `/opt/monitoring/nginx/`（含旧 `.htpasswd`）与旧 `docker-compose.yml`（`install-s3-ui.sh` 会在覆盖前自动备份到 `/var/backups/monitoring-phase1/`）；
2. 复制 `.htpasswd` 到 `/etc/monitoring-openresty/htpasswd`（权限 640，属组需 OpenResty worker 可读；可用 `--ui-group` 指定）；
3. 渲染 9091 配置并先执行 `openresty -t` + 校验配置被主配置 include（此时不动 nginx）；
4. 校验通过后停旧 `monitoring-nginx` 容器（保留容器用于失败回滚），reload/启动 OpenResty；失败则恢复配置并 `docker start monitoring-nginx`；
5. 成功后删除旧 nginx 容器；验证 `/`、`/grafana/`、`/prometheus/`、`/alertmanager/`、`/_probe/*`（SERVER2 200）；注意导航页链接为相对路径，浏览器经 SERVER1 `/monitoring/` 访问可用；
6. 回滚：按 §8/入口文档从备份恢复旧 compose/nginx 配置并启动 nginx 容器，停 OpenResty 9091 或移除其配置；保留备份。

## 5. 安全检测（`check-security.sh` 摘要）

- `openresty -t` 通过；版本记录；只监听预期地址/端口；
- 证书有效期/SAN；`ssl_verify_client on`；
- 从允许源+正确客户端证书访问 `/metrics/node` 200；无证书/错证书/错误路径/非 GET 被拒；
- 从非授权来源访问 9443 失败；SERVER3 的 9443 不监听 LAN；
- 日志不输出 Authorization/私钥；上游均为固定本机回环地址；
- 配置/私钥权限；`server_tokens off`；限速/超时存在。

# SERVER1 OpenResty（阶段一保留现有 8443 入口）

| 项 | 说明 |
|---|---|
| `monitoring.conf` | **现有**监控页面入口：`8443 ssl` → `http://192.168.1.3:9091/`（`location /monitoring/`），阶段一保留不改业务/8443 规则 |
| 阶段一新增 9443 | 不写在本目录，由 `deploy/openresty/install-host-gateway.sh --role server1 --bind-ip 192.168.1.2` 生成独立 `monitoring-9443.conf` |
| SERVER3 9091 | 阶段一已由宿主机 OpenResty 替代原 nginx 容器，仍是本文件 `proxy_pass http://192.168.1.3:9091/;` 的目标 |
| 页面访问 | 浏览器 → `https://<SERVER1>:8443/monitoring/`（Basic Auth）→ SERVER3 OpenResty 9091 → Grafana/Prometheus/Alertmanager |
| 登录账号 | 用户名默认 `ops`；密码 = SERVER3 首次安装时设置的“监控入口口令”（无默认密码；哈希在 SERVER3 的 `/opt/monitoring/nginx/.htpasswd` 与 `/etc/monitoring-openresty/htpasswd`）。**认证在 SERVER3 9091 做，本文件的 8443 配置不要另加 `auth_basic`**；忘记密码的重置步骤见 `docs/阶段一-实施入口.md` §6.1 |
| 安装方式 | **手工配置**（脚本不会自动安装/修改 8443）：复制本目录 `monitoring.conf` 到现场 conf.d，改 `ssl_certificate`/`ssl_certificate_key` 为现有 8443 证书路径，`openresty -t` 通过后 `openresty -s reload` |
| 管理基址 | `/opt/monitoring/.env` 必须设置 `MONITOR_BASE_URL=https://<SERVER1_IP>:8443/monitoring` 并重建监控栈，否则 Grafana/Prometheus 链接可能指向 9091 或 404 |

## 使用方法

1. 将 `monitoring.conf` 放到现场 OpenResty 的 `conf.d` 目录（先确认主配置 `nginx.conf` 已 `include conf.d/*.conf;`）；
2. 替换其中的 `ssl_certificate`/`ssl_certificate_key` 为现场证书路径（文件内为占位路径）；
3. `openresty -t` 必须通过后再 `openresty -s reload`；改前先备份；
4. 不要修改现有业务站点/协议配置；9443 由 `deploy/openresty/` 独立脚本维护。

## 注意

- 本配置只负责“人看页面”；Prometheus 采集 SERVER1 主机指标的 `9443` 入口由 `install-host-gateway.sh` 单独生成，两者互不合并。
- 9091 现在是宿主机 OpenResty 监听（不是 Docker 发布端口）；来源过滤由 SERVER3 OpenResty `allow/deny` + ufw 负责，不再需要 Docker-USER/nginx 容器方案。
- 回滚与安全检测见 `docs/06-安全检测变更备份恢复.md`、`docs/阶段一-实施入口.md`。

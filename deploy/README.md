# deploy · 阶段一部署包说明

> **日常安装 / 卸载入口是仓库根目录的 `install.sh` / `uninstall.sh`**（白话说明见 [`../docs/小白安装卸载指南.md`](../docs/小白安装卸载指南.md)、总入口见 [`../README.md`](../README.md)）；本文件只说明 `deploy/` 里的底层脚本（由根目录脚本自动调用）与配置，不重复完整步骤。手工步骤参考：[`../docs/阶段一-实施入口.md`](../docs/阶段一-实施入口.md)。

## 1. 阶段一文件分工

| 路径 | 用途 |
|---|---|
| `inventory/prod.env.example` | 环境变量模板（复制为 `deploy/inventory/prod.env` 后按现场改；需要命令取值的地方都写了命令） |
| `common/lib.sh` | 公共函数（日志、变量加载、模板渲染、备份） |
| `certs/init-ca.sh` | 初始化内部 CA（CA 私钥离线保存） |
| `certs/issue-server.sh` | 签发三台服务端证书（90 天，SAN 含 IP） |
| `certs/issue-client.sh` | 签发 Prometheus 客户端证书（CN=prometheus） |
| `certs/cert-expiry-textfile.sh` | 每台写证书到期 textfile 指标 |
| `openresty/templates/openresty-gateway-9443.conf.tpl` | 三台 9443 mTLS 主机指标入口模板 |
| `openresty/templates/openresty-s3-ui-9091.conf.tpl` | SERVER3 9091 管理入口模板（替代原 nginx，导航页相对链接） |
| `openresty/install-host-gateway.sh` | 安装/渲染 9443 入口（`--role server1\|server2\|server3`；备份、`openresty -t`、include 校验、reload） |
| `openresty/install-s3-ui.sh` | SERVER3 用宿主机 OpenResty 9091 管理入口替代 nginx（先校验后停 nginx，失败回滚） |
| `openresty/check-security.sh` | 基础 mTLS/证书自动检查（不能替代 `docs/07`） |
| `openresty/backup-config.sh` | 备份本机 OpenResty 配置/证书（排除 CA 根私钥） |
| `server1-2-agent/install-agent.sh` | node_exporter 安装（三台均可用；默认只绑 `127.0.0.1:9100`；支持 `--cleanup-old-ufw`） |
| `server1-openresty/monitoring.conf` | SERVER1 现有 8443 → SERVER3:9091 人工监控入口配置（保留，阶段一不改业务/8443） |
| `server2-external-probe/probe-monitoring.sh` | SERVER2 独立探活脚本（探 SERVER3:9091 `/_probe/*`，仅 HTTP 200 算健康，失败直连钉钉） |
| `server3-monitor/` | 监控栈运行配置与基础安装：`docker-compose.yml`、`prometheus/*`、`alertmanager/`、`blackbox/`、`dingtalk/`、`grafana/`、`.env.example`、`install.sh`、`verify.sh`、`backup.sh` |
| `uninstall/uninstall-phase1.sh` | 阶段一卸载脚本（支持 `--dry-run`；只删阶段一组件/配置/记录的规则；不改原系统防火墙；默认保留监控数据） |

## 软件安装责任（谁装/谁提醒）

| 软件/动作 | 谁安装 | 缺失时脚本行为 |
|---|---|---|
| 宿主机 OpenResty（SERVER1 有则复用；SERVER2/3 需先装固定版本，不要 Docker 版） | **用户/运维手动安装** | `install-host-gateway.sh`/`install-s3-ui.sh` 直接报错提示“请先安装 OpenResty，本脚本不会自动安装”；根目录 `install.sh` 直接报错停止；`install-agent.sh` WARN |
| node_exporter（三台） | **阶段一脚本自动安装** | `install-agent.sh` 下载二进制 + systemd |
| Docker + Compose（SERVER3 已有；新机器需装） | **用户/运维预装** | `server3-monitor/install.sh` 直接报错提示先安装 |
| 基础系统工具（curl/openssl/tar/ufw/systemd/cron/iproute2） | 系统预装，缺了用户装 | 脚本检测缺失时提示“请先由运维/用户安装，本脚本不会自动安装” |
| 内部 CA/证书、配置、监控容器镜像 | 阶段一脚本生成/拉取 | OpenSSL 缺失时提示用户安装；Docker 镜像由 `compose up` 拉取 |
| 证书到期 cron、钉钉/Grafana 凭据 | 按入口文档手工写入/填写 | — |

> SERVER3 修改 `/opt/monitoring/docker-compose.yml`、`.env`、挂载或镜像后的生效命令：`cd /opt/monitoring && docker compose up -d`（`docker compose restart` 不会应用 compose 变更；不在 `/opt/monitoring` 下执行会报 `no configuration file provided`）。

## 防火墙原则（不改原系统功能）

- 所有脚本都不执行 `ufw enable/disable/reset/default`，不改默认策略，不删原系统其他规则，不改原 `iptables/nftables` 规则（唯一例外：SERVER3 网关安装会幂等新增一条自身 nat POSTROUTING 排除规则 `-s <监控子网> -d <监控子网> -j ACCEPT`，记录在 `/etc/monitoring-phase1/nat-no-snat.list`，卸载只删这条记录规则）；
- 默认安装完全不碰 ufw；只有显式 `--apply-ufw`（或根目录 `install.sh` 里你同意自动添加）才追加监控专用 allow 规则并记录到 `/etc/monitoring-phase1/ufw-rules.list`；原系统已有相同规则不改不删；
- 若已加 `--apply-ufw` 但 ufw 未安装/未启用（inactive）或添加失败：**报错停止**（不静默跳过，也不安装/启用 ufw），由运维先确认防火墙状态或改为手工放行；
- `install-agent.sh` 默认不碰 ufw；`--cleanup-old-ufw` 只删旧版监控清单里的 9100 规则；`--enable-ufw` 已明确拒绝；
- 卸载脚本只删上述记录文件中的规则，无记录文件时不碰 ufw；不允许脚本碰防火墙时，安装时不要加 `--apply-ufw`，由运维按 docs/02 手工添加。

## 2. 阶段一不要照旧思路做的事

- 不再使用 Docker 版 `nginx` 容器发布 9091（已由宿主 OpenResty 替代；compose 已无 nginx 服务）；
- 不再把 node_exporter 绑内网 IP 或放行 9100 入站；
- 不再把 SERVER3 的监控页面直接开放给办公终端（经 SERVER1 OpenResty 8443 → `/monitoring/`）；
- 不再给 SERVER3 直连 SERVER1 的 JVM/应用端口发流量（旧应用 job 阶段一暂保留，阶段二/三处理）；
- 必须设置 `/opt/monitoring/.env` 的 `MONITOR_BASE_URL=https://<SERVER1_IP>:8443/monitoring`，否则 Grafana/Prometheus 链接可能指向 9091 或被 9091 allow 拒绝。

## 3. 执行顺序（简版）

1. 看 `docs/阶段一-实施入口.md` §1 准备（整仓库拷三台、改 `prod.env`、备份）；
2. §2 CA 机器签证书并 `scp` 分发（只复制 `ca.crt` 与对应证书，不复制 `ca.key`）；
3. §3 SERVER3：`install-s3-ui.sh` → 覆盖 compose/prometheus/alerts → `.env` 设 `MONITOR_BASE_URL` → 重建固定网络 → `install-host-gateway.sh --role server3`；
4. §4 三台（**包括 SERVER3**）执行 `install-agent.sh --bind-address 127.0.0.1 --cleanup-old-ufw`；
5. §5 SERVER1/2 执行 `install-host-gateway.sh --role server1|server2`；
6. §6 验证 mTLS/直连失败/Prometheus `up{job="node"}` 3/3；
7. §7 更新 SERVER2 探活与三台证书 cron；
8. §8 安全检测 + 按 `docs/07` FT-P1-01~31 验收留档（含卸载验证）；通过前阶段一保持 NO-GO。

## 4. 依赖与注意

- 保留整个 `deploy/` 目录结构：`certs/*.sh` 依赖 `../common/lib.sh`。
- SERVER3 监控栈基础安装（首次）：先按 `server3-monitor/install.sh` 生成 `.env`、`secrets/`、`nginx/.htpasswd`；已有监控栈则跳过基础安装直接升级。
- 脚本不会自动下载 OpenResty 二进制；SERVER2/3 需先安装固定版本的宿主机 OpenResty。
- 当前生产未执行现场验收，状态 **NO-GO**；详细验收证据与回滚见 `docs/06`、`docs/07`。

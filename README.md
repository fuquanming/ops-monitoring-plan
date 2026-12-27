# 监控系统（阶段一）· 安装与卸载

> **先看这里**：你不需要懂技术，只需要做两件事——**安装**或**卸载**。
> 全程只有两条命令：`sudo bash install.sh`（安装）、`sudo bash uninstall.sh`（卸载）。
> 详细白话步骤见：[docs/小白安装卸载指南.md](docs/小白安装卸载指南.md)。

---

## 这是什么（一分钟看懂）

给三台服务器装一套"监控系统"：

- 每台服务器装一个小采集器（node_exporter），记录 CPU、内存、磁盘、网络等健康数据；
- SERVER3 上跑监控中心：Prometheus 收集数据、Grafana 画看板、Alertmanager 出问题发钉钉；
- 三台服务器之间用"加密门岗"（OpenResty + 证书）保护；
- 浏览器打开 `https://192.168.1.2:8443/monitoring/`，输入账号密码就能看三台机器的看板。

| 服务器 | IP | 角色 | 阶段一装什么 |
|---|---|---|---|
| SERVER1 | 192.168.1.2 | 业务机 | 小采集器 + 9443 加密指标入口 |
| SERVER2 | 192.168.1.1 | 中间件机 | 小采集器 + 9443 加密指标入口 + 外部探活脚本 |
| SERVER3 | 192.168.1.3 | 监控主机 | 监控中心 + 9091 看板入口 + 9443 指标网关 + 小采集器 |
| 证书机 | 任意安全机器 | 发证书 | 内部 CA + 4 张证书 |

### 系统架构流程图

![系统架构图](docs/diagrams/01-architecture.png)

---

## 只有两条命令

| 要做的事 | 在哪做 | 命令 |
|---|---|---|
| **安装** | 证书机 1 次 + SERVER3 → SERVER1 → SERVER2 各 1 次 | `sudo bash install.sh` |
| **卸载** | 需要卸载的机器各 1 次 | `sudo bash uninstall.sh` |

- 脚本一步一步用白话问你，**每一步先说明再执行**；
- **不静默处理**：缺软件 / 失败 / 跳过都会明确打印并停下（或要求你确认），不会悄悄跳过、悄悄继续；
- 支持 `--help` 查看用法；`install.sh` 还支持 `--role ca|server1|server2|server3` 直接指定角色。
- **监控页面登录**：`https://192.168.1.2:8443/monitoring/`（SERVER1 的 8443 入口，需按 `deploy/server1-openresty/README.md` 手工配置，脚本不自动改 8443）；用户名 `ops`，密码是 SERVER3 安装时设置的"监控入口口令"（不是 root 密码，也不是 Grafana 密码）；密码错误/忘记的重置步骤见 `docs/阶段一-实施入口.md` §6.1。
- 安装后若改了 `/opt/monitoring/docker-compose.yml`、`.env`、挂载或镜像，生效命令固定为 `cd /opt/monitoring && docker compose up -d`（`docker compose restart` 不会应用 compose 变更；不在 `/opt/monitoring` 下执行会报 `no configuration file provided`）。

### 安装流程图

![安装流程图](docs/diagrams/02-install-flow.png)

### 安装时序图

![安装时序图](docs/diagrams/03-install-sequence.png)

### 卸载流程图

![卸载流程图](docs/diagrams/04-uninstall-flow.png)

### 卸载时序图

![卸载时序图](docs/diagrams/05-uninstall-sequence.png)

---

## 从哪开始

1. **非专业人员**：直接看 [docs/小白安装卸载指南.md](docs/小白安装卸载指南.md)（白话 + 图 + 每一步会看到什么 + 出错怎么办）。
2. **安装前准备**：把整个 `ops-monitoring-plan` 文件夹拷到 4 台机器的同一路径（如 `/opt/ops-monitoring-plan`）；确认 SERVER1/2/3 已装宿主机 OpenResty（SERVER1 已有，SERVER2/3 没有请运维先装固定版本，不要 Docker 版），SERVER3 已装 Docker + Docker Compose。
3. **开始安装**：在证书机执行 `sudo bash install.sh` 选「证书机」；然后按顺序到 SERVER3 → SERVER1 → SERVER2 执行 `sudo bash install.sh`；三台都完成后回到 SERVER3 再运行一次 `sudo bash install.sh` 做最终自检（脚本检测到已安装会问「只做自检？」，直接回车即只检查不改动）。
4. **卸载**：在需要卸载的机器上执行 `sudo bash uninstall.sh`，先看演练计划，确认后才真正执行。

---

## 软件安装责任（谁装 / 谁只提醒）

| 软件 / 动作 | 谁安装 | 缺了会怎样 |
|---|---|---|
| 宿主机 OpenResty（SERVER1 已有则复用；SERVER2/3 没有需先装固定版本，**不要 Docker 版**） | **用户 / 运维手动安装** | 脚本直接报错并停下，提示先安装后再重跑 |
| Docker + Compose（SERVER3） | **用户 / 运维预装** | 脚本直接报错并停下，提示先安装后再重跑 |
| 基础系统工具 curl / openssl / tar / ufw / systemd / cron / iproute2 | 系统预装，缺了由运维装 | 脚本报错并停下，提示先安装 |
| node_exporter（三台） | **阶段一脚本自动下载安装**（`deploy/server1-2-agent/install-agent.sh`） | 自动装；下载失败会停下并给出离线方案 |
| 内部 CA / 证书、OpenResty 配置、监控容器镜像 | 阶段一脚本生成 / 拉取 | 缺 openssl / docker 会报错停下 |
| 证书到期 cron、钉钉 webhook、Grafana 密码 | `install.sh` 交互询问你填写（输入不回显）并写入 `.env` / cron | 缺少会明确报错并告诉你缺什么 |

---

## 安全边界（脚本做什么 / 不做什么）

- **不碰原系统防火墙功能**：从不执行 `ufw enable/disable/reset/default`，不改默认策略，不删原系统其他规则；
- 只有你显式同意（`--apply-ufw`）时，才追加**监控专用** allow 规则并记录到 `/etc/monitoring-phase1/ufw-rules.list`，卸载时只删这些记录过的规则；ufw 未安装/未启用时脚本不会去启用它，会停下来问你怎么办；
- SERVER3 安装网关时会幂等新增一条自身 nat POSTROUTING 排除规则（`-s <监控子网> -d <监控子网> -j ACCEPT`，记录在 `/etc/monitoring-phase1/nat-no-snat.list`，卸载时删除），不改其它 iptables 规则；
- 不改业务配置、不改 SSH、不动 OpenResty 业务/8443 配置；只新增阶段一独立配置文件（`monitoring-9443.conf`、`monitoring-s3-ui-9091.conf`）；
- 卸载不卸载 OpenResty / Docker 软件本身，不删 `/var/backups/monitoring-phase1` 备份，默认保留监控数据。

---

## 文档导航

| 文档 | 给谁看 | 内容 |
|---|---|---|
| [docs/小白安装卸载指南.md](docs/小白安装卸载指南.md) | **非专业人员（先看）** | 白话说明 + 流程图 + 时序图 + 安装/卸载每一步 |
| [docs/diagrams/](docs/diagrams/) | 所有人 | 流程图 / 时序图的 PNG 与 Mermaid 源码（`.mmd`） |
| [docs/00-阶段一-监控安全架构总览.md](docs/00-阶段一-监控安全架构总览.md) | 专业人员 | 架构总览与文档地图 |
| [docs/01-资产端口与变量清单.md](docs/01-资产端口与变量清单.md) | 专业人员 | 服务器 / 端口 / 环境变量清单 |
| [docs/02-网络与防火墙设计.md](docs/02-网络与防火墙设计.md) | 专业人员 | 端口矩阵、防火墙规则、Docker 网络 |
| [docs/03-TLS-mTLS证书与身份授权.md](docs/03-TLS-mTLS证书与身份授权.md) | 专业人员 | 内部 CA、证书角色、90 天轮换 |
| [docs/04-OpenResty统一监控入口设计.md](docs/04-OpenResty统一监控入口设计.md) | 专业人员 | 三台 OpenResty 入口、固定路径、9091 替代 nginx |
| [docs/05-Prometheus采集与告警规范.md](docs/05-Prometheus采集与告警规范.md) | 专业人员 | 采集 job、mTLS、自监控、告警规则 |
| [docs/06-安全检测变更备份恢复.md](docs/06-安全检测变更备份恢复.md) | 专业人员 | 安全检测、变更流程、备份与回滚、卸载说明 |
| [docs/07-阶段一验收测试计划.md](docs/07-阶段一验收测试计划.md) | 验收人员 | FT-P1-01~31 现场验收项与记录表 |
| [docs/阶段一-实施入口.md](docs/阶段一-实施入口.md) | 专业人员 | 手工步骤 / 排障参考（日常安装卸载直接用根目录 `install.sh` / `uninstall.sh`） |
| [deploy/README.md](deploy/README.md) | 专业人员 | `deploy/` 底层脚本说明（由 `install.sh` / `uninstall.sh` 自动调用） |
| [archive/README.md](archive/README.md) | 审计 / 复核 | 独立复核与审计记录 |

---

## 目录结构（只保留阶段一文档与脚本）

```text
README.md                         本文件（小白入口）
install.sh                        ★ 唯一安装入口（傻瓜式向导）
uninstall.sh                      ★ 唯一卸载入口（傻瓜式向导）
docs/
├── 小白安装卸载指南.md            ← 白话详细指南（流程图 + 时序图）
├── diagrams/                     流程图 / 时序图 PNG + Mermaid 源码
├── 00-阶段一-监控安全架构总览.md
├── 01-资产端口与变量清单.md
├── 02-网络与防火墙设计.md
├── 03-TLS-mTLS证书与身份授权.md
├── 04-OpenResty统一监控入口设计.md
├── 05-Prometheus采集与告警规范.md
├── 06-安全检测变更备份恢复.md
├── 07-阶段一验收测试计划.md
├── 阶段一-实施入口.md             手工步骤 / 排障参考
└── modules/
    ├── host-monitoring.md
    ├── monitoring-self.md
    └── README.md（阶段二/三扩展规范）
deploy/                           底层脚本与配置（由 install.sh / uninstall.sh 调用）
├── README.md                     阶段一部署包说明
├── inventory/prod.env.example    环境变量模板
├── common/lib.sh                 公共函数
├── certs/                        内部 CA、证书、到期指标
├── openresty/                    三台 OpenResty 入口模板/安装/检测
├── server1-2-agent/              node_exporter 安装
├── server2-external-probe/       SERVER2 独立探活脚本
├── server3-monitor/              监控栈运行时配置与基础安装
└── uninstall/uninstall-phase1.sh 阶段一卸载底层脚本（由 uninstall.sh 调用）
archive/                          审计记录
```

## 当前状态（实话）

- 仓库文档 / 脚本已完成，本地静态与隔离验证通过；**生产三台服务器尚未按 `docs/07` 现场验收留档，当前为 NO-GO**；
- 阶段二 JVM 指标、阶段三中间件指标 / xxl-job、ES / Kibana / Jenkins / 日志属于后续主题，不在阶段一范围；
- 阶段一验收通过（GO）后才进入下一阶段。

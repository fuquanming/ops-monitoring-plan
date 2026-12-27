# 阶段一监控（新版）· 使用入口（小白先看这里）

> 新版本目录：`output/ops-monitoring-plan/phase1/`（不修改旧版 `deploy/`）。
> 设计目标：① 安装文件都收敛到 `/opt/monitoring` 一个目录；② `install.sh --clean` 清理安装包只留必须文件；③ 卸载默认全清并做残留校验；④ 主机/JVM/中间件动态调整（file_sd）；⑤ 管理脚本只在安装包，服务器不放管理脚本；⑥ 不静默处理，异常有原因/查哪里/证据文件。

## 1. 一键操作（都在上传的安装包里执行）

| 要做什么 | 命令 | 需要上传安装包？ |
|---|---|---|
| 安装（三台 + 证书机） | `sudo bash install.sh`（自动识别角色；或 `--role ca\|host\|monitor --name <主机名>`） | 要 |
| 清理安装包/临时文件 | `sudo bash install.sh --clean`（安装结束也会询问，默认 Y） | 要 |
| 只清理+检查必须文件 | `sudo bash install.sh --clean-only` | 要 |
| 以后卸载（默认全清） | `sudo bash uninstall.sh`（默认询问确认后执行；先看计划加 `--dry-run`；`--keep-data/--keep-backups/--keep-certs` 保留；证书机问是否删 CA；需 `state/manifest.list`） | 要（服务器不放卸载脚本） |
| 一键体检 | `sudo bash monitoring-ctl.sh verify` | 要 |
| 动态调整（主机/JVM/中间件） | `sudo bash monitoring-ctl.sh host-add / jvm-add / middleware-add`，然后 `apply` | 要 |
| 下线单个 JVM/中间件/探测项（仅监控主机可执行） | `sudo bash monitoring-ctl.sh item-offline [jvm\|middleware\|service] [名称]`（列表选择、备份、审计、回滚） | 要 |
| 查看本机是否被监控（只读） | `sudo bash monitoring-ctl.sh local-status`（本机 inventory enabled、node_exporter/9443、最近 `/metrics/node` 抓取时间） | 要 |
| 下线某台主机（仅监控主机可执行） | `sudo bash monitoring-ctl.sh host-offline [主机名]`（从启用主机列表选择；`--dry-run` 预览；仅 `role=monitor` 可调用） | 要 |
| 修改主机 IP / 换机器 | `sudo bash monitoring-ctl.sh host-ip-set <主机名> <新IP>`，重签证书后各机执行 `sudo bash monitoring-ctl.sh refresh`（详见 docs/04） | 要 |
| 手动同步单行 patch（无 SSH） | 目标主机 `inventory-export <jvm\|middleware\|service> <名称> > patch.tsv` → 经堡垒机/运维平台传到监控主机 → `inventory-merge <类型> <patch.tsv>`（冲突加 `--replace`） | 要 |
| 手动同步本机视图（无 SSH） | 监控主机 `inventory-export-view <主机> --out view.tar.gz` → 经堡垒机/运维平台传到目标主机 → `inventory-apply-view view.tar.gz` | 要 |
| `inventory-push` | 已禁用（不再使用主机间 SSH/SCP，也不允许整文件覆盖监控主机 inventory） | — |
| 只预览不生效 | 任意命令加 `--dry-run` | 要 |
| 阶段二升级（JVM 看板/Health/规则/最小证书目录） | 上传新 `phase1/` 到 SERVER3/SERVER1 → 填 `jvm.tsv` 的 `env`（可选 `tier`/`team`）→ SERVER1 `apply --host server1` → SERVER3 `refresh` → `verify`（详见 `docs/10-阶段二-JVM监控.md` 第 17 节） | 要 |
| 阶段三升级（中间件监控/Exporter） | 上传新 `phase1/` 到 SERVER3/SERVER1/SERVER2 → 备份并迁移 `middleware.tsv` → 目标机安装 Redis Exporter/确认 RabbitMQ 15692 → SERVER3 `refresh` → 目标机 `middleware-add` + `apply --host` 并导出 patch 人工传 SERVER3 `inventory-merge` → `verify`（详见 `docs/12-阶段三-中间件监控方案.md` 第 18 节；全程无 SSH/SCP） | 要 |

> 换行提示：本包脚本/配置已统一为 LF 换行。若从 Windows 以文本方式上传后出现 `invalid option name`、`set: pipefail` 等报错，说明文件被转成了 CRLF；在服务器执行 `find /home/ops-monitoring-plan -type f ! -name "*.png" -exec sed -i "s/\r$//" {} +` 后重试，或重新以二进制方式上传。
>
> 说明：服务器上只保留运行必需的 `/opt/monitoring` 文件 + 少量系统锚点（符号链接/规则/用户/容器），**不保留** install/uninstall/monitoring-ctl 等管理脚本；所有管理操作必须用原安装包。
>
> 配置位置：主机 IP/角色/端口/证书 SAN 统一写在 `hosts.tsv`（唯一事实源）；`prod.env` 只放端口、Docker 网络、`UI_PROXY_HOST`（页面反代来源主机名，默认 server1）、`PROBE_HOST`（探活主机名，默认 server2，不需要探活设为 `none`）。旧 `prod.env` 中若仍保留 `SERVER1_IP/SERVER2_IP/SERVER3_IP`，脚本会校验与 `hosts.tsv` 一致，建议删除。
>
> 根目录默认 `/opt/monitoring`；如需安装到其它目录，在命令后加 `--root <绝对路径>`（至少两级，不能是 `/`、`/opt`、`/etc`、`/tmp`、`/var` 等系统/共享目录，不能含 `..`/特殊字符/符号链接）。下文示例均按默认根目录书写，改用 `--root` 时把 `/opt/monitoring` 替换为实际目录。

## 2. 文档目录（含图）

| 文档 | 内容 |
|---|---|
| [docs/00-小白总览与架构.md](docs/00-小白总览与架构.md) | 架构图、单目录布局、新增文件总表、角色 |
| [docs/01-安装流程与必须文件清单.md](docs/01-安装流程与必须文件清单.md) | 安装流程图/时序图、必须文件清单（用途/删除后果）、一键命令 |
| [docs/02-清理安装文件说明.md](docs/02-清理安装文件说明.md) | `--clean` 删什么/留什么、清理前后对比 |
| [docs/03-卸载与残留校验.md](docs/03-卸载与残留校验.md) | 卸载流程图、内联时序图、保留选项、残留“0”示例 |
| [docs/04-动态调整操作手册.md](docs/04-动态调整操作手册.md) | 新增主机/JVM/中间件步骤、file_sd 白话说明、apply 流程 |
| [docs/05-端口与防火墙清单.md](docs/05-端口与防火墙清单.md) | 端口表、ufw/nat 规则、访问矩阵 |
| [docs/06-异常定位与证据速查.md](docs/06-异常定位与证据速查.md) | 现象→查哪里→证据命令→修复 |
| [docs/07-验收测试计划.md](docs/07-验收测试计划.md) | 安装/清理/卸载/动态调整/回滚验收用例 |
| [docs/08-后续强化-方案C与授权体系.md](docs/08-后续强化-方案C与授权体系.md) | 后续强化（Go 二进制 + license 授权）留存设计 |
| [docs/09-安全与运维强化基线.md](docs/09-安全与运维强化基线.md) | 威胁边界、凭据、容器/证书/备份/测试基线 |
| [docs/10-阶段二-JVM监控.md](docs/10-阶段二-JVM监控.md) | 阶段二 JVM 指标/Health/动态看板/告警/标签规范/rules 归属与热加载/验收与回滚 |
| [docs/11-阶段三-中间件监控需求分析.md](docs/11-阶段三-中间件监控需求分析.md) | 阶段三中间件清单与扩展模型、动态添加/下线、面板方案、待确认问题 |
| [docs/12-阶段三-中间件监控方案.md](docs/12-阶段三-中间件监控方案.md) | 阶段三正式方案：复用阶段一/二、9443 访问、Exporter 独立脚本/回滚/安全审计、middleware-add 四类交互、看板/告警/分阶段实施/验收/修改清单与回滚 |

## 3. 目录结构

```
phase1/
├── install.sh / uninstall.sh / monitoring-ctl.sh / pack.sh
├── deploy/{common,inventory,install,render,ops,certs,probe,uninstall,monitor}
└── docs/{00~10, diagrams/*.mmd,*.png}
```

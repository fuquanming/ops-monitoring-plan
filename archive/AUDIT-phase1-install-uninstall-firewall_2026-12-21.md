# 独立复核与安全审计 · 软件安装责任、缺失提示、卸载与防火墙边界

> 说明（2026-12-21 后续轮次）：本文件是当时的历史审计记录。后续"小白版文档 + 傻瓜式 install.sh / uninstall.sh + 不静默处理"轮次已把若干"WARN 后继续"改为报错停止（例如缺 tar / 缺 docker / ufw 未启用 / 备份失败等），最新行为见
> [`AUDIT-phase1-beginner-install-uninstall_2026-12-21.md`](AUDIT-phase1-beginner-install-uninstall_2026-12-21.md) 与当前脚本。

| 项 | 值 |
|---|---|
| 日期 | 2026-12-21 |
| 范围 | 阶段一 `docs/`、`README.md`、`deploy/`：软件安装责任/缺失提示、阶段一卸载、所有 ufw/iptables/nft 相关脚本行为 |
| 审计方式 | 独立复核 + 安全审计 + 自验 + 自旋修复（独立于被审脚本实现；先只读审计，再修复，再复验） |
| 最终结论 | **文档/脚本层面 PASS（自旋通过）；生产仍 NO-GO（待按 docs/07 现场验收，含 FT-P1-31 卸载验证）** |

## 1. 初始独立复核/安全审计发现

| 编号 | 级别 | 发现 | 证据/位置 | 修复 |
|---|---|---|---|---|
| F-01 | P1 | 文档缺少“哪些软件由用户手动装、哪些由脚本自动装、缺了脚本怎么提示”的清晰入口说明；三台 OpenResty 安装流程分散/不直观 | 原入口文档只有一句“脚本不会自动下载 OpenResty”；README/deploy README 未列责任表 | 入口新增 §0.1「软件安装责任表」+ §0.1.1「三台 OpenResty 安装流程」；README、deploy/README、docs/01 同步补充 |
| F-02 | P1 | 缺少依赖时提示不统一/不明确（`require_cmd` 只报“缺少命令：x”；`install.sh`/`backup.sh` 等没说明需用户安装、脚本不会自动装） | `deploy/common/lib.sh` 原 `require_cmd`；`install-host-gateway.sh`/`install-s3-ui.sh` 原 `require_cmd openresty`；`install.sh` 原 Docker/openssl 提示；证书/探活/检查/备份脚本 | lib 新增 `require_cmd_hint`、`require_openresty`；OpenResty/Docker/Compose/curl/openssl/tar/系统工具缺失统一提示“请先由运维/用户安装，本脚本不会自动安装”；探活 logger 改为可选提醒不阻断 |
| F-03 | P0 | **没有阶段一卸载功能** | `deploy/` 只有安装脚本；旧 uninstall 已按阶段一清理删除 | 新增 `deploy/uninstall/uninstall-phase1.sh`（`--dry-run/--yes/--purge-data/--keep-certs/--keep-ufw-rules/--conf-dir`）：只卸载阶段一组件/配置/证书/node_exporter/cron/容器，默认保留数据与备份 |
| F-04 | P0（安全） | **防火墙行为不透明且不可精确回滚**：`install-host-gateway.sh`/`install-s3-ui.sh` 直接执行 `ufw allow`，没有记录；卸载无法精确删自己新增的规则；`install-agent.sh` 还残留 `--enable-ufw` 参数（虽未使用，容易被误用） | 原 `install-host-gateway.sh:147-161`、`install-s3-ui.sh:197-205`、`install-agent.sh:29/48` | 1) lib 新增 `ufw_allow_once`：默认不碰 ufw；仅显式 `--apply-ufw` 且 ufw active 时执行 `ufw allow from <src> to any port <port> proto tcp`；原系统已有规则识别为 existing 不改不记录；真正新增的规则记录到 `/etc/monitoring-phase1/ufw-rules.list`；2) `--enable-ufw` 改为直接拒绝；3) `--cleanup-old-ufw` 严格校验旧监控清单格式（仅允许删旧 9100 `allow/deny ... port 9100` 行）；4) 全脚本禁止 `ufw enable/disable/reset/default`，不改原 iptables/nft；5) 卸载脚本只删记录文件中格式合法的规则，无记录文件时完全不碰 ufw |

## 2. 自旋中自查发现并修复的问题

| 编号 | 发现 | 修复 |
|---|---|---|
| S-01 | 卸载脚本 `--keep-certs` 误留 `/etc/monitoring-openresty`（含 htpasswd/routes），与文档“仅保留证书”不一致 | 改为仅保留 `/etc/monitoring-tls`、`/opt/monitoring/tls`；`/etc/monitoring-openresty` 始终清理 |
| S-02 | 卸载脚本删除 OpenResty 配置后若 reload 失败直接退出，可能处于“文件已删但进程未重载”的半卸载状态 | reload 失败自动从卸载备份恢复刚删的配置文件并报错退出；`openresty -t` 失败同样恢复 |
| S-03 | 卸载前没有备份阶段一配置/证书/unit，破坏性操作不可回溯 | 删除前尽力备份配置/证书/systemd unit 到 `/var/backups/monitoring-phase1/uninstall-<ts>/`（600）；缺 tar 仅 WARN 并继续（提醒用户安装 tar） |
| S-04 | 探活脚本原先把可选 `logger` 也做成强制依赖，最小系统会误阻断探活 | `logger` 改为可选 WARN；`curl`/`openssl`/`date` 缺失仍明确报错提示用户安装 |
| S-05 | `ufw_allow_once` 未校验来源/端口参数 | 增加 IPv4/CIDR 与端口范围校验后才执行 ufw/写记录 |
| S-06 | `install-s3-ui.sh` 无 docker 时无法停旧 nginx，但没有明确提醒 | 增加 WARN：请用户/运维预装 Docker 或手工先停旧 `monitoring-nginx` |
| S-07 | `docs/06` 示例仍传未实现的 `--server3-ip`；`docs/07` FT-P1-01 未含卸载脚本；入口文档验收仍写 FT-P1-01~30；README 目录树缺卸载脚本 | 全部修正：docs/06 移除参数并说明自动检查边界；docs/07 增加 FT-P1-31 卸载验证与记录行、通过标准改 01~31；入口改 01~31；README 补 `uninstall/` |
| S-08 | 卸载脚本启用 `--keep-ufw-rules` 时状态目录可能残留空目录 | 仅在非 keep 且目录为空时删除 `/etc/monitoring-phase1` |
| S-09 | `install.sh` 使用 `ss`/`curl` 但前置检查未提醒缺失 | 增加 `ss`/`curl`/`openssl` 缺失提示；`install.sh` 对 ufw 只读检查并明确“不修改原系统 ufw” |

## 3. 独立安全审计（最终状态）

### 3.1 防火墙操作审计

- 扫描 `deploy/**/*.sh` 所有非注释 ufw 命令，最终仅存在：
  - `ufw status`（只读）；
  - `ufw allow from <源> to any port <端口> proto tcp`（仅 `ufw_allow_once`，且需显式 `--apply-ufw` + ufw active + 新规则才执行）；
  - `ufw --force delete <已记录规则>`（仅 `install-agent.sh --cleanup-old-ufw` 删旧监控 9100 规则、`uninstall-phase1.sh` 删阶段一记录的规则；均先做格式校验）。
- **未出现** `ufw enable`、`ufw disable`、`ufw reset`、`ufw default`、`ufw reload` 的实际执行命令；未出现 `iptables -F/-X/--flush` 或 `nft flush`。
- 原系统已有的相同 allow 规则不会被记录/不会被卸载删除；ufw 未启用/未安装时不写规则、不安装 ufw。
- 结论：**满足“不能影响原系统 ufw 功能、不能修改原系统防火墙功能”的要求**（默认不碰；仅显式可选添加监控专用 allow 并精确记录；卸载只回退自己新增的规则）。

### 3.2 软件安装责任审计

- 用户/运维预装：宿主机 OpenResty、Docker + Compose、curl/openssl/tar/ufw/systemd/cron/iproute2 等系统工具；
- 脚本自动安装：仅 node_exporter（`install-agent.sh`）；证书/配置/容器镜像由脚本生成/拉取；
- 所有脚本在缺失必需软件时都给出“请先安装/本脚本不会自动安装”的明确提示（OpenResty、Docker/Compose、系统工具）。
- 结论：**责任边界清晰，缺少软件有提示**。

### 3.3 卸载功能审计

- `deploy/uninstall/uninstall-phase1.sh` 可执行、支持 dry-run；操作范围限定为阶段一：
  - 只删记录过的 ufw 规则；
  - 只删 `monitoring-9443.conf` / `monitoring-s3-ui-9091.conf`（备份 + `openresty -t` + reload 失败回滚）；
  - 只对监控 compose 项目 `down`（不 `-v`）、只删 exact 名 `monitoring-nginx`；
  - node_exporter unit/二进制 + 证书到期 cron；
  - 阶段一配置/证书（可 `--keep-certs`；数据默认保留，`--purge-data` 才删）；
  - 不删除 `/var/backups/monitoring-phase1`，并生成卸载前备份。
- 不自动卸载用户预装的 OpenResty 软件本身（只删阶段一配置文件）；nginx 回滚仍按 `docs/06/07` 的备份恢复流程（独立于卸载）。

## 4. 自验结果（最终）

| 验证 | 结果 |
|---|---|
| 全部 `deploy/**/*.sh`（15 个）`bash -n` | **PASS（0 失败）** |
| 7 个 YAML（compose/prometheus/alerts/alertmanager/blackbox/grafana provisioning）解析 | **PASS** |
| 模板 dry-run（server1/2/3 gateway + S3 UI） | **PASS**（监听/allow/mTLS/相对导航链接正常） |
| 卸载脚本 `--dry-run` | **PASS**（rc=0；无记录文件时明确“完全不修改 ufw”；不改文件/容器） |
| 缺少 OpenResty 时执行 `install-host-gateway.sh` | **PASS**：退出码 1，输出明确“不会自动安装软件，请先安装固定版本……” |
| `install-agent.sh --enable-ufw` | **PASS**：被明确拒绝（退出码 1），不修改 ufw 开关 |
| ufw 助手 stub 测试（本地） | **PASS**：新增规则写入记录；重复规则只记一条；原系统已有规则（Skipping adding existing rule）**不记录**（卸载不会误删） |
| 防火墙危险命令扫描 | **PASS**：无 enable/disable/reset/default/reload/iptables flush/nft flush 实际命令 |
| 文档链接检查（20 个 md 文件） | **PASS（无断链）** |

## 5. 残留风险与现场待验证

1. 三台生产主机尚未执行现场验收；**阶段一仍 NO-GO**，需按 `docs/07`（含新增 FT-P1-31 卸载验证）留档。
2. 真实 ufw/OpenResty/systemd/docker 环境下的 `--apply-ufw` 新增/卸载删除、OpenResty reload 失败回滚未在目标机实测；本轮仅本地 dry-run + stub 单测 + 静态检查。
3. 卸载脚本不会删除用户预装的 OpenResty 软件本身；若现场要求“连 OpenResty 一起卸”，需另按运维软件管理流程处理。
4. SERVER3 原 nginx 容器的恢复仍走 `docs/06/07` 备份回滚流程；卸载脚本不自动恢复旧 nginx（避免在未确认时把旧架构拉回来）。
5. `prod.env.example` 中命令注释中的 `docker network inspect` 等依赖现场已有网络/容器；首次安装前网络未创建时按 compose 定义值。

## 6. 自旋结论

- **独立复核 + 安全审计 + 自验 + 修复自旋完成：文档/脚本层面 PASS**；
- 满足：软件安装责任写入文档、缺软件有明确提示、具备卸载功能、所有脚本不改原系统防火墙功能（默认不碰，可选仅追加并记录，卸载只删自己新增）；
- **生产仍 NO-GO**，待 `docs/07` 现场验收（含卸载）通过后转 GO。

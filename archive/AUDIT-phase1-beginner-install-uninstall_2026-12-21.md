# 独立复核与安全审计 · 小白版文档（流程图+时序图）、傻瓜式安装/卸载脚本、不静默处理

| 项 | 值 |
|---|---|
| 日期 | 2026-12-21 |
| 范围 | 本轮"重新整理"：`README.md`、`docs/小白安装卸载指南.md`、`docs/diagrams/*`、根目录 `install.sh` / `uninstall.sh`、`deploy/uninstall/uninstall-phase1.sh` 及本轮修改过的 `deploy/**` 脚本与文档 |
| 用户要求 | 文档非专业人也能看懂（有流程图 + 时序图）；只有安装和卸载两条命令；傻瓜式执行；**不能静默处理**；自旋修复 = 独立 AI 复核 + 独立 AI 审计 + 确认 + 修复 |
| 审计方式 | 两路独立子代理只读复核/审计（互不共享结论）→ 主代理逐条核对确认 → 修复 → 本地复验（bash -n / Mermaid 渲染 / 链接检查 / WSL 沙箱实测） |
| 最终结论 | **文档/脚本层面 PASS（自旋通过）；生产仍 NO-GO（待按 docs/07 现场验收留档）** |

---

## 1. 独立复核发现（复核子代理）→ 确认 → 修复

| 编号 | 级别 | 发现（含位置） | 确认 | 修复 |
|---|---|---|---|---|
| R-01 | P0 | `install.sh` SERVER3 证书 SAN 校验必失败：证书机按 `--san-ip $DOCKER_GW_IP` 签发，`role_server3` 却用 `$SERVER3_IP` 校验 | 属实 | `role_server3` 改为 `install_certs server3 "$DOCKER_GW_IP"`（`install.sh:1016`）；错误提示明确为"$role 需要的 SAN IP" |
| R-02 | P0 | `deploy/server3-monitor/install.sh` `setup_htpasswd` 直接写 `$TARGET/nginx/.htpasswd`，但仓库已无 `nginx/` 目录 → 全新机/卸载后重装必崩 | 属实 | 写入前 `mkdir -p "$(dirname "$f")"`（`deploy/server3-monitor/install.sh:274`） |
| R-03 | P1 | 仓库 `prometheus.yml` 出厂带 `<RDS_HOST>:<RDS_PORT>` 占位符，全新 SERVER3 第一次跑必硬停，小白指南未提 | 属实 | `install.sh` 新增 `resolve_prometheus_placeholders`（`install.sh:861`），在 SERVER3 步骤 3 交互询问 RDS 地址（优先沿用现有配置里的值）与对外域名，写入并备份；小白指南第 2 步与 FAQ 同步补充 |
| R-04 | P1 | 卸载不清理 `install.sh` 在 SERVER2 可能创建的探活脚本/cron/钉钉配置，且提示语误称"阶段一之前就存在" | 属实 | `install.sh` 新增 `record_created`（`install.sh:30`）记录阶段一创建的文件（`/etc/cron.d/monitoring-probe`、`/usr/local/sbin/probe-monitoring.sh`、`/etc/monitoring-probe/dingtalk`）；覆盖原有探活脚本前先备份到 `/var/backups/monitoring-phase1/`；`uninstall-phase1.sh:358-390` 只清理清单内文件，原有组件不动；`uninstall.sh` 提示语与小白指南表格同步修正 |
| R-05 | P1 | README/指南称 `install.sh` 会询问并写入 Grafana 密码/钉钉 webhook，但实际从不询问，要用户手工 `vi .env` | 属实 | `install.sh` 新增 `ensure_base_env_credentials`（`install.sh:927`），在首次基础安装前交互收集三项凭据（输入不回显）并写入 `/opt/monitoring/.env`（`set_env_value`，`install.sh:44`）；文档与实现一致 |
| R-06 | P1 | 指南第 5 步称"重新运行不会重新装东西"，但实际会重跑 9091 入口安装并重建网络（10~30 秒中断） | 属实 | `install.sh` 新增 `already_installed`（`install.sh:644`）：SERVER1/2/3 再次运行默认询问"只做自检（不改动任何配置）？[Y/n]"，选是只跑自检（`install.sh:981-984`）；指南第 5 步同步改为"只做检查，不重装不重启容器" |
| R-07 | P1 | 向导允许输入非默认 IP，但 prometheus targets / 探活默认地址 / 自检硬编码默认 IP，可能静默错配 | 属实（部分） | SERVER3 安装 prometheus.yml 时按 prod.env 渲染 IP（`install.sh:1075-1085`，先占位再替换避免互换覆盖）；探活 cron 写入 `SERVER3_IP=...`（`install.sh:582`）、SERVER2 自检传 `SERVER3_IP`；`prepare_env_file` 对非默认 IP 给出明确说明并要求确认；最终自检（只做自检模式）node 目标必须 3/3 否则失败（`self_check_server3 1`）。残留：`server3-monitor/install.sh` 的 IP 提示为提示性检查，已在向导提示中说明 |
| R-08 | P2 | `docs/00` 指向不存在的本轮审计文件（断链） | 属实 | 补建本文件并登记 `archive/README.md` |
| R-09 | P2 | FAQ 引用的 ufw 提示语与脚本实际输出不一致 | 属实 | 指南 FAQ 改为实际提示语"检测到 ufw 未安装或未启用 / ufw 未启用（inactive）" |
| R-10 | P2 | `--role` 缺值时 `shift 2` 在 `set -e` 下静默退出 | 属实 | `install.sh` 与 `uninstall-phase1.sh` 所有带值参数加 `[[ $# -ge 2 ]] \|\| die "缺少取值"` |
| R-11 | P2 | 证书包解压目录在 `die` 时残留 `/tmp` | 属实 | `install.sh` 设 `TMPD` + `trap ... EXIT` 清理（`install.sh:25,281`）；成功路径清空 |
| R-12 | P2 | SERVER3 自检无等待 Prometheus 就绪，刚 `compose up` 后可能误判 0/4 | 属实 | 自检先轮询 `/-/ready`（最多 30s），自身 UP 与（严格模式下）node UP 各重试最多 20s（`install.sh:748` 起） |
| R-13 | P2 | 硬编码 `/opt/monitoring/tls`，未用 `PROMETHEUS_TLS_DIR` | 属实 | `install.sh` 统一用 `PROM_TLS_DIR`（`install.sh:24,157`） |
| R-14 | P2 | `probe-monitoring.sh --dry-run` 仍写状态文件并累加失败次数 | 属实 | dry-run 改为只读探测：不读/写状态文件、不发钉钉（`deploy/server2-external-probe/probe-monitoring.sh` main） |
| R-15 | P2 | `server3-monitor/install.sh` 提示语引导用户手工跑 `docs/阶段一-实施入口.md` / `install-s3-ui.sh`，与"两条命令"冲突 | 属实 | 改为"9091 入口会在后续安装步骤（install-s3-ui.sh）中由 OpenResty 接管，无需手工操作" |
| R-16 | P2 | `docs/02` 卸载入口仍只写底层脚本 | 属实 | 更新为日常 `sudo bash uninstall.sh` + 底层 dry-run 说明 |
| R-17 | P2 | 证书机若 IP 恰等于某台服务器，默认 y 可能选错角色 | 属实 | 小白指南第 1 步补充提示：若在服务器上做证书机，回答 `n` 再选 `1` |
| R-18 | P2 | `uninstall.sh` 调内层脚本失败时没有自身 `[失败]` 提示 | 属实 | dry-run / 实际执行两处加 `\|\| die "..."` |

---

## 2. 独立安全审计发现（审计子代理）→ 确认 → 修复

| 编号 | 级别 | 发现（含位置） | 确认 | 修复 |
|---|---|---|---|---|
| F-01 | P1 | `uninstall-phase1.sh` 备份 `node_exporter.service` / ufw 记录失败后仍 warn 继续并删除，与"备份失败中止"承诺冲突 | 属实 | 两处改为 `die "备份 ... 失败；已中止卸载，未删除任何东西"`（`uninstall-phase1.sh:175-187` 区间） |
| F-02 | P1 | 删除 `/etc/monitoring-openresty`（htpasswd/routes）前未备份 | 属实 | 步骤 1 增加备份 `monitoring-openresty.tar.gz`（600，失败即中止）；`uninstall-phase1.sh:189-195` |
| F-03 | P2 | 卸载 ufw 缺失 / 删除失败时 warn 后继续 | 属实 | ufw 命令不存在但有记录文件 → `die`（`uninstall-phase1.sh:210`）；删除失败：`not found/non-existent/Could not delete` 视为已不存在（显式 log），其它错误 → `die`（`uninstall-phase1.sh:225-231`） |
| F-04 | P2 | 卸载规则校验只验格式不验端口；被跳过的非法行仍随记录文件删除 | 属实 | 端口限定为监控端口 `${HTTPS_PORT}\|${UI_PORT}`（读 prod.env，缺省 9443/9091）；有被跳过行时保留记录文件并告警（`uninstall-phase1.sh:204-239`） |
| F-05 | P2 | `install-agent.sh --cleanup-old-ufw` 删除旧规则失败 warn 后继续并删清单 | 属实 | 区分"已不存在"与真实错误（真实错误 `die` 并保留清单）；有被跳过行时保留清单（`install-agent.sh:244-278`）；有清单但无 ufw → `die` |
| F-06 | P2 | `install-host-gateway.sh` / `install-s3-ui.sh` 回滚失败只 warn，但 die 文案仍称"已恢复原配置" | 属实 | 两脚本改为 `restore_target` 返回状态 + `rollback_and_die` 按真实结果输出；回滚失败明确报"回滚失败：请手工检查/处理（备份路径）"（`install-host-gateway.sh:135-172`、`install-s3-ui.sh:157-217`） |
| F-07 | P2 | `server3-monitor/install.sh --dry-run` 仍对已有 `.env` 执行 `chmod`、写固定 `/tmp` 文件 | 属实 | chmod 加 `DRY_RUN=0` 条件；compose 校验输出改用 `mktemp` 并清理（`deploy/server3-monitor/install.sh:125-132,200-201`） |
| F-08 | P2 | 安全基线 #1（admin API 关闭）失败只 warn | 属实 | 改为 `die` 并给出修复提示（`deploy/server3-monitor/install.sh:339`） |
| F-09 | P2 | 口令进 `openssl passwd` argv；敏感文件先落盘后 chmod；webhook 输入回显 | 属实 | 改用 `printf '%s\n' "$pass" \| openssl passwd -apr1 -stdin`；写敏感文件前 `umask 077`（.env / dingtalk config / secrets / htpasswd）；webhook 输入改 `read -rs`（`server3-monitor/install.sh:192-277`、`install.sh` 探活与基础凭据输入） |
| F-10 | P2 | 从 `/tmp` 读证书包未校验属主/符号链接，且 die 时解压目录残留 | 属实 | 校验非符号链接、普通文件、属主 root；权限非 600 时告警并自动收紧为 600；`trap` 清理解压目录（`install.sh:262-283`） |
| F-11 | P2 | root 向 `/tmp` 固定文件名重定向（符号链接攻击面） | 属实 | 本轮修改的脚本全部改 `mktemp`（install.sh、install-host-gateway、install-s3-ui、uninstall-phase1、init-ca、issue-server、issue-client、server3-monitor/install.sh、install-agent 下载目录） |
| F-12 | P2 | `docs/00` 断链 | 属实 | 补建本文件（同 R-08） |
| F-13 | P2 | 卸载未清理阶段一创建的探活组件，提示语与实际不符 | 属实 | 同 R-04 |
| F-14 | P2 | `install-s3-ui.sh` 的 `s3-nginx-*` 备份目录默认 755，含 htpasswd 副本 | 属实 | 改为 `umask 077` 创建 + `chmod 700` + `chmod -R go-rwx`（`deploy/openresty/install-s3-ui.sh:73-85`） |
| F-15 | P2 | 历史审计/文档表述与现脚本冲突（缺 tar / 缺 docker 改 die；docs/06 "0600?"；卸载流程图数据表述） | 属实 | 旧审计文件顶部加历史说明；`docs/06` 清理"0600?"；`04-uninstall-flow.mmd` 改为"数据默认保留（可选删除）"并重新渲染 PNG |
| F-16 | P2 | `.gitignore` 仅忽略根 `/out/`，无通用私钥规则 | 属实 | 改为 `out/`（任意位置）+ `*.key` + `*.pem` |
| F-17 | P2 | 卸载中 `openresty` 不存在只 warn；`systemctl` 不存在静默跳过 `daemon-reload` | 属实 | `systemctl` 不存在改为显式 log；`openresty` 不存在改为明确 log（说明本机无 OpenResty 则无需 reload）——属"本机未装该软件"的合理分支，已明确输出 |

**审计通过项（无需修改）**：防火墙边界（无 enable/disable/reset/default；`--apply-ufw` 失败全部 die；卸载无记录文件不碰 ufw）；凭据/私钥权限（CA 700/600、私钥 600、证书包 600、`/out/` 已忽略）；幂等与重复执行；`docs/02`、`docs/06`、`deploy/README` 与脚本的 ufw 边界表述一致。

---

## 3. 修复后本地复验

| 验证 | 结果 |
|---|---|
| 全部脚本 `bash -n`（install.sh、uninstall.sh、deploy/**/*.sh 共 15 个） | **PASS** |
| Mermaid 5 张图重新渲染（01 架构 / 02 安装流程 / 03 安装时序 / 04 卸载流程 / 05 卸载时序） | **PASS**（PNG 与 .mmd 一致） |
| Markdown 相对链接检查（除本文件创建前的一次预期断链外） | **PASS**（本文件创建后无断链） |
| WSL 沙箱实测：`install.sh --role ca`（生成 CA + 4 张证书 + 3 个证书包，权限 600） | **PASS** |
| WSL 沙箱实测：`install_certs` server1 / server3（含 prometheus 客户端证书）、证书包 CN 不匹配被拒、cron 写入与证书到期指标生成、`self_check_server12`（桩命令） | **PASS** |
| WSL 沙箱实测：`resolve_prometheus_placeholders`（占位符替换 + 备份）、`ensure_base_env_credentials`（.env 写入且 600） | **PASS** |
| WSL 沙箱实测：`deploy/uninstall/uninstall-phase1.sh --dry-run`（只打印计划、不改动） | **PASS** |
| `openssl passwd -apr1 -stdin` 可用性验证 | **PASS** |

---

## 4. 残余风险与现场待验证

1. **生产仍 NO-GO**：本轮仅完成文档/脚本层面与 WSL 沙箱验证；真实 OpenResty、Docker、systemd、ufw、`scp` 跨机复制、真实钉钉 webhook 需按 `docs/07` 现场验收留档。
2. `install.sh` 的 SERVER3 流程（`install-s3-ui.sh` / `install-host-gateway.sh` / `docker compose` / `install-agent.sh` 下载 node_exporter）依赖真实环境，沙箱未做整机端到端实跑。
3. 非默认 IP 场景：`prometheus.yml` 采集目标与探活地址已自动渲染；`deploy/server3-monitor/install.sh` 的"本机 IP 不是 192.168.1.3"提示与 `verify.sh` 默认值仍按默认 IP 写（仅提示性，不影响功能），已在向导中提示。
4. 卸载只清理 `created-by-phase1.list` 中记录的探活组件；**旧版本安装**（无该清单）的机器卸载时不会删除探活组件（会显式提示）。
5. `check-security.sh` 等非安装/卸载路径脚本的 `/tmp` 固定文件名未在本轮改造范围内（不在 install/uninstall 调用链）。

---

## 5. 修复后独立复核（第二轮，独立子代理）

对第一轮修复做只读复核：9 项检查中 8 项完全通过、1 项通过但有措辞瑕疵；**未发现 P0**；另提出 7 个 P2/P3 小项，已确认并修复：

| 编号 | 级别 | 发现（位置） | 修复 |
|---|---|---|---|
| N-1 | P2 | `set_env_value` 在 `.env` 缺少该 KEY 行时不会追加，但后续仍打印"已写入" | awk 增加 `END{if(!hit) print k"="v}`（`install.sh:44-51`） |
| N-2 | P2 | 对外域名只校验 `^https?://`，含 `\|`/`&` 会破坏 sed | 收紧为 `^https?://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~/-]*)?$`（`install.sh` resolve_prometheus_placeholders） |
| N-3 | P3 | `install-host-gateway.sh` / `install-s3-ui.sh` 第二个 `trap` 覆盖第一个，渲染用 `$TMP` 不清理 | 合并为单个 `trap 'rm -f "${TMP:-}" "${T_OUT:-}" "${T_T:-}"' EXIT` |
| N-4 | P3 | 网关不一致提示只让改 `prod.env`，未提 `docker-compose.yml` ipam 硬编码 | 提示改为同时修改 `docker-compose.yml` 的 ipam subnet/gateway 与 prod.env |
| N-5 | P3 | FAQ 称"脚本会打印要放行的规则"，`ask_ufw` 实际未打印 | `ask_ufw` 新增 `print_manual_ufw_rules`（按角色打印 9443/9091 放行规则），调用处传角色 |
| N-6 | P3 | SERVER2 的 `already_installed` 未含探活脚本，上次探活步骤失败后重跑会直接自检失败 | SERVER2 分支增加 `&& -f /usr/local/sbin/probe-monitoring.sh` |
| N-7 | P3 | `check-security.sh` 仍用固定 `/tmp/check-openresty-t.out` | 改为 `mktemp "$TMP_DIR/..."`（随 `TMP_DIR` 清理） |

说明：`/etc/cron.d/monitoring-cert-expiry` 是阶段一专用文件名，卸载时无条件删除（与旧版行为一致，删除动作会打印），保持现状。

---

## 6. 自旋结论

- 第一轮独立复核（R-01~R-18）与独立安全审计（F-01~F-17）发现均已逐条确认；P0/P1 全部修复，P2 全部修复或说明为合理分支；
- 第二轮独立复核确认修复真实落地、无 P0；其提出的 7 个 P2/P3 小项已全部修复；
- 文档达到"非专业人可读 + 流程图 + 时序图"；用户入口仅 `install.sh`（安装）/ `uninstall.sh`（卸载）两条命令；安装/卸载全程显式输出、失败/跳过停下或询问，不静默处理；
- 文档/脚本层面 **PASS**；生产三台服务器仍 **NO-GO**，待按 `docs/07` 现场验收留档后转 GO。

---

## 7. 现场试跑反馈（SERVER3 首次安装）与修复（同日追加）

现场在 SERVER3 执行 `install.sh` 时进入 `deploy/server3-monitor/install.sh` 的 `--- 1/7 前置检查 ---` 后失败，反馈 3 个问题；逐条确认与修复如下：

| 编号 | 现象 | 根因（确认） | 修复 |
|---|---|---|---|
| E-1 | 只识别到公网 IP，被当成内网 IP 192.168.1.3 比较，误报"本机 IP 不是 192.168.1.3" | `deploy/server3-monitor/install.sh:88-91` 原用 `hostname -I \| awk '{print $1}'` 取第一个 IP（云主机常为公网 IP）并硬编码比较 192.168.1.3 | 读取 `deploy/inventory/prod.env` 的 `SERVER3_IP`（缺省 192.168.1.3）；改用 `ip -4 -o addr show scope global` 取本机全部 IPv4，判断是否包含 SERVER3_IP；`verify()` 的入口 URL 同步改用 `SERVER3_IP`；`docs/01` 同步 |
| E-2 | 提示 18080 被占用（`java` 监听 `192.168.1.3:18080`），问如何换新端口 | ① `docker-compose.yml` cadvisor 原发布 `127.0.0.1:18080:8080`，但 cAdvisor 只由 Prometheus 走 Docker 网络 `cadvisor:8080` 抓取，宿主机端口无用途；② 基础脚本端口检查 `grep ':(9091\|...\|18080\|...)\b'` 不区分监听地址，把 `192.168.1.3:18080`（Jenkins JVM）误判为与 `127.0.0.1:18080` 冲突 | 删除 cadvisor 的 `ports` 发布（不再占用宿主机 18080，无需换端口）；端口检查改为解析 `ss -lntp` 监听地址：只有 `127.0.0.1`/`0.0.0.0`/`[::]`/`*` 才算与 `127.0.0.1` 发布端口冲突；9091 仅通配地址告警（旧 nginx 容器）；不再检查 18080；`docs/01` 同步（如日后确需宿主机访问 cadvisor，可自行加 `127.0.0.1:<空闲端口>:8080`，如 18081） |
| E-3 | 已在向导里填了 RDS 地址，基础脚本仍报 `prometheus.yml 里的 <RDS_HOST>:<RDS_PORT> 还没替换` | `prometheus.yml:9` 注释里含字面量 `<RDS_HOST>/<RDS_PORT>`；`install.sh` 替换的是非注释目标行，但基础脚本 `grep -q '<RDS_HOST>'` 不排除注释，永远命中注释；`install.sh` 步骤 6 预检同样会命中 | 清理 `prometheus.yml:9` 注释中的字面占位符；基础脚本与 `install.sh` 的所有占位符 / `example.com` 检查改为只看非注释行（`grep -vE '^[[:space:]]*#'`）；`install.sh` 替换同时兼容 `<RDS_HOST>:<RDS_PORT>` 与单独出现的 `<RDS_HOST>` / `<RDS_PORT>`，替换后校验非注释行无残留否则 `die`；基础脚本报错文案改为推荐重跑 `sudo bash install.sh` 向导 |

**复验（WSL 沙箱）**：模拟"公网 IP + 192.168.1.3 + java 监听 192.168.1.3:18080"运行基础脚本 `check()` → IP 校验通过、无 18080 告警；模拟 `127.0.0.1:9090` 监听 → 正确告警；`resolve_prometheus_placeholders` 替换后基础脚本 `check()` 通过（无占位符残留）；全部脚本 `bash -n` 通过；`docker-compose.yml` YAML 校验通过且 cadvisor 无 `ports`。

---

## 8. 现场试跑反馈 2（SERVER3 启动镜像拉取失败）与修复（同日追加）

| 编号 | 现象 | 根因（确认） | 修复 |
|---|---|---|---|
| E-4 | `--- 6/7 启动 ---` `docker compose up -d` 失败：`manifest for prom/alertmanager:v0.27.1 not found: manifest unknown`；其余 5 个镜像显示 `Interrupted` / `No such image` | `prom/alertmanager:v0.27.1` 这个 tag 在 Docker Hub 上不存在（0.27 线只有 `v0.27.0`；另有 `v0.28.0`、`v0.28.1`）。并行拉取时 alertmanager 先失败，其余镜像被中断，导致 "No such image" 连锁报错。其余 5 个镜像 tag（prometheus:v2.53.1、grafana:11.1.4、blackbox-exporter:v0.25.0、webhook-dingtalk:v2.1.0、cadvisor:v0.49.1）均已通过 Docker Hub / GCR API 核对存在 | `docker-compose.yml` 的 alertmanager 镜像改为真实存在的 `prom/alertmanager:v0.27.0`（保持 0.27 线，最小变更）；`docs/生产监控安全架构设计 V1.0.md` 版本表同步改为 0.27.0；基础脚本 `start()` 失败时追加提示（区分镜像 tag 不存在 / 网络问题），不改变原有失败即停行为 |

**核对记录**：Docker Hub API 查询 `prom/alertmanager` tags（`name=v0.2`）返回 `v0.27.0 / v0.27.0-rc.0 / v0.28.0 / v0.28.0-rc.0 / v0.28.1`，无 `v0.27.1`；其余镜像 tag 查询均返回 OK；GCR `cadvisor/cadvisor` tags 含 `v0.49.1`、`v0.49.2`。

---

## 9. 现场试跑反馈 3（9091 自检 000 / 卸载 cp cannot stat / 容器未起仍跳过基础安装）与自旋修复（同日追加）

### 9.1 现场问题与修复

| 编号 | 现象 | 根因（确认） | 修复 |
|---|---|---|---|
| E-5 | 第 5/11 步 `install-s3-ui.sh` 报"管理入口自检失败：http://192.168.1.3:9091/grafana/ 返回 000（预期 401）" | ① `systemctl reload openresty` 只是发信号立即返回，master 异步加载新配置、打开 9091 端口；脚本 reload 后立刻单次 `curl -m 5`，撞上未就绪窗口得到 000（无等待/重试/监听校验）；② 若 master 异步 reload 失败，systemctl 仍返回 0，脚本还先打印"已接管"；③ 旧 `monitoring-nginx` 容器在自检前就被 `docker rm`，自检失败时回滚无法拉起旧容器；④ 回滚先 `docker start monitoring-nginx` 再恢复配置+reload，OpenResty 仍占着 9091 导致容器起不来 | `install-s3-ui.sh`：新增 `wait_ui_ready`（最多 30 次探测，每次 `curl -m 2`，非 000 才算就绪）、`print_ui_diagnostics`（`ss`/`openresty -T` 计数/`systemctl status`/error.log 末尾）、`openresty_reload_now`；自检 401 失败/超时先诊断再 `rollback_and_die`；`rollback_and_die` 改为**先恢复配置→`openresty -t`→reload（释放 9091）→再 `docker start monitoring-nginx` 并用 `docker ps` 复核 running**；`docker rm monitoring-nginx` 与"已接管"日志后置到自检通过之后。`install-host-gateway.sh` 同步加 `wait_gateway_ready`（`ss` 监听 + 有客户端证书时 mTLS `/healthz` 200；server1/2 的 403 视为就绪）、诊断与回滚后重 reload |
| E-6 | 卸载第 3/7 步报 `cp: cannot stat '/etc/openresty/conf.d/monitoring-s3-ui-9091.conf': No such file or directory`，提示"备份 OpenResty 配置失败（已中止卸载）"，安装不了也卸载不了 | 卸载脚本同时扫描 `--conf-dir`（`/usr/local/openresty/nginx/conf/conf.d`）与内置 `/etc/openresty/conf.d`，本机两者为同一目录/文件的符号链接别名；旧逻辑按字符串去重 → 同一真实文件被扫到两次；循环"备份一个→立刻删一个"，第一个删掉后第二个 `cp` 失败 → `die`，留下半卸载状态（文件已删、未 reload、4~7 步未执行） | `uninstall-phase1.sh` 第 3 步重写：按 `readlink -f` 真实路径去重（`SEEN_REAL`）；单独处理文件级符号链接（`OR_LINKS`，含悬空链接只删链接）；真实文件必须位于候选配置目录真实路径内（`CONF_ROOTS`/`path_in_conf_roots`，指向目录外的链接只删链接并告警）；**两阶段**先全部备份成功再统一删除；`restore_or_files` 支持回滚文件与非悬空链接；删除后 `openresty -t` + reload 校验（即使本次未删文件也 reload，清理上次残留的内存配置）；`systemctl` 不可用/inactive/失败时回退 `openresty -s reload`；`OR_TOUCHED=1` 失败回滚并 die、`OR_TOUCHED=0` 失败明确告警继续；`uninstall.sh` 传 `readlink -f` 真实目录并在手工输入分支回显真实路径+二次确认；`install.sh ensure_conf_dir` 同步显示真实路径提示 |
| E-7 | 上次基础安装失败（alertmanager tag）后容器未启动，但重跑 `install.sh` 第 3 步只凭 `.env` + `nginx/.htpasswd` 存在就"跳过基础安装"，导致容器没起就做 9091 | `install.sh` step 3 判据只看两个文件存在，不检查容器是否在运行 | 新增 `base_stack_running()`（`docker compose config --services` 计数与 `ps` 中 State=running 计数一致）；step 3 在文件存在但容器未全部运行时明确提示并重新运行基础安装，结束后再次校验；`already_installed server3` 追加 `&& base_stack_running`（容器停了不再走"只做自检"快路径）；role_server3 第 1 步增加 `docker info` 检查（Docker 服务未启动时给出准确报错） |

### 9.2 自旋修复：独立复核 + 独立安全审计（确认后修复）

两路独立只读子代理分别复核与安全审计；确认属实的问题已修复：

| 来源 | 级别 | 发现 | 确认/修复 |
|---|---|---|---|
| 复核 | P1 | `install-s3-ui.sh` 回滚顺序：先 `docker start monitoring-nginx` 再恢复配置+reload，9091 仍被 OpenResty 占用导致旧容器起不来且 `docker start` 返回 0 误报成功 | 已改为 restore→`openresty -t`→reload→`docker start`，并用 `docker ps` 复核 running；`docker rm` 后置到自检通过后 |
| 复核/审计 | P2/低 | `SEEN_LINK` 用原始路径做 key，目录别名下同一链接重复入队（仅计数虚高） | 键改为"真实目录+文件名" |
| 复核/审计 | P2/低 | bash ≤4.3 空数组展开在 `set -u` 下报 unbound variable | `OR_FILES`/`OR_LINKS`/`CONF_ROOTS` 所有遍历加长度判断，`path_in_conf_roots` 用 `${arr[@]+"${arr[@]}"}` |
| 复核/审计 | P2/低 | `systemctl list-unit-files \| grep -q` 在 pipefail 下可能 SIGPIPE 误判；`SERVICE_NAME` 未做字符白名单 | 改为先捕获输出再 here-string `grep`（三脚本）；参数解析处校验 `^[A-Za-z0-9_.@-]+$` |
| 复核 | P2 | 卸载 reload：systemd inactive 直接跳过（手工启动实例不处理）、`systemctl reload` 失败无回退、`openresty` 命令缺失时 `OR_TOUCHED=1` 仅 log | 新增 `openresty_reload_any`（inactive/失败回退 `openresty -s reload`）；`OR_TOUCHED=1` 且缺 openresty 改 `warn` |
| 审计 | 低 | reload 失败回滚后未再 `-t`/reload，与安装侧不一致 | 回滚后若 `openresty -t` 通过再尝试 reload，die 文案写明内存状态 |
| 复核 | P2 | `wait_gateway_ready` 的 `ss` 管道 SIGPIPE、未检查 `ss` 存在、缺 curl/证书降级无提示、server1/2 的 403 场景 | 捕获 `ss` 输出；缺 `ss` 时降级 curl；`ss` 与 `curl` 都没有则回滚报错；缺 curl/证书时首次 `warn`；server1/2 的 403 视为就绪 |
| 复核 | P2 | `already_installed server3` 不看容器状态，容器停了默认走"只做自检"→ 自检失败循环；`base_stack_running` 在 docker 不可用时归因错误 | 追加 `&& base_stack_running`；role_server3 第 1 步加 `docker info` 检查 |
| 复核 | P2 | 文档 FAQ 写"等待 30 秒"，实际最长约 30 次探测（每次最多 2 秒） | FAQ 文案已改为"最多约 30 次探测，每次最多 2 秒" |
| 审计 | 低 | `readlink -f` 失败时回退未规范化，双侧同时回退时前缀校验失效 | 改为失败闭合（`warn` + 跳过，不加入信任根/不删除） |
| 审计 | 低 | 卸载向导手工输入 conf 目录未回显真实路径/二次确认；卸载日志未打印配置根 | 手工输入分支加 `readlink -f` 回显 + 确认；卸载日志打印各配置根真实路径 |
| 审计 | 低 | 回滚不重建"原本悬空"的链接且无说明 | 回滚时明确 log "原本悬空的符号链接不回滚（属于待清理残留）" |
| 审计 | 低 | 备份目录按秒命名，同秒重跑覆盖旧备份 | 目录已存在时追加 `-2/-3...` 后缀 |
| 审计 | 低 | `confirm` 在 `read` EOF 时按默认 `y` 继续 | `install.sh` / `uninstall.sh` 的 `confirm` 读失败（EOF）直接返回 1 |
| 审计 | 提示 | `ensure_conf_dir` 否定后重新输入目录不再回显真实路径/确认 | 改为循环体，每次输入都回显真实路径并确认 |
| 审计 | 提示 | 诊断输出可能含 error.log 中的用户名/内网 IP（不含口令/密钥） | 记录为可接受（诊断仅输出末 15 行，不含口令/私钥；提示不要外传日志） |

审计通过项：符号链接越界保护（`path_in_conf_roots` 前缀匹配要求根后紧跟 `/`，指向 `/etc/passwd` 等目录外目标只删链接不删目标）、两阶段备份删除、`base_stack_running` 失败闭合、`install-s3-ui.sh` 旧容器删除后置与回滚后重 reload、备份目录 700 与 mktemp/trap、诊断不泄露密钥。

### 9.3 复验（WSL 沙箱）

- 卸载 T1 目录别名（`/etc/openresty/conf.d -> /usr/local/.../conf.d`）：真实文件只备份+删除一次、无 `cp: cannot stat`、reload 执行、备份存在 —— PASS
- 卸载 T2 文件级符号链接（真实文件 + 别名链接）：真实文件与链接均删除、备份存在 —— PASS
- 卸载 T3 仅悬空符号链接：链接被删、reload 执行 —— PASS
- 卸载 T4 无配置文件但 OpenResty 在跑：跳过删除、仍执行 reload —— PASS
- 卸载 T8 符号链接指向配置目录外文件：只删链接、目标文件保留、告警输出 —— PASS
- 安装 T5 `install-s3-ui.sh`：前 3 次 curl 返回 000 后返回 401 → 等待重试后自检通过 —— PASS
- 安装 T6 `install-host-gateway.sh`：监听+`/healthz` 200 后才打印"已安装并生效" —— PASS
- 安装 T9 `install-s3-ui.sh` 自检 500 回滚：先恢复配置并 reload、再 `docker start`、未 `docker rm` —— PASS
- T7 `base_stack_running`：全部 running → true；1 个 exited → false —— PASS
- 全部修改脚本 `bash -n` 通过 —— PASS

### 9.4 结论更新

- 本轮三个现场问题的根因均已修复并经沙箱验证；独立复核 + 独立安全审计确认无 P0/P1 遗留（复核提出的 P1 回滚顺序已修复），低/提示级项已修复或记录为可接受；
- 文档/脚本层面 PASS；生产仍 **NO-GO**，需按 `docs/07` 现场验收留档。

---

## 10. 现场试跑反馈 4（prometheus 容器挂载 EROFS + 钉钉 webhook 配置缺陷）与自旋修复（同日追加）

### 10.1 现场问题与修复

| 编号 | 现象 | 根因（确认） | 修复 |
|---|---|---|---|
| E-8 | `docker compose up -d` 时 prometheus 容器创建失败：`error mounting "/opt/monitoring/tls" to rootfs at "/etc/prometheus/tls": ... mkdirat .../merged/etc/prometheus/tls: read-only file system` | compose 里 `./prometheus:/etc/prometheus:ro` 是只读挂载，`./tls:/etc/prometheus/tls:ro` 挂在它下面；runc 需要在该只读挂载内创建挂载点 `tls`（宿主机 `./prometheus` 下没有 `tls` 目录）→ mkdirat 返回 EROFS。属确定性必现问题（不依赖环境） | `docker-compose.yml`：TLS 挂载改为独立路径 `./tls:/etc/prometheus-tls:ro`（不再嵌套在只读挂载下）；`prometheus.yml` 的 `tls_config` 三个路径同步改为 `/etc/prometheus-tls/...`；`docs/03`、`docs/05` 同步；基础脚本 `check()` 增加"缺少 /opt/monitoring/tls 证书"告警 |
| E-9 | 核对钉钉告警链路（用户要求"镜像/组件自己核对完再写脚本和文档"）发现 3 个确定性缺陷（容器能起，但告警发送会失败或行为错误） | 已核对上游 `prometheus-webhook-dingtalk` **v2.1.0** 源码：① 内置模板定义的是 `default.title/content`、`legacy.*`、`ding.link.*`，**没有** `dingtalk.title/content`（原模板写错，发送告警时模板执行报错）；② 加签密钥只从配置 `secret:` 字段读取（`notifier/notification.go` 只判断 `target.Secret`），**不会**从 URL query 的 `secret=` 识别（原模板与 DINGTALK-SETUP 让把 `&secret=` 拼进 URL，勾了加签的机器人会返回 310000）；③ 原 `setup_env` 用 `sed -e "s|@DEFAULT@|$def|"` 替换 URL，URL 中的 `&` 会被 sed 当成"整段匹配"导致 URL 被破坏 | `config.yml.tpl`：模板名改为 `default.title/default.content`，新增 `secret:` 字段占位符，注释里不放占位符/不写会自伤的旧模板名；`deploy/server3-monitor/install.sh`：`get_env` 去 `\r`；新增 `split_webhook_secret`（两行输出，兼容旧写法 URL 内 `&secret=` 自动拆出）、`validate_dingtalk_url`（限定 https + 字符集 + 必须带 access_token）、`render_dingtalk_config`（用 ENVIRON 传给 awk 替换，凭据不进 argv）；`setup_env` 读取 `DINGTALK_SECRET_*`、校验 secret 字符集、非注释行检测旧配置（`dingtalk.title/content` 或 URL 内 `secret=`）并备份（600）后重新生成、已存在容器时自动 `docker compose restart webhook-dingtalk`、secret 为空时明确告警；`.env.example` 新增 `DINGTALK_SECRET_DEFAULT/P0`；根 `install.sh` `ensure_base_env_credentials` 增加可选 secret 交互与 URL 校验；`DINGTALK-SETUP.md`、`docs/小白安装卸载指南.md`、`alertmanager.yml` 注释同步 |

**镜像 tag 核对**（Docker Hub / GCR API）：`prom/prometheus:v2.53.1`、`prom/alertmanager:v0.27.0`、`grafana/grafana:11.1.4`、`timonwong/prometheus-webhook-dingtalk:v2.1.0`、`prom/blackbox-exporter:v0.25.0`、`gcr.io/cadvisor/cadvisor:v0.49.1` 均存在；其余 5 个镜像无嵌套只读挂载问题（grafana 的 `dashboards` 嵌套在 rw 挂载下，runc 可创建挂载点；cadvisor 挂载点互不为父子）。

### 10.2 自旋修复：独立复核 + 独立安全审计（确认后修复）

| 来源 | 级别 | 发现 | 确认/修复 |
|---|---|---|---|
| 复核 | P1 | 根 `install.sh` 命中"已有基础栈且容器全 running"跳过分支时，不检查旧 `dingtalk/config.yml`：旧模板/URL 内 secret 不会修复，告警仍挂且无提示 | step 3 跳过分支增加体检：非注释行命中 `dingtalk.title/content` 或 `url: ...?secret=` 时提示并重新运行基础安装重新生成 config.yml；"容器未全部运行"与"旧钉钉配置"两个重跑分支均先调用 `ensure_base_env_credentials`（补齐缺失的加签 secret，已有值不重复问） |
| 复核 | P1 | 文档写 `docker compose up -d webhook-dingtalk` 让新配置生效，但 spec 未变的容器不会重启；单独重跑基础安装脚本生成 config.yml 后也不会重启容器 | 基础脚本生成/重建 config.yml 后若容器已存在自动 `docker compose restart webhook-dingtalk`（失败告警）；`DINGTALK-SETUP.md` 改为 `docker compose restart webhook-dingtalk` 并注明 `up -d` 不会重启 |
| 复核 | P2 | 旧配置检测 `grep dingtalk\.(title\|content)` 会命中模板自带注释（条件恒真）→ 每次重跑都覆盖用户 config.yml、备份无限累积、提示语错误 | 检测改为只看非注释行（`grep -vE '^[[:space:]]*#'`）；模板注释不再写旧模板名 |
| 复核 | P2 | 模板注释里的 `@DEFAULT@/@P0@/@DEFAULT_SECRET@/@P0_SECRET@` 会被替换成真实 URL/secret 留在生成文件的注释中 | 模板注释不再含占位符；沙箱测试校验注释行无明文凭据 |
| 复核/审计 | P2 | 旧 config 备份用 `cp -a` 继承权限、`.gitignore` 未忽略 `config.yml.bak-*`，`--in-place` 时含凭据备份可能被提交 | 备份改 `umask 077` + `chmod 600`；`.gitignore` 增加 `**/dingtalk/config.yml.bak*`、`**/prometheus.yml.bak-*`、`**/.env.tmp.*` |
| 审计 | P2 | 新增的可选 secret 交互因 `.env.example` 已含空键、判据是"键是否存在"而永远跳过（静默） | 判据改为"值是否为空"（与必填项同口径），空值时提示输入（可回车留空） |
| 审计 | P3 | `sed` 替换把 webhook URL/secret 放进进程 argv，与"凭据不入命令行"不符 | 改用 `awk` + `ENVIRON` 渲染；提示文案改为"凭据不经 sed 等命令行参数" |
| 审计/复核 | P3 | URL 未校验（含 `\|` 会截断 `url\|secret` 打包、含 `"` 破坏 YAML）；`?secret=` 空值不拆；CRLF 的 `\r` 触发非法字符 | `split_webhook_secret` 改两行输出并支持空 secret；新增 `validate_dingtalk_url`（https、字符集、必须含 access_token）；`get_env` 与根脚本读取均 `tr -d '\r'`；沙箱测试覆盖边界 |
| 审计 | P3 | 根 `install.sh` 新增 secret 输入/必填循环 `read \|\| true`：EOF 时死循环或静默空值 | 所有交互 `read` 失败即 `die`（请在交互终端运行） |
| 审计 | P3 | 根脚本 `cp .env.example` 无 umask；`set_env_value` 的 mktemp 落在 /tmp 会复制 .env 全部内容 | `cp` 改 `umask 077`；`set_env_value` 的临时文件改在 `.env` 同目录（600） |
| 审计 | P3 | `DINGTALK-SETUP.md` 验收 grep 会打印明文凭据；探针凭据示例先 644 后 chmod；本地 curl 测试 secret/sign 进 argv | 验收改为 awk 只判非空；探针示例改 `install -d -m 700` + `umask 077`；本地测试加"仅可信机器、`set +o history`"提示 |
| 审计 | 信息 | `alertmanager.yml` 注释仍提 `--ding.profile`（旧做法） | 改为"与 dingtalk/config.yml 的 targets 键名一致" |
| 审计 | 信息 | `.env.example`/指南仍把 `&secret=` 作为可选写法 | 明确标注"不推荐，仅兼容旧配置；优先使用独立字段" |
| 审计 | 低（既有，非本轮引入） | `probe-monitoring.sh` 每次 cron 调 `openssl -hmac "$secret"` / `curl "$webhook..."`，secret 与 token 进 argv | 记录为后续整改项（本轮未改动探活脚本） |

### 10.3 复验（WSL 沙箱 + 上游核对）

> 说明：本机环境没有 Docker 守护进程（Windows/WSL 均无 `docker`，WSL 无外网），无法在本机真正 `docker compose up` 拉镜像起容器；本轮采用：① Docker Hub / GCR API 核对全部镜像 tag；② 拉取 `prometheus-webhook-dingtalk` v2.1.0 上游源码核对模板名/secret 行为；③ 编写静态校验器解析 compose/YAML/JSON 检查挂载嵌套、挂载源、镜像固定版本、TLS 路径一致、模板名合法；④ 沙箱实跑脚本函数。

- S1 静态校验：compose 全部服务挂载无"只读父挂载下嵌套挂载"、挂载源存在或为生成路径、镜像均固定版本；prometheus.yml TLS 路径与 compose 挂载目标一致；alerts/alertmanager/blackbox/grafana provisioning YAML 可解析；grafana dashboards JSON 合法；config.yml.tpl 占位符齐全、模板名在 v2.1.0 内置集合内、注释无占位符 —— PASS
- S2 独立 secret：config.yml 生成正确（URL 含 `&` 不损坏、secret 写入、权限 600、注释无明文凭据）—— PASS
- S3 URL 内 `&secret=` 自动拆出 + 旧 config 自动备份重建 —— PASS
- S4 已有合法 config.yml 保留不覆盖 —— PASS
- S4b `split_webhook_secret` 边界（`?secret=` 空值、`?secret=SEC&access_token=`、无 secret）—— PASS
- S6 根 `install.sh ensure_base_env_credentials`（含可选 secret 提示、写入、`.env` 600）—— PASS
- 全部修改脚本 `bash -n` —— PASS

### 10.4 结论更新

- 本轮 E-8（prometheus 挂载 EROFS，确定性必现）与 E-9（钉钉模板名/secret/sed 转义，确定性告警链缺陷）已修复；独立复核提出的 2 个 P1 与安全审计的 P2/P3 项已确认并修复；
- **残余风险**：本环境无 Docker，无法做真实 `docker compose up` 实测；请在 SERVER3 重跑安装后确认 6 个容器全部 running、`webhook-dingtalk` 日志无模板报错、测试告警能到群；
- 文档/脚本层面 PASS；生产仍 **NO-GO**，需按 `docs/07` 现场验收留档。

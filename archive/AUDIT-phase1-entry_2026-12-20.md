# 独立审计记录 · 阶段一实施入口文档

| 项 | 值 |
|---|---|
| 审计日期 | 2026-12-20 |
| 审计对象 | `docs/阶段一-实施入口.md`（v1.0，250 行） |
| 审计性质 | 独立复核 + 独立审计（只读核对入口文档与脚本/配置/验收计划的事实一致性） |
| 对照依据 | `deploy/openresty/*.sh`、`deploy/certs/*.sh`、`deploy/server1-2-agent/install-agent.sh`、`deploy/server2-external-probe/probe-monitoring.sh`、`deploy/server3-monitor/prometheus/prometheus.yml`、`deploy/server3-monitor/prometheus/alerts.yml`、`deploy/server3-monitor/docker-compose.yml`、`docs/07-阶段一验收测试计划.md` |
| 结论 | **首次审计不通过 → 已按审计修订 → 修订后复核通过（文档/脚本静态与命令一致性）；生产仍待按 docs/07 现场验收（NO-GO）**。详见 §5。 |

## 1. P0（按当前文档执行会直接失败/破坏回滚）

| 编号 | 问题 | 事实依据 | 建议修正 |
|---|---|---|---|
| P0-1 | **遗漏 SERVER3 的 node_exporter 改造步骤**。§4 只列 SERVER1/SERVER2；但阶段一要求三台 node_exporter 都只绑 `127.0.0.1:9100`，而 `prometheus.yml` 的 server3 target 是 `172.31.240.1:9443`，由 SERVER3 OpenResty 反代 `127.0.0.1:9100`。若 SERVER3 仍绑原 `192.168.1.3:9100`，server3 指标必失败 | 入口 §4（L133-152）只写 SERVER1/SERVER2；`prometheus.yml` node target `172.31.240.1:9443`；网关模板 `proxy_pass http://127.0.0.1:9100/metrics`；`install-agent.sh:3` 已说明支持 SERVER3 | 增加 SERVER3 步骤：在 SERVER3 执行 `install-agent.sh --bind-address 127.0.0.1 --cleanup-old-ufw`，确认 `curl 127.0.0.1:9100/metrics` 200；三台统一为同一流程 |
| P0-2 | **SERVER3 操作顺序错误：先覆盖 compose，再 `docker compose down` + `docker network rm`，但旧 `monitoring-nginx` 尚未删除**。新 compose 已移除 nginx 服务，`docker compose down` 不会删除旧 `monitoring-nginx` 孤儿容器，旧容器仍挂在旧 `monitoring` 网络 → `docker network rm monitoring` 失败（被 `|| true` 吞掉）→ `docker compose up -d` 可能因网络子网冲突/旧网络继续失败；并且 §3.1 已覆盖 `/opt/monitoring/docker-compose.yml`，使 `install-s3-ui.sh`（在 §3.4 才运行）备份到的是**新 compose 而非含 nginx 的旧 compose**，回滚失效 | 入口 §3.1 L97-100 先覆盖 compose；§3.2 L102-108 先 down/rm 网络；§3.4 L115-125 才运行 `install-s3-ui.sh`；`install-s3-ui.sh` L130-135 才删除 `monitoring-nginx`；脚本 L70-90 的 compose 备份此时已被覆盖 | 调整顺序：① 先真实备份旧 `/opt/monitoring`（至少 compose + nginx）；② 备份后先停/删旧 `monitoring-nginx`（或 `docker compose -f 备份旧compose down`）；③ 再覆盖新 compose/prometheus/alerts；④ `docker compose down --remove-orphans`，确认 `docker network rm monitoring` 真正成功后再 `up -d`；⑤ 最后运行 `install-s3-ui.sh`；回滚说明按旧 compose 备份恢复 |
| P0-3 | **证书分发命令不可在目标机直接执行**。§2 “分发到各机”代码块没有 `scp`/复制步骤，且示例固定使用 `/tmp/phase1-certs/server1/...` 与 `/root/monitoring-ca/ca.crt`；目标机上这些文件不存在，直接复制命令会失败或把 server1 证书装到其他机器 | 入口 L58-91：证书生成在 CA 机器，`/root/monitoring-ca`、`/tmp/phase1-certs` 均本地路径；无跨机复制命令；示例只有 server1 | 补充从 CA 机器复制到各机的命令（每台只放自己的 server 证书 + ca.crt；SERVER3 另放 prometheus 客户端证书到 `/opt/monitoring/tls`），目标机安装命令按主机变量区分 server1/2/3，并校验 SAN/CN |

## 2. P1（重要缺口/风险）

| 编号 | 问题 | 事实依据 | 建议修正 |
|---|---|---|---|
| P1-1 | **备份命令全部被注释掉**（L42-47），且备份 tar 清单不完整（缺 `.env`、`blackbox`、`dingtalk`、`secrets`、`grafana`） | 入口 L42-47 全部是 `#` 注释；现有 `deploy/server3-monitor/backup.sh` 才是完整备份脚本 | 把备份做成可执行命令（或调用 `backup.sh`），明确失败不继续；并备份 SERVER1/2 的 OpenResty/ufw 现状 |
| P1-2 | **回滚表依赖的备份路径不成立**：回滚称从 `/var/backups/monitoring-phase1/s3-nginx-*` 恢复 compose/nginx；但如 P0-2，compose 已被提前覆盖，该备份中的 `docker-compose.yml` 是新版（无 nginx） | 入口 L236；`install-s3-ui.sh` 备份逻辑在覆盖之后才执行 | 与 P0-2 一起修：先备份旧 compose；回滚步骤明确使用“阶段一前备份的旧 compose”，不要把 `s3-nginx-*` 当旧 compose 来源 |
| P1-3 | **OpenResty 配置目录只按 `--prefix` 猜，未验证 `conf.d` 是否被 `nginx.conf` 包含**；若目录未被 include，脚本 `openresty -t` 通过、reload 成功，但 9443/9091 根本不监听 | 入口 L110-113 硬编码 `CONF_DIR=/usr/local/openresty/nginx/conf/conf.d`；脚本只渲染到 `--conf-dir` 并 `openresty -t` | 每台增加验证：`openresty -T 2>/dev/null | grep -q 'monitoring-9443.conf'`（或直接检查 nginx.conf 的 include），并 `ss -lntp` 确认监听地址/端口；不满足时先修 include/换实际配置目录 |
| P1-4 | **步骤 3 结束在 `/opt/monitoring`，步骤 4/5 仍用相对路径 `deploy/...`，且 `$CONF_DIR` 是 SERVER3 会话变量**；SERVER1/2 新会话无仓库、无 `CONF_DIR`，命令会失败 | 入口 §3 末尾 L128 `cd /opt/monitoring`；§4 L139-151、§5 相对路径和 `$CONF_DIR`；未说明把仓库/deploy 放到每台机器 | 在入口明确：每台服务器需有同一份仓库/deploy 目录（写明路径变量 `REPO_DIR`），每台 `cd "$REPO_DIR"` 并各自设置 `CONF_DIR`；不要把 SERVER3 会话变量带到 S1/S2 |
| P1-5 | **“从零实施”缺少监控栈基础安装前提**：文档直接从已有 `/opt/monitoring` 出发；若尚未安装监控栈，`install-s3-ui.sh` 因缺 `/opt/monitoring/nginx/.htpasswd` 直接失败，compose 的 secrets/grafana provisioning 等也未创建 | 入口 §3 假设 `/opt/monitoring` 存在；`install-s3-ui.sh` L103-120 要求 `.htpasswd` 存在；监控栈基础部署在 `deploy/server3-monitor/install.sh` | 增加“前置分支”：已有监控栈 → 备份升级；全新机器 → 先按 `deploy/README.md`/`install.sh` 安装基础栈（生成 `.env`、secrets、htpasswd），再进入阶段一；或在 §1 加明确检查 `/opt/monitoring/nginx/.htpasswd` 与 compose |
| P1-6 | **证书到期 cron 仅给出注释示例，实际不会安装**；`InternalCertExpiringSoon` 告警依赖该 textfile 指标，不配置 cron 则该告警永远不会触发 | 入口 L198-199 是 `# 0 3 * * * ...` 注释；`alerts.yml` 规则依赖 `monitoring_tls_cert_expiry_timestamp_seconds` | 对每台给出可执行的 cron 落地命令（写 `/etc/cron.d/monitoring-cert-expiry` 并 `chmod 644`），注意脚本依赖 `../common/lib.sh`，需保留完整 `deploy/` 或固定复制目录；手工跑一次并确认 Prometheus 能查询到指标 |
| P1-7 | **`check-security.sh` 被当作完整安全验收，但脚本存在未实现项**：`--server3-ip` 参数被解析后未使用；无同 CA 错 CN 证书测试、无监听地址/端口测试、无 TLS 协议版本测试、无 ufw/来源测试；且入口在 SERVER3 远程调用时只检测本机是否有 `openresty`，不会校验 SERVER1/2 的 `openresty -t` | 入口 §5.4 L205-213、§6 L225；`check-security.sh` L25/L47 `SERVER3_IP` 仅赋值未引用；脚本检查项见 L70-160 | 将 `check-security.sh` 定位为“基础 mTLS/证书自动检查”，明确它不能替代 `docs/07`；补手工验收项（错 CN、绑地址、ufw、TLS1.0/1.1 禁用、SERVER1/2 本机 `openresty -t`）；后续可增强脚本 |
| P1-8 | **`install-s3-ui.sh` 先删旧 nginx，再 `openresty -t`；若 `openresty -t` 失败不会自动拉回 nginx**，导致 9091 管理入口中断；入口回滚只写“手工恢复” | `install-s3-ui.sh` L130-135 删除 nginx，L138-146 才 `openresty -t`；失败只恢复 OpenResty 配置并 die | 调整脚本顺序：先 `openresty -t` 校验新配置（不占用端口），通过后再停/删旧 nginx、reload/start；失败则保留 nginx 原状；或在失败分支自动恢复 nginx 容器/旧配置；入口补明确回滚命令 |
| P1-9 | **Prometheus targets 验证命令不可靠**：`/api/v1/targets` JSON 的 `job` 在 `labels` 对象内，且 `"job":"node"` 后紧跟 `}`；`: `grep -o '"job":"node"[^}]*"health":"[a-z]*"'` 不会匹配 → 命令无输出，可能被误判 | 入口 L174；Prometheus API 结构 `labels:{job:"node",...},"health":"up"` | 换成可靠命令：如 `curl -s 'http://127.0.0.1:9090/api/v1/query?query=up%7Bjob%3D%22node%22%7D'`（或 `promtool`/`python3` 解析），期望 3 个值均为 1；同时查 `up{job=~"prometheus|alertmanager|grafana|cadvisor"}` |
| P1-10 | **SERVER2 探活覆盖路径与 cron 依赖未闭环**：入口硬编码覆盖 `/usr/local/sbin/probe-monitoring.sh`，但现有 cron 实际调用路径未确认；`/etc/monitoring-probe/dingtalk` 缺失时探针无法发钉钉；`--dry-run` 不发送告警，只能验证返回 200/403 逻辑 | 入口 L179-183；`probe-monitoring.sh` L15/L28/L43-84 依赖 `/etc/monitoring-probe/dingtalk` 600 | 执行前查 `crontab -l`/`/etc/cron.d` 并覆盖原路径或同步改 cron；校验 `/etc/monitoring-probe/dingtalk` 600；`--dry-run` 只用于连通性，最终按 `docs/07` FT-P1-28 做真实告警/恢复测试 |

## 3. P2（建议完善，不阻塞但影响可操作性）

| 编号 | 问题 | 建议 |
|---|---|---|
| P2-1 | 入口 L10 写“按下面 0~7 步”，实际还有 §8 常见问题 | 改为“0~8” |
| P2-2 | 未说明把 `deploy/` 目录放到三台服务器的方式/路径，且 `cert-expiry-textfile.sh`/`install-*.sh` 依赖相对 `../common/lib.sh` | 在 §1 明确 `REPO_DIR=/opt/ops-monitoring-plan`（或现场统一路径），给出整目录拷贝方式；提醒不能只拷单个脚本 |
| P2-3 | 未提醒 `openresty` 启动方式/服务名可能不是 `openresty`（源码安装可能无 systemd 单元）；脚本检测失败会走 `openresty -s reload`，未启动时失败 | §1/§4 增加 `systemctl status openresty` 或 `openresty -s reload` 检查；必要时传 `--service-name` |
| P2-4 | 证书过期指标只覆盖 `.crt`；不包含 CA 证书到期告警（CA 10 年，可另登记） | 文档说明或单独巡检 CA 到期 |
| P2-5 | 没有明确验收记录模板文件，只说“在 archive 新建” | 提供/引用 `docs/07` 记录表或模板 |
| P2-6 | 步骤 5.1 在 SERVER3 宿主机 curl `https://172.31.240.1:9443` 依赖本机源地址落在 Docker 子网 allow；真实采集是 Prometheus 容器发起，两者不完全等价 | 以 Prometheus target UP 为准，宿主机 curl 仅辅助；失败先看防火墙/源地址 |

## 4. 复核结论

- **入口文档结构/覆盖面：通过**（有总目录、0~8 步骤、验收、回滚、FAQ，链接无断链）。
- **事实一致性/可执行性：不通过**，存在 P0-1~P0-3、P1-1~P1-10 需修正；其中 **P0-1（SERVER3 node_exporter）、P0-2（SERVER3 备份/停 nginx/网络重建顺序）、P0-3（证书分发不可执行）必须先改**，否则现场按文档操作会失败或破坏回滚。
- 当前阶段一状态仍为：仓库实现完成、本地验证通过；**生产待按修订后的入口与 `docs/07` 验收留档，仍 NO-GO**。
- 首次审计未修改 `docs/阶段一-实施入口.md`；修订后复核见 §5。

## 5. 修订后独立复核（2026-12-20，同一轮修复后）

修复内容：
- `docs/阶段一-实施入口.md` 升级 v1.1：
  - ✓ P0-1：§4 改为三台（含 SERVER3）都执行 `install-agent.sh --bind-address 127.0.0.1 --cleanup-old-ufw`；
  - ✓ P0-2/P1-2：调整顺序为“备份旧状态 → 先 `install-s3-ui.sh`（内部先校验配置、再停并删除旧 nginx、失败回滚）→ 再覆盖 compose/prometheus/alerts → `docker compose down` → `docker network rm monitoring`（不再 `|| true` 吞错）→ `up -d` 并校验网关”；回滚改用旧 compose/nginx 备份；
  - ✓ P0-3：新增 CA 机器 `scp` 分发命令 + 三台分别安装对应证书（SERVER3 另装 prometheus 客户端证书）；
  - ✓ P1-1：§1 备份改为可执行命令（非注释），并包含 `.env`/compose/prometheus/alertmanager/blackbox/nginx/dingtalk/secrets/grafana；
  - ✓ P1-3：增加 CONF_DIR 查找/检查 include；`install-host-gateway.sh` 与 `install-s3-ui.sh` 均新增 `openresty -T | grep` 校验配置已被主配置 include，失败恢复原配置；
  - ✓ P1-4：每台命令统一 `export REPO_DIR` + `cd` + 本机 `CONF_DIR`；明确整个仓库/`deploy` 需拷到每台；
  - ✓ P1-5：增加“全新机器先完成基础监控栈安装（install.sh）”前置分支；
  - ✓ P1-6：证书到期 cron 改为真实 heredoc 写入 `/etc/cron.d/monitoring-cert-expiry` 并手工先跑一次；说明 `--extra-dir /opt/monitoring/tls`（SERVER3）；
  - ✓ P1-7：明确 `check-security.sh` 只是基础自动检查，不替代 `docs/07`（错 CN/TLS 版本/ufw/监听地址需手工验证），不再传未使用的 `--server3-ip`；
  - ✓ P1-8：`install-s3-ui.sh` 改为先 `openresty -t` + include 校验，再 `docker stop monitoring-nginx`（不直接删），reload/start 失败则恢复配置并 `docker start monitoring-nginx`；成功后删除旧 nginx 容器；
  - ✓ P1-9：Prometheus target 验证改为 `/api/v1/query?query=up{...}` + JSON 输出，不再用会匹配失败的 grep；
  - ✓ P1-10：SERVER2 探活覆盖前要求查现有 cron 路径、检查 `/etc/monitoring-probe/dingtalk`，明确 `--dry-run` 不发送告警、真实告警按 FT-P1-28 验证。
- 脚本改动验证：
  - `bash -n deploy/openresty/install-s3-ui.sh`、`install-host-gateway.sh`、`check-security.sh`、`common/lib.sh` **全部通过**；
  - `install-s3-ui.sh` 与 `install-host-gateway.sh --dry-run` 渲染成功（`listen 192.168.1.3:9091`、`/_probe/*` 等字段正常）；
  - 文档相对链接检查（26 文件含本审计）**无断链**。

复核结论：
- 首次审计的 P0-1~P0-3、P1-1~P1-10 **已在文档/脚本中修正**；入口文档 **文档层面通过复核**；
- 残留（不阻断文档执行，需现场/后续）：
  1. 生产三台目标机尚未按修订后的入口与 `docs/07` 执行验收 → 阶段一仍 **NO-GO**；
  2. `check-security.sh` 仍未实现错 CN/TLS 版本/ufw/来源等完整安全检测（已在入口与 docs/07 明确为手工验收项）；
  3. `install-s3-ui.sh` / `install-host-gateway.sh` 的失败回滚路径未在真实 OpenResty/systemd 环境实测（本地仅 `bash -n` + dry-run）；
  4. 全新机器基础栈安装仍依赖 `deploy/server3-monitor/install.sh` 及现场环境。
- 结论：**入口文档可进入现场执行**（仍需按 `docs/07` 留档后才算阶段一通过）。

# 安全不变量（Security Invariants）

> 依据当前 `../phase1/` 已落地实现提炼；`phase2/` 所有模块、Adapter、Packs 与未来扩展必须遵守，除非另行安全评审并记录例外。

## 1. 访问与网络边界

- **所有监控采集/健康探测统一经目标机 OpenResty 9443 mTLS**；Prometheus/Blackbox 不直连业务端口或 Exporter 端口。
  - 依据：`../phase1/deploy/render/templates/route-middleware.conf.tpl`、`route-middleware-health.conf.tpl` 强制 `ssl_client_verify`、CN 校验、`limit_except GET`；`prometheus.yml.tpl` 中 `node/jvm/middleware` 均为 `https` + `tls_config`。
- **Exporter 只监听 `127.0.0.1`**，不得监听 `0.0.0.0`/内网地址；由本机 OpenResty 反代。
  - 依据：`deploy/install/exporters/redis/module.conf` `LISTEN_ADDR=127.0.0.1`；`common/preflight.sh` 强制校验；`common/security.sh` 用 `ss` 校验仅回环。
- **无主机间 SSH/SCP/远程推送**；SERVER3 不远程登录目标机；`inventory-push` 已禁用。同步靠人工经堡垒机/运维平台传文件，或后续经 9443/受控只读 API 的 Poll。
- 网关/防火墙只放行必要来源；新增探测/同步不得绕过 9443 边界，不得直接开放业务 Redis/RabbitMQ/Nacos/xxl-job 端口。
- 探测语义必须真实：TCP 连 9443 只证明入口可连，不等于业务健康；未设计安全代理路径前不得启用 `services.tsv` 直连业务端口探测。

## 2. 凭据与密钥

- 凭据（Redis 密码、webhook secret、Grafana 口令等）只存目标机/监控机 `600`（或模板规定的 440/600）文件，不进 `middleware.tsv`/targets/看板/命令行参数/日志/evidence。
  - 依据：`deploy/install/exporters/redis/install.sh` 写入 `/opt/monitoring/secrets/redis_exporter.env`（600）；`common/security.sh` 检查配置 600/root:root 与日志无密码。
- **不修改既有 `$P1_SECRETS` 目录权限/属主**（避免破坏监控主机 9091 Basic Auth 所需的 750 root:worker 权限）；只保证新写文件 600/root:root。
- Poll/配置同步包**不得包含凭据/私钥**；secrets 留本地 600 文件，轮换单独进行。
- 未来如引入 Vault/KMS/自动轮换，需保持本地 last-good 与回滚，不因外部密钥服务不可用导致监控中断。

## 3. 安装、变更与卸载

- 安装/变更必须遵循模块生命周期：**预检查 → 校验 → 备份 → 执行 → 验收 → 回滚 → 审计**；失败自动回滚，保留备份路径。
- **不覆盖/不停用非本工具 manifest 管理的同名服务、unit、锚点**；`preflight` 对非受管同名服务/vendor unit/锚点 fail-closed。
- 所有安装产物在 `/opt/monitoring` 下；系统仅保留同 node_exporter 的 systemd 锚点与专用用户/组；不建 `/opt/exporters`。
- 卸载/清理只删 manifest 登记且属本工具管理的产物；Exporter 用户/组/systemd 单元按内置 `module.conf` 白名单校验，未知 `*_exporter` 拒绝。
- 不修改生产中间件配置、不自动重启中间件；Exporter 安装/卸载只影响监控组件；RabbitMQ 端口映射等生产变更需运维批准窗口。
- 监控主机与目标机资源所有权必须清晰：共享资源（`/opt/monitoring`、`manifest.list`、9443 网关路由、secrets、Docker 网络/容器）由明确模块负责，禁止多模块无协调写入。

## 4. 配置与同步（Poll）

- 持久化配置（SERVER3 文件/Git）为**唯一权威源**；节点本地保留最后成功版本（last-good）；变更带版本号/sha256/时间/适用范围（host）。
- 节点只拉取**本机范围**配置，不下发全量全局 inventory；Poll 接口只读 GET + mTLS/CN 白名单 + 最小权限；不接受任意 shell/命令执行。
- 应用前必须本地校验/候选 dry-run；失败回滚到 last-good；手动 patch/host view 长期保留作为首次/隔离网/故障兜底。
- **Redis 暂缓作为控制面**：不得用业务 Redis 当配置权威；若未来仅做通知/缓存，必须独立实例 + ACL + TLS + 网络最小化，且不能绕过 9443/审批/校验。

## 5. 审计与验收

- 关键操作写审计/证据；证据输出过滤凭据关键字；变更/回滚/失败路径可追溯。
- 配置/规则/看板/模板变更需可校验（promtool/JSON/契约测试）与可回滚；受管/非受管规则所有权边界沿用阶段二。
- 未实机验证/未关闭项必须标 `[待实机验证]`/`[待确认]`，不得判定 GO；生产切换需满足 `README.md` 的切换门。

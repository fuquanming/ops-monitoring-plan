# Phase 1 已知问题/债务/待验证清单（只读记录）

> 本文件只记录基于当前代码/生产实验的只读发现，**未修复任何项**；供 Phase 2 重构前决策/回归测试补充参考。
> 标记：`[代码事实]` 已由代码确认；`[文档缺口]` 代码/文档不一致；`[待实机验证]` 需现场确认。

## 1. 安装/清理/卸载

| 编号 | 级别 | 状态 | 问题/事实 | 证据 | 建议 |
|---|---|---|---|---|---|
| K01 | P2 | `[代码事实]` | `install.sh` 重复运行在“非证书机 clean 后”会因缺少 `/root/phase1-certs-<name>.tar.gz` 失败；`install.sh` 无 `--bundle` 透传 | `phase1/install.sh:173`；`install-certs.sh:95-99`；`clean.sh` 非 CA 主机删除 `/root/phase1-certs-*.tar.gz` | 文档明确重跑需重新上传证书包；后续评估 `--bundle` 透传/保留证书包选项 |
| K02 | P2 | `[代码事实]` | 证书机重复运行 `install.sh --role ca` 会重新签发全部主机证书并覆盖 bundle | `phase1/deploy/install/install-certs.sh:44-65` | 文档强调重复运行 CA 的影响；评估“已有证书/未过期跳过”策略 |
| K03 | P2 | `[代码事实]` | `install.sh`/`refresh` 重复运行会从安装包覆盖 dashboards/compose/blackbox/alerts（dashboards 无备份；rules 有备份/回滚） | `install-monitor-stack.sh:31,60-61`；`install.sh:177`；`monitoring-ctl.sh:1393` | 生产重跑前备份手工改动；Phase 2 模块化时把资产版本化/备份纳入生命周期 |
| K04 | P2 | `[代码事实]` | `clean.sh` 按 `$P1_BACKUPS/*` 整体保留最近 10 份，会连带清掉较旧的 Exporter 安装/卸载回滚备份 | `clean.sh:89-93`；Exporter 备份目录同属 `$P1_BACKUPS` | 区分备份类型/保留策略，或文档提示重要变更后手工保留关键备份 |
| K05 | P2 | `[文档缺口]` | 清理/卸载文档未同步阶段三：docs/02 未列阶段三临时前缀与 Exporter 备份影响；docs/03 用户/组只写 `node_exporter`，未写 `redis_exporter` 等按需用户/组与白名单 | `docs/02-清理安装文件说明.md:32-34`；`docs/03-卸载与残留校验.md:35,49`；`clean.sh:35`；`uninstall-core.sh:95-116` | 文档补齐；Phase 2 文档随模块契约生成 |
| K06 | P3 | `[代码事实]` | 重复卸载安全（目录不存在时拒绝）；但卸载/清理仍需人工重新上传安装包；`uninstall-core` 少数 `manifest_remove ... || true` 可能掩盖失败 | `uninstall-core.sh:49-52`；`install-exporter.sh:242-256` | 后续收敛错误处理，避免静默 `|| true` |

## 2. 批量 JVM 纳管 `jvm-batch-add.sh`

| 编号 | 级别 | 状态 | 问题/事实 | 证据 | 建议 |
|---|---|---|---|---|---|
| K07 | P2 | `[代码事实]` | `management.server.port`/`server.port` 的 `${VAR:default}` 不解析（只有 `server.address` 调 `resolve_vars`），常见 Spring 占位符端口会被跳过 | `jvm-batch-add.sh:125-137,175-177,228-235` | Phase 2 抽 `jvm-add` 模块时统一变量解析并覆盖端口/应用名 |
| K08 | P2 | `[代码事实]` | `resolve_vars` 正则 `(:-|:-)?` 重复分支，不支持 `${VAR:default}`，`${VAR-default}` 默认值错误；应用名 `${VAR}` 也未解析 | `jvm-batch-add.sh:125-137,221-222` | 同上；补单测 |
| K09 | P2 | `[代码事实]` | `--dry-run` 文档称“不写任何文件”，但 `--emit` 在 dry-run 判断前就写出脚本文件 | `jvm-batch-add.sh:46,261-281` | 统一语义（dry-run 不写文件或明确例外） |
| K10 | P2 | `[代码事实]` | 重复运行不幂等：带 `--yes` 时已有 app 的 confirm 默认 n 会拒绝，批量第一条已存在即停止；无 skip/replace 策略 | `jvm-batch-add.sh:244-246,285-288` | 增加显式 `--skip-existing`/`--replace`（需人工确认） |
| K11 | P3 | `[代码事实]` | 命令用字符串拼接 `eval`；`--ctl`/`--root` 未做路径安全校验，含特殊字符可破坏命令 | `jvm-batch-add.sh:246,285` | 改数组直调，避免 eval |
| K12 | P3 | `[代码事实]` | `hosts.tsv` 查找未指定 `--root` 时不读 `/opt/monitoring/etc/inventory/hosts.tsv`，可能回退示例文件给出错误提示 | `jvm-batch-add.sh:195-210` | 默认读取已安装 inventory |
| K13 | P3 | `[文档缺口]` | 全仓 docs/README 未提及 `jvm-batch-add.sh` | 只读检索无结果 | 补充使用/限制文档与验收用例 |
| K14 | P3 | `[代码事实]` | YAML 解析为缩进栈简易实现，不支持多文档/锚点/flow map/复杂引号键；`server.address=0.0.0.0` 或主机名会报错跳过 | `jvm-batch-add.sh:152-183` | 明确支持范围；复杂配置走手工 `jvm-add` |

## 3. 动态操作/控制面

| 编号 | 级别 | 状态 | 问题/事实 | 证据 | 建议 |
|---|---|---|---|---|---|
| K15 | P2 | `[代码事实]` | `middleware-add` 在 SERVER3 选 Exporter 类时“是否安装 Exporter”确认默认 y；若直接回车会在监控主机本机误装 Exporter（文档要求选 n） | `monitoring-ctl.sh:452-453` | 非本机 host 时默认 n/禁止本机安装，仅允许 `host == 本机` 安装 |
| K16 | P3 | `[代码事实]` | `status` 只展示 `up`，不展示 `middleware-health`/`jvm-health` 的 `probe_success`、规则加载/告警状态 | `monitoring-ctl.sh:156-178` | 后续增加 health/rules 概览 |
| K17 | P3 | `[代码事实]` | `middleware-add`/`jvm-add` 的 `--dry-run` 在候选预校验前提前退出（不校验跨行冲突） | `monitoring-ctl.sh:328,505` | 可统一为 dry-run 也跑候选预校验 |
| K18 | P3 | `[代码事实]` | `services.tsv` 通用 Blackbox 探测仅预留：有 targets 生成但无采集 job/告警/看板/verify；启用前需 9443 代理设计 | `services.tsv.example:1-4`；`render-config.sh:274-303`；`prometheus.yml.tpl:34,62-89` | 保持禁用；作为未来独立能力包设计 |
| K19 | P3 | `[代码事实]` | `backup.sh` 仅配置备份，无 `restore` 子命令/恢复演练；无 logrotate（日志/evidence 长期增长） | `backup.sh:2,21-27`；`monitoring-ctl.sh:1496`；全仓检索无 logrotate | 列入 Phase 0/近期平台加固 |

## 4. 性能/业务/可观测性

| 编号 | 级别 | 状态 | 问题/事实 | 证据 | 建议 |
|---|---|---|---|---|---|
| K20 | P2 | `[代码事实]` | 性能告警未启用：JVM 仅可用性；中间件仅可用性；JVM Heap/GC/线程/CPU 规则为注释模板 | `rules/jvm.yml:13-33,59-99`；`rules/middleware.yml:13-33`；`docs/12:367,424` | 先修指标标签/采集可用性，14 天基线后启用；先 P3 观察再 P2 |
| K21 | P2 | `[待实机验证]` | 应用已暴露 `http_server_requests_seconds_*`/`spring_cloud_gateway_requests_seconds_*`/`jvm_gc_overhead_percent` 等，但 Prometheus 按 `job="jvm",app="gateway"` 查询为空（需确认 target UP/标签/路由） | 用户生产查询输出（2026-12-26）；`docs/10:219-227` | 先只读确认 `up{job="jvm"}` 与实际标签；性能/业务告警前提 |
| K22 | P3 | `[代码事实]` | 无日志聚合/链路/SLO/业务 KPI；业务监控需应用埋点或任务数据源 | `deploy/monitor/docker-compose.yml` 仅监控栈；`docs/12` 无业务模块 | 阶段五/六按能力包扩展；优先应用 Micrometer 指标 |
| K23 | P3 | `[待实机验证]` | 阶段三部分实机验收项未关闭（Nacos/RabbitMQ/xxl-job 实际指标、OpenResty/SIGHUP、Grafana 看板、现有 middleware.tsv 迁移等） | `docs/12:523-541` | Phase 0 先收口/复审，不直接切换生产 |

## 5. 回归基线覆盖说明

`phase2/tests/` 当前覆盖的是**已实现且应保持的行为**（render-config 校验/渲染/路由/规则、middleware-add 四类 dry-run/写入/冲突、Exporter 安装/verify/回滚/卸载/白名单、卸载拒绝、clean dry-run、jvm-batch 基础 dry-run）。
上述 K 项是已知缺口/债务，**未在基线中当作“期望行为”固化**（除基础路径外）；后续修复时补对应测试用例。

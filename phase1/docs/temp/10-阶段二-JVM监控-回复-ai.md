我先做两件事：一是在本地工作区只读查找现有 `gateway` 行的证据；二是把 Q5 的 rules 文件归属方案与核对命令落实。不会修改生产配置、脚本或服务器文件，只更新正式方案文档。
已按你的要求完成本轮工作：**未进入第 3 步、未修改任何脚本/模板/生产配置/服务器文件，仅更新了正式方案 `output/ops-monitoring-plan/phase1/docs/10-阶段二-JVM监控.md`（LF 校验通过）。**

## 一、Q8 只读核查证据

本环境无法访问监控服务器（无 SSH/服务器访问通道，且项目禁止主机间直连），因此**无法直接读取 SERVER3 的真实 `gateway` 行**；Q8 在方案中标记为 `[待现场只读核查]`，未修改现有清单。

本地只读检索到的历史文档线索（**仅作参考，不作为结论**）：
- `docs/temp/error.01.md:62` 记载预期行：`gateway  server1  8080  /metrics/jvm/gateway  -  true  192.168.1.2`（labels 为 `-`）
- `docs/temp/error.02.md:54-56` 记载 Prometheus target 显示 `labels: app=gateway, host=server1`（未见 `env`/`tier`/`team`）
- `docs/temp/阶段二说明.md:46-48` 记载 SERVER3 `jvm.tsv` 已有 gateway、`up{job="jvm",app="gateway"}=1`

请现场只读执行以下命令（不修改任何文件；权限不足可加 `sudo`），把输出回填后我再据此确定 `env`/`tier`/`team` 与迁移 patch：

```bash
# Q8：在监控主机 SERVER3 只读执行
ls -l /opt/monitoring/etc/inventory/jvm.tsv
grep -n '^gateway' /opt/monitoring/etc/inventory/jvm.tsv | cat -A
awk -F'\t' '$1=="gateway"{printf "line=%d NF=%d\n", NR, NF; for(i=1;i<=NF;i++) printf "  col%d=[%s]\n", i, $i}' /opt/monitoring/etc/inventory/jvm.tsv
grep -n '^server1' /opt/monitoring/etc/inventory/hosts.tsv | cat -A
cat /opt/monitoring/etc/prometheus/targets/jvm.json
curl -sG http://127.0.0.1:9090/api/v1/query --data-urlencode 'query=up{job="jvm",app="gateway"}'
curl -sG http://127.0.0.1:9090/api/v1/series --data-urlencode 'match[]=up{job="jvm",app="gateway"}'
```

## 二、Q5 rules 文件归属清单与方案补充

**本地证据（已核对代码）**：
- 当前安装包无 `deploy/monitor/rules/` 目录；`deploy/render/render-config.sh:274-278` 仅在宿主机 `rules/` 存在时扫描，当前代码不会创建该目录；`install-monitor-stack.sh:24-32` 不复制 rules。
- 现有 `uninstall-core.sh:291-304` 对 manifest 的 `dir` 项使用 `rm -rf` 递归删除，且 `$P1_PROM_DIR` 在 manifest 中；若不改造，卸载会连带删除宿主机 `rules/` 下的人工 `.yml`。
- 本地 temp/文档中未发现服务器实际存在 rules 文件的记录；**现场是否有 `rules/*.yml` 需以下只读命令确认**。

**Q5 归属模型（已写入方案 9.1/9.2/11/12/FT-40）**：
- 受管规则：安装包 `deploy/monitor/rules/*.yml`，镜像到 `/opt/monitoring/etc/prometheus/rules/`；受管清单记录在 `/opt/monitoring/state/prometheus-rules-managed.list`（文件名 + sha256，600）。
- 非受管规则：宿主机 `rules/` 中不在受管清单内的 `*.yml`，**apply 不删除、不修改**；apply 前完整备份 `rules/` 与状态文件，输出/审计/evidence 列出文件名、sha256、差异与冲突；`rule_files` 显式包含非受管文件并参与 promtool 校验（保持原加载行为，不静默丢弃）。
- 同名冲突 fail-closed：包内 `jvm.yml` 与宿主机非受管同名文件冲突时，apply 拒绝执行并列出差异/备份/处理提示，不自动覆盖或删除。
- 受管镜像同步：只替换包内受管文件；只删除状态清单中记录为受管且包内已移除的文件；受管文件被手工修改时先提示并按包覆盖（已备份）。
- 卸载保护：修改 `uninstall-core.sh`，删除 `$P1_PROM_DIR` 前只删受管规则文件；存在非受管 `.yml` 时保留文件及必要父目录并明确提示（不静默删除、不报告残留 0）。
- 回滚：apply 前备份整个 `rules/` 与状态文件；失败恢复目录、状态文件及 `prometheus.yml`/`alerts.yml`/`targets` 并再次 SIGHUP。

请现场只读执行（SERVER3）：

```bash
# Q5：现有 rules 目录与归属盘点
ls -la /opt/monitoring/etc/prometheus/rules 2>&1
find /opt/monitoring/etc/prometheus/rules -maxdepth 1 -type f -printf '%f\t%s\t%TY-%Tm-%Td %TH:%TM\t%p\n' 2>/dev/null
find /opt/monitoring/etc/prometheus/rules -maxdepth 1 -type f -name '*.yml' -exec sha256sum {} + 2>/dev/null
grep -n -A10 '^rule_files:' /opt/monitoring/etc/prometheus/prometheus.yml
ls -l /opt/monitoring/state/ 2>/dev/null
cat /opt/monitoring/state/prometheus-rules-managed.list 2>&1
grep -n 'rules' /opt/monitoring/state/manifest.list 2>/dev/null
for f in /opt/monitoring/etc/prometheus/rules/*.yml; do
  [ -f "$f" ] && { echo "===== $f ====="; head -40 "$f"; }
done
```

## 三、正式方案已更新的内容

`output/ops-monitoring-plan/phase1/docs/10-阶段二-JVM监控.md`（816 行）已更新：
- 状态：Q1–Q7 已确认，Q8 待现场只读核查；
- Q1：`env` 暂定 `dev`/`test`/`prod`，现场有 `uat`/`staging` 先核实再决定；
- Q2/Q3/Q4：`tier`=`gateway`/`backend`/`batch`/`other`；`team`=`^[a-z][a-z0-9_-]{1,31}$`；JVM `labels` 仅 `env`/`tier`/`team`，middleware 保持原规则；
- Q5：按上述归属边界重写 9.1/9.2，新增 `uninstall-core.sh` 修改项与 FT-40；
- Q6：`JvmHealthFail` 首期改为 **P2**；
- Q7：temp 两份文档将在第 3 步移入 `docs/temp/archive/` 并注明被 `docs/10` 取代，不删除；
- Q8：5.4 与 14.5 增加只读核查命令、回填模板与“未经核实不得修改现有清单”门禁。

## 四、最终实施清单（待 Q8 回填确认后执行，详见方案第 11 节）

| # | 文件 | 核心改动 |
|---|---|---|
| 1 | `deploy/render/render-config.sh` | JVM 标签/route 校验；生成 `targets/jvm-health.json`；rules staging/归属状态清单/冲突 fail-closed/非受管保留并显式加载/备份/原子写/回滚/manifest/变更检测；SIGHUP 热加载 + `/api/v1/rules` 验证 |
| 2 | `deploy/render/templates/route-jvm.conf.tpl` | 增加 `/health/jvm/<app>` → `/actuator/health` |
| 3 | `deploy/render/templates/prometheus.yml.tpl` | 新增 `jvm-health` job（blackbox `/probe` + mTLS） |
| 4 | `deploy/monitor/blackbox.yml` | 新增 `http_2xx_mtls` 模块 |
| 5 | `deploy/monitor/docker-compose.yml` | blackbox 挂载 `../../tls:/etc/blackbox_exporter/tls:ro` |
| 6 | `deploy/monitor/rules/jvm.yml`（新增） | `jvm-availability`（`JvmTargetDown` P1、`JvmHealthFail` P2）+ `jvm-baseline` recording rules |
| 7 | `deploy/monitor/grafana/dashboards/jvm.json`（新增） | 一个看板两个 Row；`env`/`host`/`app`/`detail_app` 即时查询变量支持动态加载/卸载 |
| 8 | `deploy/install/install-monitor-stack.sh` | blackbox 配置变化检测与重载/重启；rules 经 render-config 同步 |
| 9 | `monitoring-ctl.sh` | `jvm-add` 增加 env/tier/team 校验；`item-offline` 校验 `jvm-health.json` 移除 |
| 10 | `deploy/ops/verify.sh` | 规则加载检查；有启用 JVM 行时检查 `up`/`probe_success`；无 JVM 行时跳过 |
| 11 | `deploy/inventory/jvm.tsv.example` | 更新 env/tier/team 示例 |
| 12 | `deploy/uninstall/uninstall-core.sh` | 卸载保护：不删除非受管 rules 文件，保留并提示 |
| 13 | `docs/10-阶段二-JVM监控.md` | 本方案持续回填 Q8/Q5 与验证结果 |
| 14 | `docs/00`、`04`、`06`、`07`、`01`、`README.md` | 文档/验收/索引更新 |
| 15 | `docs/temp/阶段二说明.md`、`docs/temp/阶段二设计思路.md` | 移入 `docs/temp/archive/` 并注明取代（不删除） |

**当前门禁**：Q8 现场只读输出回填并确认 `gateway` 行 `env`/`tier`/`team` 前，不进入第 3 步、不修改生产清单。请把上面 SERVER3 只读命令的输出发我，我据此回填方案并确认最终实施清单后再开始第 3 步。
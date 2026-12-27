# Phase 0.3 交叉审查：Exporter 依赖审计 × 冻结契约

> 审查方式：只读对照 `phase1/` 代码、`phase2/analysis/exporter-framework-dependency-audit.md`、`phase2/contracts/exporter-framework-contract-v1.md`。
> 本轮不修改任何代码、不修改 `phase1/`、不开始 Phase 1、不触碰生产配置。
> 结论：**审查完成，发现需修订项；修订稿见 `phase2/contracts/exporter-framework-contract-v1.0-revision-draft.md`，待人工确认后再定稿为 FROZEN v1.0。**

## 1. 审查结果总表

| 编号 | 检查点 | 结论 | 主要发现/需修订内容 |
|---|---|---|---|
| C01 | 模块文件和函数接口一致性 | **需修订** | 契约把 `verify.sh` 标为可选，但把 `module_verify_extra` 标为必需，且入口无条件调用；`uninstall.sh` 可选但入口直接 `module_uninstall_extra \|\| true`（缺函数会打印 command not found）；`MODULE_TITLE` 列必需但实际未使用；`DOWNLOAD_*` 在离线场景可为空，契约未区分 |
| C02 | `--root` 与 systemd anchor 的路径隔离 | **需修订** | `--root` 只隔离 `$P1_ROOT` 产物；`P1_SYSTEMD_UNIT_DIR` 固定 `/etc/systemd/system`（`paths.sh:50`），`--root` 不隔离锚点、用户/组、`/tmp`；契约需明确生产默认与 fixture 隔离要求 |
| C03 | dry-run 零副作用边界 | **需修订** | 契约只写“不写文件”，未覆盖：module 顶层不得有副作用、`verify --dry-run` 仍执行只读检查、dry-run 不校验 `--bin` 存在/SHA/URL、prompts 读 stdin、不创建日志/evidence/audit/备份/锁 |
| C04 | manifest 删除授权与安全校验 | **需修订** | 契约未区分“Exporter uninstall 精确行匹配”与“uninstall-core 全量 manifest 校验/白名单”；未说明无通配/递归删除、module.conf 为受信包代码、路径归属要求 |
| C05 | tar 解压安全边界 | **需修订** | 代码只拒绝绝对路径/`..`/符号链接（`artifact.sh:31-37`），未拒绝 hardlink/device/fifo；`tar -xzf` 未带 `--no-same-owner --no-same-permissions`；契约需补全或明确限制 |
| C06 | 异常终止与崩溃恢复 | **需修订** | 只 trap EXIT，未 trap INT/TERM/HUP；SIGKILL/断电无法回滚；崩溃后无自动 recover 命令，残留产物可能导致下次 preflight fail-closed；退出码不能区分回滚失败（见附加检查 A） |
| C07 | 127.0.0.1 Exporter 实际采集拓扑 | **需修订** | 契约只说只监听 127.0.0.1，未写清实际采集链路（Prometheus→9443 mTLS→OpenResty→127.0.0.1:9121）及 Redis 连接方向；需冻结拓扑假设 |
| C08 | E02–E07 已知限制完整保留 | **基本完整，需小修** | E02～E07 均已列入契约第 8 节；但 E07 的“verify.sh 可选”与 C01 冲突；E01（公共库依赖）未纳入契约约束/限制表；建议补 E01 及源码行号引用 |
| C09 | 契约冻结状态措辞 | **需修订** | 标题写 `FROZEN v1.0` 又写“冻结候选、待人工确认”，语义矛盾；应改为 `REVIEW DRAFT`，人工确认后再转 `FROZEN v1.0` |
| A（附加） | 退出码能否区分回滚失败 | **当前不能** | `die` 统一 exit 1；`rollback_on_exit`/`uninstall_rollback_on_exit` 返回原 rc，回滚失败也仍 exit 1，仅审计区分 `failed-rollback-incomplete`；建议修订为 0/1/3 |
| B（附加） | fixture root 下隔离真实 systemd/用户组/宿主机 `/tmp` | **当前 `--root` 不自动隔离** | `paths.sh:50` 固定 `/etc/systemd/system`；`artifact.sh:25` 固定 `/tmp/phase1-exporter-*`；`useradd/groupadd` 为真实命令；Phase 1 夹具必须显式隔离（见修订稿） |

## 2. 逐项审查证据与修订要求

### C01 模块文件和函数接口一致性

**事实**：
- `install-exporter.sh:51-63`：`load_module` 加载 `module.conf`、`install.sh`、`verify.sh`（存在才 source）、`uninstall.sh`（存在才 source）。
- `install-exporter.sh:100-146`：`cmd_install` 无条件调用 `module_prompts`、`module_write_config`、`module_render_unit`、`module_verify_extra`；`verify` 也调用 `module_verify_extra`（`:149-156`）。
- `install-exporter.sh:244-255`：`module_uninstall_extra || true` 直接调用；若 `uninstall.sh` 缺失，会打印 `command not found`（虽被 `|| true` 吞掉）。
- `common/security.sh:43-44`：`declare -F module_security_extra` 才调用（真正可选）。
- `redis/module.conf:3`：`MODULE_TITLE` 未被引用；`DOWNLOAD_*` 在离线 `--bin` 路径不读取（`artifact.sh:4-23`）。

**修订要求**：
1. `verify.sh` 与 `module_verify_extra` 改为**必需**（或入口提供默认 no-op 才允许可选；v1.0 推荐必需）；
2. `uninstall.sh` 可保持可选，但入口必须 `declare -F module_uninstall_extra` 守卫（Phase 1 实现；对 Redis 行为等价，仅消除缺失钩子的 command not found）；
3. `module.conf` 变量表区分：必需基础变量、在线必需（URL/SHA）、可选/保留（`MODULE_TITLE` 可保留但不强制使用）；
4. 明确 `module_security_extra` 可选（已守卫）、`module_uninstall_extra` 可选（需守卫）。

### C02 `--root` 与 systemd anchor 路径隔离

**事实**：
- `deploy/common/paths.sh:50`：`P1_SYSTEMD_UNIT_DIR="/etc/systemd/system"`，不随 `--root` 变化；
- `install-exporter.sh:26` 只改 `P1_ROOT`；`preflight.sh:46-48` 检查 `/etc/systemd/system` 锚点；`systemd.sh:10` 创建真实锚点；
- `artifact.sh:25` 临时目录固定 `/tmp/phase1-exporter-*`；
- `preflight.sh:65-72` 调用真实 `useradd/groupadd`。

**修订要求**：
1. 契约明确：**`--root` 不是安全沙箱**；它只隔离 `$P1_ROOT` 下产物；systemd 锚点、用户/组、`/tmp` 仍属宿主机全局资源；
2. 生产默认保持不变：锚点 `/etc/systemd/system/<service>`、真实用户/组、`/tmp/phase1-exporter-*`；
3. Phase 1 为可测试性提供**不改变生产默认值**的路径覆盖：
   - `P1_SYSTEMD_UNIT_DIR` 支持环境变量覆盖（默认 `/etc/systemd/system`）；
   - 下载临时目录支持 `P1_TMP_DIR`（默认 `/tmp`，artifact 使用 `${P1_TMP_DIR:-/tmp}`）；
4. fixture/测试契约：测试必须使用临时副本/环境覆盖，把 `P1_ROOT`、`P1_SYSTEMD_UNIT_DIR`、`P1_TMP_DIR` 全部指向 fixture；stub `systemctl/useradd/groupadd/userdel/groupdel/id/getent/ss/curl/stat`；不得写真实 `/etc/systemd/system`、真实用户/组、宿主机 `/tmp`。

### C03 dry-run 零副作用边界

**事实**：
- `cmd_install --dry-run`：跳过 `need_root`/幂等检查/日志/锁/备份/执行；仍运行 `exporter_preflight`（只读检查）、`module_prompts`（读 stdin；Redis dry-run 跳过密码）、打印计划（`install-exporter.sh:100-128`、`redis/install.sh:19-22`）。
- `cmd_uninstall --dry-run`：打印计划后 return，不备份/不写（`:182-189`）。
- `cmd_verify` 不检查 `P1_DRY_RUN`：仍执行安全审计/组件校验（只读），`p1_init_files`/`audit_log` 在 dry-run 下不写文件。
- `load_module` 会 source 模块脚本：若模块顶层有写操作会在 dry-run 执行（Redis 模块只有函数/变量定义，无顶层副作用）。

**修订要求**：
1. 明确 dry-run 允许：只读预检查、读 stdin 交互（密码跳过）、打印计划；
2. 明确禁止：写配置/二进制/unit/manifest/备份/日志/evidence/audit、创建用户/组/服务、下载/解压、写 `/tmp` 临时目录、加锁；
3. 模块源码顶层必须无副作用（只定义变量/函数）；
4. 明确当前 dry-run **不校验** `--bin` 文件存在/SHA/URL/安全审计（仅预检查 + 计划）；`verify --dry-run` 仍执行只读检查、不写日志；若未来要提前校验属新版本行为。

### C04 manifest 删除授权与安全校验

**事实**：
- Exporter `cmd_uninstall` 只通过 `manifest_has` 精确匹配行，再 `rm -f`/`manifest_remove`（`install-exporter.sh:216-237`）；无通配/递归；仅当 manifest 有 `systemd-unit|<service>.service|` 才停用服务（`:205-215`）；
- 全量 `uninstall-core.sh:95-116` 才做 manifest 越界/用户组/systemd 单元白名单校验（从 `module.conf` 读取 SERVICE_USER/GROUP/NAME）；
- `module.conf` 是受信安装包代码（会 source）；`CONFIG_FILE` 由 module.conf 声明。

**修订要求**：
1. 契约明确两层授权：
   - Exporter uninstall：仅删除本模块声明的二进制/配置/unit/符号链接/user/group/systemd-unit 的**精确 manifest 行**；禁止通配/递归/删除其他模块或未登记路径；仅 manifest 登记 systemd-unit 才停用服务；
   - 全量 uninstall：走 `uninstall-core` 的 manifest 边界校验 + `module.conf` 派生白名单 + 根路径 containment；未知 `*_exporter` 拒绝；
2. 明确 `module.conf` 属受信包代码，禁止把外部不可信输入当 module.conf；`CONFIG_FILE` 应在 `$P1_ROOT`/`$P1_SECRETS` 下；
3. 保留 E03 的 `manifest_remove ... || true` 已知限制，不夹带修复。

### C05 tar 解压安全边界

**事实**：
- `artifact.sh:31-35` 只检查成员名绝对路径/`..` 与 `tar -tvzf | grep '^l'`（符号链接）；
- 未检查 hardlink（`h`）、字符/块设备（`c/b`）、FIFO（`p`）；未使用 `--no-same-owner --no-same-permissions`；`find` 仅找 `-type f`，但解压已发生。

**修订要求**：
1. 契约明确：先 SHA256 校验；再检查 tar 成员：拒绝绝对路径/`..`、符号链接、硬链接、设备/FIFO；仅允许普通文件/目录；
2. 解压使用 `--no-same-owner --no-same-permissions`（或等效安全参数）；解压后确认二进制为 `$tmp` 内普通文件（`-f && ! -L`）再 `install -m 0755`；
3. 临时目录使用 `${P1_TMP_DIR:-/tmp}`，成功/失败/回滚清理；
4. 该项可作为 Phase 1 最小安全加固（对合法官方包行为不变）；若人工决定严格逐字复制，则需把此缺口列为 E08 已知限制，不得在契约中宣称已拒绝 hardlink/device。

### C06 异常终止与崩溃恢复

**事实**：
- `install-exporter.sh:135` 仅 `trap rollback_on_exit EXIT`；`:210` 仅 `trap uninstall_rollback_on_exit EXIT`；未 trap `INT/TERM/HUP`；
- `rollback_on_exit` 用 `INSTALL_IN_PROGRESS` 守卫但未防重入（信号+EXIT 双触发需验证）；
- SIGKILL/断电无法执行 trap；残留二进制/配置/unit/manifest 可能导致下次 `preflight` 的 `managed` 检查失败（非受管同名产物 fail-closed）；
- 无 `recover` 命令；备份目录保留但需人工恢复。

**修订要求**：
1. Phase 1 增加 `INT TERM HUP` trap（与 EXIT 共用幂等回滚函数，先置 `IN_PROGRESS=0` 防重入）；
2. 契约明确：SIGKILL/断电/宿主机崩溃无法自动回滚；备份目录 `$P1_BACKUPS/exporter-<id>-*` 为恢复依据；下次运行对残留非受管产物 fail-closed；v1.0 不新增 `recover` 命令，提供人工恢复步骤（停止服务、从备份恢复二进制/配置/unit/锚点/manifest、daemon-reload、验证）；
3. 明确崩溃恢复测试：信号/EXIT 幂等、备份保留、残留 fail-closed 行为；真实断电不可自动化测试，列为实机/运维演练。

### C07 127.0.0.1 Exporter 实际采集拓扑

**事实**：
- Exporter 只监听 `127.0.0.1:9121`（`redis/module.conf:6-7`、unit 参数）；
- 实际采集链路：SERVER3 Prometheus → 目标机 OpenResty 9443（mTLS+CN+GET）→ `http://127.0.0.1:9121/metrics`；对应 `middleware.tsv` 行 `host=<Redis 主机> port=9121 upstream_host=127.0.0.1 route_path=/metrics/mw/redis upstream_path=/metrics`（`docs/12:73,123`）；
- Exporter 连接 Redis 方向：Exporter → 用户选择 `127.0.0.1` 或内网 IP:16379（`redis/install.sh:4-31`）；Redis 不需向 SERVER3 暴露；
- `install-exporter.sh` 本身不生成 9443 路由/targets（由 `middleware-add` + `render-config` 完成）。

**修订要求**：
1. 契约新增“采集拓扑”章节：明确 127.0.0.1 只对本机 OpenResty 可见；SERVER3 不直连 9121；OpenResty 与 Exporter 必须同主机网络命名空间（当前 Linux 主机形态）；如未来容器/K8s 需 Adapter 另行设计；
2. 明确 Exporter 不负责创建 9443 路由/targets；`middleware-add` 生成 `middleware.tsv` 并 apply；
3. 明确 Redis 后端连接方向与地址选择（不改 Redis 配置/不重启）。

### C08 E02–E07 已知限制保留

**事实**：契约第 8 节已列 E02～E07，与依赖审计报告一致；但：
- E07 写“verify.sh/uninstall.sh 可选”与 C01 必需 `module_verify_extra` 冲突；
- E01（公共库依赖）未进入契约限制/约束表；
- 契约未附源码行号引用。

**修订要求**：
1. 保留 E02～E07 全部条目，并修正 E07 为“verify.sh 必需；uninstall.sh 可选但需守卫；MODULE_TITLE 未使用；可选钩子语义”；
2. 增加 E01 依赖约束（公共库依赖方案）；
3. 每条补 `phase1` 证据行号。

### C09 契约冻结状态措辞

**事实**：原契约标题/头部同时出现“FROZEN v1.0”和“冻结候选，人工确认后进入 Phase 1”，语义矛盾。

**修订要求**：
- 修订稿状态改为 `REVIEW DRAFT（Phase 0.3 交叉审查修订稿；待人工确认；确认前不得开始 Phase 1；未冻结）`；
- 人工确认后转为 `FROZEN v1.0`（记录确认日期/确认人）；冻结后任何变更需 v1.1/v2 + 评审；
- `phase2/README.md` 与旧契约同步注明“修订稿为准、待确认”。

## 3. 附加检查

### A. 退出码能否区分回滚失败

**当前不能**：
- `die` 统一 exit 1（`deploy/common/lib.sh:32-42`）；
- `rollback_on_exit` 调用 `exporter_rollback` 但最终返回原 rc（`install-exporter.sh:67-78`）；`uninstall_rollback_on_exit` 同理（`:159-178`）；
- 仅审计 `failed-rolled-back`/`failed-rollback-incomplete` 区分（`:73-75`、`:177`）。

**修订要求**：契约定义退出码：
- `0`：成功/list/help/dry-run；
- `1`：参数/预检查/下载/校验/安全审计/安装或卸载失败，且回滚成功或无需回滚；
- `3`：安装或卸载失败且回滚失败/不完整（`failed-rollback-incomplete`）；
- 测试补充回滚失败场景（可模拟恢复命令失败）断言 exit 3 + 审计记录。

### B. fixture root 下隔离真实 systemd、用户组、宿主机 `/tmp`

**当前 `--root` 不自动隔离**：
- `P1_SYSTEMD_UNIT_DIR="/etc/systemd/system"` 固定（`paths.sh:50`）；
- `artifact.sh:25` 固定 `/tmp/phase1-exporter-*`；
- `preflight.sh:65-72` 真实 `useradd/groupadd`。

**修订要求**（与 C02 一致）：
- Phase 1 支持 `P1_SYSTEMD_UNIT_DIR`、`P1_TMP_DIR` 环境覆盖（生产默认不变）；
- fixture 测试必须验证：不写真实 `/etc/systemd/system`、不创建/删除真实用户/组、不写宿主机 `/tmp`（用 `P1_TMP_DIR` 指向 fixture）；stub 所有系统命令；
- 当前 `phase2/tests` 已对 anchor/user/group 做隔离；Phase 1 新测试需补 `P1_TMP_DIR` 隔离与断言。

## 4. 交叉审查结论

- **C01～C09 + 两项附加检查均有明确修订项**；未发现需要修改 `phase1` 的结论；
- 已产出修订稿：`phase2/contracts/exporter-framework-contract-v1.0-revision-draft.md`；
- **状态：待人工确认修订稿**；确认前不开始 Phase 1、不冻结、不改代码/phase1/生产；
- 人工确认后，将修订稿定稿为 `FROZEN v1.0`，再进入 Phase 1 抽取。

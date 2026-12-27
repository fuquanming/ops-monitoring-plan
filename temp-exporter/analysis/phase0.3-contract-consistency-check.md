# Phase 0.3 契约一致性检查（针对修订稿 r4）

> 检查对象：`phase2/contracts/exporter-framework-contract-v1.0-revision-draft.md`（REVIEW DRAFT r4）
> 对照：`phase2/analysis/phase0.3-cross-review.md`、评审意见（5 项主要问题 + 4 项细节 + Manifest 全局类型 + 根目录记录）、`phase2/analysis/exporter-framework-dependency-audit.md`、`phase1/install.sh:136`、`phase1/deploy/common/manifest.sh:4-13`、`phase1/deploy/uninstall/uninstall-core.sh:95-137`
> 范围：只读文档一致性检查；不改代码、不改 `phase1/`、不开始 Phase 1、不触碰生产。
> 结论：**r4 修正 r3 的 `dir|$P1_ROOT|` 根目录记录阻断问题；文档一致性检查通过；但需人工对照 `phase1.zip` 实际源码重新核实后再确认 FROZEN v1.0；当前 Phase 1 仍 NO-GO。**
>
> **r4 说明**：r3 已修正 Manifest 全局混合类型问题（见第 5 节）；r4 进一步修正根目录记录：`install.sh:136` 会写入 `dir|$P1_ROOT|`，其父目录天然在根外，不能套用普通 `dir` 的父目录 containment；第 6 节为 r4 追加核实。

## 1. 评审问题逐项关闭情况

| 评审项 | 修订位置（r2） | 关闭情况 |
|---|---|---|
| 1. E03 与回滚冲突 | 6.2 拆分安装失败回滚 / 卸载失败回滚；卸载回滚只恢复 active、不恢复 enabled；12.1 E03 保留；12.2 不列 enabled 修复 | **已关闭**：不再同时要求保留 E03 和修复 enabled；安装回滚按现有 active/enabled 行为描述，卸载回滚明确 E03 保留 |
| 2. 采集拓扑冒充生产事实 | 第 10 节改为“采集拓扑设计与现场验证边界”：10.1 实现约束、10.2 设计/配置声明、10.3 现场验证命令与记录字段；标记 `[待现场验证]` | **已关闭**：设计链路与现场验收分离；未验证前不写生产可用 |
| 3. Manifest 精确匹配≠安全删除授权 | 第 7 节新增：manifest 文件属主/权限/格式校验、路径 canonicalization/根 containment、符号链接目标检查、重复/未知/损坏/越界 fail-closed；其他模块合法 entry 忽略；12.2 第 7 项列为 Phase 1 最小安全调整；13 验收增加篡改 fixture | **已关闭**：不再把精确匹配等同于完整授权；安全要求有验收方式 |
| 4. tar 安全不够具体 | 第 8 节新增：拒绝重复成员、PAX 最终路径越界、绝对/`..`、符号链接/硬链接/设备/FIFO；仅普通文件/目录；只安装目标二进制；`--no-same-owner --no-same-permissions --no-overwrite-dir`；解压后遍历验证；13 节要求恶意 archive fixture 测试 | **已关闭**：从“几条字符串匹配”提升为结构化成员/解压后验证 + 可执行测试要求 |
| 5. `COMMON_DIR` 定位不清 | 第 3 节：按入口脚本物理路径 `SCRIPT_DIR/../..` 计算 `phase2/lib`；禁止 CWD/环境变量覆盖；缺失 fail-fast；fixture 复制完整相对布局 | **已关闭**：调用位置无关；不会隐式加载另一套公共库 |
| 细节 C01：加载时检查文件/函数 | 第 3 节：`load_module` 加载后 `declare -F` 校验必需函数，缺失报具体函数名并 die（修改前退出）；13 节验收缺失函数用例 | **已关闭** |
| 细节 C01：`module_write_config`/`module_render_config` 关系 | 第 3 节：`module_write_config` 负责目录/600/manifest_add 且必须调用 `module_render_config "$CONFIG_FILE"`；`module_render_config` 只渲染；入口不重复调用 | **已关闭** |
| 细节 C06：信号退出/trap 顺序 | 第 6.2 节：信号处理顺序 1→4（记录信号→置标志防重入→回滚→审计→退出 1/3；EXIT trap 不重复）；2 节退出码表补充信号回滚成功=1/不完整=3 | **已关闭** |
| 细节 C02：环境覆盖边界 | 第 4 节：`P1_SYSTEMD_UNIT_DIR`/`P1_TMP_DIR` 默认值、合法路径校验、fixture 专用边界、非法值 fail-fast | **已关闭** |

## 2. 重点一致性确认

### 2.1 已知限制与允许调整无冲突
- E02～E07 保留在 12.1；12.2 的 8 项最小调整不包含 E02～E07 修复；
- E03 的“卸载回滚只恢复 active、不恢复 enabled”与 6.2 完全一致；12.2 不含 enabled 修复；
- E07 与第 3 节一致：`verify.sh`/`module_verify_extra` 必需，`uninstall.sh` 可选但入口 `declare -F` 守卫，`MODULE_TITLE` 未使用/保留兼容；
- E01 公共库依赖在第 3 节与 12.1 均有定义；`COMMON_DIR` 规则一致。

### 2.2 每项安全要求都有可执行验收方式

| 安全要求（r2 章节） | 可执行验收 |
|---|---|
| 只监听 127.0.0.1（9.1） | 预检查/unit 参数/`ss` 校验；测试 stub `ss` + unit 内容断言 |
| 配置 600/root:root、unit 加固（8/9.2） | `stat` 桩断言 600/root:root + unit 四项 grep |
| 非受管同名服务/锚点 fail-closed（9.3） | 预置非受管锚点/unit fixture → install 失败且文件未变 |
| 凭据不进日志/evidence（9.4） | `evidence_add` 过滤；`module_security_extra` 检查；测试注入密码检查日志/evidence 不含明文 |
| 在线 SHA256/离线 `--bin`（8/9.5） | 离线安装 SHA 校验；在线 SHA 不匹配拒绝（可用 fixture 本地文件模拟或离线 `--bin-sha256` 不匹配） |
| tar 安全（8） | 恶意 archive fixture：绝对/`..`/symlink/hardlink/duplicate/PAX/device/fifo（若环境无权限构造 device/FIFO，需在测试记录中说明跳过原因，不得声称已通过）；解压后无越界写入 |
| manifest 安全（7） | 篡改 fixture：权限/属主/格式/未知类型/越界/符号链接逃逸/重复/损坏 → fail-closed；合法 manifest 正常 |
| 回滚失败 exit 3（6.2/2） | 模拟恢复失败 fixture → exit 3 + `failed-rollback-incomplete` 审计 + 备份保留 |
| 信号处理（6.2） | 测试向进程发送 INT/TERM/HUP → 只回滚一次、审计含信号名、退出码 1/3；EXIT 不重复 |
| fixture 隔离（4） | 测试后断言真实 `/etc/systemd/system`、真实用户/组、宿主机 `/tmp/phase1-exporter-*` 无变化 |
| 采集拓扑（10） | 现场验证命令与结果记录字段；未验证标 `[待现场验证]`，不纳入代码 parity 通过条件 |

### 2.3 设计拓扑未冒充生产验收
- 第 10 节明确 10.1 实现约束（代码可验证）、10.2 设计/配置声明（架构/生成逻辑）、10.3 现场验证（SERVER3 9443 mTLS 实际抓取、Prometheus 查询）；
- 现场验证结果留空待填，状态 `[待现场验证]`；Phase 1 代码验收不替代生产/现场验收。

### 2.4 fixture 不碰真实系统资源
- 第 4 节要求 `P1_ROOT`/`P1_SYSTEMD_UNIT_DIR`/`P1_TMP_DIR` 全部在 fixture；stub 系统命令；断言真实资源无变化；
- 当前 `phase2/tests` 已对 anchor/用户/组做隔离（临时副本 + stubs）；r2 进一步要求 Phase 1 新测试使用 `P1_TMP_DIR` 隔离 `/tmp`（当前离线测试不触发 `/tmp` 下载；在线测试必须设置）；
- 验收要求测试后检查真实资源无变化；不支持隔离的环境必须失败/说明，不得静默跳过。

### 2.5 接口和退出码可从程序行为验证
- CLI/退出码 0/1/3、`--dry-run` 边界、必需函数缺失 fail-fast、信号退出码、回滚不完整 exit 3 均有对应验收用例；
- `COMMON_DIR` 由脚本路径计算，可从非项目 CWD 调用测试验证；
- 模块函数职责（`module_write_config` 调 `module_render_config`）可通过调用/输出检查；
- 未引入无法测试的要求：device/FIFO 测试若受环境权限限制，r2 要求记录跳过原因，不强制伪造通过；其余均可由临时 fixture/stubs 执行。

## 3. 遗留/实施注意（不阻断冻结，Phase 1 需落实）

1. **行为变更声明**：manifest 安全校验、tar 加固、信号 trap、exit 3、环境变量覆盖、`load_module` fail-fast、`module_uninstall_extra` 守卫属于 12.2 允许的最小调整，非逐字节行为一致；合法输入/正常流程必须保持与 phase1 一致，由 28 项 parity 断言验证；
2. **manifest 校验范围**：其他模块的合法 entry 必须忽略而非报错；仅格式/类型/越界/损坏等非法 entry fail-closed；
3. **device/FIFO tar 测试**：若运行环境无权限创建，测试需显式记录跳过原因；不得将跳过写成通过；
4. **现场拓扑验证**：需在目标环境执行第 10.3 命令并回填结果；此前状态保持 `[待现场验证]`；
5. **`phase1` 基线**：实现 Phase 1 时仍须保持 `phase1` 96 文件基线（排除 `docs/temp/`）PASS；不得修改 phase1。

## 4. 一致性检查结论（r2 历史）

- 5 项主要问题 + 4 项细节均已定点修订并在 r2 关闭（**其中 Manifest 规则在 r3 修正，见第 5 节**）；
- 已知限制与允许调整无冲突；安全要求有可执行验收；设计拓扑与现场验收分离；fixture 隔离明确；接口/退出码可验证；
- **r2 结论已被 r3 取代**：当前以 r3 修订稿与本报告第 5 节为准；人工确认前 Phase 1 仍 NO-GO。

## 5. r3 追加核实：Manifest 全局类型兼容（针对阻断问题）

### 5.1 实际源码证据（只读）
- `phase1/deploy/common/manifest.sh:4-13`：全局清单格式 `type|path|extra`，合法类型包括 `file`、`symlink`、`dir`、`user`、`group`、`ufw`、`iptables`、`docker-image`、`docker-network`、`systemd-unit`、`cron`；
- `phase1/deploy/install/exporters/common/systemd.sh:9-12`：Exporter 生成 `file`（unit，在 `$P1_ROOT`）、`symlink`（`$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service` → unit，链接可能在 `$P1_ROOT` 外）、`systemd-unit`（服务名）、`user`/`group`（名称）；
- `phase1/deploy/uninstall/uninstall-core.sh:105-137`：`file|dir` 才做 `$P1_ROOT` containment；`symlink` 校验目标在 `$P1_ROOT`；`user|group` 与 `systemd-unit` 走白名单；`ufw|iptables|docker-image|docker-network|cron` 为合法忽略类型；未知类型拒绝；
- 结论：r2 的“所有记录统一 `$P1_ROOT` containment”会导致正常 systemd 锚点/systemd-unit/user/group 被拒，**阻断问题成立**。

### 5.2 r3 第 7 节修订核对
| 评审要求 | r3 对应 | 结果 |
|---|---|---|
| `file`/`dir` 规范化路径在 `$P1_ROOT` 内 | 7.2 表 `file` 行（严格位于根下）、普通 `dir` 行（严格位于根下）、根目录 `dir` 单独规则（见第 6 节 r4）；7.3 删除授权 | 已覆盖（r4 修正根目录记录） |
| `symlink` 分别验证链接路径与目标；Exporter 锚点精确匹配且目标为本模块 unit | 7.2 表 `symlink` 行；7.3 | 已覆盖（不要求链接路径在 `$P1_ROOT` 内） |
| `systemd-unit` 服务名白名单、不做路径 containment | 7.2 表 `systemd-unit` 行（`node_exporter.service`、`monitoring-nat-exclude.service`、内置 `module.conf` SERVICE_NAME.service） | 已覆盖 |
| `user`/`group` 名称白名单、不做路径 containment | 7.2 表 `user`/`group` 行（`node_exporter` + 内置 module.conf SERVICE_USER/GROUP） | 已覆盖 |
| 其他合法类型按全局类型/字段格式校验后忽略 | 7.2 表 `ufw`/`iptables`/`docker-image`/`docker-network`/`cron` 行；7.3 不得删除/不得误拒 | 已覆盖 |
| 未知类型/损坏记录 fail-closed | 7.1/7.2 表末行；行格式恰好 2 个 `|`、重复完全相同行 fail-closed | 已覆盖 |
| 混合 Manifest 测试 | 13 节新增“混合 Manifest 测试（r3 必测）”：本模块 file/symlink/systemd-unit/user/group + 其他模块 ufw/iptables/docker-network/docker-image/cron/其他 file/dir/合法 systemd 锚点；只删本模块、保留其他、不因锚点在根外拒绝 | 已覆盖 |
| 不得把精确匹配当完整授权 | 7.3 三重条件（module.conf 声明 + manifest 精确登记 + 7.1/7.2 校验）；路径 canonicalization/containment 仅用于 file/dir 与 symlink 目标 | 已覆盖 |

### 5.3 一致性复核
- **E03/回滚**：第 6.2 与 12.1 仍一致（卸载不恢复 enabled；E03 保留）；未受 r3 影响；
- **已知限制 vs 允许调整**：12.2 第 7 项已更新为按类型校验的 Manifest 安全校验；与 E02～E07 不冲突；
- **安全要求可验收**：Manifest 篡改 fixture + 混合 Manifest 测试 + 合法记录忽略；fixture manifest 需 600/root 属主桩；
- **现场拓扑**：第 10 节设计/现场验证边界保持不变；
- **退出码/信号/COMMON_DIR/tar/fixture 隔离**：r2 已覆盖，r3 未引入冲突。

### 5.4 仍需人工核实（不阻断文档检查，阻断冻结）
- 人工对照 `phase1.zip` 实际源码复核：全局类型是否完整（是否还有未列出的 `manifest_add` 类型）、字段格式规则是否与实际写入一致（尤其 `ufw`/`iptables`/`docker-network`/`cron`）、`systemd-unit`/`user`/`group` 白名单来源；
- 核实通过后再确认 `FROZEN v1.0`；当前 **Phase 1 NO-GO**。

## 6. r4 追加核实：根目录 Manifest 记录（`dir|$P1_ROOT|`）

### 6.1 实际源码证据（只读）
- `phase1/install.sh:136`：`manifest_add dir "$P1_ROOT"` → 正常安装必然生成 `dir|/opt/monitoring|`；
- `phase1/deploy/uninstall/uninstall-core.sh:123-127`：`file|dir` 允许 `mpath == "$P1_ROOT"`，并将根目录记录作为完整性标记 `manifest_has_root=1`；仅根记录不检查父目录是否在自身内；
- 问题确认：r3 对 `dir` 统一要求父目录 `realpath` containment；`$P1_ROOT=/opt/monitoring` 的父目录 `/opt` 不在 `$P1_ROOT` 内，会导致正常卸载失败（阻断问题成立）。

### 6.2 r4 第 7.2 节修订核对
| 类型 | r4 规则 | 结果 |
|---|---|---|
| `file` | 严格位于 `$P1_ROOT` 下（不能等于根）；规范化/无 `..`/父目录 realpath containment；存在时为普通文件 | 保留并明确“不能等于根” |
| `dir` 且 `path == 规范化 $P1_ROOT` | 单独规则：恰好一条根记录；`$P1_ROOT` 必须实际存在目录、非符号链接、`realpath` 等于规范化根；**不检查父目录在根内**；缺失/重复/类型错/符号链接/解析异常 → fail-closed | 已修正阻断问题 |
| `dir` 严格位于 `$P1_ROOT` 下 | 词法路径 + 若存在必须真实目录（非符号链接）+ realpath/父目录在规范化根内；缺失允许但词法 containment 必须通过 | 已覆盖 |
| `symlink`/`systemd-unit`/`user`/`group`/其他合法类型 | 保持 r3 规则（链接与目标分别校验/白名单/格式校验后忽略） | 未受影响 |
| 验收 | 13 节新增根目录 Manifest 兼容测试：正常 `dir|$P1_ROOT|` + 普通子目录 + 本模块/其他模块记录必须通过；根记录缺失/重复/路径错/`$P1_ROOT` 符号链接/解析异常/子目录逃逸/`file` 等于根或 `..` 越界全部 fail-closed | 已覆盖正向与负向 |

### 6.3 一致性复核
- 第 7.1 节增加“根目录记录必须且仅一条”的完整性要求，与 `uninstall-core.sh` 的 `manifest_has_root` 语义一致；
- `dir` 根记录与普通子目录规则分离后，不再与 `install.sh:136`/正常 Manifest 冲突；
- 其他模块合法记录忽略、未知/损坏 fail-closed、E03/E02～E07 保留等规则均未被放宽；
- 仍需人工对照 `phase1.zip` 实际源码复核（根目录记录/普通子目录/混合 Manifest/非法路径拒绝/其他模块保留）；**人工确认前 FROZEN v1.0 与 Phase 1 均 NO-GO**。

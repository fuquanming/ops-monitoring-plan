# Exporter Framework 契约 v1.0（交叉审查修订稿 r4）

> 状态：**REVIEW DRAFT r4（第 7.2 节 `dir` 根目录规则与第 13 节验收定点修订；待人工对照 phase1.zip 源码复核确认；确认前不得开始 Phase 1、未冻结）**
> 人工确认后转为：`FROZEN v1.0`（记录确认日期/确认人）；冻结后任何变更需 v1.1/v2 + 评审。
> 依据：`phase2/analysis/phase0.3-cross-review.md`、`phase2/analysis/phase0.3-contract-consistency-check.md`、`phase2/analysis/exporter-framework-dependency-audit.md`、`phase2/analysis/phase0.1-baseline-audit.md`、`phase1/deploy/common/manifest.sh`、`phase1/deploy/uninstall/uninstall-core.sh`、`phase1/install.sh:136`。
> 约束：Phase 1 只做**行为等价抽取**（除第 12.2 节列出的最小安全/可测试性调整外）；不修改 `phase1/`、不切生产入口、不部署 `/opt/monitoring`、不夹带新功能。

> **r4 复核状态**：`phase2/analysis/phase0.3-contract-consistency-check.md` 已同步更新为 r4；**需人工对照 `phase1.zip` 实际源码与完整 Manifest 类型重新核实**，核实通过前不确认 FROZEN v1.0、不进入 Phase 1。

## r4 修订记录（仅第 7.2 节 `dir` 根目录规则与第 13 节验收）

- 修正阻断问题：`install.sh:136` 正常安装会写 `dir|$P1_ROOT|`（如 `dir|/opt/monitoring|`），其父目录 `$P1_ROOT` 外（如 `/opt`）不在 `$P1_ROOT` 内；r3 对 `dir` 统一要求父目录 realpath containment 会导致正常卸载失败；
- r4 将 `dir` 拆为：①`path == $P1_ROOT` 根目录记录：单独校验 `$P1_ROOT` 是实际存在目录、非符号链接、规范化后等于自身；**不检查其父目录位于自身内部**；②`dir` 严格位于 `$P1_ROOT` 下：校验词法路径、实际目录/realpath、父目录均在规范化根目录内；
- `file` 明确必须**严格位于 `$P1_ROOT` 下**（不能等于根），父目录 realpath containment 保留；
- 新增根目录 Manifest 兼容验收：`dir|$P1_ROOT|` + 子目录记录 + 本模块/其他模块混合记录正常通过；根目录缺失/重复/符号链接/路径解析异常、子目录符号链接逃逸等仍 fail-closed。

## r3 修订记录（仅第 7 节 Manifest 与对应验收项）

- 修正阻断问题：Manifest 是**全局混合清单**，不只有 `$P1_ROOT` 下的文件；`symlink`、`systemd-unit`、`user`、`group`、`ufw`、`iptables`、`docker-image`、`docker-network`、`cron` 为合法类型；
- 路径 containment 仅适用于 `file`/`dir`（r4 修正 `dir == $P1_ROOT` 根记录）；`symlink` 分别校验链接路径与目标（Exporter 锚点精确匹配，目标必须为本模块 unit）；`systemd-unit`/`user`/`group` 按白名单校验，不做路径 containment；
- 明确全局 Manifest 类型白名单、字段格式与忽略规则；其他模块合法记录忽略，不得删除；未知类型/损坏记录 fail-closed；
- 验收增加**混合 Manifest 测试**：包含本模块正常 file/symlink/systemd-unit/user/group + 其他模块合法 ufw/iptables/docker-network/docker-image/cron/其他 file/dir；Exporter 卸载只删除本模块授权记录，不删除其他模块记录，不因系统锚点在 `$P1_ROOT` 外而拒绝正常卸载。

## r2 修订记录（针对评审 5 项主要问题 + 4 项细节）

1. **E03/回滚冲突**：拆分安装失败回滚与卸载失败回滚；卸载回滚不承诺恢复 enabled，E03 保留不修复（第 6.2/12 节）。
2. **采集拓扑**：改为“采集拓扑设计与现场验证边界”，区分实现约束/设计声明/现场验证，不把 9443 实际抓取写成已验证事实（第 10 节）。
3. **Manifest 删除授权**：增加 manifest 文件校验、类型分类校验、路径规范化/根目录 containment、符号链接目标检查、损坏/未知/重复 entry fail-closed；作为 Phase 1 最小安全调整并列入验收（第 7/12.2/13 节；r3/r4 修正类型与根目录边界）。
4. **tar 安全**：明确拒绝重复成员、PAX 最终路径越界、绝对/`..`、符号链接/硬链接/设备/FIFO；仅允许普通文件/目录；安全解压参数；解压后逐项验证；要求恶意 archive fixture 测试（第 8/13 节）。
5. **COMMON_DIR 定位**：改为相对入口脚本目录计算 `phase2/lib`，不依赖 CWD/环境变量；缺失即 fail-fast（第 3 节）。
6. **C01 细节**：`load_module` 加载时校验必需文件/函数并报具体缺失函数名；明确 `module_write_config` 调用 `module_render_config` 的职责关系（第 3 节）。
7. **C06 信号**：定义 INT/TERM/HUP 处理顺序、退出码、与 EXIT trap 防重入关系（第 6.2/6.3 节）。
8. **C02 环境覆盖**：`P1_SYSTEMD_UNIT_DIR`/`P1_TMP_DIR` 明确默认值、合法路径校验、fixture 专用边界（第 4 节）。
9. **C08/C09**：E02～E07 完整保留并修正 E07；补充 E01；状态改为 REVIEW DRAFT（r4）。

## 1. 范围与非目标

**范围内**：
- 总入口 `list/install/verify/uninstall`；
- 公共能力：预检查、获取与 SHA256、备份/失败回滚、安全审计、systemd 安装；
- Redis 组件模块（v1.100.0 在线/离线 `--bin`、监听 127.0.0.1:9121、`redis_up=1`）；
- 最小公共依赖 `phase2/lib/{paths,lib,manifest,evidence}.sh`（从 phase1 基线原样复制，入口按脚本相对路径定位）。

**非目标（v1 不做）**：
- 新增 Exporter 组件、Windows/K8s Adapter、Poll/Redis 同步、性能/业务监控；
- 不修复 E02～E07 已知限制（见第 12.1 节）；不修改 `phase1/`；不自动更新 phase1 基线；不切生产；不执行真实生产安装。

## 2. CLI 与退出码契约

```text
install-exporter.sh [全局选项] list
install-exporter.sh [全局选项] install <component> [--bin <path>] [--bin-sha256 <sha256>]
install-exporter.sh [全局选项] verify <component>
install-exporter.sh [全局选项] uninstall <component>
```

| 项 | 冻结规则 |
|---|---|
| 全局选项 | `--root <dir>`、`--dry-run`、`--yes|-y`、`-h|--help`；可出现在动作前后 |
| 组件名 | `^[a-z][a-z0-9_-]{1,31}$`；只从 `exporters/<component>/` 加载 |
| 退出码 0 | 成功 / `list` / `--help` / `--dry-run` |
| 退出码 1 | 参数/预检查/下载/校验/安全审计/组件校验/安装或卸载失败，且**回滚成功或无需回滚**；含被 INT/TERM/HUP 中断且回滚成功（信号名写审计/证据） |
| 退出码 3 | **安装或卸载失败/被信号中断，且回滚失败或不完整**（`failed-rollback-incomplete`）；必须保留备份路径与审计 |
| 其他退出码 | v1.0 不引入（内部未预期错误走 `die` exit 1；若回滚不完整必须为 3） |
| 输出 | stdout：`[成功]`/`[计划]`/`[DRY-RUN]`；stderr：`[失败]`/`[注意]`；失败含原因/查哪里/修复建议/日志/证据/备份路径 |
| 未知参数/缺值 | `die` exit 1 |

## 3. 模块目录、接口与公共依赖（C01 + COMMON_DIR）

```text
phase2/
├── lib/{paths,lib,manifest,evidence}.sh       # 与 phase1 基线逐字节一致
└── modules/exporter-framework/
    ├── install-exporter.sh
    └── exporters/
        ├── common/{preflight,artifact,backup,security,systemd}.sh
        └── <component>/
            ├── module.conf        # 必需
            ├── install.sh         # 必需
            ├── verify.sh          # 必需
            ├── uninstall.sh       # 可选；入口必须 declare -F 守卫
            └── *.tpl
```

**`COMMON_DIR` 定位（冻结）**：
- 入口以脚本自身物理路径计算：`SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"`；`PHASE2_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"`；`COMMON_DIR="$PHASE2_ROOT/lib"`；
- **禁止**按当前工作目录（CWD）或环境变量覆盖加载另一套公共库；`paths/lib/manifest/evidence` 任一缺失 → `die` fail-fast（exit 1，未修改任何文件）；
- fixture 测试通过复制完整 `phase2/lib` + `phase2/modules/exporter-framework` 到临时目录保持相对布局，不提供 `COMMON_DIR` 外部覆盖。

**`module.conf` 变量**：

| 分类 | 变量 |
|---|---|
| 必需 | `MODULE_ID`、`EXPORTER_BIN`（basename，禁止 `/`/`..`）、`EXPORTER_VERSION`、`LISTEN_ADDR`（必须 `127.0.0.1`）、`LISTEN_PORT`、`SERVICE_NAME`、`SERVICE_USER`、`SERVICE_GROUP`、`CONFIG_FILE`（须在 `$P1_ROOT`/`$P1_SECRETS` 下）、`UNIT_TEMPLATE`、`ENV_TEMPLATE` |
| 在线安装必需（离线可空） | `DOWNLOAD_URL_AMD64`、`DOWNLOAD_SHA256_AMD64`、`DOWNLOAD_URL_ARM64`、`DOWNLOAD_SHA256_ARM64` |
| 可选/保留兼容 | `MODULE_TITLE`（可保留，不强制使用） |

**组件文件/函数契约（加载时 fail-fast）**：
- 必需文件：`module.conf`、`install.sh`、`verify.sh`；
- 必需函数：`module_prompts`、`module_write_config`、`module_render_config`、`module_render_unit`、`module_verify_extra`；`load_module` 加载后立即用 `declare -F` 检查，缺失时 `die` 并输出**具体缺失函数名**（在预检查/备份/任何修改之前退出，exit 1）；
- 可选：`module_security_extra`（`common/security.sh` 用 `declare -F` 守卫）、`module_uninstall_extra`（入口必须 `declare -F` 守卫后再调用；Phase 1 修复当前直接 `|| true` 调用）；
- **职责边界**：`module_prompts` 负责交互/参数校验；`module_write_config` 负责配置目录/权限（600）/`manifest_add`，并**必须调用** `module_render_config "$CONFIG_FILE"` 完成模板渲染；`module_render_config <out>` 只做模板渲染（不 chmod/不写 manifest）；入口不重复调用 `module_render_config`；
- 模块源码顶层只允许变量/函数定义，禁止顶层副作用（写文件、执行外部命令、读 stdin 等）；模块函数使用 `die`，不用 `exit`；不得写模块声明之外的文件。

## 4. `--root`、环境覆盖与 fixture 隔离（C02 + 附加检查 B）

- **`--root` 不是安全沙箱**：只隔离 `$P1_ROOT` 下产物；systemd 锚点、系统用户/组、临时目录仍是宿主机全局资源。
- **路径环境覆盖（Phase 1 最小调整，默认值不变）**：
  | 变量 | 默认值 | 合法值/校验 | 用途 |
  |---|---|---|---|
  | `P1_SYSTEMD_UNIT_DIR` | `/etc/systemd/system` | 绝对路径、规范化、无 `..`、非 `/`、不含控制字符；fixture 下必须在 fixture 内 | systemd 锚点目录 |
  | `P1_TMP_DIR` | `/tmp` | 绝对路径、规范化、无 `..`、非 `/`、必须是已存在可写目录；fixture 下必须在 fixture 内 | Exporter 下载/解压临时目录 |
- 生产默认必须使用默认值；fixture 专用覆盖仅在测试/隔离演练中设置；非法值 fail-fast（exit 1，未修改任何文件）。
- **fixture/测试强制隔离**：
  - `P1_ROOT`、`P1_SYSTEMD_UNIT_DIR`、`P1_TMP_DIR` 全部指向 fixture 临时目录；
  - stub：`systemctl`、`useradd`、`groupadd`、`userdel`、`groupdel`、`id`、`getent`、`ss`、`curl`、`stat`、`flock`；Windows 另做 symlink/`-x` 测试适配；
  - 断言：测试后真实 `/etc/systemd/system`、真实用户/组、宿主机 `/tmp/phase1-exporter-*` 无新增/修改；若环境不支持隔离则测试失败，不得跳过。

## 5. dry-run 零副作用边界（C03）

- **允许**：只读预检查（`exporter_preflight`）、读 stdin 交互（Redis dry-run 跳过密码）、打印计划；
- **禁止**：写配置/二进制/unit/manifest/备份/日志/evidence/audit、创建用户/组/服务、下载/解压、创建 `$P1_TMP_DIR` 临时目录、加锁；
- `install --dry-run`：仍执行预检查；不校验 `--bin` 文件存在/SHA、URL/SHA、安全审计（当前边界；提前校验属后续版本）；
- `uninstall --dry-run`：只打印计划，不备份、不写日志；
- `verify --dry-run`：仍执行只读检查（安全审计/组件校验），不写日志/evidence/audit；
- 模块顶层无副作用（见第 3 节）。

## 6. 生命周期、回滚、异常终止与崩溃恢复（C06 + E03 对齐）

### 6.1 正常生命周期
- `install`：`load_module`（fail-fast 校验必需文件/函数）→ `need_root`（dry-run 跳过）→ `exporter_preflight` → 幂等判断 → `module_prompts` →（dry-run 退出）→ `p1_lock` → `exporter_backup_init`（失败即 die）→ 设置 `INSTALL_IN_PROGRESS=1` + trap → 二进制 → 用户/组 → 配置 → systemd → 组件校验 → 安全审计 → 成功审计/evidence；
- `verify`：`load_module` → `need_root` → `p1_init_files` → 安全审计 → 组件校验 → 审计；
- `uninstall`：dry-run 退出；实际：`p1_lock` → manifest 安全校验（见第 7 节）→ 备份（失败即 die，不改受管文件）→ 记录原链接/active → 仅 manifest 登记 systemd-unit 才停用 → 设置 `UNINSTALL_IN_PROGRESS=1` + trap → 按 manifest 精确删除 → daemon-reload → 删除 manifest 登记 user/group（失败保留记录）→ 空 secrets rmdir → 模块额外清理 → 成功审计。

### 6.2 回滚行为与退出码（与 E03 对齐）
- **安装失败回滚**：按 phase1 现有行为恢复旧二进制/配置/unit/锚点/manifest/本次新建用户组；旧服务状态按备份记录的 `SERVICE_WAS_ACTIVE`/`SERVICE_WAS_ENABLED` 恢复：原 active → enable+restart；否则原 enabled → enable；原 active 但原本 disabled 时现有实现会 enable（保持行为，不宣称完美恢复原 enabled）；回滚成功 exit 1，审计 `failed-rolled-back`；
- **卸载失败回滚**：按 phase1 现有行为恢复旧二进制/配置/unit/锚点/manifest；**只恢复原 `active` 状态，不记录/不恢复 enabled 状态**（E03 保留，v1.0 不修复）；回滚成功 exit 1，审计 `failed-rolled-back`；
- **回滚失败/不完整**（安装或卸载）：保留备份路径，审计 `failed-rollback-incomplete`，**exit 3**；
- **信号处理（INT/TERM/HUP）**：Phase 1 增加信号 trap；顺序固定：
  1. 收到信号 → 记录 `SIGNAL_RECEIVED=<name>`；
  2. 若 `INSTALL_IN_PROGRESS`/`UNINSTALL_IN_PROGRESS=1`：先置 0（防 EXIT trap 重入）→ 调用同一回滚函数 → 写审计（含信号名与回滚结果）→ 回滚成功 exit 1，回滚不完整 exit 3；
  3. 若无进行中事务：写审计（如适用）后 exit 1；
  4. EXIT trap 因标志已置 0 不再重复回滚；
- 信号与 EXIT 同时触发时回滚只执行一次。

### 6.3 崩溃恢复（不可自动回滚边界）
- **SIGKILL/断电/宿主机崩溃无法执行 trap**：备份目录 `$P1_BACKUPS/exporter-<id>-*` 为恢复依据；下次运行对残留非受管产物 fail-closed；
- v1.0 不新增 `recover` 命令；人工恢复步骤：停止/禁用服务（如已建）→ 从备份恢复二进制/配置/unit/锚点/manifest 快照 → `systemctl daemon-reload` → 按原状态启用/重启并验证；无法恢复时保留备份并报人工处理；
- 备份目录可能被 `clean.sh` 按整体保留策略清理（phase1 已知 K04），运维需保留关键备份。

## 7. Manifest 删除授权与安全校验（C04，r3/r4 修订）

> **事实基础**：`$P1_STATE/manifest.list` 是全平台共享的混合清单（`phase1/deploy/common/manifest.sh:4-13`），不是 Exporter 独占；合法类型包括 `file|dir|symlink|user|group|ufw|iptables|docker-image|docker-network|systemd-unit|cron`。Exporter 自己生成 `file`（二进制/配置/unit）、`symlink`（systemd 锚点，链接在 `$P1_SYSTEMD_UNIT_DIR` 可能在 `$P1_ROOT` 外）、`systemd-unit`（服务名）、`user`/`group`（名称）。**不能对所有记录统一做 `$P1_ROOT` 路径 containment。**

### 7.1 Manifest 文件与行格式校验（Phase 1 最小安全调整，先于卸载删除）
1. `$P1_MANIFEST` 必须是普通文件（非符号链接）、属主 uid=0（root）、权限 600；不满足 → fail-closed（exit 1，不删除）；
2. 行格式：`type|path|extra`，必须恰好含 2 个 `|` 分隔符；空行忽略（与 `uninstall-core.sh` 一致）；缺少字段、字段含控制字符、类型/路径为空、重复的完全相同的行 → fail-closed；
3. 按 7.2 全局类型白名单与字段格式校验**每一行**；未知 type、格式非法、路径/目标越界、非白名单用户/组/单元 → fail-closed；
4. **根目录记录**：清单必须包含且仅包含一条 `dir|<规范化后的 $P1_ROOT>|`（如 `dir|/opt/monitoring|`）；`$P1_ROOT` 必须是实际存在的目录（非符号链接，`realpath` 等于规范化后的 `$P1_ROOT`）；缺失/重复/类型不符/符号链接/解析异常 → fail-closed（对应 `install.sh:136` 正常写入与 `uninstall-core.sh:123-127` 根记录逻辑）；
5. 合法但属于其他模块的记录（见 7.2“处理”列）只校验、**忽略、不删除**；不得因这些记录合法但不在 `$P1_ROOT`（如 `/etc/systemd/system` 锚点、`ufw`/`iptables`/`docker-*`/`cron`）而拒绝正常卸载。

### 7.2 全局 Manifest 类型白名单与字段校验

| type | 字段含义 | 全局格式/边界校验 | Exporter uninstall 处理 |
|---|---|---|---|
| `file` | path（`extra` 空） | 绝对路径、规范化、无 `..`、无控制字符；路径必须**严格位于 `$P1_ROOT` 下**（`$P1_ROOT/` 前缀，不能等于根）；父目录 `realpath` 仍在规范化 `$P1_ROOT` 内；存在时必须为普通文件（非符号链接；缺失允许但词法 containment 仍须通过） | 仅本模块声明的二进制/配置/unit 且精确登记：目标必须为普通文件（非符号链接）；删除文件本身，不跟随链接 |
| `dir`（根目录记录，path == 规范化 `$P1_ROOT`） | path（`extra` 空） | **单独规则**：必须恰好一条根记录；`$P1_ROOT` 必须是实际存在的目录、非符号链接、`realpath` 等于规范化后的 `$P1_ROOT`；**不检查其父目录是否位于 `$P1_ROOT` 内**（父目录如 `/opt` 天然在根外）；缺失/重复/符号链接/解析异常 → fail-closed | 不删除（仅作为根存在性/完整性记录） |
| `dir`（普通子目录，path 严格位于 `$P1_ROOT` 下） | path（`extra` 空） | 绝对路径、规范化、无 `..`/控制字符；`$P1_ROOT/` 前缀；若目录存在：必须为真实目录（非符号链接），`realpath` 仍在规范化 `$P1_ROOT` 内，父目录 `realpath` 也在根内；缺失允许但词法 containment 仍须通过；符号链接/逃逸 → fail-closed | 不删除（Exporter 卸载不递归删目录） |
| `symlink` | path=链接路径，extra=目标路径 | 链接路径绝对、无 `..`/控制字符；**目标路径必须在 `$P1_ROOT` 内**（等于或前缀）、无 `..`；不要求链接路径在 `$P1_ROOT` 内 | 仅当 `path == $P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service` 且 `extra == $P1_SYSTEMD_DIR/$SERVICE_NAME.service`；若链接存在必须是符号链接且 `readlink` 等于本模块 unit（否则 fail-closed）；只删除链接本身，不删除目标；其他模块 symlink 忽略 |
| `systemd-unit` | 服务名（`extra` 空） | 名称白名单：`node_exporter.service`、`monitoring-nat-exclude.service`、内置 `exporters/*/module.conf` 的 `SERVICE_NAME.service`；**不做路径 containment** | 仅本模块 `$SERVICE_NAME.service` 且精确登记：才 `systemctl disable --now` 并移除记录；其他白名单单元忽略 |
| `user` / `group` | 名称（`extra` 空） | 名称白名单：`node_exporter` + 内置 `exporters/*/module.conf` 的 `SERVICE_USER`/`SERVICE_GROUP`；**不做路径 containment** | 仅本模块 `$SERVICE_USER`/`$SERVICE_GROUP` 且精确登记：才 userdel/groupdel 并移除记录；其他白名单名称忽略 |
| `ufw` | 规则文本（`extra` 空） | 匹配 `^allow from [^ ]+ to any port [0-9]{1,5} proto tcp$` | 忽略（不删除） |
| `iptables` | 规则文本（`extra` 空） | 匹配 `^nat POSTROUTING .+ -j ACCEPT$` | 忽略（不删除） |
| `docker-image` | 镜像名（`extra` 空） | 非空、无空白/控制字符/`\|`，匹配 `^[A-Za-z0-9._/@:-]+$` | 忽略（不删除） |
| `docker-network` | 网络名（`extra`=`created` 或空） | 名称匹配 `^[A-Za-z0-9_.-]+$` | 忽略（不删除） |
| `cron` | 任务名（`extra` 空） | 名称匹配 `^[A-Za-z0-9_.-]+$` | 忽略（不删除） |
| 其他/未知 | — | **fail-closed** | 不删除，报未知类型/损坏记录 |

### 7.3 删除授权（Exporter uninstall）
- 仅当同时满足：①本模块 `module.conf` 声明路径/名称；②manifest 精确登记该行；③通过 7.1/7.2 校验；才允许删除/移除；
- **禁止通配/递归删除**；禁止删除其他模块合法记录；禁止删除未登记路径；仅 manifest 登记 `systemd-unit|<service>.service|` 才停用服务；
- 路径 canonicalization/containment 只作用于 `file`/`dir` 与 `symlink` 的目标；`symlink` 链接本身与目标分别校验；`systemd-unit`/`user`/`group` 按白名单校验，不做路径 containment；
- 其他模块合法记录（含 `$P1_ROOT` 外的系统锚点、`ufw`/`iptables`/`docker-*`/`cron`）必须被接受并忽略，不得导致卸载拒绝。

### 7.4 全量卸载与受信边界
- 全量 `uninstall-core` 保留现有 manifest 越界/路径边界校验 + `module.conf` 派生用户/组/systemd 单元白名单（未知 `*_exporter` 拒绝）+ 根路径 containment；Exporter uninstall 与全量卸载两层规则都保留；
- `module.conf` 是受信安装包代码（会被 source），不得把不可信外部输入当 module.conf；`EXPORTER_BIN` 必须为安全 basename（禁止 `/`/`..`）；`CONFIG_FILE` 必须在 `$P1_SECRETS`/`$P1_ROOT` 下；`SERVICE_NAME/USER/GROUP` 必须为安全名称；
- 保留 E03 的 `manifest_remove ... || true` 已知限制，不夹带修复。

## 8. 文件、权限、备份与 tar 安全（C05）

| 产物 | 路径 | 权限/属主 |
|---|---|---|
| 二进制 | `$P1_RUNTIME/$EXPORTER_BIN` | 0755 root:root |
| 配置 | `$P1_SECRETS/<config>.env` | 600 root:root；既有 `$P1_SECRETS` 不改权限/属主；目录缺失才创建 700 |
| unit | `$P1_SYSTEMD_DIR/$SERVICE_NAME.service` | 644 root:root |
| 系统锚点 | `$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service`（生产默认 `/etc/systemd/system`） | 符号链接 → unit |
| 备份 | `$P1_BACKUPS/exporter-<id>-<ts>.XXXXXX/`；卸载 `exporter-uninstall-...` | 保留供恢复/审计 |
| 临时下载 | `${P1_TMP_DIR:-/tmp}/phase1-exporter-<id>.XXXXXX/` | 成功/失败回滚清理 |

**tar 解压安全（Phase 1 最小安全调整，必须可测试）**：
1. 先校验压缩包 SHA256；解压前做结构化成员校验（不得仅依赖 `tar -tvzf` 简单 grep 文本）：
   - 拒绝绝对路径、`..`、规范化后逃出临时目录的路径（含 PAX/GNU longname 的最终生效路径）；
   - 拒绝重复成员路径（同一路径出现多次，含文件/目录冲突）；
   - 仅允许普通文件与目录；拒绝符号链接、硬链接、字符/块设备、FIFO；
   - 仅安装目标二进制 `$EXPORTER_BIN`；其他普通文件（如 LICENSE/README）不得被复制/执行，随临时目录删除；若出现非预期可执行/越界成员拒绝整包；
2. 解压到全新的 `$tmp/extract`，使用 `--no-same-owner --no-same-permissions --no-overwrite-dir`（或等效安全参数）；
3. 解压后验证：遍历 `$tmp/extract` 无符号链接/非普通文件；所有路径 realpath 在 `$tmp/extract` 内；目标二进制为普通文件（`-f && ! -L`）且位于预期位置；再 `install -m 0755` 到 `$P1_RUNTIME`；
4. 下载 connect 15s/总 300s/重试 2 次/重试间隔 3s；`--bin` 离线可选 `--bin-sha256`（64 位 hex 校验保持 E05 已知限制或后续版本；本版不新增）；
5. 验收必须包含恶意 archive fixture：绝对路径、`..`、符号链接、硬链接、设备/FIFO（可构造/跳过需说明）、重复成员、PAX 长路径、解压后逃逸；全部 fail-closed 且不写目标 runtime/manifest、不逃出 fixture。

## 9. 安全契约

1. Exporter 只监听 `127.0.0.1`（module.conf + preflight + unit + `ss` 校验）；
2. 配置 600/root:root；二进制/unit root:root；unit 含四项加固；
3. 非受管同名服务/vendor unit/已启用服务/锚点 fail-closed；锚点必须为本工具符号链接；
4. 凭据不进 argv/unit ExecStart/日志/evidence/inventory；Redis 安装阶段 `module_security_extra` 检查日志/evidence/audit 无明文密码；
5. 在线固定版本 HTTPS+SHA256；离线 `--bin` 可选 `--bin-sha256`；无 `eval`/SSH/SCP；
6. 不修改/不重启 Redis 等中间件；不创建 `/opt/exporters`；不写 `/etc` 除 systemd 锚点。

## 10. 采集拓扑设计与现场验证边界（C07）

### 10.1 实现约束（已由代码/契约确定）
- Redis Exporter 只监听 `127.0.0.1:9121`（`redis/module.conf:6-7`、unit `--web.listen-address`）；
- Exporter 连接 Redis：`redis://<用户选择 127.0.0.1 或内网 IP>:16379`，密码在 600 env；Redis 不向 SERVER3 暴露；
- `install-exporter.sh` 不创建 9443 路由、不写 `middleware.tsv`/targets。

### 10.2 设计/配置声明（由现有架构与配置生成逻辑定义，非生产验收结论）
```text
设计链路：
SERVER3 Prometheus
  └─ HTTPS + mTLS（CN=prometheus）→ 目标机 OpenResty 9443
       └─ /metrics/mw/redis → http://127.0.0.1:9121/metrics
Redis Exporter（127.0.0.1:9121）──► Redis（127.0.0.1/内网 IP:16379）
```
- 依赖条件：目标机 OpenResty 9443 已部署；mTLS 客户端证书/CA/CN 正确；`middleware.tsv` 行存在且 `enabled=true`（`host=<Redis 主机> port=9121 upstream_host=127.0.0.1 route_path=/metrics/mw/redis upstream_path=/metrics`）；目标机 `apply --host` 生成路由并 reload；SERVER3 `apply` 更新 `targets/middleware.json`；
- 配置生成证据：`middleware-add` 写清单、`render-config` 生成 `routes/middleware-redis.conf` 与 targets、OpenResty 配置 `proxy_pass` 指向 `127.0.0.1:9121`；
- **现场验证边界**：SERVER3 经 9443 mTLS 实际抓取成功、认证/路由/防火墙连通性、`up{job="middleware",name="redis"}=1`、`redis_up=1`、看板/告警显示均属**现场验证项**，当前不写成已验收事实；标记 `[待现场验证]`。

### 10.3 现场验证命令与记录（验收时填写结果）
```bash
# 目标机（只读）
sudo cat /opt/monitoring/etc/openresty/routes/middleware-redis.conf
ss -lntp | grep 9121                      # 期望仅 127.0.0.1:9121
# SERVER3（mTLS 直测 9443，只读）
curl --noproxy '*' -sS -m 5 --cacert /opt/monitoring/tls/ca.crt \
  --cert /opt/monitoring/tls/prometheus.crt --key /opt/monitoring/tls/prometheus.key \
  https://<目标机IP>:9443/metrics/mw/redis | head -20
# Prometheus 查询
curl -sG http://127.0.0.1:9090/api/v1/query --data-urlencode 'query=up{job="middleware",name="redis"}'
curl -sG http://127.0.0.1:9090/api/v1/query --data-urlencode 'query=redis_up{job="middleware",name="redis"}'
```
- 验收结果字段：抓取是否成功、错误信息、执行日期/执行人；未完成前状态为 `[待现场验证]`，不得判定生产可用/GO。

## 11. 日志/审计/证据

- 日志：`$P1_LOGS/exporter-<action>-<ts>.log`；证据：`$P1_LOGS/evidence-exporter-<action>-<ts>.txt`；dry-run 不创建；
- 审计：`exporter-install(<id>)` / `exporter-verify(<id>)` / `exporter-uninstall(<id>)`；结果 `ok` / `failed-rolled-back` / `failed-rollback-incomplete`；信号中断记录信号名；
- evidence：安装成功 `exporter:installed`（id/version/sha/source/backup）；`evidence_add` 过滤凭据关键字；
- 退出码 3 时必须有 `failed-rollback-incomplete` 审计与备份路径输出。

## 12. 已知限制与 Phase 1 最小调整

### 12.1 已知限制（保留不修复）
| 编号 | 限制 | 证据 |
|---|---|---|
| E01 | 依赖公共库 `paths/lib/manifest/evidence`；Phase 1 通过 `phase2/lib` 原样复制并按脚本相对路径加载解决 | `install-exporter.sh:17-20,42-44`、`redis/module.conf:11` |
| E02 | 幂等判断未校验 manifest `symlink` 行；`--bin` 路径不存在时跳过 SHA 比较 | `install-exporter.sh:105-118` |
| E03 | **卸载回滚只恢复 active，未记录/恢复 enabled**；少量 `manifest_remove ... \|\| true` 保留 | `install-exporter.sh:206,159-178,244-253` |
| E04 | 独立 `verify` 未加载密码，`module_security_extra` 不生效（安装阶段生效） | `redis/verify.sh:17-28` |
| E05 | 仅 SHA256 无签名；`--bin-sha256` 未校验 64 位 hex | `artifact.sh:12-14`、`install-exporter.sh:22-30` |
| E06 | preflight vendor 目录未含 `/run/systemd/system` | `preflight.sh:39-44` |
| E07 | `MODULE_TITLE` 未使用；`verify.sh` 必需；`uninstall.sh` 可选但入口需 `declare -F` 守卫；`module_security_extra` 可选已守卫 | `redis/module.conf:3`、`install-exporter.sh:51-63,255`、`security.sh:43-44` |

### 12.2 Phase 1 允许的最小调整（不改变 Redis 正常行为；不含 E02～E07 修复）
1. `COMMON_DIR` 按入口脚本物理路径定位 `phase2/lib`；缺失 fail-fast（不读 CWD/环境变量）；
2. `P1_SYSTEMD_UNIT_DIR`、`P1_TMP_DIR` 支持环境变量覆盖并校验合法路径；默认值不变；
3. `load_module` fail-fast 校验必需文件/函数并报具体缺失函数名；`module_uninstall_extra` 调用前 `declare -F` 守卫；
4. `INT/TERM/HUP` trap + 幂等回滚；信号退出码规则（回滚成功 exit 1，回滚不完整 exit 3）；
5. 回滚失败/不完整退出码 3（安装/卸载）；
6. tar 安全加固（第 8 节：重复成员/PAX 最终路径/类型/安全参数/解压后验证/恶意 archive 测试）；
7. manifest 安全校验（第 7 节：manifest 文件属主/权限/格式校验；根目录记录 `dir|$P1_ROOT|` 单独校验存在/非符号链接/唯一，不检查父目录在根内；普通 `dir`/`file` 根 containment 与父目录 realpath；`symlink` 链接与目标分别校验、`systemd-unit`/`user`/`group` 白名单不做路径 containment、`ufw/iptables/docker-image/docker-network/cron` 格式校验后忽略；未知/损坏/重复/越界 fail-closed；其他模块合法 entry 不删除、不误拒）；
8. 其余 CLI/路径/输出/日志/审计/备份/安全行为与 phase1 一致。

## 13. Phase 1 验收与变更控制

**验收（全部满足才进入下一步）**：
1. `phase2/modules/exporter-framework/` 按本契约实现；`phase2/lib/` 4 文件与 phase1 基线一致；`COMMON_DIR` 不依赖 CWD/环境变量；
2. **28 项 parity 断言**在 phase2 模块上全部 PASS；
3. 失败/安全/回滚测试：
   - 非受管锚点 fail-closed、`redis_up=0` 拒绝、curl 500 自动回滚、卸载清理/备份、uninstall-core 白名单；
   - 回滚失败场景 exit 3 + `failed-rollback-incomplete` 审计；
   - INT/TERM/HUP trap 幂等、信号中断退出码与审计；
   - tar 恶意 fixture（绝对/`..`/符号链接/硬链接/设备/FIFO/重复成员/PAX 长路径/解压后逃逸）全部拒绝且无越界写入；
   - manifest 篡改 fixture（权限/属主/格式/未知类型/越界路径/符号链接逃逸/重复/损坏）fail-closed；合法 manifest 正常；
   - **混合 Manifest 测试（r3 必测）**：清单同时包含本模块正常 `file`（二进制/配置/unit）、`symlink`（`/etc/systemd/system/<service>` → 本模块 unit）、`systemd-unit`（本模块 service）、`user`/`group`（本模块名）+ 其他模块合法 `ufw`、`iptables`、`docker-network`、`docker-image`、`cron`、其他 `file`/`dir`（`$P1_ROOT` 内）与合法其他 systemd 锚点；执行 Exporter 卸载：只删除本模块授权记录，其他模块记录全部保留，**不因系统锚点在 `$P1_ROOT` 外而拒绝卸载**；非法/未知类型仍 fail-closed；
   - **根目录 Manifest 兼容测试（r4 必测）**：清单包含正常根目录记录 `dir|$P1_ROOT|` 与 `$P1_ROOT` 下普通子目录记录（如 `dir|$P1_ROOT/etc/...|`），以及本模块/其他模块记录；执行 Exporter 卸载必须正常通过 Manifest 校验，**不能因 `$P1_ROOT` 的父目录（如 `/opt`）在 `$P1_ROOT` 外而拒绝**；负向用例：根目录记录缺失、重复、路径不等于规范化 `$P1_ROOT`、`$P1_ROOT` 为符号链接或解析异常、根目录记录类型错误、普通子目录为符号链接/逃逸、`file` 路径等于 `$P1_ROOT` 或 `..` 越界 → 全部 fail-closed，不得为了放行根目录而放宽整体边界；
   - fixture 隔离：`P1_ROOT`/`P1_SYSTEMD_UNIT_DIR`/`P1_TMP_DIR` 全在 fixture；stub 系统命令；断言未写真实 `/etc/systemd/system`、真实用户/组、宿主机 `/tmp`；fixture 的 manifest 需为 600 且通过属主桩模拟 root（真实生产由 root 创建 600）；
   - 缺失必需函数（如 `module_verify_extra`）在 `load_module` 阶段 fail-fast 报具体函数名；
4. `phase1/` 未修改（基线 96/96 排除 `docs/temp/` PASS）；不切生产入口/不部署；
5. 代码人类可读：清晰函数/中文注释/失败信息与回滚审计完整；
6. 采集拓扑按第 10 节单独做现场验证并记录结果；未验证前标记 `[待现场验证]`，不作为 Phase 1 代码验收替代。

**变更控制**：
- 本修订稿经人工确认后定稿 `FROZEN v1.0`；任何行为/CLI/路径/退出码/安全边界变化需升版本（v1.1/v2）+ 更新契约/测试 + 评审；
- 确认前不开始 Phase 1；不在 Phase 1 夹带 E02～E07 修复或新功能。

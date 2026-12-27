# Exporter Framework 冻结契约 v1.0（Phase 0.3）

> 状态：**已被交叉审查；本文件为原始冻结候选（历史稿）；修订稿见 `exporter-framework-contract-v1.0-revision-draft.md`（待人工确认；确认前不得开始 Phase 1）**
> 适用：`phase2/modules/exporter-framework/`（从 `phase1/deploy/install/install-exporter.sh` + `exporters/common/*` + `exporters/redis/*` 抽取）
> 依据：`phase2/analysis/exporter-framework-dependency-audit.md`、`phase2/analysis/phase0.1-baseline-audit.md`；phase1 基线 96 文件（排除 `docs/temp/`）
> 约束：Phase 1 只做行为等价抽取；**不修改 phase1、不切生产入口、不部署 `/opt/monitoring`、不夹带新功能**。

## 1. 范围与非目标

**范围内**：
- Exporter 总入口 `list/install/verify/uninstall`；
- 公共能力：预检查、获取与 SHA256 校验、备份与失败回滚、安全审计、systemd 安装；
- Redis 组件模块（v1.100.0 在线下载/离线 `--bin`、端口 9121、`redis_up=1`）；
- 最小公共依赖：`phase2/lib/{paths,lib,manifest,evidence}.sh`（从 phase1 基线原样复制，保持函数/变量行为不变；Phase 2 再正式模块化公共库）。

**非目标（v1 不做）**：
- 新增 Exporter 组件（MySQL/Kafka 等）；Windows/K8s Adapter；Poll/Redis 同步；性能/业务监控；
- 不修复依赖审计中 E02～E07 的已知限制（行为保持；单独立项修复）；
- 不改 `phase1/` 任何文件；不自动更新 `phase1` 基线；不切换生产入口；不执行真实生产安装。

## 2. CLI 契约

```text
install-exporter.sh [全局选项] list
install-exporter.sh [全局选项] install <component> [--bin <path>] [--bin-sha256 <sha256>]
install-exporter.sh [全局选项] verify <component>
install-exporter.sh [全局选项] uninstall <component>
```

| 项 | 冻结规则 |
|---|---|
| 全局选项 | `--root <dir>`、`--dry-run`、`--yes|-y`、`-h|--help`；可出现在动作前后（沿用现有解析） |
| 组件名 | `^[a-z][a-z0-9_-]{1,31}$`；只从 `exporters/<component>/` 加载 |
| `list` | 扫描 `exporters/*/module.conf`，每行输出组件/版本/二进制/监听/安装状态；无需 root |
| `install` | 支持 `--bin` 离线（可选 `--bin-sha256`）；无外网/无 `--bin` 且 module.conf 无 URL/SHA 时 fail-closed |
| `verify` | 需 root；执行安全审计 + 组件校验；不改文件（除日志/evidence） |
| `uninstall` | 需 root；`--dry-run` 只打印计划；实际执行前备份、失败回滚；只删 manifest 登记产物 |
| `--dry-run` | 不写配置/二进制/unit/manifest/备份，不创建服务/用户组；`install` 仍执行预检查（需基础命令）并打印计划；`uninstall` 只打印计划；不创建日志/evidence |
| 退出码 | `0`：成功/list/help/dry-run；`1`：参数/预检查/下载/校验/安全审计/回滚失败（`die` 统一 exit 1）；不引入其他退出码 |
| 输出 | stdout：`[成功]`/`[计划]`/`[DRY-RUN]` 等；stderr：`[失败]`/`[注意]`；失败输出原因/查哪里/修复建议/日志/证据 |
| 未知参数/缺值 | `die` 输出原因并 exit 1 |

## 3. 模块目录与加载契约

```text
phase2/modules/exporter-framework/
├── install-exporter.sh
└── exporters/
    ├── common/{preflight,artifact,backup,security,systemd}.sh
    └── <component>/
        ├── module.conf        # 必需
        ├── install.sh         # 必需
        ├── verify.sh          # 可选；存在则 source
        ├── uninstall.sh       # 可选；存在则 source
        └── *.tpl              # 组件模板（unit/env）
```

**`module.conf` 必需变量**（沿用 Redis 模块实际使用）：
`MODULE_ID`、`MODULE_TITLE`（保留兼容）、`EXPORTER_BIN`、`EXPORTER_VERSION`、`LISTEN_ADDR`（必须 `127.0.0.1`）、`LISTEN_PORT`、`SERVICE_NAME`、`SERVICE_USER`、`SERVICE_GROUP`、`CONFIG_FILE`、`UNIT_TEMPLATE`、`ENV_TEMPLATE`、`DOWNLOAD_URL_AMD64`、`DOWNLOAD_SHA256_AMD64`、`DOWNLOAD_URL_ARM64`、`DOWNLOAD_SHA256_ARM64`。

**组件函数契约**：
- 必需：`module_prompts`、`module_write_config`、`module_render_config`、`module_render_unit`、`module_verify_extra`；
- 可选：`module_security_extra`（缺失时跳过）、`module_uninstall_extra`（缺失时跳过）；
- 模块函数只通过公共函数/变量与总入口协作；不得 `exit` 替代 `die`（保持失败可回滚/可审计）；不得写模块声明之外的文件。

**公共依赖**：
- 总入口 source `COMMON_DIR/{paths,lib,manifest,evidence}.sh`（`COMMON_DIR` 默认为 `phase2/lib`；Phase 1 抽取时原样复制 4 个基线文件到 `phase2/lib/`，不修改内容）；
- 公共库提供：`die/ok/say/warn/info/skip`、`need_root/need_cmd/validate_port/p1_lock/p1_init_files/audit_log/render_tpl/normalize_root`、`manifest_add/manifest_has/manifest_remove`、`evidence_add` 等；Phase 1 不改变这些函数语义。

## 4. 生命周期契约（行为等价）

### 4.1 `install <component>`

1. `load_module` → `need_root`（dry-run 跳过）→ `exporter_preflight`；
2. 幂等判断：二进制存在且服务 active、本机 `/metrics` 200、manifest 含 binary/config/unit/systemd-unit、离线 `--bin` 时 SHA 一致、安全审计+组件校验通过 → 跳过并 exit 0；
3. `module_prompts`；dry-run 打印计划退出；
4. `p1_lock` → `exporter_backup_init`（备份失败即 die，不改受管文件）→ `INSTALL_IN_PROGRESS=1` + `trap rollback_on_exit EXIT`；
5. 安装二进制 → 用户/组 → 配置（600）→ systemd（unit/符号链接/daemon-reload/enable/restart）→ 组件校验 → 安全审计；
6. 成功：`INSTALL_IN_PROGRESS=0`、`audit_log exporter-install(<id>) ok`、`evidence_add exporter:installed`。

任一步失败：EXIT trap 清理临时目录，执行 `exporter_rollback`（停用/删除本次产物、恢复旧二进制/配置/unit/锚点/manifest、删除本次新建用户/组、按原 active/enabled 恢复旧服务），写 `exporter-install(<id>) failed-rolled-back|failed-rollback-incomplete` 审计；保留备份目录；exit 1。

### 4.2 `verify <component>`

`load_module` → `need_root` → `p1_init_files` → `exporter_security_audit` → `module_verify_extra` → `audit_log exporter-verify(<id>) ok` → exit 0；任一失败 die exit 1。

### 4.3 `uninstall <component>`

- dry-run 只打印计划退出；
- 实际：`p1_lock` → 创建备份目录并备份现有二进制/配置/unit/manifest（失败即 die，未修改任何受管文件）→ 记录原符号链接目标/原 active → 仅 manifest 登记 `systemd-unit` 时停用服务（失败 die+回滚）→ `trap uninstall_rollback_on_exit EXIT` → 按 manifest 精确删除文件/符号链接/systemd-unit → `daemon-reload` → 删除 manifest 登记 user/group（失败保留记录）→ 空 `$P1_SECRETS` 目录 rmdir → 模块额外清理 → `audit_log exporter-uninstall(<id>) ok`；
- 任一步失败：trap 从卸载备份恢复文件/符号链接/manifest/原 active 服务，写 `exporter-uninstall(<id>) failed-rolled-back` 审计，exit 1。

## 5. 文件/权限/备份契约

| 产物 | 路径 | 权限/属主 |
|---|---|---|
| 二进制 | `$P1_RUNTIME/$EXPORTER_BIN` | 0755 root:root |
| 配置 | `$P1_SECRETS/<config>.env`（Redis: `redis_exporter.env`） | 600 root:root；既有 `$P1_SECRETS` 不改权限/属主；仅目录缺失时创建 700 |
| systemd unit | `$P1_SYSTEMD_DIR/$SERVICE_NAME.service` | 644 root:root |
| 系统锚点 | `/etc/systemd/system/$SERVICE_NAME.service` | 符号链接 → `$P1_SYSTEMD_DIR/$SERVICE_NAME.service` |
| 用户/组 | `$SERVICE_USER` / `$SERVICE_GROUP` | `useradd --no-create-home --shell /usr/sbin/nologin --gid <group>` |
| 备份 | `$P1_BACKUPS/exporter-<id>-<ts>.XXXXXX/`；卸载 `$P1_BACKUPS/exporter-uninstall-<id>-<ts>.XXXXXX/` | 目录由 mktemp 创建；保留到人工清理/`clean` |
| 临时下载 | `/tmp/phase1-exporter-<id>.XXXXXX/` | 成功/失败回滚清理 |
| manifest 记录 | `file|二进制|`、`file|配置|`、`file|unit|`、`symlink|锚点|unit|`、`systemd-unit|<service>.service|`、`user|用户|`、`group|组|`（仅新建时） | 通过 `manifest_add` 写入 |

**禁止**：写 Redis/中间件配置、修改非受管同名服务/unit/锚点、创建 `/opt/exporters`、写 `/etc` 其他位置（除 systemd 锚点）。

## 6. 安全契约（必须全部满足）

1. 只监听 `127.0.0.1`（module.conf + preflight 校验 + unit 参数 + `ss` 校验）；
2. 配置 600/root:root；二进制/unit 属主 root:root；unit 含 `NoNewPrivileges=true`、`ProtectSystem=full`、`ProtectHome=true`、`PrivateTmp=true`；
3. 非受管同名服务/vendor unit/已启用服务/锚点 → fail-closed 拒绝覆盖/停用；锚点必须是本工具 unit 的符号链接；
4. 凭据不进 argv、unit `ExecStart`、日志、evidence、inventory；`evidence_add` 过滤关键字；Redis 安装阶段 `module_security_extra` 检查日志/evidence/audit 无明文密码；
5. 在线下载固定版本 HTTPS + SHA256；离线 `--bin` 可选 `--bin-sha256`；下载 connect 15s/总 300s/重试 2 次；tar 拒绝绝对路径/`..`/符号链接成员；
6. 无 `eval`、无 SSH/SCP、不修改/不重启 Redis 等中间件；
7. 卸载只删 manifest 登记且白名单允许的产物；仅 manifest 登记 systemd-unit 时停用服务。

## 7. 日志/审计/证据契约

- 日志：`$P1_LOGS/exporter-<action>-<ts>.log`；证据：`$P1_LOGS/evidence-exporter-<action>-<ts>.txt`（由 `p1_init_files` 创建；dry-run 不创建）；
- 审计：`$P1_AUDIT_LOG` 记录 `exporter-install(<id>)` / `exporter-verify(<id>)` / `exporter-uninstall(<id>)`，结果 `ok` / `failed-rolled-back` / `failed-rollback-incomplete`；
- evidence：安装成功 `exporter:installed`（含 id/version/sha/source/backup）；`evidence_add` 过滤 password/secret/token 等关键字；
- 失败输出包含原因、查哪里、修复建议、日志/证据路径、备份路径（如有）。

## 8. 已知限制（v1 保留，不夹带修复）

| 编号 | 限制 | 处理 |
|---|---|---|
| E02 | 幂等判断未校验 manifest `symlink` 行；`--bin` 路径不存在时跳过 SHA 比较 | Phase 1 保持；后续单独立项 |
| E03 | 卸载回滚只恢复 active，未记录/恢复 enabled-but-inactive；少量 `manifest_remove ... || true` | Phase 1 保持；后续单独立项 |
| E04 | 独立 `verify` 未加载密码，`module_security_extra` 不生效（安装阶段生效） | 文档明确；后续评估 |
| E05 | 仅 SHA256 无签名；`--bin-sha256` 未校验 64 位 hex | 高安全环境用离线包/固定哈希；后续增强 |
| E06 | preflight vendor 目录未含 `/run/systemd/system` | 后续增强 |
| E07 | `MODULE_TITLE` 未使用；可选钩子缺失时静默跳过 | 契约保留可选钩子语义 |

## 9. Phase 1 验收与冻结变更控制

**Phase 1 抽取验收（全部满足才允许进入下一步）**：
1. `phase2/modules/exporter-framework/` 实现本契约；`phase2/lib/` 4 个公共文件与 phase1 基线一致；
2. **28 项 parity 断言**（`phase2/tests/cases/03-exporter-framework.sh` 同等覆盖）在 phase2 模块上全部 PASS；
3. 失败/安全/回滚场景测试通过：非受管锚点 fail-closed、`redis_up=0` 拒绝、curl 500 自动回滚（文件/manifest/用户组/备份/审计）、卸载清理与备份、uninstall-core 白名单（允许 `redis_exporter`/拒绝未知 `evil_exporter`）；
4. 不修改 `phase1/`（基线检查仍 PASS 96/96 排除 `docs/temp/`）；不切生产入口、不部署生产；
5. 代码保持人类可读：清晰函数/中文注释/不引入隐晦技巧；失败信息/回滚/审计与 phase1 行为一致。

**变更控制**：
- 本契约为 v1.0 冻结；任何行为/CLI/路径/退出码/安全边界变化必须：新增版本（v1.1/v2）、更新本契约与测试、独立评审后实施；
- 不在 Phase 1 夹带 E02～E07 修复或新功能；
- 人工确认本契约无遗漏后，才进入 Phase 1 代码抽取。

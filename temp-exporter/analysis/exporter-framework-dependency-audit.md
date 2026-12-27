# Phase 0.2：Exporter 框架独立依赖审计报告

> 审计对象（只读）：
> - `phase1/deploy/install/install-exporter.sh`
> - `phase1/deploy/install/exporters/common/{preflight,artifact,backup,security,systemd}.sh`
> - `phase1/deploy/install/exporters/redis/{module.conf,install.sh,verify.sh,uninstall.sh,*.tpl}`
> 目标：逐行理清函数、变量、source 依赖、文件写入、外部命令、生命周期与安全边界，为 Phase 0.3 契约冻结和 Phase 1 抽取提供依据；**不修改 phase1**。

## 1. 文件与职责

| 文件 | 行数 | 职责 |
|---|---:|---|
| `deploy/install/install-exporter.sh` | 271 | 独立总入口：`list/install/verify/uninstall`、参数解析、模块加载、安装/卸载事务与回滚 |
| `exporters/common/preflight.sh` | 75 | 环境预检查、非受管同名服务/锚点保护、端口检查、创建系统用户/组 |
| `exporters/common/artifact.sh` | 47 | 获取二进制：在线下载+校验或 `--bin` 离线；安装到 `$P1_RUNTIME` |
| `exporters/common/backup.sh` | 73 | 安装前备份、失败自动回滚（恢复旧文件/旧服务/manifest） |
| `exporters/common/security.sh` | 50 | 安全审计：权限/属主/unit 加固/锚点/监听/自测/日志脱敏钩子 |
| `exporters/common/systemd.sh` | 18 | 渲染 unit、符号链接、manifest 登记、daemon-reload/enable/restart |
| `exporters/redis/module.conf` | 18 | Redis 模块元数据：v1.100.0、amd64/arm64 URL+SHA256、端口 9121、用户/服务/配置路径/模板 |
| `exporters/redis/install.sh` | 66 | Redis 交互（地址/端口/密码）、secrets 配置渲染、unit 渲染 |
| `exporters/redis/verify.sh` | 28 | `redis_up == 1` 校验 + 日志/证据密码泄露检查钩子 |
| `exporters/redis/uninstall.sh` | 6 | 仅打印说明（无额外资源） |
| `exporters/redis/redis_exporter.service.tpl` | 20 | systemd unit（User/Group/EnvironmentFile/ExecStart/四项加固） |
| `exporters/redis/redis_exporter.env.tpl` | 2 | 600 配置模板（`REDIS_PASSWORD`） |

## 2. 函数清单（定义与职责）

| 文件:行 | 函数 | 职责 |
|---|---|---|
| `install-exporter.sh:23` | `usage` | 打印头部注释用法并 exit 0 |
| `install-exporter.sh:51` | `load_module` | 校验组件名正则、加载 `module.conf`、`install.sh`、`verify.sh`、`uninstall.sh` |
| `install-exporter.sh:67` | `rollback_on_exit` | 安装失败 EXIT trap：清理下载临时目录、调用 `exporter_rollback`、写失败审计 |
| `install-exporter.sh:81` | `cmd_list` | 扫描 `exporters/*/module.conf`（子 shell source）显示版本/端口/是否已安装 |
| `install-exporter.sh:100` | `cmd_install` | 预检查→幂等判断→模块交互→锁→备份→trap→安装二进制/用户组/配置/systemd→组件校验→安全审计→审计/evidence |
| `install-exporter.sh:149` | `cmd_verify` | 加载模块→安全审计→组件校验→审计 |
| `install-exporter.sh:159` | `uninstall_rollback_on_exit` | 卸载失败 EXIT trap：恢复备份二进制/配置/unit/符号链接/manifest，恢复原 active 服务 |
| `install-exporter.sh:182` | `cmd_uninstall` | 卸载前备份（失败即 die）→仅受管服务停用→按 manifest 精确删除→恢复/清理→审计 |
| `install-exporter.sh`（`cmd_uninstall` 内） | `remove_manifest_path` | 仅删除 manifest 登记项；删除成功后才移除 manifest 记录 |
| `common/preflight.sh:4` | `exporter_preflight` | root/命令/架构/监听地址/端口/非受管同名服务/vendor unit/锚点/端口占用检查 |
| `common/preflight.sh:59` | `exporter_ensure_user_group` | 按需创建组/用户（记录是否新建/已存在，manifest_add） |
| `common/artifact.sh:4` | `exporter_install_binary` | 离线安装或在线下载+SHA256+tar 安全校验→安装到 `$P1_RUNTIME/$EXPORTER_BIN`，manifest_add |
| `common/backup.sh:4` | `exporter_backup_init` | 创建备份目录，备份旧二进制/配置/unit/锚点（符号链接或普通文件）/manifest，记录 active/enabled |
| `common/backup.sh:26` | `exporter_rollback` | 停用/删除本次产物，恢复旧文件/锚点/manifest，删除新建用户/组，恢复旧服务状态，返回失败项 |
| `common/security.sh:4` | `exporter_security_audit` | 配置 600/属主 root:root、unit ExecStart 无凭据关键字、四项加固、锚点 readlink、服务 active、仅监听 127.0.0.1、本机 `/metrics` 200、调用 `module_security_extra` |
| `common/systemd.sh:4` | `exporter_install_systemd` | 渲染 unit/644/manifest_add/符号链接/manifest_add/systemd-unit/daemon-reload/enable/restart |
| `redis/install.sh:4` | `module_prompts` | 交互选择 Redis 地址(1 回环/2 内网 IP)、端口[16379]、隐藏输入密码（dry-run 跳过密码） |
| `redis/install.sh:34` | `module_write_config` | 仅当 `$P1_SECRETS` 不存在时创建 700；渲染 600 配置；manifest_add |
| `redis/install.sh:47` | `module_render_config` | 渲染 env 模板（密码经 `\`/`"` 转义） |
| `redis/install.sh:55` | `module_render_unit` | 渲染 unit 模板（二进制/用户/组/ENV/Redis 地址端口/监听地址端口） |
| `redis/verify.sh:4` | `module_verify_extra` | curl 本机 `/metrics`，要求含 `redis_up` 且值 `==1`，否则 die |
| `redis/verify.sh:17` | `module_security_extra` | 若当前环境有 `REDIS_PASSWORD`，检查安装日志/evidence/audit 是否含明文 |
| `redis/uninstall.sh:4` | `module_uninstall_extra` | 仅 info 提示；不修改 Redis 配置/服务 |

## 3. Source 依赖关系

```text
install-exporter.sh
  ├─ source ../common/paths.sh            (17, 42)  # 两次：先读 --root，再按规范化根重载
  ├─ source ../common/lib.sh              (18, 43)
  ├─ source ../common/manifest.sh         (19, 44)
  ├─ source ../common/evidence.sh         (20)      # 仅首次加载
  ├─ for cf in exporters/common/*.sh      (65)      # preflight/artifact/backup/security/systemd
  └─ load_module:
       ├─ source exporters/<组件>/module.conf
       ├─ source exporters/<组件>/install.sh
       ├─ source exporters/<组件>/verify.sh
       └─ source exporters/<组件>/uninstall.sh
```

模块目录约定（`load_module:51-63`）：
- 组件名：`^[a-z][a-z0-9_-]{1,31}$`；
- 必须存在 `module.conf`、`install.sh`；`verify.sh`/`uninstall.sh` 可选（存在则 source）；
- `module.conf` 使用 `$P1_SECRETS` 等公共变量（`redis/module.conf:11`）。

**公共库依赖清单**：
- `paths.sh`：`P1_ROOT`、`P1_RUNTIME`、`P1_SECRETS`、`P1_SYSTEMD_DIR`、`P1_SYSTEMD_UNIT_DIR`、`P1_BACKUPS`、`P1_LOGS`、`P1_STATE`、`P1_MANIFEST`、`P1_AUDIT_LOG`、`P1_ETC`、`P1_RUN`、`P1_ACTION` 等；
- `lib.sh`：`die`、`ok`、`say`、`warn`、`info`、`skip`、`need_root`、`need_cmd`、`validate_port`、`p1_lock`、`p1_init_files`、`audit_log`、`render_tpl`、`normalize_root`、`evidence` 相关；
- `manifest.sh`：`manifest_add`、`manifest_has`、`manifest_remove`、`manifest_init`、`manifest_entries`；
- `evidence.sh`：`evidence_add`。

## 4. 全局/模块变量

| 作用域 | 变量 | 说明 |
|---|---|---|
| 总入口 | `SCRIPT_DIR`、`EXPORTERS_DIR`、`MODULE_DIR`、`ACTION`、`MODULE` | 路径/动作/组件 |
| 总入口 | `P1_ROOT`、`P1_DRY_RUN`、`P1_YES`、`P1_ACTION`、`P1_ROLE`、`P1_HOST_NAME`、`P1_LOG_FILE`、`P1_EVIDENCE_FILE` | 公共上下文 |
| 总入口 | `EXPORTER_OFFLINE_BIN`、`EXPORTER_BIN_SHA_EXPECTED` | `--bin` / `--bin-sha256` |
| 总入口 | `BK_EXPORTER`、`INSTALL_IN_PROGRESS`、`EXPORTER_TMP_DIR` | 安装备份/回滚状态/下载临时目录 |
| 总入口 | `BK_UNINSTALL`、`UNINSTALL_IN_PROGRESS`、`UNINSTALL_SERVICE_WAS_ACTIVE`、`UNINSTALL_SYMLINK_TARGET` | 卸载备份/回滚状态 |
| 公共 | `EXPORTER_ARCH`、`EXPORTER_BIN_SHA`、`USER_CREATED`/`USER_EXISTED`/`GROUP_CREATED`/`GROUP_EXISTED` | 预检查/产物校验/用户组状态 |
| 公共 | `BIN_EXISTED`/`CONFIG_EXISTED`/`UNIT_EXISTED`/`SYMLINK_EXISTED`/`ANCHOR_TYPE`/`MANIFEST_EXISTED`/`SERVICE_WAS_ACTIVE`/`SERVICE_WAS_ENABLED` | 备份/回滚状态 |
| 模块（Redis） | `MODULE_ID`、`EXPORTER_BIN`、`EXPORTER_VERSION`、`LISTEN_ADDR`、`LISTEN_PORT`、`SERVICE_NAME`、`SERVICE_USER`、`SERVICE_GROUP`、`CONFIG_FILE`、`UNIT_TEMPLATE`、`ENV_TEMPLATE`、`DOWNLOAD_URL_*`、`DOWNLOAD_SHA256_*` | module.conf 声明 |
| 模块（Redis） | `REDIS_ADDR`、`REDIS_PORT`、`REDIS_PASSWORD`、`REDIS_PASSWORD_ESC`、`SECRETS_DIR_CREATED` | 交互/配置渲染/回滚清理 secrets 目录标记 |

> 模块契约要求：模块函数应使用 `local` 局部变量，避免污染总入口全局；目前 `install-exporter.sh` 公共状态主要靠全局变量传递（抽取时保持兼容，不改变行为）。

## 5. 文件写入与外部命令

### 5.1 写入目标（只读审计）

| 路径/对象 | 写入阶段 | 证据 |
|---|---|---|
| `$P1_RUNTIME/$EXPORTER_BIN`（0755） | 安装/回滚恢复 | `artifact.sh:10,41`、`backup.sh:35` |
| `$P1_SECRETS/$CONFIG`（600；目录仅缺失时 700） | 配置/回滚恢复 | `redis/install.sh:35-44`、`backup.sh:36` |
| `$P1_SYSTEMD_DIR/$SERVICE_NAME.service`（644） | systemd 渲染/回滚恢复 | `systemd.sh:7-9`、`backup.sh:37` |
| `/etc/systemd/system/$SERVICE_NAME.service` 符号链接 | systemd 安装/回滚恢复 | `systemd.sh:10-11`、`backup.sh:39-40` |
| `$P1_BACKUPS/exporter-<id>-<ts>.XXXXXX/` | 安装前备份 | `backup.sh:7-18` |
| `$P1_BACKUPS/exporter-uninstall-<id>-<ts>.XXXXXX/` | 卸载前备份 | `install-exporter.sh:189-200` |
| `$P1_MANIFEST`（`manifest.list`） | manifest_add/remove/恢复快照 | `manifest.sh`、`backup.sh:45-48`、`install-exporter.sh:222-253` |
| `$P1_LOGS/exporter-*`、`$P1_LOGS/audit.log`、evidence | 日志/审计/证据 | `lib.sh:p1_init_files/audit_log`、`evidence.sh`、`install-exporter.sh:143-144,155,260` |
| `/tmp/phase1-exporter-<id>.XXXXXX/` | 在线下载/解压临时目录（成功/回滚清理） | `artifact.sh:25-37`、`install-exporter.sh:69` |
| 系统用户/组、systemd 服务状态 | useradd/groupadd/userdel/groupdel、systemctl | `preflight.sh:65-72`、`backup.sh:52-64`、`install-exporter.sh:213-253` |

**明确不写**：Redis 配置/数据、Redis 服务、其他 Exporter 的产物、非受管同名服务/文件/锚点。

### 5.2 外部命令

- 文件/文本：`awk`、`sed`、`grep`、`find`、`sha256sum`、`stat`、`readlink`、`install`、`cp`、`rm`、`mkdir`、`chmod`、`ln`、`mktemp`、`tar`、`hostname`、`sleep`；
- 网络：`curl`（下载 release 包、本机 `/metrics` 自测；`--noproxy '*'`）；
- 系统：`systemctl`（daemon-reload/enable/restart/disable/is-active/is-enabled/show）、`ss`、`getent`、`id`、`useradd`/`groupadd`/`userdel`/`groupdel`、`need_root`（EUID 检查）；
- 无 `eval`；无 `scp/ssh`；无 Docker 调用。

## 6. 生命周期与退出码/日志/回滚

### 6.1 `install <组件>` 顺序

1. `load_module` → `exporter_preflight`（`install-exporter.sh:101-102`）：非 root 拒绝；校验架构/命令/监听地址=127.0.0.1/端口；非受管同名服务、vendor unit、已启用服务、锚点 fail-closed；端口占用检查；
2. `p1_init_files`；若已安装且服务 active、`/metrics` 200、manifest 完整、离线 SHA 一致、安全审计+组件校验通过 → 幂等跳过（`:105-118`）；
3. `module_prompts`（dry-run 跳过密码）；`--dry-run` 只打印计划退出（`:119-128`）；
4. `p1_lock` → `exporter_backup_init`（备份失败即 die）→ `INSTALL_IN_PROGRESS=1` + `trap rollback_on_exit EXIT`（`:130-135`）；
5. `exporter_install_binary` → `exporter_ensure_user_group` → `module_write_config` → `exporter_install_systemd` → `module_verify_extra` → `exporter_security_audit`（`:136-141`）；
6. 成功：`INSTALL_IN_PROGRESS=0`、`audit_log exporter-install(<id>) ok`、`evidence_add exporter:installed`（`:142-144`）。

任一步 `die` → EXIT trap `rollback_on_exit`：清理临时目录，调用 `exporter_rollback`，写 `failed-rolled-back` 或 `failed-rollback-incomplete` 审计。

### 6.2 `verify <组件>`

`load_module` → `need_root` → `p1_init_files` → `exporter_security_audit` → `module_verify_extra` → `audit_log exporter-verify ok`（`:149-156`）。

### 6.3 `uninstall <组件>`

`--dry-run` 只打印计划；实际：`p1_lock` → 创建备份目录并备份二进制/配置/unit/manifest（失败即 die，不改受管文件）→ 记录原符号链接目标/原服务 active → 仅 manifest 登记 `systemd-unit` 时 `systemctl disable --now`（失败 die+回滚）→ `trap uninstall_rollback_on_exit EXIT` → 按 manifest 逐项删除文件/符号链接/systemd-unit → `daemon-reload` → 删除 manifest 登记的 user/group（失败保留记录）→ 空 secrets 目录 rmdir → `module_uninstall_extra` → `audit_log exporter-uninstall ok`。

### 6.4 退出码与日志/审计

| 结果 | 退出码 | 输出/记录 |
|---|---|---|
| `list`/`--help`/dry-run 计划 | 0 | stdout 打印；dry-run 不写文件/日志 |
| 安装/校验/卸载成功 | 0 | stdout `[成功]`；日志 `$P1_LOGS/exporter-<action>-*.log`；审计 `audit.log`；evidence（安装/卸载） |
| 失败（预检查/校验/下载/安全审计/回滚失败） | 1 | `die` 输出原因/查哪里/修复建议/日志/证据；失败回滚审计；保留备份目录 |

## 7. 安全边界（当前实现事实）

- 只监听 `127.0.0.1`（module.conf + preflight 强制 + unit 参数 + security ss 校验）；
- 配置 600/root:root；二进制/unit root:root；unit 四项加固；systemd 锚点必须指向本工具 unit；
- 不覆盖非受管同名服务/二进制/配置/unit/锚点/vendor unit；卸载只停受管服务、只删 manifest 登记项；
- 不改 Redis 配置、不重启 Redis；安装失败自动回滚文件/manifest/新建用户组/旧服务状态；
- 凭据不写 argv/unit ExecStart；`evidence_add` 过滤 password/secret/token；Redis 安装阶段 `module_security_extra` 检查日志/evidence/audit 是否含明文密码；
- 在线下载 HTTPS + SHA256（module.conf 固定 v1.100.0）；离线 `--bin` 可选 `--bin-sha256`；tar 拒绝绝对路径/`..`/符号链接成员；
- 下载超时：connect 15s、总 300s、重试 2 次、重试间隔 3s。

## 8. 抽取 Phase 1 前需注意的依赖/边界（审计发现）

| 编号 | 级别 | 事实 | 对抽取的影响 |
|---|---|---|---|
| E01 | P2（依赖） | 框架依赖 `deploy/common/{paths,lib,manifest,evidence}.sh`（`install-exporter.sh:17-20,42-44`；`redis/module.conf:11` 用 `$P1_SECRETS`） | 抽取到 `phase2/modules/exporter-framework/` 时必须决定：先提供 `phase2/lib` 兼容层，或通过 `COMMON_DIR` 显式依赖；不能隐式依赖 `phase1` 相对路径 |
| E02 | P3 | `cmd_install` 幂等判断未校验 manifest `symlink` 行；`--bin` 路径不存在时跳过离线 SHA 比较（`:105-118`） | Phase 1 行为保持；作为已知限制记录，不夹带修复 |
| E03 | P3 | 卸载回滚只记录/恢复 `active`，未记录 `enabled`（`install-exporter.sh:206`、`159-178`）；`manifest_remove ... || true`（`:244-253`） | 同上，Phase 1 保持兼容；后续单独修复 |
| E04 | P3 | `verify` 独立执行时未加载 `REDIS_PASSWORD`，`module_security_extra` 实际 no-op | 文档明确“密码泄露检查在安装阶段生效”；后续可评估安全读取 600 配置 |
| E05 | P3 | 下载包仅 SHA256，无 GPG/minisign 签名；`--bin-sha256` 未校验 64 位 hex 格式 | 契约记录为已知限制；高安全环境用离线包/固定哈希 |
| E06 | P3 | `preflight` vendor 目录检查未含 `/run/systemd/system`（`:39-44`） | 契约记录已知边界；后续独立修复 |
| E07 | P3 | `module.conf` 中 `MODULE_TITLE` 未被使用；模块钩子缺失时静默跳过（`verify.sh/uninstall.sh` 可选） | 契约明确可选钩子行为 |

## 9. 结论

- Exporter 框架是当前 phase1 中**边界最清晰、最适合先抽取**的模块；
- 抽取最小依赖集：`install-exporter.sh` + `exporters/common/*` + `exporters/redis/*` + 公共库 4 个文件（`paths/lib/manifest/evidence`）；
- 抽取 Phase 1 必须保持行为等价（28 项 exporter 回归断言 + 失败/回滚/安全测试），且**不修改 phase1、不切生产**；
- 上述 E02～E07 为已知限制，Phase 1 抽取默认不夹带行为修复；如需修复应单独立项/更新契约与测试。

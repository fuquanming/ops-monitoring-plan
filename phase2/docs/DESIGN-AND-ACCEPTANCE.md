# 监控平台重构（`phase2/` 工程）设计、契约与验收（合并文档）

> **阶段命名（定稿）**：本文一律写 **M0～M4**。对照：M0 = 原 Phase 0 / Phase 0.3（已合并，设计基线 v1.0 冻结）、M1 = 原 Phase 1（已验收）、M2 = 原 Phase 2（进行中）、M3 = 原 Phase 3、M4 = 原 Phase 4。子步骤写 `M2-0`…`M2-6`；门禁仍写 `G0`～`G5`，组合写 `M2-G0`～`M2-G5`；报告文件名 `YYYY.MM.DD.M2-G0.md`。注意：文中 `P1/P2/P3` 是**审计严重级**（Priority），与阶段编号无关，不要改写成 `M`。
> 状态：**M1 已完成并通过验收（本地 G0～G4；G5 目标 Linux 实机：在线/首次离线安装、幂等、verify、list、uninstall、卸载后检查、负向安全自检全部通过，证据 `docs/temp/M1-验收测试.md`）；9443 mTLS 采集链路属后续 middleware/路由模块与现场验证项，平台整体 GO 待该项完成**。
> 事实依据：`phase1/` 当前代码（生产基线，只读）+ `temp-exporter/analysis` 已确认结论。
> 约束：目标服务器禁止依赖语言运行时；`phase2/deploy/` 是唯一部署目录；不修改 `phase1/`。

## 1. 定位与边界

- **全新监控平台骨架**，不是单个 Exporter 脚本：先搭 Platform Core + Contracts + Linux Adapter + Exporter 首个能力模块，后续可挂载主机基础、JVM、中间件、inventory-render、offline-sync 等模块；
- **解耦**：运行时不 source `phase1/` 或 `temp-exporter/`；模块之间不直接调用内部函数，只通过 Core/Contracts/Adapter/CLI/文件契约协作；
- 不重造 Prometheus/Grafana/Alertmanager/Blackbox；不切生产入口；不部署生产；
- 只保留最少文档：本文件 + `phase2/README.md`。

## 2. 平台分层与目录

```text
phase2/deploy/                       # 唯一复制到目标机的部署文件夹（仅代码）
├── platform-ctl.sh                  # 统一入口：exporter 子命令；后续扩展其他模块
├── install-exporter.sh              # 兼容薄包装（转发 platform-ctl.sh exporter）
├── lib/                             # Platform Core：paths/lib/manifest/evidence/audit/contracts
├── adapters/
│   └── linux-systemd-openresty/     # Linux 适配：网络探测 + GNU tar 归档校验（systemd/用户组/权限/realpath 在 M1 仍由 exporter common 调用，M2 下沉）
└── modules/
    └── exporter-framework/          # 首个能力模块：module.conf + install/verify/uninstall + 模板 + lib/manifest-validation.sh
```

**层职责**：
- **Core**：CLI 分发、路径、日志、审计/evidence、manifest、锁、退出码、通用校验；
- **Contracts**：Manifest 类型/格式、安全不变量、模块接口、在线/离线契约、权限契约；
- **Adapters**：OS/运行形态差异（Linux 先行；未来 Windows/K8s 只加 adapter）；不含具体 Exporter 逻辑；**M1 已实现 network.sh（探测）与 archive.sh（tar 校验）；systemd/用户组/权限/realpath 能力暂留 exporter common，M2 再下沉，避免一次重构过大**；
- **Modules**：能力模块独立生命周期；只通过 Core/Contracts/Adapter 协作；
- **Packs（后续）**：规则/看板/模板资产，与代码分离。

**部署**：只复制 `phase2/deploy/`；`deploy/` 内无文档、测试、开发记录；文档在 `phase2/README.md` + `phase2/docs/`；测试在 `phase2/tests/`。

## 3. 代码可读性规范（硬要求）

1. 小文件、小函数（单函数单一职责，建议 ≤80 行；单文件建议 ≤250 行）；复杂逻辑拆成有名字的函数；
2. 直白命名，不用隐晦缩写/纯符号；避免 `eval`、过度嵌套、难懂的变量间接引用；
3. 每个脚本头部说明用途、参数、退出码、依赖命令；关键安全判断写“为什么”；
4. **不内嵌 Python/Perl/Node 等解释器代码**；不写只有 AI 能读懂的压缩写法；
5. 错误信息保持“原因 / 查哪里 / 怎么修”；失败不吞错；日志/evidence 脱敏；
6. 测试代码同样可读：断言有中文说明、fixture 命名直白、失败输出期望/实际。

## 4. 目标服务器运行依赖契约

- **禁止**安装/依赖 Python、Node.js、Perl、Ruby、Go、Java 等运行时；禁止 `pip/npm`；
- 允许系统自带：Bash、GNU coreutils、awk、sed、grep、GNU tar、gzip、curl、sha256sum、openssl、systemctl、ss、getent、useradd/groupadd；
- `deploy/` 内禁止 `.py/.js/.pl/.rb/.go/.jar` 等文件与解释器调用；
- 测试尽量避免 Python；如需 Python 仅开发机使用，不进入 `deploy/`/目标机。

## 5. Exporter 模块契约（首个能力模块）

**目录**：`deploy/modules/exporter-framework/install-exporter.sh` + `exporters/common/{preflight,artifact,backup,security,systemd}.sh` + `exporters/<component>/`（`module.conf` 必需、`install.sh` 必需、`verify.sh` 必需、`uninstall.sh` 可选需 `declare -F` 守卫、模板）。

**公共库**：`deploy/lib/{paths,lib,manifest,evidence}.sh` 与 phase1 基线一致；入口按自身物理路径定位 `deploy/lib`，不依赖 CWD/外部路径。

**`module.conf` 必需变量**：`MODULE_ID`（与目录名一致）、`EXPORTER_BIN`（安全 basename）、`EXPORTER_VERSION`、`LISTEN_ADDR=127.0.0.1`、`LISTEN_PORT`、`SERVICE_NAME`、`SERVICE_USER`、`SERVICE_GROUP`、`CONFIG_FILE`（位于 `$P1_ROOT`/`$P1_SECRETS`）、`UNIT_TEMPLATE`、`ENV_TEMPLATE`；在线安装需要对应架构 `DOWNLOAD_URL_*`/`DOWNLOAD_SHA256_*`（离线可空）；`MODULE_TITLE` 保留兼容可选。

**必需函数**：`module_prompts`、`module_write_config`、`module_render_config`、`module_render_unit`、`module_verify_extra`；`load_module` 加载后立即 `declare -F` 检查并报具体缺失函数名（修改前 fail-fast）。`module_write_config` 负责目录/权限/`manifest_add` 并调用 `module_render_config <临时输出路径>`，随后以 600 权限原子替换到 `$CONFIG_FILE`（避免权限窗口/可预测临时文件）；`module_render_config` 只负责把模板渲染到指定输出路径。

**生命周期**：预检查 → 校验 → 备份 → 执行 → 验收 → 失败回滚 → 审计；安装/卸载支持 INT/TERM/HUP 与 EXIT 幂等回滚；回滚失败/不完整 exit 3 并保留备份与 `failed-rollback-incomplete` 审计；普通失败回滚成功 exit 1；成功/list/help/dry-run exit 0。

**dry-run 边界**：`install --dry-run` 允许只读预检查、读 stdin（Redis 跳过密码）、打印计划；禁止写配置/二进制/unit/manifest/备份/日志/evidence/audit、建用户/组/服务、下载/解压、写临时目录、加锁；`uninstall --dry-run` 只打印计划；`verify --dry-run` 仍只读检查不写日志；模块源码顶层无副作用。

**路径/隔离**：`--root` 不是安全沙箱；生产默认 `/opt/monitoring` 使用 `/etc/systemd/system` 与 `/tmp`（且禁止环境覆盖）；**非默认 `--root` 仅用于 fixture/演练**，必须同时将 `P1_SYSTEMD_UNIT_DIR`/`P1_TMP_DIR` 隔离到该根内，不能用于真实 systemd 主机自定义根；`P1_SYSTEMD_UNIT_DIR`/`P1_TMP_DIR` 环境覆盖须校验（绝对路径、非 `/`、无 `..`/控制字符、真实目录非符号链接、规范化；tmp 可写）；fixture 必须 stub 系统命令。

**非交互 `--yes`**：不等待任何输入、不安装系统依赖；Redis 连接参数通过环境变量 `EXPORTER_REDIS_ADDR`（默认 `127.0.0.1`）、`EXPORTER_REDIS_PORT`（默认 `16379`）、`EXPORTER_REDIS_PASSWORD`（非 dry-run 必填，不落命令行/日志/evidence）提供；缺少密码环境变量时快速失败不等待。

**安全不变量**：Exporter 只监听 `127.0.0.1`；配置 600/root:root；unit 四项加固；非受管同名服务/vendor unit/锚点 fail-closed；凭据不进 argv/unit/日志/evidence；不改/不重启 Redis 等中间件；不写 `/etc` 除 systemd 锚点；无 `eval`/SSH/SCP。

## 6. Manifest 安全契约（基于 phase1 事实 + temp-exporter 确认）

Manifest 是全局混合清单 `type|path|extra`，11 种合法类型：`file|dir|symlink|user|group|ufw|iptables|docker-image|docker-network|systemd-unit|cron`。

- **文件校验**：普通文件（非符号链接）、属主 root、权限 600；行必须恰好 2 个 `|`；空行忽略；缺字段/控制字符/重复完全相同行/未知类型/损坏 → fail-closed；
- **根目录记录**：必须且仅一条 `dir|$P1_ROOT|`；`$P1_ROOT` 实际存在目录、非符号链接、`realpath` 等于规范化根；**不检查父目录在根内**；缺失/重复/类型错/符号链接/解析异常 → fail-closed；
- **`file`**：严格位于 `$P1_ROOT` 下（不能等于根）；规范化/无 `..`；父目录 `realpath` containment；存在时必须为普通文件；
- **普通 `dir`**：严格位于 `$P1_ROOT` 下；存在时必须真实目录（非符号链接）、`realpath` 与父目录均在根内；
- **`symlink`**：链接路径绝对/无 `..`；目标必须在 `$P1_ROOT` 内；Exporter 锚点必须精确匹配 `$P1_SYSTEMD_UNIT_DIR/$SERVICE_NAME.service` → `$P1_SYSTEMD_DIR/$SERVICE_NAME.service`，存在时必须为符号链接且 `readlink` 等于本模块 unit；只删链接本身；
- **`systemd-unit`**：白名单 `node_exporter.service`、`monitoring-nat-exclude.service`、内置 `module.conf` 的 `SERVICE_NAME.service`；不做路径 containment；
- **`user`/`group`**：白名单 `node_exporter` + 内置 `module.conf` 的 `SERVICE_USER`/`SERVICE_GROUP`；不做路径 containment；
- **`ufw`/`iptables`/`docker-image`/`docker-network`/`cron`**：按实际字段格式校验后忽略、不删除；
- 其他模块合法记录必须接受并忽略，不得删除，不得因系统锚点在 `$P1_ROOT` 外拒绝卸载；
- **删除授权**：仅同时满足“本模块声明 + manifest 精确登记 + 校验通过”才删除；禁止通配/递归删除；仅 manifest 登记 systemd-unit 才停用服务；
- 全量卸载仍由 `uninstall-core` 负责 manifest 边界/白名单/未知 `*_exporter` 拒绝。

## 7. 在线/离线/自动模式契约

| 模式 | 行为 |
|---|---|
| `--auto`（默认） | 先探测目标下载源；可达 → 推荐/执行在线下载+SHA256；不可达 → 提示离线并走离线 `--bin`（无 `--bin` 则明确失败） |
| `--online` | 在线失败直接退出，不静默降级 |
| `--offline` | 不联网；必须提供离线二进制 `--bin` |
| `--bin` | 默认离线优先，不进行外网探测 |
| `--yes` | 非交互，不等待输入、不安装系统依赖；Redis 参数用环境变量 `EXPORTER_REDIS_ADDR/PORT/PASSWORD`（密码非 dry-run 必填；不落日志/命令行） |

- **探测**：先 `curl --noproxy '*' -fsSIL`（HEAD，连接 3s/总 5s）；HEAD 被拒（403/405/501 等）时用 `Range: bytes=0-0` GET 兜底；失败只表示**目标下载源不可达**，不等于整个外网不可用；探测无凭据、无写入；日志/evidence 记录探测 URL/结果/耗时；下载同样使用 `--noproxy '*'` 保持一致；
- **离线**：第一版 `--offline --bin <path> [--bin-sha256 <sha256>]`；`--offline-dir` 预留接口（第二阶段按组件/版本/架构自动查找）；离线校验失败 fail-closed；
- **不自动安装依赖**：不调用 apt/yum/pip/npm；缺少基础命令（curl/tar/sha256sum 等）直接报错并说明。

## 8. 在线 tar 安全校验（纯 Bash + GNU tar，fail-closed）

1. 校验压缩包 SHA256；
2. 检测 `tar --version` 为 GNU tar；无法确认 GNU tar 安全行为 → 拒绝在线安装，提示离线 `--bin`；
3. **不能只依赖 `tar -tvzf` 文本解析作为安全边界**：需对 PAX/GNU longname 的最终生效路径、重复路径、成员类型做校验，并通过恶意归档测试证明解析与实际解压一致；
   - 只允许普通文件/目录；拒绝绝对路径、`..`、反斜杠/控制字符、符号链接、硬链接、设备/FIFO、重复成员、越界路径；
   - 仅安装目标二进制 `$EXPORTER_BIN`；其他普通文件不复制/不执行；
4. 解压到 `$P1_TMP_DIR` 下全新 0700 临时目录；使用 `--no-same-owner --no-same-permissions --no-overwrite-dir`；不使用 Python/其他语言；
5. 解压后遍历校验：无符号链接/特殊文件、全部路径 `realpath` 在临时目录内、目标二进制为普通文件（`-f && ! -L`）；再 `install -m 0755`；
6. 测试：绝对路径/`..`/符号链接/硬链接/重复成员/PAX 长路径/非普通文件/越界解压全部拒绝；fixture 用 Bash/awk 或预生成归档，不依赖 Python；
7. 若目标机 GNU tar 行为无法满足上述校验 → 不降级跳过安全校验，转离线 `--bin`。

## 9. 已知限制（继承 phase1 E02～E07，不在 M1 夹带修复）

| 编号 | 限制 |
|---|---|
| E02 | 幂等判断未校验 manifest `symlink` 行；`--bin` 路径不存在时跳过 SHA 比较 |
| E03 | 卸载回滚只恢复 active，不记录/恢复 enabled；少量 `manifest_remove ... || true` |
| E04 | 独立 `verify` 未加载密码，`module_security_extra` 不生效（安装阶段生效） |
| E05 | 仅 SHA256 无签名；`--bin-sha256` 未校验 64 位 hex |
| E06 | preflight vendor 目录未含 `/run/systemd/system` |
| E07 | `MODULE_TITLE` 未使用；`verify.sh` 必需；`uninstall.sh` 可选需守卫；`module_security_extra` 可选已守卫 |

## 10. 验收矩阵（M1 抽取必须全部通过）

1. phase1 原始基线：4 用例 / 82 断言 PASS（只读，不改 phase1）；
2. 新 Exporter 模块：28 项对应行为 PASS + 安全审计负向（配置权限非 600、属主非 root:root 拒绝）；
3. 混合 Manifest：本模块 file/symlink/systemd-unit/user/group + 其他模块 ufw/iptables/docker-network/docker-image/cron/其他 file/dir/合法 systemd 锚点 → 只删本模块、保留其他、不因锚点在根外拒绝；
4. 根目录 Manifest：全新根目录安装自动写入 `dir|$P1_ROOT|` 且 install→uninstall 闭环成功；根记录缺失/重复/路径错/符号链接/解析异常、子目录逃逸、file 等于根/`..` 越界、本模块锚点指向错误目标全部 fail-closed；
5. tar 恶意归档：绝对/`..`/符号链接/硬链接/重复/PAX/设备/FIFO（环境无权限构造需记录跳过原因）/越界解压全部拒绝且无越界写入；
6. 回滚失败注入：install/uninstall 回滚不完整 exit 3 + `failed-rollback-incomplete` 审计 + 备份保留；
7. 信号：INT/TERM/HUP 回滚一次、退出码 1/3、审计含信号名、EXIT 不重复；
8. dry-run 零副作用与 fixture 隔离：不写真实 `/etc/systemd/system`、真实用户/组、宿主机 `/tmp`；
9. 在线/离线/自动模式：stub 探测验证 HEAD→Range GET 兜底、`--auto`（在线安装端到端）/`--online`/`--offline`/`--bin`/`--yes`（环境变量非交互）/`--offline-dir` 预留、不调用 Python/不安装系统依赖；探测 URL/结果/耗时写入日志/evidence；
10. 依赖语言检查：`deploy/` 无 `.py/.js/.pl/.rb/.go/.jar`，无 python/node/perl/ruby/java/go/npm/pip 调用；
11. `phase1/` 未修改（96 文件基线排除 `docs/temp/` PASS）；不切生产、不部署。

## 11. 推进路线

- **M0（已完成，冻结）**：两份设计文档 + 冻结约束；合并原 Phase 0 与 Phase 0.3，形成设计基线 v1.0；
- **M1（已完成并通过验收：本地 G0～G4 + G5 目标机实机验证通过，证据 `docs/temp/M1-验收测试.md`）**：Platform Core + Linux Adapter（network/archive）+ Exporter 首个模块（`deploy/platform-ctl.sh`、`install-exporter.sh`、`lib/`、`adapters/`、`modules/exporter-framework/`），纯 Bash + GNU tar，在线自动探测 + 离线 `--bin`；按第 10 节验收；
- **M2（进行中，当前 M2-G0）**：能力下沉 + 模块化 + 单一模块注册机制；目标模块 `inventory-render`、`monitored-host-base`、`monitor-host-base`、`gateway-9443`（`certificates` 作为共享能力，不独立成模块）；将 systemd/用户组/权限/realpath 能力下沉到 adapter；保留旧入口兼容；
- **M3（未开始）**：`jvm-add`/`middleware-add`/`offline-sync`；评估 Poll 配置同步（手动同步保留、Redis 暂缓）；
- **M4（未开始）**：按真实需求扩展 Windows/K8s Adapter、性能/业务监控、专业能力（build vs buy）。

**M2 子步骤（2026-12-27 定稿，全工程唯一口径）**：`M2-0` 事实核对（G0）→ `M2-1` 契约冻结（文档-only）→ `M2-1-T` 测试基线修复（仅测试代码）→ `M2-2` Core 边界与 `lib` 最小拆分 → `M2-3` Linux Adapter 下沉 → `M2-4` `inventory-render` 模块化 → `M2-5` `monitored-host-base` / `monitor-host-base` / `gateway-9443` 模块化（`certificates` 共享能力随角色编排接入）→ `M2-6` 旧入口兼容、完整回归、文档同步与 G4。门禁仍为 `G0`～`G5`；**组合一律用连字符**：`M2-G0`、`M2-2-G3`；阶段报告文件名 `YYYY.MM.DD.M2-G0.md`。每步 G4 独立只读审计；G5 需另行明确授权。

### 11.1 M2 冻结项（2026-12-27 定稿；变更须走 G1/G2 并在此更新）

1. **模块注册表为唯一发现来源**：`deploy/registry/modules.conf`，至少描述 模块 ID、模块目录、CLI 命令名、`module.conf` 路径、是否允许 install/verify/uninstall、状态（启用/预留）。`deploy/platform-ctl.sh` 分发、Manifest 白名单校验、未来的平台卸载器**三方共用同一张表**；不得再出现"静态 `case` 名单 + 扫 `modules/*/module.conf`"并存的第二权威源。M1 现有的 `exporters/*/module.conf` 扫描须在 M2-2 内切换为读注册表（先登记 Redis 条目，再切换），切换完成前不得新增模块。注册表通过 `P1_PKG_DIR/deploy/registry/modules.conf` 定位，与 `deploy/lib/paths.sh:44-48` 同源，沿用"复制到目标机的目录名为 `deploy`"这一既有假设。
2. **Certificates 为共享能力，不是模块**：CA 私钥 / CA 证书 / CA 状态属平台级持久资源，**不随单台 Host 卸载删除**；Host 证书及其部署文件由 Host 角色模块负责；Monitor 证书及其部署文件由 Monitor 角色模块负责；签发 / 校验 / 部署以共享函数供角色编排调用；不提供独立 `install/verify/uninstall` 三件套。
3. **Core 四文件保护**：`deploy/lib/{paths,lib,manifest,evidence}.sh` 为四个独立保护对象，不得以"重构需要"顺手修改；确需修改须逐文件 diff + 理由 + 兼容性测试 + 回归结果。新增 `lib/transaction.sh` 等新文件不受逐字节约束，但**回滚语义须单独评审**。`deploy/lib/lib.sh:118-120` 的 `/run/phase1` 兜底（防 `/tmp` 固定名被符号链接利用）未经专项安全论证不得删除；新增 Core 代码不得复制 `chmod … || true` 静默忽略写法。
4. **signals 测试可移植性（审计 P1，归 `M2-1-T`）**：`tests/test-signals.sh:28` 依赖 MSYS 专有的 `/proc/<pid>/ppid`，真实 Linux 无此文件，导致 12 项断言在目标平台全部失败且**未真正注入信号**（M1 的 G5 未跑该套件，故此前未暴露）。修复须多路探测（`/proc/<pid>/ppid` → `/proc/<pid>/status` 的 `PPid:` → `ps -o ppid=`），任一路成功即用；全失败必须显式失败并打印"信号未注入"，禁止 `|| true` 静默；并须校验取到的 PID 确为目标测试子进程。`M2-2` 开工前必须有 Linux 上 TERM/INT/HUP 的真实执行记录（`[待实机验证]`）。
5. **命名**：M2 期间不新增 `Phase N` 表述（含新产出的 G0/审计/契约文档）；历史归档 `docs/2026.12.26.ai-readme.md` 与 `tests/baseline-phase1/**` 保持原样。
6. **`M2-1` 必交付契约（冻结物）**：Module Contract、Adapter Contract、Resource Ownership Contract、Role Install Sequence 四份，外加"模块接入三处清单"（注册表条目 / `module.conf` 资源声明 / CLI 命令名映射）与 `M2-1-T` 修复方案。退出判据：每个系统级资源（unit、user/group、cron、iptables、docker、证书、file/dir）都能映射到唯一 owner 与删除策略，不存在"无人负责删除"的资源。
7. **进入 `M2-2` 的开工门禁**：① 修订版 M2-G0 落地且无未处理 P1/P2；② 本文件与 M2-G0 的阶段定义一致；③ 注册表方案冻结且 CLI / Manifest 校验 / 卸载器三方共用；④ Certificates 共享能力与资源归属冻结；⑤ Module / Adapter / Resource Ownership 三份契约冻结；⑥ `M2-1-T` 修复完成并有 Linux TERM/INT/HUP 真实执行记录；⑦ Core 四文件保护规则冻结。七项缺一不得进入 `M2-2`。

## 12. 待确认/实现注意

- `--offline-dir` 作为可选增强预留，第一版只实现 `--offline --bin`；
- GNU tar 在目标发行版的 PAX/GNU longname 行为需实机测试；测试无法可靠证明时在线安装 fail-closed 转离线；
- 测试 fixture 生成不依赖 Python（Bash/awk 或预生成归档）；
- 非默认 `--root` 仅用于 fixture/演练，不能用于真实 systemd 主机自定义根；
- 采集拓扑 9443 mTLS 实际抓取仍属现场验证项，不写成已验收事实；
- 本地 Windows 环境无法构造真实 symlink/硬链接（硬链接可构造；symlink 用例 SKIP），目标 Linux 必须验证 symlink 恶意归档与根目录 symlink 场景。

## 13. 阶段门禁与变更记录规范（强制，存档）

> 适用范围：`phase2/` 及后续所有重构/修改阶段。**安全第一**（不限于监控平台自身）；未通过门禁不得安排生产部署/验收，不得判定 GO。

### 13.1 每个阶段必须完成的门禁

| 门禁 | 必须完成 | 证据/产物 |
|---|---|---|
| **G0 事实核对** | 依据当前真实代码核对设计，不凭旧文档/记忆 | 设计/变更说明引用 `文件:行号`；差异、待确认项单列 |
| **G1 安全评审** | 安全第一，覆盖但不限于：宿主机、凭据、网络、供应链、生产中间件、权限、回滚、审计 | 安全不变量/控制清单；未确认项标 `[待确认]` |
| **G2 修改** | 修改脚本、模板、配置文件（纯文档阶段可仅改文档） | **修改清单**：文件路径、修改原因、影响范围、验证方法、回滚方案 |
| **G3 本地验证** | 静态检查（`bash -n`、JSON/配置校验）、配置生成（dry-run/apply 校验）、回滚/失败注入测试 | 测试命令与结果；只在临时目录/fixture 执行，不碰生产 |
| **G4 独立只读审计** | 独立审计（含安全），不能由实现者自审代替 | 审计报告：P1/P2 必须关闭，P3 记录；未通过不得进入部署 |
| **G5 生产部署与验收** | **仅 G4 通过且获得明确授权后**安排；部署后按验收用例实机验收 | 部署/验收记录；未验证项标 `[待实机验证]`；**未完成不得判定 GO** |

### 13.2 状态标记与 GO 条件

- `[已实现]`：代码/文档已完成；
- `[已本地验证]`：本地静态检查、配置生成、回滚测试通过；
- `[已独立审计]`：独立只读审计通过（无 P1/P2）；
- `[待确认]`：设计/环境/指标等需人工确认；
- `[待实机验证]`：需生产/目标环境验证；
- **GO 条件**：G0～G4 全部满足 + 生产部署/验收完成；缺一项不得写 GO。
- 未经验证的内容必须标 `[待确认]`/`[待实机验证]`，不得写成已通过。

### 13.3 修改记录模板（每次阶段随交付附上）

```text
阶段：
日期：
依据代码版本/基线：
修改文件：
- 文件路径：
  修改原因：
  影响范围：
  验证方法：
  验证结果：[已本地验证 / 待确认 / 待实机验证]
  回滚方案：
安全评审结论：
独立审计结论：
未验证/待确认项：
是否 GO：否（列出未完成项）
```

### 13.4 文档-only 例外

- 纯文档修订可裁剪 G3 的运行测试，但必须保留 G0 事实核对、文档一致性检查、修改清单（路径/原因/影响/验证/回滚）与必要独立审阅；
- 不得因“只是文档”跳过事实核对与记录；不得借文档修订夹带代码/生产配置变更。

### 13.5 执行边界

- 不修改 `phase1/` 生产基线（除非单独明确授权并走完整门禁）；
- 不修改生产中间件配置、不自动重启生产中间件；
- 所有生产部署/验收必须等独立审计通过 + 明确授权后再安排；
- 本规范为权威存档；项目记忆仅作提醒，二者不一致时以本文件为准。

## 14. M1 实施记录（G0～G4）

### 14.1 G0 事实核对（依据真实代码）

- `phase1/` 为生产基线（96 文件，排除 `docs/temp/`；35 Shell）；未修改；
- 事实来源：`phase1/deploy/common/manifest.sh:4-13`（11 种 Manifest 类型）、`phase1/install.sh:136`（根目录记录）、`phase1/deploy/uninstall/uninstall-core.sh:95-137`（白名单/路径规则）、`phase1/deploy/install/install-exporter.sh` + `exporters/common` + `exporters/redis`（Exporter 框架与行为）；
- `temp-exporter/` 已确认的 Manifest/回滚/信号/路径隔离逻辑保留；其中在线 tar 使用额外语言运行时的实现**未照搬**，按硬约束改为纯 Bash + GNU tar。

### 14.2 G1 安全评审（要点）

- 目标服务器禁止依赖语言运行时：`deploy/` 仅 `.sh/.conf/.tpl`，无 `.py/.js/.pl/.rb/.go/.jar`，无 python/node/perl/ruby/java/go/npm/pip 调用；在线 tar 纯 Bash + GNU tar；
- Exporter 仅监听 `127.0.0.1`；配置 600/root:root；unit 四项加固；非受管同名服务/vendor unit/锚点 fail-closed；悬空/目录 symlink 检查；凭据不进命令行/unit/日志/evidence；
- 卸载前全局混合 Manifest 校验（11 类型、根记录、路径 containment、锚点精确匹配、白名单、其他模块记录保留）；配置原子写入（umask 077 + mktemp 600 + mv）；
- 回滚失败/信号回滚不完整 exit 3 + 审计；回滚期间屏蔽后续信号；不改 phase1、不改/不重启生产中间件。

### 14.3 G2 修改清单（文件路径/原因/影响/验证/回滚）

| 文件 | 修改原因 | 影响范围 | 验证方法 | 回滚方案 |
|---|---|---|---|---|
| `deploy/platform-ctl.sh`（新增） | 平台统一入口，按模块分发（当前 exporter）；分发时打印 `[入口]` 提示 | `phase2/deploy/` 入口；后续模块扩展点 | `--help`、CWD 独立 `exporter list` | 删除文件；改用 `install-exporter.sh` |
| `deploy/install-exporter.sh`（新增） | 兼容薄包装，转发 `platform-ctl.sh exporter` | 兼容旧 Exporter 调用方式 | `--help`、测试 | 删除文件 |
| `deploy/lib/{paths,lib,manifest,evidence}.sh`（复制） | 平台核心公共库；与 phase1 逐字节一致 | 所有模块基础函数/路径 | `diff` 与 phase1 一致 | 从 phase1 重新复制或删除 `deploy/lib` |
| `deploy/adapters/linux-systemd-openresty/network.sh`（新增） | 下载源探测 HEAD→Range GET 兜底，记录耗时/结果；打印目标 URL、探测步骤与结果 | 在线/自动模式 | `test-platform-safety` 探测用例 | 删除文件 |
| `deploy/adapters/linux-systemd-openresty/archive.sh`（新增） | 纯 Bash + GNU tar 归档安全校验/提取（无额外语言）；打印 tar/gzip 检查、成员校验、解压/复核结果 | 在线安装 | `test-tar-safety`、`test-online-install` | 删除文件；在线安装转离线 `--bin` |
| `deploy/modules/exporter-framework/install-exporter.sh`（新增/抽取） | 模块入口：模式选择、路径隔离、fail-fast、信号/exit 3、根记录、卸载校验、探测日志；全流程打印（幂等检查/日志证据/锁/备份/删除/用户组/回滚/信号） | Exporter 安装/校验/卸载 | `test-exporter-framework`、`test-platform-safety`、`test-signals`、`test-rollback-failures` | 删除模块目录（不影响 phase1） |
| `deploy/modules/exporter-framework/lib/manifest-validation.sh`（新增） | 卸载前全局混合 Manifest 安全校验（从 temp-exporter 确认逻辑拆分并加固锚点）；打印校验过程、记录数与锚点检查结果 | Exporter 卸载 | `test-manifest` 正/负向 | 删除文件/模块目录 |
| `deploy/modules/exporter-framework/exporters/common/preflight.sh`（修改） | 去掉 Python 依赖；受管目录/目标 symlink（含悬空）检查；`-L` 覆盖；打印预检查、冲突检查、用户/组创建或沿用 | Exporter 安装预检查 | 离线/在线安装测试、负向测试 | 恢复 phase1 版（会恢复旧行为，不推荐） |
| `.../exporters/common/artifact.sh`（修改） | 使用 `P1_TMP_DIR`、GNU tar adapter、`--noproxy '*'`；离线 `--bin` 不依赖 tar；打印下载/临时目录/SHA256/解压/安装/清理 | 在线/离线安装 | 在线端到端/SHA256 失败测试 | 恢复 phase1 版或改用离线 `--bin` |
| `.../exporters/common/{backup,security,systemd}.sh`（修改） | 全流程打印：备份/回滚逐项路径与结果、安全审计各项结果、systemd 安装/启停每步输出（原 phase1 逻辑保留） | 备份/回滚/安全审计/systemd | 回归测试、信号/回滚失败注入 | 恢复 phase1 版（会失去可见输出） |
| `.../exporters/redis/{module.conf,*.env.tpl}`（复制） | 与 phase1 逐字节一致 | Redis 模块配置/模板 | 回归测试 | 从 phase1 复制恢复 |
| `.../exporters/redis/{verify.sh,uninstall.sh}`（修改） | 全流程打印：指标请求/`redis_up` 结果、日志密码明文/转义形式扫描文件与结论、专属卸载提示（不打印密码） | Redis 模块校验/卸载 | `test-exporter-framework`、`test-platform-safety`、输出抽查 | 恢复 phase1 版（会失去可见输出） |
| `.../exporters/redis/install.sh`（修改） | `--yes` 环境变量非交互（含控制字符校验）；配置原子写入（mktemp+mv）；新建 secrets 目录 700 权限 fail-closed（14.7 复审修订）；打印参数来源/渲染/原子替换（密码不打印） | Redis 交互/非交互安装 | `--yes` 测试、安装/安全审计、输出抽查 | 恢复 phase1 版（会失去非交互/原子写修复） |
| `.../exporters/redis/redis_exporter.service.tpl`（修改） | 去掉旧 `(phase1)` 描述 | systemd 描述 | 安装后 unit 内容 | 恢复 phase1 模板 |
| `tests/**`（新增） | 平台/模块回归与安全测试 | 仅测试，不随 deploy 复制 | `run-tests.sh`、`baseline-phase1` | 删除 `phase2/tests` |
| `README.md`、`docs/DESIGN-AND-ACCEPTANCE.md`、`docs/2026.12.26.ai-readme.md`（更新） | 状态/设计/记录/历史归档说明 | 文档 | 文档一致性检查 | 恢复上一版文档 |

### 14.4 G3 本地验证结果

- **phase1 原始基线**：4/4 用例、**82/82 断言 PASS**（35+12+28+7；只读，不改 phase1）；
- **新平台/模块测试**：`bash tests/run-tests.sh` **7/7 测试组通过**：
  - `platform-safety` 23/23（无依赖语言/CWD/dry-run/自动-在线-离线模式/探测/--yes/非法模式）
  - `online-install` 9/9（自动探测在线安装端到端、SHA256 失败、探测日志/evidence）
  - `manifest` 22/22（全新根目录闭环、混合 Manifest 根外锚点、根记录/锚点/损坏负向、缺函数 fail-fast）
  - `tar-safety` 10 PASS + 1 SKIP（合法/重复/绝对/`..`/PAX 合法与恶意/GNU longname 恶意/FIFO/硬链接/字符设备拒绝；Windows 无法创建真实 symlink 的 1 项 SKIP 并记录）
  - `signals` 12/12（INT/TERM/HUP 回滚一次、退出码、审计、清理）
  - `exporter-framework` 30/30（28 项行为 + 2 项安全审计负向）
  - `rollback-failures` 10/10（install/uninstall 回滚不完整 exit 3、审计、恢复、备份）
- 其他：所有 `.sh` `bash -n` 通过；`deploy/` 无依赖语言文件/调用；LF 通过；`phase1/` 基线 **96/96 PASS（排除 `docs/temp/`）**；
- 限制：本地为 Windows Git Bash，真实 symlink、真实 systemd/权限/用户组、目标 Linux GNU tar PAX 行为未验证（列 `[待实机验证]`）。

### 14.5 G4 独立只读审计

- 初审发现 2 项 P1（全新根目录安装缺 `dir|$P1_ROOT|` 根记录、`--yes` 未非交互）及 P2（模式校验可被幂等绕过、非默认 root 语义、适配层边界、锚点精确匹配、悬空 symlink、配置权限窗口、探测日志/evidence、文档状态、测试缺口），均已修复并补测试；
- 复审补测试缺口（恶意 PAX/GNU longname 拒绝、混合 Manifest 根外锚点保留、设备文件）后**通过 G4：P1/P2 全部关闭，无新增 P1/P2**；
- 残余 P3（记录不阻断，后续改进）：archive 失败分支列表临时文件清理不完整、`bad_manifest_mode` 负向测试未使用、交互密码未复用控制字符校验、信号中断时临时配置残留、`P1_ROOT` 祖先链 symlink 校验、测试覆盖增强、`install-exporter.sh`/`manifest-validation.sh`/`archive.sh` 偏长待拆分。

### 14.6 G5 目标机实机验证记录（M1 验收通过；2026-12-27）

- **证据文件**：`phase2/docs/temp/M1-验收测试.md`（目标 Linux 测试机 `root@VM-0-6-ubuntu`，`/home/deploy`，`Linux 5.15.0-130-generic x86_64`，GNU tar 1.34，x86_64 → amd64）。
- **已验证通过**：
  - 在线自动安装（`docs/temp/M1-验收测试.md:2-115`）：`exporter install redis` 自动探测 GitHub 下载源 HEAD 可达（0s）→ 下载 v1.100.0 → 压缩包 SHA256 `bae390cf...043047` 与 `deploy/modules/exporter-framework/exporters/redis/module.conf:15-16` 一致 → GNU tar 成员校验（4 项，目标二进制 1 个）→ 安装二进制 SHA256 `ea090cd5...fa9f` → 配置 600/root:root → systemd unit/锚点/用户组就绪 → `redis_up=1` → 安全审计通过（仅监听 `127.0.0.1:9121`、本机 `/metrics` 200、日志/证据无密码泄露）。
  - `verify`（`docs/temp/M1-验收测试.md:120-147`）：安全审计通过，`redis_up=1`。
  - `list`（`docs/temp/M1-验收测试.md:152-156`）：显示 `redis 1.100.0 redis_exporter 127.0.0.1:9121 已安装`。
  - 离线 `--offline --bin ... --bin-sha256`（`docs/temp/M1-验收测试.md:160-206`）：在已安装且服务运行状态下命中幂等检查，校验 `--bin` SHA256 与已安装二进制一致、安全审计与 `redis_up=1` 通过后跳过重复安装。
  - `uninstall redis`（`docs/temp/M1-验收测试.md:210-255`）：Manifest 校验（8 条记录）、卸载前备份、停用服务、删除二进制/配置/unit/锚点、移除 manifest 记录、删除用户、`daemon-reload`、写审计日志全部完成。
  - 卸载后检查（`docs/temp/M1-验收测试.md:258-269`）：unit 不存在、9121 未监听、二进制/配置/锚点/用户均已删除。
  - 目标机负向安全自检（`docs/temp/M1-验收测试.md:272-300`）：`bash tests/target-negative-selftest.sh /home/deploy` 输出 `PASS=8 FAIL=0 SKIP=0`——真实 symlink 恶意归档被拒且未解压、根目录 symlink 被拒（`--root 非法或危险`）且目标目录未写入、恶意 PAX 长路径（`..`）与 GNU longname（`..`）均被拒且未解压。
  - 首次离线安装（`docs/temp/M1-验收测试.md:302-402`）：卸载后空环境执行 `--offline --bin ... --bin-sha256` 成功——复制二进制、SHA256 校验一致、配置 600、systemd 服务启动、`redis_up=1`、安全审计通过、日志/证据无密码泄露。
- **范围说明/后续现场项**：9443 mTLS 采集链路抓取需后续 middleware/路由模块或现有监控流程生成 9443 路由后现场验证（不属 M1 Exporter 模块实现范围，见第 12 节）。
- **验收结论**：**M1 验收通过**（第 10 节验收矩阵与 G5 目标机实机验证均通过）；平台整体 GO 仍待 9443 mTLS 采集链路与后续模块现场验证。

### 14.7 全流程可见输出改造记录（全部打印、不静默；2026-12-26）

> 阶段：M1 可见输出增强（功能/安全逻辑不变，补打印与少量等价结构改写）
> 日期：2026-12-26
> 依据代码版本/基线：本节改造前 M1 实现（第 14.1～14.6 节，G4 已通过）

**G0 事实核对（改造前静默点，依据真实代码）**：
- `deploy/modules/exporter-framework/exporters/common/systemd.sh:4`：目录创建、unit 渲染/权限、manifest 登记、锚点、systemctl 全程无输出；
- `.../common/{preflight,artifact,backup,security}.sh`：下载/临时目录/解压、备份/回滚、安全审计子项存在静默；
- `.../exporters/redis/install.sh:4,59,81,89`：参数选择、配置渲染/临时文件替换、模板渲染无输出；`verify.sh:4,17`、`uninstall.sh:4` 无过程输出；
- `deploy/modules/exporter-framework/lib/manifest-validation.sh:12`：逐行校验过程与结果无输出；
- `deploy/modules/exporter-framework/install-exporter.sh`：幂等检查、日志/证据路径、锁、卸载备份/逐项删除/用户组处理/`daemon-reload`、回滚与信号处理存在静默；
- `deploy/platform-ctl.sh:42`：模块分发无提示。

**G1 安全评审**：
- 打印内容仅含路径/动作/结果/状态，不含 Redis 密码或环境变量凭据值；`module_render_config` 只打印模板与输出路径，不打印渲染内容；
- 不新增外部命令/语言运行时依赖；不改变 fail-closed、Manifest 校验、回滚、信号处理与文件权限语义；
- 保留测试跨平台 sed 锚点行（`systemd.sh` 的 `ln -sfn` 行、`manifest-validation.sh` 的锚点校验行、`install-exporter.sh` 的 `UNINSTALL_SYMLINK_TARGET` 记录与 `ln -sfn` 回滚行），未削弱 Windows 适配测试覆盖；
- 复审修复（G4 首轮 P2/P3）：幂等检查取消输出重定向（保持子 shell，避免 `die` 退出主流程）；新建 secrets 目录 `chmod 700` 失败改为 `die`；交互密码同样校验控制字符并在读取后 `unset EXPORTER_REDIS_PASSWORD`；密码泄露扫描同时覆盖转义形式；`render_tpl` 占位符告警可能回显含 `@@...@@` 片段的极端密码（`deploy/lib/lib.sh` 与 phase1 逐字节一致，不修改，记为 P3）。

**G2 修改清单（路径/原因/影响/验证/回滚）**：

| 文件 | 修改原因 | 影响范围 | 验证方法 | 回滚方案 |
|---|---|---|---|---|
| `deploy/platform-ctl.sh` | 分发模块时打印 `[入口]` 提示 | 入口输出 | `test-platform-safety` 入口用例 | 删除该 printf 行 |
| `deploy/adapters/linux-systemd-openresty/{network,archive}.sh` | 探测/归档校验过程逐步打印（目标 URL、HEAD/Range 结果、tar/gzip 检查、成员校验、解压/复核） | 在线安装可见输出 | `test-platform-safety`、`test-tar-safety`、`test-online-install` | 恢复改造前版本（仅删打印辅助函数与调用） |
| `.../exporters/common/{preflight,artifact,backup,security,systemd}.sh` | 预检查、下载/离线安装、备份/回滚、安全审计、systemd 安装每步打印 | Exporter 安装/回滚/审计可见输出 | `test-exporter-framework`、`test-online-install`、`test-signals`、`test-rollback-failures` | 恢复改造前版本 |
| `.../exporters/redis/{install,verify,uninstall}.sh` | 参数来源、配置渲染/原子替换、指标校验、密码泄露扫描、专属卸载提示打印（密码不打印） | Redis 模块可见输出 | `test-exporter-framework`、`test-platform-safety`、离线安装/卸载输出抽查 | 恢复改造前版本 |
| `.../lib/manifest-validation.sh` | Manifest 校验过程、记录数、根记录、锚点检查结果打印 | 卸载前校验可见输出 | `test-manifest` 正/负向 | 恢复改造前版本 |
| `.../install-exporter.sh` | 安装/校验/卸载、幂等检查、日志证据、锁、备份/删除/用户组、回滚、信号处理打印 | 模块入口可见输出 | 全量 `run-tests.sh` + 离线安装/卸载输出抽查 | 恢复改造前版本 |
| `tests/target-negative-selftest.sh`（新增） | 目标机 `/tmp` 负向安全自检（真实 symlink 恶意归档、根目录 symlink、PAX/GNU longname 恶意归档） | 仅目标机测试脚本，不随 `deploy/` 复制 | 本地 Windows 4 PASS + 2 SKIP；目标机 8 PASS / 0 FAIL / 0 SKIP（14.6） | 删除文件 |
| `README.md`、`docs/DESIGN-AND-ACCEPTANCE.md`、`docs/INSTALL-UNINSTALL-PATHS.md` | 同步记录全流程打印、验证结果与文档口径 | 文档 | 文档一致性核对 | 恢复上一版文档 |

**复审修复（G4 首轮 P2/P3）**（这里 `P1/P2/P3` 是审计严重级，不是阶段/步骤编号，**不要**改名）：
- P2-1：`install-exporter.sh` 幂等检查改为 `( exporter_security_audit && module_verify_extra )` 可见输出，失败不退出主流程并继续安装；
- P2-2：`redis/install.sh` 新建 secrets 目录 `chmod 700` 失败改为 `die`（不再 `2>/dev/null || true`）；
- P3 落地：`artifact.sh` 运行时目录创建/权限/失败清理打印；`backup.sh` 锚点目标记录、停止/禁用结果、空 secrets 目录删除结果打印与备份目录权限告警；`preflight.sh` 锚点/端口检查打印、`groupadd` 错误可见；`systemd.sh` `chmod 644` 失败 `die`；`install-exporter.sh` 无 `systemctl` 跳过提示、临时下载目录清理失败告警、`verify --dry-run` 日志提示；`archive.sh` 成员列表创建/清理打印与清理失败告警；`redis/install.sh` 交互密码控制字符校验 + `unset EXPORTER_REDIS_PASSWORD`；`redis/verify.sh` 同时扫描转义密码形式。

**G3 本地验证结果**：
- `bash -n` 全部 `deploy/**/*.sh` 通过；`deploy/` 禁用语言扫描 clean；测试跨平台 sed 锚点行 grep 全部存在；
- `bash tests/run-tests.sh`：**7/7 测试组通过**（测试文件未改动）：`platform-safety` 23/23、`online-install` 9/9、`manifest` 22 PASS + 1 SKIP、`tar-safety` 10 PASS + 1 SKIP、`signals` 12/12、`exporter-framework` 30/30、`rollback-failures` 10/10，合计 **116 PASS + 2 项 symlink 环境 SKIP**（Windows 无法创建真实 symlink：tar symlink 成员、manifest 根目录 symlink，目标 Linux 待实机验证）；
- `bash tests/baseline-phase1/run-regression.sh`：**4/4 用例通过**（phase1 82 项基线，只读未改 phase1；P2/P3 修复仅涉及 phase2 `deploy/`，未触碰 phase1）；
- 输出抽查（临时 fixture 离线安装+卸载）：关键步骤 `[安装]/[预检查]/[日志]/[配置]/[渲染]/[锁]/[备份]/[systemd]/[校验]/[审计]/[记录]/[删除]/[卸载]` 均可见；标准输出不含测试密码；卸载后产物清理与备份保留正常；
- 幂等复查（临时副本仅绕过 Windows 无 symlink 的锚点检查）：二次安装打印 `/metrics`、manifest、SHA256 检查及完整安全审计/组件校验输出，最终 `跳过重复安装`，输出不含密码；
- 限制：本地为 Windows Git Bash；目标 Linux 在线/首次离线安装、幂等、verify/list/uninstall/卸载后检查及负向安全自检（真实 symlink 恶意归档、根目录 symlink、PAX/GNU longname）已由 14.6 实机验证通过；仅 9443 mTLS 采集链路待后续模块与现场验证。

**G4 独立只读复审**：**通过**——首轮无 P1、2 项 P2（幂等检查折叠安全审计/组件校验输出、新建 secrets 目录 `chmod 700` 失败静默）均已修复并复核关闭；无新增 P1/P2；残余 P3 见下。
**未验证/待确认项**：9443 mTLS 采集链路抓取仍 `[待实机验证]`（需后续 middleware/路由模块或现有流程生成 9443 路由后验证）；残余 P3：`render_tpl` 占位符告警在密码含 `@@...@@` 片段时可能回显片段（`deploy/lib/lib.sh` 与 phase1 逐字节一致，未改）、`archive.sh` 成员校验失败分支（成员类型/名称/重复/数量）未清理 `names_file/types_file`（依赖调用方临时目录清理）、信号中断时 `module_write_config` 临时配置可能残留、`lib.sh`/`evidence.sh` 日志写入失败静默（phase1 基线一致）、`tests/lib/test-helpers.sh` 对 `install-exporter.sh` 的 `expected_anchor` sed 为无害 no-op、外部字符串含控制字符时可能伪造输出行、打印增加脚本行数，`install-exporter.sh`/`manifest-validation.sh`/`archive.sh` 拆分仍为 P3。
**是否 GO**：M1 验收通过（G5 实机验证完成，见 14.6）；平台整体 GO 待 9443 mTLS 等后续现场项。

### 14.8 阶段命名统一为 M0～M4（文档-only 修订；2026-12-27）

> 阶段：M1 验收后 · 命名口径统一（**不改任何脚本逻辑**）
> 依据代码版本/基线：本节之前（14.1～14.7）同一代码版本；`deploy/` 无逻辑改动
> 安全评审结论：纯文本/注释替换，不触及 fail-closed、Manifest 校验、权限、回滚、信号与输出语义

**G0 事实核对**：`Phase` 出现位置逐文件枚举（`README.md`、`docs/{DESIGN-AND-ACCEPTANCE,2026.12.27.ai-readme,INSTALL-UNINSTALL-PATHS}.md`、`deploy/platform-ctl.sh:3,18`、`deploy/modules/exporter-framework/install-exporter.sh:3`、`tests/{run-tests.sh:2,test-exporter-framework.sh:2,4,lib/test-helpers.sh:3,173}`）；`DESIGN:320-321`（本节插入前为 317-318）的 `P2-1/P2-2` 是**审计严重级**编号，保持不变。

**G2 修改清单**：

| 文件 | 修改原因 | 影响范围 | 验证方法 | 回滚方案 |
|---|---|---|---|---|
| `README.md` | 标题/状态/目录树/当前状态改 M0～M4，新增命名对照 | 入口文档口径 | 文档一致性核对 | 恢复上一版 |
| `docs/DESIGN-AND-ACCEPTANCE.md` | 标题、第 9/10/11/14/15 节阶段名改 M；新增 M2 子步骤与门禁写法；P2 澄清 | 设计与验收口径 | 同上 | 同上 |
| `docs/2026.12.27.ai-readme.md` | 交接提示词阶段名改 M | 交接口径 | 同上 | 同上 |
| `docs/INSTALL-UNINSTALL-PATHS.md` | 标题/状态/各节阶段名改 M；6.3 整平台卸载归属沿用原口径 M2（原文“等 Phase 2 补”，范围以 M2-G1 为准） | 运维文档口径 | 同上 | 同上 |
| `deploy/platform-ctl.sh:3,18`、`deploy/modules/exporter-framework/install-exporter.sh:3` | 注释阶段名改“（phase2/）” | 仅注释/横幅 | `bash -n` + 7 组测试 | 恢复注释原文 |
| `tests/{run-tests.sh,test-exporter-framework.sh,lib/test-helpers.sh}` | 注释阶段名改 M | 仅注释 | `bash -n` + 7 组测试 | 恢复注释原文 |

**保留不改（有意）**：`docs/2026.12.26.ai-readme.md`（历史归档，保留当时措辞）、`tests/baseline-phase1/**`（phase1 原用例快照，改动会破坏“原始基线”属性）。

**追加（同日，用户授权）**：证据文件 `docs/temp/Phase 1测试.md` → `docs/temp/M1-验收测试.md`（`git mv`，内容与 CRLF 行尾未变，401 行）；22 处引用（`README.md` 4、本文件 12、`2026.12.27.ai-readme.md` 5、`INSTALL-UNINSTALL-PATHS.md` 1）已同步，除本记录与 README 目录树注释外不再出现旧文件名。历史归档 `docs/2026.12.26.ai-readme.md` 不含该引用，无需处理。测试不引用该证据文件，无需重跑。

**G3 本地验证结果**：
- `bash -n`：`deploy/platform-ctl.sh`、`deploy/modules/exporter-framework/install-exporter.sh`、`tests/{run-tests.sh,test-exporter-framework.sh,lib/test-helpers.sh}` 全部通过；
- `bash tests/run-tests.sh`：**7/7 组通过**（`rollback-failures` 10/10 等，与改动前一致，仅注释改动）；
- `bash tests/baseline-phase1/run-regression.sh`：**4/4 用例通过**（phase1 82 项只读基线）；
- `deploy/` 禁用语言扫描：`.py/.js/.pl/.rb/.go/.jar` = 0，解释器调用 = 0；
- `phase1/`（排除 `docs/temp/`）仍为 96 文件，未被修改；`deploy/lib/{paths,lib,manifest,evidence}.sh` 与 `phase1/deploy/common/` 仍逐字节一致。

**是否 GO**：本次不改变任何验收结论；M1 验收结论不变，M2 仍处于 M2-G0（只读）。

**G4 独立只读审计（2026-12-27，独立 agent 执行，非实现者自审）**：**通过 —— 无 P1/P2**。核验要点：`git diff` 仅注释/文档文本（`deploy/` 无逻辑/变量/函数/命令变化，`platform-ctl.sh:18` 属 `usage()` 帮助文本）；rename 相似度 100%，与 `HEAD` blob 去掉行尾后 sha256 一致（401 行）；22 处新名引用逐文件核对吻合；`P2-1/P2-2` 未被改写；本节断言（7/7、4/4、禁用语言文件 0、解释器调用 0、`phase1/` 96 文件、`deploy/lib/*` 逐字节一致）全部为真；无 BOM/编码漂移；安全不变量（fail-closed、600/root:root、回滚 exit 3、密码不打印）未被削弱。

**P3 处置**：已关闭本次引入的 4 条 —— 本记录内 `P2-1/P2-2` 行号改注为 `320-321`；组合写法统一用连字符（`M2-G0`、`M2-2-G3`，`2026.12.27.ai-readme.md:1,5` 同步）；README 目录树把 `temp/` 拆为独立节点、顶部状态补回 `FROZEN`；§14.7“测试文件未改动”限定为该轮记录，本轮 5 处 `tests/` 改动仅为注释行，断言与用例不变。审计提出的“6.3 整平台卸载归属变更”经复核**已按事实现状改回 M2**（原口径即“等 Phase 2 补”，M3/M4 无依据；是否纳入本阶段以 M2-G1 为准）。**记录不改**：§14.6 的 `:302-402` 越界 1 行（既有缺陷，非本次引入，待下次修订）；`2026.12.27.ai-readme.md` 工作区 CRLF（既有状态，`.gitattributes` 提交后仓库内仍为 LF）；根目录 `phase1.zip`、`phase2-2026.12.27.zip` 仍为未跟踪快照。

**M2 路线与契约定稿（2026-12-27 追加；依据独立审计反馈，文档-only）**：
> 阶段：M2-G0 复核后 · 口径统一（不改脚本与产品逻辑）
> 修改文件：`docs/DESIGN-AND-ACCEPTANCE.md`（第 11 节 M2 条目、子步骤口径，新增 §11.1 冻结项）、`README.md`（第 86-93 节 M2 状态一句）
> 原因：`2026.12.27.M2-G0.md` 自行改写了 M2-4/5/6 语义，与本文件冲突；审计另确认两处 P1（signals 测试在 Linux 失效、单一模块注册机制缺失）
> 影响范围：仅 M2 阶段定义与冻结口径，不涉及 M1 结论、不涉及代码
> 验证方法：文档一致性 grep（`M2-4`/`M2-5`/`M2-6` 全仓唯一口径、无 `Phase N` 新增）；`deploy/`、`tests/` 零改动
> 回滚方案：恢复本节上一版第 11 节与 README 第 92 行
> 未验证/待确认：`M2-1-T` 的 Linux 12 项实测仍为 `[待实机验证]`；`deploy/registry/modules.conf` 尚未创建（属 `M2-2` 实施项）
> 是否 GO：否（M2 尚在 M2-G0，未进入实现）

## 15. 路径所有权与二次开发检查清单

> 面向专业运维/二开；非专业操作步骤见 `INSTALL-UNINSTALL-PATHS.md`（同一事实源，避免重复维护两套清单）。

### 15.1 路径所有权（当前 M1 事实）

| 路径/对象 | 归属 | 规则 |
|---|---|---|
| `/opt/monitoring` 根及子目录 | 平台安装根（`P1_ROOT`） | 子模块只在约定子路径写自己的产物；共享目录（`secrets/`、`state/`、`backups/`、`logs/`、`run/`）只追加，不改整目录权限/属主 |
| `runtime/redis_exporter`、`secrets/redis_exporter.env`、`etc/systemd/redis_exporter.service` | exporter 模块 | 只由本模块声明/写入；manifest 登记；卸载精确删除 |
| `/etc/systemd/system/redis_exporter.service` | 系统锚点（模块经 `systemd.sh` 创建） | 符号链接指向 `$P1_SYSTEMD_DIR/<service>.service`；manifest 记录 `symlink` + `systemd-unit`；只删链接本身 |
| 系统用户/组 `redis_exporter` | 模块安装时创建（仅不存在时） | manifest 记录 `user`/`group`；卸载按记录删除；非本工具创建不覆盖 |
| `state/manifest.list` | 平台共享清单 | 模块通过 `manifest_add`/`manifest_remove` 登记；卸载前做全局混合清单校验（11 类型/根记录/白名单/路径 containment） |
| `backups/exporter-*`、`logs/*`、`run/.lock` | 模块/平台共享 | 当前不自动清理；保留用于回滚/排障/审计 |
| `$P1_TMP_DIR/phase1-exporter-*` | 在线下载临时目录 | 成功/回滚清理；异常断电可能残留 |
| `/run/phase1/audit.log` | 审计兜底 | 仅 `$P1_LOGS` 不存在时写入；正常路径不触发 |

### 15.2 新增 Exporter / 模块检查清单（二开必读）

1. **路径**：使用 `deploy/lib/paths.sh` 变量，不写死 `/opt/monitoring`；产物全部放 `$P1_ROOT` 内（唯一例外：systemd 锚点经 `P1_SYSTEMD_UNIT_DIR`）；不写 `/etc` 其他位置；
2. **Manifest**：所有文件/目录/符号链接/用户/组/systemd-unit 必须通过 `manifest_add` 登记；卸载只删“本模块声明 + manifest 精确登记 + 校验通过”的项；禁止通配/递归删除其他模块记录；
3. **模块结构**：`exporters/<component>/` 提供 `module.conf`、`install.sh`、`verify.sh`（必需）、`uninstall.sh`（可选，入口 `declare -F` 守卫）；模块顶层只允许变量/函数定义，无副作用；
4. **必需函数**：`module_prompts`、`module_write_config`、`module_render_config`、`module_render_unit`、`module_verify_extra`；`module_write_config` 负责目录/权限/manifest 并调用 `module_render_config <临时输出路径>` 后原子替换到 `$CONFIG_FILE`；
5. **安全**：`LISTEN_ADDR=127.0.0.1`；配置 600/root:root；不把凭据写入命令行/unit ExecStart/日志/evidence；不改/不重启生产中间件；非受管同名产物/锚点 fail-closed；
6. **禁止依赖语言**：不引入 Python/Node.js/Perl/Ruby/Go/Java 运行时；在线归档校验复用 `adapters/linux-systemd-openresty/archive.sh`，网络探测复用 `network.sh`；不新增 `.py/.js/...` 文件；
7. **错误/回滚**：失败自动回滚并保留备份；回滚不完整 exit 3 + `failed-rollback-incomplete` 审计；信号中断回滚幂等；
8. **测试**：新增/修改必须补对应测试（行为、负向、回滚、安全边界、fixture 隔离），并保持 phase1 原始 82 项基线只读通过；本地验证后按第 13 节门禁做独立只读审计，未授权不得生产部署；
9. **文档**：路径/安装/卸载行为变化必须同步更新 `INSTALL-UNINSTALL-PATHS.md` 与本节；修改清单保留“路径/原因/影响/验证/回滚”五要素。

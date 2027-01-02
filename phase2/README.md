# 监控平台重构（`phase2/` 工程）

> **阶段命名（定稿）**：本工程内一律写 **M0～M4**，不再使用 “Phase N”（避免与目录名 `phase2/` 混淆）。对照关系：M0 = 原 Phase 0 / Phase 0.3（已合并）、M1 = 原 Phase 1、M2 = 原 Phase 2、M3 = 原 Phase 3、M4 = 原 Phase 4；子步骤写 `M2-0`…`M2-6`，门禁写 `G0`～`G5`、组合写 `M2-G0`。历史归档文档保留原措辞，不做回改。

> 状态：**M0 设计基线已冻结（FROZEN v1.0）；M1（平台核心 + Linux 适配 + Exporter 首个模块）已完成并通过验收（本地 G0～G4 + G5 目标 Linux 实机：在线/首次离线安装、幂等、verify、list、uninstall、卸载后检查、负向安全自检全部通过，证据 `docs/temp/M1-验收测试.md`）；M2-3 已完成并通过 G4；M2-4/M2-5/M2-6 已终止，由 M3 承接（编号与范围见 `docs/temp/M3/M3-总体设计.md` §1）；当前已交付 M3-1（多域命令面），M3-2 及之后未开工；9443 mTLS 采集链路待后续模块与现场验证，平台整体 GO 待该项完成**。
> 旧 `phase1/` 只读保留为生产基线；`temp-exporter/` 为历史归档，不是运行时依赖。

## 一、目标服务器硬约束（写死）

- **禁止在目标服务器安装/依赖语言运行时**：Python、Node.js、Perl、Ruby、Go、Java 等；不得要求 `pip`/`npm` 等包管理。
- **允许**：系统自带 Bash、GNU coreutils、awk、sed、grep、tar、gzip、curl、sha256sum、openssl、systemctl、ss、getent、useradd/groupadd 等；Exporter 允许静态二进制离线 `--bin`。
- `phase2/deploy/` 内不得出现 `.py/.js/.pl/.rb/.go/.jar` 等运行时脚本，不得调用解释器；测试也只用 Bash/awk 或预生成 fixture。
- 在线安装采用 **纯 Bash + GNU tar 安全校验**；无法可靠确认时 fail-closed，转离线 `--bin`。

## 二、部署方式（唯一部署目录）

只复制 **`phase2/deploy/`** 一个文件夹到目标机；`deploy/` 内不含文档/测试，不依赖 `phase1/` 或 `temp-exporter/`。

```bash
# 目标机（复制 deploy 文件夹后）
sudo bash deploy/platform-ctl.sh exporter list
sudo bash deploy/platform-ctl.sh exporter install redis [--auto|--online|--offline] [--bin <离线二进制>] [--bin-sha256 <sha256>]
sudo bash deploy/platform-ctl.sh exporter verify redis
sudo bash deploy/platform-ctl.sh exporter uninstall redis

# node_exporter（主机指标；离线必须自带 SHA256）
sudo bash deploy/platform-ctl.sh exporter install node_exporter --offline --bin <node_exporter> --bin-sha256 <sha256>
sudo bash deploy/platform-ctl.sh exporter verify node_exporter
sudo bash deploy/platform-ctl.sh exporter uninstall node_exporter

# 兼容薄入口（转发到 platform-ctl.sh exporter）
sudo bash deploy/install-exporter.sh install redis [--auto|--online|--offline] [--bin <离线二进制>]
sudo bash deploy/install-exporter.sh install node_exporter [--offline] --bin <node_exporter> --bin-sha256 <sha256>
```

**监听与采集边界（M3-2 起固定）**：所有 Exporter 一律只绑 `127.0.0.1`，不新增任何 Exporter 端口的 ufw 放行；跨机指标采集的唯一入口是本机 OpenResty `9443` + mTLS（客户端证书 + CN 路由绑定），`node_exporter` 的主机指标经 `/metrics/node` 代理到 `127.0.0.1:9100/metrics`。**本部署不会、也不应宣称"远程采集已打通"**——9443 路由与证书属 `gateway` 域（M3-7）。例外仅限阶段一既有口径：Docker 内部自监控 job 与阶段一遗留的直连 job（见 `docs/05-Prometheus采集与告警规范.md`）。

**命令面（M3-1 起为五个域）**：参数顺序固定 `<域> <动作> [组件]`。

| 域 | 动作 | 形状 | 落地阶段 | 当前状态 |
|---|---|---|---|---|
| `exporter` | list, install, verify, uninstall | 组件级 | M1（已交付） | 可执行 |
| `monitor` | list, install, verify, uninstall, status | 组件级 | M3-3 | 已登记 `reserved`：只支持 `--help`／`list` |
| `gateway` | list, install, verify, uninstall | 组件级 | M3-7 | 已登记 `reserved`：只支持 `--help`／`list` |
| `config` | render, plan, apply | 域级（无组件） | M3-4 | 已登记 `reserved`：只支持 `--help` |
| `ops` | backup, restore, verify | 域级（无组件） | M3-8 | 已登记 `reserved`：只支持 `--help` |

未实现的域不会去执行不存在的脚本：入口在 `registry_resolve` 阶段按 `rc=75`（预留）明确拒绝，`--help` 由平台侧代码常量打印（不读注册表，注册表损坏时仍可用）。`list` 是平台只读能力，可列出 `enabled` 与 `reserved`。动作集**不含** `repair`/`reconcile`（第一版裁定，修复只能由操作者显式发起 `apply`/`install`/`restore`）。

**`--root` 说明**：生产默认 `/opt/monitoring`，强制使用 `/etc/systemd/system` 与 `/tmp`；**非默认 `--root` 仅用于 fixture/演练**，必须同时将 `P1_SYSTEMD_UNIT_DIR`、`P1_TMP_DIR` 隔离到该根内（不能用于真实 systemd 主机自定义根）。

**全过程可见输出（不静默）**：入口分发、预检查、日志/证据路径、模式探测、下载/归档校验、配置渲染、备份、systemd、自测、安全审计、manifest 登记、卸载/删除、回滚/清理每一步都打印动作与结果（`[入口]`/`[安装]`/`[预检查]`/`[备份]`/`[配置]`/`[渲染]`/`[systemd]`/`[校验]`/`[审计]`/`[记录]`/`[锁]`/`[下载]`/`[归档]`/`[删除]`/`[回滚]`/`[清理]` 等）；失败打印 `[失败]` 及原因（多数附查哪里/修复建议）。Redis 密码只写入 600 配置，**任何输出/日志/evidence 都不打印密码**。

## 三、在线/离线/自动模式

| 模式 | 行为 |
|---|---|
| `--auto`（默认） | 先探测目标下载源；可达 → 在线下载+SHA256；不可达 → 明确提示离线 `--offline --bin` |
| `--online` | 明确要求在线；探测/下载失败直接退出，不静默降级 |
| `--offline` | 不联网；必须提供 `--offline --bin <路径>` |
| `--bin` | 离线优先，不进行外网探测 |
| `--yes` | 非交互：不等待输入、不安装系统依赖；Redis 参数用环境变量 `EXPORTER_REDIS_ADDR`（默认 127.0.0.1）、`EXPORTER_REDIS_PORT`（默认 16379）、`EXPORTER_REDIS_PASSWORD`（非 dry-run 必填；不落日志/命令行） |
| `--offline-dir` | 预留接口，第一版未实现（明确报错，使用 `--offline --bin`） |

**探测**：先 `curl --noproxy '*' -fsSIL`（HEAD，连接 3s/总 5s）；HEAD 被拒时用 `Range: bytes=0-0` GET 兜底；探测结果与耗时写入日志/evidence；失败只表示**目标下载源不可达**，不等于整个外网不可用；不自动安装依赖。

## 四、目录

```text
phase2/
├── README.md
├── docs/
│   ├── INSTALL-UNINSTALL-PATHS.md   # 安装/卸载/路径（非专业+运维，先读这个）
│   ├── DESIGN-AND-ACCEPTANCE.md     # 设计/契约/安全/验收/二开（专业）
│   ├── 2026.12.26.ai-readme.md      # 历史交接提示词（M1 归档；正文保留原措辞）
│   ├── 2026.12.27.ai-readme.md      # M2 交接提示词（M2-G0 只读核对与实施计划）
│   └── temp/
│       └── M1-验收测试.md           # M1 实机验收证据（2026-12-27 由 Phase 1测试.md 改名）
├── deploy/                          # 唯一部署目录（仅代码，无文档/测试）
│   ├── platform-ctl.sh              # 统一入口（五域子命令，当前仅 exporter 可执行）
│   ├── install-exporter.sh          # 兼容薄包装
│   ├── lib/{paths,lib,manifest,evidence}.sh
│   ├── adapters/linux-systemd-openresty/{network.sh,archive.sh}
│   └── modules/exporter-framework/{install-exporter.sh,lib/manifest-validation.sh,exporters/{common,redis,node_exporter}}
└── tests/                           # 回归/隔离测试（不随 deploy 复制）
```

> M1 适配层目前承载网络探测与 GNU tar 归档校验；systemd/用户组/权限/realpath 能力仍由 Exporter 模块公共脚本直接调用，计划在 M2 模块化时下沉到 adapter（设计文档已同步）。

## 五、测试

> 非专业/运维操作（安装、卸载、路径清单、安全删除注意）请先读 `docs/INSTALL-UNINSTALL-PATHS.md`；专业契约/二开见 `docs/DESIGN-AND-ACCEPTANCE.md`。

```bash
cd phase2
bash tests/run-tests.sh                          # 新平台/模块测试（11 组）
bash tests/baseline-phase1/run-regression.sh     # phase1 原始 82 项基线（只读）
bash tests/target-negative-selftest.sh /home/deploy   # 目标机负向安全自检（只写 /tmp，不碰 /opt/monitoring）
```

测试只读调用 phase1/临时 fixture，不碰真实 `/etc/systemd/system`、真实用户/组、宿主机 `/tmp`；Windows 不支持真实 symlink 的恶意归档 fixture 会记录 `[SKIP]` 并说明（目标 Linux 必须验证）。**设备节点夹具先做"能创建、能删除、清理干净"探针**：MSYS 下 `mknod` 返回 0 却生成只读 `chardev.lnk`（`rm` 报 `Operation not permitted`），此时显式 `[SKIP]` 而不是让清理失败污染工作根；探针建目录前还要过 `TMPDIR` 信任判定，**属主判定与权限判定分离**：`_device_probe_perm_ok <属主> <权限串>` 是纯函数（自己拥有要求组位与其他人位都无写位；他人的目录必须「sticky 且属主 root」——自己 1777 放行、他人 1777 判否、组可写 0770 判否；权限串必须整串 3/4 位八进制，`8700`/`x700` 一律判否），另有 `_device_probe_ancestor_ok` + `_device_probe_chain_ok` 把**祖先链逐级判到 `/`**（最终目录可信不等于路径可信）；建目录后还要读回实际权限必须是 `0700`，节点或目录残留一律把探针判失败，复核不过的目录不删只报绝对路径（并在退出前清空 `dir`/`node`，让信号清理不会去动这个"决定不删"的对象）。**清理必须闭环、且失败必须看得见**：信号路径（`INT/TERM/HUP`）由 `_probe_signal_cleanup <目录> <节点>` 负责，删完复核"节点是否还在 / 目录是否还在"，有残留就打印绝对路径并返回非 0，重复调用幂等；TMPDIR 下的探针夹具根（`PROBE_ROOT`）创建时写入身份标记 `.phase2-probe-root`（内容为该根的绝对路径），退出清理 `_probe_root_cleanup` 要求「名字符合 `.phase2-probe.*` + 属主仍是自己 + 不是符号链接 + 标记匹配」四条件全过才 `rm -rf`，其余情形只告警不删，并把 EXIT trap 的 `trap_rc` 抬到 21（映射为退出码 20）——探针根留下现场不可能再以 rc=0 结束。**夹具根自身也要验私密性**：建根后读回权限分三态——读回 `700` 记 `[PASS]`；本机 `stat` 不反映 `chmod` 记 `[SKIP]` 并写出实际读回值（不伪报通过，目标 Linux 上必须转成 PASS）；`chmod` 确实生效但读回不是 `700` 则**放弃该根**并告警（`rmdir` 收场），不拿一个不私密的根跑后续用例。另有一条守门断言：**根建成了却丢失（`mktemp -d` 成功但 `PROBE_ROOT` 为空）判 `[FAIL]`，不算 SKIP**——否则其下 6 段、18 条断言会静默塌陷成 SKIP，而整组仍报 `FAIL=0`、退出码 0。**属主判定只用 bash 内建 `$EUID` / `[[ -O ]]`**：`test-platform-safety.sh` 会把测试桩目录前置到 `PATH`，那里的 `id` 桩对 `-u` 无输出，凡是用 `$(id -u)` 判属主的写法在该套件下必然误判（有一轮 `a=1` 就是这么来的，现有一条断言专门盯这个）；`stat`/`uname` 无法用内建替代，故按"取不到或与 `-O` 矛盾即判否"处理，并各有 fail-closed 断言。`target-negative-selftest.sh` 在本地 Windows 为 4 PASS + 2 SKIP（symlink 项）；目标 Linux 实测 `PASS=8 FAIL=0 SKIP=0`（证据 `docs/temp/M1-验收测试.md`）。**套件自有的临时根（`t2-*`）必须收尾清零**：案例根登记走文件 `tests/.tmp/.t2-roots`——`t2_root` 的调用点都写成 `R="$(t2_root aNN)"`，在命令替换的子 shell 里追加数组会丢，父 shell 的收尾循环就一次都不会执行（曾因此每跑一遍漏下 58 个空目录）；收尾逐条删除后复核 `-e`/`-L`，残留打印绝对路径并让断言变红，另有一条守门断言「登记为空 → FAIL」，因为"没登记"等于"没清理"。登记本身也不许静默失败：登记表初始化失败即 `FAIL`；`t2_root` 登记写不进去时**不把目录交给调用方**（就地 `rm -rf` 回收并复核），返回非 0；58 个调用点统一写 `R="$(t2_root aNN)" || t2_root_lost aNN`，另有一条静态守门断言扫源码，确保没有哪个调用点退回到不检查返回码的写法。**"只有真机能证"的条目不能在真机上继续 SKIP**：R-36 的 `⑨m`（真实链接在 ensure 与 1-c 之间被真实删掉）、`⑩`（真实 `/ → /etc → /etc/systemd → /etc/systemd/system` 目录链）、`⑫-a/⑫-b`（真实替换 / 真实重建竞态）原先是无条件 `skip`，等于在 Linux 上也永不执行，现改为按能力探测真跑：不够条件才 SKIP 且写明缺什么（无符号链接 / 无真实 `/etc/systemd/system`），Linux 上必须是 PASS 或 FAIL。这三条的注入工具是 **PATH 包装器而不是函数桩**——桩替换的是判定，而它们要证的正是"真实文件系统动作落在两次判定之间"；包装器只替换事实（真 `rm`、真 `ln -s`），判定仍走 `path.sh` / `preflight.sh` 本体。包装器必须放在**变体子目录**里且**文件名与命令名逐字相同**（`$R36_WRAP/<变体>/<命令名>`）：第一版写成 `readlink-del` / `rm-restore`，PATH 命中不到，后果不是报错而是 `⑫-b` 静默退化成"真 `rm` 之后没有重建"→ 用例假绿。`⑫-a`（替换落在 `readlink` 返回后、`rm` 前）只断言"注入真发生"+"不得假成功"，实测 rc 原样写进文案：纯 bash 无法把"判等 + rm"做成原子操作，该残留窗口（A-02）只登记不关闭。**非 root 复跑的前置门（整改 10）**：套件取到工作根后会从工作根逐级上溯到 `/`，命中「组/他人可写且非 sticky」即打印一行 `[环境]` 原因并以退出码 13 终止——这样 `umask 002` 造成的 775 工作根只报一处，而不是让 11 条安装入口各自报「锚点目录链可被非 root 写入」；判据与产品侧 S-11 同源且不放宽，但它只判权限位、不判属主，属主维度仍由链门负责（边界见 §10.12）。`R-36 ⑧-b` 的口径约束改为 `[说明]` 输出、不计入 SKIP（该场景删掉的是他人拥有的普通文件目录项，数据本体经硬链接仍在，不得表述为「只删符号链接」）；`R_UID` 改用 bash 内建 `${EUID}`，避免 `id` 桩把 root 的文案污染成 `uid=unknown`。同一台机上**不要并发跑两份套件**：桩状态在 `/tmp` 共享会互相污染（实测可把 `platform-safety` 打到 `590/126/28`），证据必须在独占运行下取得。

**M3-1 新增断言（`test-platform-safety.sh` 的 R-38…R-50）**：五域命令集三方一致（usage == `route_exec` == 注册表 `CLI_CMD`，且等于 `_reg_domains`）；R-23 由"一个全局动作并集"改为"逐域各一个并集"（收紧）；`monitor install stack`→75、`config render`→75、错误分派矩阵 70/71/72/73；形状与域动作违规在加载期被 65/64 拦下、解析期逐行授权给出 74；`exporter` 回归逐字节比对；五域 `--help` 不 exec 未实现脚本；`list` 只列组件且拒绝多余参数；`reserved` 与域级行不进 `registry_modules_for`（该函数保持 M2-2 冻结签名，无"全量"开关，完整展示走 `registry_units`）。

## 六、阶段门禁（强制，详见 `docs/DESIGN-AND-ACCEPTANCE.md` 第 13 节）

G0 事实核对（`文件:行号`）→ G1 安全评审（不限于监控平台）→ G2 修改+五要素清单 → G3 本地静态/配置生成/回滚测试 → G4 独立只读审计（含安全，P1/P2 关闭）→ G5 仅审计通过+明确授权后生产部署/验收；未验证标 `[待确认]/[待实机验证]`，**未完成不得判定 GO**。

## 七、当前状态

- **M0 设计基线**：已冻结 v1.0（FROZEN；原 Phase 0 / Phase 0.3 合并至此）；
- **M1（已验收）**：代码已实现，本地验证通过（phase1 基线 82/82；新测试 7 组 116 断言 PASS + 2 项 symlink 环境 SKIP；详见 `docs/DESIGN-AND-ACCEPTANCE.md` 第 14 节）；已补全全流程可见输出（密码不打印）；**G4 独立只读审计/复审通过**；
- **M1 实机验收（G5）**：**通过**——2026-12-27 目标 Linux 测试机（Linux 5.15.0-130-generic x86_64，GNU tar 1.34）在线安装、首次离线 `--offline --bin`、幂等、`verify`、`list`、`uninstall redis`、卸载后检查及负向安全自检（真实 symlink 恶意归档、根目录 symlink、PAX/GNU longname，PASS=8 FAIL=0 SKIP=0）全部通过（证据 `docs/temp/M1-验收测试.md`）；
- **M2（进行中）**：能力下沉 + 模块化 + 单一模块注册机制（`deploy/registry/modules.conf`）；当前处于 **M2-G0 事实核对（只读）**，步骤与冻结项以 `docs/DESIGN-AND-ACCEPTANCE.md` 第 11 节为唯一口径（`M2-0`、`M2-1`、`M2-1-T`、`M2-2`…`M2-6`），门禁组合写 `M2-G0`…`M2-G5`；
- 平台整体 GO：待 9443 mTLS 采集链路（需后续 middleware/路由模块生成 9443 路由后）现场验证；采集拓扑 9443 mTLS 实际抓取仍待现场验证。

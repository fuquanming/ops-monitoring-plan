# `M2-1-T2` 实施设计 v2：测试工作根与清理（已实施，MSYS 与 Linux 均全绿）

状态：**设计稿 v2.9（自审两轮 14 项 + 按《审计范围》再审两轮 39 项 + 实施期本地实测 8 项 + Linux 首跑 4 项，共 65 项已修复；代码已按本文件实施，MSYS 结果见 §10.1，Linux 首跑与复跑见 §10.2）**。v2.7 的第七轮结论 NO-GO 未变，v2.8/v2.9 不是外部复审结论，提交复审需另行安排。Linux 复跑已全绿：七组 7/7、`platform-safety PASS=263 FAIL=0`、负向自检 `8/0/0`；仅 `tar-safety` 有 1 条 `SKIP`（普通用户无 `mknod` 权限，属环境能力缺失）。
范围：仅 `phase2/tests/`。不修改 `phase2/deploy/`、`phase1/`、生产配置；不改写 `M2-1` 的实机验收事实（`2026.12.27.M2-1.md` §8.9）。

## 0. 修订记录与审查意见对照（v1 → v2.8）

v2 只修设计文本，未动任何代码。逐条落点：

| 审查项 | v1 的问题 | v2 的修订位置 |
|---|---|---|
| P1-01 证据复制失败后仍会删原目录 | §6.6 伪代码在 `keep_rc=30` 后仍调用 `cleanup_workspace` | §6.6 改为「30 则跳过清理」，并新增 `protect_workspace`；§6.4 把 meta 写入失败也归入 30 |
| P1-02 触发条件未覆盖「无 FAIL 但 rc≠0」 | 仅 `FAIL_COUNT>0 \|\| KEEP` | §6.4 触发条件改为 `FAIL_COUNT>0 \|\| rc≠0 \|\| KEEP=1`；`rc` 在 trap 首行保存 |
| P1-03 A7 实际只验证了「不存在」 | fixture 未保证 `sub` 存在 | §8 A7 补 fixture 前置，断言必须命中 `normalize_root` 而非 `-e` |
| P1-04 启动清理只看标记 | `cleanup_leftovers` 与 `cleanup_workspace` 两套判断 | §5.3 `owned_dir_authorized` 单一授权函数，9 项检查；两个入口共用 |
| P2-01 完整性判定过弱 | 只比数量 + 清单 | §6.5 改为「相对路径集合一致（文件/目录/链接三张清单）+ 关键文件 sha256 一致」；v2.2 再扩为五张（链接单列 `-type l`，新增链接目标清单） |
| P2-02 证据目录可能撞名 | `<组>-<时间>-<pass/fail>` | §6.4 用 `mktemp -d` 原子唯一目录，禁止覆盖 |
| P2-03 并发套件互相清理 | 未定义 | §7.1 `workroot_lock`（`mkdir` 原子锁 + pid）；§2 增 I9 |
| P2-04 `.evidence` 口径自相矛盾 | §7.1 说剪枝加入、§11 说不在扫描范围 | §7.1 与 §11 统一为「`find -prune` 排除，不作为待检对象」 |
| P2-05 A5/A6 前置不冻结 | 未保证路径存在 | §8 统一「合法 fixture → 验证通过 → 只改一个属性 → 验证对应原因」 |
| P2-06 生命周期与 trap 职责不清 | 未定义半成品与 trap 注册时机 | §6.2 / §9.1 明确阶段顺序：预检 → 建区 → 注册 trap → 规范化 → 登记（含标记）→ 执行；半成品用 inproc 授权丢弃（v2.2 把「包含校验」与「写标记」合并进登记） |
| P2-07 `cleanup_owned_dir` 未定义 | §7.2 引用了不存在的函数 | §5.3 纳入正式接口，四个调用方共用 |
| P2-08 `prepare_phase2_test_copy` 守卫语义不清 | 只做字符串包含 | §6.7 明确 canonical 判定、禁止逃逸、禁止删工作区本身、删除前打印目标 |

v2.1（2026-12-27）：只把 §12 六项的实测结果回写，不改任何设计决策；六项中五项已在 MSYS 本机确认，`.gitignore` 一项给两个方案待选（v2.2 已按复审选 A）。

v2.2（2026-12-27，处置第二轮复审）：**仍只改文档，未动代码**。

| 复审项 | 结论 | 落点 |
|---|---|---|
| P1-01 `inproc` 与独立脚本冲突 | **采纳**：新增统一进程内注册接口 `owned_dir_register`，授权仍只有 `owned_dir_authorized` 一个 | §5.1、§5.3、§6.1、§6.2、§7.2、§7.4、§9.1、A24/A28/A29 |
| P1-02 拒绝清理却返回 0 | **采纳**：`clean_rc=10` 覆盖最终码为 10；优先级 `30 > 20 > 10 > 原 rc`；原 rc 始终打印 | §6.6、§10、A31 |
| P2-01 链接目标未比较 | **采纳**：第 3 张清单收窄为 `-type l` 纯路径，新增第 4 张「路径 → 目标」清单（`readlink`，不带 `-f`） | §6.5、A20、A33 |
| P2-02 glob 无匹配 | **采纳**：候选逐个 `[[ -e ]] \|\| continue`；`cleanup_owned_dir` 显式拒绝含通配符的参数 | §5.3、§7.1、A30、A34 |
| P2-03 pid 写入失败 | **采纳**：新增 `rc=32`，只回收「本进程刚建且仍无 pid 文件」的锁 | §5.1、§5.5、§9.2、A32 |
| §12.1 `.gitignore` | **决策 A**：只新增 `phase2/tests/.gitignore`；内容见 §14（该轮只设计，文件于 2026-12-28 创建） | §12.1、§14 |
| §13 三项 | **全部采纳** | §13 |

v2.3（2026-12-27，处置第三轮复审）：**仍只改文档**。三个 P1 都在失败路径上：

| 复审项 | 结论 | 落点 |
|---|---|---|
| P1-01 标记写失败后无法 inproc 清理 | **采纳**：标记改「临时文件 + 回读校验 + 原子发布」（v2.4 起发布由 `mv` 改为 `ln` 无覆盖）；正式标记已存在时不覆盖、按归属判定；登记先于标记，标记失败仍可授权删除 | §5.3.1、§5.3.2、§6.2、§9.1、A35/A36 |
| P1-02 独立脚本 trap 装在登记之后 | **采纳**：改为 `mktemp -d` → **立即装 trap** → `owned_dir_register`；登记失败时清理仍走授权，拒绝则打印残留警告 + 人工命令 | §7.2、§7.4、§9.1、A38 |
| P1-03 pid 写失败后 A32 预期矛盾 | **采纳方案 A**：确认锁由本次 `mkdir` 创建后，清 `pid` 异常对象 + `rmdir` 回收；A32 改为「32 → 已回收 → 再次取锁成功」，并新增唯一函数级注入点 `workroot_lock_pid_path` | §5.1、§5.5、§9.2、A32 |
| P2-01 `write_meta` 无接口定义 | **采纳**：§5.1 正式定义签名/返回/原子性/覆盖策略 | §5.1、§6.4、A27 |
| P2-02 启动清理 10/20 未区分 | **采纳**：10=`[跳过]`、20=`[告警]`并计入启动告警数，页脚必须报告；允许继续七组 | §7.1、§9.2、A30 |
| P2-03 注册表语义未冻结 | **采纳**：新增「注册表契约」小节，冻结幂等/注销/失败保留/定界不误伤 | §5.3.4、A37 |

v2.4（2026-12-27，处置第四轮复审）：**仍只改文档**。本轮 4 个 P1 中有两个直接关系安全目标：

| 复审项 | 结论 | 落点 |
|---|---|---|
| P1-01 `list()` 参数错位，五张清单形同虚设 | **采纳**：改为 `list_to <dir> <out> <find 表达式…>`（`shift` 传参）+ 不经管道（`find` 失败即返回）+ `sha256sum` 比对排序后文件；A20 增内容级断言，新增 A45 | §6.5、A20、A45 |
| P1-02 套件退出二次 `cleanup_leftovers` 会删掉子测试拒绝保留的现场 | **采纳**：`on_suite_exit` **只释放锁 + 打印页脚**，不再枚举清理；本轮遗留交由下一轮启动清理（且只认 `CLEANUP_ALLOWED`）。新增 A39 跨进程验证 | §7.1、§9.2、A39 |
| P1-03 独立入口不取锁，启动清理可删其活动目录 | **采纳方案一**：`test-tar-safety.sh` / `target-negative-selftest.sh` 也取同一把锁；套件子进程通过 `PHASE2_TEST_LOCK_PID` **继承**而不重复取锁、不释放。新增 A40～A42 | §5.5、§7.1、§7.2、§7.4、§9.2、A40/A41/A42 |
| P1-04 `.phase2-test-keep` 写失败后，下轮仍可能删掉待保留现场 | **采纳**：归属标记升级为**状态机**（`ACTIVE` / `CLEANUP_ALLOWED`）；`crossrun` 只删 `CLEANUP_ALLOWED`，其余一律跳过。新增 `mark_cleanup_allowed`，A43/A44 | §5.3.1、§5.3.2、§5.3.4、§6.6、§7.1、A43/A44 |
| P2-01 悬空符号链接让 `cleanup_workspace` 直接返回成功 | **采纳**：`[[ -e \|\| -L ]]` 双判，之后一律进授权（授权第 2 项拒绝链接）。新增 A46 | §6.3、A46 |
| P2-02 临时标记名固定 `.tmp.$$`，可被占位/跟随链接 | **采纳**：改用 `mktemp "$canon/.phase2-test-owned.tmp.XXXXXX"`（O_EXCL、随机、不跟随链接），只清自己创建的那个 | §5.3.1、A47 |
| P2-03 `mv -f` 可能覆盖他人刚发布的正式标记 | **采纳**：初次发布改用 `ln <tmp> <final>`（目标存在即失败，原子无覆盖；MSYS 实测 `0/1/1`）；`mv` 仅用于**状态转换**（改写自己的标记） | §5.3.1、§5.3.4、A47 |
| P2-04 注册表初始化责任不清、`set -u` 行为未定 | **采纳**：`OWNED_DIRS` 惰性初始化（`${OWNED_DIRS:-}`），由 register/authorized 内部保证；调用方不得预置、不得改成数组 | §5.3.4 |

v2.5（2026-12-27，处置第五轮复审 4×P1 + 6×P2）：**仍只改文档，未动代码**。本轮引入一层外部凭据，解决「回滚失败后仍可能被下轮删」这一类 fail-open。

| 复审项 | 结论 | 落点 |
|---|---|---|
| P1-01 状态转 `CLEANUP_ALLOWED` 后清理返回 10 未回滚 | **采纳**：删除改为两阶段凭据——① 工作根 `pending` 账本登记 → ② 标记转 `CLEANUP_ALLOWED` → ③ 删除；**任何非 0 返回都先撤销账本记录再尝试 `mark_active`**。跨轮次删除需「账本有条目 **且** 标记 `CLEANUP_ALLOWED`」双条件 | §5.1、§5.3.4、§5.6、§6.3、§7.1、§9.1、A48～A50 |
| P1-02 `set -e` 下 `cmd; rc=$?` 可能执行不到 | **采纳**：所有「失败后仍要执行保护逻辑」的调用一律改 `if cmd; then rc=0; else rc=$?; fi`；禁用 `(( expr ))` 作为独立条件语句。新增 A51 在 `bash -e -c` 下整链复测 | §6.3、§6.4、§6.6、§7.1、§7.2、§7.4、A17/A19/A21/A27/A51 |
| P1-03 `protect_workspace` 两步都失败仍可能被下轮删 | **采纳（结构性修法）**：跨轮次删除的放行条件移到外部账本——保留路径（30/10/14）根本不写账本，`mark_active` 与 keep 标记是否写成功都不再是最后一道防线。`pending` 写在已校验可写的工作根，且只有持锁者能写 | §5.6、§6.6、§7.1、§9.1、A48 |
| P1-04 五张清单未覆盖全部普通文件内容 | **采纳方案 A**：第 5 张清单改为**全量普通文件**「相对路径 + SHA-256」清单（`find . -type f -exec sha256sum {} +` 两侧排序后 `cmp`），两个关键文件自然包含；不再存在「非关键文件内容不一致却通过」的窗口 | §6.5、A20、A45 |
| P2-01 `cut` 失败码未检查 | **采纳（结构性消除）**：全量清单两侧都从各自根 `cd` 后生成，输出格式天然一致，不再需要 `cut`；同时删除该失败点 | §6.5 |
| P2-02 `evidence_complete` 临时目录失败路径未定义 | **采纳**：`mktemp` 失败 → 返回 20；**创建成功后才装 trap**；trap 清理失败只告警 | §6.5 |
| P2-03 套件退出锁释放失败无处理 | **采纳**：`workroot_unlock` 返回 0/1；失败打印 `[告警] 锁释放失败：<lock>`（含人工命令），**不覆盖套件 rc**（单列冻结规则） | §5.5、§7.1、§9.2、A52 |
| P2-04 A27 缺 `write_meta` 注入点 | **采纳**：新增 `write_meta_tmp <dst>`（默认 `mktemp`），A27 拆成三子例：不存在目录（真实路径）、临时文件创建失败（注入）、已有 `meta.txt`（不覆盖 + sha 不变） | §5.1、§6.4.1、A27 |
| P2-05 证据目录命名与 label 规则不一致 | **采纳**：固定为 `<label>-<suffix>-<UTC>-XXXXXX`，`suffix ∈ {fail, error, keep}` 由触发原因唯一决定；`label` 与 `suffix` 都过 `[A-Za-z0-9._-]` 清洗 | §6.4、A19、A20 |
| P2-06 跨轮次 `rm` 失败后停在 `CLEANUP_ALLOWED` | **采纳**：`workroot_cleanup_leftovers` 在 20 分支同样「先撤账本、再 `mark_active`」，下一轮 `[跳过]`；新增 A49 闭环断言 | §5.6、§7.1、A49 |

v2.6（2026-12-27，处置第六轮复审 `修订06计划` 的 4×P1 + 9×P2）：**仍只改文档，未动代码**。本轮只修失败路径、两处契约不一致与三个入口的退出码，不新增架构层。

> 编号提醒：本轮报告沿用 P1-01～P1-04 / P2-01～P2-09，但与 v2.5 处置的第五轮**同号不同事**。以本表为准。

| 复审项 | v2.5 状态 | v2.6 落点 |
|---|---|---|
| P1-01 `set -e` 下仍有未判码命令（`sort`、`printf >>`、`: >`）；A51 只测 `cp`/`rm` | 部分关闭（I17 已定，`sort` 与 `4a/4b` 的创建/追加未判） | §6.5 增「逐条判码」表，伪代码一律用 `if … else` 或 `\|\|` 接收返回码；`sort` 失败 → 20；A51 扩到 cp/rm/账本三例，新增 A56/A57/A58 |
| P1-02 `crossrun` 双凭据契约不统一（只查标记不查账本） | v2.5 已含账本（§5.3.2 第 8 项） | §5.3.2 冻结「`crossrun` 七条件」单点定义；A24/A48 增**直接调用授权函数**的子例（不只看启动清理外围） |
| P1-03 两份凭据同时撤销失败 → 下轮仍删，却被描述成「已保护」 | **未关闭**（§7.1 只打印 `[告警]`，文案声称安全） | §5.6 增「撤销失败矩阵」（2×2）；§7.1 的 20 分支按实际结果分别打印 `[告警]` 或 `[严重]` + 人工命令；新增 A53/A54/A55（A55 如实断言 fail-open 边界，不假称自愈） |
| P1-04 独立脚本 EXIT trap 清理失败仍 `exit 0` | **未关闭**（§7.2 仍是 `exit "$trap_rc"`） | §5.7 新增 `workroot_exit_code_map` / `workroot_script_exit`；§7.2/§7.4 的 trap 只调它；新增 A59/A60（含静态断言，防逻辑分叉） |
| P2-01 清单按换行分隔，含换行路径会误判 | 未处置 | **决策 B**：首步检测换行路径 → 20（`reason=newline-in-path`）；链接目标改为字节级读取并拒绝含换行目标；A62/A63 |
| P2-02 「完整」范围未定义（特殊文件/权限/属主/时间戳） | 未处置 | §6.5 冻结为**内容级完整性**四类；非 f/d/l 类型出现即 20（`reason=special-file`）；§10 验收口径同步收窄 |
| P2-03 证据失败时未打印 `dst` | 未处置 | `keep_evidence` 建 `dst` 后即存 `KEEP_EVIDENCE_DST`；任何 30 分支打印 `[证据失败] 证据目录=<dst>`；A21 增断言 |
| P2-04 启动清理内部 rc 与函数 rc 混写（A49 写「第一轮 rc=20」） | 表述矛盾 | A49 拆清：`cleanup_owned_dir` rc=20、`workroot_cleanup_leftovers` rc=0、`STARTUP_CLEAN_WARN=1` |
| P2-05 跨轮次 `mark_active` 在 inproc 授权下撤不掉 | 未处置 | `owned_dir_set_state <dir> <state> <inproc\|crossrun>`；`mark_active` 增第二参数，启动清理传 `crossrun`（§5.3.4） |
| P2-06 解锁用 `rm -rf` 删除范围过宽 | 未处置 | `workroot_unlock` 改为「验目录 → 验 pid 文件 → 验内容 → `rm -f` pid → `rmdir`」，非空即拒并告警；A61 |
| P2-07 既有合法标记目录可经 `register` 转成 inproc 授权 | 未处置 | §5.3.1 第 7 步收紧：仅「本进程已登记过的同一 canonical」幂等放行；其余（含 `CLEANUP_ALLOWED` 历史目录）一律 10；A64 |
| P2-08 独立入口「取锁→建目录→装 trap」之间强杀仍有残留窗口 | 未处置 | §9.1 与 B→C 窗口并列记录，明确不声称可自动回收 |
| P2-09 `A33` 无法归因到具体清单 | 未处置 | `list_same <a> <b> <name>` 打印 `[证据校验失败] manifest=<name>`；五张清单各具名；A33 断言名称 |

v2.7（2026-12-27，处置第七轮复审 `修订07计划` 的 4×P1 + 6×P2）：**仍只改文档，未动代码**。本轮**没有新增架构层**：P1-01/P1-02 用「删代码」的方式解决（少两个函数、少一层拼接），P1-03 用账本里多一个记录类型解决（不新增文件），P1-04 明确定界而不是加一个做不到的校验。

> 编号提醒：本轮沿用 P1-01～P1-04 / P2-01～P2-06，与第六轮**同号不同事**。以本表为准。

| 复审项 | v2.6 状态 | v2.7 结论 | 落点 |
|---|---|---|---|
| P1-01 `wc -l -ne 0` 把**每个**正常链接都判成「目标含换行」 | **确认为 v2.6 引入的真缺陷**（`readlink` 自己会补一个行结束符） | 判据改为「换行数 **≥2** 才拒」；本机实测：`readlink -- <node_modules 链接> > f` → `wc -l=1`、`od -c` 末字节 `\n` | §6.5 链接目标比对、§12 第 7 项、A65 |
| P1-02 `"$p -> $t"` 拼接两字段有歧义（目标本身可含 `->`） | 未处置 | **结构性消除**：不再拼接、不再生成第 4/5 张清单文件，改为**逐链接字节比对**（两个 `readlink` 原始输出文件 `cmp -s`）；删除 `list_make`/`list_append`（函数从 4 个减到 2 个） | §6.5、A33/A66 |
| P1-03 两份凭据同时撤销失败 → 下一轮仍会自动删除（fail-open） | **未关闭**（§5.6 矩阵第 4 行如实承认） | **改为 fail-closed，且依据不依赖撤销是否成功**：删除前**预提交** `B`（busy）记录（与 `A` 同一账本文件，只多一个记录类型）；顺序冻结为 `mark → A → B → rm`（`A` 必须在 `B` 前：`A` 而无 `B` 是**唯一的可删态**「已批准、未开始删」，否则 `crossrun` 永远无对象可删、A44 变成死断言）；`crossrun` 要求「`A` 存在 **且** 无 `B`」；撤销只有**一个**写入点（`pending_drop` 一次撤掉 `A`+`B`）。**不变量：凡调用过 `rm` 的目录，账本里必有 `B`；`B` 只在删除成功后撤** ⇒ 删过而没删成的目录，下一轮必拒，与撤销成败无关。代价：删除中途被强杀不再自动续删（`B` 残留 → `[跳过]` + 人工命令），§5.6 写明 | §5.1、§5.3.2、§5.3.3、§5.3.4、§5.6、§6.3、§7.1、§9、A55/A70 |
| P1-04 继承令牌可被同 UID 进程读 pid 文件后伪造成立 | 未处置 | **明确定界，不加做不到的校验**：`ps`/`pstree`/`/proc` 父子链不在依赖白名单内，`kill -0` 又无法区分 EPERM 与已退出（§12 第 4 项），因此把锁定义为**协作式互斥**（防误启动、防并发互删），**不宣称**能防同 UID 伪造；A41 只断言「令牌不匹配 → 31 且不改写锁」，并写明「匹配即放行」是设计而非缺陷 | §2 I9、§5.5、§11、A41 |
| P2-01 `§5.3.4` / `§5.6` 的凭据顺序与 `§6.3` 相反 | **确实存在两套说法** | 冻结为 §6.3 的顺序：`ACTIVE → mark_cleanup_allowed → A → B → 删除 → 成功撤 A/B`；§5.3.4 表与 §5.6 生命周期图同步 | §5.3.4、§5.6 |
| P2-02 `mark_cleanup_allowed` 要求标记存在，导致「标记写失败（14）」的真实生命周期永远无法回收；A35 只测了底层函数 | **确认为真** | `mark_cleanup_allowed` 对「已登记 + 标记缺失」直接返回 0（没有状态可转，授权已由注册表给出）；`owned_dir_register` 返 14 时 `new_workspace` 打印警告**继续执行用例**（不让内部码 14 变成用例失败码）；新增 A69 走**真实 EXIT trap** | §5.3.4、§6.2、A35/A69 |
| P2-03 A59 要求「trap 只出现 `workroot_script_exit`」，与 trap 里还有 `trap_rc=$?` / `unset -f rm rmdir` 冲突 | **确认为真** | 静态断言改为「trap 体逐行白名单」：只允许 `trap '…' EXIT` 内的 `trap_rc=$?`、`unset -f rm rmdir 2>/dev/null`、`workroot_script_exit "$TMP" "$trap_rc"`，出现任何其它行即 FAIL | A59、§10 |
| P2-04 §12 第 3 项写 `mkdir -p "$WORKROOT"`，与 §5.2「用户指定根不自动创建」冲突 | **确认为真（旧文本残留）** | 删除 `mkdir -p`：父目录由 `workroot_require` 保证存在（默认根才创建），只 `mktemp -d "$WORKROOT_CANON/xxx.XXXXXX"` | §12 第 3 项 |
| P2-05 `.evidence` 可以是符号链接，证据被写到测试目录之外 | 未处置 | `keep_evidence` 第 0 步：`! -L "$EVIDENCE_ROOT"` 且 canonical 严格位于 `<tests>` 之下，否则 30（`reason=evidence-escape`），**不跟随链接写入** | §6.4、A67 |
| P2-06 账本损坏 / `grep` 非 0 一律当「不存在」 | 未处置 | 格式冻结为 `A\|B <canon>`；账本必须是普通文件、每行必须合法；`grep` rc `0/1/2` 分治，`2` = 账本不可用 → **本次跳过全部自动清理**；任一行非法即整本不可用（不跳过单条继续删） | §5.6、A68 |

新增断言 6 条：**A65**（普通链接基线）、**A66**（`->` 无碰撞）、**A67**（`.evidence` 逃逸）、**A68**（账本不可用 → 跳过全部）、**A69**（真实 EXIT trap 生命周期）、**A70**（`B` 记录的阻断力）。复审建议的 A1～A64 之外的「正确 PID 伪造 → 31」**不采纳**：按本稿 P1-04 的定界，「令牌正确即放行」是设计本身，断言它返回 31 会与实现矛盾；伪造风险改为**声明**（§5.5、§11）。断言总数 64 → 70。

v2.8（2026-12-27，两轮独立自审后的修复）：**仍只改文档，未动代码**；不是新一轮外部复审，也不改变 v2.7 的任何设计决策，只修「照文档实施必然失败」或「断言按写的方式不可能成立」的地方。审计方式是逐行读 `phase2/tests`、`phase2/deploy/lib` 现网实现与本文对照，**没有执行任何用例**（代码尚不存在）。

第一轮 8 项：

| # | 缺陷（照原文实施会怎样） | 修法 | 落点 |
|---|---|---|---|
| 1 | `workroot_pending_prune` 未定义「单个候选的标记读不出」：原表只写 14，读者会把局部读失败也当整本不可用 | 局部不可判定 → **保留该行**继续处理其余行；14 只保留给整本账本的读/写/格式失败 | §5.1、§5.6 |
| 2 | §5.3.4 事件表缺「阶段二失败（`A` 写不进）且 `mark_active` 也失败」这一行，读者的状态机会漏一个永久 `[跳过]` 态 | 补为该表第 9 行，原 9/10 顺延为 10/11 | §5.3.4 |
| 3 | `[严重]` 提示让用户「用 `sed -i` 删指定行」，与本文「不做正则」自相矛盾；同时 `§6.3` 用了未定义的 `TEST_WORKSPACE_CANON`/`WORKROOT_CANON` | 改为打印**整行原文**（`A <canon>` / `B <canon>`）并说明「精确匹配、勿用正则」 | §6.3 阶段五、§7.1 20 分支、§5.6 两张撤销矩阵 |
| 4 | A53(a)/A54 的夹具「预先烘焙一个带 `CLEANUP_ALLOWED` 的目录」走不通：§5.3.1 第 7 步会判 10，`cleanup_workspace` 停在阶段一 | 改为**同一子 shell 内** `new_workspace` 现建（inproc 授权成立）；A53(b) 走 `crossrun`（不需要注册表） | A53、A54 |
| 5 | §10 降级矩阵第 ⑤ 行把 A35 的注入写成「rc=14」，而真实生命周期是 `owned_dir_register` 14 → `cleanup_workspace` 0 → 用例 0 | 按三段分别写清 | §10 |
| 6 | §6.4 第 0 步称「不写入任何东西」，该步其实要 `mkdir -p .evidence` | 改为「不写入任何**证据**」，并说明链接目标处不新建目录 | §6.4 |
| 7 | 账本半行记录（`printf >>` 中途被 `SIGKILL`）的后果没写 | 新增一段：任一行非法 ⇒ 整本不可用 ⇒ 跳过全部自动清理（fail-closed），并写明代价 | §5.6 |
| 8 | `workroot_script_exit` 绕过 `A`/`B` 授权，全文没解释为什么不是漏洞 | 新增说明：独立脚本从不为自己的临时目录给出跨轮次批准，故 `A`/`B` 协议只覆盖 `cleanup_workspace` | §5.7 |

第二轮 6 项：

| # | 缺陷 | 修法 | 落点 |
|---|---|---|---|
| 9 | A16 期望 stderr 含「清理失败」，但这句话只在 `on_exit` 的 20 分支打印，`cleanup_workspace` 只打 `[失败]` | 期望改为 `[失败]` 并交叉引用 A17；夹具明确「子 shell 内 `new_workspace`」 | A16 |
| 10 | `<legal>` 在全文从未定义（A2/A3/A7/A14/A30/A37/A42 都在用），实现者无法搭夹具 | §8 前置新增「夹具路径约定」，给出唯一取法 | §8 前置 |
| 11 | A30 的夹具自称「`mktemp -d`，`normalize_root` 合法」，而 `mktemp -d` 默认根顶层是 `tmp`，`lib.sh:243` 必拒；且「无 `rm` 调用」与 `workroot_unlock` 的 `rm -f <pid>` 冲突 | 改用 `$WORKROOT_CANON` 下的隔离子目录；断言改为「无 `[清理]`/`[告警]`、无 `rm -rf`（锁释放的 `rm -f` 不算）」 | A30 |
| 12 | A42 用 `/tmp` 临时根跑 `test-tar-safety.sh`：脚本的 `workroot_require` 先给 10，① rc=0 永远达不到 | 改用 `<legal>` 根，并补断言「继承时不释放父锁（锁目录仍在）」「② 不改写 pid」 | A42 |
| 13 | A18「每次 `rm` 只有一个参数且等于工作区」与实现冲突：`rm -f` 还用于标记临时文件与锁 pid，实现者按字面写必然 FAIL | 收窄到「每条 `rm -rf` 恰好一个目标且等于工作区」，并列出允许出现的两类 `rm -f` | A18 |
| 14 | A37 的「2 条」「失效」没有可观测口径，且用「路径已不存在 → 授权 10」无法证明注销 | 改为对 `OWNED_DIRS` 快照做整行 `grep -Fx` 断言（含同前缀 `.1`/`.10` 不连带） | A37 |

第三轮（按《审计范围》的 12 维度 + 8 组交叉关系逐条对照现网实现与全文）：18 项，全部属于「照原文实施必然失败 / 断言按写的方式不可能成立 / 前后两处说法相反」。

| # | 缺陷 | 修法 | 落点 |
|---|---|---|---|
| 15 | I15 写「两个明确时机」，实际是三处（启动清理、`on_exit`、独立脚本尾） | 改为三处并各写清授权模式 | §2 I15 |
| 16 | I16 把「凡 `rm` 过必有 `B`」写成全路径不变量，与 `crossrun` 不写 `B` 冲突 | 收窄到 `cleanup_workspace` 一条路径，并写明 `crossrun` 的唯一空洞 | §2 I16、§5.6、§9.1 |
| 17 | §5.6「为什么 `B` 在 `rm` 之前」仍是全路径口径 | 同步收窄 | §5.6 |
| 18 | §11「不在删除中途被强杀后自动续删」与 `crossrun` 按 `A` 重试矛盾 | 同步收窄并区分两条路径 | §11 |
| 19 | §5.2 默认根 `mkdir -p` 失败写「即 10」，与退出码表 11 冲突 | 改为 11 | §5.2 |
| 20 | §6.6 退出码表缺 11、12 两行，且未说明 D 阶段失败不会外泄 12 | 补两行、按升序重排、加注 | §6.6 |
| 21 | 仓库克隆在 `/home`、`/tmp` 下时默认根必被 `normalize_root` 顶层黑名单拒绝，全文没写这条运维事实 | 新增一段：所有入口（含 A1）会 10 退出，解法只有换 `PHASE2_TEST_WORKROOT` 或换仓库位置，不加特例 | §5.2、A1 |
| 22 | §5.7 骨架用未绑定的 `$workspace`/`$orig`，`set -u` 下 trap 自身报错 | 改为 `local ws="$1" orig="$2"` 并说明原因 | §5.7 |
| 23 | `cleanup_workspace` 在 `TEST_WORKSPACE_CANON` 为空时会往账本写半行 `A ` | 新增空 canonical 守卫 → 10，返回表同步 | §6.3、A12 |
| 24 | 账本写入点不校验 canon，调用方传空值即可污染整本账本 | `pending_add`/`busy_add` 先校验形状，不合格 → 10 且不写；`pending_drop` → 0 | §5.6 |
| 25 | `write_meta` 的 `label=`/`suffix=`/`utc=` 无来源 | 从 `<dst>` basename 从右往左反解，解析失败 → 30 | §6.4.1 |
| 26 | A59 静态断言写「trap 只出现 `workroot_script_exit`」，与一行式 trap 冲突 | 改为**语句**白名单（三种语句，`;` 与换行等价） | A59、§7.4 |
| 27 | A25 在同一进程里再取锁会命中继承、返回 0，测不到互斥 | 改为子 shell 内先 `unset PHASE2_TEST_LOCK_PID` | A25 |
| 28 | A32 第二次取锁时注入桩仍在，第二次仍会 32 | 第二次前**重新定义回默认实现** `workroot_lock_pid_path() { printf '%s/pid\n' "$1"; }`；**不能 `unset -f`**——`workroot.sh` 里只有这一处定义，unset 之后 `lock_pid` 变成空串，`printf > ""` 照样失败，第二次仍是 32（本地实测：`unset` 版本得 `32 32`，重定义版本得 `32 0`） | A32 |
| 29 | A44 用「预置 `CLEANUP_ALLOWED` 目录」走不通（§5.3.1 第 7 步判 10） | 改为同一进程 `workroot_require` + `workroot_lock` + `new_workspace` 现建 | A44 |
| 30 | A68 旧 (b) 依赖「`prune` 用 `grep`」这一未规定的实现细节，可能空测 | 拆四子例：(a) 非法行、(b) 账本是链接、(c) 账本是目录、(d) `*_has` 用的 `grep` 返回 2；反证 ⑱ 同步更正 | A68、§10 |
| 31 | A12 只测空 `TEST_WORKSPACE`，测不到「空 canonical 写半行」 | 扩为两子例，并断言账本零新增 | A12 |
| 32 | 多处 `-u` 隐患：`FAIL_COUNT` 未定义、A38 夹具不在工作根下、A30/A42 未显式取根、页脚口径含糊 | `on_exit` 与 §6.4 用 `${FAIL_COUNT:-0}`；A38 改用 `$WORKROOT_CANON/.wrong-name.XXXXXX`；A30/A42/A1 显式取根；页脚写「启动清理告警：<n> 项」 | §6.6、§6.4、§7.1、§8 |

第四轮（同一范围复审，重点放在「子进程/子 shell 语义」「锁与工作根变量」「断言能否真的触发目标故障」）：

| # | 缺陷（照原文实施会怎样） | 修法 | 落点 |
|---|---|---|---|
| 33 | §5.2 第 7 步没说丢弃 `normalize_root` 的 stdout，而它会打印规范化结果（`lib.sh:245`）⇒ `workroot_validate` 的「打印 canonical」变成两行，`WORKROOT_CANON` 带换行，所有入口立刻崩 | 第 7 步 `( … normalize_root "$canon" >/dev/null )`；第 8 步才用 `$( … )` 捕获比较；写明理由 | §5.2 |
| 34 | §7.2/§7.4 写 `WR="$(workroot_require)"`：赋值发生在命令替换子进程里，当前 shell 的 `WORKROOT_CANON` 仍是空，`workroot_lock` 在 `set -u` 下直接报未绑定 —— 两个独立入口根本跑不起来 | 改为 `WORKROOT_CANON="$(workroot_require)" \|\| exit $?`，再 `WR="$WORKROOT_CANON"`；§5.5 补「锁的前置条件是当前 shell 已设 `WORKROOT_CANON`」 | §7.2、§7.4、§5.5 |
| 35 | §5.3.1 第 9 步 `owned_dir_marker_tmp` 失败时「撤销本次登记 → 14」，与「14 = 已登记但无标记」及 A35/A69 的可回收承诺矛盾：该分支下目录永久不可回收 | 该分支改为**保留登记** → 14；只有「`ln` 发布冲突且内容不同」才撤销登记（→10） | §5.3.1 |
| 36 | §9.1 第 ⑤ 步写 `mark_active（crossrun）`，与 §6.3 骨架（默认 inproc）和 §5.3.4「除启动清理外只能 inproc」相反 | 改为 inproc | §9.1 |
| 37 | 追加节若在主 shell 再调 `new_workspace`，会替换 `TEST_WORKSPACE`、让开头那份工作区失去清理引用；A12(b) 在主 shell 置空 canon 更会让 `on_exit` 以 10 结束整组 | §8 前置新增「主 shell 只调一次 `new_workspace`」；A12 改为子进程 | §8、A12 |
| 38 | bash 在 `( )` 里**不执行**父 EXIT trap，而 `__EXIT_TRAP_INSTALLED` 仍为 1 ⇒ 子 shell 内 `new_workspace` 不装 trap、工作区静默泄漏；A17/A69 写「子 shell」则根本走不到真实 trap | §8 前置写明该语义；A17/A69 改为 `bash -c` 新进程 | §8、A17、A69、§6.2 |
| 39 | A67 在真实 `phase2/tests/.evidence` 上建符号链接：目录已存在则 `ln` 失败，不存在则把仓库里的证据根换成链接，中途失败留残局 | 改用 `<tests>/.tmp/t2-a67-$$/.evidence`，结束 `rm -rf`（含链接目标） | A67 |
| 40 | A19～A23/A26 真跑 `keep_evidence`，把带 deploy 副本的证据目录永久堆进真实 `.evidence`，每次运行都累积 | §8 前置：用 before/after 差集只删自己新增的目录；A21/A26 共用同一个隔离根，A26 后统一 `rm -rf` | §8、A26 |
| 41 | A68(d) 写死启动清理打印 `[跳过]`；若 `prune` 内部也用 `grep`，它会先判「账本不可用」，断言按字面会失败 | 期望改为「`[跳过]` 或 `[告警] 删除账本不可用`，两者都必须不删」；直接调 `authorized` 的 rc=10 保持确定性 | A68 |
| 42 | A25 第二次取锁在子 shell 里成功后没有释放，锁目录残留（后续断言与收尾都受影响） | 第二次改为在同一子 shell 内 `workroot_lock && workroot_unlock` | A25 |
| 43 | 账本文件不存在时 `*_has` 若直接 `grep` 会得到 2：与「不存在视为空账本」相反，`busy_has` 的 2 还会被当成「有 `B`」，且每次检查都往 stderr 打 `No such file` | `*_has`：路径不存在 → 1（不调 `grep`）；存在但不是普通文件/是链接 → 2；`add` 遇 `has`=2 → 10 | §5.6 |
| 44 | `write_keep_marker`、`sanitize_label`、`print_footer` 被引用却全文无定义，两份副本必然各写一套 | §6.1 增「内部辅助」契约（两份副本逐字节一致）；§7.1 注明 `print_footer` 是既有页脚提取 | §6.1、§7.1 |
| 45 | §8 前置称「制造失败只用三种手段、都不改文件权限」，与 A8 的 `chmod 0555` 直接冲突；手段清单也漏了 A27(b)、A52～A55、A59 | 明确 A8 是真实权限判定（root 下 SKIP）属例外；补全注入点/函数桩用例编号 | §8 |
| 46 | `workroot_script_exit` 对「工作区已不存在」走授权会得到 10，把「已删」报成失败（与 `cleanup_workspace` 的 `-e \|\| -L` 早退不一致） | 增早退：空 `ws` → 10（理论上不出现），不存在 → 0，其余才进授权 | §5.7 |
| 47 | §5.5 注释「pid 被建成目录时（A32 注入）」与真实注入（返回 `$lock/pid/x`）不符 | 注释改为「注入把 pid 路径做成目录层也能清掉」 | §5.5 |
| 48 | `cleanup_owned_dir` 骨架直接用 `$canon`，但没人规定它由谁算；若 `owned_dir_authorized` 用 `local canon`，删除路径在 `set -u` 下崩 | 明写 `cleanup_owned_dir` 自己 `cd`+`pwd -P` 算一次 canon（失败 10），不复用其它函数的变量 | §5.3.3 |
| 49 | §6.2 称「14 不是对外退出码」，但 §7.2/§7.4 登记失败时 `exit 14`，脚本最终确实以 14 退出 | 把该句限定到 `new_workspace`；§5.7 说明独立脚本的 14 是「脚本自身的原始 rc」，不是清理码 | §6.2、§5.7 |
| 50 | 两个独立脚本失败时不保留证据（与现状一致），全文没写这条边界 | §5.7 补一句：它们不写 `.evidence`，失败信息只在 stderr，TMP 无论成败都清理 | §5.7 |
| 51 | §5 自定位的 `[警告]` 未注明 `>&2`，若打到 stdout 会污染 `$(workroot_require)` 的返回值 | 注明所有诊断走 stderr，`workroot_*` 的 stdout 只允许 canonical | §5 |
| 52 | §6.6 注只写 D 阶段失败最终为 10，漏了「此时若证据保留也失败则为 30」 | 补全两种结局 | §6.6 |
| 53 | §7.5 说「文件尾追加一节」，照做会把新节放在 `finish_case` 之后 ⇒ 脚本退出码变成新节最后一条命令的状态，原有 `FAIL>0` 被掩盖成 0 | 明确插在**最后一个 `finish_case` 之前**，`finish_case` 行不动 | §7.5 |

### 0.1 v2.9：实施期本地实测修正（8 项）

以下 8 项全部由**本地实跑**发现（不是纸面复审），并已同步到代码与 §8 夹具口径；每条都注明了「不改会怎样」，便于复审判断是否接受。

| # | 现象 | 修法 | 落点 |
|---|---|---|---|
| 54 | A32 用 `unset -f workroot_lock_pid_path` 想「恢复生产实现」，但 `workroot.sh` 里只有这一处定义，unset 之后 `lock_pid` 变空串 ⇒ `printf > ""` 同样失败，实测 `32 32` | 改为**重新定义**默认实现（`printf '%s/pid'`），实测 `32 0` | §8 A32、修正 #28 |
| 55 | A21 子进程 `exit 0` 且 `FAIL_COUNT=0` ⇒ `on_exit` 的 `want=0`，`keep_evidence` 根本不执行，`cp` 桩形同虚设（实测 rc=0、工作区被删） | 夹具置 `PHASE2_TEST_KEEP=1` | §8 A21 |
| 56 | A21 工作区是空的 ⇒ 复制失败与成功的目标清单相同，`evidence_complete` 判通过 | 夹具先放一个文件再装 `cp` 桩 | §8 A21 |
| 57 | A60 把 `""` 当 `workroot_script_exit` 的第一个参数 ⇒ 命中「空 ws → clean=10」早退，(1,0)/(1,20) 两例恒得 10 | 传真实存在且不被桩删除的目录，并加一条「桩未真的删目录」断言 | §8 A60 |
| 58 | A58 的 `sha256sum` 桩对**两侧**都失败 ⇒ 两份 contents 清单都为空、相等 ⇒ 判通过 | 桩只让 `dst` 侧失败（按 `pwd -P` 判），真实 `sha256sum` 路径在装桩前取好 | §8 A58 |
| 59 | A59 静态断言把 `trap 'trap_rc=$?` 与 `…"$rc"' EXIT` 当成语句 ⇒ 必报白名单外 | 分段前剥掉 `trap ` 前缀与 `' EXIT` 闭合记号（二者都不是语句） | §8 A59 |
| 60 | A48/A49/A53(b)/A68(a) 的 `rm` 桩把 `workroot_unlock` 的 `rm -f $lock/pid` 一起挡掉 ⇒ `rmdir` 报 `Directory not empty`，`rc=0` 断言与「桩零调用」断言同时被污染 | 桩只拦工作区路径，`*.phase2-test-lock*` 用 `command rm` 放行；A52 例外（它专门验证解锁失败） | §8 前置 6 |
| 61 | **实现**：启动清理 20 分支在 `pending_drop` 失败时仍 `mark_active` ⇒ 标记回 `ACTIVE`，下一轮 `prune` 把这条 `A` 行当陈旧记录剔掉 ⇒ 与 §5.6「失败/失败 → 会重试」矛盾，`[严重] … 下次启动仍会重试删除` 变成假话（A53(b) 实测：第二轮被 `[跳过]`） | `drop` 失败时**不回退标记**，`A` 与 `CLEANUP_ALLOWED` 都留下；另把 inproc 拒绝文案改为含「未登记」（A29 契约原文） | §7.2、§9、A53(b) |
| 62 | **夹具**（Linux 首次实机暴露）：`lib/test-helpers.sh:15` 用 `$(cd "$PHASE2_DIR/../phase1" && pwd)` 在 **source 阶段**解析 phase1；目标机只有 `/data/phase2`、没有 `/data/phase1` ⇒ 命令替换失败，在带 `set -e` 的调用方里直接终止进程。表现为 A51①②③ 全部「期望 30/20/10，实际 rc=1」、`rollback-failures` 整组零输出失败 | 改为 `2>/dev/null && pwd \|\| true`，缺失时 `PHASE1_DIR` 为空串、不改进程状态；`copy_phase1_for_test` 增加显式守卫（打印「缺少 phase1 …」并 `return 1`），避免空值拼出 `/deploy` | §8 A51、lib/test-helpers.sh |
| 63 | **夹具**（Linux 首次实机暴露）：A68(b) 在前一子例已把 `.phase2-test-pending` 建成**普通文件**的情况下直接 `ln -s` ⇒ `EEXIST` ⇒ 走 `else` 分支报「当前环境不支持符号链接」。符号链接其实可用（同轮 A4/A33/A63/A65/A67 全 PASS），这条在 MSYS 与 Linux 上**都是白 SKIP** | `ln -s` 前先 `rm -f "$R/.phase2-test-pending"` | §8 A68(b) |
| 64 | **夹具**：A8 用 `id -u` 判 root，但 `$STUB` 已被 `install_exporter_stubs` 注入 `id` 桩（对 `id -u` 返回空且 rc=1）⇒ root 被误判成非 root，SKIP 原因写成「环境不强制权限位」而与 §8 A8 口径（`EUID==0` → SKIP）不一致 | 改用 Bash 内建 `$EUID`；两处 SKIP 文案分开（root / 非 root 却仍可写 0555） | §8 A8 |
| 65 | **入口**：`baseline-phase1/run-regression.sh` 在 phase1 缺失时不自查，`phase1 路径：` 打印的是含 `..` 的未解析路径，随后每个用例各自撞一次 `cd` 失败，读者看不出该补什么 | 入口先解析并 `export PHASE1_DIR`（`cd`+`pwd -P`），缺失即 `[失败] 找不到 phase1：…（phase1 需与 phase2 同级，或用 PHASE1_DIR 指定）` 并 `exit 2`；本地 4/4 用例不受影响 | §10.2、baseline-phase1/run-regression.sh |

---


## 1. 要解决的问题（证据）

| # | 问题 | 证据 |
|---|---|---|
| 1 | 测试能否运行取决于解包路径 | `lib/test-helpers.sh:25`；`phase2/deploy/lib/lib.sh:243`；`phase1/deploy/common/lib.sh:243` |
| 2 | 代码注释自认风险但无自保 | `lib/test-helpers.sh:88-89` |
| 3 | 清理无归属校验、失败即毁证据 | `lib/test-helpers.sh:96` |
| 4 | 启动即清空上一轮证据 | `run-tests.sh:11-16` |
| 5 | 清理用宽泛 glob | `run-tests.sh:12` |
| 6 | 旁路产物不在统一根内 | `test-tar-safety.sh:18`、`target-negative-selftest.sh:47` |
| 7 | symlink 拒绝用例是假阳性 | `target-negative-selftest.sh:98-107` + `lib.sh:243` 先于 `:244` 命中 |
| 8 | 两份 helper 是独立副本 | `baseline-phase1/lib/test-helpers.sh:20`、`:82-88`；与主库 `diff` 106 行 |

## 2. 不变量

| ID | 不变量 | 判定 |
|---|---|---|
| I1 | 工作根是唯一根，所有测试产物在其下 | 创建后做 canonical 包含校验 |
| I2 | 工作根合法性以 **canonical 路径** 判定，且与产品规则一致 | 复用 `lib.sh:234-246`；对 canonical 判 |
| I3 | 工作区在工作根之下且带归属标记 | `path_within` + 标记（5 行，含状态位；`mktemp` 临时文件 + `ln` 无覆盖发布） |
| I4 | 删除只发生在「已通过统一授权」的目录 | `owned_dir_authorized` 9 项检查（inproc 看注册表，crossrun 看**状态位 + 账本 `A` + 无 `B`**），两个入口共用 |
| I5 | 失败证据先复制并校验完整，再删原目录；复制失败则不删，且**跨轮次也不被自动删** | 生命周期顺序 + 复制失败短路 + `ACTIVE` 状态仅人工处理 |
| I6 | `.evidence` 不被清理，也不进语法门扫描 | 清理候选集不含它；`find -prune` 排除 |
| I7 | 默认行为不变 | 未设 `PHASE2_TEST_WORKROOT` 时仍是 `<tests>/.tmp` |
| I8 | 授权只有一个实现，调用方不得自建判断 | 只允许调用 `owned_dir_authorized` / `cleanup_owned_dir` |
| I9 | 同一工作根同时只允许一个测试入口（**协作式互斥**，不是安全边界） | **所有**会建目录的入口（`run-tests` 与两个独立脚本）取同一把锁；套件子进程按 `PHASE2_TEST_LOCK_PID` 继承，不重复取、不释放。同 UID 进程读 pid 文件后可伪造继承令牌——**声明为范围外**（§5.5），不宣称防伪造 |
| I10 | 进程内归属必须显式登记，且**登记先于标记** | 先 `owned_dir_register` 进注册表，再写标记；标记失败不致目录无法回收 |
| I11 | 清理异常不得被报成成功 | 清理返回非 0 时最终退出码必为非 0（§6.6 优先级） |
| I12 | 已创建目录的处置只有三种，且都受授权约束 | 删除（授权通过）、保留并告警（授权拒绝/删除失败）、不存在第四种「绕过授权硬删」 |
| I13 | 跨轮次自动删除只针对**明确允许清理**的目录 | 标记状态 `CLEANUP_ALLOWED` 才删；`ACTIVE`（运行中/证据失败/旧格式）一律跳过；账本里只要还有 `B` 行（删除进行中）也一律跳过 |
| I14 | 归属标记的首次发布不覆盖任何既有对象 | `mktemp` 建临时名 + `ln` 发布（目标存在即失败）；`mv` 只用于状态转换 |
| I15 | 清理只发生在三个明确时机 | ① 套件**启动**清理上轮遗留（`crossrun`）；② 单用例 `on_exit` 清理**自己的**工作区（inproc）；③ 独立脚本 EXIT 尾清理**自己的** TMP（inproc，不参与跨轮次授权，§5.7）。套件退出不再枚举清理 |
| I16 | 跨轮次删除需要**三份**凭据，且**本进程删除路径**上「删过」的目录必被阻断 | 目录标记 `state=CLEANUP_ALLOWED` **且** 账本有 `A <canon>` **且** 账本**无** `B <canon>`；**在本进程删除路径（`cleanup_workspace`）上** `B` 在删除**之前**写入（预提交），所以凡该路径调用过 `rm` 的目录账本里必有 `B`，而 `B` 只在删除成功后才撤——撤销失败只会留下 `A`+`B`，下一轮必拒（fail-closed）；`A` 而无 `B` 是「已批准、未开始删」，下一轮继续删是期望结果。**启动清理路径（`crossrun`）按设计不写 `B`**：那里 `A` 就是批准，`rm` 失败时 20 分支先撤 `A` 再回滚（下一轮跳过）；只有「`rm` 返回后、撤 `A` 前被强杀」会留下 `A`，下一轮按批准重试（现场已被 `rm` 破坏，重试不新增损失）。撤销只在工作根层发生，不依赖被删目录是否可写 |
| I17 | `set -e` 下保护逻辑必须必然执行 | 凡「失败后仍需继续」的调用一律 `if cmd; then … else rc=$?; fi`；不得用 `cmd; rc=$?` 或裸 `(( expr ))`，它们在 `-e` 下会提前退出 |
| I18 | 退出码映射只有一个实现 | 三个入口（套件与两个独立脚本）都经 `workroot_exit_code_map`；清理异常时最终码必为 10/20/30，绝不回落成 0 |
| I19 | 证据完整性范围冻结为「内容级」 | 只保证普通文件路径与内容、目录路径、链接路径与一层目标；换行路径、换行链接目标、特殊文件一律判「不可证明完整」（20） |

## 3. 审查已确认的四项决策（不变）

| 决策 | 落点 |
|---|---|
| 负向测试并入 `platform-safety`，保持 7 组 | 只改 `test-platform-safety.sh`；`run-tests.sh:48-54` 七行不动 |
| 默认工作根仍为 `<tests>/.tmp` | `workroot_resolve` 默认值 |
| 修 symlink 假阳性 | `target-negative-selftest.sh` 迁根 + 合法根对照组 |
| 失败自动保留（含 `rc≠0`）、成功默认清理、`KEEP=1` 成功也保留 | `keep_evidence` 触发条件 |

## 4. 文件清单

| # | 文件 | 性质 | 摘要 |
|---|---|---|---|
| 1 | `phase2/tests/lib/workroot.sh` | 新增 | 解析/校验/包含/**进程内注册（状态机标记 + 无覆盖发布）**/统一授权/清理/锁（含继承）/**启动清理**/**退出码映射与独立脚本文本尾部**，唯一事实源（约 170 行） |
| 2 | `phase2/tests/lib/test-helpers.sh` | 修改 | `new_workspace` 改写（建区 → 装 trap → 注册）；新增 `keep_evidence`/`write_meta`/`evidence_complete`（`list_to`/`list_same` 两个辅助）/`protect_workspace`/`on_exit`；`prepare_phase2_test_copy` 加守卫 |
| 3 | `phase2/tests/run-tests.sh` | 修改 | 取锁（31/32 退出）并导出 `PHASE2_TEST_LOCK_PID`；启动清理改用统一授权、无匹配跳过、区分 10/20 并计入启动告警；`find -prune` 排除 `.evidence`；**套件退出只解锁 + 页脚，不再二次清理** |
| 4 | `phase2/tests/test-tar-safety.sh` | 修改 | **先取锁（或继承）**；TMP 迁入工作根；先装 trap 再 `owned_dir_register`；trap 走 `cleanup_owned_dir` 并解锁 |
| 5 | `phase2/tests/baseline-phase1/lib/test-helpers.sh` | 修改 | 镜像 #2 |
| 6 | `phase2/tests/target-negative-selftest.sh` | 修改 | **先取锁（或继承）**；TMP 迁根；先装 trap 再注册；symlink 用例加对照组与失败原因断言 |
| 7 | `phase2/tests/test-platform-safety.sh` | 修改 | 追加 A1～A70，不动既有 23 条 |
| 8 | `phase2/tests/.gitignore` | 新增（2026-12-28 已创建） | 3 行忽略规则，内容设计见 §14 |

---

## 5. `lib/workroot.sh`（新增，约 170 行）

只定义函数与只读常量（自定位路径），无顶层副作用（不建目录、不取锁、不改调用方变量）。被 #2、#3、#4、#5、#6 共用。

- **自定位**：`workroot.sh` 用 `${BASH_SOURCE[0]}` 推出 `WORKROOT_LIB_DIR`（`phase2/tests/lib`），再推出 `PHASE2_DIR`（其上两级）；调用方**无需**先设 `PHASE2_DIR`（`test-tar-safety.sh` 就没有这个变量）。若调用方已设 `PHASE2_DIR` 且与推导值不同，以推导值为准并向 **stderr** 打印一行 `[警告]`（`>&2`），避免 source 到错误仓库的 `deploy/lib/lib.sh`。
- **stdout 纪律（v2.8 第四轮）**：本文件所有函数的 stdout **只允许**输出「结果值」（canonical 路径或退出码），告警/诊断一律 `>&2`。调用方普遍用 `WORKROOT_CANON="$(workroot_require)"` 接收，任何混进 stdout 的一行都会变成路径里的换行，进而让 `mktemp`、账本、标记全部失配。
- 推导路径不做 `cd` 之外的解析；`lib.sh` 只在 §5.2 第 7 步的子 shell 里 source，不污染调用方命名空间。

### 5.1 接口

| 函数 | 职责 | 返回 |
|---|---|---|
| `workroot_default` | 打印 `<tests>/.tmp`，不创建 | 0 |
| `workroot_resolve` | 打印候选（`PHASE2_TEST_WORKROOT` 或默认值） | 0 |
| `workroot_validate <dir>` | 8 步校验，成功打印 canonical | 0 / 10 |
| `workroot_require` | 校验 + （仅默认值）创建 + 复验 | 0 / 10 / 11 |
| `path_within <child> <parent>` | 严格包含判定 | 0 / 1 |
| `owned_dir_register <dir>` | 校验形状 → 读状态 → 登记注册表 → **`mktemp` 临时文件 + `ln` 无覆盖发布** 5 行标记（唯一登记入口） | 0 / 10 / 14 |
| `owned_dir_marker_tmp <dir>` | 打印临时标记路径（默认 `mktemp "$dir/.phase2-test-owned.tmp.XXXXXX"`）；**唯一标记注入点**，仅供 A35 制造写失败 | 0 / 14 |
| `owned_dir_authorized <dir> <inproc\|crossrun>` | 删除授权（唯一实现；inproc 查注册表，crossrun 要求 `state=CLEANUP_ALLOWED` + 账本 `A` 行 + 无 `B` 行） | 0 / 10 |
| `mark_cleanup_allowed <dir>` | 授权后把标记状态由 `ACTIVE` 原子改写为 `CLEANUP_ALLOWED`（`mv` 仅用于改写自己的标记）；**只接受 inproc 授权**；标记缺失（登记时写标记失败）→ 无状态可转，直接 0 | 0 / 10 / 14 |
| `mark_active <dir> [mode=inproc]` | 把标记状态原子退回 `ACTIVE`（清理失败回滚 / `protect_workspace` / 跨轮次回收）；`mode=crossrun` 走独立的回滚授权（§5.3.4） | 0 / 10 / 14 |
| `owned_dir_set_state <dir> <state> <mode>` | 两个标记写函数的唯一实现：`mktemp` + 写 5 行 + 回读 + `mv` | 0 / 10 / 14 |
| `workroot_exit_code_map <clean_rc> <orig_rc>` | 纯函数，打印最终退出码（`0→orig`、`10/14→10`、`20→20`、`30→30`） | 0 |
| `workroot_script_exit <workspace> <orig_rc>` | 两个独立脚本**唯一**的 EXIT 尾：清理 → 解锁 → 打印四行（原始/清理/最终/现场）→ `exit` | 不返回 |
| `workroot_pending_add <canon>` | 在账本 `$WORKROOT_CANON/.phase2-test-pending` 追加 `A <canon>`（「已批准删除」） | 0 / 10 |
| `workroot_pending_drop <canon>` | 从账本**一次性**撤掉该 canonical 的所有行（`A` 与 `B` 同一份文件、同一次重写，`mktemp` + 重写 + `mv`）；撤销只有这一个写入点 | 0 / 14 |
| `workroot_pending_has <canon>` | 账本中是否存在该 `A` 行（`grep -Fxq`） | 0 / 1 / 2 |
| `workroot_busy_add <canon>` | 追加 `B <canon>`（**删除前预提交**，存在即禁止跨轮次删除） | 0 / 10 |
| `workroot_busy_has <canon>` | 账本中是否存在该 `B` 行；`2` = 读错误，调用方按「存在」处理 | 0 / 1 / 2 |
| `workroot_pending_prune` | 启动清理前剔除陈旧记录：目录已消失的 `A`/`B`；标记不是 `CLEANUP_ALLOWED` 的 `A`。**目录仍存在时绝不剔 `B`** | 0 / 14 |
| `cleanup_owned_dir <dir> [mode]` | 拒绝通配符 + 授权 + 删除 + 复查 + 注销 | 0 / 10 / 20 |
| `workroot_cleanup_leftovers` | 启动清理：枚举三族候选，逐个 `cleanup_owned_dir crossrun`，区分 10/20，告警数写入 `STARTUP_CLEAN_WARN` | 0 / 31 |
| `write_meta <dst> <root> <workspace> <fail_count> <rc> <keep> <cp_rc>` | 原子写 `<dst>/meta.txt`，失败不覆盖既有证据 | 0 / 30 |
| `write_meta_tmp <dst>` | 打印 `meta.txt` 的临时路径（默认 `mktemp`）；**唯一 meta 注入点**，仅供 A27 制造写失败 | 0 / 30 |
| `workroot_lock` / `workroot_unlock` | 工作根互斥：取锁 / **继承**（`PHASE2_TEST_LOCK_PID` 命中即 0）/ 释放（只释自己取的；**只 `rm -f` pid 再 `rmdir`，非空即拒**；失败返回 1 并打印锁路径） | lock 0/31/32；unlock 0/1 |
| `workroot_lock_pid_path <lock>` | 打印 pid 文件路径；**唯一函数级注入点**，仅供 A32 制造写失败 | 0 |

### 5.2 `workroot_validate`：8 步，顺序不可交换

| 序 | 检查 | 失败信息（单行可 grep） |
|---|---|---|
| 1 | 非空 | `[失败] 工作根不可用：为空` |
| 2 | `-e` 存在 | `...：不存在：<dir>` |
| 3 | `-d` 是目录 | `...：不是目录：<dir>` |
| 4 | `! -L <dir>`（叶节点不是链接） | `...：工作根本身是符号链接：<dir>` |
| 5 | `canon="$( cd "$dir" && pwd -P )"` 成功 | `...：无法进入或规范化失败：<dir>` |
| 6 | `-w "$canon"` | `...：不可写：<canon>` |
| 7 | 子 shell `source <phase2>/deploy/lib/lib.sh` 后 `normalize_root "$canon"` 成功 | `...：不满足 normalize_root（顶层目录被禁用或含非法字符）：<canon>` |
| 8 | 对 `$canon` 再规范化，结果与 `$canon` 相同 | `...：规范化结果不稳定：<canon>` |

关键点：
- **第 4 必须早于第 5**：`cd`+`pwd -P` 会解析叶节点，之后再判 `-L` 永远为假。
- **第 7 只对 canonical 判**：`/data` 若是 `/tmp/data` 的链接，字符串合法但规范化后顶层是 `tmp`，必须拒绝——这是 I2 的核心。
- **第 7 步必须丢弃 `normalize_root` 的 stdout（v2.8 第四轮，照原文写必崩）**：`normalize_root` 成功时会把规范化结果打印到 stdout（`lib.sh:245`）。若第 7 步只写 `( source …; normalize_root "$canon" )`，那一行会混进 `workroot_validate` 的「成功打印 canonical」里，`WORKROOT_CANON="$(workroot_require)"` 得到的是**两行**，之后 `mktemp -d "$WORKROOT_CANON/…"`、账本、标记全部失配。固定写法：第 7 步 `( source …; normalize_root "$canon" >/dev/null )`；第 8 步才用 `[[ "$( ( source …; normalize_root "$canon" ) )" == "$canon" ]]` 捕获比较。
- `source` 放在 `( ... )` 子 shell：`lib.sh:12-19` 定义了同名 `skip()`（`lib/test-helpers.sh:33-35` 也有），不能污染测试进程。
- 第 2 条对 `PHASE2_TEST_WORKROOT` 不做 `mkdir -p`（不替用户建目录）；只有默认值才允许创建。顺序固定为：候选是默认值且 `! -e` → `mkdir -p "$候选"`（失败即 **11**，与校验失败的 10 区分）→ `workroot_validate "$候选"`；有环境变量时直接进 `workroot_validate`，不存在就报「不存在」。
- **仓库位于顶层黑名单目录下时默认根不可用（运维事实，v2.8 补写）**：`normalize_root` 的顶层黑名单是 `bin|sbin|etc|usr|lib|lib64|boot|dev|proc|sys|run|tmp|var|home|root`（`lib.sh:243`），而默认根取的正是「仓库所在路径 + `/phase2/tests/.tmp`」，因此**仓库克隆在 `/home/...` 或 `/tmp/...` 时，所有入口（含 A1）都会以 10 退出**。这不是缺陷，而是复用产品规则的结果；解法只有一个：把 `PHASE2_TEST_WORKROOT` 指到非黑名单前缀（本项目 Linux 验收路径为 `/data/...`，§10），或把仓库放到 `/data`、`/srv`、`/opt/apps` 这类前缀下。文档不为此加特例、不自动探测（I7 与 §11「不自动探测工作根」不变）。
- 该 canonical 同时是 `mktemp -d` 模板的父目录，**必须先存在**（§12 第 3 项实测：`mktemp -d` 不建父目录）。

### 5.3 进程内登记 `owned_dir_register`、状态位与统一删除授权

#### 5.3.1 归属标记格式与 `owned_dir_register <dir>`（v2.4：状态机 + 无覆盖发布）

标记 `.phase2-test-owned` 固定 5 行：

```
phase2-tests
<WORKROOT_CANON>
<canon>
state=ACTIVE|CLEANUP_ALLOWED
created=<UTC>
```

- 前 3 行是**归属**（谁的目录）；第 4 行是**生命周期状态**，只有 `CLEANUP_ALLOWED` 才允许跨轮次自动删除（I13）。
- **旧格式兼容**：只有 3 行、无第 4 行的历史标记，一律视为 `ACTIVE`（保守，不会被自动删）。

```
owned_dir_register <dir>:
  1) 非空、绝对路径                          失败 → 10
  2) ! -L "$dir"                              失败 → 10
  3) canon="$( cd "$dir" && pwd -P )"         失败 → 10
  4) path_within "$canon" "$WORKROOT_CANON"   失败 → 10
  5) basename 匹配 regression.* | .tar-test.* | negative-selftest.*   失败 → 10
  6) canon != WORKROOT_CANON                  失败 → 10
  7) 读正式标记（只读，不写）
       不存在                                        → 去 8)
       存在，且 canon **已在 OWNED_DIRS**，前 3 行匹配，第 4 行为合法状态（3 行旧格式按 ACTIVE 计）
                                                     → 去 8)，return 0（本进程幂等重复登记，不重写）
       其它（历史目录 / 归属不符 / 状态非法 / 行数异常 / 读不出）→ return 10（**不登记、不覆盖**）
  8) 登记：已存在则跳过，否则追加（幂等，见 §5.3.5）
  9) 仅当 7) 判定为「不存在」时发布标记：
       tmp="$(owned_dir_marker_tmp "$canon")"                     # 默认 mktemp：O_EXCL、随机、不跟随链接（P2-02）
         ├─ 失败 → **保留登记** → 14（见下，不撤销）
       printf 5 行 > "$tmp"                                        # 失败 → 清 tmp → 14
       回读校验 5 行（行数、逐行相等）                            # 失败 → 清 tmp → 14
       ln -- "$tmp" "$canon/.phase2-test-owned"                    # 目标存在即失败（P2-03）
         ├─ 成功 → rm -f -- "$tmp" → 0
         └─ 失败 → 重读正式标记：与本进程应写内容一致 → rm -f tmp → 0（并发同内容，幂等）
                                否则 → 撤销本次登记 → rm -f tmp → 10
  成功 → 0
```

- **发布是无覆盖的**：`ln` 在目标已存在时必然失败（本机实测 `ln` 三次返回 `0 / 1 / 1`，且既有内容未被改写），因此「检查—发布」之间的竞态不会覆盖他人标记；`mv -f` **不用于首次发布**，只用于 §5.3.4 的状态改写（改写自己的文件）。
- **临时名唯一**：`mktemp` 保证 O_EXCL + 随机后缀，不会因 PID 重用而撞名，也不会跟随已存在的符号链接写入。`SIGKILL` 最多留下 `*.tmp.XXXXXX`，它既不被 `crossrun` 识别，也**不阻塞**后续 `ln` 发布。
- **绝不认领他人目录**：7) 只读；内容不符即 10 且不登记、不改写；9) 竞态冲突且内容不同时**回滚登记**再返回 10。
- **不认领历史目录（P2-07 第六轮）**：只有「本进程已登记过的同一 canonical」才允许命中既有合法标记（幂等重复登记）。一个带 `CLEANUP_ALLOWED`、带他人标记、或旧 3 行格式的既有目录，**不能**通过 `owned_dir_register` 变成 inproc 可删对象——历史回收只能走 `crossrun` 双凭据（A64）。否则「先 register 后 inproc 删」就成了绕过 `crossrun` 的后门。
- **14 的唯一含义是「已登记、但标记没写成」（v2.8 第四轮修正）**：第 9 步的三条失败分支（`owned_dir_marker_tmp` 失败、`printf` 失败、回读失败）**都不撤销登记**，直接 14。回收权来自注册表（`owned_dir_authorized inproc` 第 9 项、`mark_cleanup_allowed` 对缺标记返回 0），撤销登记会让这个目录永久不可回收，与 §5.3.4 / §6.2 / A35 / A69 的承诺矛盾。只有「`ln` 发布冲突、且重读出的正式标记与本进程应写内容不一致」才撤销登记（→10）——那时目录里是**别人的**标记（§5.3.5「发布冲突回滚」）。
- 标记既供 inproc 一致性核对，也供跨轮次 `crossrun` 使用；`.phase2-test-keep`（§6.6）是另一层「禁止删除」标记，与状态位互不替代。
- 路径含空格不破坏定界的注册表匹配已在 MSYS 实测（`/a/b`、`/a/b c` 命中；`/a`、`/a/b c/d` 不命中）。
- `owned_dir_marker_tmp` 是唯一为可测性保留的标记注入点：生产路径永远走 `mktemp`，只有 A35 在子 shell 里覆盖它来制造写失败（不依赖 `chmod`/只读目录，root 下同样可复现）。

#### 5.3.2 `owned_dir_authorized <dir> <mode>`

| 序 | 检查 | 失败码 |
|---|---|---|
| 1 | 非空、绝对路径 | 10 |
| 2 | `! -L "$dir"` | 10 |
| 3 | `canon="$( cd "$dir" && pwd -P )"` 成功 | 10 |
| 4 | `path_within "$canon" "$WORKROOT_CANON"`（严格，不含自身） | 10 |
| 5 | `basename` 匹配允许族：`regression.*`、`.tar-test.*`、`negative-selftest.*` | 10 |
| 6 | `canon != WORKROOT_CANON` | 10 |
| 7 | 存在 `.phase2-test-keep` → 拒绝（受保护，见 §6.6） | 10 |
| 8 | `mode=crossrun`：正式标记前 3 行匹配 **且第 4 行 == `state=CLEANUP_ALLOWED`**，**且** `workroot_pending_has "$canon"` 为 0（有 `A` 行），**且** `workroot_busy_has "$canon"` 非 0（无 `B` 行）；`has` 返回 2（账本读错误）一律当拒绝（3 行旧格式视为 `ACTIVE` → 拒绝） | 10 |
| 9 | `mode=inproc`：`canon` 在本进程 `OWNED_DIRS` 中；**标记不存在 → 放行**；存在则前 3 行必须匹配（状态不限） | 10 |

`mode` 语义：
- `inproc`：同一进程内刚创建、可能标记还没写成或写失败（14 分支）。授权依据是 **注册表 + 路径形状**；标记只做「存在就必须归属一致」的加强校验。三个调用方（`new_workspace`、tar-safety、negative-selftest）走同一条路。
- `crossrun`：跨轮次遗留目录，**必须**同时满足「归属匹配 + `CLEANUP_ALLOWED` + 账本有记录」三条件。启动清理只允许这个模式。
- `*.tmp.XXXXXX` 临时标记在两种模式下都**不被识别**（既不当作正式标记，也不作为拒绝理由）。
- 任何调用方都不得自建判断（I8），也不得为图省事放宽 crossrun 的两个放行条件。
- **`crossrun` 八条件（v2.7 冻结，唯一契约）**：一次跨轮次删除必须**同时**满足 ① 非空且绝对路径；② 不是符号链接；③ `cd`+`pwd -P` 成功；④ 严格位于工作根之下且 basename 属三族；⑤ 标记前 3 行匹配；⑥ 第 4 行 `state=CLEANUP_ALLOWED`；⑦ 账本存在 `A <canon>`；⑧ 账本**不存在** `B <canon>`。此外第 7 项检查（`.phase2-test-keep` 存在即拒绝）对所有模式生效。**缺一即 10**；`cleanup_owned_dir` 与 `workroot_cleanup_leftovers` 都只能调用本函数，不得另写判断（A24/A48/A70）。
- 复审把①③④统称「工作区路径合法」，本设计拆成形状/规范化/包含三步，语义是同一个：**路径必须能被证明落在工作根内的三族目录上**。

#### 5.3.3 `cleanup_owned_dir <dir> [mode=inproc]`

```
参数含 * ? [ ] → 打印 [拒绝] 参数含通配符 → return 10   # P2-02：清理函数永不接收 glob
canon="$( cd -- "$dir" 2>/dev/null && pwd -P )" || { 打印 [拒绝] 无法规范化; return 10; }   # 自己算，不依赖别人的变量
authorized || { 打印 [拒绝] 原因; return 10; }
printf '[清理] 目标=%s\n' "$canon"      # 删除前记录最终目标
rm -rf -- "$canon" || { 打印 [失败]; return 20; }
[[ ! -e "$canon" && ! -L "$canon" ]] || { 打印 [失败] 删后仍存在; return 20; }
workroot_pending_drop "$canon" || 打印 '[告警] 账本记录未能撤销（目录已删，下次 prune 会剔除）'
从 OWNED_DIRS 中注销 "$canon"（删除失败或拒绝时保留登记，供重试）
return 0
```
只删单个路径，不带任何 glob；调用方负责枚举候选，并且只把**真实存在或为链接**的路径传进来。通配符拒绝与 `lib.sh:237` 的允许字符集一致——合法 canonical 里本就不会出现 `* ? [`，所以拒绝不会误伤真实路径。

- **canon 由本函数自己算（v2.8 第四轮）**：骨架里的 `$canon` 不允许依赖 `owned_dir_authorized` 泄漏出来的变量（它完全可以用 `local`）。本函数先 `cd`+`pwd -P` 得到 canon，失败即 10；`authorized` 内部再算一次只用于判定。两次计算之间的窗口与 §5.5 的 TOCTOU 同性质，最坏结果是被拒（授权要求同一路径通过形状与包含校验），不会扩大删除范围。

**删除成功才撤销账本**：`pending_drop` 一次撤掉该 canonical 的 `A` 与 `B` 两行；账本是「已批准删除 + 删除进行中」的外部凭据，必须在目录真正消失后才撤。若先撤后删，中途崩溃会留下 `CLEANUP_ALLOWED` 但无凭据的目录（保守残留）；若删除成功而撤销失败，条目指向不存在的路径，下一次 `workroot_pending_prune` 会剔除，不会误删任何存活目录。

#### 5.3.4 状态机与 `mark_cleanup_allowed <dir>`（P1-04 的修法）

**唯一顺序（v2.7 冻结，与 §5.6 / §6.3 一致）**：`ACTIVE` → `mark_cleanup_allowed`（标记转 `CLEANUP_ALLOWED`）→ 账本 `A` → 账本 `B` → 删除 → 成功后一次撤掉 `A`+`B`。

| # | 事件（按发生顺序） | 完成后的标记 | 完成后的账本 | 此刻被 `SIGKILL` → 下一轮自动删？ |
|---|---|---|---|---|
| 1 | 用例成功、无证据需求 | `ACTIVE` | 空 | 否 |
| 2 | 证据已完整保存（`keep_rc=0`），进入清理 | `ACTIVE` | 空 | 否 |
| 3 | `mark_cleanup_allowed` 成功 | `CLEANUP_ALLOWED` | 空 | 否（缺 `A`） |
| 4 | `workroot_pending_add`（`A`）成功 | `CLEANUP_ALLOWED` | `A` | **是**（已批准、尚未开始删） |
| 5 | `workroot_busy_add`（`B`）预提交成功 | `CLEANUP_ALLOWED` | `A`+`B` | **否**（`B` 未撤 ⇒ 视为删除未完成，留人工） |
| 6 | 删除成功 | 目录消失 | 撤 `A`+`B`（撤不掉也无害，`prune` 剔除） | — |
| 7 | 删除失败（10/20）且 `pending_drop` 成功 | `CLEANUP_ALLOWED` 或 `ACTIVE`（`mark_active` 尽力） | 空 | 否（缺 `A`） |
| 8 | 删除失败（10/20）且 `pending_drop` 失败 | 任意 | `A`+`B` | **否**（`B` 阻断）→ `[严重]` + 人工命令 |
| 9 | 阶段二失败（`A` 写不进）**且** `mark_active` 也失败 | `CLEANUP_ALLOWED` | 空 | 否（缺 `A`）→ **永久 `[跳过]`**，只能人工删（`§11` 已列） |
| 10 | 证据复制 / `meta` 失败（30） | `ACTIVE` | 空（**从未写账本**） | 否 |
| 11 | 3 行旧标记 / 无标记 | 视为 `ACTIVE` | 任意 | 否（`crossrun` ⑥ 不过） |

第 5 行是 v2.7 相对 v2.6 的**行为变化**：v2.6 里「删除中途被强杀」下一轮会自动续删，v2.7 改成 `[跳过]` + 人工命令。用「少一次自动续删」换「不可能 fail-open」（§5.6）。

```
mark_cleanup_allowed <dir>:
  owned_dir_authorized "$dir" inproc || return 10     # 只有本进程能改自己的标记
  读正式标记：不存在                → return 0        # P2-02：登记已成立，没有状态可转；删除权在注册表
             已是 state=CLEANUP_ALLOWED → return 0
             前 3 行不匹配        → return 10（不改写）
  tmp="$(owned_dir_marker_tmp "$dir")" || return 14
  printf 5 行（前 3 行原样，第 4 行 state=CLEANUP_ALLOWED，created 保留）> "$tmp" || { 清 tmp; return 14; }
  回读校验 5 行                                       || { 清 tmp; return 14; }
  mv -f -- "$tmp" "$dir/.phase2-test-owned"           || { 清 tmp; return 14; }   # 只改自己的标记
  return 0
```

- **标记缺失时返回 0（P2-02，v2.7 新增）**：`owned_dir_register` 可能因写标记失败返回 14，此时目录**已登记但无标记**。若这里要求「标记必须存在」，`cleanup_workspace` 就会返回 10，这个真实工作区**永远无法回收**（A35 只是直调 `cleanup_owned_dir`，掩盖了这一点）。现在的规则是：**inproc 授权已由注册表给出时，没有标记就没有状态可转，直接放行**；删除时的 `owned_dir_authorized inproc` 第 9 项本来就允许「标记不存在 → 放行」。
- **为什么这能挡住 P1-04（第四轮）**：跨轮次删除的前提从「有归属标记」变成「`CLEANUP_ALLOWED` + 账本 `A` + 无 `B`」。证据失败时目录停在 `ACTIVE`，即使 `.phase2-test-keep` 一个字都没写进去，下一轮启动清理也**不会**动它。
- **为什么这能挡住 P1-01/P1-03（第五、七轮）**：撤销发生在**工作根**的账本上，不依赖被删目录是否可写，而且**只依赖一次重写**（`A`、`B` 同文件同一次 `mv`）。删除**尝试之后**的路径上 `B` 必然已写入，所以：撤销成功 → 缺 `A`，拒绝；撤销失败 → `A`+`B` 都在、`B` 阻断，同样拒绝。「标记回滚失败」「keep 标记写失败」「账本撤不掉」没有一种组合能导致下一轮自动删除一个已经调用过 `rm` 的目录。
- **`mark_cleanup_allowed` 只改标记**：账本的写入与撤销由调用方（`cleanup_workspace` / `workroot_cleanup_leftovers`）按 §5.6 的顺序做，函数本身不碰账本，便于单独测试。
- **转换失败即按保留处理**：`mark_cleanup_allowed` 返回 14 时不得继续删除；调用方此时账本还是干净的，`on_exit` 按「拒绝清理」以 **10** 退出并保留现场（14 只是内部码，§6.6）。
- **回滚同构**：`mark_active` 与 `mark_cleanup_allowed` 是同一实现（`owned_dir_set_state <dir> <state> <mode>`，只替换第 4 行、其余 4 行原样、`mktemp` + `mv`），对外保留两个名字以表明方向；`mark_active` 只允许把 `CLEANUP_ALLOWED` 或 `ACTIVE` 写成 `ACTIVE`，永不把 `ACTIVE` 升为可删态。**标记缺失时两个方向都返回 0（no-op）**：没有状态可转，也没有对象可改（P2-02 的一致性要求；A35 断言 `mark_cleanup_allowed` rc=0）。
- **`mark_active` 的两种授权（P2-05 第六轮）**：`mode=inproc` 与 `mark_cleanup_allowed` 同规。`mode=crossrun` 专供启动清理回滚——那个进程的 `OWNED_DIRS` 里没有旧目录，若仍按 inproc 判，回滚永远失败、`[告警]` 也就永远出现。`crossrun` 的授权是独立一组：形状 ①②③④ + 标记前 3 行匹配 + **当前状态必须是 `CLEANUP_ALLOWED`**（只能把「可删」降回「不可删」，不能反向），**不要求**账本存在（撤销顺序是「先撤账本、后回滚」），**不检查** keep 标记（回滚本身无害）。除启动清理外，任何调用方只能传 `inproc`。

#### 5.3.5 注册表契约（P2-03 / P2-04，冻结）

| 场景 | 行为 |
|---|---|
| **初始化责任** | `workroot.sh` 只有函数定义与只读常量（自定位路径），**无状态型顶层赋值**；`OWNED_DIRS` 由函数内部**惰性**初始化为空，调用方不得预置、不得改成数组 |
| `set -u` 下 | 所有读取写成 `${OWNED_DIRS:-}`；空值与单个 `\n` 等价（追加时保证两侧定界） |
| 首次登记 | 追加 `$'\n'"$canon"`，并保证字符串以 `\n` 结尾 |
| 同一 canonical 重复登记 | 返回 0，**不重复追加**（幂等） |
| 删除成功 | 以整条记录为单位注销（含两侧换行定界） |
| 删除失败（20）/ 被拒（10） | **保留**登记，允许重试 |
| 发布冲突回滚 | §5.3.1 第 9 步「内容不一致」分支必须**撤销登记**后再返回 10，避免留下「已登记但标记不属于我们」的目录 |
| 注销精度 | 只删与 `canon` 完全相等的整条记录；`/a/regression.1` 的注销不得影响 `/a/regression.10` |
| 合法字符 | canonical 由 `normalize_root` 保证只含 `[A-Za-z0-9_./-]`（`lib.sh:237`），**不可能含换行** |

定界做法与实测：初值空或 `$'\n'`，追加 `"$canon"$'\n'`，判定 `case "$OWNED_DIRS" in *$'\n'"$canon"$'\n'*)`。本机实测：登记 `/a/b`、`/a/b c` 后，`/a` 与 `/a/b c/d` 均不命中。

### 5.4 `path_within` 完整定义

| 条件 | 结果 |
|---|---|
| 任一侧为空 / 非绝对路径 | 1 |
| 去掉尾部全部 `/` 后任一侧为空（原值为 `/`） | 1 |
| 两侧相等 | 1（自身不算「在其下」） |
| `child+"/"` 以 `parent+"/"` 开头 | 0 |
| 其它 | 1 |

例：`/a/b`⊂`/a` → 0；`/a/bc`⊄`/a/b` → 1；`/a/b/`⊂`/a/b` → 1；parent=`/` → 1。

### 5.5 锁：覆盖全部入口 + 子进程继承 + pid 写失败回收（P1-03 / 第四轮 P1-03 方案 A）

```
workroot_lock_pid_path() { printf '%s/pid\n' "$1"; }      # 唯一函数级注入点，仅供 A32 覆盖

workroot_lock:
  lock="$WORKROOT_CANON/.phase2-test-lock"
  lock_pid="$(workroot_lock_pid_path "$lock")"
  LOCK_HELD=0
  LOCK_INHERITED=0
  # 继承：父套件已持锁（导出其 pid），子测试只借用，不重复强锁、不释放
  if [[ -n "${PHASE2_TEST_LOCK_PID:-}" ]] \
     && [[ "${PHASE2_TEST_LOCK_PID}" == "$(cat "$lock/pid" 2>/dev/null)" ]]; then
      LOCK_INHERITED=1; LOCK_HELD=0
      return 0
  fi
  if ! mkdir "$lock" 2>/dev/null; then
      pid="$(cat "$lock/pid" 2>/dev/null || echo 未知)"
      printf '[失败] 测试套件已在运行：pid=%s（可能已退出或无权限） 锁=%s\n' "$pid" "$lock" >&2
      printf '        确认无并发进程后执行：rm -rf -- %s\n' "$lock" >&2
      return 31                       # 语义：锁被别人持有（含「继承令牌不匹配」）
  fi
  LOCK_HELD=1                         # mkdir 刚成功 ⇒ 目录由本次调用创建
  if ! printf '%s\n' "$$" > "$lock_pid" 2>/dev/null; then
      printf '[失败] 锁目录已建，但 pid 写入失败：%s\n' "$lock" >&2
      # 回收：只针对「本次刚 mkdir 出来」的目录，逐层删我们可能写坏的 pid 对象，
      # 最后 rmdir 空目录。rmdir 对非空目录必然失败 ⇒ 绝不 rm -rf 别人的内容。
      rm -f -- "$lock_pid" 2>/dev/null
      rmdir -- "$lock_pid" 2>/dev/null          # 注入把 pid 路径做成目录层时（A32）也能清；正常路径只是一次无害失败
      if rmdir -- "$lock" 2>/dev/null; then
          printf '[失败] 已回收本次创建的锁目录：%s\n' "$lock" >&2
      else
          printf '[警告] 锁目录含未知内容，未回收，请人工检查：%s\n' "$lock" >&2
      fi
      LOCK_HELD=0
      return 32                       # 语义：建锁成功但未能持锁；锁已尽量回收
  fi
  export PHASE2_TEST_LOCK_PID="$$"    # 供本套件的子进程继承（Bash 导出到子 shell/子脚本）
  return 0

workroot_unlock:
  [[ "${LOCK_HELD:-0}" == 1 ]] || return 0             # 继承者 / 从未持锁：不动作
  [[ -d "$lock" && ! -L "$lock" ]] \
      || { printf '[告警] 锁目录已异常（缺失或是链接），拒绝删除：%s\n' "$lock" >&2; return 1; }
  [[ -f "$lock/pid" && ! -L "$lock/pid" ]] \
      || { printf '[告警] 锁目录结构异常（pid 缺失或非常规文件），拒绝删除：%s\n' "$lock" >&2; return 1; }
  [[ "$(cat -- "$lock/pid" 2>/dev/null)" == "$$" ]] || return 0   # 不删他人锁
  if rm -f -- "$lock/pid"; then :; else
      printf '[告警] 锁释放失败（pid 文件删不掉）：%s\n' "$lock" >&2; return 1
  fi
  if rmdir -- "$lock"; then LOCK_HELD=0; return 0; fi
  printf '[告警] 锁目录含未知内容，拒绝递归删除：%s（人工确认后自行删除）\n' "$lock" >&2
  return 1                                             # 只用于告警，不覆盖调用方的退出码
```
- **前置条件（v2.8 第四轮）**：`workroot_lock` 第一行就读 `$WORKROOT_CANON`，因此调用方必须在**当前 shell** 把它设好：`WORKROOT_CANON="$(workroot_require)" || exit $?`。写成 `WR="$(workroot_require)"` 只把结果存进另一个变量，赋值发生在命令替换的子进程里，当前 shell 的 `WORKROOT_CANON` 仍为空 —— `set -u` 下 `workroot_lock` 直接报 `unbound variable`，两个独立入口一个都跑不起来（§7.2/§7.4 已按此改写）。
- **覆盖范围（I9 收紧）**：`run-tests.sh`、`test-tar-safety.sh`、`target-negative-selftest.sh` **三者都调 `workroot_lock`**，因此「独立脚本正在用 `.tar-test.*`」与「套件启动清理」不可能并发——后者拿不到锁就会 31 退出，不会去删前者的活动目录。
- **继承机制**：`run-tests.sh` 取锁成功后 `export PHASE2_TEST_LOCK_PID=$$`；它拉起的七组子进程读到该变量且与 `$lock/pid` 内容一致 → 直接返回 0，且 `LOCK_HELD=0`，退出时**不会**释放父锁。令牌不匹配（伪造 `PHASE2_TEST_LOCK_PID`）→ 走正常 `mkdir` 路径 → 得到 31。
- **为什么用 pid 值而不是布尔变量**：布尔变量可以被任意子进程继承，无法证明「父进程真的持锁」；pid 值与锁文件内容必须一致，才能通过。
- **锁的定位：协作式互斥，不是安全边界（P1-04 第七轮，明确声明）**：同 UID 的进程本来就能读 `$lock/pid`，因此「令牌正确即放行」可以被伪造。要挡住它需要「当前进程是否处于持锁进程的后代链中」这类证据，而可行来源（`ps`/`pstree`/`/proc`）都不在依赖白名单内，`kill -0` 又无法区分 EPERM 与「已退出」（§12 第 4 项）——**做不到的校验不如不加**。本锁的目标只有两个：防止**误启动**第二个入口、防止两个入口并发互删；同 UID 的恶意进程不在威胁模型内（它要伪造，也可以直接 `rmdir` 锁或杀掉测试进程）。A41 只断言「令牌与 pid 文件不一致 → 31 且不改写锁」，并另有断言确认锁内容未被改动；**不**声称能识别伪造。
- **令牌不匹配时的行为与 31 一致**：伪造令牌走正常 `mkdir` 路径，必然 `mkdir` 失败（锁目录已存在）→ 31，`mkdir` 失败分支只读不写，锁内容不被改动（A41 断言 sha256 前后一致）。
- 用 `mkdir` 而不是 `flock`：`mkdir` 原子且不依赖外部命令（`flock` 在测试里被桩替换过，见 `lib/test-helpers.sh:287-288`）。
- 不自动删陈旧锁（避免与真并发竞争）；只打印处理命令。
- 锁诊断**不调用 `kill -0` 判活**：跨用户 pid 返回 EPERM，与「已退出」同码，不可区分（§12 第 4 项）。只读 `pid` 文件内容，提示语统一为「pid=<n>（可能已退出或无权限）」。
- **31 与 32 的错误信息不同**：31 = 锁被他人持有（没碰过目录）；32 = 本次 `mkdir` 成功但 pid 没写成（已回收，通常提示权限/文件系统异常）。
- **为什么 32 能安全回收**：`mkdir` 成功即证明目录此前不存在，且其他进程的 `workroot_lock` 在 `mkdir` 失败时**只读不写**。因此目录内只可能有本进程刚创建的对象，`rmdir` 的「非空即失败」再加一层保险。
- **A32 与实现一致**：32 之后锁已回收，紧接着再调 `workroot_lock` 应当成功（方案 A 的验收口径）。
- **锁释放失败只告警（P2-03）**：`workroot_unlock` 返回 1 时打印锁路径与人工命令，**不覆盖套件的原 rc**——退出码只由七组决定（与启动清理告警同一规则）。风险是可感知的：下一次运行会因锁残留返回 31，并打印同一路径。
- **最小删除（P2-06 第六轮）**：释放只 `rm -f` 一个 pid 文件再 `rmdir`。`rmdir` 对非空目录必然失败，所以锁目录里任何非预期文件都**不会**被递归删掉（A61）。代价是：pid 已删而目录仍非空时，锁会变成「无 pid 的锁」，下一次取锁以 31 退出并打印路径，等人工处理——这比 `rm -rf` 误删不可知内容安全，也符合「最小删除原则」。
- **校验与删除之间有 TOCTOU 窗口**：`cat pid` 与 `rm -f pid` 之间锁目录可能被替换。窗口极短，且最坏结果是删掉一个名为 `pid` 的普通文件（`rm -f` 只删单个路径、不递归），不会扩大删除范围；这正是放弃 `rm -rf` 的收益。
- `workroot_lock_pid_path` 是唯一为可测性保留的注入点：生产路径永远返回 `$lock/pid`，只有 A32 在子 shell 里覆盖它来制造写入失败（不依赖 `chmod`/只读目录，root 下同样可复现）。

### 5.6 `pending` 账本：跨轮次删除的第二份凭据（第五轮 P1-01 / P1-03）

**问题**：标记写在被删目录里。一旦目录不可写、或被 `SIGKILL`，就无法保证「撤销可删状态」这件事能做成；而下一轮只会看标记，于是可能删掉本该保留的现场。

**解法**：把「已批准删除」与「删除进行中」两种事实都记在**工作根**的账本文件里；跨轮次要**三份凭据齐全**（标记状态 + `A` 行 + 无 `B` 行）才删；撤销只需改工作根里的文件，而且**只依赖一次原子重写**。

```
文件：$WORKROOT_CANON/.phase2-test-pending（普通文件，不得是符号链接）
格式：每行 "<kind> <canon>"，kind ∈ {A, B}
      A = 已批准删除（外部凭据）
      B = 删除进行中（删除前预提交；存在即禁止跨轮次删除）
      整本重写时 LC_ALL=C sort，重写为 mktemp + 写 + 回读 + mv
写入：add 为单次 `printf >>`（小行追加）；drop/prune 为整本重写
     并发保证来自工作根锁：套件内所有进程都持锁（自取或继承）；**直接并行运行单用例脚本属于不支持的用法**
生命周期（唯一顺序，见 §5.3.4）：
      mark CLEANUP_ALLOWED → add A → add B（预提交）→ rm
        成功：一次撤掉 A+B
        失败：一次撤掉 A+B → 尽力回 ACTIVE
```

| 函数 | 行为 | 失败 |
|---|---|---|
| `workroot_pending_add <canon>` | 已有 `A` 行则 0（幂等）；否则追加 `A <canon>`；`pending_has` 返回 2 → **10（确认不了就不写）** | 10（写不进工作根 / 账本读不出 → **不删除**） |
| `workroot_busy_add <canon>` | 已有 `B` 行则 0（幂等）；否则追加 `B <canon>`；必须在 `rm` **之前**；`busy_has` 返回 2 → **10（按「已有 `B`」保守处理，不删）** | 10（**本轮不删、也不撤 `A`**：`A` 留成「已批准、未开始删」，下次启动清理继续；§6.3 阶段三） |
| `workroot_pending_drop <canon>` | 读全量 → 去掉该 canonical 的**全部**行（`A` 与 `B`）→ `mktemp` + 写 + 回读 + `mv`；**账本不存在时直接 0，不创建空账本**（v2.8：独立脚本每次都走这条路径，不该留下空文件） | 14（撤不掉 → 见下「撤不掉怎么办」） |
| `workroot_pending_has <canon>` | 整行匹配 `A <canon>`。**账本路径不存在 → 1，不调用 `grep`**（空账本，§5.6 可用性表）；路径存在但不是普通文件/是链接 → 2 | 0 存在 / 1 不存在 / **2 = 读错误，调用方按「无凭据」拒绝** |
| `workroot_busy_has <canon>` | 整行匹配 `B <canon>`，判空与类型口径同 `pending_has` | 0 存在 / 1 不存在 / **2 = 读错误，调用方按「存在」拒绝（fail-closed）** |
| `workroot_pending_prune` | 剔掉：目录已不存在的 `A`/`B`；标记不是 `CLEANUP_ALLOWED` 的 `A`。**目录仍存在时绝不剔 `B`**。**单个候选的标记读不出/无法判定 → 保留该行**（保守），继续处理其余行 | 14（账本本身读/写/格式失败才 14；调用方随后跳过全部自动清理） |

**账本可用性（P2-06，v2.7 冻结）**：

| 条件 | 判定 |
|---|---|
| 路径是普通文件（`-f`）且不是符号链接（`! -L`） | 否则「账本不可用」 |
| 每行形如 `A` / `B` + 一个空格 + 通过形状检查的绝对 canonical（以 `/` 开头、只含 `[A-Za-z0-9_./-]`） | 任一行不合法 → **整本不可用**（不跳过单条继续删其它目录） |
| `grep` 返回 0 / 1 / 2 | 分别按「存在」「不存在」「读错误」处理；**绝不把 2 当 0 或 1** |
| 账本文件不存在 | 视为空账本（0 行），不是错误。`*_has` 必须先判存在性并直接返回 1：直接 `grep` 会得到 2（并按「读错误」处理），还会往 stderr 打 `No such file` —— 正常路径上每次成功清理都会走这条（v2.8 第四轮） |

**写入点自校验（v2.8）**：`workroot_pending_add` / `workroot_busy_add` 在动文件之前按上表第 2 行校验 canon（非空、以 `/` 开头、只含 `[A-Za-z0-9_./-]`、无换行），不合格 → **10 且不写**；`workroot_pending_drop` 遇不合格 canon → **0**（不可能存在合法匹配行，不做无意义重写）。这样即使调用方传了空值或异常值，也不会把半行写进账本——「一个坏行冻结整轮回收」只可能由磁盘/强杀造成，不可能由调用方参数造成。调用方侧还有 `cleanup_workspace` 的空 canonical 守卫（§6.3，A12）。

「账本不可用」的唯一处置：`workroot_cleanup_leftovers` 打印 `[告警] 删除账本不可用，本次跳过全部自动清理` 并直接返回（`STARTUP_CLEAN_WARN+1`），**不删除任何候选**（A68）。

**半行记录的后果（明确记录，不假装原子）**：`add` 是单次 `printf >>`，磁盘满或进程在写系统调用中途被 `SIGKILL` 时，账本里可能出现**半行**（如 `A /w/regression.12`）。这种行不满足格式 ⇒ 整本不可用 ⇒ 下一次启动清理跳过全部自动清理（fail-closed），需要人工修账本。代价是「一个坏行冻结整轮回收」，换来的性质是「绝不基于可疑凭据删目录」；出问题的那一次 `pending_add`/`busy_add` 本身返回 10，调用方照样不删。

**删除的固定顺序（唯一允许的顺序）**：

```
mark_cleanup_allowed  ||  → 10/14（账本干净，不删）
workroot_pending_add  ||  → mark_active（尽力）+ 10（账本无 A，不删）
workroot_busy_add     ||  → 10（本轮不删、不撤 A：A 留下即「已批准、未开始删」，下次启动继续）
cleanup_owned_dir     rc
  rc=0  → 目录已消失（A+B 已在 cleanup_owned_dir 内一次撤掉，撤不掉只告警，prune 收尾）
  rc≠0  → workroot_pending_drop  ← 第一动作：一次撤掉 A+B
          mark_active（尽力）
          返回 rc（10 或 20）
```

**为什么 `A` 在 `B` 之前**：`A` 而无 `B` 是**唯一的可删态**（已批准、尚未开始删），窗口只有一个 `printf >>` 宽（§5.3.4 第 4 行），而它正是 `crossrun` 存在的理由（A44）。反序（先 `B` 后 `A`）会把这一状态彻底抹掉：`A` 只在 `B` 之后才可能写入，而 `B` 只在删除成功后撤销，于是启动清理永远命中 ⑧、永远 `[跳过]`，跨轮次回收变成死代码，A44 也就断言了一个真实流程不可能产生的状态。

**为什么 `B` 在 `rm` 之前（只在进程内删除路径上）**：**本路径的不变量——凡 `cleanup_workspace` 调用过 `rm` 的目录，账本里必有 `B`；`B` 只在删除成功后才撤。** 所以「删过而没删成」的目录，无论撤销是否成功、标记回滚是否成功，下一轮都拿不到完整凭据（`crossrun` ⑧ 必拒）。P1-03 的四种组合由这一条一并关闭，且不依赖「撤销必须成功」这种做不到的保证。**启动清理路径不适用这条不变量**：那里 `B` 按定义不存在（⑧ 是授权前提），阻断力来自「20 分支先撤 `A`」；唯一的空洞是「`rm` 返回后、撤 `A` 前被强杀」→ 下一轮按 `A` 重试（§5.6 启动清理矩阵最后一行已如实写明），那时现场已被 `rm` 动过，重试不新增损失。

**「删除没开始」与「删除没删成」必须分开看**：`A` 行本身是创建者给出的删除批准，因此「有 `A`、无 `B`」时下一轮继续删是**期望结果**，不是毁现场——证据在 `A` 写入前已复制到 `.evidence`。要保留现场只能撤 `A`；`B` 只负责让「删了但没删成」不再重试。

**撤销结果矩阵（P1-03 第七轮，v2.7 冻结）**：撤销只有**一个写入点**（同一文件、同一次重写），所以 `A` 与 `B` 要么一起消失、要么一起留下。「下一轮会自动删」这一列只取决于 `rm` 是否被调用过：

| `rm` 结果 | `pending_drop` | `mark_active` | 下一轮启动会自动删吗 | 必须打印 |
|---|---|---|---|---|
| 成功 | 成功 | — | 否（目录已消失，账本空） | — |
| 成功 | 失败 | — | 否（残留行指向已消失目录，`prune` 剔除） | `[告警] 账本记录未能撤销（目录已删，下次 prune 会剔除）` |
| 失败 | 成功 | 成功 | 否（账本无 `A`，标记 `ACTIVE`） | `[告警] 删除失败，凭据已撤销并回退 ACTIVE：<dir>` |
| 失败 | 成功 | 失败 | 否（账本无 `A`） | `[告警] 状态回滚失败，但账本已撤销，跨轮次不会删：<dir>` |
| 失败 | 失败（`A`+`B` 都在） | 成功 | 否（`B` 阻断） | `[严重] 账本未能撤销，busy 记录仍在，跨轮次不会删；二选一：① 保留现场 → 删掉账本里 `A <canon>`、`B <canon>` 两整行（精确匹配，不打印正则）② 不再需要 → `rm -rf -- <dir>` |
| 失败 | 失败（`A`+`B` 都在） | 失败 | 否（`B` 阻断） | 同上（`mark_active` 也失败只影响标记可读性） |
| **未调用**（`busy_add` 失败） | 不撤，`A` 留下 | — | **会**（`A` 在、无 `B` = 已批准、未开始删） | `[拒绝] 未能写入 busy 凭据，本轮不删除；下次启动清理会继续：<dir>` |

最后一行是**唯一**「下一轮会删」的情形，它不违反 P1-03：那是「批准了但本轮没开始删」，不是「删失败了还把现场交出去」。要保留现场，撤 `A` 是唯一手段。

**启动清理（`crossrun`）的撤销矩阵**是另一条路径：那里 `B` 按定义不存在（⑧ 是授权前提），所以「撤销失败」的含义是「下次启动仍会重试删除」：

| 启动清理 `rm` | `pending_drop` | 下一轮 | 必须打印 |
|---|---|---|---|
| 失败 | 成功 | 否（账本无 `A`） | `[告警] 删除失败，凭据已撤销并回退 ACTIVE：<dir>` |
| 失败 | 失败 | **会重试** | `[严重] 账本未能撤销，下次启动仍会重试删除`；二选一：① 保留现场 → 删掉账本里 `A <canon>` 那一整行 ② 不再需要 → `rm -rf -- <dir>` |

这一行同样不是 fail-open：重试路径上 `rm` 一直失败，重试不毁任何东西；`A` 行是创建者给的删除批准，重试成功才是期望结果。

- **v2.6 的 fail-open 边界已被消除**：v2.6 矩阵最后一行「两份凭据都撤不掉 → 下一轮仍会删」在 v2.7 里对应「`A`+`B` 都留在账本上」，而那里 `crossrun` ⑧ 必拒。**没有任何组合能让下一轮自动删除一个已经调用过 `rm` 的目录**（A55/A70）。
- **代价（写在明处）**：删除进行中被 `SIGKILL` 时 `B` 会留下，下一轮变为 `[跳过]` + 人工命令，不再自动续删（§5.3.4 第 5 行）。
- **为什么 add 在 mark 之后**：转换失败（10/14）时账本干净，不需要撤销，少一次可能失败的写入（v2.6 §5.3.4 表里的反序写法已废）。
- **为什么 `B` 必须在 `rm` 之前**：若删后才写，`rm` 与写 `B` 之间被强杀就没有任何东西能证明「本次删除没走完」，那才是真正的 fail-open。预提交是这一层唯一有效的时序。
- **为什么 `busy_add` 失败不撤 `A`**：此时 `rm` 还没调用，什么都没毁；撤 `A` 反而多一次可能失败的写入（撤不掉又是「凭据残留」）。留下 `A` 让下一轮按批准继续，语义最简单，本轮 `exit 10`。
- **为什么 drop 在失败路径上是第一动作**：撤销一旦生效，无论标记停在什么状态、`mark_active` 是否成功，下一轮都缺 `A` → 必然拒绝。
- **撤不掉怎么办**（`drop` 返回 14）：多数情况是工作根已不可写——下一次启动连 `workroot_lock`（`mkdir` 在工作根内）都无法成功，会以 31 退出，根本走不到删除；若只是账本文件损坏而工作根仍可写，启动清理在可用性检查阶段就跳过全部自动清理。**并且**即便账本后来又能读，`B` 行仍在 → 拒绝。这是预提交带来的性质：撤销失败不再需要额外判断。
- **prune 为什么安全**：只在**启动清理持锁后**执行，不会撞上进行中的删除；剔除条件是「留着也没用」（目录已消失）或「标记不允许删」（本来就该拒绝）；`B` 行只在目录已消失时才剔。
- **不放在被删目录里**：那正是 P1-01 的失败来源。工作根在 `workroot_require` 阶段已验证可写，且 `mkdir` 锁能建，说明目录写入可用；这是本设计能拿到的最高可靠性层级。
- 账本文件与锁目录一样位于工作根顶层，不匹配三族候选 glob，不会被当成待清理目录。
- 账本文件不需要新增 `.gitignore` 规则：它在工作根内（默认 `/phase2/tests/.tmp/`，已被 §14 第 1 条覆盖）。

### 5.7 退出码映射与独立脚本文本尾部（P1-04 第六轮，唯一实现）

三个入口此前各写一套尾部：`run-tests.sh` 有 `on_suite_exit`，两个独立脚本的 trap 直接 `exit "$trap_rc"`——于是「测试成功 + 清理失败」会以 0 退出，违反 I11。v2.6 把映射收成两个函数，三处只允许调用它们。

```
workroot_exit_code_map <clean_rc> <orig_rc>:
  case "$1" in
      0)      printf '%s\n' "$2" ;;      # 清理成功：原 rc 原样
      10|14)  printf '10\n' ;;           # 授权/状态转换被拒：现场保留
      20)     printf '20\n' ;;           # 删除失败：现场保留
      30)     printf '30\n' ;;           # 证据保留失败
      *)      printf '20\n' ;;           # 未知清理码按删除失败处理，绝不回落 0
  esac
  return 0                               # 只打印，不返回判断值

workroot_script_exit <workspace> <orig_rc>:
  local ws="$1" orig="$2"                       # 必须显式绑定：`set -u` 下 $workspace/$orig 未定义会炸在 EXIT trap 里
  if [[ -z "$ws" ]]; then                       # 理论上不会发生：trap 只在建区成功后才安装
      clean=10
  elif [[ ! -e "$ws" && ! -L "$ws" ]]; then     # 已不存在 = 无需删除，与 cleanup_workspace 同口径
      clean=0
  elif cleanup_owned_dir "$ws" inproc; then
      clean=0
  else
      clean=$?
  fi
  if ! workroot_unlock; then printf '[告警] 锁释放失败（下次运行可能返回 31）\n' >&2; fi
  fin="$(workroot_exit_code_map "$clean" "$orig")"
  printf '[结束] 原始退出码=%s\n' "$orig" >&2
  printf '[结束] 清理退出码=%s\n' "$clean" >&2
  printf '[结束] 最终退出码=%s\n' "$fin" >&2
  if [[ -e "$ws" || -L "$ws" ]]; then
      printf '[结束] 现场=保留 %s\n' "$ws" >&2
  else
      printf '[结束] 现场=已删除\n' >&2
  fi
  exit "$fin"                            # 不返回
```

| 场景 | 最终退出码 |
|---|---|
| 测试成功、清理成功 | 0（= 原 rc） |
| 测试失败、清理成功 | 原测试 rc |
| 清理授权被拒 / 状态转换失败 | 10 |
| 清理执行失败（`rm` 失败或删后仍存在） | 20 |
| 证据保留失败（仅 `on_exit` 路径） | 30 |
| 锁冲突 / pid 写失败 | 31 / 32（在取锁阶段，早于尾部） |

- **为什么放进 `workroot.sh`**：两个独立脚本不 source `test-helpers.sh`（§7.2），尾部逻辑若各写一份必然漂移；A59/A60 还额外做**静态断言**：两个脚本的 EXIT trap 体只允许 `trap_rc=$?`、`unset -f rm rmdir 2>/dev/null`、`workroot_script_exit …` 三类行，出现清理/解锁/退出码逻辑即 FAIL（P2-03 第七轮：原表述「trap 只出现 `workroot_script_exit`」与真实写法冲突）。
- **为什么未知码归 20**：宁可把「说不清的清理失败」报成失败，也不让它悄悄回到 0（I11 的直接落地）。
- **`on_exit` 与它是同一张表的两个调用点**：`on_exit` 有更细的提示（保留证据、拒绝原因），但最终码必须来自 `workroot_exit_code_map`，不得另写 `case`。
- **位置参数必须显式绑定（v2.8）**：`workroot_script_exit` 骨架只用 `$1`/`$2` 的本地副本（`ws`/`orig`），不出现 `$workspace`/`$orig` 这类伪变量。照抄旧稿会在 `set -u` 的脚本里让 EXIT trap 自身报 `unbound variable`，最终码变成 1 并吞掉清理结果——A59/A60 会直接失败，但那已经是三个入口全坏之后。
- **「已不存在」不走授权（v2.8 第四轮）**：`cleanup_owned_dir` 对不存在的路径会在 `cd` 处得到 10，于是 `on_exit` 会把「工作区已删」报成「清理被拒」；`cleanup_workspace` 里有 `-e || -L` 早退，两个入口必须同口径。所以尾部先判空与存在性，只有真实存在（或为链接）才进授权。
- **14 的两种身份（v2.8 第四轮）**：`new_workspace` 路径上的 14 只是内部码（§6.2 继续执行用例）；两个独立脚本在「`owned_dir_register` 失败」时 `exit 14`，此时 14 是**脚本自身的原始 rc**（`workroot_exit_code_map` 的第二个参数），不是清理码。A59/A60 断言的是清理码对最终码的作用，不涉及这一条。
- **独立入口不参与跨轮次授权（v2.8 补写，原先没写清）**：`workroot_script_exit` 直接调 `cleanup_owned_dir inproc`，**不**转 `CLEANUP_ALLOWED`、**不**写账本 `A`/`B`。这是有意的：跨轮次删除的授权来自「创建者批准」，而两个独立脚本从不为自己的临时目录给出这种批准，所以它们的 `rm` 失败只会留下 `ACTIVE` 目录或无标记目录，`crossrun` 必然 `[跳过]`，只能人工处理（`§11` 已列）。因此 `§5.6` 的 `A`/`B` 协议只覆盖 `cleanup_workspace`（套件单用例）这一条删除路径，不是「所有删除都必须带凭据」。
- **独立入口不保留证据（现状，明确写出）**：两个脚本不 source `test-helpers.sh`，也就没有 `keep_evidence`；它们的 TMP 无论成败都由尾部清理，失败信息只在 stderr 的 `[FAIL]` 行里。这是与现状一致的边界：需要现场时用套件（`on_exit` + `.evidence`）或 `PHASE2_TEST_KEEP`，不在这两个入口承诺。

---

## 6. `lib/test-helpers.sh`

### 6.1 变量

| 变量 | 说明 |
|---|---|
| `WORKROOT_CANON` | `workroot_require` 的 canonical 结果 |
| `TEST_WORKSPACE` | 本轮工作区（`mktemp -d` 产生） |
| `TEST_WORKSPACE_CANON` | 工作区的 canonical 路径 |
| `TEST_WORKSPACE_OWNED` | 1 表示本进程创建（**仅用于触发判定与日志**；授权一律看 `OWNED_DIRS`，见 §5.3） |
| `OWNED_DIRS` | 进程内注册表（换行定界），`owned_dir_register` 唯一写入方 |
| `LOCK_HELD` | 1 表示本进程**自己建**了工作根锁，`workroot_unlock` 的唯一前置条件 |
| `LOCK_INHERITED` | 1 表示锁由父套件持有、本进程只是借用（`PHASE2_TEST_LOCK_PID` 命中）；不允许释放 |
| `STARTUP_CLEAN_WARN` | 启动清理中「删除失败」计数，由 `workroot_cleanup_leftovers` 写入，页脚读取 |
| `EVIDENCE_ROOT` | `<tests>/.evidence`，只 `mkdir -p`，永不删 |
| `TESTS_CANON` | `phase2/tests` 的 canonical 路径，`<tests>/lib/test-helpers.sh` 自定位得到；用于证明 `EVIDENCE_ROOT` 没有逃出测试目录 |

本节新增的内部辅助（#2 与 #5 两份副本必须逐字节一致；它们依赖 `TEST_WORKSPACE`，所以放在 `test-helpers.sh` 而不是 `workroot.sh`）：

| 辅助 | 契约 |
|---|---|
| `sanitize_label <s>` | 把 `[A-Za-z0-9._-]` 之外的每个字符替换为 `-` 后打印；空输入打印空串，回退值（`test` / `evidence`）由调用方决定。§6.4 的命名与 §6.4.1 的反解共用这套字符集 |
| `write_keep_marker` | 在 `$TEST_WORKSPACE/.phase2-test-keep` 写一行说明文本（`printf … >` 足够，内容只供人读）；`TEST_WORKSPACE` 为空 → 返回 1 且**不拼路径**（否则会写到 `/.phase2-test-keep`）；其它失败返回非 0，**不删除任何东西**。`owned_dir_authorized` 第 7 项只看它是否存在 |

### 6.2 `new_workspace`（改写 `lib/test-helpers.sh:90-98`）

| 阶段 | 动作 | 失败 |
|---|---|---|
| A 预检 | `WORKROOT_CANON="$(workroot_require)" \|\| exit $?` | 10/11 → 打印原因，`exit` 非 0（**不换位置**） |
| B 建区 | `TEST_WORKSPACE="$(mktemp -d "$WORKROOT_CANON/regression.XXXXXX")"`（父目录已由 A 的 `workroot_require` 建好，`mktemp` 不会建父目录）；立即 `TEST_WORKSPACE_OWNED=1` | 12 |
| C 注册 | `trap on_exit EXIT`（仅当 `__EXIT_TRAP_INSTALLED` 非 1，置 1）；`__EXIT_RUNNING` 是 `on_exit` 内部防重入标志，两者不同 | — |
| D 规范化 | `TEST_WORKSPACE_CANON="$( cd "$TEST_WORKSPACE" && pwd -P )"` | 退出 12（**内部码**：trap 已装，最终码由 §6.6 决定——空 canonical 守卫给 10，证据也失败时 30） |
| E 登记 | `owned_dir_register "$TEST_WORKSPACE"`：形状/包含/basename → 进 `OWNED_DIRS` → **`mktemp` 临时文件 + 回读 + `ln` 无覆盖发布** 5 行标记（§5.3.1） | 10 → 打印原因 + `exit 10`（未登记，清理必拒）；**14 → 打印 `[警告] 归属标记写入失败（rc=14），仍按注册表授权清理` 后继续执行用例**（P2-02） |

顺序理由：trap 在 C 就注册，A 之后的任何失败都能被统一处理；A 阶段失败时还没有工作区，无残留。E 把「包含校验」与「写标记」合成一步，避免「校验通过但未登记」的半成品无法被丢弃。

**`__EXIT_TRAP_INSTALLED` 会被子 shell 继承（v2.8 第四轮）**：bash 在 `( … )` 里保留 trap 定义但**不执行**它（`trap -p EXIT` 仍看得见，子 shell 退出时不触发），而该标志仍是 1 ⇒ 子 shell 里的 `new_workspace` 会跳过 `trap on_exit EXIT`，那份工作区不会被任何人清理。因此：夹具在 `( … )` 内调用 `new_workspace` 前必须 `unset __EXIT_TRAP_INSTALLED` 并自行收尾；要验证真实 EXIT trap 的用例必须用 `bash -c` 起新进程（§8 前置）。

**14 为什么不终止用例（P2-02，v2.7 修法）**：14 表示「已登记但标记没写进去」，目录的回收权**已经**由注册表给出（`owned_dir_authorized inproc` 第 9 项：标记不存在 → 放行；`mark_cleanup_allowed` 对缺失标记直接 0）。若在这里 `exit 14`，一是会让「测试本身通过」被报成失败，二来 14 并不是 `new_workspace` 的对外退出码（§6.6 表里只有 10/20/30/31/32；两个独立脚本在「登记失败」时确实会以 14 退出，但那是**脚本自身的原始 rc**，不是清理码，见 §5.7）。因此只告警、继续跑；真出现回收问题时 A69 会用它自己的 true-path 断言暴露。代价：这个目录**没有**跨轮次保护标记，`SIGKILL` 后与 B→C 窗口同性质（人工删）。

**已知残留窗口（明确记录，不假装能自动回收）**：B 与 C 之间若进程被 `SIGKILL`（或 shell 直接崩溃），会留下一个**空目录且无标记**，`crossrun` 因缺标记拒绝回收，只能人工删。该窗口只有一个 `mktemp -d` 与一行 `trap`，且不含任何证据；接受此风险，并在 `new_workspace` 注释中标明「此处强杀会留下需人工清理的空目录」。同理，`owned_dir_register` 的 10 分支（形状不合法）也不可能被自动回收——那时清理会拒绝并打印人工命令（§7.2）。

**调用约定（不得改坏）**：现有 10 处调用均为 `new_workspace >/dev/null` 后接 `WORK="$TEST_WORKSPACE"`（6 个主测试 + 4 个 baseline 用例；`grep -rn new_workspace` 可见）。这是当前 shell 内调用，所以内部 `exit` 能真正终止用例。**不得改为 `WORK="$(new_workspace)"`**——那样 `exit` 只退出命令替换的子 shell，预检失败会被静默吞掉（`lib/test-helpers.sh:93-95` 现有写法在捕获式调用下同样无效）。

### 6.3 `cleanup_workspace`

```
cleanup_workspace:
  if [[ -z "${TEST_WORKSPACE:-}" ]]; then
      打印 '[拒绝] 工作区变量为空'; return 10
  fi
  if [[ -z "${TEST_WORKSPACE_CANON:-}" ]]; then
      打印 '[拒绝] 工作区 canonical 为空（登记或规范化未完成）'; return 10   # v2.8：否则会往账本写半行 "A "
  fi
  if [[ ! -e "$TEST_WORKSPACE" && ! -L "$TEST_WORKSPACE" ]]; then return 0; fi   # 已删；悬空链接不算「已删」

  # 阶段一：转换可删状态（失败则什么都没变）
  if mark_cleanup_allowed "$TEST_WORKSPACE"; then
      :
  else
      return $?                                   # 10 / 14
  fi

  # 阶段二：记外部凭据 A（失败则退回不可删，绝不进入删除）
  if workroot_pending_add "$TEST_WORKSPACE_CANON"; then
      :
  else
      mark_active "$TEST_WORKSPACE" || printf '[告警] 状态回滚失败：%s\n' "$TEST_WORKSPACE" >&2
      printf '[拒绝] 未能写入删除凭据 A，工作区保留（账本无 A，跨轮次不会删）：%s\n' "$TEST_WORKSPACE" >&2
      return 10
  fi

  # 阶段三：预提交 busy（删除前的最后一道闸；失败则本轮不删，A 留给下次启动）
  if workroot_busy_add "$TEST_WORKSPACE_CANON"; then
      :
  else
      printf '[拒绝] 未能写入 busy 凭据，本轮不删除；下次启动清理会继续：%s\n' "$TEST_WORKSPACE" >&2
      return 10
  fi

  # 阶段四：删除
  if cleanup_owned_dir "$TEST_WORKSPACE" inproc; then
      return 0
  else
      rc=$?                                       # 10 或 20
  fi

  # 阶段五：任何非 0 都必须先一次撤掉 A+B，再回滚标记
  if workroot_pending_drop "$TEST_WORKSPACE_CANON"; then
      mark_active "$TEST_WORKSPACE" \
          || printf '[告警] 状态回滚失败，但账本已撤销，跨轮次仍会拒绝：%s\n' "$TEST_WORKSPACE" >&2
  else
      printf '[严重] 账本未能撤销，busy 记录仍在，跨轮次不会删：%s\n' "$TEST_WORKSPACE" >&2
      printf '[严重] 二选一：\n' >&2
      printf '       ① 保留现场：从 %s/.phase2-test-pending 删掉下面两整行（精确匹配，勿用正则）\n' "$WORKROOT_CANON" >&2
      printf '          A %s\n' "$TEST_WORKSPACE_CANON" >&2
      printf '          B %s\n' "$TEST_WORKSPACE_CANON" >&2
      printf '       ② 不再需要现场：rm -rf -- %s（下一轮 prune 会自动剔除这两行）\n' "$TEST_WORKSPACE" >&2
      mark_active "$TEST_WORKSPACE" \
          || printf '[告警] 状态回滚失败：%s\n' "$TEST_WORKSPACE" >&2
  fi
  return "$rc"
```

| 返回 | 含义 | 目录 | 凭据 |
|---|---|---|---|
| 0 | 已删除 | 消失 | `A`+`B` 已撤（撤不掉由 `prune` 收尾） |
| 10 | 授权拒绝（含 `TEST_WORKSPACE` 或 `TEST_WORKSPACE_CANON` 为空、`/`、非本进程登记、`cd` 失败）或**写不进 `A`** | 保留 | 未写或已撤，**缺 `A` 即拒绝** |
| 10 | **写不进 `B`**（阶段三） | 保留 | 只有 `A`（= 已批准、未开始删；下次启动清理继续） |
| 14 | 删除前状态转换失败（`mark_cleanup_allowed` 失败） | 保留，仍为 `ACTIVE` | 未写 |
| 20 | `rm` 失败或删后仍存在 | 保留 | 已撤；撤不掉则 `A`+`B` 都存留（`B` 阻断，同样拒绝） |

- **`-e || -L` 双判（P2-01 第四轮）**：悬空符号链接 `-e` 为假，只判 `-e` 会把「链接还在」当成「已删」直接返回 0。双判后一律进授权，授权第 2 项（`! -L`）或第 3 项（`cd` 失败）必然返回 10，**不可能**出现「没删却报成功」。
- **授权只有 `owned_dir_authorized` 一份**（I8），本节不再自己写守卫。
- **五阶段不可换序**：转态 → `A` → `B` → 删除 → 失败即「先撤 `A`+`B`、后回滚」。**`A` 必须在 `B` 前**（`A` 无 `B` 是唯一的可删态，也是 A44 的状态来源）；**`B` 必须在删除之前**（凡调用过 `rm` 的目录账本里必有 `B`，这是 P1-03 的结构性保证，§5.6）。
- **为什么先转态再记账本**：转换失败（10/14）时账本还是干净的，不需要撤销；若反序，转换失败就得再撤一次，多一个可能失败的步骤。
- **为什么删除失败先撤账本**：撤账本不依赖被删目录可写；`mark_active` 可能因为目录权限、甚至目录已被并发的 `rm` 部分破坏而失败。先撤账本（一次撤掉 `A`+`B`），即使回滚失败，下一轮也必然拒绝。
- **`set -e` 兼容（P1-02）**：所有调用点都用 `if cmd; then … else rc=$?; fi` 接收失败码，不用 `cmd; rc=$?`，也不用裸 `(( expr ))`（它们在 `-e` 下会提前退出，导致保护逻辑根本不执行）。
- 不 `rmdir` 工作根（工作根归用户，可能还有别的用途）。


### 6.4 `keep_evidence <rc>`

触发：`FAIL_COUNT>0` **或** `<rc>≠0`（测试脚本中途出错、`set -o pipefail` 触发等）**或** `PHASE2_TEST_KEEP=1`。`<rc>` 由 `on_exit` 在 trap 首行保存后**显式传入**（不依赖 bash 动态作用域去读调用方的 `local`，也不在函数内重新读 `$?`）。

| 序 | 动作 | 失败 |
|---|---|---|
| 0 | 工作区非空 + 在工作根内守卫（本地实测补入）：`[[ -n "$TEST_WORKSPACE" ]]` 且 `TEST_WORKSPACE_CANON` 非空、`path_within "$TEST_WORKSPACE_CANON" "$WORKROOT_CANON"`。为空时第 3 步会退化成 `cp -a "/."`（整盘复制）；`TEST_WORKSPACE=/` 的夹具同理 | 30（`reason=workspace-empty` / `reason=workspace-outside`，**不 mkdir、不写任何证据**） |
| 0a | 证据根边界（P2-05，v2.7 新增）：`[[ ! -L "$EVIDENCE_ROOT" ]]` 且 `mkdir -p` 后 `ev="$( cd "$EVIDENCE_ROOT" && pwd -P )"` 成功，且 `path_within "$ev" "$TESTS_CANON"` 为 0，且 `basename "$ev" == .evidence` | 30（`reason=evidence-escape`，**不跟随链接写入**） |
| 1 | `mkdir -p "$EVIDENCE_ROOT"` | 30 |
| 2 | `dst="$(mktemp -d "$EVIDENCE_ROOT/<label>-<suffix>-<UTC>-XXXXXX")"`（原子、唯一、禁止覆盖既有证据）；**成功后立即 `KEEP_EVIDENCE_DST="$dst"`** | 30 |
| 3 | `if cp -a "$TEST_WORKSPACE/." "$dst/workspace/"; then cp_rc=0; else cp_rc=$?; fi` | 不短路，先记 `cp_rc` |
| 4 | `evidence_complete "$TEST_WORKSPACE" "$dst/workspace"`（§6.5） | 30 |
| 5 | `write_meta "$dst" "$WORKROOT_CANON" "$TEST_WORKSPACE_CANON" "${FAIL_COUNT:-0}" "$1" "${PHASE2_TEST_KEEP:-0}" "$cp_rc"` | 30 |
| 6 | 打印 `[保留] <dst>`（同时写 stderr，保证重定向与否都能看到） | — |

- **第 0 步为什么必须在最前（P2-05）**：`EVIDENCE_ROOT` 若被替换成符号链接（`phase2/tests/.evidence -> /other/path`），后面所有 `mktemp -d` 都会把证据写到预期目录之外，而 `write_meta` 的 `<dst>` 仍然「存在、可写」，检查全部通过。因此先证明「不是链接」「canonical 仍在 `phase2/tests` 之下」「叶名为 `.evidence`」，任一不成立就 30 且**不写入任何证据**（A67）。措辞注意：第 0 步允许的唯一写入是 `mkdir -p` 创建 `.evidence` **本身**；`! -L` 排在它之前，所以「链接目标下没有任何新建目录」这个断言成立，但「什么都没写」并不成立——`§10` 与 A67 都按前者表述。`path_within` 是严格包含，`.evidence` 直接位于 `<tests>` 下正好满足。

**命名规则（冻结，P2-05）**：`<label>-<suffix>-<UTC>-XXXXXX`。

| 字段 | 取值 | 说明 |
|---|---|---|
| `label` | `PHASE2_TEST_LABEL`，否则组名 | 只保留 `[A-Za-z0-9._-]`，其它字符替换为 `-`；为空时用 `case` |
| `suffix` | `fail` / `error` / `keep` | `FAIL_COUNT>0` → `fail`；否则 `<rc>≠0` → `error`；否则（`KEEP=1`）→ `keep`。三者互斥，优先级同上 |
| `UTC` | `date -u +%Y%m%dT%H%M%SZ`（既有用法） | 仅用于人眼排序，不参与判定 |

- `suffix` 由**触发原因**唯一决定，不靠调用方传字符串，A19/A20 因此可以断言 `-fail-` / `-error-`。
- `label`、`suffix` 都过同一套清洗函数 `sanitize_label`；清洗后为空则回退 `test` / `evidence`。


- **`cp_rc` 为什么单独记**：`cp -a` 可能部分失败（个别文件不可读/权限不足），但第 1 张（路径）与第 4 张（**全量内容哈希**）清单会因缺失或内容不符判 30；`cp_rc` 是**原始原因**，写进 `meta.txt` 才能定位是哪一步坏掉。若 `cp_rc≠0` 而全部清单仍一致（例如仅时间戳/所有权属性没保住，内容都完整），以清单为准放行，`meta.txt` 里保留非 0 值供追查——**这个放行之所以成立，依赖第 4 张清单覆盖所有普通文件**（P1-04）。
- **`cp_rc` 必须单独记**：写成 `cp …; cp_rc=$?` 在 `set -e` 下会直接退出，`cp_rc` 拿不到，`protect_workspace` 与 30 都不会发生；所以第 3 步用 `if cp …; then cp_rc=0; else cp_rc=$?; fi`。`keep_evidence`、`cleanup_workspace`、`cleanup_owned_dir` 的每个调用点同此写法。
- **失败也要给出 `dst`（P2-03 第六轮）**：`mktemp` 成功后立刻把路径记进 `KEEP_EVIDENCE_DST`（进程内变量，供 `on_exit` 读取）。第 3～5 步任一失败返回 30 时，先打印 `[证据失败] 证据目录=<dst>`，再打印原现场路径——否则半成品证据既没有 `meta.txt` 也没有路径，人工根本找不到。第 1/2 步就失败（连目录都没建）时打印 `[证据失败] 未能创建证据目录（EVIDENCE_ROOT=<dir>）`。
- **`set -e` 兼容（P1-02）**：`mkdir -p`、`mktemp -d`、`cp -a`、`evidence_complete`、`write_meta` 五步全部 `if … then … else … fi` 接收，不用 `cmd; rc=$?`。第 1～2 步、第 4～5 步失败一律返回 30；第 3 步只记 `cp_rc`，由清单判定。
- **不完整证据的处置**：第 4/5 步失败时返回 30，`dst`（可能只有半份 `workspace/`、没有 `meta.txt`）**留在 `.evidence` 不动**——I6 规定 `.evidence` 永不自动删。识别口径：有 `meta.txt` 才是完整证据；没有的按半成品人工清理，路径已由 30 分支打印。

#### 6.4.1 `write_meta`（P2-01，正式接口）

```
write_meta <dst> <root> <workspace> <fail_count> <rc> <keep> <cp_rc>
  前置：<dst> 已存在、在当前 EVIDENCE_ROOT 之下、且 <dst>/meta.txt 不存在
        （目标已存在 → 30，不覆盖）
  写入：if tmp="$(write_meta_tmp "$dst")"; then :; else return 30; fi   # 默认 mktemp，O_EXCL、随机
        逐行 printf > "$tmp"；失败 → 清 tmp → 30
        回读非空校验；失败 → 清 tmp → 30
        if ln -- "$tmp" "$dst/meta.txt"; then rm -f -- "$tmp"; return 0
        else rm -f -- "$tmp"; return 30                                  # 已有他人写入，宁可失败
        fi
  内容：固定键值行（key=value，一行一条，便于 grep）
        root= / workspace= / fail_count= / rc= / keep= / cp_rc= / label= / suffix= / utc=
  成功：0
  失败：30（归入证据保留失败，调用方保持原工作区）
```

- **为什么必须原子**：半截 `meta.txt` 会让「这份证据原始退出码是多少」无法判断；`ln` 发布在同一目录内是原子的，读者要么看不到文件，要么看到完整文件。
- **为什么临时名也要 `mktemp`**：固定 `meta.txt.tmp.$$` 会被预置同名目录/链接卡死（与 P2-02 同理）。`mktemp` 失败（`dst` 不可写等）直接 30，不清任何非自己创建的对象。
- **为什么不覆盖**：`dst` 由 `mktemp -d` 唯一生成，正常不会撞名；用 `ln` 而不是 `mv -f`，一旦撞名（并发或人为篡改）宁可失败也不改写既有证据。`mv` 只用于 §5.3.4 改写自己的状态标记。
- **与 30 的衔接**：`write_meta` 的 30 是「证据不完整」的同义词，`on_exit` 收到 30 后必须 `protect_workspace` 且**不删**原工作区（§6.6），不能因为「工作区本身没坏」就去删。
- **`label=` / `suffix=` / `utc=` 的来源（v2.8 补写）**：`write_meta` 只有 7 个参数，不接收这三个值；它们从 `<dst>` 的 basename 按 §6.4 的命名规则**从右往左**反解——先去掉 `-XXXXXX`（6 位随机后缀），最后一段是 `utc`，倒数第二段是 `suffix`（必为 `fail`/`error`/`keep`），其余整段是 `label`（label 内允许 `-`，所以不能从左切）。反解失败（段数不足、`suffix` 不在枚举内、`utc` 不是 `YYYYMMDDTHHMMSSZ` 形状）→ 30，且不写半份 `meta.txt`。这样签名保持 7 参数、不新增全局变量，A20 的 `suffix=` 断言也因此可判。
- **A27 的三个子例（P2-04）**：
  - (a) `<dst>` 指向不存在的目录 → 真实路径必败 → 30；
  - (b) 覆盖 `write_meta_tmp` 返回 `<dst>/no-such-dir/.meta.txt.tmp`（父不存在）→ 30；**这是唯一的注入点，不依赖 `chmod`、root 下同样可复现**；
  - (c) `<dst>/meta.txt` 已存在 → 30，且该文件 sha256 前后一致（验证不覆盖）。


### 6.5 `evidence_complete`

四张清单 + 逐链接字节比对，全部一致才通过；**任何一张不一致或任一子命令失败都返回 20**（「没能证明完整」不等于「完整」）。v2.7 去掉了两张「拼接出来的清单」：链接目标不再写进清单文件，而是**逐条比较两个 `readlink` 的原始输出文件**。

**完整性范围（P2-02 第六轮，冻结）**：本函数只证明「**内容级完整性**」，即下列四项一致：

1. 普通文件的相对路径集合，以及每个普通文件的 SHA-256；
2. 目录的相对路径集合；
3. 符号链接的相对路径集合；
4. 每个符号链接的一层目标字符串（逐条字节比对）。

**不**保证：权限位、属主/属组、时间戳、硬链接关系、扩展属性。工作区里若出现普通文件/目录/链接之外的类型（FIFO、socket、设备文件），直接判「不可证明完整」。因此「清单全等 + 链接目标全等」只能表述为「内容一致」，不得用来宣称「整个工作区被完整保留」；§10 的验收口径按此收窄。

**换行策略（P2-01 第六轮：决策 B「检测即拒绝」）**：清单按行存放，路径含换行会产生歧义；链接目标若含换行，`$( )` 会吞掉尾部换行从而误判相等。所以**在临时目录建好之后、生成任何清单之前**立即检测并拒绝（返回 20，打印 `reason=`），而不是假定不会出现：

（下列 0a/0b 是函数体首步，使用后面 `$o` 变量，因此必须排在 `mktemp -d` 之后。）

```
0a) if ( cd "$src" && find . -name $'*\n*' -print -quit ) > "$o/nl"; then :; else return 20; fi
    if [[ -s "$o/nl" ]]; then
        printf '[证据校验失败] reason=newline-in-path path=%s\n' "$(cat -- "$o/nl")" >&2; return 20
    fi
0b) if ( cd "$src" && find . ! -type f ! -type d ! -type l -print -quit ) > "$o/sf"; then :; else return 20; fi
    if [[ -s "$o/sf" ]]; then
        printf '[证据校验失败] reason=special-file path=%s\n' "$(cat -- "$o/sf")" >&2; return 20
    fi
```

不做 `-print0`/`sort -z` 的理由：`sha256sum` 与 `cp -a` 两端仍会引入同类歧义，`sort -z` 又是 GNU 扩展；「检测即拒绝」只要两条 `find`，且**不可能**产出「完整」的假阳结论（A62/A63）。

函数体整体放在子 shell 里跑（`evidence_complete() ( … )`），临时目录定义如下（P2-02）：

```
o=""                                                   # 先置空，保证 trap 安全
if o="$(mktemp -d "${TMPDIR:-/tmp}/t2-evidence.XXXXXX")"; then
    trap 'rm -rf -- "${o:-}" || printf "[告警] evidence_complete 临时目录未清理：%s\n" "$o" >&2' EXIT
else
    return 20                                          # 建不了临时目录 = 无法证明完整
fi
```

**trap 只在创建成功后安装**；`o` 预置空串，即使 trap 被异常提前触发也不会执行 `rm -rf ""`。

```
manifest_wc <file>:                                  # 打印该文件的行数；失败 → 20
  if n="$(wc -l < "$1")"; then printf '%s\n' "$n"; else
      printf '[证据校验失败] reason=manifest-wc\n' >&2; return 20
  fi

list_to <dir> <out> <find 表达式…>:
  if ( cd "$dir" && find . "$@" -print ) > "$out"; then :; else return 20; fi
  if LC_ALL=C sort -o "$out" "$out"; then :; else
      printf '[证据校验失败] reason=manifest-sort\n' >&2; return 20     # 排不动时两侧可能碰巧同序
  fi

list_same <a> <b> <name>:
  if cmp -s -- "$a" "$b"; then return 0; fi
  printf '[证据校验失败] manifest=%s\n' "$3" >&2     # P2-09：失败必须能归因到具体清单
  return 20
```

| # | 名称（`manifest=`） | 比对 | 调用 |
|---|---|---|---|
| 1 | `files` | 相对文件路径集合 | `list_to "$src" "$o/1a" -type f` 与 `list_to "$dst" "$o/1b" -type f` → `list_same "$o/1a" "$o/1b" files` |
| 2 | `dirs` | 相对目录路径集合（`state/`、`etc/`、`systemd-anchor/`） | 同 1，`-type d` |
| 3 | `symlinks` | 链接**路径**集合 | `list_to … -type l`（**只按 `-type l`**，不许掺 `-type f`） |
| 4 | `contents` | **全部普通文件的内容**（相对路径 + SHA-256） | 见下 |
| — | `symlink-targets` | 每个链接的**一层目标字节**（不生成清单文件，逐条比对） | 见下 |

每处 `list_to` / `list_same` / `manifest_wc` 调用都必须 `|| return 20`；四张清单先后无关，但**任何一张失败即整体 20**，不继续后续清单。

链接目标（不拼字符串、不生成清单，直接比字节）：

```
# 用第 3 张清单（链接路径）作驱动；目标「源 == 副本」必须逐字节相等
while IFS= read -r p; do
    if readlink -- "$src/$p" > "$o/t1.raw"; then :; else          # 不带 -f：只读一层，不解析绝对目标
        printf '[证据校验失败] reason=readlink path=%s\n' "$p" >&2; return 20
    fi
    if readlink -- "$dst/$p" > "$o/t2.raw"; then :; else
        printf '[证据校验失败] reason=readlink path=%s\n' "$p" >&2; return 20
    fi
    n1="$(manifest_wc "$o/t1.raw")" || return 20
    n2="$(manifest_wc "$o/t2.raw")" || return 20
    # readlink 自己会补一个行结束符 ⇒ 正常目标恰好 1 行；≥2 行说明目标本身含换行
    if (( n1 >= 2 || n2 >= 2 )); then
        printf '[证据校验失败] reason=newline-in-symlink-target path=%s\n' "$p" >&2; return 20
    fi
    if cmp -s -- "$o/t1.raw" "$o/t2.raw"; then :; else
        printf '[证据校验失败] manifest=symlink-targets path=%s\n' "$p" >&2; return 20
    fi
done < "$o/3a"                                      # 输入重定向，不用管道（循环不进子 shell）
```

- **为什么是「换行数 ≥2」而不是「≥1」（P1-01 第七轮，v2.6 的错）**：`readlink` 输出目标字符串后**必定**再输出一个 `\n`，所以正常目标的原始输出是 `目标\n`、`wc -l` = **1**。v2.6 写成 `-ne 0`，等于把**每一个正常链接**都判成「目标含换行」，第 4 项根本走不下去（A20/A33/A45 会因此全部失败）。本机实测：`readlink -- <node_modules 链接> > f` → `wc -l=1`、`od -c` 末字节 `\n`。判据改为「≥2 行才拒」：目标含内部换行 → `a\nb\n` = 2 行；目标以换行结尾 → `a\n\n` = 2 行；两者都拒，正常目标恰好 1 行。
- **为什么不再拼 `路径 -> 目标`（P1-02 第七轮）**：`->` 不是被禁止的字符，`a -> b` 与 `a` + `b -> c` 这类组合可以拼出相同的一行，交换两个链接的目标就可能得到相同清单（假阳性）。现在**没有拼接、没有分隔符、没有清单文件**：两个 `readlink` 各自写进自己的文件，`cmp -s` 直接比字节，字段碰撞在结构上不存在（A66）。顺带把 `list_make` / `list_append` 两个函数从本函数里删掉。
- **为什么不用 `t1="$(readlink …)"`**：`$( )` 会删掉**全部**尾部换行，两个仅尾部换行不同的目标会变成同一字符串（A63 的假阳来源）；重定向进文件后 `readlink` 的返回码可直接判，也不需要哨兵技巧。
- **为什么比对原始输出（含 readlink 补的那个 `\n`）而不是「剥掉换行再比」**：两侧由同一实现产生，末尾那个 `\n` 恒定存在；直接比原始字节既更简单，也免去「剥几个换行」这类再引入歧义的可能。

第 4 张清单（全量内容，P1-04 方案 A）：

```
if ( cd "$src" && find . -type f -exec sha256sum -- {} + ) > "$o/4a"; then :; else return 20; fi
if ( cd "$dst" && find . -type f -exec sha256sum -- {} + ) > "$o/4b"; then :; else return 20; fi
if LC_ALL=C sort -o "$o/4a" "$o/4a"; then :; else printf '[证据校验失败] reason=manifest-sort\n' >&2; return 20; fi
if LC_ALL=C sort -o "$o/4b" "$o/4b"; then :; else printf '[证据校验失败] reason=manifest-sort\n' >&2; return 20; fi
list_same "$o/4a" "$o/4b" contents
```

`-exec … {} +` 的返回码就是 `find` 的返回码：任一 `sha256sum` 失败都会让整条 `find` 非 0，被重定向子 shell 的 `if` 抓住（A58 用 PATH 桩验证）。

- **contents 为什么必须是全量**：只比两个关键文件时，「非关键文件复制成空/半截、路径集合仍一致」会通过，`cp_rc≠0 而清单一致就放行` 这句话也就不成立。全量哈希后，任意普通文件内容不同都判 20（A45 用非关键文件验证）。
- **排序的是整行**：`sha256sum` 输出 `hash  ./path` 两侧格式天然一致（都从各自根 `cd`），排序后逐行可比；不需要 `cut` 剥路径，也就没有 `cut` 失败被忽略的问题（P2-01）。
- **`-exec … {} +` 是 POSIX**：`find` 已在用，`sha256sum` 已是 deploy 依赖，无新增命令；输出顺序由批处理决定，故必须排序后再 `cmp`。
- **P1-01（第四轮）的修法**：`list_to` 用 `shift 2` 接收任意 `find` 表达式，调用处不可能再把 `-type f` 塞进一个参数；比对一律用 `cmp` 整文件，不拼字符串、不比「行数」。
- **逐条判码（P1-01 第六轮 / 第七轮同步）**：本函数里**没有**一条命令允许失败后继续——`find`、`sort`（每张清单各一次）、`readlink`、`wc`（经 `manifest_wc`）、`sha256sum`（经 `find -exec` 的返回码）、`cmp`（经 `list_same`）、`mktemp` 全部显式判码，任一失败即 20 并打印 `reason=` 或 `manifest=`。不依赖 `set -e`，也不依赖 `pipefail`：把 `set -e` 去掉、把 `pipefail` 关掉，行为必须完全一样（A51/A56～A58 覆盖）。
- **为什么不用管道**：`find … | sort` 会把 `find` 的失败码替换成 `sort` 的失败码（`pipefail` 又依赖全局选项），重定向后单独判 `$?` 才能真判。
- **为什么第 3 张只按 `-type l`**：掺 `-type f` 会把「链接被解引用成普通文件」当成两边都有，静默放过复制错误。
- `readlink`（coreutils，MSYS `/usr/bin/readlink` 实测可用）只读一层目标；`cp -a` 不解引用链接，所以「源里的目标字节 == 副本里的目标字节」成立且可判。
- 若 `src` 与 `dst` 的链接目标不同（例如 `logs/current -> audit-001.log` 变成 `-> audit-002.log`），只有逐条字节比对才能发现（A33）。
- 不用 `diff -r`、不用 `readlink -f`（不在目标机约定命令内）；`sha256sum`、`cmp`、`readlink`、`sort`、`wc` 均为 coreutils 既有命令，无新增依赖（`wc -l` 只用来判断链接目标里是否含换行，不做内容比对）。
- **成本**：全量哈希只在失败保留时执行，典型工作区数百个文件，一次 `sha256sum` 批处理即可，不进入正常成功路径。


### 6.6 `on_exit`（替代 `:96` 的裸 trap）

```
on_exit() {
    local rc=$?                       # 第一行保存原始退出码
    if [[ "${__EXIT_RUNNING:-0}" == 1 ]]; then exit "$rc"; fi   # 防重入
    __EXIT_RUNNING=1

    local want=0 keep_rc=0 clean_rc=0
    if (( ${FAIL_COUNT:-0} > 0 )) || (( rc != 0 )) || [[ "${PHASE2_TEST_KEEP:-0}" == 1 ]]; then want=1; fi

    if (( want )); then
        if keep_evidence "$rc"; then keep_rc=0; else keep_rc=$?; fi
    fi

    if (( keep_rc == 30 )); then
        protect_workspace                       # 尽力写 keep 标记 + 回滚状态（不再是最后防线）
        printf '[证据失败] 证据目录=%s\n' "${KEEP_EVIDENCE_DST:-（未创建）}" >&2   # P2-03：半成品也要给路径
        printf '[保留] 证据复制失败，原工作区不删除：%s\n' "$TEST_WORKSPACE" >&2
        printf '[保留] 原始退出码=%s（因证据保留失败，最终退出码=30）\n' "$rc" >&2
        exit 30
    fi

    if cleanup_workspace; then clean_rc=0; else clean_rc=$?; fi

    case "$clean_rc" in
        0)  ;;
        10|14)
            if (( clean_rc == 14 )); then
                printf '[拒绝] 状态转换失败（标记仍为 ACTIVE），现场保留：%s\n' "$TEST_WORKSPACE" >&2
            fi
            printf '[拒绝] 工作区未清理（授权不成立，或删除凭据 A/B 写不进），现场保留：%s\n' "$TEST_WORKSPACE" >&2
            printf '[拒绝] 原始退出码=%s（因清理被拒，最终退出码=%s）\n' "$rc" "$(workroot_exit_code_map "$clean_rc" "$rc")" >&2
            exit "$(workroot_exit_code_map "$clean_rc" "$rc")"   # 映射只在 §5.7 定义；14 对外统一为 10
            ;;
        20)
            protect_workspace                    # 凭据已在 cleanup_workspace 内撤销；这里只补 keep 标记
            printf '[失败] 清理失败：%s\n' "$TEST_WORKSPACE" >&2
            printf '[失败] 原始退出码=%s（因清理失败，最终退出码=%s）\n' "$rc" "$(workroot_exit_code_map "$clean_rc" "$rc")" >&2
            exit "$(workroot_exit_code_map "$clean_rc" "$rc")"
            ;;
        *)
            protect_workspace
            printf '[失败] 未知清理返回码=%s，现场保留：%s\n' "$clean_rc" "$TEST_WORKSPACE" >&2
            printf '[失败] 原始退出码=%s（最终退出码=%s）\n' "$rc" "$(workroot_exit_code_map "$clean_rc" "$rc")" >&2
            exit "$(workroot_exit_code_map "$clean_rc" "$rc")"
            ;;
    esac

    exit "$rc"                                  # clean_rc=0：原 rc 原样保留
}

protect_workspace:
  mark_active "$TEST_WORKSPACE"   # 先回滚（授权第 7 项看到 .phase2-test-keep 就会拒绝）
  write_keep_marker               # 再补第二道提示标记
  任一步失败 → 打印 `[警告] 保护标记未完全写入：<path>`（不改变已决定的退出码）
```

- **`set -e` 安全（P1-02）**：`keep_evidence`、`cleanup_workspace` 的调用都写成 `if cmd; then rc=0; else rc=$?; fi`。若写成 `cmd; rc=$?`，在 `-e` 下 shell 会在 `cmd` 失败时直接退出，`protect_workspace`、30/20 的退出码、凭据撤销全都不会发生——这正是第五轮 P1-02。
- **`protect_workspace` 不再是最后防线**：10/14/20 三条路径里，`cleanup_workspace` 已经先撤掉了账本凭据；30 路径从未写入凭据。因此即使 `mark_active` 与 keep 标记双双失败，下一轮的跨轮次删除仍会因为「缺 `A` 或有 `B`」而拒绝（§5.6）。撤销本身也失败时，`B` 仍留在账本里，下一轮**同样**拒绝——只是会打印 `[严重]` 并交人工清账本。
- **退出码只有一张表（P1-04 第六轮）**：上面 `case` 里的每个 `exit` 都取自 `workroot_exit_code_map`（§5.7），不再写死 10/20。两个独立脚本的尾部共用同一函数，所以「测试成功 + 清理失败」在任何入口都不会回到 0。

退出码语义（P1-02 / v2.6 收口：由 `workroot_exit_code_map` 实现）：

| 码 | 含义 | 最终退出码 | 原目录 |
|---|---|---|---|
| 0 | 正常，工作区已删 | 原 rc | 已删 |
| 10 | 清理被拒（授权不成立 / **写不进删除凭据 `A` 或 `B`** / `mark_cleanup_allowed` 的 14） | **10**（覆盖原 rc） | 保留。`A` 没写成或已撤 → 跨轮次缺凭据，不删；**只有 `busy_add` 失败这一条**会留下 `CLEANUP_ALLOWED`+`A`（未调用 `rm`），下次启动按批准继续删（§5.6） |
| 11 | 默认工作根无法创建（`workroot_require` 的 `mkdir -p` 失败） | **11** | 未建（无残留） |
| 12 | 工作区 `mktemp -d` 失败（B 阶段） | **12** | 未建（无残留） |
| 20 | 清理失败（`rm` 失败或删后仍存在） | **20** | 保留，并尽力退回 `ACTIVE` |
| 30 | 证据保留失败（复制/完整性/`meta`） | **30** | **必须保留**（`ACTIVE` + `keep` 标记） |
| 31 | 启动时锁被他人持有 | 31 | 未动 |
| 32 | 本进程建锁但 pid 写失败 | 32 | 锁已回收或保留（见 §5.5） |
| 原 rc | 测试结果 | 被 10/20/30 覆盖时在 stderr 明示原始值 | — |

优先级：`30 > 20 > 10 > 原 rc`。原 rc 始终写入 stderr 与 `meta.txt`，所以「测试失败」与「清理异常」不会被混淆成同一个码；`rc≠0` 且 `clean_rc=10` 时最终码为 10，但仍是非 0，调用方不会误判成功。

- **11/12 为什么不经映射表**：两者都发生在 `on_exit` 安装之前（A 阶段取根、B 阶段建区），此时没有任何清理动作可做，原样外泄就是最准确的语义。唯一的例外是 D 阶段（canonical 计算）失败——那时 trap 已装，`12` 只是内部退出码：`TEST_WORKSPACE_CANON` 为空 ⇒ §6.3 的空 canonical 守卫给 10；若此时证据保留也失败则为 30。`12` 不会成为最终码，`§9.1` 的 B 阶段箭头与之对应。
- **11/12 不是「清理异常」**：I11/I18 只管「已建目录的处置」；没有目录时不存在现场保留问题，因此也不参与 30/20/10 的优先级比较。

- **为什么 14 对外是 10**：14 只是 `mark_cleanup_allowed` / `workroot_pending_drop` 的内部返回；对外语义就是「没能证明可以删，所以没删」，与 10 同类。多引入一个对外码会让调用方多一个分支却不增加信息。
- **为什么 20 要 `protect_workspace`**：删除前已把状态改成 `CLEANUP_ALLOWED`，若 `rm` 失败现场仍在，下一轮可能继续尝试删除。`cleanup_workspace` 已先撤账本——**账本撤销成功即足够**（缺 `A`，跨轮次随之拒绝）；若账本也撤不掉，`B` 行仍在 → 同样拒绝，按 §5.6 报 `[严重]` 并交人工，不能靠 `protect_workspace` 兜底还宣称安全。
- **为什么 30 不调用 `cleanup_workspace`**：证据没拿到就不允许进入任何删除路径；30 路径**从未写入 `pending` 凭据**，所以即使 keep 标记与状态都写不进去，跨轮次也删不掉它（§5.6）。

> 为什么不采用「rc≠0 时保留 rc」：那会让「测试失败 + 清理被拒」报 rc，与「测试失败 + 清理正常」同码，运维无法从退出码区分「现场还在、没清理」这一事实。统一让清理异常码优先，才能一眼看出现场状态。

### 6.7 `prepare_phase2_test_copy`（`:177-209` 守卫）

删除前必须同时满足，否则 `[失败] 拒绝清理副本目录：<copy>` 并 `exit` 非 0：

1. `$copy` 非空且绝对路径；
2. `! -L "$copy"`；
3. `copy_parent="$( cd "$(dirname "$copy")" && pwd -P )"`（父目录规范化，防中间链接逃逸）；
4. `path_within "$copy_parent/$basename" "$TEST_WORKSPACE_CANON"`；
5. `basename == deploy-copy`；且 `$copy` 不等于 `TEST_WORKSPACE_CANON`；
6. 删除前打印 `[清理] 副本目录=<最终路径>`。

`dirname`/`basename` 已在 deploy 中使用，无新依赖。

---

## 7. 其余文件

### 7.1 `run-tests.sh`

| 位置 | 现状 | 改为 |
|---|---|---|
| 头部 | 无 | `source "$SCRIPT_DIR/lib/workroot.sh"`；`WORKROOT_CANON="$(workroot_require)"`（失败即退出，打印原因） |
| 锁 | 无 | `workroot_lock`；31（被他人持有）打印处理命令后退出；32（pid 写失败）提示换 `PHASE2_TEST_WORKROOT` 或查权限后退出；成功后 `export PHASE2_TEST_LOCK_PID="$$"` 供七组子进程继承 |
| `:11-16` `cleanup_leftovers` | `rm -rf` 四组固定/glob 路径 | 函数体**移入 `lib/workroot.sh`**，成为 `workroot_cleanup_leftovers`（`run-tests.sh` 只调用，保证 A39 能跨进程单独验证）；行为见下 |
| `:41` `find` | 剪枝 `.tmp`/`.tar-test.*`/`.test-tmp.*`/`baseline-phase1` | 追加 `-name '.evidence'`，语义为「**排除出扫描范围**」，不是「作为待检对象」 |
| 页脚 | 仅提示回归脚本 | 追加：`失败现场保留在 phase2/tests/.evidence/`；`需要保留成功现场：PHASE2_TEST_KEEP=1`；**`启动清理告警：<n> 项（见上方 [告警]）`（n>0 时才打印，n=0 打印 `启动清理：无告警`）**。`n` 是 `STARTUP_CLEAN_WARN`，既含「目录删除失败」也含「账本不可用 → 跳过全部清理」（+1），**不要写成「n 个目录删除失败」**（v2.8） |
| 退出 | 无 trap | `trap on_suite_exit EXIT`；`on_suite_exit` 只做：`workroot_unlock`（`LOCK_HELD=1` 才动作，失败打印 `[告警] 锁释放失败`）+ 打印页脚，然后 `exit` 保存的原 rc。**不调用任何清理函数，失败也不覆盖 rc** |

`workroot_cleanup_leftovers` 骨架（`lib/workroot.sh` 内，唯一允许的枚举方式，10 与 20 必须分开）：

```
workroot_cleanup_leftovers:
  if [[ "${LOCK_HELD:-0}" != 1 && "${LOCK_INHERITED:-0}" != 1 ]]; then
      printf '[拒绝] 启动清理必须先持有工作根锁\n' >&2; return 31
  fi
  STARTUP_CLEAN_WARN=0
  if workroot_pending_prune; then
      :
  else
      printf '[告警] 删除账本不可用，本次跳过全部自动清理\n' >&2
      STARTUP_CLEAN_WARN=$((STARTUP_CLEAN_WARN+1))
      return 0                                  # fail-closed：宁可不删，也不在凭据可疑时删
  fi
  for d in "$WORKROOT_CANON"/regression.* "$WORKROOT_CANON"/.tar-test.* "$WORKROOT_CANON"/negative-selftest.*; do
      if [[ ! -e "$d" && ! -L "$d" ]]; then continue; fi   # 无匹配时 glob 不展开，此处静默跳过
      # 不能写成 if cleanup_owned_dir …; then continue; fi —— 失败分支下 $? 会被 if 清成 0（本地实测）
      cleanup_owned_dir "$d" crossrun
      rc=$?
      if (( rc == 0 )); then continue; fi
      if (( rc == 20 )); then
          # 撤销只有一个写入点：一次撤掉 A+B
          if workroot_pending_drop "$d"; then drop_ok=1; else drop_ok=0; fi
          if (( drop_ok == 0 )); then
              # 不回退标记：A 行还在，标记若回 ACTIVE，下一轮 prune 会把该行剔掉，
              # 「下次启动仍会重试删除」就不成立（§5.6 启动清理撤销矩阵最后一行）
              printf '[严重] 账本未能撤销，下次启动仍会重试删除：%s\n' "$d" >&2
              printf '[严重] 二选一：\n' >&2
              printf '       ① 保留现场：从 %s/.phase2-test-pending 删掉这一整行（精确匹配，勿用正则）\n' "$WORKROOT_CANON" >&2
              printf '          A %s\n' "$d" >&2
              printf '       ② 不再需要现场：rm -rf -- %s\n' "$d" >&2
          elif mark_active "$d" crossrun; then
              printf '[告警] 删除失败，凭据已撤销并回退 ACTIVE：%s\n' "$d" >&2
          else
              printf '[告警] 状态回滚失败，但账本已撤销，跨轮次不会删：%s\n' "$d" >&2
          fi
      fi
      case "$rc" in
          10) printf '[跳过] %s（缺 CLEANUP_ALLOWED / 账本 A 行，或仍有 busy 记录；保留待人工处理）\n' "$d" >&2 ;;
          20) printf '[告警] %s（删除失败，保留）\n' "$d" >&2; STARTUP_CLEAN_WARN=$((STARTUP_CLEAN_WARN+1)) ;;
          *)  printf '[告警] %s（未知返回码 %s）\n' "$d" "$rc" >&2; STARTUP_CLEAN_WARN=$((STARTUP_CLEAN_WARN+1)) ;;
      esac
  done
  return 0
```

`on_suite_exit` 骨架：

```
on_suite_exit() {
    local rc=$?
    if ! workroot_unlock; then
        printf '[告警] 锁释放失败，下次运行可能返回 31；确认无并发后人工删除锁目录\n' >&2
    fi
    print_footer                          # 七组汇总 + 启动清理告警数 + 证据位置提示
    exit "$rc"                            # 仍按七组结果退出：锁释放失败不覆盖 rc（P2-03 冻结规则）
}
```

- **trap 的安装时机**：`trap on_suite_exit EXIT` 必须在「取锁成功」之后、「启动清理」之前安装；否则启动清理期间被中断会漏释放锁。`on_suite_exit` 第一行 `local rc=$?`，最后 `exit "$rc"`。
- **`print_footer` 是既有页脚的提取**：就是 `run-tests.sh` 现有结尾那段七组汇总（含「全部测试组通过」/「N 组失败」与 phase1 基线提示），实施时提取为函数，不新增文件。它读告警数时写 `${STARTUP_CLEAN_WARN:-0}`（启动清理在 31 早退时该变量未定义）。
- **退出码冻结规则（P2-03）**：套件 rc 只由七组决定。启动清理的 10/20、账本告警、锁释放失败，都只进页脚与 stderr，**不改变 rc**，避免「因上轮遗留/环境异常导致本轮红」的误判；运维依据页脚的三项告警判断环境。
- **为什么启动清理必须在取锁之后**：先清后锁会与「正在运行的独立脚本」竞态（I9）；锁是「没有别的入口在跑」的唯一证据。
- **为什么退出不再清理**：子测试拒绝清理（10）或清理失败（20）时现场是**证据**，套件退出时若再枚举一次，可能把「刚被保护但状态已回退失败」的目录当遗留删掉——这正是第四轮 P1-02。遗留只能由**下一轮启动清理**处理，且必须满足 `CLEANUP_ALLOWED`。
- **启动清理 20 仍继续跑七组**：删除失败说明现场权限/占用异常，不是被测功能的问题；但必须在页脚报告告警数，避免「静默成功」的错觉（P2-02）。
- **20 的两种结局（P1-03 第七轮；v2.9 按 §5.6 矩阵更正）**：撤销只有**一个**写入点（`pending_drop` 一次撤掉 `A`+`B`）。`drop_ok=1` → 无论标记停在哪，下一轮缺 `A`，必然拒绝，打印「凭据已撤销」。`drop_ok=0` 分两条路径：**进程内路径**（`cleanup_workspace`）`B` 仍在，下一轮同样拒绝；**启动清理路径**（`crossrun`，按定义无 `B`）`A` 留下且**不回退标记**，下一轮按批准重试删除（§5.6 矩阵最后一行、A53(b)）——这是期望结果，`A` 行本身是创建者给的删除批准，重试一直失败也不新增损失。
- **`mark_active` 必须传 `crossrun`（P2-05）**：启动清理进程的 `OWNED_DIRS` 里没有旧目录，按 inproc 判会永远撤不掉回滚；`crossrun` 只允许把 `CLEANUP_ALLOWED` 降回 `ACTIVE`，不检查账本（撤销顺序是先撤账本）、不检查 keep（回滚本身无害）。
- 失败退出时页脚仍然打印，方便把「测试失败」与「启动清理遗留」区分开。
- `[[ -e || -L ]]` 守卫同时覆盖悬空链接候选：`-L` 为真 → 进授权 → `-L` 检查必然拒绝（10）→ 打印 `[跳过]`，不会静默漏掉。
- **一次性迁移说明**：旧版 `run-tests.sh:12` 还会删 `$SCRIPT_DIR/.test-tmp.*` 与 `$SCRIPT_DIR/baseline-phase1/.tmp`。新流程不再创建这两类目录，且它们的 basename 不在 `owned_dir_authorized` 白名单里，跨轮次清理必然 `[跳过]`。实施后由运维一次性 `rm -rf` 掉残留（历史目录无归属标记，不属于任何进程），之后不再出现。


### 7.2 `test-tar-safety.sh`

P1-02 的顺序修正——**取锁 → 建目录 → 装 trap → 登记**：trap 早于登记，否则登记失败会留下无人回收的目录；锁早于建目录，否则套件启动清理可能删掉正在用的目录（第四轮 P1-03）。

```
WORKROOT_CANON="$(workroot_require)" || exit $?   # 10/11；必须用 WORKROOT_CANON 接收（§5.5 前置条件）
WR="$WORKROOT_CANON"                               # 兼容脚本原有变量名
workroot_lock || exit $?                           # 31 被他人持有 / 32 pid 写失败；继承时 rc=0
TMP="$(mktemp -d "$WR/.tar-test.XXXXXX")" || { echo '[失败] 无法创建临时目录' >&2; workroot_unlock; exit 12; }
trap 'trap_rc=$?
      unset -f rm rmdir 2>/dev/null
      workroot_script_exit "$TMP" "$trap_rc"' EXIT   # 清理 + 解锁 + 四行报告 + exit（唯一实现，§5.7）
owned_dir_register "$TMP" || { rc=$?; printf '[失败] 临时目录登记失败（rc=%s），已尽力清理\n' "$rc" >&2; exit "$rc"; }
<原有 11 条用例>
```

- **`WR` 与 `WORKROOT_CANON` 必须是同一个值（v2.8 第四轮）**：`workroot_lock` 直接读 `$WORKROOT_CANON`，而 `WR="$(workroot_require)"` 的赋值发生在命令替换的子进程里，当前 shell 的 `WORKROOT_CANON` 仍为空 ⇒ `set -uo pipefail` 下脚本在取锁第一行就报 `unbound variable` 退出，连「锁被他人持有」都测不到。写法固定为 `WORKROOT_CANON="$(workroot_require)" || exit $?` 再 `WR="$WORKROOT_CANON"`。
- **清理失败不再以 0 退出（P1-04 第六轮）**：旧写法是 `cleanup_owned_dir … || printf 警告; …; exit "$trap_rc"`——测试成功（rc=0）+ `rm` 失败（20）会得到退出码 0，把「目录残留」报成成功，违反 I11。现在尾部只调 `workroot_script_exit`，最终码由 `workroot_exit_code_map` 决定（0+20→20，1+20→20，0+10→10），并固定打印「原始/清理/最终/现场」四行（A59/A60）。

- 该文件不 source `test-helpers.sh`，只 source `lib/workroot.sh`（它自带 `pass/fail/skip`，`:15-17`）；`source "$SCRIPT_DIR/lib/workroot.sh"` 放在 `SCRIPT_DIR` 计算之后、`workroot_require` 之前。
- **原 `trap` 的 `unset -f rm rmdir` 保留**：父套件可能用函数桩替换过 `rm`，trap 里先 `unset` 再让 `cleanup_owned_dir` 用真实 `rm`（`workroot.sh` 不自己 `unset`，避免污染调用方）。
- **锁是继承还是自取由环境决定**：被 `run-tests.sh` 拉起时 `PHASE2_TEST_LOCK_PID` 命中 → `LOCK_INHERITED=1`、`LOCK_HELD=0`，退出时 `workroot_unlock` 内部直接 return（不释放父锁）；被人工直接执行时自取，退出时释放。
- **`mktemp` 失败分支也要解锁**：此时 trap 尚未安装，必须显式 `workroot_unlock`，否则锁泄漏到进程结束。
- **`set -e` 兼容**：脚本自身是 `set -uo pipefail`（无 `-e`），但仍按 I17 写法取码；若将来被加 `-e`，`cmd || { rc=$?; … }` 与 `if cmd; then … else rc=$?; fi` 都能保证解锁与清理执行。
- 登记失败时 **trap 已在**：`cleanup_owned_dir` 仍会走授权——形状合法但标记失败（14）→ 已登记 → 删除成功；形状不合法（10，正常不会发生）→ 拒绝删除并打印人工命令，**不绕过授权**。
- 这正是 P1-01 的场景：没有 `TEST_WORKSPACE*` 也能凭注册表通过授权。


### 7.3 `baseline-phase1/lib/test-helpers.sh`

镜像 §6.1～§6.6，并 `source "$TESTS_DIR/../lib/workroot.sh"`（该文件的 `TESTS_DIR` 为 `phase2/tests/baseline-phase1`，`..` 即 `phase2/tests`）。其 `PHASE2_DIR`（`:14`）指向 `phase2`，故 `workroot.sh` 里 `$PHASE2_DIR/deploy/lib/lib.sh` 同样成立。

### 7.4 `target-negative-selftest.sh`

| 位置 | 改动 |
|---|---|
| `:47` | `WORKROOT_CANON="$(workroot_require)" \|\| exit $?`（失败提示改为「工作根不可用」）；`WR="$WORKROOT_CANON"`；`workroot_lock`（31/32 即退出；继承时 0）；`TMP="$(mktemp -d "$WR/negative-selftest.XXXXXX")"`；**紧接着**安装 EXIT trap：`trap 'rc=$?; unset -f rm rmdir 2>/dev/null; workroot_script_exit "$TMP" "$rc"' EXIT`（与 §7.2 同一实现，不另写）；**之后**才 `owned_dir_register "$TMP"`，失败即 `exit $?`（10 或 14） |
| `:98-107` | 三条件组合：① `--root "$REAL_ROOT" --dry-run` 返回 0（证明路径本身合法）；② `--root "$LINK_ROOT"` 非 0 且含「非法或危险」；③ `workroot_validate "$REAL_ROOT"` 成功、`workroot_validate "$LINK_ROOT"` 失败且失败原因是「是符号链接」 |

只有 ③ 的**原因断言**存在，才能排除「因顶层黑名单而通过」的假阳性（`lib.sh:243` 先于 `:244`）。

- 该入口的锁与 `test-tar-safety.sh` 完全同构（§7.2）：继承父令牌时不重复取、不释放；被人工直接执行时自取，退出释放。套件启动清理因此不可能删掉它正在用的 `negative-selftest.*`。
- **同样保留 `unset -f rm rmdir`** 在 trap 首部：该脚本顶部的 `set -uo pipefail` 与 `unset`（`:12`）不变，trap 里在 `cleanup_owned_dir` 之前再 `unset` 一次，保证用的是真实 `rm`。
- **trap 体与 §7.2 是同一实现**：只含 `rc=$?`、`unset -f rm rmdir 2>/dev/null`、`workroot_script_exit "$TMP" "$rc"` 三条语句；写成一行用 `;` 分隔与写成三行等价，A59 的静态断言按**语句**白名单判（不是按物理行），两种写法都必须 PASS。
- 该脚本用 `/tmp` 之外的路径也没问题：`workroot_require` 默认给 `<tests>/.tmp`，`normalize_root` 只对工作根本身判顶层黑名单，工作区在其下不再判。


### 7.5 `test-platform-safety.sh`

文件尾追加一节 `== 测试工作根与清理（T2）==`；既有 23 条一行不改。断言见 §8。

**插入位置（v2.8 第四轮）**：追加节必须放在**最后一个 `finish_case` 之前**，不能真的写在文件最末。脚本的退出码由最后一条命令决定，而 `run-tests.sh` 正是按这个退出码判组；若把新节追加在 `finish_case` 之后，退出码会变成新节最后一条断言的返回值，原有的 `FAIL>0` 就被掩盖成 0。`finish_case "platform-safety"` 那一行保持不动，它会把 23 条与 A1～A70 一起汇总。

---

## 8. 新增断言 A1～A70

统一前置：每个路径负向用例都按「建合法 fixture → 断言它通过 → 只改一个属性 → 断言对应原因」执行，避免「因为不存在所以失败」的假阳性（P2-05）。子进程统一用 `bash -c` 包裹并显式 `source lib/workroot.sh`；凡涉及删除的用例，要么走 `new_workspace`，要么按 A28 的方式显式 `owned_dir_register`（P1-01 修法）。**调用 `new_workspace` 的夹具必须先置 `FAIL_COUNT=0`**：`on_exit` 的触发判定与 `keep_evidence` 写 `meta.txt` 都读它，`-u` 下未定义会让 EXIT trap 自己报错（v2.8；生产脚本本来就在头部初始化它）。**凡用到 `WORKROOT_CANON` 的夹具，第一行显式取根**（`WORKROOT_CANON="$(workroot_require)" || exit $?`）：套件只导出锁令牌 `PHASE2_TEST_LOCK_PID`，**不导出** `WORKROOT_CANON`，夹具不能假设它已在环境里。

**夹具隔离、trap 语义与收尾（v2.8 第四轮新增，五条都要遵守）**：

1. **主 shell 只调用一次 `new_workspace`**（`test-platform-safety.sh` 开头那一次）。追加的 T2 节若在主 shell 再调一次，`TEST_WORKSPACE` 会被换成新目录，先前那份工作区失去 `on_exit` 的清理引用；A12(b) 这种「置空 `TEST_WORKSPACE_CANON`」的夹具若在主 shell 做，`on_exit` 会以 10 结束整组。A10/A11 直接复用开头那份工作区（`WORK`），其余用例进子进程。
2. **子 shell 不执行父 EXIT trap**：bash 在 `( … )` 里保留 trap 定义但退出时不触发，而 `__EXIT_TRAP_INSTALLED` 仍是 1 ⇒ 子 shell 内 `new_workspace` 不会装 trap，那份工作区无人清理。因此 `( … )` 内调用 `new_workspace` 前必须 `unset __EXIT_TRAP_INSTALLED` 并自行收尾；**要验证真实 EXIT trap 的用例（A17/A69）必须用 `bash -c` 起新进程**，不能写成子 shell。
3. **每个夹具在自己的隔离根内跑**：`R="$(mktemp -d "$WORKROOT_CANON/t2-<用例名>.XXXXXX")"`，子进程里 `PHASE2_TEST_WORKROOT="$R"`（需要直接改根时再显式 `WORKROOT_CANON="$R"`），断言完 `rm -rf -- "$R"`。`t2-*` 不属于三族，启动清理不扫描；这样失败的夹具也不会在主工作根里越积越多。凡调用 `workroot_cleanup_leftovers` 的用例一律这样隔离，**不得在主工作根上跑启动清理**。
4. **证据类夹具必须自己收尾**：A19～A23 默认在真实 `.evidence` 里建目录，用「before/after 差集」定位自己新增的那些，结束时只 `rm -rf` 它们（不得碰历史证据）；A21/A26 共用同一隔离根，A26 断言完再统一删。A67 例外：它在 `<tests>/.tmp/t2-a67-$$/.evidence` 上建链接，结束 `rm -rf` 整个 `t2-a67-$$`。不这样做的话，每次跑套件都会往长期存在的 `.evidence` 里堆一份带 deploy 副本的工作区。
5. **制造失败只用三种手段**：① 函数级注入点（A27(b)、A32、A35）；② 子 shell 内定义同名**函数桩**（A16、A51～A59）；③ 临时 `PATH` 前置的命令桩（A58，因为 `find -exec` 看不到 shell 函数）。**A8 是唯一例外**：它测的是真实可写性判定，必须 `chmod 0555`，且在 `EUID==0` 时 SKIP。三种注入手段本身都不改文件权限、不依赖 root/非 root 差异。
6. **命令桩必须放行锁路径（v2.9 本地实测补入）**：`rm` 桩若写成「无条件 `return 1`」或「只记日志不删」，会把 `workroot_unlock` 里的 `rm -f "$lock/pid"` 一起挡掉 → `rmdir` 报 `Directory not empty` → 脚本次命令返回 1，连带把 A48/A49/A53(b)/A68(a) 的 rc 断言与「桩零调用」断言一起污染（现象是「期望 rc=0，实际 rc=1」加日志里多出一条锁文件删除）。凡「持锁 + `rm` 桩」的夹具，桩体必须先判 `case "$*" in *".phase2-test-lock"*) command rm "$@" ;; …`，只拦工作区路径。**只有 A52 例外**：它就是要证明「`rm` 失败 → 解锁失败且不递归删」，因此先 `workroot_lock` 再装桩。

**夹具路径约定（A2/A3/A7/A14/A30/A37/A42 共用，v2.8 补写）**：下文 `<legal>` 指一个**已通过 `workroot_validate` 的绝对目录**——实现取 `WORKROOT_CANON="$(workroot_require)"`（默认 `<tests>/.tmp`），或它的直接子目录（顶层分量与已通过校验的工作根相同，故 `normalize_root` 同样成立）。**`mktemp -d` 的默认根不是合法根**：它落在 `TMPDIR`（通常 `/tmp`），顶层 `tmp` 在 `normalize_root` 黑名单内（`lib.sh:243`，A5 断言的正是这一条），`workroot_require` 会先给 10。需要隔离根时写 `R="$(mktemp -d "$WORKROOT_CANON/t2-<用例名>.XXXXXX")"`，用例结束 `rm -rf -- "$R"`；这类名字不属于三族，启动清理不会扫描它。

| ID | 断言 | 前置 fixture | 期望 | 反证价值 |
|---|---|---|---|---|
| A1 | 默认根可用 | 子 shell 内 `unset PHASE2_TEST_WORKROOT` 后取根 | rc=0，输出 canonical 且 `-d`（前提：仓库路径的顶层不在 `normalize_root` 黑名单内，见 §5.2；在 `/home` 下时本用例前提不成立，须改指 `PHASE2_TEST_WORKROOT`） | 默认行为不变 |
| A2 | 不存在被拒 | 合法根下取一个**未创建**的名字 | rc=10，stderr 含「不存在」，**不含**「normalize_root」 | 不替用户建目录 |
| A3 | 普通文件被拒 | 合法根下建文件 | rc=10 含「不是目录」 | 类型校验 |
| A4 | 叶节点符号链接被拒 | `<legal>/link -> <legal>/real`，`real` 存在 | rc=10 含「符号链接」；且 `workroot_validate <legal>/real` rc=0 | 拒绝原因可归因 |
| A5 | 顶层黑名单被拒 | `mkdir -p /tmp/t2-probe-<pid>`（存在、可写） | rc=10 含「normalize_root」与 `tmp`，不含「不存在」 | 只有黑名单在起作用 |
| A6 | 含空格被拒 | `mkdir "<legal>/a b"` | rc=10 含「非法字符」，不含「不存在」 | 只有字符规则在起作用 |
| A7 | 规范化逃逸被拒 | `mkdir -p /tmp/t2-target-<pid>/sub`；`ln -s /tmp/t2-target-<pid> "<legal>/link7"`；候选 `<legal>/link7/sub`（`-L` 假、可写、字符串合法） | rc=10 含「normalize_root」且不含「不存在」；另断言 `(cd 候选 && pwd -P)` 顶层为 `tmp` | I2 的核心证据 |
| A8 | 不可写被拒 | `chmod 0555` 目录；**先实测一次写入必须真的被拒**（`chmod` 返回 0 不等于生效） | `EUID==0` → SKIP 并打印原因；权限位不生效的环境（MSYS、部分容器）→ SKIP 并打印原因；否则 rc=10 含「不可写」 | 可写性 |
| A9 | 包含判定边界 | 无（纯函数） | `/a/b`⊂`/a`=0；`/a/bc`⊄`/a/b`=1；`/a/b/`⊄`/a/b`=1；parent=`/`=1；空=1 | 禁止字符串前缀 |
| A10 | 工作区在根下 | 复用文件开头那次 `new_workspace`（`WORK`；主 shell 不再调用第二次，§8 前置 1） | `path_within` 成立 + basename 匹配 + `TEST_WORKSPACE_CANON == $(cd ws && pwd -P)` | I1/I3 |
| A11 | 标记五行且初态 `ACTIVE` | 同上（`WORK`） | 行数=5；第 1 行常量、第 2 行 root canon、第 3 行 ws canon、第 4 行 `state=ACTIVE`、第 5 行 `created=` 非空 | 归属 + 状态证据 |
| A12 | 空变量拒绝（三子例） | 都在子进程 `bash -c`（隔离根，§8 前置 3）内：(a) **不建工作区**，只伪造 `TEST_WORKSPACE=""` + `rm` 桩（若调 `new_workspace`，EXIT trap 会拿空路径去保留证据 → `cp -a "/."`，本地实测确认）；(b) `new_workspace` 后把 `TEST_WORKSPACE_CANON` 置空（目录真实存在、已登记）+ `rm` 桩，证据根改到 `$R/.evidence`，夹具用 `exit 0` 收尾并打印 `clean=10`（若直接 `exit $?`，EXIT 时 canonical 为空 → `keep_evidence` 必判 30，进程码会被盖成 30）；(c) 空 `TEST_WORKSPACE` 直调 `keep_evidence`。父进程用完 `rm -rf` 该隔离根 | (a)(b) 进程 rc=10（(b) 另断言 `clean=10`），(c) rc=30 且 stderr 含 `workspace-empty`；三例都**不删工作区**（(b) 按 `rm.log` 不含 `regression.` 判，不按「桩零调用」——保留证据本身要用 `rm` 清临时文件与 meta 临时文件）；(c) 不创建证据目录；**账本没有新增任何行**（(b) 断言不含 `A ` 这种半行） | 不误删、不整盘复制、不污染账本（(b) 原设计会写半行 `A `，使整本账本在下一轮不可用） |
| A13 | `/` 拒绝 | (a) 子进程内伪造 `TEST_WORKSPACE=/` + `TEST_WORKSPACE_CANON=/` + `rm` 桩，直调 `cleanup_workspace`；**不建真实工作区、不装 trap**（装了就会在 EXIT 时拿 `/` 去保留证据）；(b) 伪装成「已装 trap 的场景」直调 `keep_evidence 1`，同样把两个变量设为 `/` | (a) rc=10，桩零调用；(b) rc=30 且 stderr 含 `reason=workspace-outside`，证据目录未创建 | 灾难防护（本地实测补入 (b)：只有 `cleanup_workspace` 的形状守卫不够，`keep_evidence` 自己也要拦工作根之外的 canonical） |
| A14 | 无标记拒绝（crossrun） | 合法根下普通目录 | rc=10，桩零调用 | 跨轮次授权 |
| A15 | 标记不符拒绝 | 标记写别的 root / 别的 workspace | rc=10，桩零调用 | 防伪造 |
| A16 | 删除失败被检测且状态回滚 | 子进程 `bash -c`（隔离根）内 `new_workspace` 后 `rm` 桩 `exit 1`，直调 `cleanup_workspace` 并把它的 rc 打到 stdout（子进程自己的 `on_exit` 会再跑一次清理，同样 20） | `cleanup_workspace` rc=20，stderr 含 `[失败]`（由 `cleanup_owned_dir` 打印；「清理失败」这四个字只在 `on_exit` 的 20 分支出现，见 A17），工作区仍在，标记退回 `state=ACTIVE` | 不吞错、不留下「可删」态 |
| A17 | 清理失败传播 | 子进程 `bash -c`（隔离根）：`new_workspace` 后 `rm` 桩 `exit 1`，**不调任何清理函数**，直接 `exit 0`（必须走真实 EXIT trap，子 shell 不行） | 子进程最终 rc=20 | 不谎报成功 |
| A18 | 删除范围不扩大 | `rm` 桩记录每次调用的完整参数；跑一次成功链（`new_workspace` → `exit 0`） | 日志中每条 `rm -rf` 都恰好是 `-rf -- <TEST_WORKSPACE_CANON>`：单目标、无 `* ? [`、不是工作根、不是 `.evidence`；`rm -f` 行只允许出现两个来源——`<canon>/.phase2-test-owned.tmp.*`（标记临时文件）与 `<WORKROOT_CANON>/.phase2-test-lock/pid`（锁释放）；不存在 `rm -r`（无 `-f`）调用 | 禁止宽泛删除 |
| A19 | 失败触发保留（三子例） | 子进程 `bash -c`（隔离根，§8 前置 3）内 `new_workspace`，按触发条件设变量后 `exit`：(a) `FAIL_COUNT=1, rc=0`；(b) `FAIL_COUNT=0, rc=1`；(c) `FAIL_COUNT=0, rc=0, KEEP=1` | 目录名分别为 `<label>-fail-<UTC>-XXXXXX`、`-error-`、`-keep-`；均含 `logs/audit.log` | P1-02 / P2-05 |
| A20 | 保留完整性与清单内容级一致 | 复制后跑四张清单 + 逐链接比对；再断言 `meta.txt` 含 `rc=`、`cp_rc=`、`keep=`、`suffix=`、`root=`、`workspace=`，且后两者的值等于 canon | 四张全等（`contents` 为全量 sha256）+ 每个链接目标字节相等 + 字段齐全且值正确 | P1-01 / P1-04 / P1-01（第七轮） |
| A21 | 复制失败不删现场 | **必须先满足两个前提**（本地实测缺一即假通过）：① 子进程 `PHASE2_TEST_KEEP=1`（`on_exit` 只在 失败/非零/KEEP 时才调 `keep_evidence`，`exit 0` + `FAIL_COUNT=0` 根本不走复制路径）；② 工作区内放一个文件（空工作区时「复制失败」与「复制成功」的目标清单完全相同，`evidence_complete` 无从区分，会判通过）；再装 `cp` 桩 `return 1` | rc=30；原工作区**仍存在**；stderr 含「证据复制失败，原工作区不删除」与 `[证据失败] 证据目录=<真实存在的 dst>`；`.phase2-test-keep` 已写；标记仍为 `state=ACTIVE` | P1-01 / P2-03 |
| A22 | 成功不保留 | rc=0、FAIL=0、无 KEEP | `.evidence` 无新增；工作区已删；rc=0 | 成功默认清理 |
| A23 | KEEP 成功也保留 | rc=0、`KEEP=1` | 证据存在；rc=0 | KEEP 语义 |
| A24 | 两个入口同授权（**直调授权函数**） | inproc 与 crossrun 各测：未登记、标记不符、含 `.phase2-test-keep`；crossrun 另测 `state=ACTIVE`、`CLEANUP_ALLOWED` 但账本无记录 | 每个子例**直接调 `owned_dir_authorized <dir> <mode>`** 都得 rc=10（不只看启动清理的外围输出）；`.evidence` 不在候选 | P1-04 / P1-01 / P1-02 |
| A25 | 套件互斥 | 当前进程自取锁成功后，在**子 shell 内先 `unset PHASE2_TEST_LOCK_PID` 再取锁**（模拟第二个入口；同一进程直接再调会命中继承、返回 0，见 §5.5）；父进程 `workroot_unlock` 后同法再取一次，且在**同一子 shell 内 `workroot_lock && workroot_unlock` 成对释放**（只取不放会在隔离根里留下锁目录） | 子 shell 内 rc=31，提示锁路径与 pid；解锁后同法 rc=0 | P2-03 / I9 |
| A26 | 受保护目录不被下轮清 | A21 留下的工作区（**与 A21 共用同一隔离根**） | 持锁跑 `workroot_cleanup_leftovers` 后仍存在，且打印 `[跳过]`；A26 结束后 `rm -rf` 该隔离根 | P1-01 闭环 |
| A27 | meta 写失败归 30（三子例） | 函数级：(a) `dst` 指向不存在的目录（真实路径）；(b) 覆盖 `write_meta_tmp` 返回 `<dst>/no-such-dir/.meta.txt.tmp`；(c) `<dst>/meta.txt` 已存在 | (a)(b) 均返回 30；(c) 返回 30 且 `meta.txt` sha256 前后一致 | P1-01 / P2-04 |
| A28 | 独立脚本可清理（P1-01 主证） | 子进程只 source `workroot.sh`；`mktemp -d` 建 `.tar-test.*` → **装 trap** → `owned_dir_register` → `cleanup_owned_dir inproc` | rc=0、目录已删；全程不设 `TEST_WORKSPACE*` | 无 `new_workspace` 也能授权 |
| A29 | 未登记即拒绝 | 同上但不调 `owned_dir_register` | rc=10，stderr 含「未登记」，`rm` 桩零调用 | 注册是硬前提 |
| A30 | glob 无匹配不报错 | 子 shell：`WORKROOT_CANON="$(workroot_require)"` → `R="$(mktemp -d "$WORKROOT_CANON/t2-a30.XXXXXX")"`（`<legal>`、空目录、无账本）→ `WORKROOT_CANON="$R"` → `workroot_lock`（自取）→ `workroot_cleanup_leftovers` → `workroot_unlock` → `rm -rf -- "$R"`；`rm` 桩用 `rm() { printf '%s\n' "$*" >>"$LOG"; command rm "$@"; }` 记录参数 | rc=0；`STARTUP_CLEAN_WARN=0`；stderr 无 `[拒绝]`、无 `[告警]`、无 `[清理]`（三族 glob 全部无匹配，一个候选都没进入 `cleanup_owned_dir`）；日志中**无** `rm -rf` 行（锁释放的 `rm -f -- <锁>/pid` 不计） | P2-02 |
| A31 | 拒绝清理不得报成功 | rc=0 子进程，`new_workspace` 成功后清空 `OWNED_DIRS`（模拟登记丢失），再 `exit 0` | 子进程最终 rc=10，stderr 含「因清理被拒」 | P1-02 |
| A32 | pid 写失败归 32 且锁可回收 | 函数级：覆盖 `workroot_lock_pid_path` 返回 `$lock/pid/x`（父不存在，写入必败）；**再重新定义回默认实现**（不能 `unset -f`，见修正 #28）后取第二次 | 第一次 rc=32，stderr 含「已回收」；锁目录不存在；恢复后紧接着再取锁 rc=0（覆盖不恢复的话第二次仍会 32，见 §5.1 注入点约定） | P1-03（方案 A） |
| A33 | 链接目标不一致被检出（**前置：A65 先通过**） | 证据副本里把某个链接改指向另一目标，再跑 `evidence_complete` | 返回 20，stderr 含 `manifest=symlink-targets path=` 与具体路径 | P2-01 / P2-09 |
| A34 | 通配符参数被拒 | 直接 `cleanup_owned_dir "$WORKROOT_CANON/regression.*" inproc` | rc=10，stderr 含「通配符」，`rm` 桩零调用 | P2-02 兜底 |
| A35 | 标记写入失败仍可回收 | 函数级：覆盖 `owned_dir_marker_tmp` 返回 `<canon>/no-such-dir/marker`（父不存在，创建必败） | `owned_dir_register` rc=14；正式标记不存在；**`mark_cleanup_allowed` rc=0**（无状态可转）；`cleanup_workspace` rc=0 且目录已删 | P1-01 主证 / P2-02 |
| A36 | 不完整正式标记被拒且不覆盖 | 手工写 `.phase2-test-owned` 只有 2 行 | `owned_dir_register` rc=10；**标记文件内容保持 2 行不变**；inproc 授权也 rc=10 | P1-01 防覆盖 |
| A37 | 注册表幂等与注销边界 | 子 shell：`WORKROOT_CANON=<legal>`；`mkdir` 两个同前缀目录 `regression.1`、`regression.10`，各自 `owned_dir_register` **两次**；再 `cleanup_owned_dir <root>/regression.1 inproc`、`cleanup_owned_dir <root>/regression.10 inproc`。注册表口径统一写 `printf '%s\n' "${OWNED_DIRS:-}" >"$LOG"` 后再判 | ① 两次登记后 `$LOG` 非空行数 **= 2**（幂等，不重复追加）；② 删 `.1` 后 `grep -Fxq -- <root>/regression.1 "$LOG"` = 1（整条记录消失），而 `grep -Fxq -- <root>/regression.10 "$LOG"` = 0（同前缀的另一条**未被连带删除**）；③ 删 `.10` 后其记录同样 `grep -Fxq` = 1——用注册表断言，**不以「路径已不存在 → 授权 10」代替**（那只能证明 `cd` 失败，证明不了注销） | P2-03 / P2-04 |
| A38 | 登记失败不留「无人负责」的目录 | 子进程：`mktemp -d "$WORKROOT_CANON/.wrong-name.XXXXXX"`（**必须建在工作根下**，否则先在 `path_within` 失败，测不到 basename 白名单；绕过 basename 白名单）→ 装 trap → `owned_dir_register` 返回 10 | 脚本以 10 退出；trap 打印「临时目录未清理，请人工删除」且目录**仍在**；`rm` 桩零调用（不越权删除） | P1-02 |
| A39 | 套件退出不清理、遗留只由下一轮启动清理处理（跨进程） | 两个子进程共用隔离根 `R`（§8 前置 3）。A：`PHASE2_TEST_WORKROOT="$R"` 内 `new_workspace` → `protect_workspace`（写 keep 标记）→ `exit 0`，清理被拒 10，留下 `ACTIVE` 现场；B：同一 `$R` 内 `workroot_lock`（自取 `$R` 的锁，不是继承套件的）后调 `workroot_cleanup_leftovers` | A 的目录在 B 中**仍存在**且打印 `[跳过]`；`STARTUP_CLEAN_WARN=0`；另静态断言 `run-tests.sh` 的 `on_suite_exit` 函数体不含 `cleanup` 字样 | P1-02（第四轮） |
| A40 | 锁继承不释放父锁 | 子 shell：临时工作根内 `workroot_lock`（自取，`LOCK_HELD=1`）并 `export PHASE2_TEST_LOCK_PID=$$`；再 `bash -c` 子进程 `workroot_lock` → `workroot_unlock` | 子进程 rc=0 且 `LOCK_INHERITED=1`/`LOCK_HELD=0`；子进程退出后 `$lock/pid` 仍等于父 pid、目录仍在 | P1-03 继承 |
| A41 | 令牌不匹配 → 31 且不改写锁 | 同 A40 的夹具；子进程改为 `export PHASE2_TEST_LOCK_PID=999999` | rc=31，stderr 含 pid 与锁路径；锁目录条目与 `pid` 内容 sha256 前后一致 | 令牌必须与 pid 文件一致。**注**：按 §5.5 的定界，令牌**正确**时放行是设计（同 UID 伪造成本 = 直接删锁），不设「正确令牌但非后代 → 31」的断言 |
| A42 | 独立入口继承令牌可跑、无令牌即 31 | 子 shell：`WORKROOT_CANON="$(workroot_require)"` → `R="$(mktemp -d "$WORKROOT_CANON/t2-a42.XXXXXX")"`（`<legal>`；**不可用 `mktemp -d` 默认根**，否则 `test-tar-safety.sh` 的 `workroot_require` 先得 10，测不到锁）→ `WORKROOT_CANON="$R"` → `workroot_lock`（自取，`$R/.phase2-test-lock/pid` = 本 shell 的 `$$`）→ ① `PHASE2_TEST_WORKROOT="$R" PHASE2_TEST_LOCK_PID="$$" bash test-tar-safety.sh` → ② 同一 `$R`、**不导出**令牌再跑一次 → `workroot_unlock` → `rm -rf -- "$R"`（`$R` 里还有锁目录，不能用 `rmdir`） | ① rc=0，`$R` 下**无** `.tar-test.*` 残留（脚本自己的 tail 清掉了），且 `$R/.phase2-test-lock` **仍在**（继承者 `LOCK_HELD=0` 不释放父锁）；② rc=31，`$R` 下**未创建**任何 `.tar-test.*`，`pid` 内容与 ① 之前一致 | P1-03（锁先于建目录） |
| A43 | `crossrun` 不删 `ACTIVE` | 子 shell：临时工作根内建 `regression.<pid>` + 合法 5 行标记（`state=ACTIVE`）→ 自取锁 → 跑 `workroot_cleanup_leftovers` | 目录仍在；打印 `[跳过]`；`rm` 桩零调用 | I13 的状态门槛 |
| A44 | 转换并记账后 `crossrun` 才删（无 `B`） | 子 shell（隔离根，§8 前置 3）：`R="$(mktemp -d "$WORKROOT_CANON/t2-a44.XXXXXX")"` → `PHASE2_TEST_WORKROOT="$R"; WORKROOT_CANON="$R"` → `workroot_lock`（自取 `$R` 的锁）→ `new_workspace`（同一进程 ⇒ `mark_cleanup_allowed` 的 inproc 授权成立；**不能**用预置标记的目录，那会撞 §5.3.1 第 7 步得到 10）→ `mark_cleanup_allowed` → `workroot_pending_add`（**不写 `B`**）→ `workroot_cleanup_leftovers` | `mark_cleanup_allowed` rc=0 且第 4 行变 `state=CLEANUP_ALLOWED`（其余 4 行不变）；清理 rc=0、目录消失、账本 `A` 行同时消失 | `A` + 状态缺一不可（`B` 的阻断力由 A70 验证） |
| A45 | **任意普通文件**内容被改必被检出 | `evidence_complete` 通过后，改一个**非关键**文件（如 `deploy-copy/README.md` 或任一 `etc/*`）一个字节 | 返回 20，stderr 含 `manifest=contents`；恢复后重新通过 | P1-04（全量内容） |
| A46 | 悬空链接工作区不得报成功 | `ln -s <已删目标> "$WORKROOT_CANON/regression.dangling"` 并作为 `TEST_WORKSPACE` | `cleanup_workspace` rc=10（不是 0）；`rm` 桩零调用；链接仍在 | P2-01（`-e \|\| -L`） |
| A47 | 标记临时名不可预测且发布不覆盖 | (a) 预置 `.phase2-test-owned.tmp.<pid>` 同名**目录**再 `owned_dir_register`；(b) 预置**内容完整但归属不同**的正式标记再 `owned_dir_register` | (a) rc=0，正式标记正确，占位目录未被当作临时文件删除；(b) rc=10，标记 sha256 前后一致 | P2-02 / P2-03 |
| A48 | `CLEANUP_ALLOWED` 但账本无记录 → 不删（**直调授权 + 启动清理两侧**） | 建 `regression.<pid>` + 合法 5 行标记（`state=CLEANUP_ALLOWED`），**不**写账本 | ① 直接 `owned_dir_authorized "$d" crossrun` → rc=10；② 持锁跑启动清理 → 目录仍在、打印 `[跳过]`、`rm` 桩零调用 | P1-01/P1-02/P1-03 fail-closed |
| A49 | 启动清理删除失败 → 撤账本 + 回滚，下一轮跳过 | 建目录 + `CLEANUP_ALLOWED` + 账本记录；`rm` 桩 `exit 1` 跑第一轮；去掉桩再跑第二轮 | 第一轮：`cleanup_owned_dir` **rc=20**、`workroot_cleanup_leftovers` **rc=0**、`STARTUP_CLEAN_WARN=1`、`[告警]` 指明凭据已撤销、账本记录已消失、标记回 `ACTIVE`；第二轮 `[跳过]`、目录仍在、`rm` 零调用 | P2-06 / P2-04 / P1-03 |
| A50 | 账本 prune 只剔陈旧记录 | 账本里放三条：目录已消失的、标记 `ACTIVE` 的、`CLEANUP_ALLOWED` 且目录存在的 | prune 后只剩第三条；前两条不再出现在文件中 | 陈旧记录不误伤 |
| A51 | `set -e` 下整链仍执行保护逻辑（三子例） | 子进程 `bash -e -c`：① `cp` 桩失败 → 30；② `rm` 桩失败 → 20；③ `workroot_pending_add` 桩返回 14 → 10 | 三个最终码分别为 30 / 20 / 10；现场均保留；不出现「直接以桩的失败码退出」 | P1-02（第五轮）/ P1-01（第六轮） |
| A52 | 锁释放失败只告警、不改 rc | 子 shell：`workroot_lock`（自取）后定义 `rm() { return 1; }` 覆盖，再 `workroot_unlock`；随后跑 `on_suite_exit` 风格的尾部 | `workroot_unlock` 返回 1 且 stderr 含 `[告警] 锁释放失败` 与锁路径；尾部仍以原 rc 退出；pid 文件与锁目录仍在（供人工处理） | P2-03 / P2-06 |
| A53 | 撤销失败的两条路径（(a) 本轮 `rm` 失败、(b) 启动清理 `rm` 失败） | (a) **在同一个子进程（`bash -c`，隔离根）内**：`new_workspace`（同一进程 ⇒ inproc 授权成立，不能用「预先烘焙的既有标记目录」，那会撞 `§5.3.1` 第 7 步得到 10）→ `mark_cleanup_allowed` → `workroot_pending_add`（账本只有 `A`）→ 覆盖 `workroot_pending_drop` 返回 14、`rm` 桩非 0 → 调 `cleanup_workspace`（`busy_add` 不注入 ⇒ `B` 在 `rm` 前写入）；第二轮在**同一隔离根**上起新子进程、去掉注入。(b) 目录 + `CLEANUP_ALLOWED` + 账本 `A`（**无 `B`**）；持锁跑启动清理（走 `crossrun`，不需要注册表），覆盖 `workroot_pending_drop` 返回 14，`rm` 桩非 0 跑第一轮；第二轮去掉注入 | (a) 第一轮 `[严重] 账本未能撤销，busy 记录仍在`，且把 `A <canon>`、`B <canon>` 两整行原文与 `rm -rf` 各打印一行（不得打印正则）；账本 `A`+`B` 仍在、标记回 `ACTIVE`；第二轮 `[跳过]`、目录仍在、`rm` 零调用。(b) 第一轮 `[严重] 账本未能撤销，下次启动仍会重试删除`、`STARTUP_CLEAN_WARN=1`、账本 `A` 仍在；第二轮**重试并删除成功**、`A` 行随之消失——这是设计允许的「按批准继续」，与被废止的 fail-open（删失败的现场被下一轮毁掉）不同 | P1-03（fail-closed） |
| A54 | 撤销成功 + 标记回滚失败 → `[告警]`，下一轮仍跳过 | 同 **A53(a)** 的构造（同一子进程内 `new_workspace` + 转态 + 记 `A`），改为覆盖 `owned_dir_set_state` 在写 `ACTIVE` 时返回 14 | 第一轮 `[告警] 状态回滚失败，但账本已撤销`；账本无该 canonical、标记仍 `CLEANUP_ALLOWED`；第二轮 `[跳过]`、`rm` 零调用 | P1-03 |
| A55 | 撤销失败 + 标记回滚失败 → 仍然 fail-closed | 同 **A53(a)**，两个注入同时生效 | 第一轮 `[严重]` + 两整行原文 + `rm -rf`；第二轮**仍然 `[跳过]`**、`rm` 零调用（`B` 阻断）——**不再**断言「下一轮会尝试删除」，v2.6 的 fail-open 已消除 | P1-03（第七轮核心） |
| A56 | `sort` 失败 → 20 | 子 shell 内 `sort() { return 1; }` 后跑 `evidence_complete` | rc=20，stderr 含 `reason=manifest-sort` | P1-01 |
| A57 | `readlink` 失败 → 20 | 子 shell 内 `readlink() { return 1; }`，夹具含一个链接（Linux） | rc=20，stderr 含 `reason=readlink`；MSYS 无链接能力时 SKIP | P1-01 |
| A58 | `sha256sum` 失败 → 20 | 临时 `PATH` 前置目录放 `sha256sum` 桩（`exit 1`，0755）后跑 `evidence_complete` | rc=20，stderr 含 `manifest=contents`（`find -exec` 的失败经 find 返回码传出） | P1-01 |
| A59 | 独立脚本「测试成功 + 清理失败」不得报 0 | 子 shell：注册 `.tar-test.*` 后以 `cleanup_owned_dir` 桩 20 调 `workroot_script_exit "$TMP" 0`；另加**静态断言（语句白名单）**：把两个脚本的 EXIT trap 体按 `;` 与换行拆分、去首尾空白后，只允许出现 `trap_rc=$?`、`unset -f rm rmdir 2>/dev/null`、`workroot_script_exit "$TMP" "$trap_rc"` 三条语句（`TMP`/变量名可换成该脚本实际使用的名字；§7.4 的一行 `;` 写法与 §7.2 的三行写法等价，都 PASS），出现任何其它语句即 FAIL | 退出码 20；stderr 四行含「原始退出码=0」「清理退出码=20」「最终退出码=20」「现场=保留」；静态断言 PASS | P1-04 / P2-03（第七轮） |
| A60 | 独立脚本退出码优先级 | 同 A59，测 (0,10)→10、(1,0)→1、(1,20)→20；**`workroot_script_exit` 的第一个参数必须是真实存在的目录**（传空串/不存在时会先短路成 `clean=10`，桩 `cleanup_owned_dir` 根本不执行，(1,0) 与 (1,20) 两例永远得 10） | 三次子进程退出码分别为 10、1、20 | P1-04 |
| A61 | 锁目录含非 pid 文件时拒绝递归删除 | 自取锁后写入 `$lock/extra`，再 `workroot_unlock` | 返回 1，stderr 含「拒绝递归删除」；`extra` 与锁目录仍在；pid 文件已被删除 | P2-06 |
| A62 | 含换行文件名 → 判「不可证明完整」 | 工作区里建名含换行的普通文件后跑 `evidence_complete`；**建不出来时**（MSYS/NTFS 会把名字改写或直接失败）→ SKIP 并打印原因 | rc=20，stderr 含 `reason=newline-in-path` | P2-01 |
| A63 | 链接目标含换行不得误判一致（**前置：A65 先通过**） | Linux：源与副本各有一个目标以换行结尾的链接 | rc=20，stderr 含 `reason=newline-in-symlink-target path=`；MSYS SKIP | P2-01（第七轮判据修正） |
| A64 | 历史 `CLEANUP_ALLOWED` 目录不得经 register 转 inproc | 新子进程：建 `regression.<pid>` + 合法 5 行 `CLEANUP_ALLOWED` 标记 + 账本记录，依次调 `owned_dir_register` 与 `cleanup_owned_dir inproc` | 两者均 rc=10；标记 sha256 前后一致；`rm` 零调用；随后 `cleanup_owned_dir crossrun` 可删 | P2-07 |
| A65 | **普通链接目标（无换行）必须通过**（A33/A63 的基线） | Linux：源与副本各含同一链接 `logs/current -> audit-001.log`（目标无换行） | `evidence_complete` rc=0；stderr **不含** `reason=newline-in-symlink-target`、不含 `manifest=symlink-targets` | P1-01（第七轮真缺陷回归） |
| A66 | 目标含 `->` 且两条链接交换目标时仍被检出 | Linux：源 `a -> x -> y`、`b -> z`；副本把两者目标互换（拼接形式 `a -> x -> y` 与 `a -> b` 加 `b -> c` 可撞行） | rc=20，stderr 含 `manifest=symlink-targets path=./a`（或 `./b`）；证明没有字段碰撞 | P1-02（第七轮） |
| A67 | `.evidence` 是指向测试目录外的符号链接 → 30 | Linux：`D="$TESTS_CANON/.tmp/t2-a67-$$"; mkdir -p "$D"`；`ln -s /tmp/t2-outside-$$ "$D/.evidence"`（先建好目标目录）→ `EVIDENCE_ROOT="$D/.evidence"`；结束 `rm -rf "$D" /tmp/t2-outside-$$`。**不得在真实的 `phase2/tests/.evidence` 上动链接**：它要么已存在（`ln` 失败），要么把长期证据根换成链接，中途失败留下残局 | `keep_evidence` rc=30，stderr 含 `reason=evidence-escape`；**链接目标下没有新建任何目录**（`before/after` 条目数相同） | P2-05（第七轮） |
| A68 | 账本不可用 / 读错误 → 跳过全部自动清理 | (a) 账本里塞一行非法内容（如 `C /x`）；(b) 把账本做成**符号链接**（指向一个内容合法的账本）；(c) 把账本做成**目录**（`-f` 为假）；(d) 账本内容合法、凭据齐全，但子 shell 内 `grep() { return 2; }`。前三种各预置一个凭据齐全的 `CLEANUP_ALLOWED` 候选（隔离根，§8 前置 3） | (a)(b)(c) `workroot_cleanup_leftovers` 打印 `[告警] 删除账本不可用，本次跳过全部自动清理`、`STARTUP_CLEAN_WARN=1`、`return 0`，候选**一个都没删**、`rm` 桩零调用；(d) `owned_dir_authorized crossrun` rc=10（`pending_has`/`busy_has` 的 2 一律按「危险」处理）；启动清理的处置必须是**不删**——`[跳过]`，或（若 `prune` 内部也用 `grep`）先报 `[告警] 删除账本不可用`，两种都接受；`rm` 桩零调用、目录仍在 | P2-06（第七轮）；(b)(c) 是 v2.8 补的**确定性**判据——旧 (b) 的 `grep(){ return 2; }` 依赖「prune 用 grep」这一未规定的实现细节，可能空测；(d) 才是 `grep` 返回 2 的正确落点（`has` 函数本来就规定用 `grep -Fxq`），且期望不绑定 `prune` 的实现方式 |
| A69 | **真实 EXIT trap 生命周期**：标记写失败后工作区仍被回收 | 子进程 `bash -c`（隔离根；**必须是新进程**，子 shell 不执行父 EXIT trap）：覆盖 `owned_dir_marker_tmp`（父不存在）后调 `new_workspace` → 跑一条会通过的断言 → `exit 0`；不直接调任何清理函数 | 子进程最终 rc=**0**（不是 14）；stderr 含 `[警告] 归属标记写入失败`；工作根下**无** `regression.*` 残留；`.evidence` 无新增 | P2-02（第七轮，补 A35 没覆盖的真路径） |
| A70 | 账本有 `B` 行时，即使 `A` + `CLEANUP_ALLOWED` 齐全也不删 | 建 `regression.<pid>` + 合法 5 行 `CLEANUP_ALLOWED` 标记 + 账本 `A` + 账本 `B` | ① `owned_dir_authorized crossrun` rc=10；② 持锁跑启动清理 → `[跳过]`、目录仍在、`rm` 零调用；`prune` **不**剔除该 `B` 行（目录仍存在） | P1-03（第七轮的阻断机制） |

计数口径：既有 23 条一行不改；新增 **70** 条（A1～A70）。`A8` 在 `EUID==0` **或权限位不生效的环境**时 SKIP；`A4/A7/A33/A46/A57/A63/A65/A66/A67` 需要符号链接，MSYS 上 SKIP → Linux 上必须补 PASS；`A62` 需要「文件名含换行」的文件系统能力，MSYS/NTFS 上 SKIP → Linux 上必须补 PASS；`A51`、`A56`、`A58`～`A61`、`A64`、`A68`～`A70` 在 MSYS 与 Linux 都应 PASS。`A55` 断言的是 **fail-closed**（第二轮仍 `[跳过]`），与前几轮「如实断言 fail-open」相反，是本轮修改的验收重点。`platform-safety` 最终计数以实跑为准，不预填。

## 9. 生命周期

### 9.1 单用例

```
预检 workroot_require ──失败→ exit 10/11（无残留）
  ↓
mktemp -d 建区 + TEST_WORKSPACE_OWNED=1 ──失败→ exit 12
  ↓
注册 on_exit（仅一次，__EXIT_TRAP_INSTALLED）      ← 已知窗口：B→C 间强杀会留空目录
  ↓
canonical + owned_dir_register（形状/包含/basename → 登记 → mktemp 临时文件 → ln 无覆盖发布）
  ├─ 形状/包含失败（10）→ inproc 丢弃（未登记则拒绝 + 打印人工命令）+ exit 10
  └─ 标记失败（14）→ 已登记 → 打印 [警告] → **继续执行用例**（P2-02；见 A69）
  ↓
执行测试（标记保持 state=ACTIVE）
  ↓
on_exit: 触发判断
  ├─ 需要保留 → keep_evidence（证据根边界 → cp_rc → 四张清单 + 逐链接比对 → write_meta）
  │     └─ 30 → protect_workspace（回滚 + keep 标记；从未写账本）→ exit 30（不删）
  ↓
cleanup_workspace 五阶段：
  ① mark_cleanup_allowed（ACTIVE→CLEANUP_ALLOWED；标记缺失则直接 0）── 失败 10/14 → exit 10（标记未变）
  ② workroot_pending_add（账本 A）                     ── 失败 → 回滚 + exit 10（不删）
  ③ workroot_busy_add（账本 B，预提交）                ── 失败 → 本轮不删、不撤 A + exit 10（A 留 = 已批准未开始删，下次启动继续）
  ④ cleanup_owned_dir（成功即一次撤掉 A+B）
  ⑤ 非 0 → 先 workroot_pending_drop（一次撤 A+B），再 mark_active（inproc；§5.3.4 规定除启动清理外只能 inproc）→ exit 10/20
       撤掉成功 → 跨轮次缺 A，必不删；撤不掉 → A+B 都在、B 阻断，同样不删（[严重] + 人工命令，§5.6）
  └─ 0 → exit 原 rc
```

tar-safety 与 negative-selftest 走同一条尾部，但顺序是 **取锁 → 建目录 → 装 trap → 登记**：`workroot_require` → `workroot_lock`（或继承）→ `mktemp -d` → `trap`（`workroot_script_exit`：清理 + 解锁 + 四行报告 + exit）→ `owned_dir_register` → 执行。这样登记失败也已有兜底 trap，且兜底仍受授权约束（§7.2）。

**独立入口的已知窗口（P2-08 第六轮）**：`workroot_lock` 成功 → `mktemp -d` 成功 → `trap` 装好，这三步之间被 `SIGKILL` 会留下「已建目录但无标记」+「锁目录残留（pid 文件在）」。`crossrun` 因缺标记必然 `[跳过]`，残留锁会让下一次运行返回 31 并打印路径。与 B→C 窗口同性质，只能人工清理，设计不声称能自动回收。

「删除前先转状态」的副作用：若 `rm` 成功但进程在返回前被强杀，目录已消失、账本条目指向不存在的路径（prune 剔除）；若 `rm` 失败，先一次撤掉 `A`+`B` 再回滚标记——**撤成功即安全（缺 `A`），撤不掉同样安全（`B` 在）**；两条路径都不需要「凭据是否都撤掉」这种判断。


### 9.2 套件

```
source workroot.sh → workroot_require → workroot_lock
  ├─ 31：锁被他人持有 → 打印 pid 与处理命令 → 退出
  ├─ 32：pid 写失败 → 回收本次锁目录 → 退出（锁已不存在，重跑即可）
  └─ 0：export PHASE2_TEST_LOCK_PID="$$"
  ↓
workroot_cleanup_leftovers
  ├─ 未持锁（自取或继承）→ 31，什么都不删
  ├─ workroot_pending_prune 失败 → [告警] 账本不可用 → 本次跳过全部清理（fail-closed）
  └─ 逐个候选：crossrun 需「CLEANUP_ALLOWED + 账本 `A` + 无 `B`」
       0 → 不打印（账本 A/B 由 cleanup_owned_dir 一次撤销）
       10 → [跳过]；20 → 先撤 A+B、再回滚 ACTIVE，[告警]/[严重] 并计数
  ↓
语法门（find -prune 排除 .evidence）→ 七组（子进程继承锁令牌，不再取锁）
  ↓
on_suite_exit: workroot_unlock（仅 LOCK_HELD=1；失败仅告警）→ 页脚（含启动告警数）→ exit 原 rc
   ↑ 不枚举、不删除任何目录；本轮遗留交给下一轮的启动清理
```

- 子进程的 `workroot_unlock` 因 `LOCK_HELD=0` 直接返回，父锁不受影响（A40）。
- 套件退出码只由七组结果决定：启动清理的 10/20、账本告警、锁释放失败，只进页脚与 stderr，不改变套件成败（避免「因上轮遗留导致本轮红」的误判）。
- **启动清理删除失败也必须回滚（P2-06）**：`rm` 失败后若留在 `CLEANUP_ALLOWED`，下一轮会继续尝试删除同一目录；所以 20 分支**先撤账本**，撤销成功后**再** `mark_active`（`crossrun` 授权），下一轮变为 `[跳过]`（A49）。
- **撤销自身失败时不回退标记（v2.9 本地实测更正）**：`pending_drop` 失败时若仍 `mark_active`，标记变成 `ACTIVE`，而下一轮 `workroot_pending_prune` 会按「`ACTIVE` 的 `A` 行留着没用」把整行剔掉 → 授权缺 `A` → `[跳过]`，与 §5.6「启动清理撤销矩阵」最后一行「失败/失败 → **会重试**」直接矛盾，`[严重] 账本未能撤销，下次启动仍会重试删除` 也成为假话（A53(b) 实测：第一轮后目录仍在、第二轮却被跳过）。因此该分支**不调 `mark_active`**，`A` 行与 `CLEANUP_ALLOWED` 都留下，下一轮按批准重试删除。这不违反 I16：`A` 行是创建者给的删除批准，重试失败不新增损失。进程内路径（`cleanup_workspace`）不受影响——那里 `B` 在 `rm` 之前写入，下一轮必被 ⑧ 拒绝（A53(a)/A55）。
- **解锁是最小删除（P2-06）**：`workroot_unlock` 只 `rm -f` pid 再 `rmdir`；锁目录里若有其它文件，`rmdir` 失败 → 只告警，下一次取锁 31，绝不递归删除（A61）。



## 10. 验收方式（实施后）

操作步骤（给非专业同事的复制粘贴版，含前置自查与判读表）见同目录 `T2-运行手册.md`。

| 项 | 要求 |
|---|---|
| 环境 | MSYS（本机）+ Linux（`/data`，与 §8.9 同机） |
| 原有 | 七组组数不变；`signals 15/0`；Linux 上 `manifest 23`；`tar-safety` 在 root 或具备 `CAP_MKNOD` 时为 `11/0`、普通用户为 `10/0`（字符设备条目夹具需真实 `mknod`，非 root 构造不出，`SKIP=1` 属环境能力缺失，不算失败） |
| 新增 | A1～A70 逐条 PASS（A8 在 root 下 SKIP；A4/A7/A33/A46/A57/A63/A65/A66/A67 在 MSYS 上 SKIP、Linux 上必须 PASS）；`platform-safety` 总数实跑填写 |
| 四路径 | ① 失败 → `.evidence` 完整（`contents` 为全量内容）；② 成功 → 无新增、工作区已删；③ 清理失败（`rm` 桩）→ rc=20、现场在、账本已撤、标记回 `ACTIVE`；④ 清理被拒（清空注册表）→ rc=10、现场在 |
| 失败路径 | ⑤ 标记写失败（A35 注入）→ `owned_dir_register` rc=14、`cleanup_workspace` rc=0、**用例最终 rc=0** 且目录仍被回收（14 不是对外退出码）；**同一场景走真实 trap（A69）→ 用例 rc=0、无残留**；⑥ 正式标记不完整（A36）→ 拒绝且不覆盖；⑦ 锁 pid 写失败（A32）→ rc=32 且再次取锁成功；⑧ 悬空链接工作区（A46）→ rc=10，不得报成功；⑨ 账本写不进 `A` → rc=10、现场在、账本无 `A`（标记可能停在 `CLEANUP_ALLOWED`，但缺 `A` 不构成可删态）；写不进 `B` → rc=10、现场在、账本只有 `A`（下次启动按批准继续删）；⑩ `set -e` 整链（A51 三子例）→ 仍得 30/20/10；⑪ 撤销三例（A53(a)/A54/A55）→ **三例下一轮都必须 `[跳过]`**（第三例仍是 `[严重]` 但不再 fail-open）；A53(b) 的启动清理侧撤销失败 → 下一轮**按批准重试删除**，消息里写明「下次启动仍会重试删除」；⑫ 证据命令失败（A56/A57/A58）→ 均 20 且 `reason=`/`manifest=` 可归因；⑬ 独立入口退出码（A59/A60）→ 0+20 得 20、1+0 得 1、0+10 得 10；⑭ 锁目录非空（A61）→ 拒绝递归删除；⑮ 换行路径/换行链接目标（A62/A63）→ 20，且**普通链接基线（A65）先通过**；⑯ 历史 `CLEANUP_ALLOWED` 目录重登记（A64）→ 10；⑰ `.evidence` 逃逸（A67）→ 30 且不写入；⑱ 账本损坏（A68）→ 跳过全部清理、一个都不删 |
| 套件退出 | 退出路径只解锁 + 页脚，不删任何目录（A39）；子进程继承令牌不释放父锁（A40）；令牌不匹配 → 31 且锁内容不变（A41）；独立入口持锁才建目录（A42）；锁释放失败只告警（A52）；锁目录非空只告警（A61） |
| 启动清理 | 无候选时静默；`ACTIVE` 目录 `[跳过]`（A43）；凭据齐全且无 `B` 才删（A44）；`CLEANUP_ALLOWED` 无账本 → `[跳过]`（A48 直调 + 外围两侧）；有 `B` → `[跳过]`（A70）；`rm` 失败 → 撤凭据 + 回滚、下一轮 `[跳过]`（A49）；撤销失败（A53(a)/A54/A55）三种组合都 `[跳过]`；启动清理侧撤销失败（A53(b)）→ 下一轮重试删除（`A` 行即批准，消息已写明）；账本不可用 → 全部跳过（A68）；prune 只剔陈旧记录、不剔存在目录的 `B`（A50/A70）；页脚报告告警数，七组仍照跑 |
| 反证 | **在测试目录的独立副本上**执行：① 注释第 4 步（`-L`）→ A4 转 FAIL；② 注释第 7 步（`normalize_root`）→ A7 转 FAIL；③ 注释链接目标的 `cmp` 比对 → A33 转 PASS（**前提是 A65 已通过**，否则反证无意义）；④ 把 `contents` 清单退回「只比两个关键文件」→ A45 转 PASS；⑤ 删掉 `cleanup_workspace` 的 `\|\| -L` 双判 → A46 从 10 变 0；⑥ 把 §5.3.1 的 `ln` 发布换回 `mv -f` → A47(b) 的标记被覆盖、断言失败；⑦ 把 `owned_dir_marker_tmp` 换回「直接写正式标记」→ A35 的目录无法回收；⑧ 去掉 `crossrun` 的 `CLEANUP_ALLOWED` 检查 → A43 的目录被删；⑨ 去掉账本 `A` 检查 → A48 的目录被删；⑩ 恢复 `cmd; rc=$?` 写法 → A51 的退出码不再是 30/20/10；⑪ 把 `workroot_busy_add` 换成 `return 0` 的空实现 → A53(a)/A55 的第二轮不再 `[跳过]`、目录被删（`B` 是唯一阻断源）；把 `workroot_pending_drop` 换成空实现 → A54 的第二轮目录被删（`A` 未被撤）；⑫ 解锁换回 `rm -rf` → A61 的 `extra` 文件被删、断言失败；⑬ 独立脚本 trap 换回 `exit "$trap_rc"` → A59/A60 得 0/1；⑭ 去掉换行路径检测 → A62 转 PASS；⑮ 把换行判据改回 `wc -l -ne 0` → **A65 转 FAIL**（正常链接被误判）；⑯ 去掉 `B` 检查 → A70 的目录被删；⑰ 去掉 `.evidence` 边界检查 → A67 转 PASS；⑱ **把 `busy_has` 的返回 2 当「不存在」，同时把 `pending_has` 的 2 当「存在」→ A68(d) 的候选被删**（只有这个组合会放行；单纯「非 0 一律当不存在」反而会被 `pending_has` 拒掉，不构成反证——v2.8 更正）；去掉账本类型检查（`-f` / `! -L`）→ A68(b)(c) 的候选被删；⑲ 放宽 `owned_dir_register` 的既有标记分支 → A64 的目录被 inproc 删掉。副本用完即删，绝不在正式工作区改代码 |
| 对照 | 修改前后逐组数字并列；不与 `§8.9` 的实机验收数字混写 |

### 10.1 本地实测记录（MSYS / Git Bash，2026-12-28）

环境：`MINGW64_NT-10.0-26200`、GNU tar 1.35、非 root。仓库在 `/c/code/work/.../output/ops-monitoring-plan`，工作根默认 `<tests>/.tmp`。

| 命令 | 结果 |
|---|---|
| T2 段单跑（A1～A70） | `PASS=215 FAIL=0 SKIP=10` |
| `bash phase2/tests/run-tests.sh` | **7/7 组通过，rc=0** |
| ├ `platform-safety`（含 A1～A70） | `PASS=238 FAIL=0` |
| ├ `online-install` | `PASS=9 FAIL=0` |
| ├ `manifest` | `PASS=22 FAIL=0`（Linux 为 23） |
| ├ `tar-safety` | `PASS=10 FAIL=0 SKIP=1`（Linux 为 11、SKIP=0） |
| ├ `signals` | `PASS=15 FAIL=0` |
| ├ `exporter-framework` | `PASS=30 FAIL=0` |
| └ `rollback-failures` | `PASS=10 FAIL=0` |
| `bash phase2/tests/target-negative-selftest.sh` | `PASS=4 FAIL=0 SKIP=2`，进程 rc=1（该脚本口径：SKIP 也算未达标；Linux 应 `SKIP=0`） |
| `bash phase2/tests/baseline-phase1/run-regression.sh` | 4 例全过（35/12/28/7），rc=0 |

MSYS 上的 10 组 SKIP（覆盖 11 条断言）全部是**环境能力缺失**，不是断言失败：`A4`、`A7`、`A33`+`A65`、`A46`、`A57`、`A63`、`A66`、`A67`、`A68(b)` 需要符号链接（或含换行的链接目标）；`A8` 需要「权限位真的生效」（MSYS 的 `chmod 0555` 返回 0 但仍可写，夹具已改为先实测再判定）。**这 11 条在 Linux 上必须全部 PASS**（`A8` 在 root 下仍 SKIP）。`A62`（文件名含换行）在本机可建、已 PASS。

Linux 首跑结果见 §10.2（与本节分开记，不与 MSYS 数字混写）。补充：`A68(b)` 的 SKIP 除「MSYS 建不了链接」外还叠了一层夹具冲突（#63），修掉夹具后 MSYS 仍 SKIP（能力缺失不变），Linux 上应转 PASS。

### 10.2 Linux 首跑记录（2026-12-28，`/data`，**修复前**）

环境：仓库放在 `/data`，只有 `phase2/`，**没有与它同级的 `phase1/`**；工作根用默认 `<tests>/.tmp`，未设 `PHASE2_TEST_WORKROOT`。运行身份未在日志里直接体现（`id` 被桩遮蔽，见 #64），但 A8 报「环境不强制权限位」且 `chmod 0555` 后仍可写，与 root 一致。

| 命令 | Linux 首跑结果 | 与 MSYS 对照 |
|---|---|---|
| `bash phase2/tests/run-tests.sh` | **5/7 组通过，rc=1** | MSYS 7/7 |
| ├ `platform-safety` | `PASS=257 FAIL=3`（A51①②③） | MSYS `238/0` |
| ├ `online-install` | `9/0` | 同 |
| ├ `manifest` | `23/0` | 达到预期 23 |
| ├ `tar-safety` | `11/0`、`SKIP=0` | 达到预期 11 |
| ├ `signals` | `15/0`（`method=proc-status`） | 同 |
| ├ `exporter-framework` | `30/0` | 同 |
| └ `rollback-failures` | 整组失败、**零用例输出** | MSYS `10/0` |

`[SKIP]` 两条：`A8`（权限位不生效）、`A68(b)`（被误报为环境不支持符号链接）。

三处异常与归因：

| # | 现象 | 归因 | 修正 |
|---|---|---|---|
| 1 | A51①②③ 全部「期望 30/20/10，实际 rc=1」，stderr 为 `/data/phase2/tests/lib/test-helpers.sh: 第 15 行： cd: /data/phase2/../phase1: 没有那个文件或目录`；`rollback-failures` 同源、整组零输出 | `lib/test-helpers.sh:15` 在 source 阶段解析 `../phase1`，目标机无 `phase1/` ⇒ 命令替换失败，在 `set -e` 调用方里直接终止 | #62 |
| 2 | `[SKIP] A68(b) 当前环境不支持符号链接`，但同轮 A4/A33/A63/A65/A67 全 PASS | 前一子例已把 `.phase2-test-pending` 建成普通文件，`ln -s` 撞 `EEXIST` ⇒ 走 `else` 分支 | #63 |
| 3 | `[SKIP] A8 当前环境不强制权限位（Linux 需 PASS）`，不像 root 分支的文案 | `id -u` 被 `install_exporter_stubs` 注入的 `id` 桩遮蔽（对 `-u` 返回空、rc=1），root 被判成非 root | #64 |

由上表另派生一项入口修正（#65）：`baseline-phase1/run-regression.sh` 原本也不自查 phase1，缺失时只会让每个用例各撞一次 `cd` 失败；现改为入口先解析、缺失即 `[失败] 找不到 phase1…` + `exit 2`。注意 **phase1 仍是基线回归的硬依赖**：目标机要跑 `run-regression.sh` 就必须把 `phase1/` 放到 `/data/phase1`（或用 `PHASE1_DIR=` 指定），否则它按设计退 2；`run-tests.sh` 的七组不受此影响。

修复后本机（MSYS）复跑：`run-tests.sh` 仍 **7/7、rc=0**，`platform-safety PASS=238 FAIL=0`，`rollback-failures 10/0`；`t2-only.sh` `PASS=215 FAIL=0`；`baseline-phase1/run-regression.sh` **4/4**（35/12/28/7）、rc=0。Linux 复跑数字未取得，取得后按本表格式追加。

按修复后口径，Linux 复跑（非 root、权限位生效）应得 `PASS=263 FAIL=0`、`[SKIP]` 0 条；若以 root 运行则为 `PASS=261 FAIL=0`、`[SKIP]` 1 条（A8）。

#### 10.2.1 复跑结果（2026-12-28，**修复后**，普通用户）

环境：同上（`/data/phase2`，仍无同级 `phase1`）；运行身份为**普通用户**（`chmod 0555` 生效，A8 走 PASS 分支，与首跑的 root 特征相反）。内核 `Linux 6.8.0-52-generic x86_64`，`tar (GNU tar) 1.34`。

| 命令 | 复跑结果 | 首跑 | 判定 |
|---|---|---|---|
| `bash phase2/tests/run-tests.sh` | **7/7 组通过**，页脚「启动清理：无告警」 | 5/7、rc=1 | 达标 |
| ├ `platform-safety` | `PASS=263 FAIL=0`，**零 SKIP** | `257/3` | 达标，与 §10.2 预测值一致 |
| ├ `online-install` | `9/0` | `9/0` | 达标 |
| ├ `manifest` | `23/0` | `23/0` | 达标 |
| ├ `tar-safety` | `10/0`、`SKIP=1` | `11/0`、`SKIP=0` | **口径偏差**，见下 |
| ├ `signals` | `15/0` | `15/0` | 达标 |
| ├ `exporter-framework` | `30/0` | `30/0` | 达标 |
| └ `rollback-failures` | `10/0` | 整组失败 | 达标（#62 生效） |
| `bash phase2/tests/target-negative-selftest.sh` | `PASS=8 FAIL=0 SKIP=0`，rc=0 | 未跑 | 达标 |

三项修复的实机回执：`A51①=30 / A51②=20 / A51③=10`（#62）、`A68(b) 账本是链接 → prune 14` PASS（#63）、`A8 不可写被拒 rc=10` + `A8 原因=不可写` PASS（#64）。

`tar-safety` 唯一 `SKIP` 的原文与归因：

```
[SKIP] 当前环境无权限创建字符设备（mknod 失败），设备成员拒绝未本地验证；目标 Linux 必须验证
```

夹具要用真实 `mknod` 造字符设备条目，**非 root 没有该权限**。因此 §10 表里的「`tar-safety 11`」实际隐含「root 或具备 `CAP_MKNOD`」这一前提，已在 §10 表内改为分环境口径；代码与断言均未改动。若要求非 root 也覆盖该条，需改为手工拼 `typeflag='3'` 的 tar 头，属功能增强，不在本轮范围。

两次 Linux 运行的差异只有运行身份（首跑 root：`chmod` 不生效、`A8` SKIP；复跑普通用户：`chmod` 生效、`A8` PASS），与 #64 的诊断互相印证。


## 11. 明确不做

- 不改 `phase2/deploy/`、`phase1/`、生产配置；不改 `M2-1` §8.9 结论。
- 不改 `run-tests.sh:48-54` 的七组结构与组名。
- 不引入 `realpath`/`readlink -f`/`diff`/`rsync`/`flock` 依赖（用 `cd`+`pwd -P`、`sha256sum`、**不带 `-f` 的 `readlink`**、`mkdir` 锁）。
- 不自动探测或切换工作根。
- 不用 `set -o nullglob`/`failglob` 之类的全局 shell 选项改变既有行为；无匹配一律用 `[[ -e ]] || continue` 守卫。
- 不让独立脚本自建归属判断：`owned_dir_register` 是唯一登记入口，`owned_dir_authorized` 是唯一授权实现。
- 不改 `crossrun` 的标记要求来迁就独立脚本（P1-01 的反面做法）。
- **不在套件退出时做第二次清理**：退出只解锁 + 页脚；遗留只由下一轮启动清理处理，且只认 `CLEANUP_ALLOWED`。
- **不自动处理 `ACTIVE` 目录**：运行中、证据失败、`SIGKILL`、旧 3 行格式都停在 `ACTIVE`，只能人工确认后删除；设计里给出路径与命令，不提供「强制回收」开关。
- **不声称「所有半成品都能自动回收」**：B→C 窗口强杀留下的空目录、形状非法的目录、`ACTIVE` 目录、`CLEANUP_ALLOWED` 但无 `A` 行的目录、带 `B` 行的目录（删除中途被强杀），都只能人工删除，设计里明确告警（I12/I13/I16）。
- `.evidence` 统一口径：**不进清理候选**、**不进 `find` 语法门扫描**（用 `-prune` 排除），与 §7.1 一致。
- **不把「保护标记写入成功」当安全保障**：跨轮次删除还要求工作根账本记录（I16）；标记与 keep 只是可读性更强的提示层。
- **不依赖 `set -e`，也不假设调用方关掉它**：所有需要继续的失败调用一律 `if`/`||` 结构化接收返回码（I17）；不用 `chmod`/只读目录制造失败（root 下无效），失败注入只走 §5.1 的三个注入点与 §8 统一前置里的函数桩/`PATH` 桩。
- **不做 NUL 分隔改造（P2-01 决策 B）**：不引入 `find -print0`/`sort -z`；改为「检测到换行路径、换行链接目标或特殊文件即判 20」。这是明确拒绝，不是假定不会出现。
- **不在撤销失败时声称已保护（P1-03）**：只打印 `[严重]` 与两种人工处置（删账本整行 / 删目录），并计入启动告警；不提供「自动重试撤销」或「强制删除」开关。**删除尝试之后的路径**结论是 fail-closed：`B` 记录仍在，下一轮一定跳过。**启动清理自己撤销失败**时 `B` 本来就不存在（⑧ 是授权前提），下一轮会按 `A` 行重试删除，消息如实写「下次启动仍会重试删除」；要保留只能人工撤 `A`（§5.6 矩阵）。
- **不宣称锁能防同 UID 伪造（P1-04 第七轮）**：锁是协作式互斥（防误启动、防并发互删），不是安全边界；「令牌正确即放行」是设计本身。亲子链校验需要 `ps`/`pstree`/`/proc`，不在依赖白名单内，不做。
- **不在「进程内删除路径」上做「删到一半被强杀后自动续删」（P1-03 第七轮的代价）**：`cleanup_workspace` 的 `B` 残留 → 下一轮 `[跳过]` + 人工命令；用「少一次自动续删」换「不可能 fail-open」。**启动清理路径不同**：那里不写 `B`，`A` 即批准，`rm` 失败时先撤 `A`（下一轮跳过），只有「`rm` 返回后、撤 `A` 前被强杀」才按 `A` 重试——这是设计允许的继续，不是 fail-open（§5.6、§9.1）。
- **不跟随 `.evidence` 的符号链接（P2-05）**：`.evidence` 必须是 `<tests>` 下的真实目录，否则保留证据直接 30，不写入任何位置。
- **不把账本的 `grep` 非 0 一律当「不存在」（P2-06）**：`2`（读错误）按「有危险」处理；账本里任一行非法即整本不可用，本次跳过全部自动清理。
- **不用 `rm -rf` 释放锁（P2-06）**：只 `rm -f` pid + `rmdir`；锁目录非空即告警退出，交给人工。
- **不允许既有目录经 `owned_dir_register` 取得 inproc 删除权（P2-07）**：历史回收只能走 `crossrun` 双凭据。

## 12. 实施前需要源码/实机确认的 7 项

实测环境：MSYS（Git Bash，`/usr/bin/sha256sum`、`/usr/bin/readlink` 存在，单用户，**不能创建符号链接**）。Linux 侧仅在标注处留待实施首轮真机补齐。

| # | 待确认 | 影响 | 实测（2026-12-27） | 结论 |
|---|---|---|---|---|
| 1 | `find . -type l` 在 MSYS 与 Linux 都能列出链接 | §6.5 第 3 张清单 | `find <repo> -maxdepth 4 -type l` 在 `node_modules` 下正常列出 npm 链接；`find . -maxdepth 1 -type l` 无链接时 `rc=0` 且无输出 | MSYS 确认：既能列、也能静默返回 0。Linux 属 POSIX 标准行为，随实施首轮实跑确认 |
| 2 | 目标机 `sha256sum` 存在于 PATH（deploy 已用） | §6.5 `contents` 清单 | `command -v sha256sum` → `/usr/bin/sha256sum`；`phase2/deploy/modules/exporter-framework/exporters/common/preflight.sh:15` 已 `need_cmd ... sha256sum`，`artifact.sh:20`、`:63` 在用 | 确认，且是既有依赖，不新增依赖 |
| 3 | `mktemp -d` 模板以 `XXXXXX` 结尾时的行为一致 | §6.2 / §6.4 | `mktemp -d ".probe.XXXXXX"` → `.probe.Jx48Xz`：6 位被替换、落在当前目录、目录真实创建；`lib/test-helpers.sh:92` 已有 `regression.XXXXXX` 在用 | 确认。**约束（P2-04 第七轮修正）**：`mktemp` **不建父目录**，父目录必须已存在——默认根由 `workroot_require` 创建，自定义根按 §5.2 不创建。因此顺序固定为 `workroot_require`（成功即证明 `WORKROOT_CANON` 存在且可写）→ `mktemp -d "$WORKROOT_CANON/<族>.XXXXXX"`，**不再有任何 `mkdir -p "$WORKROOT"`** |
| 4 | `kill -0` 对其它用户 pid 的权限（锁诊断只读时用） | §5.5 提示信息 | MSYS 单用户，构造不出跨用户 pid；Linux 上 `kill -0 <他人pid>` 返回 EPERM（非 0），与「已退出」同码 | **改为不用于判定**：锁诊断只读 pid 文件并打印 `pid` + 目录，`kill -0` 非 0 时只提示「可能已退出或无权限」，不阻塞、不改退出码 |
| 5 | `pwd -P` 对含空格路径的输出未被截断 | A6 相关 | `cd ".probe dir.954/sub" && pwd -P` → `/c/code/.../tests/.probe dir.954/sub`，空格完整保留、无截断、无引号污染 | 确认（MSYS）。Linux 侧随 A6 首跑确认，用例断言一律加双引号 |
| 6 | `.evidence` 与 `.tmp` 是否需要忽略 | git 噪音 | `phase2/tests/` 下无 `.gitignore`；`git check-ignore phase2/tests/.tmp/x` 与 `.../.evidence/x` 均 `rc=1`（未忽略）；仓库根 `.gitignore` 只覆盖 `*.log`、`**/data/`，失败保留的**源码副本**会显示为未跟踪 | **已决策：方案 A**（复审确定）；内容设计见 §14，**已于 2026-12-28 创建** |
| 7 | 不带 `-f` 的 `readlink` 能读到链接目标，且输出**以换行结尾** | §6.5 链接目标比对 | `command -v readlink` → `/usr/bin/readlink`；对 `node_modules` 下 pnpm 链接：`readlink -- <link> > f` → `rc=0`、`wc -l` = **1**、`od -c` 末字节为 `\n`；`cmp -s` 同内容=0 / 差一字节=1 | 确认（MSYS，2026-12-27 复测）。**这直接否定了 v2.6 的 `wc -l -ne 0` 判据**：正常目标必然是 1 行，所以改用「≥2 行才拒」（A65/A63）。链接目标比较在 Linux 上另需一次真机 PASS |

### 12.1 第 6 项：已按方案 A 定稿

| 项 | 决定 |
|---|---|
| 做法 | 新增 `phase2/tests/.gitignore`（**已于 2026-12-28 创建**） |
| 理由 | 改动范围严格限定在 `phase2/tests/`，不把测试设计扩散到 `output/ops-monitoring-plan/.gitignore` |
| 内容 | 见 §14（3 条规则，逐条给出理由与创建后的验证命令） |
| 否决项 | 方案 B（改仓库根 `.gitignore`）——越出改动范围 |

### 12.2 符号链接相关项的验证限制

本机 `ln -s` 直接失败（`Operation not permitted`），这是 MSYS 的既有限制，也是 `manifest`/`tar-safety` 两组在 MSYS 上 `SKIP` 的原因（Linux 实机已转 `PASS`）。因此：

- §6.5 第 3 张清单（链接路径）与逐链接字节比对（`readlink` 原始输出 `cmp`）及 A4/A7/A33/A57/A63 的「符号链接指向」断言，**只能在 Linux 上取得真阳性证据**，本机最多得到 `SKIP`。
- 实施后的验收必须在 Linux 上补跑一遍，且反证（注释 `-L`、绕过 `normalize_root`、注释 `readlink` 比较）也必须在 Linux 上做，否则 A4/A7/A33 的「能 FAIL」无法证明。

## 13. 细节决议（第三轮 4 项 + 第四轮 2 项 + 第五轮 3 项 + 第六轮 7 项 + 第七轮 5 项，共 19 项 = 16 项保留 + 第 17～19 项）

| # | 事项 | 决定 | 理由 |
|---|---|---|---|
| 1 | 锁用 `mkdir` + `pid` 文件（不用 `flock`） | **采纳** | 原子、零依赖，且 `flock` 在测试里被桩替换过（`lib/test-helpers.sh:287-288`） |
| 2 | 锁冲突返回 31，直接让套件失败 | **采纳**（并新增 32 区分 pid 写失败，见 §5.5） | 宁可不跑，也不并发互删 |
| 3 | A27 用「函数级测试 `write_meta`」覆盖 meta 写失败，而非整链构造 | **采纳**（`write_meta` 已在 §6.4.1 正式定义） | 目录名不可预知，整链构造不可靠 |
| 4 | 为「pid 写失败」保留唯一函数级注入点 `workroot_lock_pid_path` | **采纳**（对应复审 P1-03 方案 A） | 正常路径不接受任何 override；只有 A32 在子 shell 里覆盖，避免用只读目录/`chmod` 这类 root 下失效的手法 |
| 5 | 启动清理逻辑从 `run-tests.sh` 移入 `lib/workroot.sh`（`workroot_cleanup_leftovers`） | **采纳**（第四轮 P1-02 的可测性前置） | 套件退出不再清理后，A39/A43 必须在**不启动整套七组**的前提下跨进程验证启动清理；若留在 `run-tests.sh`，测试只能复制一份逻辑去测复制品。函数要求持锁（31），与调用时序一致 |
| 6 | 为「标记写失败」保留唯一函数级注入点 `owned_dir_marker_tmp` | **采纳**（v2.4 P1-01 主证的可测性前置） | 临时名改为 `mktemp` 随机后，A35 原「占位 `.tmp.<pid>`」手法失效；注入点与 `workroot_lock_pid_path` 同规格，生产路径永远走 `mktemp` |
| 7 | 跨轮次删除改为「标记状态 + 工作根账本」双凭据，撤销在账本层 | **采纳**（第五轮 P1-01/P1-03） | 撤销不依赖被删目录可写；目录标记只表达意图，账本是可撤销、可 prune 的外部凭据（§5.6） |
| 8 | 第 5 张证据清单改为全量普通文件 SHA-256 | **采纳**（第五轮 P1-04 方案 A） | 只比两个关键文件无法支撑「整个工作区完整」；全量清单同时消除 `cut` 失败点（P2-01） |
| 9 | `set -e` 兼容写成全局硬约束（I17），并新增 A51 专门验证 | **采纳**（第五轮 P1-02） | 单点修补容易漏；把它提升为不变量后，任何新增调用点都必须按同一写法 |
| 10 | 撤销失败按 2×2 矩阵处理，两份都失败时只报 `[严重]` + 人工命令 | **采纳**（第六轮 P1-03） | 「无法证明安全」不能描述成「已保护」；同时不新增协议层（如 claimed 文件），避免架构继续变厚 |
| 11 | 三个入口共用一个退出码映射 `workroot_exit_code_map`，独立脚本尾部统一为 `workroot_script_exit` | **采纳**（第六轮 P1-04） | 各写一份必然漂移；A59 另加静态断言，要求 trap 里只出现该函数 |
| 12 | 证据完整性定义收窄为「内容级四类」，换行路径/换行链接目标/特殊文件一律判 20 | **采纳**（第六轮 P2-01/P2-02，决策 B） | 不做 NUL 改造（`sort -z` 是 GNU 扩展，且 `cp`/`sha256sum` 两端仍有同类歧义）；「检测即拒绝」可一条 `find` 验证，且不可能产出假阳 |
| 13 | 证据保留失败时也打印 `dst` | **采纳**（第六轮 P2-03） | 半成品证据没有 `meta.txt`，若连路径都不给，人工无从判断与清理 |
| 14 | 解锁改为「只删 pid + `rmdir`」，锁目录非空即拒绝 | **采纳**（第六轮 P2-06） | 最小删除原则；`rmdir` 的「非空即失败」本身就是保险，代价只是多一次 31 |
| 15 | 既有标记目录不得经 `owned_dir_register` 取得 inproc 删除权 | **采纳**（第六轮 P2-07） | 否则「先 register 再 inproc 删」成了绕过 `crossrun` 双凭据的后门 |
| 16 | 跨轮次回滚用 `mark_active <dir> crossrun` 的独立授权 | **采纳**（第六轮 P2-05） | 启动清理进程没有旧目录登记；inproc 判会让回滚永远失败，`[告警]` 变成常态噪音 |
| 17 | 链接目标改为「逐条字节比对」，删掉 `list_make`/`list_append` 与 `->` 拼接 | **采纳**（第七轮 P1-01/P1-02） | `readlink` 必然补一个换行，`wc -l` 只能是 1 或 ≥2；字节比对既不依赖分隔符也不会误判，函数还少两个 |
| 18 | 账本增加 `B`（busy）记录并在删除前预提交，换取 fail-closed | **采纳**（第七轮 P1-03） | 撤销失败时只要 `B` 还在就不可能被下轮删；代价是删除中途强杀不再自动续删。比新增独立「claimed 文件」更省，复用同一个账本与同一次重写 |
| 19 | 锁按「协作式互斥」定界，不做亲子链校验 | **采纳**（第七轮 P1-04） | `ps`/`pstree`/`/proc` 不在依赖白名单，`kill -0` 无法区分 EPERM 与已退出；如实声明比假装有校验更安全 |

## 14. 附录：`phase2/tests/.gitignore` 内容设计（已创建）

2026-12-28 已按下方内容创建 `phase2/tests/.gitignore`，并执行本节末尾的两条验证命令（`check-ignore` 三条规则全部命中；`git status --porcelain -- phase2/tests` 只剩源码改动与两个新增文件，不再出现 `.tmp/`、`.evidence/`）。

```gitignore
/.tmp/
/.evidence/
/.tar-test.*/
```

| 规则 | 覆盖对象 | 理由 |
|---|---|---|
| `/.tmp/` | 默认工作根（`workroot_default` 返回的 `<tests>/.tmp`）与其中所有运行产物 | 失败保留的现场含 `deploy/` 源码副本，若不忽略会以未跟踪文件刷屏 `git status` |
| `/.evidence/` | 跨轮次保留的证据目录（`EVIDENCE_ROOT`） | 同上；它是长期存在目录，只能靠忽略规则压噪 |
| `/.tar-test.*/` | `test-tar-safety.sh` 的独立临时目录（`mktemp -d`，目录形态；兼容旧版遗留） | 旧版会把 `.tar-test.*` 建在仓库内，残留在切换版本时会短暂出现 |

- 三条规则都以 `/` 开头，只作用于 `phase2/tests/` 直属子目录，**不会**误忽略测试源码、`lib/`、`baseline-phase1/` 或任何 `.sh`。
- `PHASE2_TEST_WORKROOT` 指到仓库内的自定义位置**不在**忽略范围（避免隐式规则）；这种情况由运维自行处理。
- 创建文件后的验证方式（实施时执行，本轮不执行）：

```
git -C output/ops-monitoring-plan check-ignore -v phase2/tests/.tmp/x phase2/tests/.evidence/x phase2/tests/.tar-test.x/x
git -C output/ops-monitoring-plan status --porcelain -- phase2/tests   # 只应看到源码改动，无 .tmp/.evidence
```


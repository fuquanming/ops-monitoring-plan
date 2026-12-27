# Phase 1：Exporter Framework 抽取进度

- 日期：2026-12-26
- 状态：**IN PROGRESS（抽取已启动；未完成验收）**
- 契约：`contracts/exporter-framework-contract-v1.0.md`（FROZEN v1.0）
- 来源：上传 `phase1.zip`；只读解压到独立工作目录。

## 已完成

1. 建立独立目录 `phase2/modules/exporter-framework/` 与 `phase2/lib/`。
2. 抽取入口、common 五个脚本、Redis 模块及模板；四个公共库逐字节复制，详见 `source-copy-integrity.md`；文件级映射见 `extraction-map.md`。
3. 入口按自身物理路径定位 `phase2/lib`；不依赖 CWD 或外部 `COMMON_DIR`。
4. 增加模块必需文件/函数 fail-fast 与模块元数据边界校验；`module_uninstall_extra` 改为存在性守卫。
5. 增加 `P1_SYSTEMD_UNIT_DIR` / `P1_TMP_DIR` 校验和 fixture 内隔离；生产默认值保持 `/etc/systemd/system` 与 `/tmp`。
6. 增加 install/uninstall 的 INT/TERM/HUP 回滚处理与回滚不完整 exit 3。
7. 增加卸载前全局混合 Manifest 校验：11 种类型、根目录记录、其他模块记录忽略且不删除、精确删除授权。
8. 在线归档改为结构化解析最终 PAX/GNU 成员名；拒绝路径穿越、重复成员、链接和特殊文件，只提取目标二进制。
9. 恢复并复跑 Phase 1 原始回归测试：**4/4 用例、82/82 断言 PASS**，记录见 `phase1-baseline-rerun.md`；可复跑副本位于 `tests/baseline-phase1/`。
10. 对新抽取模块运行对应 28 项测试：**28/28 PASS**，已纳入 `tests/run-tests.sh`。前 26 项对应安装/verify/失败回滚/卸载行为；原用例最后 2 项针对旧平台 `uninstall-core`，本模块不拥有该顶层组件，因此映射为新模块自身 Manifest 用户白名单允许/拒绝测试。该映射不是旧 `uninstall-core` 的完全等价 parity。
11. 修复新抽取代码中重复定义的 `uninstall_rollback_on_exit`：旧的后置定义会覆盖具备错误检测/exit 3 的版本，并用 `|| true` 吞掉恢复失败；现只保留统一的错误可见处理函数。
12. 新增失败注入：install 回滚删除失败、uninstall 回滚 daemon-reload 失败，两条路径均验证 exit 3、审计事件与备份保留；uninstall 同时验证文件/Manifest/原 active 服务恢复，10/10 PASS。
13. 当前 `bash tests/run-tests.sh`：9 个测试组全部通过，包含 Bash 语法、CWD 独立性、dry-run 隔离、混合 Manifest 卸载、损坏 Manifest fail-closed、模块函数 fail-fast、tar 安全、Exporter 28 项测试、回滚失败 exit 3。

## 未完成 / 阻断 Phase 1 验收

1. 尚未完成 INT/TERM/HUP 三种信号的端到端测试及只回滚一次断言。
2. 尚未完成全部 Manifest 负向 fixture（根记录缺失/重复/路径异常、symlink 逃逸、file 等于根等）。
3. 原 28 项中最后 2 项旧平台 `uninstall-core` 白名单断言尚未在 Phase 2 平台层做等价验证；当前只验证 Exporter 模块自己的白名单逻辑。
4. 尚未完成全部 13 节契约验收项和独立代码审计。
5. Windows Git Bash 的 symlink/`-x` 适配尚未执行；当前实际结果来自 Linux fixture 环境。
6. 9443 mTLS / Prometheus 实际抓取仍是现场验证项，不属于本轮隔离代码测试。

## 安全边界

- 未修改 `phase1/` 或 `phase1.zip`；测试基线对 phase1 只读。
- 未执行真实 useradd/groupadd/systemctl、未部署、未切生产入口。
- 所有写操作都在临时 fixture；系统命令使用 stub。
- 当前结果仅证明已执行的隔离测试通过，不代表生产可用或 Phase 1 GO。

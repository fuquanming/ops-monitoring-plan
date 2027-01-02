# exporter-framework 33 项失败根因与复测报告

- 仓库：`fuquanming/ops-monitoring-plan`
- 分支：`work/m3-3-wave0-a12-resources`
- 旧失败基线：`9dfea353ae907d3a51f1807c4afc695592935194`
- CI 修复提交：`4e46c0c85bd329cfa6bc4be3f79ecf17926b84bd`
- 旧运行：`53300977268`
- 复测运行：`53302321437`（job `165070717298`）
- 复测环境：GitHub Actions / Ubuntu 24.04 / Bash 5.2.21

## 1. 结论

旧运行中的 33 项 exporter-framework 失败由测试执行身份错误触发，不是 33 个独立产品代码缺陷。测试组需要在隔离 fixture 内真实执行账户属主、权限和 `chown` 操作；旧 workflow 却以普通 `ubuntu` 用户直接执行整个测试组，最早的 node_exporter 安装夹具失败并自动回滚，后续依赖已安装 unit、config、目录或账户状态的测试随之级联失败。

## 2. 证据链

旧 run `53300977268`：
- Bash 语法检查 4 项通过。
- R-123～R-125 独立测试步骤通过。
- exporter-framework 报告 `PASS=133 FAIL=33 SKIP=0`。
- 首批失败包括 N-T4 安装/verify/卸载生命周期、N-T4b 共享身份卸载、N-T5 版本校验、N-T10/N-T27/N-T41 幂等重入，以及 N-T13/N-T14 的 textfile 目录权限场景。
- 多项后续用例出现 unit 不存在、安装返回 1、verify 返回 1；N-T25/N-T26/N-T34 的卸载侧夹具也因前置安装失败而不可信。N-T51、N-T58～N-T75 继续出现同类安装失败连锁。
- 失败输出同时出现安装回滚删除新建用户/组、systemctl daemon-reload 等日志，符合“安装阶段因权限/属主操作失败 → 自动回滚 → 后续用例缺少前置产物”的链路。

## 3. 最小修复

修复仅调整 workflow 的执行方式：
- `tests/run-tests.sh` 原有 `PHASE2_TEST_EXPORTER_AS_ROOT=1` 分支负责把 exporter-framework 这一组单独交给 `sudo --preserve-env=PHASE2_TEST_WORKROOT`。
- workflow 改为以普通用户运行完整套件，同时设置 `PHASE2_TEST_EXPORTER_AS_ROOT=1`。
- 不把整套测试提权；不伪造 `chown`；不修改断言；不修改 exporter-framework 产品代码。

## 4. 复测结果

复测 run `53302321437` / job `165070717298`：
```
[RESULT] 03-exporter-framework：PASS=163 FAIL=0 SKIP=1
[测试组通过] exporter-framework（N-T1…N-T75 + 平台用例；仅此组提权）
```

唯一 SKIP：
- D-15④：`uid=unknown` 的 DAC 权限覆盖/模拟场景无法取证。SKIP 保留，不计 PASS。

因此，旧 33 项失败的根因闭环状态为：**CI 执行身份已修正；exporter-framework 复测 0 FAIL；产品代码零改动。**

## 5. 全套回归的边界

同一复测 run 的完整 `tests/run-tests.sh` 仍有其他组失败：
- `resource-docker-types`
- `rollback-failures`
- `ledger`
- `docker-adapter`

这些不属于 exporter-framework 33 项根因，本报告不对其扩大整改，也不宣称全套测试通过。波次 0 单测的独立步骤通过与完整套件中的组失败必须分别记账。

## 6. 审计

本轮核查分为三项：
1. 根因链：从 workflow 的执行身份，到首个安装夹具失败、回滚日志、后续缺失产物和级联断言。
2. 最小差异：复核修复提交仅改 workflow 调用，将提权限制在 exporter-framework 测试组。
3. 复测日志：复核 Ubuntu/Bash 版本、PASS/FAIL/SKIP、唯一 SKIP 原因及其他测试组失败状态。

上述为同一执行者完成的三项复核，**不冒称第二个独立审计主体**。独立第二主体的审计意见尚未取得；在 C 批代码提交前必须补齐该意见，不得以自审代替。

## 7. 授权与后续边界

用户已明确授权在本分支继续实施 M3-3-C、D、E，按 C→D→E 顺序和各自出口门禁推进：
- C：`deploy/lib/resource-exec.sh` 及对应独立测试；A-11 必须先裁定。若方案必须修改冻结的 `ledger.sh`，先单列最小改动并重开审计。
- D：`deploy/modules/monitor/stack/**` 及对应测试；D-4/D-9/D-10 必须取得真实可复核证据，禁止猜测。
- E：栈测试、注册表/入口启用及 R-25/R-39/R-45/R-46 指定修订。
- F、生产部署、真实生产 Docker 操作、phase1 修改、master 合并均未授权。

本报告不构成 C/D/E 的验收结果，也不构成生产变更许可。

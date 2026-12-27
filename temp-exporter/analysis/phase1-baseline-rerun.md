# Phase 1 原始回归基线复跑记录

- 日期：2026-12-26
- 被测对象：上传的 `phase1.zip` 解压副本（只读）；路径 `/mnt/data/phase1-baseline-source/phase1`
- 测试来源：本轮上传 `phase2(2).zip` 中 `phase2/tests/`
- 结果：**4/4 用例通过，82/82 断言通过**。

| 用例 | 断言数 | 结果 |
|---|---:|---|
| 01-render-config | 35 | PASS |
| 02-middleware-add | 12 | PASS |
| 03-exporter-framework | 28 | PASS |
| 04-uninstall-clean-batch | 7 | PASS |
| **合计** | **82** | **4/4 PASS** |

## 测试夹具修正

原始 `03-exporter-framework.sh` 在 Linux 支持真实 symlink 的环境中，无条件把 `P1_SYSTEMD_UNIT_DIR` 改到 `$P1_ROOT/systemd-anchor`，但初始 fixture 未创建该目录；导致 `ln -s` 失败，随后触发安装回滚并造成多个连锁断言失败。

本次只在保存到 `tests/baseline-phase1/cases/03-exporter-framework.sh` 的测试副本中补建 `$ROOT/systemd-anchor` 与 `$ROOT_FAIL/systemd-anchor`。不修改被测 `phase1/` 源码，不改变断言意图。修正后 28/28 PASS。

## 解释边界

- 测试脚本使用 systemctl、curl、ss、stat、用户/组管理等 stub；只证明隔离 fixture 下的脚本行为。
- 不能据此证明真实 systemd、真实 Unix 权限/用户、OpenResty、Prometheus、9443 mTLS 或生产网络链路通过。
- 82/82 是 Phase 1 行为基线，不等同于 Phase 2 模块 parity。

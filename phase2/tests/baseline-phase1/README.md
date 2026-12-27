# Phase 1 原始回归基线（只读）

本目录保存上传 `phase2(2).zip` 中的四个原始用例及 helper，用于验证旧 `phase1/` 行为基线。它不是 Phase 2 新模块的测试入口。

## 运行

在仓库中 `phase1/` 与 `phase2/` 为同级目录时：

```bash
bash phase2/tests/baseline-phase1/run-regression.sh
```

如 Phase 1 源码位于其他位置：

```bash
PHASE1_DIR=/absolute/path/to/phase1 bash phase2/tests/baseline-phase1/run-regression.sh
```

所有写入都在 `tests/baseline-phase1/.tmp/` 下的临时副本/桩环境。不会修改 `phase1/`。

## 证据与适配

- 原始 README 记录 4 个用例、82 项断言；本次实际运行结果见 `../../../temp-exporter/analysis/phase1-baseline-rerun.md`。
- `03-exporter-framework.sh` 仅补充创建测试用 `systemd-anchor` 目录，解决 Linux 支持真实 symlink 时测试 fixture 未建目录的问题；不改变被测脚本和断言。
- 测试使用 stat/systemctl/curl/user 管理等桩；不代表真实 systemd、权限、OpenResty 或 Prometheus 实机验收。

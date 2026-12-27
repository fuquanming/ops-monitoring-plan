# 沙箱测试结果

测试对象：本交付包的 Python 审计器、SHA-256 基线检查器，以及用户上传的 `phase1.zip` 解压副本。

| 检查项 | 结果 | 说明 |
|---|---|---|
| Python 单元测试 | PASS | 19 项全部通过（含 docs/temp 默认排除测试） |
| Python 编译检查 | PASS | `src/*.py`、`tests/*.py` 通过 `py_compile` |
| phase1 Bash 语法 | PASS | 35 个 Shell 文件全部通过 `bash -n` |
| phase1 文件快照 | PASS | 排除 `docs/temp/` 后 96 个文件与初始 SHA-256 基线一致（当前 phase1 实际 113 文件，多出的 17 个全部在 `docs/temp/`） |
| 静态 source 依赖 | 已生成 | 识别 73 条可解析引用，7 条动态/未解析引用 |
| eval 线索 | 已识别 | `jvm-batch-add.sh:285` |

## 重要边界

- `bash -n` 只证明语法检查通过，不代表脚本功能正确。
- 本次没有执行 phase1 的安装、卸载、配置变更或服务操作脚本。
- 尚未建立真实系统级安装/升级/卸载/回滚集成测试；不能宣称 phase1 业务回归测试通过。
- 当前沙箱没有安装 ShellCheck，因此没有 ShellCheck 结果。

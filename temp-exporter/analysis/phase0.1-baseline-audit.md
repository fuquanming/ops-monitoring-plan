# Phase 0.1 基线独立复核报告

> 复核时间：2026-12-26（本地 Windows Git Bash，非 root，无 Docker/systemd/OpenResty）
> 范围：96 文件 SHA-256 基线、19 项审计工具单测、4 个回归用例/82 项断言、`docs/temp/` 默认排除逻辑。
> 方式：只读/临时目录；未修改 `phase1/`、未部署、未切生产。

## 1. 复核命令与结果

### 1.1 phase1 文件哈希基线（排除 `docs/temp/`）

命令：

```bash
cd output/ops-monitoring-plan/phase1-dependency-audit
py -3 src/check_baseline.py --source ../phase1 --baseline baseline/phase1-baseline.json
```

结果：**PASS**

```json
{
  "status": "PASS",
  "baseline_file_count": 96,
  "current_file_count": 96,
  "excluded_prefixes": ["docs/temp/"],
  "added": [],
  "removed": [],
  "changed": []
}
```

补充核对：
- 当前 `phase1/` 实际 113 个文件；其中 `docs/temp/` 17 个文件，排除后正好 96 个，与基线一致；
- 基线 96 个文件中 **0 删除、0 内容变化**；
- 额外复核（Node 哈希对比）确认新增 17 个全部在 `docs/temp/`，无代码/脚本/配置新增。

### 1.2 审计工具单测

命令：

```bash
py -3 -m unittest discover -s tests -v
```

结果：**Ran 19 tests ... OK**（19/19 PASS，含 `docs/temp` 默认排除与自定义排除前缀用例）。

### 1.3 Phase 2 回归测试（phase1 当前行为）

命令：

```bash
cd output/ops-monitoring-plan/phase2
bash tests/run-regression.sh
```

结果：**4/4 用例通过，82 项断言 PASS，0 FAIL**

| 用例 | 断言 | 结果 |
|---|---:|---|
| `01-render-config` | 35 | PASS |
| `02-middleware-add` | 12 | PASS |
| `03-exporter-framework` | 28 | PASS |
| `04-uninstall-clean-batch` | 7 | PASS |
| **合计** | **82** | **4/4 PASS** |

### 1.4 `docs/temp/` 排除逻辑边界复核

对 `check_baseline.is_excluded` 与 `phase1_audit.is_excluded` 做边界用例核对：

| 路径 | 期望排除 | check_baseline | phase1_audit | 结果 |
|---|---|---|---|---|
| `docs/temp/a.md` | 是 | True | True | PASS |
| `docs/temp/sub/b.txt` | 是 | True | True | PASS |
| `docs/temp2/a.md` | 否 | False | False | PASS |
| `docs/other/temp/a.md` | 否 | False | False | PASS |
| `docs/10-阶段二-JVM监控.md` | 否 | False | False | PASS |

补充：
- `audit-output/phase1-audit.json` 中 `docs/temp` 出现次数：**0**；
- 重新生成的审计报告：96 文件、35 Shell、6035 行、126 函数、`bash -n PASS=35`、`eval` 仅 `jvm-batch-add.sh:285`、未解析动态 source 7 条；
- `check_baseline.py` 的 `is_excluded(rel, excluded_prefixes)` 需显式传入前缀（CLI 已默认传 `DEFAULT_EXCLUDED_PREFIXES`）；`phase1_audit.is_excluded` 带默认值；两者行为一致，不影响使用。

## 2. 独立复核结论

- **Phase 0.1 基线证据通过**：96 文件哈希、19 项工具测试、4 用例/82 断言、`docs/temp/` 排除边界均无遗漏；
- **未发现 `docs/temp/` 排除导致代码/配置被误排除或漏检**；
- 限制：本地为桩环境（无真实 systemd/OpenResty/Prometheus/Grafana/生产网络）；真实 Linux/生产验收仍由 `phase1` 验收用例覆盖；
- 证据文件：
  - `phase1-dependency-audit/TEST-RESULTS.md`
  - `phase1-dependency-audit/audit-output/phase1-audit.{json,md}`
  - `phase2/tests/` 与运行输出（4/4、82 PASS）

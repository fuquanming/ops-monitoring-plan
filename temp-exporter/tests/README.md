# Phase 2 回归测试基线

> 作用：在重构/抽取模块前，用只读方式锁定 `phase1/` 当前已实现行为，后续 `phase2/` 模块必须跑通同一套基线。
> 原则：**不修改 `phase1/`、不依赖 root/systemd/OpenResty/Docker/生产环境**；所有写入只发生在临时副本/临时目录，测试结束自动清理。

## 1. 如何运行

```bash
cd output/ops-monitoring-plan/phase2
bash tests/run-regression.sh              # 跑全部用例
bash tests/run-regression.sh 01 03        # 只跑名称含 01/03 的用例
```

- 依赖：bash、sed、awk、grep、sha256sum、mktemp（Linux 或 Windows Git Bash 均可）；
- 可选：设置 `PHASE1_DIR=/path/to/phase1` 指向待测 phase1（默认 `../phase1`）；
- 不需要 root：测试副本会禁用 root 检查；不写 `/etc/systemd/system`、不写 `/opt/monitoring`。

## 2. 目录结构

```text
phase2/tests/
├── README.md
├── run-regression.sh          # 入口：选择用例、汇总结果、失败返回非 0
├── lib/test-helpers.sh        # 断言/临时目录/桩命令/测试副本准备（含清晰注释）
└── cases/
    ├── 01-render-config.sh    # 清单校验、targets/规则/路由、禁用旧行 health_path
    ├── 02-middleware-add.sh   # 四类 dry-run、Nacos 写入/apply、候选冲突不写
    ├── 03-exporter-framework.sh # Exporter 安装/verify/回滚/卸载/白名单
    └── 04-uninstall-clean-batch.sh # 卸载拒绝、clean dry-run 契约、jvm-batch 基础 dry-run
```

## 3. 用例覆盖与断言数（最近一次本地运行）

最近一次运行环境：Windows Git Bash（非 root，无 Docker/systemd/OpenResty）；结果：

| 用例 | 断言数 | 结果 | 覆盖内容 |
|---|---:|---|---|
| `01-render-config` | 35 | PASS | 合法 4 组件（Nacos/RabbitMQ/Redis/xxl-job）dry-run；9 类非法标签/路由/health_path 拒绝；monitor apply 生成 `targets/middleware.json`/`middleware-health.json`、`prometheus.yml` middleware-health job、受管 `rules/middleware.yml`；server2 路由含/不含健康 location；禁用旧行不污染启用行 health_path |
| `02-middleware-add` | 12 | PASS | Nacos/RabbitMQ/Redis Exporter 类 dry-run；Nacos 实际写入（桩环境）生成清单行/备份/targets；route 冲突候选预校验失败且清单哈希不变 |
| `03-exporter-framework` | 28 | PASS | `list`；离线 `--bin` 安装（runtime/secrets 600/unit/manifest/evidence）；`verify` 要求 `redis_up=1`；非受管同名锚点 fail-closed；`redis_up=0` 拒绝；curl 500 模拟失败自动回滚（文件/manifest/用户组/备份/审计）；`uninstall` 清理+备份；`uninstall-core` 白名单允许 `redis_exporter`、拒绝未知 `evil_exporter` |
| `04-uninstall-clean-batch` | 7 | PASS | 未安装/已卸载再次 uninstall 拒绝；`clean.sh` 临时前缀契约与 dry-run 不删除；`jvm-batch-add` 基础 YAML dry-run 生成 `jvm-add` 命令 |
| **合计** | **82** | **4/4 PASS** | 最近一次全量运行约 178 秒（Windows Git Bash） |

> 断言结果以实际运行输出为准；本次运行：`回归测试全部通过：4/4 个用例`，各用例 `FAIL=0`。

## 4. 测试适配说明（只发生在临时副本）

- Windows Git Bash 不支持真实 symlink/chmod/-x：`test-helpers.sh` 仅在临时副本中把 systemd 锚点改为普通文件、把 `-x` 检查改为 `-f`，并用 `stat` 桩返回 `600`/`root:root`；**不修改 `phase1/` 源文件**；
- systemd/curl/ss/id/getent/useradd/groupadd 等全部用桩命令，状态由临时 `STUB_STATE` 控制；
- 临时工作目录放在 `phase2/tests/.tmp/`，退出时清理（避免 `/tmp` 被 phase1 `normalize_root` 拒绝）；
- 真实 Linux 的 systemd/useradd/chmod/symlink/OpenResty/Prometheus/Grafana 行为仍需实机验收，本测试不替代实机验收。

## 5. 未覆盖/不在本基线内

- 真实 systemd 服务、OpenResty `openresty -t`/reload、Prometheus SIGHUP/规则 API、Grafana 渲染、Docker compose；
- 生产实机网络/9443 mTLS/证书链路（由 `phase1` 验收用例 FT-43～FT-54 覆盖）；
- 已知缺口/债务（见 `../analysis/known-issues-and-gaps.md`）未当作期望行为固化；修复时补充用例。

## 6. 后续新增用例约定

1. 新用例放 `cases/NN-名称.sh`，以 `source "$SCRIPT_DIR/../lib/test-helpers.sh"` 开头，结尾调用 `finish_case "NN-名称"`；
2. 只用 `assert_*`/`pass`/`fail` 输出，不直接修改 `phase1/`；
3. 涉及写操作时复制 `phase1/` 到临时副本并说明测试适配；保留清晰中文注释，保证非专业同事可读；
4. 重构抽取某模块前，先确保对应用例在 `phase1` 与 `phase2` 新模块上均通过（parity）。

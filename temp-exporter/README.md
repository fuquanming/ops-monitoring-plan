# Exporter Framework — temp-exporter

本目录是 `phase2` 非 Git 重构工作的迁移目录。旧 `phase1/` 保持只读；本目录不切换生产入口、不直接部署生产。

## 部署方式（单文件夹）

只复制 **`temp-exporter/deploy/`** 到目标机（文档、分析、契约、测试不在 `deploy/` 内，不随部署复制）：

```bash
# 目标机（复制 deploy 文件夹后）
sudo bash deploy/install-exporter.sh list
sudo bash deploy/install-exporter.sh install redis [--bin <离线二进制>] [--root /opt/monitoring]
sudo bash deploy/install-exporter.sh verify redis [--root /opt/monitoring]
sudo bash deploy/install-exporter.sh uninstall redis [--root /opt/monitoring]
```

`deploy/` 内部自带 `lib/` 与 `modules/exporter-framework/`，入口按自身物理路径定位公共库，不依赖当前目录、`phase1/` 或 `phase2/`。
`--root` 不是安全沙箱；非默认 root 演练必须同时把 `P1_SYSTEMD_UNIT_DIR`、`P1_TMP_DIR` 隔离到 fixture 内；生产默认保持 `/etc/systemd/system`、`/tmp`。

## 当前状态

- Phase 0.3：FROZEN v1.0（r4，2026-12-26，见 `analysis/phase0.3-freeze-record.md`）。
- Phase 1：IN PROGRESS；原始基线 82/82 PASS，新模块 Exporter 28/28 PASS，回滚失败注入 10/10 PASS；完整安全验收尚未完成。
- 生产部署：NO-GO / 未授权。
- 采集拓扑：9443 mTLS 实际抓取仍待现场验证。
- 在线安装依赖目标机 `python3`（结构化 tar 安全解析）；离线 `--bin` 不依赖 `python3`。

## 目录

```text
temp-exporter/
├── deploy/                          # 唯一复制到目标机的部署文件夹（仅代码）
│   ├── install-exporter.sh          # 顶层入口（转发到 modules/exporter-framework/install-exporter.sh）
│   ├── lib/{paths,lib,manifest,evidence}.sh
│   └── modules/exporter-framework/  # 入口 + exporters/common + exporters/redis
├── analysis/                        # 只读分析、冻结记录、进度、回滚审计
├── contracts/                       # 冻结契约、模块生命周期、安全不变量
├── tests/                           # 回归/隔离测试（不随部署复制）
└── README.md
```

## 测试

```bash
cd temp-exporter
bash tests/run-tests.sh                                  # 新模块测试（9 组）
bash tests/baseline-phase1/run-regression.sh             # phase1 原始 82 项基线（只读）
```

`tests/baseline-phase1/` 保存原始 phase1 用例（只读调用 `../phase1`）；`tests/run-tests.sh` 测试 `deploy/` 内新模块，路径已适配新目录结构。

## 变更控制

- 不修改 `phase1/`。
- 不在 Phase 1 修复 E02–E07 或夹带新功能。
- 信号中断、完整 Manifest 负向测试、旧平台卸载白名单映射、独立审计通过前，不得切生产或部署。

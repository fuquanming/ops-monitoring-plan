# Exporter Framework 抽取映射

| phase1 来源 | phase2 目标 | 当前状态 |
|---|---|---|
| `phase1/deploy/install/install-exporter.sh` | `modules/exporter-framework/install-exporter.sh` | 按契约调整 |
| `phase1/deploy/install/exporters/common/preflight.sh` | `modules/exporter-framework/exporters/common/preflight.sh` | 按契约调整 |
| `phase1/deploy/install/exporters/common/artifact.sh` | `modules/exporter-framework/exporters/common/artifact.sh` | 按契约调整 |
| `phase1/deploy/install/exporters/common/backup.sh` | `modules/exporter-framework/exporters/common/backup.sh` | 逐字节一致 |
| `phase1/deploy/install/exporters/common/security.sh` | `modules/exporter-framework/exporters/common/security.sh` | 逐字节一致 |
| `phase1/deploy/install/exporters/common/systemd.sh` | `modules/exporter-framework/exporters/common/systemd.sh` | 逐字节一致 |
| `phase1/deploy/install/exporters/redis/module.conf` | `modules/exporter-framework/exporters/redis/module.conf` | 逐字节一致 |
| `phase1/deploy/install/exporters/redis/install.sh` | `modules/exporter-framework/exporters/redis/install.sh` | 逐字节一致 |
| `phase1/deploy/install/exporters/redis/verify.sh` | `modules/exporter-framework/exporters/redis/verify.sh` | 逐字节一致 |
| `phase1/deploy/install/exporters/redis/uninstall.sh` | `modules/exporter-framework/exporters/redis/uninstall.sh` | 逐字节一致 |
| `phase1/deploy/install/exporters/redis/redis_exporter.env.tpl` | `modules/exporter-framework/exporters/redis/redis_exporter.env.tpl` | 逐字节一致 |
| `phase1/deploy/install/exporters/redis/redis_exporter.service.tpl` | `modules/exporter-framework/exporters/redis/redis_exporter.service.tpl` | 逐字节一致 |

## 修改文件范围

- `install-exporter.sh`：COMMON_DIR 定位、模块 fail-fast、模块变量校验、路径覆盖、Manifest 卸载校验、信号回滚与 exit 3、可选卸载钩子守卫。
- `exporters/common/preflight.sh`：在线归档解析依赖由 `tar` 改为 `python3`。
- `exporters/common/artifact.sh`：P1_TMP_DIR 隔离；结构化 tar 成员校验并只提取目标二进制。
- 其余 common 与 Redis 模块文件保持源文件字节不变。
- `phase2/lib/{paths,lib,manifest,evidence}.sh` 与 phase1 对应文件逐字节一致，详见 `source-copy-integrity.md`。

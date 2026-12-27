# Phase 0.3 冻结记录

- 日期：2026-12-26
- 契约：`contracts/exporter-framework-contract-v1.0.md`（r4）
- 状态：FROZEN v1.0
- 复核对象：当前上传的 `phase1.zip`（只读）
- 核验：Manifest 11 种类型完整；Exporter file/symlink/systemd-unit/user/group 写入语义与 r4 对齐；根目录 `dir|$P1_ROOT|` 语义与 r4 对齐；UFW/iptables/Docker/cron 字段格式与源码生成逻辑相符。
- 结论：Phase 0.3 GO，允许 Phase 1 独立抽取。
- 边界：不修改 `phase1/`；不切生产入口；不部署；9443 采集链路仍属现场待验证。
- 说明：本记录仅冻结设计契约，不代表 Phase 1 实现验收或生产 GO。

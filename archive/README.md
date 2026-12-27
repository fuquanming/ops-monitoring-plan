# archive · 阶段一审计记录

本目录只保留阶段一相关审计记录；旧项目/旧架构（docker-ip-acl、旧监控规划）文档已按阶段一清理要求删除。

| 文件 | 内容 | 状态 |
|---|---|---|
| [AUDIT-monitoring-phase1_2026-12-20.md](AUDIT-monitoring-phase1_2026-12-20.md) | 阶段一仓库实现与本地验证独立审计（残余风险、NO-GO 条件） | 仓库层面通过；生产待现场验收 |
| [AUDIT-phase1-entry_2026-12-20.md](AUDIT-phase1-entry_2026-12-20.md) | 实施入口文档首次审计（P0/P1）+ 修订后复核；后续清理又修订了入口和执行顺序 | 入口 v1.1 文档复核通过 |
| [AUDIT-doc00-phase1-overview_2026-12-21.md](AUDIT-doc00-phase1-overview_2026-12-21.md) | docs/00 独立复核审计（D-01~D-12） | D-01~D-12 已在清理轮修订（见下列清理审计） |
| [AUDIT-phase1-cleanup_2026-12-21.md](AUDIT-phase1-cleanup_2026-12-21.md) | 阶段一清理（删除/合并非阶段一文档脚本）+ 自旋复核审计 | **文档/脚本层面 PASS；生产仍 NO-GO 待 docs/07 现场验收** |
| [AUDIT-phase1-install-uninstall-firewall_2026-12-21.md](AUDIT-phase1-install-uninstall-firewall_2026-12-21.md) | 软件安装责任/缺失提示、阶段一卸载脚本、防火墙不改原系统功能 的独立复核与安全审计（含自旋修复） | **文档/脚本层面 PASS；生产仍 NO-GO 待 docs/07（含 FT-P1-31 卸载）验收** |
| [AUDIT-phase1-beginner-install-uninstall_2026-12-21.md](AUDIT-phase1-beginner-install-uninstall_2026-12-21.md) | 小白版文档（流程图+时序图）/ 傻瓜式 install.sh & uninstall.sh / 不静默处理 的独立复核与安全审计（含自旋修复） | **文档/脚本层面 PASS；生产仍 NO-GO 待 docs/07 现场验收** |

> 生产状态仍为 **NO-GO**：需按 `docs/07-阶段一验收测试计划.md` 现场验收并留档后，才能改 GO 并进入阶段二。

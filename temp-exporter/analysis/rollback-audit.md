# Exporter Framework 回滚路径复审

- 日期：2026-12-26
- 范围：`modules/exporter-framework/install-exporter.sh` 的 install/uninstall EXIT 与 signal 回滚处理，以及 `exporters/common/backup.sh` 的 install 回滚。
- 结果：发现并修复一项卸载回滚缺陷；新增失败注入 10/10 PASS。

## 发现

抽取后的 `install-exporter.sh` 曾定义两次 `uninstall_rollback_on_exit`。Bash 后定义覆盖先定义。前一个版本会调用 `uninstall_rollback`，根据恢复结果写 `failed-rolled-back` / `failed-rollback-incomplete`，回滚不完整时 exit 3。后一个版本逐项使用 `|| true`，吞掉文件、Manifest、symlink、systemd 恢复失败，并固定记录 `failed-rolled-back`，因此可能把不完整恢复误报成已回滚。

## 修复

删除后置的重复弱化实现，保留统一的错误检测版本。signal handler 与 EXIT handler 现在复用同一个 `uninstall_rollback` 恢复逻辑。

## 新增验证

`tests/test-rollback-failures.sh` 包含两条受控失败注入：

1. install 失败后，故意令回滚删除新二进制失败：验证 exit 3、`failed-rollback-incomplete`、备份保留，并确认失败目标仍在（没有伪报成功）。
2. uninstall 删除产物后，故意令 `systemctl daemon-reload` 持续失败：验证 exit 3、二进制/配置/unit/锚点与 Manifest 恢复、原 active 服务恢复、审计事件正确、备份保留。

结果：**10/10 PASS**。

## 边界

- 所有测试均在临时目录，`systemctl`/用户管理/网络命令为 stub。
- 这不替代真实 systemd 演练。
- INT/TERM/HUP 端到端测试仍未完成；不能据此宣称信号路径验收通过。

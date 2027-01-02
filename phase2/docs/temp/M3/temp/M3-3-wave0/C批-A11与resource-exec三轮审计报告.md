# M3-3-C：A-11 裁定与 resource-exec 调用链三轮审计报告

- 仓库：`fuquanming/ops-monitoring-plan`
- 分支：`work/m3-3-wave0-a12-resources`
- 本轮代码验收提交：`576263f62b62fdb9cecbfb2d9a381971b254d5c6`
- CI：GitHub Actions run `53312166840`，job `165101569021`
- 环境：Ubuntu 24.04，Bash 5.2.21
- 代码范围：`phase2/deploy/lib/resource-exec.sh`、`phase2/tests/test-resource-exec.sh`
- 裁定依据：`phase2/deploy/lib/ledger.sh` 中 A-11 专用删除出口；不在本轮修改 `ledger.sh`

## 1. 结论

**C 批核心资源执行层在隔离桩测试中通过；整套 phase2 回归仍未通过。** 本轮修复两处 teardown 预检 fail-open/漏检问题，并增加故障注入覆盖。没有触碰生产服务器、真实 Docker daemon、stack 模块、注册表或 master。

- 所有 `.sh` 语法检查：PASS。
- A-11 L-42：11 项断言全部 PASS。
- C-RX-01～06：`PASS=8 FAIL=0 SKIP=0`。
- C-RX-07 的三个保护场景均在 C-RX-06 聚合测试中通过：外部 REF、keep 镜像身份漂移、manual 目录同名替换。
- 完整 phase2 套件：4/11 测试组失败，失败原因在测试工作区清理授权凭据，不是 C-RX 断言失败；见 §8。

## 2. A-11 正式裁定

### 2.1 裁定

`DELETING` 不是普通的可丢弃状态。删除资源只能在以下条件全部满足后清理账本行：

1. 调用方持有账本锁；
2. 资源行当前状态必须是 `DELETING`；
3. 调用方提供的 `TYPE`、`NAME`、`IDENTITY`、`SESSION` 与当前账本快照逐项完全匹配；
4. 专用出口只删除目标 `RESOURCE` 行及其对应 `REF`，不删除其他资源或引用；
5. 专用出口不结束 TXN；由调用方在成功清账后单独调用 `ledger_txn_end <txn_id> done`。

旧 `ledger_drop` 继续只允许 `PREPARING` / `ERROR`，不能通过放宽旧接口处理 `DELETING`。

### 2.2 代码位置

- `ledger_drop`：`phase2/deploy/lib/ledger.sh:835`
- `ledger_drop_deleted`：`phase2/deploy/lib/ledger.sh:847`
- L-42：`phase2/tests/test-ledger.sh:865-951`

### 2.3 L-42 实测

以下断言全部 PASS：
- 旧 `ledger_drop` 拒绝 DELETING，账本字节不变；
- identity/name/session/type 任一快照不符均拒绝，账本字节不变；
- 完全匹配的 DELETING 快照通过专用出口；
- 只删除目标 RESOURCE 和目标 REF，其他资源/REF 保留；
- TXN 仍保持 open；
- 缺参/占位快照返回 5；
- 未持锁调用返回 5。

## 3. resource-exec 完整调用关系

### 3.1 入口与依赖

调用方必须先加载 paths/lib/allowlist/manifest-validation/resources/ledger/manifest/Adapter/resource-exec；写操作调用方持有 `ledger_lock`，资源执行层不擅自替调用方取得或释放锁。

### 3.2 调用图

```text
rx_plan
  └─ resources_load
       └─ _rx_plan_order（AFTER 校验、稳定拓扑排序）

rx_apply(module_dir, module_id, A|B|C)
  ├─ dry-run → rx_plan（零账本/资源副作用）
  ├─ _ledger_require_lock
  ├─ resources_load → _rx_plan_order
  ├─ ledger_load → _rx_check_module_ledger
  └─ 按 RX_ORDER 调 _rx_apply_one
       ├─ ledger_txn_begin install
       ├─ ledger_put PREPARING
       ├─ dir mkdir/chmod/identity
       ├─ docker-network create/labels/Engine ID
       ├─ docker-image ensure/digest/Engine ID
       ├─ ledger_set_state CREATED → ACTIVE
       └─ ledger_txn_end done
  └─ 失败 → _rx_rollback_applied（逆序；只回滚本轮创建的 exact 资源）

rx_rollback(module_id)
  └─ _rx_rollback_applied
       ├─ ledger_txn_begin uninstall
       ├─ ledger_put DELETING
       ├─ Adapter 删除 / rmdir
       ├─ 独立确认 ABSENT
       ├─ ledger_drop_deleted（A-11）
       └─ ledger_txn_end done

rx_teardown(module_dir, module_id)
  ├─ dry-run → rx_plan
  ├─ _ledger_require_lock
  ├─ resources_load → _rx_plan_order
  ├─ _rx_teardown_preflight（整批只读闸门，任何一项失败零删除）
  └─ 逆 RX_ORDER 调 _rx_teardown_one
       ├─ ledger_txn_begin uninstall
       ├─ ledger_put DELETING
       ├─ 删除目录/网络
       ├─ 独立确认对象不存在
       ├─ ledger_drop_deleted（A-11）
       ├─ ledger_txn_end done
       └─ manifest_remove；失败记 manifest-pending

rx_status
  └─ resources_load → _rx_plan_order → ledger_load
       └─ 对照声明/账本/实际身份；只读

rx_manifest_sync
  └─ lock → resources_load → ledger_load → _rx_check_module_ledger
       └─ 仅同步 ACTIVE 账本行；失败记 manifest-pending
```

### 3.3 主要代码位置

| 函数 | 文件行 |
|---|---:|
| `_rx_foreign_refs_loaded` | resource-exec.sh:100 |
| `rx_apply` | resource-exec.sh:343 |
| `rx_rollback` | resource-exec.sh:382 |
| `_rx_teardown_preflight` | resource-exec.sh:394 |
| `_rx_teardown_one` | resource-exec.sh:490 |
| `rx_teardown` | resource-exec.sh:539 |
| `rx_status` | resource-exec.sh:564 |
| `rx_manifest_sync` | resource-exec.sh:602 |
| `rx_apply_commit` | resource-exec.sh:634 |

## 4. 本轮发现与修复

### C-01：外部 REF 查询把读取失败误判为无引用

**旧逻辑**：`_rx_teardown_preflight` 先成功 `ledger_load`，随后通过命令替换再次调用 `ledger_foreign_refs`。该函数自身在二次 `ledger_load` 失败时也返回 1；调用方只检查 stdout 是否非空，故“读取失败且空输出”会被误判为“没有 foreign refs”。

**修复**：新增 `_rx_foreign_refs_loaded`，只解析当前成功 `ledger_load` 后的 `_L_REFS[$ledger_i]` 内存快照；不二次读账本。REFS 无法解析返回 5；发现其他模块引用返回 4；两者都在任何删除前拒绝。未修改 `ledger.sh`。

**测试**：在有外部 REF 的情况下，将旧 `ledger_foreign_refs` 函数替换为模拟“读取失败但返回 1”；执行层仍识别 `external_consumer` 并零删除。日志：`FOREIGN_REF_FAIL_CLOSED=PASS`。

### C-02：DELETE=keep/manual 跳过实际身份核验

**旧逻辑**：预检在 `DELETE=keep/manual` 分支直接 continue，导致实际镜像/目录即使被替换，也不阻止 teardown。

**修复**：
- `dir:manual`：先用 `_rx_dir_identity` 比对账本身份，再保留；
- `docker-image:keep`：先用 `docker_res_identity image` 读取 Engine image ID 并与账本身份比对，再保留；
- identity 不可读或不匹配均 fail-closed，零删除。

**测试**：
- keep 镜像 ID 替换为另一个合法 SHA-256 值，预检拒绝且网络仍存在：`KEEP_IDENTITY_FAIL_CLOSED=PASS`；
- manual 目录改名后创建同名新目录，预检拒绝且网络仍存在；恢复原目录后正常卸载：`MANUAL_IDENTITY_FAIL_CLOSED=PASS`。

## 5. 权限与属主真值矩阵

| 对象 | 预期/检查 | 责任边界 |
|---|---|---|
| ledger/state 目录与文件 | 由 ledger 锁/属性检查函数校验；写接口要求锁 | ledger.sh |
| 锁文件/锁 FD | 调用方持有；失败获取锁必须关闭失败路径 FD | ledger.sh / 调用方 |
| dir exact/manual | 创建后 chmod/attr 复核；卸载前比较 dev:ino:uid:gid:mode 身份 | resource-exec |
| Docker network | owner/res/session/generation/root 标签与 Engine ID 校验 | Docker Adapter + resource-exec |
| Docker image keep | digest 引用 ensure；卸载前 Engine image ID 与账本 ID 比对；不删除 | Docker Adapter + resource-exec |
| file | C 层不直接删；由 stack_files_remove 按指纹处理 | 后续 stack 集成批次 |
| CI fixture | 测试专用临时目录；不映射生产路径 | tests |

## 6. 风险清单与剩余边界

| 风险 | 当前处理 | 状态 |
|---|---|---|
| foreign REF 查询失败被误判无引用 | 改用已校验内存快照 | 已修复并测试 |
| keep/manual 对象被同名替换 | 预检核对 identity | 已修复并测试 |
| 模块账本存在未声明资源 | `_rx_check_module_ledger` 全表拒绝 | 已有实现 |
| 模块资源关联 open TXN | teardown/apply 预检拒绝 | 已有实现 |
| Docker daemon 不可达/身份不匹配 | 三态探测非 MATCH 一律拒绝删除 | 已有 Adapter 测试；C 使用桩 |
| 外部管理员/其他进程绕过 ledger lock 修改 Docker | flock 无法约束外部 Docker 操作者；执行时仍做身份探测和删除后独立确认 | 残余并发风险，需真机/运维窗口验证 |
| 目录身份检查与 rmdir 之间的路径替换竞态 | 目前按可信父目录 + 身份复核 + rmdir/删除后检查防护；不是 dirfd/openat 原子路径操作 | 残余 TOCTOU 风险，需独立威胁模型复核 |
| file 资源卸载 | C 层只交给 stack_files_remove | 不属于本批自动删除范围 |
| 进程 SIGKILL/断电时序 | PREPARING/ERROR/DELETING 和 open TXN 保留给恢复流程；未做真实断电/kill 实机注入 | 未实测 |
| Docker 真机行为 | 本轮只用 Docker Adapter 桩，不连接真实 daemon | 未实测 |
| Windows/MSYS | GNU `stat -c`、`flock`、Linux 文件语义是目标环境；Windows 原生不作为生产运行平台，MSYS 不等同 Linux | Linux-only 验收 |

## 7. 三轮审计记录

### 第 1 轮：契约与状态机
- 复核 A-11 的状态门禁、五项快照、锁要求、REF 清理范围、TXN 保留。
- 复核 A-12 三态语义：UNREACHABLE 不等于 ABSENT；PREPARING/归属不明不自动清账。
- 结果：未发现需要放宽旧 `ledger_drop` 的理由；专用 `ledger_drop_deleted` 保持窄接口。

### 第 2 轮：调用链与异常回滚
- 沿 `rx_apply → _rx_apply_one → _rx_rollback_applied` 追踪 PREPARING/CREATED/ACTIVE/ERROR 与事务收尾。
- 沿 `rx_teardown → _rx_teardown_preflight → _rx_teardown_one` 追踪 DELETING、Adapter 删除、ABSENT 确认、A-11 清账、TXN done、manifest-pending。
- 发现并修复 C-01、C-02；对应故障注入已通过。

### 第 3 轮：安全边界、并发、跨平台与测试覆盖
- 检查账本锁前置、模块全表检查、open TXN、目录/镜像身份、Docker 三态和零删除前置闸门。
- 核对 Linux CI 语法检查、L-42、C-RX-01～07 的实际日志。
- 保留外部 Docker 并发、目录路径 TOCTOU、真实 Docker、SIGKILL/断电和 Windows/MSYS 差异为残余风险，不伪称已实测。

**审计主体说明**：以上三轮由同一执行者分轮完成，审查维度互相独立，但不是三个不同审计主体。当前没有取得第二位独立审计者的签署意见；本报告不把自审包装成外部独立审计。若项目验收制度要求不同主体，C 批最终验收仍须补第二主体复核。

## 8. CI 结果与整体回归边界

CI run `53312166840` / job `165101569021`，checkout commit `576263f62b62fdb9cecbfb2d9a381971b254d5c6`：

- `bash -n`：`deploy/` 与 `tests/` 所有 `.sh` PASS。
- A-11 L-42：全部 11 项断言 PASS。
- C-RX：`PASS=8 FAIL=0 SKIP=0`；C-RX-07 外部 REF、keep image identity、manual directory identity 三项 marker 全部 PASS。
- 完整套件 4/11 组失败：`resource-docker-types`、`rollback-failures`、`ledger`、`docker-adapter`。这四组的断言汇总分别显示 PASS=5、12、130、219 且 FAIL=0；组失败发生在统一工作区清理阶段：测试清理器读不到/写不入授权账本凭据 A，因此拒绝删除临时工作区并返回 10。它们不是本轮 C-RX 失败，但意味着整套 phase2 尚未 GO。
- `resource-exec` 组在相同 run 中独立报告通过。

## 9. 最终裁定

- A-11：账本 API + L-42 通过。
- C 资源执行层：当前桩测试通过，C-01/C-02 已修复。
- C 批整体：**有条件完成**，仍缺第二独立审计主体签署、真实 Docker/生产 Linux 窗口以及进程异常中断测试；这些不能由本轮桩测试代替。
- D/E：本报告不验收，不启动。
- master、生产服务器、生产 Docker：均未修改/操作。

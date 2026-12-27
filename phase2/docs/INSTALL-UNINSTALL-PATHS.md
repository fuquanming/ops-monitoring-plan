# 安装、卸载与路径说明（M1 当前版）

> 适用对象：非专业运维/实施人员（照着做即可），专业运维可看路径/权限/清理细节；二次开发请看文末“扩展约定”与 `DESIGN-AND-ACCEPTANCE.md`。
> 范围：**`phase2/` 工程 M1 已交付内容**（平台入口 + Linux 适配 + Exporter Framework / Redis 组件）。
> 状态：M1 已完成并通过验收（本地测试、G4 独立只读审计/复审，以及目标 Linux 测试机实机验证：在线/首次离线安装、幂等、verify、list、uninstall、卸载后检查、负向安全自检全部通过，证据 `docs/temp/M1-验收测试.md`）；9443 mTLS 采集链路待后续 middleware/路由模块与现场验证。未实机验证项标 `[待实机验证]`，未实现项标 `[待实现]`。

## 1. 先看结论（30 秒版）

1. **安装包只复制一个文件夹**：`phase2/deploy/`；复制到目标机后执行 `sudo bash deploy/platform-ctl.sh ...`（或兼容入口 `deploy/install-exporter.sh ...`）。
2. **安装主体在 `/opt/monitoring` 下**：二进制、600 配置、unit 文件、备份、日志、manifest。
3. **但并非“所有东西都在一个目录里”**：系统级还有：
   - `/etc/systemd/system/redis_exporter.service`（指向 `/opt/monitoring/...` 的符号链接）；
   - 系统用户/组 `redis_exporter`；
   - 在线安装临时目录 `$P1_TMP_DIR/phase1-exporter-redis.*`（默认 `/tmp`，成功/回滚清理）；
   - 极端情况下 `/run/phase1/audit.log`（日志目录不存在时的审计兜底）。
4. **当前只有“模块级卸载”**：`exporter uninstall redis` 只删除 Redis Exporter 自己登记的文件/锚点/用户组，**不会删除 `/opt/monitoring` 目录、日志、备份、manifest 根记录**。
5. **整平台一键卸载 `[待实现]`**：M1 没有整平台 `uninstall`；**不要直接 `rm -rf /opt/monitoring`**（会留下悬空 systemd 锚点、用户/组等）。人工清理步骤见第 6.3 节（需审批）。
6. **目标服务器禁止安装依赖语言运行时**（Python/Node.js/Perl/Ruby/Go/Java 等）；在线 tar 校验用系统 GNU tar，离线用 `--bin`。

## 2. 路径清单（基于当前代码事实）

### 2.1 安装包目录（不是安装产物）

| 路径 | 说明 |
|---|---|
| `phase2/deploy/` | 唯一复制到目标机的部署文件夹；含 `platform-ctl.sh`、`install-exporter.sh`、`lib/`、`adapters/`、`modules/exporter-framework/`。安装完成后可删除，不会随 `/opt/monitoring` 删除 |

### 2.2 `/opt/monitoring` 内（默认安装根 `P1_ROOT`）

| 路径 | 权限/属主 | 谁创建/谁清理 | 说明 |
|---|---|---|---|
| `/opt/monitoring/` | 目录 | 安装时 `mkdir -p`；模块卸载不删 | 安装根；`--root` 可改但仅限 fixture/演练（见 4.5） |
| `/opt/monitoring/runtime/redis_exporter` | 0755 root:root | `artifact.sh` 创建；`uninstall redis` 删除 | Exporter 二进制（在线/离线安装） |
| `/opt/monitoring/secrets/redis_exporter.env` | 600 root:root | `redis/install.sh` 原子写入；`uninstall redis` 删除 | 仅存 `REDIS_PASSWORD`（不落命令行/日志）；新建 `secrets/` 时 700，已有目录不改权限 |
| `/opt/monitoring/etc/systemd/redis_exporter.service` | 644 root:root | `systemd.sh` 创建；`uninstall redis` 删除 | systemd unit 文件；只监听 `127.0.0.1:9121` |
| `/opt/monitoring/backups/exporter-redis-<时间>.XXXXXX/` | 目录（mktemp） | `exporter_backup_init` 创建；**不自动删除** | 安装前备份（旧二进制/配置/unit/锚点/manifest）；回滚/排障依据 |
| `/opt/monitoring/backups/exporter-uninstall-redis-<时间>.XXXXXX/` | 目录（mktemp） | `uninstall redis` 创建；**不自动删除** | 卸载前备份；卸载失败回滚依据 |
| `/opt/monitoring/state/manifest.list` | 600 root:root | `manifest_init/add/remove` 维护；模块卸载不删文件本身 | 全局安装清单；记录根目录、文件、符号链接、systemd-unit、用户/组等；卸载安全校验依据 |
| `/opt/monitoring/logs/exporter-*.log` | 600（日志文件） | `p1_init_files` 创建；**不自动删除** | 安装/校验/卸载运行日志 |
| `/opt/monitoring/logs/evidence-exporter-*.txt` | 600 | `p1_init_files` 创建；**不自动删除** | 证据（含探测结果/耗时/审计信息，凭据脱敏） |
| `/opt/monitoring/logs/audit.log` | 位于 700 日志目录内（文件权限由系统 umask 决定） | `audit_log` 追加；**不自动删除** | 审计日志 |
| `/opt/monitoring/run/.lock` | 位于 `$P1_ROOT/run/`（默认权限由 umask 决定） | `p1_lock` 创建；**不自动删除** | 并发锁文件 |

> `deploy/lib/paths.sh` 还定义了 `libexec/`、`etc/inventory/`、`etc/openresty/`、`etc/prometheus/`、`etc/grafana/`、`tls/`、`data/`、`textfile/` 等路径，供后续平台模块使用；**当前 M1 的 Exporter 安装不会创建/使用这些目录**（已有安装根除外）。

### 2.3 `/opt/monitoring` 外（系统级产物）

| 路径/对象 | 说明 | 谁创建/谁清理 |
|---|---|---|
| `/etc/systemd/system/redis_exporter.service` | 符号链接 → `/opt/monitoring/etc/systemd/redis_exporter.service` | `systemd.sh` 创建；`uninstall redis` 删除；**直接删 `/opt/monitoring` 会留下悬空链接** |
| 系统用户 `redis_exporter` | `useradd --no-create-home --shell /usr/sbin/nologin --gid redis_exporter` | 仅当原本不存在时创建并写入 manifest；`uninstall redis` 在 manifest 登记且存在时删除（失败则保留记录并告警） |
| 系统组 `redis_exporter` | 同上 | 同上 |
| `$P1_TMP_DIR/phase1-exporter-redis.XXXXXX/` | 在线下载/解压临时目录；默认 `/tmp` 下 | `artifact.sh` 创建；成功/失败回滚清理；异常断电/`SIGKILL` 可能残留 |
| `/run/phase1/audit.log` | 审计兜底路径（仅当 `$P1_LOGS` 不存在时写入） | `lib.sh` `audit_log` 兜底；正常安装/卸载不触发，手工清理需确认 |

### 2.4 安装后 `manifest.list` 典型内容（全新根目录）

```text
dir|/opt/monitoring|
file|/opt/monitoring/runtime/redis_exporter|
file|/opt/monitoring/secrets/redis_exporter.env|
file|/opt/monitoring/etc/systemd/redis_exporter.service|
symlink|/etc/systemd/system/redis_exporter.service|/opt/monitoring/etc/systemd/redis_exporter.service
systemd-unit|redis_exporter.service|
user|redis_exporter|
group|redis_exporter|
```

> 说明：`user`/`group` 仅在本次新建时记录；已有 phase1 清单会保留其他模块记录（`ufw`/`iptables`/`docker-*`/`cron` 等）；`dir|$P1_ROOT|` 根记录由安装自动写入。

## 3. 安装前准备

1. **登录目标机**：使用 root（或 `sudo`）；目标机为 Linux + systemd。
2. **确认基础命令存在**（不需要安装任何语言运行时）：
   ```bash
   command -v bash curl sha256sum systemctl ss getent useradd groupadd
   # 在线安装还需要 GNU tar + gzip；离线 --bin 不需要 tar/gzip
   tar --version | head -1        # 应包含 GNU tar
   command -v gzip
   ```
   禁止安装/依赖 Python、Node.js、Perl、Ruby、Go、Java 等；脚本不会自动执行 `apt/yum/pip/npm`。
3. **准备安装包**：把 `phase2/deploy/` 文件夹复制到目标机（例如 `/home/ops/deploy`）；`deploy/` 内不需要文档/测试。
4. **准备 Redis 连接信息**（Exporter 连接 Redis 使用，不改 Redis 配置）：
   - Redis 地址：`127.0.0.1` 或内网 IP（如 `192.168.1.2`）；
   - 端口：默认 `16379`（按现场实际）；
   - 密码：交互输入（隐藏）或非交互用环境变量（见 4.3）。
5. **离线安装额外准备**：准备与目标机架构匹配的 `redis_exporter` **解压后的二进制文件**（不是 `.tar.gz`），放到目标机如 `/tmp/redis_exporter`；可记录 `sha256sum` 用于 `--bin-sha256`。
6. **确认没有非受管同名产物**：如主机已有手工安装的 `redis_exporter` 服务/二进制/unit/锚点，脚本会 fail-closed 拒绝覆盖；需先人工确认/移出。

## 4. 安装步骤（非专业照做）

> 以下命令均在目标机、复制后的 `deploy/` 所在目录执行；示例假设当前目录是 `deploy/` 的上级（命令写 `bash deploy/...`）。如果直接进入 `deploy/`，把 `deploy/` 前缀去掉即可。

### 4.1 先看模块与帮助（只读）

```bash
bash deploy/platform-ctl.sh --help
bash deploy/platform-ctl.sh exporter list
```
应看到 `redis 1.100.0 redis_exporter 127.0.0.1:9121 未安装`（或“已安装”）。

### 4.2 在线安装（自动探测，默认推荐）

```bash
sudo bash deploy/platform-ctl.sh exporter install redis
```
脚本行为：
1. 预检查（root、命令、架构、127.0.0.1 监听、端口/非受管冲突）；
2. **自动探测下载源**：先 HEAD，失败再用 Range GET 兜底；探测结果/耗时写入日志与 evidence；
3. 可达 → 在线下载固定版本（v1.100.0）→ SHA256 校验 → GNU tar 安全校验/解压 → 安装；
4. 交互输入：Redis 地址（`1` 本机 127.0.0.1 / `2` 内网 IP）、端口（默认 `16379`）、密码（隐藏输入，不显示）；
5. 安装成功后自动执行自测与安全审计（`redis_up=1`、仅监听 127.0.0.1:9121、配置 600/root:root、unit 加固、锚点正确、本机 `/metrics` 200）。

**全过程可见输出（不静默）**：入口分发、预检查、日志/证据路径、安装模式、下载探测、配置渲染、备份、systemd 安装/启停、自测、安全审计、manifest 登记、清理/回滚每一步都会打印动作与结果（前缀如 `[入口]`/`[安装]`/`[预检查]`/`[备份]`/`[配置]`/`[渲染]`/`[systemd]`/`[校验]`/`[审计]`/`[记录]`/`[锁]`/`[下载]`/`[归档]`/`[清理]`/`[回滚]`）；失败打印 `[失败]` 及原因（多数附查哪里/修复建议）。Redis 密码只写入 600 配置，**任何屏幕输出、日志、evidence 都不打印密码**。

**如果自动探测不可达**：脚本会明确报错并提示离线安装命令，**不会自动安装任何系统依赖，也不会静默跳过校验**。请改用 4.3 离线安装。

其他在线相关参数：
- `--online`：强制在线；探测/下载失败直接退出，不降级；
- `--dry-run`：只预览，不写文件、不探测网络；
- `--offline-dir`：预留接口，第一版未实现（会明确报错）。

### 4.3 离线安装（无外网/下载源不可达时）

```bash
# 例：二进制已上传到 /tmp/redis_exporter
sudo bash deploy/platform-ctl.sh exporter install redis --offline --bin /tmp/redis_exporter

# 可选：指定离线二进制 SHA256（推荐）
sudo bash deploy/platform-ctl.sh exporter install redis --offline --bin /tmp/redis_exporter \
  --bin-sha256 "$(sha256sum /tmp/redis_exporter | awk '{print $1}')"


############### 1.
# wget 获取
wget https://github.com/oliver006/redis_exporter/releases/download/v1.100.0/redis_exporter-v1.100.0.linux-amd64.tar.gz

############### 2. 
#解压后重新安装  
mkdir -p /tmp/redis-exporter-unpack
tar -xzf /home/redis_exporter-v1.100.0.linux-amd64.tar.gz -C /tmp/redis-exporter-unpack
find /tmp/redis-exporter-unpack -maxdepth 3 -type f -name redis_exporter -ls

# 确认是目标架构的 ELF 可执行文件（应显示 ELF 64-bit LSB ... x86-64）
uname -m
file /tmp/redis-exporter-unpack/redis_exporter-v1.100.0.linux-amd64/redis_exporter

# 记录二进制 SHA256
sha256sum /tmp/redis-exporter-unpack/redis_exporter-v1.100.0.linux-amd64/redis_exporter
############## 3.
#然后用解压出的二进制重新安装：
sudo bash deploy/platform-ctl.sh exporter install redis --offline \
  --bin /tmp/redis-exporter-unpack/redis_exporter-v1.100.0.linux-amd64/redis_exporter \
  --bin-sha256 "<上一步得到的 SHA256>"

```
说明：
- `--bin` 默认离线优先，**不做外网探测**；不要求 tar/gzip；
- 交互输入 Redis 地址/端口/密码同上；
- 若使用 `--bin` 又写 `--online` 会报冲突；`--offline` 必须同时给 `--bin`；
- 离线二进制校验失败（不存在/SHA256 不匹配）会 fail-closed，不覆盖受管产物。

### 4.4 非交互安装（自动化/批量，`--yes`）

`--yes` **不等待任何输入**；Redis 参数通过环境变量提供：

| 环境变量 | 默认值 | 说明 |
|---|---|---|
| `EXPORTER_REDIS_ADDR` | `127.0.0.1` | Redis 地址（IPv4） |
| `EXPORTER_REDIS_PORT` | `16379` | Redis 端口 |
| `EXPORTER_REDIS_PASSWORD` | 无（非 dry-run 必填） | Redis 密码；不得含换行/制表等控制字符；不写入命令行/日志/evidence |

```bash
sudo env EXPORTER_REDIS_PASSWORD='你的密码' \
  bash deploy/platform-ctl.sh exporter install redis --yes --offline --bin /tmp/redis_exporter
```
- 缺少密码环境变量会快速失败，不会等待输入；
- `--dry-run --yes` 不需要密码；
- 自动化日志/evidence 不会记录密码（脚本会过滤/检查）；
- `--yes` 同样全过程打印各步骤与结果（仅显示密码来源“已读取、不显示”），不因非交互而静默。

### 4.5 关于 `--root`（重要）

- 生产默认根：`/opt/monitoring`，且强制 systemd 锚点 `/etc/systemd/system`、临时目录 `/tmp`；**生产根禁止用环境变量覆盖**。
- **非默认 `--root` 仅用于 fixture/演练**：必须同时把 `P1_SYSTEMD_UNIT_DIR`、`P1_TMP_DIR` 指向该根目录内，否则脚本拒绝执行；**不能用于真实 systemd 主机自定义安装根**（真实主机请用默认 `/opt/monitoring`）。
- `--root` 不是安全沙箱；不要用共享/可写目录当生产根。

### 4.6 安装成功后的验证

```bash
sudo bash deploy/platform-ctl.sh exporter verify redis
systemctl status redis_exporter --no-pager -l
ss -lntp | grep 9121                 # 应仅看到 127.0.0.1:9121
curl -s http://127.0.0.1:9121/metrics | grep '^redis_up'   # 期望 redis_up 1
```
期望 `verify` 输出安全审计通过、`redis_up=1`。如果失败：
- 查看输出中的“日志/证据”路径（`/opt/monitoring/logs/`）；
- `journalctl -u redis_exporter -n 50` 看 Exporter 连接 Redis 的报错；
- 检查 Redis 地址/端口/密码是否填错（不改 Redis 配置）；
- 安装失败会自动回滚本次新建文件/用户/组/manifest 并保留备份；修复后重跑。

## 5. 安装产物与权限核对

```bash
ls -l /opt/monitoring/runtime/redis_exporter
ls -l /opt/monitoring/secrets/redis_exporter.env      # 期望 -rw------- root root
ls -l /opt/monitoring/etc/systemd/redis_exporter.service
ls -l /etc/systemd/system/redis_exporter.service      # 符号链接
id redis_exporter
grep -E 'redis_exporter|redis_exporter\.service' /opt/monitoring/state/manifest.list
```
注意：
- `secrets/redis_exporter.env` 是 600；不要改成 644/把密码写进命令历史；
- 不要手工删除/修改 `/etc/systemd/system/redis_exporter.service` 或 `manifest.list`；卸载依赖 manifest 精确记录；
- 备份目录 `backups/exporter-redis-*` 用于回滚/排障，确认稳定后再按运维规范清理。

## 6. 卸载步骤

### 6.1 先看计划（只读）

```bash
sudo bash deploy/platform-ctl.sh exporter uninstall redis --dry-run
```
只打印计划（含 `[入口]`/`[DRY-RUN]` 提示），不删除、不写日志/备份。

### 6.2 模块卸载（当前已实现）

```bash
sudo bash deploy/platform-ctl.sh exporter uninstall redis
```
**会做的事**：
1. 校验全局 Manifest（文件属主/权限 600、格式、11 种类型、根记录、路径/锚点、白名单等）；校验失败直接拒绝，不删除；
2. 在 `/opt/monitoring/backups/exporter-uninstall-redis-<时间>.XXXXXX/` 备份现有二进制/配置/unit/manifest；
3. 仅当 manifest 登记 `systemd-unit|redis_exporter.service|` 时停止/禁用 `redis_exporter` 服务；
4. 只删除 manifest 登记且属于本模块的：二进制、配置、unit 文件、systemd 锚点符号链接；移除对应 manifest 记录；
5. 若 manifest 登记了 `user|redis_exporter|`/`group|redis_exporter|` 且系统存在，则 `userdel/groupdel` 并移除记录（失败则保留记录并告警）；
6. `systemctl daemon-reload`；写审计/日志；失败自动从卸载前备份恢复（回滚不完整时退出码 3 并保留备份）；
7. 全过程可见输出：Manifest 校验（记录数/根记录/锚点）、备份目录与逐项备份、原服务状态、服务停用、逐项删除、manifest 记录移除、用户/组删除、`daemon-reload`、模块扩展与回滚动作均打印；未登记项打印 `[跳过]`；失败打印 `[失败]`/`[回滚]` 详情（不打印密码）。

**不会做的事（重要）**：
- **不删除 `/opt/monitoring` 目录**，也不删除 `/opt/monitoring/logs`、`backups`、`state/manifest.list`（根记录/其他模块记录保留）、`run/.lock`；
- 不删除其他模块的产物/记录；不改 Redis 配置/服务；
- 不清理 `/opt/monitoring/secrets` 目录本身（即使为空；避免误删共享目录）；
- 不删除安装包 `deploy/` 文件夹。

### 6.3 整平台卸载 `[待实现]` 与人工清理警告

当前 M2 起点 **没有整平台卸载入口**（未迁入 phase1 的 `uninstall-core.sh`）。若未来要彻底移除整个监控平台，需要等 M2 平台模块拆分落地（`monitor-host-base` 等，见 `DESIGN-AND-ACCEPTANCE.md` 第 11 节）后补“平台卸载模块”（聚合各模块 uninstall、清理系统锚点/用户组/根目录、残留检查）；具体是否纳入本阶段范围，以 M2-G1 安全评审结论为准。

**不要直接执行 `rm -rf /opt/monitoring`**，否则会留下：
- 悬空的 `/etc/systemd/system/redis_exporter.service`；
- 系统用户/组 `redis_exporter`；
- 可能的 `/tmp/phase1-exporter-*` 残留；
- 未执行 `systemctl daemon-reload`。

如确需人工清理（**必须审批，先确认没有其他模块/数据依赖**），建议顺序：
```bash
# 1) 先做模块卸载（若仍安装）
sudo bash deploy/platform-ctl.sh exporter uninstall redis
# 2) 确认无残留服务/锚点/用户（按实际路径）
systemctl status redis_exporter --no-pager -l || true
ls -l /etc/systemd/system/redis_exporter.service 2>/dev/null || true
getent passwd redis_exporter || true
getent group redis_exporter || true
# 3) 若确认要清空整个安装根：先备份需要的日志/数据/备份，再删除
#    （仅在确认没有其他模块/数据时执行；建议由运维按变更流程操作）
# sudo rm -rf /opt/monitoring
# 4) 如存在残留临时文件（确认无进程使用后）
# ls -d /tmp/phase1-exporter-* 2>/dev/null && sudo rm -rf /tmp/phase1-exporter-*
```
> 人工清理前请核对 `/opt/monitoring/state/manifest.list` 是否还有其它模块记录；不要误删其它监控组件。

### 6.4 卸载后验证

```bash
systemctl status redis_exporter --no-pager -l 2>&1 || true   # 期望 unit not found
ss -lntp | grep 9121 || echo '9121 未监听'
ls -l /opt/monitoring/runtime/redis_exporter 2>/dev/null || echo '二进制已删除'
ls -l /opt/monitoring/secrets/redis_exporter.env 2>/dev/null || echo '配置已删除'
ls -l /etc/systemd/system/redis_exporter.service 2>/dev/null || echo '锚点已删除'
getent passwd redis_exporter || echo '用户已删除'
```

## 7. 常见问题（FAQ）

**Q1：为什么还有文件在 `/etc/systemd/system` 和用户/组里？不能全放 `/opt/monitoring` 吗？**
systemd 只识别 `/etc/systemd/system` 下的 unit 锚点，且服务必须以专用系统用户运行；这是系统机制决定的。脚本已把它们记入 manifest，`uninstall redis` 会精确清理。

**Q2：为什么不能直接删 `/opt/monitoring`？**
直接删目录不会停用/删除 systemd 锚点、不会删除 `redis_exporter` 用户/组、不会更新 manifest/daemon-reload；会留下悬空链接和残留账户。请先执行 `uninstall redis`。

**Q3：`uninstall redis` 后 `/opt/monitoring` 还在，是失败了吗？**
不是。模块卸载只删本模块登记产物；目录、日志、备份、manifest 根记录和其他模块记录会保留。整平台卸载 `[待实现]`。

**Q4：在线安装提示“未检测到下载源可达”？**
说明目标下载源不可达（不代表整个外网不可用）。请使用离线：`--offline --bin <二进制>`（可配 `--bin-sha256`）。脚本不会自动安装任何依赖。

**Q5：`--yes` 为什么不让我输入密码？**
`--yes` 是非交互模式，不等待输入；请用环境变量 `EXPORTER_REDIS_PASSWORD`（以及可选的 `EXPORTER_REDIS_ADDR/PORT`），见 4.4。

**Q6：`--root /data/monitoring` 为什么报错？**
非默认 `--root` 仅用于 fixture/演练，必须同时隔离 `P1_SYSTEMD_UNIT_DIR`/`P1_TMP_DIR`；真实主机请用默认 `/opt/monitoring`（当前 M1 不支持生产自定义根）。

**Q7：备份和日志会自动清理吗？**
当前 M1 没有 `clean` 入口，备份/日志不会自动删除；请按运维规范在确认稳定后清理，回滚/排障前保留。

## 8. 当前已知限制/待验证

- 本地测试在 Windows Git Bash 完成：真实 symlink 归档/根 symlink 用例为 `[SKIP]`，**目标 Linux 必须验证**；
- GNU tar 的 PAX/GNU longname 行为、真实 systemd/权限/用户组、在线真实网络、离线/在线安装实机行为：`[待实机验证]`；
- 整平台卸载：`[待实现]`；
- 已知限制 E02～E07（详见 `DESIGN-AND-ACCEPTANCE.md` 第 9 节）保留：如卸载回滚只恢复 active 不恢复 enabled、`--bin-sha256` 未校验 64 位 hex 等；
- 采集拓扑 9443 mTLS 实际抓取：`[待现场验证]`。

## 9. 二次开发/扩展约定（简版，完整见 DESIGN）

新增 Exporter/模块时必须：
1. 使用 `deploy/lib/paths.sh` 的路径变量，不写死 `/opt/monitoring`；产物放 `$P1_ROOT` 内（系统锚点除外）；
2. 所有创建的文件/目录/符号链接/用户/组/systemd-unit 必须写入 manifest；卸载只删 manifest 登记且本模块声明的项；
3. 只监听 `127.0.0.1`；配置 600/root:root；不写凭据到命令行/日志/evidence；不改生产中间件；
4. 模块目录提供 `module.conf` + `install.sh` + `verify.sh`（必需）+ 可选 `uninstall.sh`（入口用 `declare -F` 守卫）；顶层无副作用；
5. 不引入依赖语言运行时；在线 tar 校验复用 `adapters/linux-systemd-openresty/archive.sh`；网络探测复用 `network.sh`；
6. 新增/修改后按阶段门禁执行（G0 事实核对 → G1 安全 → G2 修改清单 → G3 本地测试 → G4 独立审计 → G5 授权后生产验收）。

## 10. 文档状态

- 本文基于 M1 当前代码事实编写（2026-12-26）；
- 代码/契约细节以 `DESIGN-AND-ACCEPTANCE.md` 为准；本文随代码/路径/卸载行为变更同步更新；
- 未验证/未实现项已用 `[待实机验证]`/`[待实现]` 标出，不构成 GO 结论。

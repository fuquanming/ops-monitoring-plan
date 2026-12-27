~~~
root@VM-0-6-ubuntu:/home# bash /home/deploy/platform-ctl.sh exporter install redis
  [入口] platform-ctl.sh 分发模块：exporter
  [安装] 开始：校验安装模式参数
  [安装] 已加载模块：redis v1.100.0（二进制：redis_exporter；服务：redis_exporter；监听：127.0.0.1:9121）
  [预检查] 检查运行环境（权限/命令/架构/路径/冲突）
  [预检查] 检查基础命令：curl sha256sum systemctl ss getent
  [预检查] 架构：x86_64 → amd64
  [预检查] 检查受管目录与目标路径不能是符号链接（含悬空链接）
  [预检查] 检查非受管同名服务/产物/锚点冲突
  [预检查] 检查 systemd 锚点：/etc/systemd/system/redis_exporter.service（期望指向 /opt/monitoring/etc/systemd/redis_exporter.service）
  [预检查] systemd 锚点检查通过
  [预检查] 检查端口占用：9121
  [预检查] 端口未被占用：9121
  [说明] 预检查通过：arch=amd64 监听=127.0.0.1:9121 服务=redis_exporter
  [日志] 日志文件：/opt/monitoring/logs/exporter-install-20261227-001059-1874704.log
  [日志] 证据文件：/opt/monitoring/logs/evidence-exporter-install-20261227-001059-1874704.txt
  [探测] 目标下载源：https://github.com/oliver006/redis_exporter/releases/download/v1.100.0/redis_exporter-v1.100.0.linux-amd64.tar.gz
  [探测] 尝试 HEAD（连接 3s / 总 5s）
  [探测] HEAD 可达（耗时 0s）
  [说明] 下载源探测：url=https://github.com/oliver006/redis_exporter/releases/download/v1.100.0/redis_exporter-v1.100.0.linux-amd64.tar.gz result=HEAD 可达（耗时 0s） elapsed=0s
  [说明] 自动检测：下载源可达（HEAD 可达（耗时 0s）），使用在线安装
  Redis 连接地址（Exporter 连接 Redis 使用，不改 Redis 配置）：
    1) 127.0.0.1（Redis 在本机）
    2) 内网 IP（Redis 在其他主机/绑定内网地址）
  请选择 [1]: 
  [配置] 已选择：本机 127.0.0.1
  Redis 端口 [16379]: 
  [配置] Redis 端口：16379
  Redis 密码（隐藏输入，仅写入 600 配置；不会显示/记录）: 
  [配置] 已读取 Redis 密码（隐藏输入，不显示）
  [配置] Redis 连接参数：地址=127.0.0.1 端口=16379
  [锁] 获取并发锁：/opt/monitoring/run/.lock
  [备份] 准备备份现有产物
  [备份] 备份目录：/opt/monitoring/backups/exporter-redis-20261227-001108.lsyhqc
  [备份] 旧 manifest：/opt/monitoring/state/manifest.list → /opt/monitoring/backups/exporter-redis-20261227-001108.lsyhqc/manifest.list
  [备份] 原服务状态：active=0 enabled=0
  [成功] 已备份到：/opt/monitoring/backups/exporter-redis-20261227-001108.lsyhqc（原服务运行状态：active=0 enabled=0）
  [安装] 进入写入阶段（任一步失败将自动回滚）
  [记录] 确保 manifest 含根目录记录：/opt/monitoring
  [执行] 创建/确认运行时目录：/opt/monitoring/runtime（权限 755）
  [执行] 运行时目录就绪：/opt/monitoring/runtime
  [执行] 下载 redis_exporter v1.100.0（amd64）
  [下载] URL：https://github.com/oliver006/redis_exporter/releases/download/v1.100.0/redis_exporter-v1.100.0.linux-amd64.tar.gz
  [下载] 临时目录：/tmp/phase1-exporter-redis.qEb1Gw（成功后自动清理）
  [下载] 已保存：/tmp/phase1-exporter-redis.qEb1Gw/pkg.tar.gz
  [校验] 压缩包 SHA256：bae390cfbc09b83c739a2d440a3cd73dd2be7c437bc0e9ecf39d599d7e043047
  [校验] 压缩包 SHA256 校验通过
  [执行] 解压临时目录：/tmp/phase1-exporter-redis.qEb1Gw/extract
  [归档] 检查 GNU tar/gzip 可用性
  [归档] 读取归档成员列表：/tmp/phase1-exporter-redis.qEb1Gw/pkg.tar.gz
  [归档] 创建临时成员列表文件：/tmp/phase1-exporter-redis.qEb1Gw/.archive-names.2o7G06、/tmp/phase1-exporter-redis.qEb1Gw/.archive-types.n1w29p
  [归档] 成员校验通过：共 4 项，目标二进制 redis_exporter 恰好 1 个
  [归档] 解压到临时目录：/tmp/phase1-exporter-redis.qEb1Gw/extract
  [归档] 已清理临时成员列表文件
  [归档] 解压完成，复核文件类型与路径
  [归档] 目标二进制提取成功：/tmp/phase1-exporter-redis.qEb1Gw/extract/redis_exporter-v1.100.0.linux-amd64/redis_exporter
  [执行] 安装目标二进制：/tmp/phase1-exporter-redis.qEb1Gw/extract/redis_exporter-v1.100.0.linux-amd64/redis_exporter → /opt/monitoring/runtime/redis_exporter
  [校验] 已安装二进制 SHA256：ea090cd5855040821f4d1611ef3cb16395c869abb53d668a0f2db53596cefa9f
  [记录] manifest 登记文件：/opt/monitoring/runtime/redis_exporter
  [清理] 已删除临时下载目录：/tmp/phase1-exporter-redis.qEb1Gw
  [成功] 已安装 redis_exporter v1.100.0（SHA256 校验通过）
  [执行] 创建系统组：redis_exporter
  [记录] manifest 登记 group：redis_exporter
  [执行] 创建系统用户：redis_exporter（nologin，主组 redis_exporter）
  [记录] manifest 登记 user：redis_exporter
  [成功] 系统用户/组就绪：redis_exporter:redis_exporter
  [配置] 沿用已有 secrets 目录：/opt/monitoring/secrets（不修改权限/属主，避免影响既有 Basic Auth）
  [配置] 渲染 Redis Exporter 配置：/opt/monitoring/secrets/redis_exporter.env（模板：/home/deploy/modules/exporter-framework/exporters/redis/redis_exporter.env.tpl；密码不打印）
  [配置] 临时配置文件：/opt/monitoring/secrets/redis_exporter.env.tmp.72Gj7q（umask 077）
  [渲染] 配置模板：/home/deploy/modules/exporter-framework/exporters/redis/redis_exporter.env.tpl → /opt/monitoring/secrets/redis_exporter.env.tmp.72Gj7q（REDIS_PASSWORD 仅写入，不打印）
  [配置] 临时配置权限已设为 600，原子替换到：/opt/monitoring/secrets/redis_exporter.env
  [记录] manifest 登记文件：/opt/monitoring/secrets/redis_exporter.env
  [成功] 已写入配置（600）：/opt/monitoring/secrets/redis_exporter.env
  [systemd] 创建/确认 systemd 目录：/opt/monitoring/etc/systemd
  [systemd] 渲染 unit 文件：/opt/monitoring/etc/systemd/redis_exporter.service（模板：/home/deploy/modules/exporter-framework/exporters/redis/redis_exporter.service.tpl）
  [渲染] unit 模板：/home/deploy/modules/exporter-framework/exporters/redis/redis_exporter.service.tpl → /opt/monitoring/etc/systemd/redis_exporter.service（User=redis_exporter，监听 127.0.0.1:9121）
  [systemd] 设置 unit 权限 644：/opt/monitoring/etc/systemd/redis_exporter.service
  [记录] manifest 登记文件：/opt/monitoring/etc/systemd/redis_exporter.service
  [systemd] 创建服务锚点符号链接：/etc/systemd/system/redis_exporter.service → /opt/monitoring/etc/systemd/redis_exporter.service
  [记录] manifest 登记 symlink：/etc/systemd/system/redis_exporter.service → /opt/monitoring/etc/systemd/redis_exporter.service
  [记录] manifest 登记 systemd-unit：redis_exporter.service
  [systemd] 执行：systemctl daemon-reload
  [systemd] 执行：systemctl enable redis_exporter
  [systemd] 执行：systemctl restart redis_exporter
  [systemd] 等待 1 秒后进入服务校验：redis_exporter
  [成功] systemd 服务已启动：redis_exporter
  [校验] 请求 Redis Exporter 指标：http://127.0.0.1:9121/metrics
  [校验] 指标 redis_up=1（期望 1）
  [成功] Redis Exporter 指标正常：redis_up=1
  [审计] 开始安全审计：二进制/配置/unit/锚点/用户/服务/监听/本机 metrics
  [审计] 检查二进制与配置：/opt/monitoring/runtime/redis_exporter、/opt/monitoring/secrets/redis_exporter.env
  [审计] 配置权限：600（期望 600）
  [审计] 属主检查：/opt/monitoring/runtime/redis_exporter → root:root（期望 root:root）
  [审计] 属主检查：/opt/monitoring/secrets/redis_exporter.env → root:root（期望 root:root）
  [审计] 属主检查：/opt/monitoring/etc/systemd/redis_exporter.service → root:root（期望 root:root）
  [审计] 检查 unit 加固与 ExecStart 凭据关键字：/opt/monitoring/etc/systemd/redis_exporter.service
  [审计] 检查 systemd 锚点：/etc/systemd/system/redis_exporter.service
  [审计] 锚点指向正确：/etc/systemd/system/redis_exporter.service → /opt/monitoring/etc/systemd/redis_exporter.service
  [审计] 系统用户存在：redis_exporter
  [审计] 检查服务运行状态：redis_exporter
  [审计] 检查监听地址（期望仅 127.0.0.1:9121）
  [审计] 请求本机 metrics：http://127.0.0.1:9121/metrics
  [审计] 本机 /metrics HTTP 状态：200（期望 200）
  [审计] 执行模块安全扩展检查：module_security_extra
  [审计] 检查日志/证据/审计日志是否含 Redis 密码明文或转义形式（不打印密码）
  [审计] 扫描文件：/opt/monitoring/logs/exporter-install-20261227-001059-1874704.log
  [审计] 扫描文件：/opt/monitoring/logs/evidence-exporter-install-20261227-001059-1874704.txt
  [审计] 扫描文件：/opt/monitoring/logs/audit.log
  [审计] 未发现 Redis 密码明文/转义形式泄露
  [成功] 安全审计通过：仅监听 127.0.0.1:9121、配置 600/root:root、unit 四项加固、锚点指向正确、本机 /metrics 200
  [记录] 写审计日志：/opt/monitoring/logs/audit.log
  [记录] 写证据：/opt/monitoring/logs/evidence-exporter-install-20261227-001059-1874704.txt
  [成功] Exporter 安装完成：redis（redis_exporter，仅监听 127.0.0.1:9121）
  下一步：请通过监控平台后续 middleware/路由模块或现有监控流程生成 9443 路由与清单

~~~

~~~
root@VM-0-6-ubuntu:/home# bash deploy/platform-ctl.sh exporter verify redis
  [入口] platform-ctl.sh 分发模块：exporter
  [校验] 开始校验 Exporter：redis
  [校验] 已加载模块：redis v1.100.0（服务：redis_exporter）
  [日志] 日志文件：/opt/monitoring/logs/exporter-verify-20261227-003749-1881774.log
  [日志] 证据文件：/opt/monitoring/logs/evidence-exporter-verify-20261227-003749-1881774.txt
  [审计] 开始安全审计：二进制/配置/unit/锚点/用户/服务/监听/本机 metrics
  [审计] 检查二进制与配置：/opt/monitoring/runtime/redis_exporter、/opt/monitoring/secrets/redis_exporter.env
  [审计] 配置权限：600（期望 600）
  [审计] 属主检查：/opt/monitoring/runtime/redis_exporter → root:root（期望 root:root）
  [审计] 属主检查：/opt/monitoring/secrets/redis_exporter.env → root:root（期望 root:root）
  [审计] 属主检查：/opt/monitoring/etc/systemd/redis_exporter.service → root:root（期望 root:root）
  [审计] 检查 unit 加固与 ExecStart 凭据关键字：/opt/monitoring/etc/systemd/redis_exporter.service
  [审计] 检查 systemd 锚点：/etc/systemd/system/redis_exporter.service
  [审计] 锚点指向正确：/etc/systemd/system/redis_exporter.service → /opt/monitoring/etc/systemd/redis_exporter.service
  [审计] 系统用户存在：redis_exporter
  [审计] 检查服务运行状态：redis_exporter
  [审计] 检查监听地址（期望仅 127.0.0.1:9121）
  [审计] 请求本机 metrics：http://127.0.0.1:9121/metrics
  [审计] 本机 /metrics HTTP 状态：200（期望 200）
  [审计] 执行模块安全扩展检查：module_security_extra
  [审计] 本次会话未提供 Redis 密码，跳过日志明文泄露检查
  [成功] 安全审计通过：仅监听 127.0.0.1:9121、配置 600/root:root、unit 四项加固、锚点指向正确、本机 /metrics 200
  [校验] 请求 Redis Exporter 指标：http://127.0.0.1:9121/metrics
  [校验] 指标 redis_up=1（期望 1）
  [成功] Redis Exporter 指标正常：redis_up=1
  [记录] 写审计日志：/opt/monitoring/logs/audit.log
  [成功] Exporter 校验通过：redis

~~~

~~~
root@VM-0-6-ubuntu:/home# bash deploy/platform-ctl.sh exporter list
  [入口] platform-ctl.sh 分发模块：exporter
  [列表] 扫描 Exporter 模块目录：/home/deploy/modules/exporter-framework/exporters
可用 Exporter 模块（安装目录：/opt/monitoring/runtime；配置：/opt/monitoring/secrets；unit：/opt/monitoring/etc/systemd）：
  redis      1.100.0  redis_exporter 127.0.0.1:9121  已安装
~~~

~~~
root@VM-0-6-ubuntu:/home# sudo bash deploy/platform-ctl.sh exporter install redis --offline \
  --bin /tmp/redis-exporter-unpack/redis_exporter-v1.100.0.linux-amd64/redis_exporter \
  --bin-sha256 "ea090cd5855040821f4d1611ef3cb16395c869abb53d668a0f2db53596cefa9f"
  [入口] platform-ctl.sh 分发模块：exporter
  [安装] 开始：校验安装模式参数
  [安装] 已加载模块：redis v1.100.0（二进制：redis_exporter；服务：redis_exporter；监听：127.0.0.1:9121）
  [预检查] 检查运行环境（权限/命令/架构/路径/冲突）
  [预检查] 检查基础命令：curl sha256sum systemctl ss getent
  [预检查] 架构：x86_64 → amd64
  [预检查] 检查受管目录与目标路径不能是符号链接（含悬空链接）
  [预检查] 检查非受管同名服务/产物/锚点冲突
  [预检查] 检查 systemd 锚点：/etc/systemd/system/redis_exporter.service（期望指向 /opt/monitoring/etc/systemd/redis_exporter.service）
  [预检查] systemd 锚点检查通过
  [预检查] 检查端口占用：9121
  [预检查] 本工具服务已运行，允许继续使用端口：9121
  [说明] 预检查通过：arch=amd64 监听=127.0.0.1:9121 服务=redis_exporter
  [日志] 日志文件：/opt/monitoring/logs/exporter-install-20261227-002712-1879160.log
  [日志] 证据文件：/opt/monitoring/logs/evidence-exporter-install-20261227-002712-1879160.txt
  [安装] 检测到已安装二进制且服务运行中，检查幂等跳过条件
  [安装] 幂等检查：本机 /metrics HTTP 状态=200（期望 200）
  [安装] 幂等检查：manifest 已登记二进制
  [安装] 幂等检查：manifest 已登记配置
  [安装] 幂等检查：manifest 已登记 unit
  [安装] 幂等检查：manifest 已登记 systemd-unit
  [安装] 幂等检查：已安装二进制 SHA256 与 --bin 一致（ea090cd5855040821f4d1611ef3cb16395c869abb53d668a0f2db53596cefa9f）
  [安装] 幂等检查：运行安全审计与组件校验（失败将回退到完整安装）
  [审计] 开始安全审计：二进制/配置/unit/锚点/用户/服务/监听/本机 metrics
  [审计] 检查二进制与配置：/opt/monitoring/runtime/redis_exporter、/opt/monitoring/secrets/redis_exporter.env
  [审计] 配置权限：600（期望 600）
  [审计] 属主检查：/opt/monitoring/runtime/redis_exporter → root:root（期望 root:root）
  [审计] 属主检查：/opt/monitoring/secrets/redis_exporter.env → root:root（期望 root:root）
  [审计] 属主检查：/opt/monitoring/etc/systemd/redis_exporter.service → root:root（期望 root:root）
  [审计] 检查 unit 加固与 ExecStart 凭据关键字：/opt/monitoring/etc/systemd/redis_exporter.service
  [审计] 检查 systemd 锚点：/etc/systemd/system/redis_exporter.service
  [审计] 锚点指向正确：/etc/systemd/system/redis_exporter.service → /opt/monitoring/etc/systemd/redis_exporter.service
  [审计] 系统用户存在：redis_exporter
  [审计] 检查服务运行状态：redis_exporter
  [审计] 检查监听地址（期望仅 127.0.0.1:9121）
  [审计] 请求本机 metrics：http://127.0.0.1:9121/metrics
  [审计] 本机 /metrics HTTP 状态：200（期望 200）
  [审计] 执行模块安全扩展检查：module_security_extra
  [审计] 本次会话未提供 Redis 密码，跳过日志明文泄露检查
  [成功] 安全审计通过：仅监听 127.0.0.1:9121、配置 600/root:root、unit 四项加固、锚点指向正确、本机 /metrics 200
  [校验] 请求 Redis Exporter 指标：http://127.0.0.1:9121/metrics
  [校验] 指标 redis_up=1（期望 1）
  [成功] Redis Exporter 指标正常：redis_up=1
  [成功] redis_exporter 已安装且 manifest/安全审计/组件校验通过（跳过重复安装）
  ~~~

  ~~~
  root@VM-0-6-ubuntu:/home# bash deploy/platform-ctl.sh exporter uninstall redis
  [入口] platform-ctl.sh 分发模块：exporter
  [卸载] 开始：加载模块并校验参数
  [卸载] 已加载模块：redis v1.100.0（二进制：redis_exporter；服务：redis_exporter）
  [校验] 开始卸载前 Manifest 安全校验：/opt/monitoring/state/manifest.list
  [校验] Manifest 文件属主/权限：0:600（期望 0:600）
  [校验] 安装根目录：/opt/monitoring
  [校验] 根目录规范化与 Manifest 归属检查通过
  [校验] 逐行校验 Manifest 记录（全局混合清单，允许 11 种类型）
  [校验] 已校验 Manifest 记录：8 条（根目录记录：1 条）
  [校验] 检查本模块 systemd 锚点登记：/etc/systemd/system/redis_exporter.service → /opt/monitoring/etc/systemd/redis_exporter.service
  [成功] Manifest 安全校验通过：共 8 条记录
  [日志] 日志文件：/opt/monitoring/logs/exporter-uninstall-20261227-004351-1883192.log
  [日志] 证据文件：/opt/monitoring/logs/evidence-exporter-uninstall-20261227-004351-1883192.txt
  [锁] 获取并发锁：/opt/monitoring/run/.lock
  [备份] 准备卸载前备份目录：/opt/monitoring/backups
  [备份] 备份目录：/opt/monitoring/backups/exporter-uninstall-redis-20261227-004351.CHwquA
  [备份] 二进制：/opt/monitoring/runtime/redis_exporter → /opt/monitoring/backups/exporter-uninstall-redis-20261227-004351.CHwquA/redis_exporter
  [备份] 配置：/opt/monitoring/secrets/redis_exporter.env → /opt/monitoring/backups/exporter-uninstall-redis-20261227-004351.CHwquA/config
  [备份] unit：/opt/monitoring/etc/systemd/redis_exporter.service → /opt/monitoring/backups/exporter-uninstall-redis-20261227-004351.CHwquA/unit.service
  [备份] manifest：/opt/monitoring/state/manifest.list → /opt/monitoring/backups/exporter-uninstall-redis-20261227-004351.CHwquA/manifest.list
  [卸载] 记录现有 systemd 锚点：/etc/systemd/system/redis_exporter.service → /opt/monitoring/etc/systemd/redis_exporter.service
  [卸载] 原服务 active 状态：1
  [卸载] manifest 是否登记 systemd-unit：redis_exporter.service → 1
  [卸载] 进入删除阶段（任一步失败将自动从备份回滚）
  [卸载] 执行：systemctl disable --now redis_exporter
  [卸载] 已停止并禁用服务：redis_exporter
  [删除] 删除受管文件：/opt/monitoring/runtime/redis_exporter
  [记录] manifest 移除记录：file|/opt/monitoring/runtime/redis_exporter|
  [删除] 删除受管文件：/opt/monitoring/secrets/redis_exporter.env
  [记录] manifest 移除记录：file|/opt/monitoring/secrets/redis_exporter.env|
  [删除] 删除受管文件：/opt/monitoring/etc/systemd/redis_exporter.service
  [记录] manifest 移除记录：file|/opt/monitoring/etc/systemd/redis_exporter.service|
  [删除] systemd 锚点已不存在：/etc/systemd/system/redis_exporter.service
  [记录] manifest 移除记录：symlink|/etc/systemd/system/redis_exporter.service|/opt/monitoring/etc/systemd/redis_exporter.service
  [记录] manifest 移除记录：systemd-unit|redis_exporter.service|
  [卸载] 执行：systemctl daemon-reload
  [卸载] 已删除系统用户：redis_exporter
  [记录] manifest 移除记录：user|redis_exporter|
  [卸载] 系统组已不存在，仅移除 manifest 记录：redis_exporter
  [卸载] 执行模块专属卸载扩展：module_uninstall_extra
  [卸载] 执行 Redis Exporter 专属清理：无额外资源
  [说明] Redis Exporter 卸载仅清理本工具安装产物；不修改 Redis 配置/服务
  [记录] 写审计日志：/opt/monitoring/logs/audit.log
  [成功] Exporter 已卸载：redis（备份：/opt/monitoring/backups/exporter-uninstall-redis-20261227-004351.CHwquA；未修改中间件配置/服务）
  ~~~

  ~~~
  root@VM-0-6-ubuntu:/home# systemctl status redis_exporter --no-pager -l 2>&1 || true   # 期望 unit not found
ss -lntp | grep 9121 || echo '9121 未监听'
ls -l /opt/monitoring/runtime/redis_exporter 2>/dev/null || echo '二进制已删除'
ls -l /opt/monitoring/secrets/redis_exporter.env 2>/dev/null || echo '配置已删除'
ls -l /etc/systemd/system/redis_exporter.service 2>/dev/null || echo '锚点已删除'
getent passwd redis_exporter || echo '用户已删除'
Unit redis_exporter.service could not be found.
9121 未监听
二进制已删除
配置已删除
锚点已删除
用户已删除
~~~

~~~
#1.真实 symlink 恶意归档：在 /tmp 构造含 evil_link -> /etc/passwd 的 tar.gz，调用 deploy/.../archive.sh 校验，期望被拒绝（类型）且解压目录无任何文件。
#2.根目录 symlink：创建 /tmp/.../root-link -> /tmp/.../real-root，用 platform-ctl.sh ... --root root-link --dry-run 触发校验，期望报 --root 非法或危险，且链接目标目录无任何写入。
#3.PAX / GNU longname 恶意归档：构造 120 字符长路径且最终路径含 .. 的 PAX 与 GNU 格式归档，期望均被拒绝（..）且未解压任何文件。

root@VM-0-6-ubuntu:/home# bash /home/target-negative-selftest.sh /home/deploy
目标机负向安全自检
  deploy 目录：/home/deploy
  临时目录：/tmp/phase2-negative-selftest.IpZOwi（结束后自动清理）
  系统：Linux 5.15.0-130-generic x86_64
  GNU tar：tar (GNU tar) 1.34

== 1) 真实 symlink 恶意归档成员 ==
  [PASS] symlink 恶意归档 被拒绝（类型）
  [PASS] symlink 恶意归档 被拒绝后未解压任何文件

== 2) 根目录 symlink（--root 指向符号链接） ==
  [PASS] 根目录 symlink 被拒绝（--root 非法或危险）
  [PASS] 根目录 symlink 拒绝后链接目标目录未被写入

== 3) GNU tar PAX / GNU longname 恶意长路径归档 ==
  [PASS] 恶意 PAX 长路径(..) 被拒绝（..）
  [PASS] 恶意 PAX 长路径(..) 被拒绝后未解压任何文件
  [PASS] 恶意 GNU longname(..) 被拒绝（..）
  [PASS] 恶意 GNU longname(..) 被拒绝后未解压任何文件

negative-selftest：PASS=8 FAIL=0 SKIP=0
结果：全部 PASS（目标机负向安全自检通过）
~~~

~~~
# 首次离线安装
root@VM-0-6-ubuntu:/home# sudo bash deploy/platform-ctl.sh exporter install redis --offline \
  --bin /tmp/redis-exporter-unpack/redis_exporter-v1.100.0.linux-amd64/redis_exporter \
  --bin-sha256 "ea090cd5855040821f4d1611ef3cb16395c869abb53d668a0f2db53596cefa9f"
  [入口] platform-ctl.sh 分发模块：exporter
  [安装] 开始：校验安装模式参数
  [安装] 已加载模块：redis v1.100.0（二进制：redis_exporter；服务：redis_exporter；监听：127.0.0.1:9121）
  [预检查] 检查运行环境（权限/命令/架构/路径/冲突）
  [预检查] 检查基础命令：curl sha256sum systemctl ss getent
  [预检查] 架构：x86_64 → amd64
  [预检查] 检查受管目录与目标路径不能是符号链接（含悬空链接）
  [预检查] 检查非受管同名服务/产物/锚点冲突
  [预检查] 检查 systemd 锚点：/etc/systemd/system/redis_exporter.service（期望指向 /opt/monitoring/etc/systemd/redis_exporter.service）
  [预检查] systemd 锚点检查通过
  [预检查] 检查端口占用：9121
  [预检查] 端口未被占用：9121
  [说明] 预检查通过：arch=amd64 监听=127.0.0.1:9121 服务=redis_exporter
  [日志] 日志文件：/opt/monitoring/logs/exporter-install-20261227-005725-1886582.log
  [日志] 证据文件：/opt/monitoring/logs/evidence-exporter-install-20261227-005725-1886582.txt
  [说明] 安装模式：离线（使用 --bin：/tmp/redis-exporter-unpack/redis_exporter-v1.100.0.linux-amd64/redis_exporter）
  Redis 连接地址（Exporter 连接 Redis 使用，不改 Redis 配置）：
    1) 127.0.0.1（Redis 在本机）
    2) 内网 IP（Redis 在其他主机/绑定内网地址）
  请选择 [1]: 
  [配置] 已选择：本机 127.0.0.1
  Redis 端口 [16379]: 
  [配置] Redis 端口：16379
  Redis 密码（隐藏输入，仅写入 600 配置；不会显示/记录）: 
  [配置] 已读取 Redis 密码（隐藏输入，不显示）
  [配置] Redis 连接参数：地址=127.0.0.1 端口=16379
  [锁] 获取并发锁：/opt/monitoring/run/.lock
  [备份] 准备备份现有产物
  [备份] 备份目录：/opt/monitoring/backups/exporter-redis-20261227-005737.FFiirb
  [备份] 旧 manifest：/opt/monitoring/state/manifest.list → /opt/monitoring/backups/exporter-redis-20261227-005737.FFiirb/manifest.list
  [备份] 原服务状态：active=0 enabled=0
  [成功] 已备份到：/opt/monitoring/backups/exporter-redis-20261227-005737.FFiirb（原服务运行状态：active=0 enabled=0）
  [安装] 进入写入阶段（任一步失败将自动回滚）
  [记录] 确保 manifest 含根目录记录：/opt/monitoring
  [执行] 创建/确认运行时目录：/opt/monitoring/runtime（权限 755）
  [执行] 运行时目录就绪：/opt/monitoring/runtime
  [执行] 使用离线二进制：/tmp/redis-exporter-unpack/redis_exporter-v1.100.0.linux-amd64/redis_exporter
  [执行] 已复制二进制到：/opt/monitoring/runtime/redis_exporter
  [校验] 离线二进制 SHA256：ea090cd5855040821f4d1611ef3cb16395c869abb53d668a0f2db53596cefa9f
  [校验] 离线二进制 SHA256 与 --bin-sha256 一致
  [记录] manifest 登记文件：/opt/monitoring/runtime/redis_exporter
  [成功] 已从离线文件安装 redis_exporter（sha256=ea090cd5855040821f4d1611ef3cb16395c869abb53d668a0f2db53596cefa9f）
  [执行] 创建系统组：redis_exporter
  [记录] manifest 登记 group：redis_exporter
  [执行] 创建系统用户：redis_exporter（nologin，主组 redis_exporter）
  [记录] manifest 登记 user：redis_exporter
  [成功] 系统用户/组就绪：redis_exporter:redis_exporter
  [配置] 沿用已有 secrets 目录：/opt/monitoring/secrets（不修改权限/属主，避免影响既有 Basic Auth）
  [配置] 渲染 Redis Exporter 配置：/opt/monitoring/secrets/redis_exporter.env（模板：/home/deploy/modules/exporter-framework/exporters/redis/redis_exporter.env.tpl；密码不打印）
  [配置] 临时配置文件：/opt/monitoring/secrets/redis_exporter.env.tmp.cvgiZH（umask 077）
  [渲染] 配置模板：/home/deploy/modules/exporter-framework/exporters/redis/redis_exporter.env.tpl → /opt/monitoring/secrets/redis_exporter.env.tmp.cvgiZH（REDIS_PASSWORD 仅写入，不打印）
  [配置] 临时配置权限已设为 600，原子替换到：/opt/monitoring/secrets/redis_exporter.env
  [记录] manifest 登记文件：/opt/monitoring/secrets/redis_exporter.env
  [成功] 已写入配置（600）：/opt/monitoring/secrets/redis_exporter.env
  [systemd] 创建/确认 systemd 目录：/opt/monitoring/etc/systemd
  [systemd] 渲染 unit 文件：/opt/monitoring/etc/systemd/redis_exporter.service（模板：/home/deploy/modules/exporter-framework/exporters/redis/redis_exporter.service.tpl）
  [渲染] unit 模板：/home/deploy/modules/exporter-framework/exporters/redis/redis_exporter.service.tpl → /opt/monitoring/etc/systemd/redis_exporter.service（User=redis_exporter，监听 127.0.0.1:9121）
  [systemd] 设置 unit 权限 644：/opt/monitoring/etc/systemd/redis_exporter.service
  [记录] manifest 登记文件：/opt/monitoring/etc/systemd/redis_exporter.service
  [systemd] 创建服务锚点符号链接：/etc/systemd/system/redis_exporter.service → /opt/monitoring/etc/systemd/redis_exporter.service
  [记录] manifest 登记 symlink：/etc/systemd/system/redis_exporter.service → /opt/monitoring/etc/systemd/redis_exporter.service
  [记录] manifest 登记 systemd-unit：redis_exporter.service
  [systemd] 执行：systemctl daemon-reload
  [systemd] 执行：systemctl enable redis_exporter
  [systemd] 执行：systemctl restart redis_exporter
  [systemd] 等待 1 秒后进入服务校验：redis_exporter
  [成功] systemd 服务已启动：redis_exporter
  [校验] 请求 Redis Exporter 指标：http://127.0.0.1:9121/metrics
  [校验] 指标 redis_up=1（期望 1）
  [成功] Redis Exporter 指标正常：redis_up=1
  [审计] 开始安全审计：二进制/配置/unit/锚点/用户/服务/监听/本机 metrics
  [审计] 检查二进制与配置：/opt/monitoring/runtime/redis_exporter、/opt/monitoring/secrets/redis_exporter.env
  [审计] 配置权限：600（期望 600）
  [审计] 属主检查：/opt/monitoring/runtime/redis_exporter → root:root（期望 root:root）
  [审计] 属主检查：/opt/monitoring/secrets/redis_exporter.env → root:root（期望 root:root）
  [审计] 属主检查：/opt/monitoring/etc/systemd/redis_exporter.service → root:root（期望 root:root）
  [审计] 检查 unit 加固与 ExecStart 凭据关键字：/opt/monitoring/etc/systemd/redis_exporter.service
  [审计] 检查 systemd 锚点：/etc/systemd/system/redis_exporter.service
  [审计] 锚点指向正确：/etc/systemd/system/redis_exporter.service → /opt/monitoring/etc/systemd/redis_exporter.service
  [审计] 系统用户存在：redis_exporter
  [审计] 检查服务运行状态：redis_exporter
  [审计] 检查监听地址（期望仅 127.0.0.1:9121）
  [审计] 请求本机 metrics：http://127.0.0.1:9121/metrics
  [审计] 本机 /metrics HTTP 状态：200（期望 200）
  [审计] 执行模块安全扩展检查：module_security_extra
  [审计] 检查日志/证据/审计日志是否含 Redis 密码明文或转义形式（不打印密码）
  [审计] 扫描文件：/opt/monitoring/logs/exporter-install-20261227-005725-1886582.log
  [审计] 扫描文件：/opt/monitoring/logs/evidence-exporter-install-20261227-005725-1886582.txt
  [审计] 扫描文件：/opt/monitoring/logs/audit.log
  [审计] 未发现 Redis 密码明文/转义形式泄露
  [成功] 安全审计通过：仅监听 127.0.0.1:9121、配置 600/root:root、unit 四项加固、锚点指向正确、本机 /metrics 200
  [记录] 写审计日志：/opt/monitoring/logs/audit.log
  [记录] 写证据：/opt/monitoring/logs/evidence-exporter-install-20261227-005725-1886582.txt
  [成功] Exporter 安装完成：redis（redis_exporter，仅监听 127.0.0.1:9121）
  下一步：请通过监控平台后续 middleware/路由模块或现有监控流程生成 9443 路由与清单
~~~
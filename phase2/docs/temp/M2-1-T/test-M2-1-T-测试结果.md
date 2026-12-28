~~~sh
root@dell-PowerEdge-T350:/data# . /etc/os-release; echo "$PRETTY_NAME"; uname -r; bash --version | head -1; tar --version | head -1
for c in awk sed grep find sort tr cut head wc stat sha256sum install mktemp ps kill sleep tee; do command -v "$c" >/dev/null || echo "缺少：$c"; done
Ubuntu 22.04.3 LTS
6.8.0-52-generic
GNU bash，版本 5.1.16(1)-release (x86_64-pc-linux-gnu)
tar (GNU tar) 1.34


~~~



~~~sh
bash phase2/tests/run-tests.sh 2>&1 | tee ~/m2-run-tests.log
bash phase2/tests/test-signals.sh 2>&1 | tee ~/m2-signals.log
bash phase2/tests/baseline-phase1/run-regression.sh 2>&1 | tee ~/m2-regression.log
== 语法检查（deploy/ 与 tests/） ==
[PASS] 所有 .sh 语法通过

==============================================================
测试组：platform-safety（无依赖语言/CWD/dry-run/模式/探测）
==============================================================
== 无依赖语言运行时检查 ==
  [PASS] deploy/ 内无 .py/.js/.pl/.rb/.go/.jar 文件
  [PASS] deploy/ 全部文件无 python/node/perl/ruby/java/go/npm/pip 调用
== 入口/CWD 独立性 ==
  [PASS] platform-ctl.sh --help 正常
  [PASS] 从非项目目录执行 exporter list 正常
  [PASS] 兼容入口 install-exporter.sh 转发正常
== 下载源探测（HEAD → Range GET 兜底） ==
  [探测] 目标下载源：https://downloads.example.test/redis.tar.gz
  [探测] 尝试 HEAD（连接 3s / 总 5s）
  [探测] HEAD 可达（耗时 0s）
  [PASS] HEAD 可达判定成功
  [探测] 目标下载源：https://downloads.example.test/redis.tar.gz
  [探测] 尝试 HEAD（连接 3s / 总 5s）
  [探测] HEAD 失败，改用 Range GET 0-0 兜底
  [探测] Range GET 可达（HTTP 206，耗时 0s）
  [PASS] HEAD 失败后 Range GET 兜底成功
  [探测] 目标下载源：https://downloads.example.test/redis.tar.gz
  [探测] 尝试 HEAD（连接 3s / 总 5s）
  [探测] HEAD 失败，改用 Range GET 0-0 兜底
  [探测] 不可达：HEAD/Range GET 均不可达（HTTP 500，耗时 0s）
  [PASS] HEAD/Range 均失败判定不可达
== dry-run 零副作用（不探测网络） ==
  [PASS] dry-run 返回 0 且输出计划
  [PASS] dry-run 未写入 runtime/secrets/unit
  [PASS] dry-run 未调用 curl（无网络探测）
== 模式边界 ==
  [PASS] --offline 无 --bin 明确失败
  [PASS] --online 探测失败直接退出
  [PASS] --auto 不可达提示离线 --bin
  [PASS] --online 与 --bin 冲突拒绝
  [PASS] --offline-dir 预留接口明确拒绝
== --bin 离线优先，不探测下载源 ==
  [PASS] --bin 离线安装成功（未因下载源不可达失败）
  [PASS] --bin 离线安装未探测下载源
== --yes 非交互（不等待输入；Redis 参数用环境变量） ==
  [PASS] --yes 非交互安装成功（stdin=/dev/null 不等待）
  [PASS] --yes 使用 EXPORTER_REDIS_PASSWORD 写入 600 配置
  [PASS] --yes 缺少密码环境变量时快速失败（不等待输入）
== 已安装状态仍校验非法模式参数 ==
  [PASS] 已安装状态下 --offline 无 --bin 仍被拒绝
  [PASS] 已安装状态下 --online+--bin 仍被拒绝

[RESULT] platform-safety：PASS=23 FAIL=0
[测试组通过] platform-safety（无依赖语言/CWD/dry-run/模式/探测）

==============================================================
测试组：online-install（自动探测在线安装/SHA256）
==============================================================
== --auto：下载源可达 → 在线安装 ==
  [PASS] 自动模式在线安装返回 0
  [PASS] 输出显示自动检测选择在线模式
  [PASS] 在线安装生成 runtime/config/unit
  [PASS] evidence 记录 source=download
  [PASS] 下载源探测结果/耗时写入日志与 evidence
  [PASS] 在线模式确实进行了下载源探测/下载
  [PASS] 下载临时目录已清理
== 在线归档 SHA256 不匹配时拒绝 ==
  [PASS] SHA256 不匹配 fail-closed
  [PASS] SHA256 失败未安装二进制

[RESULT] online-install：PASS=9 FAIL=0
[测试组通过] online-install（自动探测在线安装/SHA256）

==============================================================
测试组：manifest（混合/根目录/损坏/缺函数）
==============================================================
== 全新根目录 install → uninstall 闭环（根记录自动写入） ==
  [PASS] 全新根目录非交互安装返回 0
  [PASS] 全新根目录安装自动写入 dir|P1_ROOT| 根记录
  [PASS] 全新根目录安装后卸载成功（不再因缺根记录失败）
== 混合 Manifest：只删本模块记录，保留其他模块合法记录 ==
  [PASS] 混合 Manifest 卸载返回 0
  [PASS] 本模块文件/unit/锚点已删除
  [PASS] 保留其他模块记录：^ufw|
  [PASS] 保留其他模块记录：^iptables|
  [PASS] 保留其他模块记录：^docker-image|
  [PASS] 保留其他模块记录：^docker-network|
  [PASS] 保留其他模块记录：^cron|
  [PASS] 保留其他模块记录：^systemd-unit|node_exporter.service|
  [PASS] 保留其他模块记录：^file|/data/phase2/tests/.tmp/regression.77Ijsd/mixed-root/etc/other-file|
  [PASS] 保留其他模块记录：^symlink|/data/phase2/tests/.tmp/regression.77Ijsd/external-systemd/node_exporter.service|/data/phase2/tests/.tmp/regression.77Ijsd/mixed-root/etc/other-target$
  [PASS] 本模块 Manifest 记录已移除
== 根目录 Manifest 兼容（正/负向） ==
  [PASS] 缺少根目录记录 fail-closed
  [PASS] 根记录缺失时未创建卸载备份/未删除
  [PASS] 重复根目录记录 fail-closed
  [PASS] file 越界路径 fail-closed
  [PASS] symlink 目标越界 fail-closed
  [PASS] 本模块锚点记录指向其他目标 fail-closed
  [PASS] 根目录为符号链接 fail-closed
== 损坏 Manifest 在备份/删除前失败 ==
  [PASS] 损坏行 fail-closed 且未进入备份/删除
== 缺少必需模块函数：加载阶段 fail-fast ==
  [PASS] 缺失 module_verify_extra 在加载阶段报具体函数名并退出

[RESULT] manifest：PASS=23 FAIL=0
[测试组通过] manifest（混合/根目录/损坏/缺函数）

==============================================================
测试组：tar-safety（纯 Bash + GNU tar）
==============================================================
  [PASS] 合法归档通过并只提取目标二进制
  [PASS] 重复成员 被拒绝（重复）
  [PASS] 绝对路径 被拒绝（绝对路径）
  [PASS] .. 路径穿越 被拒绝（..）
  [PASS] PAX/GNU longname 合法长路径通过
  [PASS] 恶意 PAX 长路径(..) 被拒绝（..）
  [PASS] 恶意 GNU longname(..) 被拒绝（..）
  [PASS] FIFO 特殊成员 被拒绝（类型）
  [PASS] 符号链接成员 被拒绝（类型）
  [PASS] 硬链接成员 被拒绝（类型）
  [PASS] 字符设备成员 被拒绝（类型）

tar-safety：PASS=11 FAIL=0 SKIP=0
[测试组通过] tar-safety（纯 Bash + GNU tar）

==============================================================
测试组：signals（INT/TERM/HUP 回滚）
==============================================================
== 信号 TERM ==
  [PASS] TERM 信号后退出码为 1
  [PASS] TERM 信号写入审计（含信号名）
  [PASS] TERM 信号后本次产物已回滚清理
  [PASS] TERM 信号回滚只执行一次（审计 1 条）
  [PASS] TERM 送达证据存在、目标一致（method=proc-status，target=307684）
== 信号 INT ==
  [PASS] INT 信号后退出码为 1
  [PASS] INT 信号写入审计（含信号名）
  [PASS] INT 信号后本次产物已回滚清理
  [PASS] INT 信号回滚只执行一次（审计 1 条）
  [PASS] INT 送达证据存在、目标一致（method=proc-status，target=307829）
== 信号 HUP ==
  [PASS] HUP 信号后退出码为 1
  [PASS] HUP 信号写入审计（含信号名）
  [PASS] HUP 信号后本次产物已回滚清理
  [PASS] HUP 信号回滚只执行一次（审计 1 条）
  [PASS] HUP 送达证据存在、目标一致（method=proc-status，target=307980）

[RESULT] signals：PASS=15 FAIL=0
[测试组通过] signals（INT/TERM/HUP 回滚）

==============================================================
测试组：exporter-framework（28 项行为）
==============================================================
== list ==
  [PASS] list 显示 redis 模块及未安装状态
== 离线安装 + 安全审计 + verify ==
  [PASS] 离线安装返回 0
  [PASS] 二进制安装到 runtime
  [PASS] 600 配置写入 secrets
  [PASS] 配置包含 Redis 密码
  [PASS] unit 使用 EnvironmentFile
  [PASS] unit 仅监听 127.0.0.1:9121
  [PASS] unit 使用专用用户 redis_exporter
  [PASS] manifest 记录二进制
  [PASS] manifest 记录配置
  [PASS] manifest 记录用户
  [PASS] manifest 记录 systemd-unit
  [PASS] 安装成功写入 evidence（evidence_add 已加载）
  [PASS] verify 通过且 redis_up=1
== 安全审计负向：错误权限/属主必须拒绝 ==
  [PASS] 配置权限非 600 被安全审计拒绝
  [PASS] 属主非 root:root 被安全审计拒绝
== 非受管同名锚点 fail-closed ==
  [PASS] 非受管同名锚点存在时拒绝覆盖且不修改原文件
== redis_up=0 时 verify 拒绝 ==
  [PASS] redis_up=0 时 verify 返回失败
== 安装失败自动回滚（curl 500 模拟自测/安全审计失败）==
  [PASS] 失败安装返回非 0
  [PASS] 回滚清理本次新建二进制/配置/unit/锚点
  [PASS] 回滚恢复 manifest 快照（无 redis 条目）
  [PASS] 回滚删除本次新建用户/组
  [PASS] 回滚保留备份目录
  [PASS] 审计日志记录 failed-rolled-back
== uninstall 清理 manifest 登记产物 ==
  [PASS] uninstall 返回 0
  [PASS] 卸载删除 manifest 登记的文件/unit/锚点
  [PASS] 卸载移除 manifest 中 redis 记录
  [PASS] 卸载前备份保留
== Exporter 模块卸载 Manifest 白名单（允许 redis_exporter，拒绝 evil_exporter）==
  [PASS] Exporter uninstall 允许内置 redis_exporter 用户/组
  [PASS] Exporter uninstall 拒绝未知 evil_exporter 用户

[RESULT] 03-exporter-framework：PASS=30 FAIL=0
[测试组通过] exporter-framework（28 项行为）

==============================================================
测试组：rollback-failures（exit 3 失败注入）
==============================================================
  [PASS] install 回滚不完整返回 exit 3
  [PASS] install 回滚不完整写入审计事件
  [PASS] 模拟删除失败的二进制仍保留（未伪报回滚成功）
  [PASS] install 失败备份保留
  [PASS] uninstall 回滚不完整返回 exit 3
  [PASS] uninstall 回滚恢复二进制/配置/unit/锚点
  [PASS] uninstall 回滚恢复 Manifest 快照
  [PASS] uninstall 回滚恢复原 active 服务
  [PASS] uninstall 回滚不完整写入审计事件
  [PASS] uninstall 回滚失败备份保留

[RESULT] rollback-failures：PASS=10 FAIL=0
[测试组通过] rollback-failures（exit 3 失败注入）

==============================================================
全部测试组通过：7/7
提示：phase1 原始 82 项基线请另跑 bash tests/baseline-phase1/run-regression.sh
==============================================================
== 信号 TERM ==
  [PASS] TERM 信号后退出码为 1
  [PASS] TERM 信号写入审计（含信号名）
  [PASS] TERM 信号后本次产物已回滚清理
  [PASS] TERM 信号回滚只执行一次（审计 1 条）
  [PASS] TERM 送达证据存在、目标一致（method=proc-status，target=309336）
== 信号 INT ==
  [PASS] INT 信号后退出码为 1
  [PASS] INT 信号写入审计（含信号名）
  [PASS] INT 信号后本次产物已回滚清理
  [PASS] INT 信号回滚只执行一次（审计 1 条）
  [PASS] INT 送达证据存在、目标一致（method=proc-status，target=309536）
== 信号 HUP ==
  [PASS] HUP 信号后退出码为 1
  [PASS] HUP 信号写入审计（含信号名）
  [PASS] HUP 信号后本次产物已回滚清理
  [PASS] HUP 信号回滚只执行一次（审计 1 条）
  [PASS] HUP 送达证据存在、目标一致（method=proc-status，target=309681）

[RESULT] signals：PASS=15 FAIL=0
==============================================================
 Phase 2 回归测试基线（只读调用 phase1）
 phase1 路径：/data/phase2/tests/baseline-phase1/../../../phase1
==============================================================
--------------------------------------------------------------
运行用例：01-render-config
--------------------------------------------------------------
== render-config 合法/非法清单 ==
  [PASS] 合法 4 组件中间件 dry-run 返回 0
  [PASS] dry-run 汇总 middleware=4 middleware-health=2
  [PASS] dry-run 规则包含 jvm.yml 与 middleware.yml
  [PASS] 缺 component 被拒绝（缺少必填标签 component）
  [PASS] 缺 env 被拒绝（缺少必填标签 env）
  [PASS] 覆盖 name 被拒绝（系统保留标签）
  [PASS] 非法 component 被拒绝（component）
  [PASS] 非法 tier 被拒绝（tier）
  [PASS] 未知 label 键 被拒绝（仅允许 component/env/tier/team）
  [PASS] 保留路由 被拒绝（固定/自动路由冲突）
  [PASS] 非法 health_path 被拒绝（health_path 非法）
== render-config apply：targets / 规则 / 路由 ==
  [PASS] monitor apply 返回 0
  [PASS] middleware.json 含 Nacos 实例
  [PASS] middleware.json 含 component 标签
  [PASS] middleware.json 含 env 标签
  [PASS] middleware-health.json 含 Nacos 健康探测
  [PASS] middleware-health.json 含 xxl-job 健康探测
  [PASS] middleware-health.json 不包含未配置 health_path 的 RabbitMQ
  [PASS] prometheus.yml 含 middleware-health job
  [PASS] prometheus.yml 引用 middleware-health targets
  [PASS] rule_files 包含 middleware.yml
  [PASS] 受管规则 middleware.yml 已安装
  [PASS] 受管规则状态清单记录 middleware.yml
  [PASS] server2 路由 apply 返回 0
  [PASS] Nacos 路由含指标 location
  [PASS] Nacos 路由含健康 location
  [PASS] Nacos 指标 proxy_pass 正确
  [PASS] Nacos 健康 proxy_pass 正确
  [PASS] RabbitMQ proxy_pass 正确
  [PASS] RabbitMQ 无健康 location
  [PASS] xxl-job 路由含健康 location
  [PASS] xxl-job 健康 proxy_pass 正确
== 禁用旧行 health_path 不覆盖启用行路由 ==
  [PASS] 禁用旧行 + 启用新行 apply 返回 0
  [PASS] 启用行健康路径生效
  [PASS] 禁用旧行健康路径不生效

[RESULT] 01-render-config：PASS=35 FAIL=0
--------------------------------------------------------------
运行用例：02-middleware-add
--------------------------------------------------------------
== dry-run：Nacos / RabbitMQ / Redis Exporter 分支 ==
  [PASS] Nacos dry-run 返回 0
  [PASS] Nacos dry-run 输出默认路由/health_path/标签
  [PASS] RabbitMQ 确认提示后 dry-run 返回 0
  [PASS] RabbitMQ dry-run 输出端口/路由/标签
  [PASS] Redis Exporter 类 dry-run 返回 0
  [PASS] Redis Exporter 类 dry-run 提示调用 install-exporter.sh 并生成默认行
== Nacos 实际写入（临时副本 + 桩环境）==
  [PASS] Nacos middleware-add 实际写入返回 0
  [PASS] middleware.tsv 写入 Nacos 行（含 component/env/route/health_path/upstream_host）
  [PASS] apply 生成 middleware.json 含 Nacos
  [PASS] apply 生成 middleware-health.json 含 Nacos 健康探测
  [PASS] middleware-add 生成 middleware.tsv 备份
== 候选冲突预校验失败时不写正式文件 ==
  [PASS] route 重复候选预校验失败且 middleware.tsv 未变

[RESULT] 02-middleware-add：PASS=12 FAIL=0
--------------------------------------------------------------
运行用例：03-exporter-framework
--------------------------------------------------------------
== list ==
  [PASS] list 显示 redis 模块及未安装状态
== 离线安装 + 安全审计 + verify ==
  [PASS] 离线安装返回 0
  [PASS] 二进制安装到 runtime
  [PASS] 600 配置写入 secrets
  [PASS] 配置包含 Redis 密码
  [PASS] unit 使用 EnvironmentFile
  [PASS] unit 仅监听 127.0.0.1:9121
  [PASS] unit 使用专用用户 redis_exporter
  [PASS] manifest 记录二进制
  [PASS] manifest 记录配置
  [PASS] manifest 记录用户
  [PASS] manifest 记录 systemd-unit
  [PASS] 安装成功写入 evidence（evidence_add 已加载）
  [PASS] verify 通过且 redis_up=1
== 非受管同名锚点 fail-closed ==
  [PASS] 非受管同名锚点存在时拒绝覆盖且不修改原文件
== redis_up=0 时 verify 拒绝 ==
  [PASS] redis_up=0 时 verify 返回失败
== 安装失败自动回滚（curl 500 模拟自测/安全审计失败）==
  [PASS] 失败安装返回非 0
  [PASS] 回滚清理本次新建二进制/配置/unit/锚点
  [PASS] 回滚恢复 manifest 快照（无 redis 条目）
  [PASS] 回滚删除本次新建用户/组
  [PASS] 回滚保留备份目录
  [PASS] 审计日志记录 failed-rolled-back
== uninstall 清理 manifest 登记产物 ==
  [PASS] uninstall 返回 0
  [PASS] 卸载删除 manifest 登记的文件/unit/锚点
  [PASS] 卸载移除 manifest 中 redis 记录
  [PASS] 卸载前备份保留
== uninstall-core 白名单（允许内置 redis_exporter，拒绝未知 *_exporter）==
  [PASS] uninstall-core dry-run 允许内置 redis_exporter
  [PASS] uninstall-core 拒绝未知 evil_exporter 用户

[RESULT] 03-exporter-framework：PASS=28 FAIL=0
--------------------------------------------------------------
运行用例：04-uninstall-clean-batch
--------------------------------------------------------------
== 未安装/已卸载后再次 uninstall：安全拒绝 ==
  [PASS] 未安装/已卸载时 uninstall 拒绝执行（不盲目删除）
== clean.sh 临时清理契约（静态 + dry-run） ==
  [PASS] clean.sh 清理 Exporter 下载临时目录
  [PASS] clean.sh 清理 middleware-add 临时目录
  [PASS] clean.sh 清理 view 应用临时目录
  [PASS] clean.sh --dry-run 只预览不删除
  [PASS] clean.sh --dry-run 后备份文件数量不变
== jvm-batch-add 基础 dry-run（仅预览 jvm-add 调用，不写 jvm.tsv） ==
  [PASS] jvm-batch-add 基础 YAML dry-run 生成 jvm-add 命令

[RESULT] 04-uninstall-clean-batch：PASS=7 FAIL=0

==============================================================
 回归测试全部通过：4/4 个用例
==============================================================

~~~


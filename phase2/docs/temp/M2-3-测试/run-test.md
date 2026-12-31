~~~
root@SERVER3:/home/ops-monitoring-plan# bash /opt/opsplan/phase2/tests/run-tests.sh; echo RC=\$?
[拒绝] 存在 keep 标记，拒绝删除：/opt/opsplan/phase2/tests/.tmp/regression.BhkHd2
[跳过] /opt/opsplan/phase2/tests/.tmp/regression.BhkHd2（缺 CLEANUP_ALLOWED / 账本 A 行，或仍有 busy 记录；保留待人工处理）
[拒绝] 存在 keep 标记，拒绝删除：/opt/opsplan/phase2/tests/.tmp/regression.JtYpcr
[跳过] /opt/opsplan/phase2/tests/.tmp/regression.JtYpcr（缺 CLEANUP_ALLOWED / 账本 A 行，或仍有 busy 记录；保留待人工处理）
[拒绝] 存在 keep 标记，拒绝删除：/opt/opsplan/phase2/tests/.tmp/regression.qZr0mB
[跳过] /opt/opsplan/phase2/tests/.tmp/regression.qZr0mB（缺 CLEANUP_ALLOWED / 账本 A 行，或仍有 busy 记录；保留待人工处理）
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

== 测试工作根与清理（T2） ==
  [PASS] A1 默认根 rc=0
  [PASS] A1 输出 canonical 且目录存在
  [PASS] A2 不存在被拒 rc=10
  [PASS] A2 原因=不存在
  [PASS] A2 不是 normalize_root 拒绝
  [PASS] A3 普通文件被拒 rc=10
  [PASS] A3 原因=不是目录
  [PASS] A4 叶链接被拒 rc=10
  [PASS] A4 原因=符号链接
  [PASS] A4 对照：真实目录 rc=0
  [PASS] A5 顶层黑名单 rc=10
  [PASS] A5 命中 normalize_root
  [PASS] A5 点名 tmp
  [PASS] A5 不是「不存在」
  [PASS] A6 含空格被拒 rc=10
  [PASS] A6 原因=非法字符
  [PASS] A7 规范化逃逸被拒 rc=10
  [PASS] A7 原因=normalize_root
  [PASS] A7 不是「不存在」
  [PASS] A7 候选真实路径顶层为 /tmp
  [SKIP] A8 以 root 运行，权限位不生效，不可写判定无法复现（SKIP）
  [PASS] A9 /a/b ⊂ /a → 0
  [PASS] A9 /a/bc ⊄ /a/b → 1
  [PASS] A9 尾部斜杠不构成包含 → 1
  [PASS] A9 parent=/ → 1
  [PASS] A9 空值 → 1
  [PASS] A10 工作区在根下、basename 匹配、canonical 一致
  [PASS] A11 标记 5 行且初态 ACTIVE
  [PASS] A12(a) 空 TEST_WORKSPACE → 10
  [PASS] A12(a) rm 桩零调用
  [PASS] A12(b) 空 canonical → 10
  [PASS] A12(b) cleanup_workspace rc=10
  [PASS] A12(b) rm 未触碰工作区
  [PASS] A12(b) 账本零新增（无半行 A）
  [PASS] A12(c) 空工作区保留证据被拒 → 30
  [PASS] A12(c) 原因=workspace-empty
  [PASS] A12(c) 未创建任何证据目录
  [PASS] A13 / 被拒 rc=10
  [PASS] A13 rm 桩零调用
  [PASS] A13(b) / 的保留证据被拒 → 30
  [PASS] A13(b) 原因=workspace-outside
  [PASS] A13(b) 未创建证据目录
  [PASS] A14 无标记 crossrun → 10
  [PASS] A14 原因=标记
  [PASS] A15 归属不符 → 10
  [PASS] A15 原因=归属
  [PASS] A16 cleanup_workspace rc=20
  [PASS] A16 stderr 含 [失败]
  [PASS] A17 真实 EXIT trap 传播 20
  [PASS] A18 成功链 rc=0
  [PASS] A18 rm 参数只有单目标 rm -rf 与两类 rm -f
  [PASS] A18 rm -rf 目标不是工作根/证据根
  [PASS] A19(a) 失败保留 rc=0
  [PASS] A19(a) 命名含 -fail-
  [PASS] A19(a) 证据含 logs/audit.log
  [PASS] A19(b) 非零 rc 保留 rc=3
  [PASS] A19(b) 命名含 -error-
  [PASS] A19(c) KEEP 保留且 rc=0
  [PASS] A19(c) 命名含 -keep-
  [PASS] A20 meta.txt 九个键齐全
  [PASS] A20 meta workspace= 等于子进程 canon
  [PASS] A20 meta suffix=fail
  [PASS] A21 复制失败 rc=30
  [PASS] A21 提示原工作区不删除
  [PASS] A21 打印证据目录
  [PASS] A21 原工作区仍在
  [PASS] A21 已写 keep 标记
  [PASS] A21 标记回 ACTIVE
  [PASS] A22 成功链 rc=0
  [PASS] A22 .evidence 无新增
  [PASS] A22 工作区已删除
  [PASS] A23 KEEP 成功也保留 rc=0
  [PASS] A23 成功现场已保留
  [PASS] A24 未登记 inproc → 10
  [PASS] A24 标记不符 crossrun → 10
  [PASS] A24 keep 标记 → 10
  [PASS] A24 ACTIVE 且无账本 → 10
  [PASS] A25 第二个入口 31、解锁后 0
  [PASS] A26 受保护目录不被下轮清 rc=0
  [PASS] A26 打印 [跳过]
  [PASS] A26 A21 的现场仍在
  [PASS] A27(a) dst 不存在 → 30
  [PASS] A27(b) 临时路径父不存在 → 30
  [PASS] A27(c) meta.txt 已存在 → 30
  [PASS] A27(c) 既有 meta.txt 未被改写
  [PASS] A28 独立脚本可清理 rc=0
  [PASS] A28 目录已删
  [PASS] A29 未登记 → 10
  [PASS] A29 原因=未登记
  [PASS] A30 空工作根无告警
  [PASS] A30 无 [拒绝]
  [PASS] A30 无 [告警]
  [PASS] A30 无 [清理]
  [PASS] A31 登记丢失 → 10
  [PASS] A31 原因=因清理被拒
  [PASS] A32 首次 32、回收后可再取锁
  [PASS] A32 提示已回收
  [PASS] A33 链接目标不一致 → 20
  [PASS] A33 归属到 symlink-targets
  [PASS] A65 普通链接基线 → 0
  [PASS] A65 无换行告警
  [PASS] A34 通配符参数 → 10
  [PASS] A34 原因=通配符
  [PASS] A35 登记 rc=14（内部码）
  [PASS] A35 告警含 14
  [PASS] A35 mark_cleanup_allowed rc=0
  [PASS] A35 cleanup_workspace rc=0
  [PASS] A35 目录已回收
  [PASS] A36 不完整标记 → 10
  [PASS] A36 既有标记未被覆盖
  [PASS] A36 inproc 授权也 10
  [PASS] A37 幂等登记与注销边界正确
  [PASS] A37 两次登记只有 2 条记录
  [PASS] A38 非法 basename → 10
  [PASS] A38 提示人工删除
  [PASS] A38 目录仍在（不越权删）
  [PASS] A39 子进程因 keep 标记拒绝清理 → 10
  [PASS] A39 第二轮启动清理 rc=0
  [PASS] A39 告警数=0
  [PASS] A39 遗留目录被 [跳过]
  [PASS] A39 on_suite_exit 不含 cleanup 字样
  [PASS] A40 继承取锁 rc=0
  [PASS] A40 继承标志
  [PASS] A40 子进程取锁/解锁均 0
  [PASS] A40 子进程未释放父锁
  [PASS] A41 令牌不匹配 rc=0（脚本本身成功）
  [PASS] A41 子进程返回 31
  [PASS] A41 锁内容未被改写
  [PASS] A41 提示 pid 与锁路径
  [PASS] A42 继承令牌可跑 rc=0
  [PASS] A42 无令牌 → 31
  [PASS] A42 继承时不释放父锁
  [PASS] A42 无残留工作区
  [PASS] A43 crossrun 不删 ACTIVE（rc=0）
  [PASS] A43 打印 [跳过]
  [PASS] A43 ACTIVE 目录仍在
  [PASS] A44 转态 rc=0
  [PASS] A44 记 A rc=0
  [PASS] A44 启动清理 rc=0
  [PASS] A44 目录已删
  [PASS] A44 账本 A 行同时消失
  [PASS] A45 基线通过
  [PASS] A45 非关键文件被改 → 20
  [PASS] A45 归属到 contents
  [PASS] A46 悬空链接不报成功 → 10
  [PASS] A46 链接仍在
  [PASS] A47(a) 预置同名临时目录不影响登记
  [PASS] A47(a) 正式标记已发布
  [PASS] A47(b) 他人标记 → 10
  [PASS] A47(b) 他人标记未被覆盖
  [PASS] A48 直调授权 rc=10
  [PASS] A48 启动清理 rc=0
  [PASS] A48 打印 [跳过]
  [PASS] A48 目录仍在
  [PASS] A48 rm 桩零调用
  [PASS] A49 第一轮启动清理 rc=0
  [PASS] A49 告警数=1
  [PASS] A49 凭据已撤销并回退 ACTIVE
  [PASS] A49 账本记录已消失
  [PASS] A49 标记回 ACTIVE
  [PASS] A49 第二轮 [跳过]
  [PASS] A49 第二轮目录仍在
  [PASS] A50 prune rc=0
  [PASS] A50 只保留「CLEANUP_ALLOWED 且目录存在」的一条
  [PASS] A51① cp 失败 → 30
  [PASS] A51② rm 失败 → 20
  [PASS] A51③ 凭据写不进 → 10
  [PASS] A52 unlock 返回 1
  [PASS] A52 pid 与锁目录仍在
  [PASS] A52 告警含锁路径
  [PASS] A53(a) 清理 rc=20
  [PASS] A53(a) 严重提示
  [PASS] A53(a) 打印 A 整行原文
  [PASS] A53(a) 打印 B 整行原文
  [PASS] A53(a) 给出手工 rm -rf 命令
  [PASS] A53(a) 第二轮 [跳过]
  [PASS] A53(a) 第二轮目录仍在
  [PASS] A53(b) 第一轮 rc=0
  [PASS] A53(b) 告警数=1
  [PASS] A53(b) 下次启动仍会重试
  [PASS] A53(b) 账本 A 仍在
  [PASS] A53(b) 第二轮按批准删除成功
  [PASS] A53(b) A 行随之消失
  [PASS] A54 清理 rc=20
  [PASS] A54 告警：账本已撤销
  [PASS] A54 账本无该 canonical
  [PASS] A54 第二轮 [跳过]
  [PASS] A55 清理 rc=20
  [PASS] A55 严重提示
  [PASS] A55 第二轮仍 [跳过]
  [PASS] A55 第二轮目录仍在（fail-closed）
  [PASS] A56 sort 失败 → 20
  [PASS] A56 reason=manifest-sort
  [PASS] A57 readlink 失败 → 20
  [PASS] A57 reason=readlink
  [PASS] A58 sha256sum 失败 → 20
  [PASS] A58 归属到 contents
  [PASS] A59 测试成功+清理失败 → 20
  [PASS] A59 原始退出码=0
  [PASS] A59 清理退出码=20
  [PASS] A59 最终退出码=20
  [PASS] A59 现场=保留
  [PASS] A59 trap 体语句白名单 PASS
  [PASS] A60 (0,10)→10
  [PASS] A60 (1,0)→1
  [PASS] A60 (1,20)→20
  [PASS] A60 桩未真的删目录
  [PASS] A61 unlock 返回 1
  [PASS] A61 拒绝递归删除
  [PASS] A61 extra 仍在
  [PASS] A62 含换行文件名 → 20
  [PASS] A62 reason=newline-in-path
  [PASS] A63 链接目标含换行 → 20
  [PASS] A63 reason=newline-in-symlink-target
  [PASS] A64 register → 10
  [PASS] A64 inproc 删除 → 10
  [PASS] A64 标记未被改写
  [PASS] A64 crossrun 可删
  [PASS] A64 历史目录已删
  [PASS] A66 目标互换 → 20
  [PASS] A66 归因到具体链接
  [PASS] A67 .evidence 逃逸 → 30
  [PASS] A67 reason=evidence-escape
  [PASS] A67 链接目标下没有新建目录
  [PASS] A68(a) 非法行 → 跳过全部清理
  [PASS] A68(a) 账本不可用提示
  [PASS] A68(a) 候选未被删
  [PASS] A68(a) rm 桩零调用
  [PASS] A68(b) 账本是链接 → prune 14
  [PASS] A68(c) 账本是目录 → prune 14
  [PASS] A68(d) grep 返回 2 → 授权 10
  [PASS] A69 标记写失败后仍回收 → 0
  [PASS] A69 告警含归属标记写入失败
  [PASS] A69 工作根下无残留
  [PASS] A69 .evidence 无新增
  [PASS] A70 B 行阻断授权 → 10
  [PASS] A70 启动清理 [跳过]
  [PASS] A70 目录仍在
  [PASS] A70 prune 不剔 B 行

== 模块注册表（R 段） ==
  [PASS] R-04 字段数 6 → 62
  [PASS] R-04 字段数 8 → 62
  [PASS] R-04 报出行号
  [PASS] R-05 空字段 → 62
  [PASS] R-06 行尾 CR → 62
  [PASS] R-06 提示控制字符
  [PASS] R-07 重复 MODULE_ID → 63
  [PASS] R-07 报出两个行号
  [PASS] R-08 重复 CLI_CMD|CLI_SUB → 63
  [PASS] R-09 重复 MODULE_DIR → 63
  [PASS] R-10 重复 MODULE_CONF → 63（键为 MODULE_DIR）
  [PASS] R-10 文案键为 MODULE_DIR
  [PASS] R-11 两个无组件行 MODULE_CONF=- → 0
  [PASS] R-12 STATE=draft → 64
  [PASS] R-13 ACTIONS=install,deploy → 64
  [PASS] R-14 MODULE_ID=Redis → 64
  [PASS] R-15 enabled 目录不存在 → 64
  [PASS] R-16 MODULE_DIR=../ghost → 64
  [PASS] R-16 MODULE_DIR 绝对路径 → 64
  [PASS] R-16 MODULE_DIR 含反斜杠 → 64
  [PASS] R-17 reserved 目录不存在 → 0
  [PASS] R-18 同一动作同时出现在两种形状 → 65
  [PASS] R-19 exporter 的 list 出现在组件行 → 65
  [PASS] R-20 exporter 的 install 出现在无组件行 → 65
  [PASS] R-21 不同 CLI_CMD 同名动作 → 0
  [PASS] R-22 module.conf 缺失时加载仍成功
  [PASS] R-22 解析该单元 → 76
  [PASS] R-22 提示单元配置无效
  [PASS] R-24 被检查条数=2
  [PASS] R-24 目录与 ID 全部一致
  [PASS] R-28 ACTIONS=install,install → 64
  [PASS] R-28 文案含 ACTIONS
  [PASS] R-30 带组件行 MODULE_CONF=- → 64
  [PASS] R-30 文案含 MODULE_CONF
  [PASS] R-30 报出行号
  [PASS] R-31 MODULE_CONF 指向别的文件 → 64
  [PASS] R-31 文案要求等于 <MODULE_DIR>/module.conf
  [PASS] R-26 RES_P1_ALLOWED 与 paths.sh 逐名相等
  [PASS] R-26 RES_P1_ALLOWED 共 45 名
  [SKIP] R-03 注册表 chmod 000 → 61（当前环境 chmod 000 未生效：uid=unknown 的 DAC 覆盖或 MSYS 权限模拟；Linux 非 root 必须命中 61）
  [PASS] R-29 module.conf chmod 000 时加载仍成功
  [SKIP] R-29 解析该单元 → 76（当前环境 chmod 000 未生效：uid=unknown 的 DAC 覆盖或 MSYS 权限模拟；Linux 非 root 必须命中 76）
  [PASS] R-32① module.conf 是符号链接时加载成功
  [PASS] R-32① 解析该单元 → 76
  [PASS] R-32① 提示单元配置无效
  [PASS] R-32①′ module.conf 是符号链接时放行集加载返回 0
  [PASS] R-32①′ 提示该行按无效跳过
  [PASS] R-32①′ redis_exporter.service 未进放行集
  [PASS] R-32② MODULE_DIR 末级是符号链接 → 64
  [PASS] R-32② 指出必须是实体目录
  [PASS] R-32②′ MODULE_DIR 祖先分量是根内符号链接 → 0
  [PASS] R-32②′ 解析该单元仍成功
  [PASS] R-32②′ 解析结果含 redis

== 入口判定期（T 段：platform-ctl.sh 走真实入口） ==
  [PASS] T1 exporter list → 0
  [PASS] T1 输出含 [列表]
  [PASS] T1 输出含 redis_exporter
  [PASS] T2 exporter list redis → 0
  [PASS] T2 list redis 输出与 list 逐字节相同（组件被忽略）
  [PASS] T3 install redis --dry-run → 0
  [PASS] T3 含 [安装] 已加载模块
  [PASS] T3 不含 registry rc=
  [PASS] T3 dry-run 未在隔离根写入
  [PASS] T4 含 [校验] 已加载模块
  [PASS] T4 不含 registry rc=
  [PASS] T5 uninstall redis --dry-run → 0
  [PASS] T5 含 [卸载] 已加载模块
  [PASS] T5 含卸载计划
  [PASS] T5 不含 registry rc=
  [PASS] T5 dry-run 没有删除任何文件（目标本就不存在）
  [PASS] T6 exporter install → 1
  [PASS] T6 文案含 registry rc=72
  [PASS] T6 列出已登记组件
  [PASS] T7 exporter install nosuch → 1
  [PASS] T7 文案含 registry rc=73
  [PASS] T7 报出未登记组件
  [PASS] T8 exporter uninstall another → 1
  [PASS] T8 文案含 registry rc=74
  [PASS] T8 文案含该组件不支持 uninstall
  [PASS] T8 未进入卸载动作
  [PASS] T9 exporter install node_exporter → 1
  [PASS] T9 文案含 registry rc=73
  [PASS] T9 报出未登记组件 node_exporter
  [PASS] T10 monitored-host install → 1
  [PASS] T10 文案含 registry rc=75
  [PASS] T10 提示单元处于预留状态
  [PASS] T11 gateway verify → 1
  [PASS] T11 文案含 registry rc=75
  [PASS] T11 提示单元处于预留状态
  [PASS] T12 exporter（无动作）→ 0
  [PASS] T12 打印 platform-ctl 用法
  [PASS] T13 exporter restart redis → 1
  [PASS] T13 文案含 registry rc=71
  [PASS] T13 报出不支持的动作
  [PASS] T14 unknown-cmd install → 1
  [PASS] T14 文案含 registry rc=70
  [PASS] T14 报出未知命令
  [PASS] T14 补充 unknown-cmd 无动作 → 1
  [PASS] T14 补充文案含 registry rc=70
  [PASS] T14 补充不打印本入口用法
  [PASS] T15 install redis（module.conf 删除）→ 1
  [PASS] T15 文案含 registry rc=76
  [PASS] T15 提示该单元配置无效
  [PASS] T15 未进入安装动作
  [PASS] T15 another 仍通过 load_module
  [PASS] T15 another 未被判为单元配置无效
  [PASS] T16 损坏注册表下 exporter --help → 0
  [PASS] T16 打印入口帮助
  [PASS] T16 不含 registry rc=
  [PASS] T17 list 含 reserved 单元 → 0
  [PASS] T17 list 标出预留状态
  [PASS] T17 list 仍列出已启用单元
  [PASS] T17 list 不报配置无效
  [PASS] T17 install redisfuture → 1
  [PASS] T17 文案含 registry rc=75
  [PASS] T17 提示预留状态
  [PASS] T18 exporter install --bin /tmp/x redis → 1
  [PASS] T18 文案含 registry rc=73
  [PASS] T18 把 --bin 当作未登记组件
  [PASS] T18 提示选项须放在组件名之后
  [PASS] T18 未进入安装动作
  [PASS] R-01 真实 deploy exporter list → 0
  [PASS] R-01 列出 redis_exporter
  [PASS] R-02 注册表缺失 → 1
  [PASS] R-02 报出缺失路径
  [PASS] R-02 文案含 registry rc=60
  [PASS] R-27 --help → 0
  [PASS] R-27 --help 打印用法
  [PASS] R-27 --help 不含 registry rc=
  [PASS] R-27 无参数 → 0
  [PASS] R-27 无参数打印用法
  [PASS] R-27 无参数不含 registry rc=
  [PASS] R-27 exporter --help → 0
  [PASS] R-27 exporter --help 打印入口帮助
  [PASS] R-27 exporter --help 不含 registry rc=
  [PASS] R-23 命令集三方一致（usage==route_exec==注册表）：exporter
  [PASS] R-23 动作集一致（usage==注册表 ACTIONS 并集）
  [PASS] R-23 组件集一致（usage==注册表 CLI_SUB）
  [PASS] R-25 发布清单齐全（Core 7 + 入口 3 + 注册表 1 + Adapter 7 + redis 模块 7）
  [PASS] R-25 deploy/registry/ 之外无注册表副本

== systemd Adapter 与调用方谓词（R-33） ==
  [PASS] R-33 is-active active/0（真）：Adapter rc=0「active」/ 谓词 rc=0
  [PASS] R-33 is-active inactive/3（假）：Adapter rc=0「inactive」/ 谓词 rc=1
  [PASS] R-33 is-active failed/3（假）：Adapter rc=0「failed」/ 谓词 rc=1
  [PASS] R-33 is-active unknown/4（假）：Adapter rc=0「unknown」/ 谓词 rc=1
  [PASS] R-33 is-active 空 stdout/1（假）：Adapter rc=2「」/ 谓词 rc=1
  [PASS] R-33 is-active 空 stdout/2（假）：Adapter rc=2「」/ 谓词 rc=1
  [PASS] R-33 is-enabled enabled/0（真）：Adapter rc=0「enabled」/ 谓词 rc=0
  [PASS] R-33 is-enabled disabled/1（假）：Adapter rc=0「disabled」/ 谓词 rc=1
  [PASS] R-33 is-enabled static/0（真）：Adapter rc=0「static」/ 谓词 rc=0
  [PASS] R-33 is-enabled masked/1（假）：Adapter rc=0「masked」/ 谓词 rc=1
  [PASS] R-33 fragment_path：0 + 路径
  [PASS] R-33 fragment_path：查询失败 → 2
  [PASS] R-33 fragment_path：未加载 → 0 + 空串
  [PASS] R-33 fragment_path：空 unit → 2
  [PASS] R-33 变更类 daemon-reload(rc=0)：rc=0 原样透传
  [PASS] R-33 变更类 enable(rc=0)：rc=0 原样透传
  [PASS] R-33 变更类 restart(rc=0)：rc=0 原样透传
  [PASS] R-33 变更类 disable --now(rc=0)：rc=0 原样透传
  [PASS] R-33 变更类 reload(rc=0)：rc=0 原样透传
  [PASS] R-33 变更类 daemon-reload(rc=3)：rc=3 原样透传
  [PASS] R-33 变更类 enable(rc=3)：rc=3 原样透传
  [PASS] R-33 变更类 restart(rc=3)：rc=3 原样透传
  [PASS] R-33 变更类 disable --now(rc=3)：rc=3 原样透传
  [PASS] R-33 变更类 reload(rc=3)：rc=3 原样透传
  [PASS] R-33 disable --now 一次调用（未拆成 disable + stop）
  [PASS] R-33 缺 systemctl：available=1、is_active/is_enabled/谓词均 2
  [PASS] R-33 结构 加载：_adapter 循环含 systemd.sh
  [PASS] R-33 结构 加载：source ADAPTER_DIR/systemd.sh
  [PASS] R-33 结构 is-active #1 backup.sh:47
  [PASS] R-33 结构 is-active #2 backup.sh:127
  [PASS] R-33 结构 is-active #3 preflight.sh:62
  [PASS] R-33 结构 is-active #4 preflight.sh:99
  [PASS] R-33 结构 is-active #5 security.sh:41
  [PASS] R-33 结构 is-active #6 install-exporter.sh:349
  [PASS] R-33 结构 is-active #7 install-exporter.sh:500
  [PASS] R-33 结构 is-active #8 install-exporter.sh:658
  [PASS] R-33 结构 is-enabled #1 backup.sh:48
  [PASS] R-33 结构 is-enabled #2 preflight.sh:74
  [PASS] R-33 结构 零残留 backup.sh systemctl is-active
  [PASS] R-33 结构 零残留 preflight.sh systemctl is-active
  [PASS] R-33 结构 零残留 security.sh systemctl is-active
  [PASS] R-33 结构 零残留 install-exporter.sh is-active
  [PASS] R-33 结构 零残留 backup.sh systemctl is-enabled
  [PASS] R-33 结构 零残留 preflight.sh systemctl is-enabled
  [PASS] R-33 汇总：真值表 + 加载点 + 10 处结构断言 + 缺命令 + rc 透传全部通过

== identity Adapter 与 detect_worker_group 守卫（R-34） ==
  [PASS] R-34 user_exists 存在：rc=0
  [PASS] R-34 user_exists 不存在：rc=1
  [PASS] R-34 user_exists 无法判定(127)：rc=2
  [PASS] R-34 group_exists 存在：rc=0
  [PASS] R-34 group_exists 不存在(getent 2)：rc=1
  [PASS] R-34 group_exists 无法判定(getent 1)：rc=2
  [PASS] R-34 group_for_user 主组名单行无空格：0 +「redis」
  [PASS] R-34 group_for_user 底层失败 → 2：rc=2
  [PASS] R-34 group_for_user 空入参 → 2：rc=2
  [PASS] R-34 group_for_user 空输出 → 2：rc=2
  [PASS] R-34 group_for_user 多词脏值 → 2（解析失败）：rc=2
  [PASS] R-34 create_system_user(rc=3)：rc=3 原样透传
  [PASS] R-34 create_system_user(rc=9)：rc=9 原样透传
  [PASS] R-34 create_group(rc=3)：rc=3 原样透传
  [PASS] R-34 create_group(rc=9)：rc=9 原样透传
  [PASS] R-34 delete_user(rc=3)：rc=3 原样透传
  [PASS] R-34 delete_user(rc=9)：rc=9 原样透传
  [PASS] R-34 delete_group(rc=3)：rc=3 原样透传
  [PASS] R-34 delete_group(rc=9)：rc=9 原样透传
  [PASS] R-34 useradd 参数逐字（--no-create-home / --shell / --gid 顺序不变）
  [PASS] R-34 结构 lib.sh 守卫抽取 2 行（213-214 形态可定位）
  [PASS] R-34 结构 lib.sh：declare -F linux_identity_* 恰 2 处
  [PASS] R-34 守卫① 未加载 Adapter 走内置回退（F=no，结果 redis）
  [PASS] R-34 守卫② 已加载 Adapter 走适配层（F=yes，结果 redis）
  [PASS] R-34 守卫② 已加载 Adapter：多词脏值归一为空（G=[]）
  [PASS] R-34 守卫② 对照：未加载 Adapter 时脏值原样带出（G=[redis dirty]）
  [PASS] R-34 守卫③ set -euo pipefail 下 group_for_user=2 不中止（G=[] 且 SURVIVED）
  [PASS] R-34 detect_worker_group：set -e 下不中止、单行无空格、与未加载 Adapter 一致（redis）
  [PASS] R-34 结构 preflight 用户存在判定
  [PASS] R-34 结构 preflight 组存在判定
  [PASS] R-34 结构 preflight 用户查不出即停
  [PASS] R-34 结构 preflight 组查不出即停
  [PASS] R-34 结构 preflight 创建组
  [PASS] R-34 结构 preflight 创建用户
  [PASS] R-34 结构 entry 删除用户
  [PASS] R-34 结构 entry 删除组
  [PASS] R-34 结构 backup 回滚删用户
  [PASS] R-34 结构 backup 回滚删组
  [PASS] R-34 结构 加载：_adapter 循环含 identity.sh
  [PASS] R-34 结构 加载：source ADAPTER_DIR/identity.sh
  [PASS] R-34 结构 零残留 preflight 直接 groupadd
  [PASS] R-34 结构 零残留 preflight 直接 useradd
  [PASS] R-34 结构 零残留 entry 直接 userdel
  [PASS] R-34 结构 零残留 entry 直接 groupdel
  [PASS] R-34 结构 零残留 entry 直接 id 判定
  [PASS] R-34 结构 零残留 backup 直接 userdel
  [PASS] R-34 结构 零残留 backup 直接 groupdel
  [PASS] R-34 负向：manifest 未登记 user/group → userdel/groupdel 未调用（uninstall rc=0）
  [PASS] R-34 汇总：7 函数透传 + 两条守卫分支 + set -e 兼容 + 结构 + 负向全部通过

== filesystem Adapter 与 D1 属主口径（R-35） ==
  [PASS] R-35 五函数各 1 处定义（C 组 5 个，无缺失/重复）
  [PASS] R-35 fs_mode 真实文件：0 +「644」，调用形 stat -c %a <path>
  [PASS] R-35 fs_mode stat 失败：rc=2 且 stdout 为空
  [PASS] R-35 fs_owner 真实文件：0 +「0:0」，调用形 stat -c %u:%g <path> 且不带 -L
  [PASS] R-35 fs_owner stat 失败：rc=2 且 stdout 为空
  [PASS] R-35 fs_owner 非 uid:gid 伪值 → 2 且不输出伪值（D1）
  [PASS] R-35 空入参：mode/owner/chmod/install_file 均 rc=2
  [PASS] R-35 fs_chmod 成功：0 + 参数逐字 chmod 640 <path>
  [PASS] R-35 fs_chmod 失败注入 rc=1：原样透传且不产出 stdout
  [PASS] R-35 fs_chown 成功：0 + 参数逐字 chown 0:0 <path>
  [PASS] R-35 fs_chown 失败注入 rc=1：原样透传且不产出 stdout
  [PASS] R-35 fs_install_file 成功：0 + 参数与顺序 install -m <mode> <src> <dst>
  [PASS] R-35 fs_install_file 失败注入 rc=1：原样透传且不产出 stdout
  [PASS] R-35 结构 加载：_adapter 循环含 filesystem.sh
  [PASS] R-35 结构 加载：source ADAPTER_DIR/filesystem.sh
  [PASS] R-35 结构 security.sh 权限取值走 Adapter
  [PASS] R-35 结构 security.sh 属主取值走 Adapter
  [PASS] R-35 结构 security.sh 判等对象 0:0
  [PASS] R-35 结构 systemd.sh unit 644 走 Adapter
  [PASS] R-35 结构 redis/install.sh secrets 700 走 Adapter
  [PASS] R-35 结构 redis/install.sh 临时配置 600 走 Adapter
  [PASS] R-35 结构 artifact.sh 运行时目录 755 走 Adapter
  [PASS] R-35 结构 artifact.sh 解压目录 700 走 Adapter
  [PASS] R-35 结构 artifact.sh:18 离线二进制调用点（N1）
  [PASS] R-35 结构 artifact.sh:80 解压后二进制调用点（N1）
  [PASS] R-35 结构 backup.sh 备份目录 700 走 Adapter
  [PASS] R-35 结构 backup.sh 回滚恢复二进制
  [PASS] R-35 结构 backup.sh 回滚恢复配置
  [PASS] R-35 结构 backup.sh 回滚恢复 unit
  [PASS] R-35 结构 backup.sh 回滚恢复锚点文件
  [PASS] R-35 结构 entry 卸载回滚恢复二进制
  [PASS] R-35 结构 entry 卸载回滚恢复配置
  [PASS] R-35 结构 entry 卸载回滚恢复 unit
  [PASS] R-35 结构 零残留 security.sh 直接 stat -c
  [PASS] R-35 结构 零残留 security.sh 直接 chmod
  [PASS] R-35 结构 零残留 security.sh 名字口径 %U:%G
  [PASS] R-35 结构 零残留 security.sh root:root
  [PASS] R-35 结构 零残留 systemd.sh 直接 chmod
  [PASS] R-35 结构 零残留 artifact.sh 直接 chmod
  [PASS] R-35 结构 零残留 artifact.sh 直接 install -m
  [PASS] R-35 结构 零残留 backup.sh 直接 chmod
  [PASS] R-35 结构 零残留 backup.sh 直接 install -m
  [PASS] R-35 结构 零残留 redis/install.sh 直接 chmod
  [PASS] R-35 结构 零残留 entry 直接 install -m
  [PASS] R-35 D1 抽取 security.sh 属主取值+审计文案 2 行
  [PASS] R-35 D1 unknown 兜底：linux_fs_owner=2 时文案为 unknown、set -e 下不中止
  [PASS] R-35 D1 成功路径：文案为 0:0 且标明期望 0:0
  [PASS] R-35 汇总：5 函数逐函数映射 + 3 条负向 + 结构 + D1 口径全部通过

== path Adapter、锚点信任门与回滚六态（R-36） ==
  [PASS] R-36 六函数各 1 处定义（D 组 6 个，无缺失/重复）
  [PASS] R-36 结构 加载：_adapter 循环含 path.sh
  [PASS] R-36 结构 加载：source ADAPTER_DIR/path.sh
  [PASS] R-36 结构 安装建链改走 ensure
  [PASS] R-36 结构 安装建链后紧接 1-c 复核（传 "$unit"）
  [PASS] R-36 结构 安装回滚改走 ensure
  [PASS] R-36 结构 安装回滚后紧接 1-c 复核
  [PASS] R-36 结构 卸载回滚改走 ensure
  [PASS] R-36 结构 卸载回滚后紧接 1-c 复核
  [PASS] R-36 结构 安装入口信任门 1 行调用
  [PASS] R-36 结构 卸载入口信任门 1 行调用
  [PASS] R-36 结构 卸载删除改走 remove_exact
  [PASS] R-36 结构 回滚三态：目标不符记 rm-anchor-target-mismatch
  [PASS] R-36 结构 回滚三态：异物记 rm-anchor-foreign
  [PASS] R-36 结构 回滚 file 态拒绝写穿
  [PASS] R-36 结构 1-c 新 token restore-symlink-owner
  [PASS] R-36 零残留 path.sh 无 die/exit（契约 §2.1 第 1 条）
  [PASS] R-36 零残留 systemd.sh 无裸 ln -sfn
  [PASS] R-36 零残留 backup.sh 无裸 ln -sfn
  [PASS] R-36 零残留 security.sh 无裸 readlink
  [PASS] R-36 零残留 preflight.sh 无裸 is_symlink 判定
  [PASS] R-36 零残留 entry 仅保留自定位 readlink（设计 §1.4 不迁）
  [PASS] R-36 ensure 不存在 → 建链（0 + 真实链接）
  [PASS] R-36 ensure 同目标 → 幂等 0（不调用 ln，恰 2 次判定）
  [PASS] R-36 ensure 指向他处 → 1 且既有条目不被改动
  [PASS] R-36 ensure 同名普通文件 → 1 且不覆盖
  [PASS] R-36 ⑦ ensure 竞态：ln 失败 → 1 且并发写入的条目未被覆盖
  [PASS] R-36 remove_exact 不存在 → 0
  [PASS] R-36 remove_exact 目标不符 → 1 且不删
  [PASS] R-36 remove_exact 删除失败 → 1（rm 注入失败，条目未被删）
  [PASS] R-36 ⑧-a 链接→链接：删该路径的链接、两个目标都在、复核不一致 → 1
  [PASS] R-36 ⑧-b 链接→普通文件：该目录项被 unlink、硬链接仍可读、复核不一致 → 1
  [SKIP] R-36 ⑧-b 说明：本场景删掉的是他人拥有的普通文件目录项（数据本体经硬链接仍在），不得表述为「只删符号链接」
  [PASS] R-36 realpath：-e 用于存在路径、-m 用于缺失路径，均 0 + 绝对路径
  [PASS] R-36 realpath 不混用：-e 与 -m 各自只出现在对应函数的调用上
  [PASS] R-36 realpath 失败 → 2（不折叠成 1/0）
  [PASS] R-36 ①-② 回滚 file 态：普通文件不被删，install 覆盖恢复、errs 为空
  [SKIP] R-36 ① 回滚 file + 锚点已被安装改成链接：需真实符号链接（S1/Linux）
  [PASS] R-36 ④ 回滚 symlink 态 + 仍指向 T：不删、ensure 幂等、errs 为空、rc=0
  [SKIP] R-36 ③ symlink + 锚点指向 P（先删后按 T 重建）：需真实链接的两次不同 readlink（S1/Linux）
  [SKIP] R-36 ⑤ symlink + 锚点指向他处（不删、ensure 拒绝、errs 含 restore-symlink）：需真实链接（S1/Linux）
  [PASS] R-36 ⑥ 回滚 none 态 + 并发异物：不删、记 rm-anchor-foreign、rc=1
  [PASS] R-36 ⑨a 锚点目录 777：拒绝、首个不合规层级为锚点目录、锚点未创建
  [PASS] R-36 ⑨b 仅父目录 777：拒绝，首个不合规层级为父目录（父链已纳入）
  [PASS] R-36 ⑨c 仅更高祖先 777：拒绝，首个不合规层级为更高祖先
  [PASS] R-36 ⑨d 父目录 1777 sticky：放行并完成安装
  [PASS] R-36 ⑨e stat 失败：拒绝（fail-closed，未当作「不存在」跳过）
  [PASS] R-36 ⑨f 全链 755/0:0：放行并完成安装
  [PASS] R-36 ⑨g 锚点属主 65534:65534：安装拒绝、锚点未被删除/覆盖
  [PASS] R-36 ⑪a 卸载侧同一对门：属主不可信 → 拒绝且 manifest 未被移除
  [PASS] R-36 ⑪b 卸载侧目录链 777：拒绝、锚点仍在、manifest 未被移除
  [PASS] R-36 ⑨h 条目门 helper：锚点存在且属主 0:0 → 放行（rc=0）
  [SKIP] R-36 ⑨h 端到端（锚点已存在、属主受信、ensure 幂等 + 1-c 放行）：需真实符号链接（S1/Linux）
  [SKIP] R-36 ⑨k 安装非 0 端到端（1-c 失败必须让安装失败）：本机副本为适配无符号链接已跳过 1-c 复核 → 归 S1/Linux
  [SKIP] R-36 ⑨m 真机端到端复核时序（真实链接 + PATH 包装 readlink 返回后 rm 掉锚点）：Linux 真机，与 ⑨j 桩序列互不替代
  [SKIP] R-36 ⑩ Linux 真机锚点目录链 ls -ld / /etc /etc/systemd /etc/systemd/system：硬闸门 E-3 未取得（Linux）
  [SKIP] R-36 ⑫ Linux 真实替换竞态（PATH 包装 readlink + 真实 rm/重建）：不可 SKIP 项归 Linux 真机
  [PASS] R-36 ⑨i ensure 幂等 + 1-c 复核：属主不可信 → 1、calls.log 恰 4 行、锚点未被创建/删除
  [PASS] R-36 ⑨i 对照：属主 0:0 → 复核放行（rc=0）
  [PASS] R-36 ⑨j 复核时锚点已消失：ensure rc=0 → 复核 1、calls.log 恰 3 行（未再 readlink）
  [PASS] R-36 ⑨k linux_fs_owner 失败：复核 1（fail-closed，未当作「不存在」跳过）
  [PASS] R-36 ⑨l 回滚点复核失败仍继续：errs 含 restore-symlink-owner、manifest 已 cp -a、daemon-reload 已执行、calls.log 恰 4 行
  [PASS] R-36 汇总：六函数映射 + 回滚态 + 竞态 + 三道信任门（含 skip 清单）

== openresty Adapter 与 lib.sh 委托守卫（R-37） ==
  [PASS] R-37 三函数各 1 处定义（E 组 3 个，无缺失/重复）
  [PASS] R-37 结构 加载循环含 openresty.sh（path.sh 之后、archive.sh 之前）
  [PASS] R-37 结构 source openresty.sh 在 systemd.sh 之后（:60 → :64，依赖 is_active）
  [PASS] R-37 结构 detect_conf_dir 守卫逐字（委托 + 原样透传 rc）
  [PASS] R-37 结构 reload_openresty 守卫逐字（委托 + 原样透传 rc）
  [PASS] R-37 结构 detect_conf_dir 守卫是函数体第一行
  [PASS] R-37 结构 reload_openresty 守卫是函数体第一行
  [PASS] R-37 结构 回退体保留 detect_conf_dir 三候选逐字（一行未删）
  [PASS] R-37 结构 回退体保留 systemctl reload 一路
  [PASS] R-37 结构 回退体保留 openresty -s reload 一路
  [PASS] R-37 结构 reload 用 Adapter 的 is_active 谓词（不读 --quiet）
  [PASS] R-37 结构 test 固定 -t 且不产生 stdout 值
  [PASS] R-37 ③ lib.sh 内 systemctl is-active 残留恰 1 处（:226），位于 reload_openresty 委托守卫（:225）之后 → 加载 Adapter 后不可达
  [PASS] R-37 ① 回退分支：三候选优先级 + 全缺失→1 + reload 四态与现状一致
  [PASS] R-37 ① 回退分支调用序逐条命中（含 systemctl reload 失败后回落 -s reload）
  [PASS] R-37 ② 委托分支：检测优先级与 reload 三路汇总与回退逐条同值
  [PASS] R-37 ② 委托分支调用序逐条命中（is_active 谓词替代裸 --quiet 判定）
  [PASS] R-37 ③ 哨兵模式：detect 取 Adapter 的 stdout、reload 原样透传 rc=7（委托确实发生）
  [PASS] R-37 ③ 哨兵模式未触达真实命令（calls.log 为空，排除「碰巧同结果」）
  [PASS] R-37 ④ openresty_test rc0 → 0（逐值透传，不折叠）
  [PASS] R-37 ④ openresty_test rc1 → 1（逐值透传，不折叠）
  [PASS] R-37 ④ openresty_test rc2 → 2（逐值透传，不折叠）
  [PASS] R-37 ④ openresty_test missing → 127（逐值透传，不折叠）
  [PASS] R-37 ④ 桩记录收到 -t 参数（校验的是配置而非 reload）
  [PASS] R-37 汇总：3 函数 + 加载点 + 两处守卫 + 回退/委托/哨兵三径 + test 逐值透传
== A14：manifest_validate_record 调用点守门（S6） ==
A14-1 total=2 matched=2
A14-3 0 命中
A14-3b 0 命中
A14-4 破法样张确认：转义竖线式 0 命中
A14 PASS
  [PASS] A14 守门：调用点判返回码且不吞失败（rc=0）

[RESULT] platform-safety：PASS=620 FAIL=0 SKIP=12
[清理] 目标=/opt/opsplan/phase2/tests/.tmp/regression.wFj969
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

[RESULT] online-install：PASS=9 FAIL=0 SKIP=0
[清理] 目标=/opt/opsplan/phase2/tests/.tmp/regression.AVbHHC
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
  [PASS] 保留其他模块记录：^file|/opt/opsplan/phase2/tests/.tmp/regression.PAZokl/mixed-root/etc/other-file|
  [PASS] 保留其他模块记录：^symlink|/opt/opsplan/phase2/tests/.tmp/regression.PAZokl/external-systemd/node_exporter.service|/opt/opsplan/phase2/tests/.tmp/regression.PAZokl/mixed-root/etc/other-target$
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
== M 段：记录级校验器与放行集 ==
  [PASS] M-02 注册表缺失 → 卸载失败且未删文件
  [PASS] M-03 reserved 行不参与放行集 → 卸载失败且未删文件
  [PASS] M-04 删掉注册表行后不再按目录扫描 → 卸载失败
  [PASS] M-05 未登记模块的 systemd-unit 记录被拒绝（不再扫目录放行）
  [PASS] M-06 file 正例
  [PASS] M-06 file 负例（越界）
  [PASS] M-06 dir 正例
  [PASS] M-06 dir 负例（含 ..）
  [PASS] M-06 symlink 正例
  [PASS] M-06 symlink 负例（目标越界）
  [PASS] M-06 systemd-unit 正例
  [PASS] M-06 systemd-unit 负例
  [PASS] M-06 user 正例
  [PASS] M-06 user 负例
  [PASS] M-06 group 正例
  [PASS] M-06 group 负例
  [PASS] M-06 ufw 正例
  [PASS] M-06 ufw 负例
  [PASS] M-06 iptables 正例
  [PASS] M-06 iptables 负例
  [PASS] M-06 docker-image 正例
  [PASS] M-06 docker-image 负例
  [PASS] M-06 docker-network 正例
  [PASS] M-06 docker-network 负例
  [PASS] M-06 cron 正例
  [PASS] M-06 cron 负例
  [PASS] M-06 未知类型负例
  [PASS] M-07 未载入放行集 → 1
  [PASS] M-07 作用域非法 → 1
  [PASS] M-08① node_exporter.service 放行
  [PASS] M-08② monitoring-nat-exclude.service 放行
  [PASS] M-08③ user node_exporter 放行
  [PASS] M-08④ group node_exporter 放行
  [PASS] M-08⑤ evil_exporter.service 拒绝
  [PASS] M-08⑥ user evil 拒绝
  [PASS] M-08⑦ group evil 拒绝
  [PASS] M-08b 删掉 redis 行后 redis_exporter.service 拒绝
  [PASS] M-11 放行集是关联数组且带点号键可命中
  [PASS] M-13 空作用域 → 1
  [PASS] M-13 MV_NOFS=1 配 manifest 作用域 → 1
  [PASS] M-09 resources_load 前后 MANIFEST_ALLOW_* 逐字节相同，且 manifest 作用域仍拒绝 redis_exporter.service
  [PASS] M-10① 正序：manifest 作用域拒绝 redis_exporter.service
  [PASS] M-10② 正序：resource 作用域放行 redis_exporter.service
  [PASS] M-10③ 反序：resource 作用域仍放行 redis_exporter.service
  [PASS] M-10④ 反序：manifest 作用域仍拒绝 redis_exporter.service
  [SKIP] M-12 module.conf chmod 000 后入口拒绝（当前环境 chmod 000 未生效：uid=unknown 的 DAC 覆盖或权限模拟；Linux 非 root 必须命中）
  [PASS] M-14 前置：redis 安装成功
  [PASS] M-14 another_exporter.service 在 Manifest 放行集内（不按 ACTIONS 过滤）
  [PASS] M-14 another 行不阻碍 redis 卸载（rc=0 且二进制已删）

[RESULT] manifest：PASS=71 FAIL=0 SKIP=1
[清理] 目标=/opt/opsplan/phase2/tests/.tmp/regression.PAZokl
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
[清理] 目标=/opt/opsplan/phase2/tests/.tmp/.tar-test.fThmNg
[结束] 原始退出码=0
[结束] 清理退出码=0
[结束] 最终退出码=0
[结束] 现场=已删除
[测试组通过] tar-safety（纯 Bash + GNU tar）

==============================================================
测试组：signals（INT/TERM/HUP 回滚）
==============================================================
== 信号 TERM ==
  [PASS] TERM 信号后退出码为 1
  [PASS] TERM 信号写入审计（含信号名）
  [PASS] TERM 信号后本次产物已回滚清理
  [PASS] TERM 信号回滚只执行一次（审计 1 条）
  [PASS] TERM 送达证据存在、目标一致（method=proc-status，target=898877）
== 信号 INT ==
  [PASS] INT 信号后退出码为 1
  [PASS] INT 信号写入审计（含信号名）
  [PASS] INT 信号后本次产物已回滚清理
  [PASS] INT 信号回滚只执行一次（审计 1 条）
  [PASS] INT 送达证据存在、目标一致（method=proc-status，target=899158）
== 信号 HUP ==
  [PASS] HUP 信号后退出码为 1
  [PASS] HUP 信号写入审计（含信号名）
  [PASS] HUP 信号后本次产物已回滚清理
  [PASS] HUP 信号回滚只执行一次（审计 1 条）
  [PASS] HUP 送达证据存在、目标一致（method=proc-status，target=899439）

[RESULT] signals：PASS=15 FAIL=0 SKIP=0
[清理] 目标=/opt/opsplan/phase2/tests/.tmp/regression.iVRSyu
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
  [PASS] 属主非 0:0 被安全审计拒绝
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
== resources.conf 解析与校验（D 段） ==
  [PASS] D-04① RES_ID 大写开头 → 1 → rc=1
  [PASS] D-04② RES_ID 重复 → 1 且报出第 3 行
  [PASS] D-05 TYPE=volume → 1 → rc=1
  [PASS] D-06① TARGET 含通配符 → 1 → rc=1
  [PASS] D-06② TARGET 含 .. → 1 → rc=1
  [PASS] D-06③ 字段里多一个竖线（8 字段）→ 1 → rc=1
  [PASS] D-07① TARGET=$P1_NOPE/x → 2 → rc=2
  [PASS] D-07② TARGET=${INV:NO_SUCH_KEY} → 2 → rc=2
  [PASS] D-08① AFTER 引用不存在的 RES_ID → 3 → rc=3
  [PASS] D-08② AFTER 成环 a→b→a → 3 → rc=3
  [PASS] D-09① DELETE=drop → 1 → rc=1
  [PASS] D-09② OWNERSHIP=own → 1 → rc=1
  [PASS] D-10a① create+manual → 0 → rc=0
  [PASS] D-10a② create+keep → 1 → rc=1
  [PASS] D-10b① ensure+keep → 0 → rc=0
  [PASS] D-10b② ensure+manual → 1 → rc=1
  [PASS] D-10c① adopt+exact → 0 → rc=0
  [PASS] D-10c② adopt+keep → 1 → rc=1
  [PASS] D-10c③ adopt+manual → 1 → rc=1
  [PASS] D-10d① shared+keep → 0 → rc=0
  [PASS] D-10d② shared+exact → 1 → rc=1
  [PASS] D-10d③ shared+manual → 1 → rc=1
  [PASS] D-11 dir|$P1_ROOT → 1 → rc=1
  [PASS] D-12① resources.sh 不含 source/eval/点命令
  [PASS] D-12② redis/resources.conf 不含 $(、反引号、分号、双与号
  [PASS] D-13 RES_P1_ALLOWED 与 paths.sh 逐名相等（45 个）
  [PASS] D-14 AFTER=@exporter-framework → 0 → rc=0
  [PASS] D-15① resources.conf 缺失 → 5 且 RES_ERROR=RES_MISSING
  [PASS] D-15② resources.conf 为 0 字节 → 5 且 RES_ERROR=RES_EMPTY（文案写 0 条）
  [PASS] D-15③ resources.conf 是符号链接 → 5 且 RES_ERROR=RES_MISSING
  [SKIP] D-15④ resources.conf chmod 000 后仍可读（uid=unknown 的 DAC 覆盖或 MSYS 权限模拟），无法取证
  [PASS] D-15⑤ 非法行（缺字段）→ 1 且文案含第 2 行
  [PASS] D-17① systemd-unit|redis_exporter.service（自身）→ 0 → rc=0
  [PASS] D-17② systemd-unit|other_exporter.service（他人）→ 4 → rc=4
  [PASS] D-18 resources_load 前后 MANIFEST_ALLOW_* 快照逐字节相同
  [PASS] D-19① rc=1：返回码精确为 1 且 MV_* 已恢复
  [PASS] D-19② rc=2：返回码精确为 2 且 MV_* 已恢复
  [PASS] D-19③ rc=3：返回码精确为 3 且 MV_* 已恢复
  [PASS] D-19④ rc=4：返回码精确为 4（未被覆盖成 0/1/空）且 MV_* 已恢复
  [PASS] D-19⑤ rc=5：形态判定处提前返回，MV_* 未被改动
  [PASS] D-20① 内置名 create|exact → 1 且文案含「内置」
  [PASS] D-20② 内置名 shared|keep → 0 → rc=0
  [PASS] D-21① symlink 的 EXTRA 没有对应 file 记录 → 1 → rc=1
  [PASS] D-21② symlink 的 TARGET 父目录不是锚点目录 → 1 → rc=1
  [PASS] D-22① TYPE=ufw → 1 → rc=1
  [PASS] D-22② TYPE=iptables → 1 → rc=1
  [PASS] D-22③ TYPE=docker-image → 1 → rc=1
  [PASS] D-22④ TYPE=docker-network → 1 → rc=1
  [PASS] D-22⑤ TYPE=cron → 1 → rc=1
  [PASS] D-01 直调 redis/resources.conf → rc=0 且 RES_COUNT=7

== --bin-sha256 与资源声明缺文件语义（E 段） ==
  [PASS] E-00 --bin-sha256 显式空值 → 1、提示缺少取值、无写入
  [PASS] E-01 --bin-sha256 abc → 1 且根目录无二进制写入
  [PASS] E-02 64 位大写 hex 归一化后校验通过（安装 rc=0）
  [PASS] E-03 SHA256 不匹配 → 1 且不留下二进制
  [PASS] D-02 安装后 Manifest 与 7 条资源声明逐行对应（行数=7）
  [PASS] D-03a① resources.conf 缺失时 install → 0 且打印 [注意]
  [PASS] D-03a② resources.conf 缺失时 verify → 0 且打印 [注意]
  [PASS] D-03b① resources.conf 缺失时 uninstall → 1、拒绝卸载、不删文件
  [PASS] D-03b② resources.conf 截断为 0 字节 → 1、文案区分「0 条」、不删文件
  [PASS] D-03b③ resources.conf 换成符号链接 → 1、拒绝卸载、不删文件
  [PASS] D-16 严格模式拒绝指向根外的符号链接（对照=0，链接记录被拒绝 rc=1）

[RESULT] 03-exporter-framework：PASS=90 FAIL=0 SKIP=1
[清理] 目标=/opt/opsplan/phase2/tests/.tmp/regression.QfeDFl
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

[RESULT] rollback-failures：PASS=10 FAIL=0 SKIP=0
[清理] 目标=/opt/opsplan/phase2/tests/.tmp/regression.PK3aKi
[测试组通过] rollback-failures（exit 3 失败注入）

==============================================================
失败现场保留在 phase2/tests/.evidence/
需要保留成功现场：PHASE2_TEST_KEEP=1
启动清理：无告警
全部测试组通过：7/7
提示：phase1 原始 82 项基线请另跑 bash tests/baseline-phase1/run-regression.sh
==============================================================
RC=$?
~~~
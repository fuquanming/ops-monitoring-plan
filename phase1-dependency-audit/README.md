# phase1 依赖关系审计工具与回归基线

本项目用于对 `phase1` 现有 Shell 代码做**只读静态盘点**，帮助重构前理解代码资产、脚本引用关系和潜在副作用。工具不会执行被审计项目中的脚本，也不会连接服务器。

## 环境要求

- Python 3.10 或更高版本（仅使用 Python 标准库）
- Bash（用于可选的 `bash -n` 语法检查）

不需要安装 pip 第三方包。`ShellCheck` 当前不是运行依赖；如果后续环境安装了它，可以单独纳入质量门禁。

## 目录

```text
phase1-dependency-audit/
├── README.md
├── src/
│   └── phase1_audit.py       # 审计器
├── tests/
│   └── test_phase1_audit.py  # 审计器回归测试
└── examples/
    └── README.md             # 报告说明
```

## 运行审计

假设已将原始压缩包解压到 `./phase1`：

```bash
python3 src/phase1_audit.py --source ./phase1 --out ./audit-output
```

输出：

- `audit-output/phase1-audit.json`：机器可读完整结果
- `audit-output/phase1-audit.md`：人类阅读报告

只跳过 Bash 语法检查：

```bash
python3 src/phase1_audit.py --source ./phase1 --out ./audit-output --skip-bash-n
```

## 运行本工具的回归测试

```bash
python3 -m unittest discover -s tests -v
```

测试只在临时目录中创建少量模拟 Shell 文件，不运行真实 phase1 脚本。

## 当前分析能力

1. 文件资产统计：文件总数、扩展名、Shell 文件数、Shell 行数。
2. Shell 函数定义识别和函数调用词法候选。
3. `source` / `.` 静态引用关系；动态路径和未解析路径单独列出。
4. 赋值变量和全局变量候选（启发式）。
5. `eval` 词法命中。
6. 常见系统变更命令（例如 `rm`、`systemctl`、`iptables`、`docker`）出现位置。
7. 文件重定向写入目标。
8. 每个 Shell 文件的 `bash -n` 语法检查。

## 重要限制

这是一个可解释、易维护的第一版静态扫描器，不是完整 Bash 解析器。它不会可靠还原动态变量展开、复杂命令替换、间接函数调用、所有文件读写、运行时控制流或真实调用次数。报告中的“候选”“线索”必须人工复核，不能直接视为漏洞或确定依赖。

### 默认排除规则

`docs/temp/` 是分析草稿/回复记录目录，不属于 phase1 代码与配置资产：

- `phase1_audit.py` 扫描与 `check_baseline.py` 基线对比默认**排除 `docs/temp/`**；
- 如需额外排除目录前缀，可重复传 `--exclude-prefix <前缀>`（例如 `--exclude-prefix scratch/`）；
- 当前 `baseline/phase1-baseline.json` 为排除 `docs/temp/` 后的 96 个文件快照；后续新增非 `docs/temp/` 的代码/配置文件仍会触发 `DRIFT`。

`bash -n` 只检查语法，不等于功能测试。真正的安装、升级、卸载、回滚和安全验收，应在隔离测试环境中另行建立测试用例；禁止把这些测试直接指向生产服务器。

## phase1 回归基线建议

本工具先建立静态基线。下一步应将结果纳入版本控制，并围绕关键流程逐步补充隔离集成测试：

- Inventory 输入校验与非法字段拒绝
- 配置渲染 dry-run 与 apply 的差异
- Prometheus 配置校验失败时不覆盖现有配置
- 安装前备份、失败回滚和重复执行幂等性
- 卸载只删除 manifest 明确管理的资源
- 权限、证书和密钥文件模式
- JVM / Middleware 增删改与配置同步

在这些用例有可重复的测试环境和预期结果之前，不应声称 phase1 的业务回归测试已经通过。

## 检查 phase1 是否偏离初始源码快照

交付包中的 `baseline/phase1-baseline.json` 是本次上传的 phase1 压缩包解压内容的 SHA-256 文件快照。它记录每个文件的相对路径、字节数和 SHA-256，不包含源码内容。

```bash
python3 src/check_baseline.py \
  --source ./phase1 \
  --baseline ./baseline/phase1-baseline.json
```

- `PASS`：文件集合和内容哈希与快照一致。
- `DRIFT`：发现新增、删除或内容变化；这是变化提示，不代表变化一定错误。

如确认某次变更应成为新的正式基线，应先完成人工评审，再由维护者重新生成并提交基线文件。不要在未审查时自动覆盖基线。

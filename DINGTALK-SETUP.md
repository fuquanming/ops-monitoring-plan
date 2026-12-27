# 钉钉告警接入手册

> **部署流程看 [deploy/README.md](deploy/README.md)（唯一部署入口）**；本文只讲怎么建机器人、拿 webhook、填哪两处。
> 目标：拿到 **2 个 webhook（普通 + P0）**，并验证能收到消息。
> 适用：已有钉钉企业/团队（本项目 dev 配置里已有钉钉推送代码，说明组织已在用钉钉）。
> 总耗时：**约 10 分钟**。

---

## 0. 一页速查

| 步骤 | 做什么 | 产出 |
|---:|---|---|
| 1 | 建（或用现成的）钉钉群 | 一个群 |
| 2 | 群里加「自定义机器人」 | webhook URL |
| 3 | 安全设置勾「加签」 | secret（`SEC` 开头） |
| 4 | 用 `curl` 发一条测试消息 | `{"errcode":0}` |
| 5 | 写进 `.env` 和探活脚本 | 可用的告警通道 |

**建议建两个机器人**：一个收普通告警（P1/P2），一个只收 P0。P0 那个群人少、消息少，不容易被淹没。

---

## 1. 准备群

**要求**：你是群主或有管理员权限（只有群主/管理员能加机器人）。

- 已有运维/值班群 → 直接用
- 没有 → 钉钉「消息」页 → 右上角 `+` → **发起群聊** → 拉运维与值班人员 → 建群

**建议群名**：`生产监控告警`（普通）、`生产监控-P0`（只收 P0）

> 注意：机器人属于**群**，不属于个人。群解散机器人就失效。

---

## 2. 创建自定义机器人（拿 webhook）

1. 打开目标群 → 右上角 **`···`（群设置）**
2. 找到 **机器人** → 点 **添加机器人**
3. 在机器人列表里选 **自定义**（不是 GitHub、不是 Jenkins 那些）
4. 填写：
   - **机器人名字**：`生产监控`（会显示在消息里）
   - **安全设置**：见第 3 步
5. 勾选同意协议 → **完成**
6. 页面上会出现 **Webhook 地址**，形如：

```
https://oapi.dingtalk.com/robot/send?access_token=请替换
```

**立刻复制保存** —— 这个页面关掉后，`access_token` 还能在机器人列表里重新查看，但 secret（下一步生成）**只能看一次**。

---

## 3. 安全设置：三种方式，选「加签」

钉钉强制三选一（也可以多选，但至少要一个）：

| 方式 | 原理 | 适用 | 本项目 |
|---|---|---|---|
| **自定义关键词** | 消息必须含指定词，否则拒发 | 最简单，但**每条消息都得带这个词** | ❌ 不建议（我们的告警标题五花八门） |
| **加签（推荐）** | 每次请求带 `timestamp + HMAC-SHA256` 签名 | 安全，不限制内容 | ✅ **用这个** |
| IP 地址段 | 只允许指定 IP 发 | 服务器 IP 固定时可用 | ⭕ 可作为第二道（但 SERVER 出口 IP 可能变） |

### 勾选「加签」后

页面会显示一行：

```
SEC1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b
```

**这行 `SEC...` 就是 secret，只显示这一次，务必立刻保存。**

> 丢了怎么办：删掉机器人重建一个（不能只重置 secret）。

---

## 4. 本地测试（最关键的一步）

在任意一台能上外网的 Linux 上执行（SERVER3 就行）：

> 注意：下面的命令会把 secret / sign 放进命令行参数（同机 `ps` 与 shell 历史可见），只在可信机器上做一次性测试；建议先执行 `set +o history`，测完关闭终端。

```bash
# ① 填成你自己的
WEBHOOK='https://oapi.dingtalk.com/robot/send?access_token=把你的token粘这里'
SECRET='SEC把你的secret粘这里'

# ② 计算签名（钉钉要求：sign = base64(HMAC-SHA256(timestamp + "\n" + secret, secret))）
TS=$(date +%s)000
SIGN=$(printf '%s\n%s' "$TS" "$SECRET" \
       | openssl dgst -sha256 -hmac "$SECRET" -binary \
       | base64 | sed -e 's/+/%2B/g' -e 's|/|%2F|g' -e 's/=/%3D/g')

# ③ 发一条文本消息
curl -s -X POST "${WEBHOOK}&timestamp=${TS}&sign=${SIGN}" \
  -H 'Content-Type: application/json' \
  -d '{"msgtype":"text","text":{"content":"监控接入测试（可忽略）"}}'
```

### 成功的返回

```json
{"errcode":0,"errmsg":"ok"}
```

同时群里会收到「监控接入测试」。

### 如果返回错误

| errcode | 含义 | 怎么修 |
|---|---|---|
| `310000` | **签名不匹配 / 关键词不匹配 / IP 不在范围** | 90% 是这个。检查：① secret 是否是**这个机器人**的 ② `TS` 必须是**毫秒**（`date +%s` 后面要补 `000`）③ sign 里的 `+ / =` 有没有做 URL 编码 |
| `300001` | access_token 无效 | URL 粘错了或缺字符 |
| `130101` | 发送太快 | 钉钉限流 **20 条/分钟**，等一分钟 |
| `400013` | 机器人被停用/被移出群 | 重新添加机器人 |

### 验证 markdown 格式（告警实际用的就是它）

```bash
curl -s -X POST "${WEBHOOK}&timestamp=${TS}&sign=${SIGN}" \
  -H 'Content-Type: application/json' \
  -d '{"msgtype":"markdown","markdown":{"title":"监控告警测试","text":"### 测试\n- 主机：server3\n- 级别：P1\n- 动作：无需处理"}}'
```

---

## 5. 填到本项目（3 个地方）

### 5.1 SERVER3 的 `.env`（主告警通道）

```bash
vi /opt/monitoring/.env
```

```bash
# webhook 地址（钉钉控制台复制，只含 access_token）
DINGTALK_WEBHOOK_DEFAULT=https://oapi.dingtalk.com/robot/send?access_token=普通机器人的token
DINGTALK_WEBHOOK_P0=https://oapi.dingtalk.com/robot/send?access_token=P0机器人的token
# 加签密钥（SEC 开头）；不启用加签留空
DINGTALK_SECRET_DEFAULT=SEC普通机器人的secret
DINGTALK_SECRET_P0=SECp0机器人的secret
```

**为什么 secret 要单独写**：`prometheus-webhook-dingtalk` v2.1.0 只读取配置里的 `secret` 字段（不会从 URL 的 `secret` 参数自动识别，已核对上游源码 `notifier/notification.go`）。`install.sh` 生成 `/opt/monitoring/dingtalk/config.yml` 时会把 `DINGTALK_SECRET_*` 写进对应 target 的 `secret:`。

> 兼容旧写法（**不推荐**，仅兼容旧配置）：如果 URL 后面拼了 `&secret=SEC...`，`install.sh` 生成 `config.yml` 时会自动拆出来填进 `secret:`；新配置请优先使用上面的独立字段（含 secret 的 URL 一旦被复制到工单/聊天/截图会同时泄露 token 和 secret）。
> 修改 `.env` 后要重新生成 `config.yml` 并让容器重新加载：删掉旧的 `/opt/monitoring/dingtalk/config.yml`，在 `/opt/ops-monitoring-plan` 重新执行 `sudo bash install.sh`（根脚本检测到配置缺失会自动跳过“只做自检”并提示重跑基础安装，在“现在重新运行基础安装？”处选 `y`；也可只重跑基础安装脚本 `deploy/server3-monitor/install.sh`，它会重新生成 config.yml 并自动重启 webhook-dingtalk）；也可以手工执行 `cd /opt/monitoring && sudo docker compose restart webhook-dingtalk`（仅适用于 config.yml 已重新生成/替换之后；只改 `.env` 不会生效）。
> 注意：`docker compose up -d webhook-dingtalk` 对配置未变的既有容器**不会重启**，不能用来让新 config.yml 生效；改 compose/挂载/镜像后的生效命令是 `cd /opt/monitoring && docker compose up -d`（非 root 用 `cd /opt/monitoring && sudo docker compose up -d`）。
> `.env` 权限必须是 600；`dingtalk/config.yml` 必须是**属主 root:65534（0:65534）、权限 440**（容器内 webhook-dingtalk 以 nobody=65534:65534 运行且只读挂载，属组 65534 可读；属主为 root 使宿主 uid 65534 不能改写该凭据文件；`install.sh` 会自动设，root:root 600 会导致 permission denied）。这个 URL 与 secret 等同于密码。

改完重启：

```bash
cd /opt/monitoring && sudo docker compose restart webhook-dingtalk
```

### 5.2 SERVER2 的外部探活脚本（监控栈自己挂了时用）

这个脚本**不经过 Alertmanager**，直接发钉钉，所以单独存一份凭据：

```bash
install -d -m 700 /etc/monitoring-probe
( umask 077; cat > /etc/monitoring-probe/dingtalk <<'EOF'
https://oapi.dingtalk.com/robot/send?access_token=P0机器人的token
SECp0机器人的secret
EOF
)
chmod 600 /etc/monitoring-probe/dingtalk
```

格式：**第一行 webhook（不带 secret），第二行 secret**。脚本会自己算签名。

### 5.3 验证（用系统内的测试告警，不是手工 curl）

```bash
# 在 SERVER3 直接往 Alertmanager 推一条测试告警
curl --noproxy '*' -s -XPOST http://127.0.0.1:9093/api/v2/alerts -H 'Content-Type: application/json' -d '[{
  "labels": {"alertname": "LinkTest", "severity": "P1"},
  "annotations": {"summary": "系统链路测试（可忽略）", "impact": "无", "action": "无需处理"}
}]'
```

1~2 分钟内群里有消息 = 全链路打通（Prometheus 规则 → Alertmanager → webhook-dingtalk → 钉钉）。

**收不到时按这个顺序查**：

```bash
docker logs alertmanager --tail 30        # ① 告警有没有进 AM
docker logs webhook-dingtalk --tail 50    # ② 有没有转发出错（多半是签名/限流）
```

---

## 6. 两个机器人的分工建议

| 机器人 | 收什么 | 群成员 | 为什么 |
|---|---|---|---|
| `生产监控`（default） | P1 / P2 | 运维 + 相关开发 | 消息量适中，能讨论 |
| `生产监控-P0` | 只有 P0 | 运维 + 技术负责人（人少） | P0 一年响不了几次，**必须保证响的时候一定被看见** |

配置位置：`alertmanager.yml` 的 `route.routes` 里按 `severity="P0"` 分流到 `dingtalk-p0`。

**关于电话/短信**：钉钉本身不打电话。要真正"叫醒人"，需要额外接短信网关或呼叫服务（如阿里云语音通知）。本项目暂用「P0 单独机器人 + 人少的群」作为过渡，**要升级成电话需另行采购**。

---

## 7. 安全注意（三件事）

1. **webhook 等于密码**：拿到 URL 的人可以往你群里发任意消息（钓鱼：「请点击此链接重置密码」），也可以刷屏掩盖真实告警。
   → 所以本项目把它放在 `.env`（600）和 `dingtalk/config.yml`（440，属主 root:65534），且已在 `.gitignore` 里排除。**永远不要粘到聊天记录、截图、工单里。**

2. **只给必要的人机器人管理权限**：群主之外不要让其他人能删除/重建机器人。

3. **定期轮换**：人员变动（有人离职且知道 URL）时，删掉机器人重建一个。

---

## 8. 验收清单

| ✔ | 项 | 判定 |
|---|---|---|
| ☐ | 两个群已建好，成员正确 | 群设置里能看到成员 |
| ☐ | 两个自定义机器人已添加，安全设置都是「加签」 | 群设置 → 机器人 列表里有 2 个 |
| ☐ | `curl` 文本消息返回 `{"errcode":0}` | 群里收到消息 |
| ☐ | `curl` markdown 消息渲染正常 | 群里有标题 + 列表格式 |
| ☐ | `.env` 里两个 webhook URL 已填，加签 secret 已填（`DINGTALK_SECRET_*`，或 URL 里带 `&secret=`） | `awk -F= '/^DINGTALK_(WEBHOOK\|SECRET)/{print $1" 非空="(length($2)>0)}' /opt/monitoring/.env`（只判非空，不打印明文） |
| ☐ | `/etc/monitoring-probe/dingtalk` 两行、权限 600 | `stat -c '%a' 该文件` = 600 |
| ☐ | `dingtalk/config.yml` 属主 root:65534（0:65534）、权限 440（webhook-dingtalk 容器可读、宿主 uid 65534 不可改写） | `stat -c '%u:%g %a' /opt/monitoring/dingtalk/config.yml` = `0:65534 440` |
| ☐ | 系统内测试告警能到群 | 步骤 5.3 成功 |
| ☐ | `.env` 与 `config.yml` 未进 Git | `git status` 看不到它们 |

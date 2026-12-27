
只读分析，未修改文件。分两部分说明。

## 一、钉钉现在没告警：先判断链路，不一定只是“重启”

告警链路是：

```text
Prometheus 规则 firing → Prometheus alerting 发给 Alertmanager → Alertmanager 路由 → webhook-dingtalk → 钉钉
```

在监控主机 SERVER3 依次检查：

```bash
# 1) Prometheus 当前有没有 firing 告警？没有 firing 就不会发钉钉（已恢复的告警不一定会发）
curl -s http://127.0.0.1:9090/api/v1/alerts

# 2) Prometheus 是否配置了 Alertmanager（关键！）
grep -A4 '^alerting:' /opt/monitoring/etc/prometheus/prometheus.yml
curl -s http://127.0.0.1:9090/api/v1/alertmanagers
# 返回里必须有 alertmanager:9093；没有就是配置未更新或 Prometheus 没重启

# 3) Alertmanager 是否收到告警
curl -s http://127.0.0.1:9093/api/v2/alerts

# 4) 钉钉配置是否仍是占位符/是否真实配置
grep -c 'PLACEHOLDER' /opt/monitoring/secrets/dingtalk/config.yml

# 5) 看投递日志（最关键）
docker logs --tail 100 alertmanager
docker logs --tail 100 webhook-dingtalk
```

### 是否需要重启

| 改动 | 是否需要重启 | 说明 |
|---|---|---|
| `prometheus.yml`（包括新增 `alerting:` 段） | **需要重启 Prometheus** | 当前 lifecycle API 关闭，不能热加载；在监控主机执行 `monitoring-ctl.sh apply` 时如果检测到主配置变化会自动 `docker compose restart prometheus`；也可手工 `cd /opt/monitoring/etc/compose && docker compose restart prometheus` |
| `alerts.yml` 规则变化 | **需要重启 Prometheus** | 同上，`apply` 会自动重启 |
| `alertmanager.yml` 变化 | 需要重启 Alertmanager | `cd /opt/monitoring/etc/compose && docker compose restart alertmanager` |
| `secrets/dingtalk/config.yml` 变化 | 需要重启 `webhook-dingtalk` | 修改真实 webhook/secret 后执行 `docker compose restart webhook-dingtalk`；文件权限保持 `440 root:65534` |
| 只改 `targets/*.json` | 不需要重启 | file_sd 30 秒自动读取 |

如果第 2 步 `/api/v1/alertmanagers` 没有 `alertmanager:9093`，说明更新后的 `prometheus.yml.tpl` 还没生效，或改完后 Prometheus 没重启；这是之前“Grafana 有活跃告警但钉钉没消息”的直接原因。

另外注意：
- 之前 Grafana 显示活跃告警 2，后来如果服务探测被禁用/恢复，当前可能已经**没有 firing 告警**，自然不会有新钉钉消息；先看第 1 步。
- Alertmanager 有等待时间：`group_wait` 默认 30 秒（P0 10 秒），`AppDown` 需要持续 1 分钟、`AppHealthFail` 2 分钟才 firing。
- 如果 `webhook-dingtalk` 日志出现钉钉 `errcode`（如 310000 关键词/签名不匹配），需要按机器人安全设置调整 `secret` 或消息关键词；如果 `PLACEHOLDER` 计数大于 0，说明安装时没填真实 webhook，告警不会发送。
- 检查服务器到钉钉外网：`curl -I https://oapi.dingtalk.com`。

## 二、SERVER1 加了 JVM，如何确认 SERVER3 在监控 + 有告警

### 1. 先确认 SERVER3 的 inventory 里有 gateway

当前 `jvm-add` 在 SERVER1 只改 SERVER1 本地的 `jvm.tsv` 并渲染 SERVER1 路由；**SERVER3 的 `jvm.tsv` 不会自动更新**（`inventory-push` 因 SSH 不可用且全量覆盖不合理，不能作为生产同步方案）。

在 SERVER3 上检查/补齐（通过堡垒机/人工按单行合并，不要整文件覆盖）：

```bash
grep -n 'gateway' /opt/monitoring/etc/inventory/jvm.tsv
# 应有一行：gateway  server1  8080  /metrics/jvm/gateway  -  true  192.168.1.2
```

确认后执行：

```bash
sudo bash /home/ops-monitoring-plan/monitoring-ctl.sh apply
```

然后确认 SERVER3 已生成抓取目标：

```bash
cat /opt/monitoring/etc/prometheus/targets/jvm.json
# 应包含 targets: ["192.168.1.2:9443"]，labels 里 app=gateway、__metrics_path__=/metrics/jvm/gateway

sudo bash /home/ops-monitoring-plan/monitoring-ctl.sh status
# 应看到 jvm server1 => 1（1 表示 UP）
```

也可以在 Prometheus 页面查看：`https://server1:8443/monitoring/prometheus/targets`，找 `job=jvm`、`app=gateway` 是否为 UP。

### 2. 在 SERVER1 确认实际被 Prometheus 抓取

SERVER1 上：

```bash
# 路由文件应为内网 IP（或 127.0.0.1，按应用绑定）
cat /opt/monitoring/etc/openresty/routes/jvm-gateway.conf

# 上游本身是否能返回指标
curl -s -o /dev/null -w '%{http_code}\n' http://192.168.1.2:8080/actuator/prometheus

# 9443 访问日志中应有 Prometheus 的周期性 200 抓取
grep '"GET /metrics/jvm/gateway HTTP/[0-9.]*" 200 ' /opt/monitoring/logs/openresty/monitoring-9443-access.log | tail -3
```

如果每 15 秒左右出现一条 `GET /metrics/jvm/gateway ... 200`，就证明 SERVER3 的 Prometheus 正在通过 mTLS 抓取该 JVM。当前 `local-status` 只统计 `/metrics/node` 的最近抓取，JVM/中间件抓取可直接用上面的 grep 看访问日志。

如果 `jvm.json` 里没有 gateway：SERVER3 的 `jvm.tsv` 没同步；如果 `status` 里 `jvm server1 => 0`：检查 SERVER1 路由、上游端口、应用 actuator 是否暴露。

### 3. 目前 JVM 还没有告警规则，需要补规则

当前 `deploy/monitor/alerts.yml` 的 hard 组里只有主机类、blackbox 的 `AppDown`/`AppHealthFail` 等告警，**没有针对 `job="jvm"` 或 `job="middleware"` 的 target DOWN 告警**。所以即使 SERVER3 在抓 gateway，JVM 挂了也不会自动发钉钉。

需要在上传包的 `deploy/monitor/alerts.yml` 的 `hard` 组里增加（示例）：

```yaml
      - alert: JvmTargetDown
        expr: up{job="jvm"} == 0
        for: 2m
        labels:
          severity: P1
        annotations:
          summary: "JVM 应用 {{ $labels.app }}（{{ $labels.host }}）抓取失败"
          impact: "Prometheus 无法抓取该 JVM 指标，应用可能已停止或 actuator 不可用"
          action: "1) 在 SERVER3 查看 Prometheus targets 的 jvm 目标 2) 检查目标主机应用/端口/actuator 3) 检查 9443 路由与 upstream_host"
          owner: "后端"

      - alert: MiddlewareTargetDown
        expr: up{job="middleware"} == 0
        for: 2m
        labels:
          severity: P1
        annotations:
          summary: "中间件 {{ $labels.name }}（{{ $labels.host }}）抓取失败"
          impact: "Prometheus 无法抓取该中间件指标"
          action: "1) 查看 targets 的 middleware 目标 2) 检查 exporter 端口/绑定地址/路由 3) 检查 9443 网关"
          owner: "运维"
```

（`jvm` target 的标签来自 `render-config`：`app`、`host`、`__metrics_path__`；`middleware` 是 `name`、`host`、`__metrics_path__`。）

更新后：

```bash
# 上传 alerts.yml 到安装包 deploy/monitor/alerts.yml
sudo bash /home/ops-monitoring-plan/monitoring-ctl.sh apply
# apply 检测到 alerts.yml 变化会重启 Prometheus
```

### 4. 验证告警链路

在 SERVER3 上：

```bash
curl -s http://127.0.0.1:9090/api/v1/alertmanagers   # 含 alertmanager:9093
curl -s http://127.0.0.1:9090/api/v1/rules | grep -A3 JvmTargetDown
curl -s http://127.0.0.1:9090/api/v1/alerts
curl -s http://127.0.0.1:9093/api/v2/alerts
docker logs --tail 100 webhook-dingtalk
```

触发验证：在 SERVER1 暂时停掉 gateway 或让 `/actuator/prometheus` 不通，等待 `for: 2m` 后 `up{job="jvm"}==0` firing，Alertmanager 收到后经 `webhook-dingtalk` 发钉钉（`group_wait` 30 秒）；检查 `webhook-dingtalk` 日志确认钉钉返回 `errcode=0`。

总结：**先确认 Prometheus 已重启并加载 `alerting:`，再看当前是否有 firing 告警，再查 Alertmanager/钉钉日志；JVM 监控需要在 SERVER3 的 `jvm.tsv` 有 gateway 行并 apply，且当前缺少 JVM/middleware target down 告警规则，需要补规则后再重启 Prometheus 验证。**
只读分析，未改任何文件。

## 调用链路（先看这个）

```text
① 浏览器
   https://server1:8443/monitoring/...
        │  SERVER1 业务 OpenResty 8443（手工反代 location /monitoring/）
        ▼
② SERVER3:9091 HTTPS + Basic Auth
        ├── /grafana/      → Grafana 容器 127.0.0.1:3000
        ├── /prometheus/   → Prometheus 容器 127.0.0.1:9090
        └── /alertmanager/ → Alertmanager 容器 127.0.0.1:9093

③ Prometheus（SERVER3 容器）抓 JVM
   https://192.168.1.2:9443/metrics/jvm/gateway
        │  mTLS 客户端证书 CN=prometheus；Docker NAT 后来源显示为 192.168.1.3
        ▼
④ SERVER1 OpenResty 9443 网关 monitoring-9443.conf
        │  include /opt/monitoring/etc/openresty/routes/*.conf
        ▼
⑤ routes/jvm-gateway.conf
   location = /metrics/jvm/gateway
   proxy_pass http://<upstream_host>:8080/actuator/prometheus;
        ▼
⑥ gateway 应用 /actuator/prometheus
        │
        ▼
⑦ SERVER1 访问日志：
   /opt/monitoring/logs/openresty/monitoring-9443-access.log
```

你看到的日志：

```text
192.168.1.3 - - [23/Dec/2026:10:34:00 +0800] "GET /metrics/jvm/gateway HTTP/1.1" 200 150660 "-" "Prometheus/2.53.1"
```

说明 ③→④→⑤→⑥ 全部打通，`192.168.1.3` 是 SERVER3 经 Docker NAT 后的来源 IP，属于正常现象，不是 SERVER3 本机人工访问。

## 4、SERVER3 浏览器哪里看被监控的 JVM？怎么测钉钉？

### 看 JVM 是否被监控

当前 Grafana 的 `overview.json` 只有主机/TCP/RDS/xxl-job/外部依赖等面板，`hosts.json` 是主机面板，**没有单独的 JVM 应用面板**，所以首页不一定看得到 `gateway`。可以直接看 Prometheus：

```text
https://server1:8443/monitoring/prometheus/targets
```

找 `job = jvm`，应能看到：

```text
https://192.168.1.2:9443/metrics/jvm/gateway
labels: app=gateway, host=server1
状态: UP
```

或在 Prometheus 页面 `https://server1:8443/monitoring/prometheus/graph` 查询：

```promql
up{job="jvm"}
up{job="jvm", app="gateway"}
jvm_memory_used_bytes{app="gateway"}
```

也可以在 Grafana 左侧 Explore 查询 `up{job="jvm", app="gateway"}`；值为 1 就是 SERVER3 正在抓取。Alertmanager 页面看告警：`https://server1:8443/monitoring/alertmanager/`。

### 测试钉钉是否可用

分三段测，定位是 Alertmanager、webhook 还是钉钉配置问题。

1）先确认钉钉配置不是占位符：

```bash
grep -c 'PLACEHOLDER' /opt/monitoring/secrets/dingtalk/config.yml
# 必须为 0；>0 说明安装时没填真实 webhook，告警不会发出去
docker logs --tail 100 webhook-dingtalk
```

2）绕过 Prometheus，直接向 Alertmanager 发一条测试告警（在 SERVER3 本机执行）：

```bash
curl -sS -X POST http://127.0.0.1:9093/api/v2/alerts \
  -H 'Content-Type: application/json' \
  -d '[{
    "labels":{"alertname":"TestDingTalk","severity":"P1","host":"test","name":"test"},
    "annotations":{"summary":"钉钉链路测试","description":"ignore"}
  }]'
```

等待 30 秒（Alertmanager `group_wait` 默认 30 秒），看：

```bash
curl -s http://127.0.0.1:9093/api/v2/alerts
docker logs --tail 100 webhook-dingtalk
```

- 钉钉群收到测试消息 → Alertmanager→webhook-dingtalk→钉钉 链路正常；
- `webhook-dingtalk` 日志有钉钉返回 `errcode`（如 310000）→ 机器人安全设置（关键词/加签 secret）不匹配；
- `webhook-dingtalk` 无日志、Alertmanager 也无发送记录 → 查 Alertmanager 配置/容器；
- 钉钉群没收到且无报错 → 检查 SERVER3 外网：`curl -I https://oapi.dingtalk.com`。

3）测 Prometheus→Alertmanager：

```bash
curl -s http://127.0.0.1:9090/api/v1/alertmanagers
# 必须包含 alertmanager:9093
curl -s http://127.0.0.1:9090/api/v1/alerts
```

如果 `/api/v1/alertmanagers` 为空：`/opt/monitoring/etc/prometheus/prometheus.yml` 缺少 `alerting:` 段或 Prometheus 未重启；改完必须重启 Prometheus：

```bash
cd /opt/monitoring/etc/compose && docker compose restart prometheus
```

另外当前 `alerts.yml` 默认没有 `up{job="jvm"}==0` 规则，JVM target DOWN 本身不会触发告警；要 JVM 告警需要在 `deploy/monitor/alerts.yml` 加 `JvmTargetDown` 规则后 `monitoring-ctl.sh apply`（会重启 Prometheus）。

## 5、改错 jvm-gateway.conf 后日志为什么不动了

因为你的 grep 只匹配 **200**：

```bash
grep '"GET /metrics/jvm/gateway HTTP/[0-9.]*" 200 ' .../monitoring-9443-access.log
```

`jvm-gateway.conf` 地址写错后，OpenResty 仍会记录请求，但状态码变成 `502`/`504`，不再匹配 `200`，所以这条 grep 看起来“日志不动了”。先看不带 200 过滤的日志：

```bash
tail -n 20 /opt/monitoring/logs/openresty/monitoring-9443-access.log
tail -n 30 /opt/monitoring/logs/openresty/monitoring-9443-error.log
```

常见错误日志：

```text
connect() failed (111: Connection refused) while connecting to upstream
```

说明 ⑤→⑥ 失败（路由 upstream 地址不对，或 gateway 未监听该地址/端口）。

排查顺序：

```bash
# 1) 看当前生效的路由
cat /opt/monitoring/etc/openresty/routes/jvm-gateway.conf
# 期望：proxy_pass http://<正确upstream_host>:8080/actuator/prometheus;

# 2) 在 SERVER1 直接测上游
curl -s -o /dev/null -w '%{http_code}\n' http://<upstream_host>:8080/actuator/prometheus
# 也测一下 127.0.0.1:8080，判断应用绑定的是内网 IP 还是回环

# 3) 修改后必须 openresty -t 并 reload；否则仍是内存里的旧配置
openresty -t
systemctl reload openresty   # 或 openresty -s reload

# 4) 在 SERVER3 看 Prometheus 该 target 状态
#    https://server1:8443/monitoring/prometheus/targets
#    或查询 up{job="jvm", app="gateway"}，会变成 0
```

**注意：不要直接改 `routes/jvm-gateway.conf`**，它是 `render-config` 根据 `jvm.tsv` 生成的，下次 `apply` 会被覆盖。正确做法是在 SERVER1 修改 `/opt/monitoring/etc/inventory/jvm.tsv` 中 `gateway` 行的 `upstream_host` 为实际 IP/端口，然后：

```bash
sudo bash /home/ops-monitoring-plan/monitoring-ctl.sh apply --host server1
```

它会重新渲染路由、执行 `openresty -t` 并 reload；如果 `openresty -t` 失败会自动回滚旧路由。改完后再看：

- SERVER1 访问日志出现 200；
- SERVER3 Prometheus targets 中 `jvm/gateway` 恢复 UP；
- 若已配置 `JvmTargetDown` 规则，之前 DOWN 期间产生的告警会在恢复后 resolve。
> 注：本文件为 2026-12-21 排查现场记录（历史快照）。其中 curl 未加 `--noproxy '*'`；`/healthz` 返回 200 是 rewrite 阶段假阳性（不经过 allow/deny）。现行命令与说明见 `docs/04-OpenResty统一监控入口设计.md` 与 `docs/阶段一-实施入口.md` §10。

root@SERVER3:/opt/monitoring# # 渲染后的真实配置（不是模板）
grep -nE 'listen|allow |deny |ssl_verify_client|ssl_client_certificate|CN=|proxy_pass|location' \
  /usr/local/openresty/nginx/conf/conf.d/monitoring-9443.conf

# 是否有重复的 9443 server 块
openresty -T 2>/dev/null | grep -nE 'listen[^;]*9443'

# 访问日志（LOG_DIR 默认 /var/log/openresty，见 install-host-gateway.sh:19）
tail -n 20 /var/log/openresty/monitoring-9443-access.log
tail -n 20 /var/log/openresty/monitoring-9443-error.log
8:    listen 172.31.240.1:9443 ssl;
14:    ssl_client_certificate /etc/monitoring-tls/ca.crt;
15:    ssl_verify_client on;
23:    allow 172.31.240.0/24;
24:    deny all;
36:    location = /metrics/node {
38:        if ($ssl_client_s_dn !~ "(^|,)CN=prometheus(,|$)") { return 403; }
39:        limit_except GET { deny all; }
40:        proxy_pass http://127.0.0.1:9100/metrics;
47:    location = /healthz {
49:        if ($ssl_client_s_dn !~ "(^|,)CN=prometheus(,|$)") { return 403; }
50:        limit_except GET { deny all; }
58:    location / {
204:    listen 172.31.240.1:9443 ssl;
172.31.240.3 - - [21/Dec/2026:20:14:18 +0800] "GET /metrics/node HTTP/1.1" 200 26046 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:14:33 +0800] "GET /metrics/node HTTP/1.1" 200 26053 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:14:48 +0800] "GET /metrics/node HTTP/1.1" 200 26039 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:15:03 +0800] "GET /metrics/node HTTP/1.1" 200 26028 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:15:18 +0800] "GET /metrics/node HTTP/1.1" 200 26005 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:15:33 +0800] "GET /metrics/node HTTP/1.1" 200 26061 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:15:48 +0800] "GET /metrics/node HTTP/1.1" 200 26064 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:16:03 +0800] "GET /metrics/node HTTP/1.1" 200 26035 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:16:18 +0800] "GET /metrics/node HTTP/1.1" 200 26064 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:16:33 +0800] "GET /metrics/node HTTP/1.1" 200 26047 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:16:48 +0800] "GET /metrics/node HTTP/1.1" 200 26041 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:17:03 +0800] "GET /metrics/node HTTP/1.1" 200 26051 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:17:18 +0800] "GET /metrics/node HTTP/1.1" 200 26054 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:17:33 +0800] "GET /metrics/node HTTP/1.1" 200 26116 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:17:48 +0800] "GET /metrics/node HTTP/1.1" 200 26048 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:18:03 +0800] "GET /metrics/node HTTP/1.1" 200 26054 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:18:18 +0800] "GET /metrics/node HTTP/1.1" 200 26092 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:18:33 +0800] "GET /metrics/node HTTP/1.1" 200 26061 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:18:48 +0800] "GET /metrics/node HTTP/1.1" 200 26056 "-" "Prometheus/2.53.1"
172.31.240.3 - - [21/Dec/2026:20:19:03 +0800] "GET /metrics/node HTTP/1.1" 200 26051 "-" "Prometheus/2.53.1"
2026/12/21 20:00:35 [error] 120497#120497: *5 connect() failed (111: Connection refused) while connecting to upstream, client: 172.31.240.3, server: _, request: "GET /metrics/node HTTP/1.1", upstream: "http://127.0.0.1:9100/metrics", host: "172.31.240.1:9443"
2026/12/21 20:00:48 [error] 120497#120497: *5 connect() failed (111: Connection refused) while connecting to upstream, client: 172.31.240.3, server: _, request: "GET /metrics/node HTTP/1.1", upstream: "http://127.0.0.1:9100/metrics", host: "172.31.240.1:9443"
2026/12/21 20:00:52 [error] 120497#120497: *9 access forbidden by rule, client: 148.66.1.154, server: _, request: "GET /metrics/node HTTP/1.1", host: "172.31.240.1:9443"
2026/12/21 20:11:56 [error] 120497#120497: *55 access forbidden by rule, client: 148.66.1.154, server: _, request: "GET /metrics/node HTTP/1.1", host: "172.31.240.1:9443"
root@SERVER3:/opt/monitoring# 
root@SERVER3:/opt/monitoring# 
root@SERVER3:/opt/monitoring# 
root@SERVER3:/opt/monitoring# C="--cacert /etc/monitoring-tls/ca.crt --cert /opt/monitoring/tls/prometheus.crt --key /opt/monitoring/tls/prometheus.key"
curl -s $C -o /dev/null -w 'healthz=%{http_code}\n' https://172.31.240.1:9443/healthz
curl -s $C -o /dev/null -w 'metrics=%{http_code}\n' https://172.31.240.1:9443/metrics/node
curl -s http://127.0.0.1:9100/metrics -o /dev/null -w 'node_exporter=%{http_code}\n'
healthz=200
metrics=403
node_exporter=200
root@SERVER3:/opt/monitoring# 
root@SERVER3:/opt/monitoring# 
root@SERVER3:/opt/monitoring# openssl x509 -in /opt/monitoring/tls/prometheus.crt -noout -subject -issuer -dates -nameopt RFC2253
openssl x509 -in /etc/monitoring-tls/ca.crt -noout -subject -dates
openssl verify -CAfile /etc/monitoring-tls/ca.crt /opt/monitoring/tls/prometheus.crt
sha256sum /etc/monitoring-tls/ca.crt /opt/monitoring/tls/ca.crt
grep -nE 'PROMETHEUS_CLIENT_CN|DOCKER_NETWORK_SUBNET|DOCKER_GW_IP' /opt/ops-monitoring-plan/deploy/inventory/prod.env
openresty -v
subject=CN=prometheus
issuer=CN=monitoring-ca
notBefore=Dec 21 05:52:32 2026 GMT
notAfter=Mar 21 05:52:32 2027 GMT
subject=CN = monitoring-ca
notBefore=Dec 21 05:52:31 2026 GMT
notAfter=Dec 18 05:52:31 2036 GMT
/opt/monitoring/tls/prometheus.crt: OK
8927a85e165df02d5553c3cd96034e485dc83e3d6089055ae7117a338eb1ac73  /etc/monitoring-tls/ca.crt
8927a85e165df02d5553c3cd96034e485dc83e3d6089055ae7117a338eb1ac73  /opt/monitoring/tls/ca.crt
grep: /opt/ops-monitoring-plan/deploy/inventory/prod.env: No such file or directory
nginx version: openresty/1.31.9.1

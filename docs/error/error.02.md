> 注：本文件为 2026-12-21 排查现场记录（历史快照）：其中 `--interface 172.31.240.1` 命令用于复现“Docker MASQUERADE 改写源地址导致 403”的反例，**不要按此放宽 allow 或照抄**；现行做法（127.0.0.1 回环监听 + `--connect-to`）见 `docs/04-OpenResty统一监控入口设计.md` 与 `docs/阶段一-实施入口.md` §6.1/§10。

iptables -t nat -L POSTROUTING -v -n | grep -E '172\.31\.240|MASQUERADE'

# 发一次请求（会 403）
curl -s -m 5 --noproxy '*' --interface 172.31.240.1 \
  --cacert /etc/monitoring-tls/ca.crt \
  --cert /opt/monitoring/tls/prometheus.crt --key /opt/monitoring/tls/prometheus.key \
  -o /dev/null -w '%{http_code}\n' https://172.31.240.1:9443/metrics/node

# 再看计数：172.31.240.0/24 那条 masquerade 包数增加 = 证实是它改了源地址
iptables -t nat -L POSTROUTING -v -n | grep -E '172\.31\.240|MASQUERADE'
14952  897K MASQUERADE  0    --  *      !br-d81469c33f2b  172.31.240.0/24      0.0.0.0/0           
    0     0 MASQUERADE  0    --  *      !docker0  172.17.0.0/16        0.0.0.0/0           
    0     0 MASQUERADE  0    --  *      !br-d752ea36279a  172.80.0.0/24        0.0.0.0/0           
403
14953  897K MASQUERADE  0    --  *      !br-d81469c33f2b  172.31.240.0/24      0.0.0.0/0           
    0     0 MASQUERADE  0    --  *      !docker0  172.17.0.0/16        0.0.0.0/0           
    0     0 MASQUERADE  0    --  *      !br-d752ea36279a  172.80.0.0/24        0.0.0.0/0 
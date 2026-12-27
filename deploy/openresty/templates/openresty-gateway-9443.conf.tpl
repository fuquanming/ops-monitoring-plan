# =============================================================================
# 由 deploy/openresty/install-host-gateway.sh 生成，请勿手工修改（改动模板后重新渲染）
# 角色：@@ROLE@@  监听：@@BIND_IP@@:@@MONITOR_HTTPS_PORT@@ + 127.0.0.1:@@MONITOR_HTTPS_PORT@@（mTLS）
# =============================================================================
limit_req_zone $binary_remote_addr zone=monitoring_gateway_9443:10m rate=10r/s;

server {
    listen @@BIND_IP@@:@@MONITOR_HTTPS_PORT@@ ssl;
    # 本机回环监听：供宿主机自检/排障（TCP 走 lo，源地址 127.0.0.1，不经过 Docker 的 MASQUERADE 规则）；
    # 仍强制 mTLS + CN 校验；本机探测：curl --connect-to @@BIND_IP@@:@@MONITOR_HTTPS_PORT@@:127.0.0.1:@@MONITOR_HTTPS_PORT@@
    # （只改 TCP 目标，Host 头与证书校验仍按 @@BIND_IP@@，IP 字面量不发 SNI）。
    listen 127.0.0.1:@@MONITOR_HTTPS_PORT@@ ssl;
    server_name _;
    server_tokens off;

    ssl_certificate     @@TLS_DIR@@/server.crt;
    ssl_certificate_key @@TLS_DIR@@/server.key;
    ssl_client_certificate @@TLS_DIR@@/ca.crt;
    ssl_verify_client on;
    ssl_verify_depth 2;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers HIGH:!aNULL:!MD5;
    ssl_session_cache shared:MONITOR_GW_@@ROLE@@:10m;
    ssl_session_timeout 10m;

    # 来源限制：SERVER1/2 只允许 SERVER3；SERVER3 本机网关只允许 Docker 监控子网；
    # 另允许本机回环 127.0.0.1（仅供宿主机自检/排障；仍需 mTLS+CN，不对外）
    allow @@ALLOW_SOURCE@@;
    allow 127.0.0.1;
    deny all;

    limit_req zone=monitoring_gateway_9443 burst=20 nodelay;
    access_log @@LOG_DIR@@/monitoring-9443-access.log;
    error_log  @@LOG_DIR@@/monitoring-9443-error.log warn;

    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;

    # 阶段一：唯一指标固定路径 → 本机 node_exporter
    location = /metrics/node {
        if ($ssl_client_verify != "SUCCESS") { return 403; }
        if ($ssl_client_s_dn !~ "(^|,)CN=@@PROMETHEUS_CLIENT_CN@@(,|$)") { return 403; }
        limit_except GET { deny all; }
        proxy_pass http://127.0.0.1:@@NODE_EXPORTER_PORT@@/metrics;
        proxy_connect_timeout 5s;
        proxy_read_timeout 15s;
        proxy_buffering off;
    }

    # 固定只读健康响应（需 mTLS + 正确 CN）
    # 注意：return 200 在 rewrite 阶段执行，早于 allow/deny 与 limit_except GET（access 阶段），
    # 因此 /healthz 只验证 mTLS+CN，不校验来源 IP，也不限制请求方法（POST 同样返回 200）；
    # 仅用于人工确认 mTLS 生效，不要作为授权/来源校验依据；来源限制请用 /metrics/node 验证。
    location = /healthz {
        if ($ssl_client_verify != "SUCCESS") { return 403; }
        if ($ssl_client_s_dn !~ "(^|,)CN=@@PROMETHEUS_CLIENT_CN@@(,|$)") { return 403; }
        limit_except GET { deny all; }
        default_type text/plain;
        return 200 "ok\n";
    }

    # 阶段二/三模块路由由清单渲染后追加到独立 include 文件（不在此模板硬编码）
    include @@ROUTES_INCLUDE_DIR@@/*.conf;

    location / {
        return 404;
    }
}

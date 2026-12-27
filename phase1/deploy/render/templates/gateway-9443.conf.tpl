# =============================================================================
# 由 phase1/deploy/render/render-config.sh 生成，请勿手工修改
# 角色：@@HOST_NAME@@  监听：@@BIND_IP@@:@@PORT@@ + 127.0.0.1:@@PORT@@（mTLS）
# =============================================================================
limit_req_zone $binary_remote_addr zone=monitoring_gateway_9443:10m rate=10r/s;

server {
    listen @@BIND_IP@@:@@PORT@@ ssl;
    # 本机回环监听：供宿主机自检/排障（TCP 走 lo，源地址 127.0.0.1，不经过 Docker MASQUERADE）
    listen 127.0.0.1:@@PORT@@ ssl;
    server_name _;
    server_tokens off;

    ssl_certificate     @@TLS_DIR@@/server.crt;
    ssl_certificate_key @@TLS_DIR@@/server.key;
    ssl_client_certificate @@TLS_DIR@@/ca.crt;
    ssl_verify_client on;
    ssl_verify_depth 2;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers HIGH:!aNULL:!MD5;
    ssl_session_cache shared:MONITOR_GW_@@HOST_NAME@@:10m;
    ssl_session_timeout 10m;

    # 来源限制：只允许监控主机来源；另允许本机回环（仍需 mTLS+CN）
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

    # 阶段一：唯一固定指标路径 -> 本机 node_exporter
    location = /metrics/node {
        if ($ssl_client_verify != "SUCCESS") { return 403; }
        if ($ssl_client_s_dn !~ "(^|,)CN=@@CLIENT_CN@@(,|$)") { return 403; }
        limit_except GET { deny all; }
        proxy_pass http://127.0.0.1:@@NODE_EXPORTER_PORT@@/metrics;
        proxy_connect_timeout 5s;
        proxy_read_timeout 15s;
        proxy_buffering off;
    }

    # 模块路由（JVM/中间件，由 render-config.sh 从清单生成）
    include @@ROUTES_DIR@@/*.conf;

    location / {
        return 404;
    }
}

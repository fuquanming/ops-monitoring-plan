# =============================================================================
# 由 phase1/deploy/render/render-config.sh 生成，请勿手工修改
# 监控主机管理页面入口（宿主机 OpenResty）：监听 @@BIND_IP@@:@@PORT@@（HTTPS，自建 CA）
# =============================================================================
limit_req_zone $binary_remote_addr zone=monitoring_ui_9091:10m rate=30r/s;

server {
    listen @@BIND_IP@@:@@PORT@@ ssl;
    server_name _;
    server_tokens off;
    charset utf-8;

    ssl_certificate     @@TLS_DIR@@/server.crt;
    ssl_certificate_key @@TLS_DIR@@/server.key;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers HIGH:!aNULL:!MD5;
    ssl_session_cache shared:MONITOR_UI_9091:10m;
    ssl_session_timeout 10m;

    access_log @@LOG_DIR@@/monitoring-ui-9091-access.log;
    error_log  @@LOG_DIR@@/monitoring-ui-9091-error.log warn;

    client_max_body_size 1m;
    limit_req zone=monitoring_ui_9091 burst=60 nodelay;

    auth_basic           "monitoring";
    auth_basic_user_file @@UI_HTPASSWD@@;

    # 来源限制：监控主机自身（浏览器经 SERVER1 8443 反代）、SERVER1、本机；SERVER2 仅允许 /_probe/*
    allow @@SERVER1_IP@@;
    allow @@SERVER3_IP@@;
    allow 127.0.0.1;
    deny all;

    proxy_buffering off;
    proxy_read_timeout 120s;
    proxy_connect_timeout 10s;
    proxy_http_version 1.1;
    proxy_set_header Host              $host;
    proxy_set_header X-Real-IP         $remote_addr;
    proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;

    location /grafana/ {
        proxy_pass http://127.0.0.1:3000/;
    }
    location /prometheus/ {
        proxy_pass http://127.0.0.1:9090/;
    }
    location /alertmanager/ {
        proxy_pass http://127.0.0.1:9093/;
    }

    # 外部探活专用路径：无 Basic Auth，仅允许 SERVER2；只 GET；只反代固定健康路径
    location = /_probe/prometheus {
        allow @@SERVER2_IP@@;
        deny all;
        auth_basic off;
        limit_except GET { deny all; }
        proxy_pass http://127.0.0.1:9090/-/healthy;
    }
    location = /_probe/alertmanager {
        allow @@SERVER2_IP@@;
        deny all;
        auth_basic off;
        limit_except GET { deny all; }
        proxy_pass http://127.0.0.1:9093/-/healthy;
    }
    location = /_probe/grafana {
        allow @@SERVER2_IP@@;
        deny all;
        auth_basic off;
        limit_except GET { deny all; }
        proxy_pass http://127.0.0.1:3000/api/health;
    }

    location = / {
        default_type text/html;
        return 200 '<!doctype html><html><head><meta charset="utf-8"><title>监控入口</title></head><body style="font-family:sans-serif;padding:2em"><h3>监控入口</h3><p>请访问 <a href="grafana/">grafana/</a> 或 <a href="prometheus/">prometheus/</a></p></body></html>';
    }
    location / {
        return 404;
    }
}

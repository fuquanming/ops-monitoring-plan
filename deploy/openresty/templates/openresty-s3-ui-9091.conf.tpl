# =============================================================================
# 由 deploy/openresty/install-s3-ui.sh 生成，请勿手工修改
# SERVER3 管理页面入口（宿主机 OpenResty 替代原 nginx 容器）
# 监听：@@SERVER3_IP@@:@@MONITOR_UI_PORT@@
# =============================================================================
limit_req_zone $binary_remote_addr zone=monitoring_ui_9091:10m rate=30r/s;

server {
    listen @@SERVER3_IP@@:@@MONITOR_UI_PORT@@;
    server_name _;
    server_tokens off;

    access_log @@LOG_DIR@@/monitoring-ui-9091-access.log;
    error_log  @@LOG_DIR@@/monitoring-ui-9091-error.log warn;

    client_max_body_size 1m;
    limit_req zone=monitoring_ui_9091 burst=60 nodelay;

    # 管理页面 Basic Auth（口令文件由 install-s3-ui.sh 从原 nginx/.htpasswd 迁移）
    auth_basic           "monitoring";
    auth_basic_user_file @@UI_HTPASSWD@@;

    # 来源限制：SERVER1（HTTPS 入口）、SERVER2（探活）、本机
    allow @@SERVER1_IP@@;
    allow @@SERVER2_IP@@;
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

    # 管理页面：保持与原 nginx 相同的路径行为
    location /grafana/ {
        proxy_pass http://127.0.0.1:3000/;
    }
    location /prometheus/ {
        proxy_pass http://127.0.0.1:9090/;
    }
    location /alertmanager/ {
        proxy_pass http://127.0.0.1:9093/;
    }

    # 外部探活专用：无 Basic Auth，仅允许 SERVER2；只 GET；只反代固定健康路径
    location = /_probe/prometheus {
        auth_basic off;
        allow @@SERVER2_IP@@;
        deny all;
        limit_except GET { deny all; }
        proxy_pass http://127.0.0.1:9090/-/healthy;
        proxy_connect_timeout 5s;
        proxy_read_timeout 10s;
    }
    location = /_probe/alertmanager {
        auth_basic off;
        allow @@SERVER2_IP@@;
        deny all;
        limit_except GET { deny all; }
        proxy_pass http://127.0.0.1:9093/-/healthy;
        proxy_connect_timeout 5s;
        proxy_read_timeout 10s;
    }
    location = /_probe/grafana {
        auth_basic off;
        allow @@SERVER2_IP@@;
        deny all;
        limit_except GET { deny all; }
        proxy_pass http://127.0.0.1:3000/api/health;
        proxy_connect_timeout 5s;
        proxy_read_timeout 10s;
    }

    location = / {
        default_type text/html;
        charset utf-8;
        return 200 '<html><body style="font-family:sans-serif;padding:2em">
<h3>监控入口</h3>
<ul>
  <li><a href="grafana/">Grafana 看板</a></li>
  <li><a href="prometheus/">Prometheus</a></li>
  <li><a href="alertmanager/">Alertmanager</a></li>
</ul>
</body></html>';
    }

    location / {
        return 404;
    }
}

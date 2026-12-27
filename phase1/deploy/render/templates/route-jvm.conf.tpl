# 由 phase1/deploy/render/render-config.sh 生成：JVM 应用 @@APP@@（主机 @@HOST_NAME@@）
location = @@ROUTE_PATH@@ {
    if ($ssl_client_verify != "SUCCESS") { return 403; }
    if ($ssl_client_s_dn !~ "(^|,)CN=@@CLIENT_CN@@(,|$)") { return 403; }
    limit_except GET { deny all; }
    proxy_pass http://@@UPSTREAM_HOST@@:@@ADMIN_PORT@@/actuator/prometheus;
    proxy_connect_timeout 5s;
    proxy_read_timeout 15s;
    proxy_buffering off;
}
location = /health/jvm/@@APP@@ {
    if ($ssl_client_verify != "SUCCESS") { return 403; }
    if ($ssl_client_s_dn !~ "(^|,)CN=@@CLIENT_CN@@(,|$)") { return 403; }
    limit_except GET { deny all; }
    proxy_pass http://@@UPSTREAM_HOST@@:@@ADMIN_PORT@@/actuator/health;
    proxy_connect_timeout 5s;
    proxy_read_timeout 15s;
}

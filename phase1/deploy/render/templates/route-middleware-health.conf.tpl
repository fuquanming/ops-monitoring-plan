# 由 phase1/deploy/render/render-config.sh 生成：中间件 @@NAME@@ 健康路由（主机 @@HOST_NAME@@）
location = @@HEALTH_ROUTE@@ {
    if ($ssl_client_verify != "SUCCESS") { return 403; }
    if ($ssl_client_s_dn !~ "(^|,)CN=@@CLIENT_CN@@(,|$)") { return 403; }
    limit_except GET { deny all; }
    proxy_pass http://@@UPSTREAM_HOST@@:@@PORT@@@@HEALTH_PATH@@;
    proxy_connect_timeout 5s;
    proxy_read_timeout 15s;
}

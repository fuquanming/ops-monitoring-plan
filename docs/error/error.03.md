2026/12/21 23:39:20 [crit] 138900#138900: *1683 open() "/etc/monitoring-openresty/htpasswd" failed (13: Permission denied), client: 192.168.1.2, server: _, request: "GET /grafana/ HTTP/1.1", 
root@SERVER3:/opt/monitoring# cd /etc/monitoring-openresty
root@SERVER3:/etc/monitoring-openresty# ll
total 24
drwxr-x---   3 root root      4096 Dec 21 23:38 ./
drwxr-xr-x 115 root root     12288 Dec 21 23:38 ../
-rw-r-----   1 root www-data    42 Dec 21 23:38 htpasswd
drwxr-xr-x   2 root root      4096 Dec 21 23:38 routes/

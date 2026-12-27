[Unit]
Description=Node Exporter (phase1)
After=network-online.target
Wants=network-online.target

[Service]
User=node_exporter
Group=node_exporter
Type=simple
# 只绑本机回环 127.0.0.1，由本机 OpenResty 9443 mTLS 反代 /metrics/node
ExecStart=@@NODE_EXPORTER_BIN@@ --web.listen-address=127.0.0.1:@@NODE_EXPORTER_PORT@@ --collector.textfile.directory=@@TEXTFILE_DIR@@
Restart=always
RestartSec=5
NoNewPrivileges=true
ProtectSystem=full
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
